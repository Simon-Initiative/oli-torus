defmodule Oli.Delivery.ProjectPreview do
  @moduledoc """
  Manages the shared Full Course Preview section of a project.

  Each published project has at most one current preview section: an ordinary delivery
  section with `type: :preview`, built from the project's latest publication on the first
  launch and kept up to date by `Oli.Delivery.ProjectPreview.Worker`. Retired preview
  sections keep `type: :preview` with `status: :deleted`.

  All writes go through the worker, which resolves the latest publication when it runs and
  serializes per project with an advisory lock. A reset replaces only the failed section
  named by the request, retiring it and building its replacement in one transaction.

  Consumer contract (launch and readiness views):

    * `request/1` is called once when a preview is launched; it enqueues the initial
      creation when needed and returns the current status.
    * `status/1` is a read-only check that never enqueues work; poll it while waiting.
    * `request_reset/2` rechecks a displayed failure before enqueuing recovery.
    * Callers must authorize the author for the project before requesting work.
  """

  import Ecto.Query, warn: false

  alias Oli.Authoring.Course.Project
  alias Oli.Delivery.Attempts.Core.{ResourceAccess, ResourceAttempt}
  alias Oli.Delivery.DepotCoordinator
  alias Oli.Delivery.ProjectPreview.Worker
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{PostProcessing, Section, SectionCache, SectionResourceDepot}
  alias Oli.Delivery.Sections.{SectionResourceMigration, Updates}
  alias Oli.Delivery.Updates.Broadcaster
  alias Oli.Lti.PlatformExternalTools
  alias Oli.Publishing.Publications.Publication
  alias Oli.Repo

  # First key of the two-key advisory lock taken per project (second key is the project id).
  @lock_namespace 62_170

  # A job in the `executing` state for longer than the worker timeout plus this margin is
  # treated as orphaned (for example, its node crashed), so it no longer counts as live.
  @executing_margin_minutes 5

  @typedoc "The current preview section's id and slug, as returned by `status/1`."
  @type section_ref :: %{id: integer(), slug: String.t()}

  @type status ::
          :unpublished
          | {:ready, section_ref()}
          | {:updating, section_ref() | nil}
          | {:failed, section_ref() | nil}

  @doc """
  Returns the project's current (active) preview section, or nil.
  """
  @spec current_section(integer()) :: Section.t() | nil
  def current_section(project_id) do
    from(s in preview_sections(),
      where: s.base_project_id == ^project_id and s.status == :active
    )
    |> Repo.one()
  end

  @doc """
  Checks whether a preview section is still active, including for already mounted views.
  """
  @spec active_section?(integer()) :: boolean()
  def active_section?(section_id) do
    from(s in preview_sections(), where: s.id == ^section_id and s.status == :active)
    |> Repo.exists?()
  end

  @doc """
  Checks whether a resource attempt GUID or a resource access id belongs to a retired
  preview, for page lifecycle requests that target progress instead of a section URL.
  """
  @spec retired_progress?(String.t() | integer()) :: boolean()
  def retired_progress?(attempt_guid) when is_binary(attempt_guid) do
    from(access in retired_access(),
      join: attempt in ResourceAttempt,
      on: attempt.resource_access_id == access.id,
      where: attempt.attempt_guid == ^attempt_guid
    )
    |> Repo.exists?()
  end

  def retired_progress?(access_id) when is_integer(access_id) do
    from(access in retired_access(), where: access.id == ^access_id)
    |> Repo.exists?()
  end

  defp retired_access do
    from(access in ResourceAccess,
      join: section in Section,
      on: section.id == access.section_id,
      where: section.type == :preview and section.status != :active
    )
  end

  @doc """
  Returns a query over all preview sections, current and retired.
  """
  @spec preview_sections() :: Ecto.Query.t()
  def preview_sections, do: from(s in Section, where: s.type == :preview)

  @doc """
  Restricts a query whose first binding is a `Section` to exclude preview sections.
  """
  @spec exclude_preview(Ecto.Queryable.t()) :: Ecto.Query.t()
  def exclude_preview(query), do: where(query, [s], s.type != :preview)

  @doc """
  Launch entry point: returns `{:error, :unpublished}` for a project that was never
  published. Otherwise, when the project has no current preview section, it enqueues the
  initial creation (deduplicated while one is pending), and then returns `status/1`. A live
  `sync` job alone is not enough, because it does not create a missing section.
  """
  @spec request(Project.t()) :: status() | {:error, term()}
  def request(%Project{id: project_id}) do
    case status(project_id) do
      :unpublished ->
        {:error, :unpublished}

      {state, nil} when state in [:updating, :failed] ->
        enqueue(project_id, %{"mode" => "ensure"})

      status ->
        status
    end
  end

  @doc """
  Requests recovery of the failed preview shown to an authorized author. Pass the
  displayed section id, or nil for failed initial creation. If the association or
  readiness has changed, returns the current status without enqueuing work.
  """
  @spec request_reset(integer(), integer() | nil) :: status() | {:error, term()}
  def request_reset(project_id, expected_section_id) do
    case status(project_id) do
      {:failed, nil} when is_nil(expected_section_id) ->
        enqueue(project_id, %{"mode" => "ensure"})

      {:failed, %{id: ^expected_section_id}} ->
        enqueue(project_id, %{"mode" => "reset", "section_id" => expected_section_id})

      status ->
        status
    end
  end

  defp enqueue(project_id, args) do
    with {:ok, _job} <- Oban.insert(Worker.new(Map.put(args, "project_id", project_id))) do
      status(project_id)
    end
  end

  @doc """
  Enqueues a `sync` of the project's preview section for `publication_id`. Publishing
  calls it inside the publish transaction, so a rolled-back publish leaves no job. It is
  enqueued even when the project has no preview section (the job is then a no-op), which
  closes the race between a first creation in progress and a concurrent publish.

  Each publication gets its own job: a `sync` is never deduplicated against one enqueued
  by an earlier Publish, which could start before this publication commits and miss it.
  A job superseded by a newer publication leaves that publication's sync to its own job.
  """
  @spec schedule_sync(integer(), integer()) :: {:ok, Oban.Job.t()} | {:error, term()}
  def schedule_sync(project_id, publication_id) do
    Oban.insert(
      Worker.new(%{
        "project_id" => project_id,
        "mode" => "sync",
        "publication_id" => publication_id
      })
    )
  end

  @doc """
  Derives the preview status from persisted state, without enqueuing anything:

    * `{:updating, section_or_nil}`: while live preview work exists for the project
      (available, scheduled, retryable, or recently started). Creation must target a
      missing section, sync must target the latest publication, and reset must target
      the current section.
    * `{:ready, section}`: otherwise, when the current preview section pins the latest
      publication.
    * `{:failed, section_or_nil}`: otherwise. `nil` means no section exists, either because
      it was never requested or because its creation failed.
    * `:unpublished`: the project has no publication.

  The section is returned as `t:section_ref/0` (id and slug), read in the same statement.

  All inputs are read in a single SQL statement, so they come from one consistent snapshot.
  Publish commits a publication together with its preview job, and a job is marked
  complete only after its update commits and the section caches are cleared, so the
  result never reports a transient state as failed, nor as ready before Learn can read
  the new content. It does not depend on retained job history.
  """
  @spec status(integer()) :: status()
  def status(project_id), do: elem(readiness(project_id, true), 0)

  defp readiness(project_id, include_reset?) do
    %{rows: [[latest_id, section_id, section_slug, section_publication_id, live_job?]]} =
      Repo.query!(
        """
        SELECT
          latest.id,
          s.id,
          s.slug,
          spp.publication_id,
          EXISTS (
            SELECT 1 FROM oban_jobs j
            WHERE j.worker = $2
              AND j.args @> jsonb_build_object('project_id', $1::bigint)
              AND CASE j.args->>'mode'
                WHEN 'ensure' THEN s.id IS NULL
                WHEN 'sync' THEN s.id IS NOT NULL AND
                  j.args @> jsonb_build_object('publication_id', latest.id)
                WHEN 'reset' THEN $4::boolean AND s.id IS NOT NULL AND
                  j.args @> jsonb_build_object('section_id', s.id)
                ELSE false
              END
              AND (j.state IN ('available', 'scheduled', 'retryable')
                   OR (j.state = 'executing'
                       AND j.attempted_at > (now() AT TIME ZONE 'utc') - make_interval(mins => $3)))
          )
        FROM (SELECT 1) AS one
        LEFT JOIN LATERAL (
          SELECT p.id FROM publications p
          WHERE p.project_id = $1 AND p.published IS NOT NULL
          ORDER BY p.published DESC, p.id DESC LIMIT 1
        ) latest ON true
        LEFT JOIN sections s
          ON s.base_project_id = $1 AND s.type = 'preview' AND s.status = 'active'
        LEFT JOIN sections_projects_publications spp
          ON spp.section_id = s.id AND spp.project_id = $1
        """,
        [project_id, inspect(Worker), executing_cutoff_minutes(), include_reset?]
      )

    section = section_id && %{id: section_id, slug: section_slug}

    status =
      cond do
        is_nil(latest_id) -> :unpublished
        live_job? -> {:updating, section}
        section_id && section_publication_id == latest_id -> {:ready, section}
        true -> {:failed, section}
      end

    {status, latest_id}
  end

  @doc """
  Brings the project's preview section to the latest publication. Called by the worker.

  Worker modes create a missing preview, sync an existing preview for the specified
  publication, or reset the specified failed section. The unscoped `:ensure` and
  `:sync` modes resolve the latest publication directly. Runs in one transaction under
  a per-project advisory lock, resolving state after the lock is held. When another run holds the
  lock it returns `{:error, :locked}` at once instead of waiting, so the worker can snooze
  without occupying a queue slot. Any failure rolls back the whole transaction, leaving
  the section unchanged.

  Returns `{:ok, outcome}` where outcome is `{:created, section}`, `{:updated, section}`,
  `:up_to_date`, `:no_section`, `:unpublished` or `:obsolete`; or `{:error, reason}`.
  """
  @spec bring_up_to_date(integer(), :ensure | :sync | :create | {:sync | :reset, integer()}) ::
          {:ok, term()} | {:error, term()}
  def bring_up_to_date(project_id, mode) do
    result =
      Repo.transaction(fn ->
        case Repo.query!("SELECT pg_try_advisory_xact_lock($1, $2)", [@lock_namespace, project_id]) do
          %{rows: [[true]]} -> bring_up_to_date_locked(project_id, mode)
          %{rows: [[false]]} -> {:error, :locked}
        end
        |> case do
          {:error, reason} -> Repo.rollback(reason)
          outcome -> outcome
        end
      end)

    case result do
      {:ok, {:updated, section, publication}} ->
        finish_update(section, publication)
        {:ok, {:updated, section}}

      other ->
        other
    end
  end

  defp bring_up_to_date_locked(project_id, {:reset, section_id}) do
    # The lock serializes resets, including an executing job racing with a duplicate.
    # Only independent creation or sync work can make a reset ineligible here.
    case readiness(project_id, false) do
      {{:failed, %{id: ^section_id}}, publication_id} ->
        with %Project{} = project <- Repo.get_by(Project, id: project_id, status: :active),
             {:ok, _retired} <- retire_section(Repo.get!(Section, section_id)) do
          create_section(project, Repo.get!(Publication, publication_id))
        else
          nil -> :obsolete
          {:error, _} = error -> error
        end

      _ ->
        :obsolete
    end
  end

  defp bring_up_to_date_locked(project_id, mode) do
    case {latest_publication(project_id), current_section(project_id), mode} do
      {nil, _section, _mode} ->
        :unpublished

      {latest, nil, mode} when mode in [:create, :ensure] ->
        create_section(Repo.get!(Project, project_id), latest)

      {_latest, _section, :create} ->
        :obsolete

      {%{id: latest_id} = latest, section, {:sync, latest_id}} when not is_nil(section) ->
        update_section(section, project_id, latest)

      {_latest, _section, {:sync, _publication_id}} ->
        :obsolete

      {_latest, nil, :sync} ->
        :no_section

      {latest, section, mode} when mode in [:ensure, :sync] ->
        update_section(section, project_id, latest)
    end
  end

  @doc """
  Minutes after which an `executing` preview job is considered orphaned.
  """
  @spec executing_cutoff_minutes() :: pos_integer()
  def executing_cutoff_minutes, do: Worker.timeout_minutes() + @executing_margin_minutes

  # Mirrors `Oli.Publishing.get_latest_published_publication_by_slug/1` by project id.
  defp latest_publication(project_id) do
    from(p in Publication,
      where: p.project_id == ^project_id and not is_nil(p.published),
      order_by: [desc: p.published, desc: p.id],
      limit: 1
    )
    |> Repo.one()
  end

  # Builds the preview section from the publication with the same projection steps used
  # when creating a course section from a publication. Settings that do not apply to a
  # preview (enrollment, payment, schedule, required survey, LMS) are left off.
  defp create_section(%Project{} = project, publication) do
    attrs = %{
      title: project.title,
      description: project.description,
      base_project_id: project.id,
      context_id: UUID.uuid4(),
      customizations: project.customizations && Map.from_struct(project.customizations),
      analytics_version: :v2,
      welcome_title: project.welcome_title,
      encouraging_subtitle: project.encouraging_subtitle,
      registration_open: false,
      requires_enrollment: true
    }

    with {:ok, section} <-
           Sections.create_section_from_source(attrs, project, %Section{type: :preview}),
         {:ok, section} <- Sections.create_section_resources(section, publication),
         {:ok, _} <- SectionResourceMigration.migrate(section.id),
         {:ok, _} <-
           PlatformExternalTools.initialize_section_deep_links(section.id, publication.id),
         {:ok, _} <- Sections.rebuild_contained_pages(section),
         {:ok, _} <- Sections.rebuild_contained_objectives(section) do
      {:created, PostProcessing.apply(section, :all)}
    end
  end

  # Updates the section only when it does not already pin the latest publication. The
  # current publication is read after locking the section so it cannot change underneath.
  defp update_section(section, project_id, latest) do
    SectionResourceMigration.lock_section!(section.id)
    current = Sections.get_current_publication(section.id, project_id)

    if current.id == latest.id do
      :up_to_date
    else
      case Updates.apply_in_transaction(section, project_id, current, latest) do
        {:ok, updated} -> {:updated, updated, latest}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  # Clears the section caches and broadcasts completion once the update has committed.
  defp finish_update(section, publication) do
    SectionCache.clear(section.slug)
    DepotCoordinator.clear_synchronously(SectionResourceDepot.depot_desc(), section.id)
    Broadcaster.broadcast_update_progress(section.id, publication.id, :complete)
  end

  # `Oli.Delivery.Sections.Audited.delete_section/2` owns its transaction, so it cannot run
  # inside the one that retires the failed section and builds its replacement.
  defp retire_section(section) do
    with {:ok, retired} <- section |> Section.changeset(%{status: :deleted}) |> Repo.update() do
      SectionCache.clear(retired.slug, [:ordered_container_labels])
      {:ok, retired}
    end
  end
end
