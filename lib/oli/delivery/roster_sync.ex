defmodule Oli.Delivery.RosterSync do
  @moduledoc "Headless request, review and approval of full LTI course roster synchronizations."
  import Ecto.Query

  import Oli.Delivery.Enrollments,
    only: [actor_key: 1, requester_key: 1, independent_reviewer?: 2]

  alias Oli.Accounts
  alias Oli.Accounts.{Author, User}
  alias Oli.Delivery.RosterSync.{Run, Store, Worker}
  alias Oli.Delivery.Sections.{Enrollment, RoleDesignation, Section}
  alias Oli.Lti.NRPS.Client
  alias Oli.Repo

  @doc "Returns `:ok` when the authorized section can synchronize or an error explaining why."
  @spec availability(%Author{} | %User{} | nil, pos_integer()) ::
          :ok | {:error, :unauthorized | :scope_changed | :unavailable}
  def availability(actor, section_id) do
    with {:ok, section} <- authorized(actor, section_id), do: scope(section)
  end

  @doc "Returns capability, current enrollment counts and durable recent outcomes for the section."
  def summary(actor, section_id) do
    with {:ok, section} <- authorized(actor, section_id) do
      counts =
        Repo.all(
          from e in Enrollment,
            where: e.section_id == ^section_id,
            group_by: e.status,
            select: {e.status, count(e.id)}
        )
        |> Map.new()

      recent = from r in Run, where: r.section_id == ^section_id, order_by: [desc: r.id], limit: 1

      capability = scope(section)

      [open, latest, latest_success] =
        present_runs(actor, section, [
          open_run(section_id),
          Repo.one(recent),
          Repo.one(where(recent, [r], r.status == :completed))
        ])

      {:ok,
       %{
         can_request?: capability == :ok and is_nil(open),
         active: Map.get(counts, :enrolled, 0),
         unenrolled: Map.get(counts, :unenrolled, 0),
         capability: capability,
         course: section.title,
         lms: section.lti_1p3_deployment && section.lti_1p3_deployment.registration.issuer,
         context_id: section.context_id,
         open: open,
         latest: latest,
         latest_success: latest_success
       }}
    end
  end

  @doc "Queues a full retrieval, or returns the already-open run for the section."
  def request(actor, section_id) do
    result =
      Repo.transact(fn ->
        with {:ok, section} <- authorized(actor, section_id, true, :request_roster_sync),
             :ok <- scope(section) do
          case open_run(section_id) do
            nil ->
              run =
                Repo.insert!(%Run{
                  section_id: section.id,
                  binding: scope_fingerprint(section),
                  requester: requester_key(actor)
                })

              enqueue!(run)
              record_sync(actor, :roster_sync_requested, section, run)

            run ->
              {:ok, run}
          end
        end
      end)

    notify_result(result)
  end

  @doc "Loads a single run and the current actor's permissions."
  def get_run(actor, section_id, id) do
    with {:ok, section} <- authorized(actor, section_id),
         {:ok, run} <- find_run(section.id, id) do
      [detail] = present_runs(actor, section, [run])
      {:ok, detail}
    end
  end

  @doc "Pages through run history. The last row has a cursor only when another page exists."
  def list_runs(actor, section_id, opts \\ []) do
    scope = {:history, section_id}

    with {:ok, section} <- authorized(actor, section_id),
         {:ok, limit} <- page_size(opts),
         {:ok, cursor} <- read_cursor(opts, scope) do
      query =
        from r in Run,
          where: r.section_id == ^section.id,
          limit: ^(limit + 1)

      query =
        case cursor do
          nil ->
            order_by(query, [r], desc: r.inserted_at, desc: r.id)

          {:previous, {time, id}} ->
            from r in query,
              where: r.inserted_at > ^time or (r.inserted_at == ^time and r.id > ^id),
              order_by: [asc: r.inserted_at, asc: r.id]

          {:next, {time, id}} ->
            from r in query,
              where: r.inserted_at < ^time or (r.inserted_at == ^time and r.id < ^id),
              order_by: [desc: r.inserted_at, desc: r.id]
        end

      rows = present_runs(actor, section, Repo.all(query))
      {:ok, finish_page(rows, limit, scope, cursor, &{&1.inserted_at, &1.id})}
    end
  end

  @doc "Pages through proposed or committed changes, with a cursor only when more rows match."
  def list_changes(actor, section_id, id, opts \\ []) do
    result =
      Repo.transact(fn ->
        with {:ok, section} <- authorized(actor, section_id),
             {:ok, run} <- find_run(section.id, id, true),
             {:ok, limit} <- page_size(opts),
             scope = {:changes, section.id, run.id, run.status, run.preview_ref, opts[:outcome]},
             {:ok, cursor} <- read_cursor(opts, scope) do
          # A reviewer can commit between loading the header and loading its rows.
          if opts[:status] && opts[:status] != run.status, do: Repo.rollback(:stale_preview)

          case run.status do
            :awaiting_confirmation ->
              with :ok <- current_preview(section, run),
                   true <- is_nil(opts[:preview_ref]) or opts[:preview_ref] == run.preview_ref do
                if Store.preview_current?(section, run) do
                  query =
                    from p in "roster_sync_preview_rows",
                      where: p.run_id == ^run.id and p.preview_ref == ^run.preview_ref,
                      select: %{
                        id: p.id,
                        user_id: p.user_id,
                        enrollment_id: p.enrollment_id,
                        name: p.name,
                        outcome: p.outcome,
                        reason: p.reason,
                        before: p.before,
                        after: p.after,
                        unmapped?: p.unmapped,
                        preview_ref: p.preview_ref
                      }

                  changes_page(query, cursor, opts[:outcome], limit, scope)
                else
                  {:ok, {:invalidated, update!(run, reason: "stale_preview")}}
                end
              else
                false -> {:error, :stale_preview}
                error -> error
              end

            :completed ->
              query =
                from t in "enrollment_transitions",
                  join: e in Enrollment,
                  on: e.id == t.enrollment_id,
                  join: u in User,
                  on: e.user_id == u.id,
                  where: e.section_id == ^section_id and t.run_id == ^id,
                  select: %{
                    id: t.id,
                    user_id: u.id,
                    name: u.name,
                    enrollment_id: e.id,
                    outcome: t.outcome,
                    reason: t.reason,
                    before: t.before,
                    after: t.after
                  }

              changes_page(query, cursor, opts[:outcome], limit, scope)

            _ ->
              {:ok, []}
          end
        end
      end)

    case result do
      {:ok, {:invalidated, run}} ->
        notify(run)
        {:error, :stale_preview}

      other ->
        other
    end
  end

  defp record_sync(actor, event, section, run) do
    context = Oli.Auditing.Context.for_actor(actor, source: :ui)

    with :ok <-
           Oli.Delivery.Sections.Audited.record_roster_sync(context, event, section, run.id) do
      {:ok, run}
    end
  end

  defp changes_page(query, cursor, outcome, limit, scope) do
    query = if outcome, do: where(query, [t], t.outcome == ^outcome), else: query

    query =
      case cursor do
        nil -> order_by(query, [t], asc: t.id)
        {:next, id} -> from t in query, where: t.id > ^id, order_by: [asc: t.id]
        {:previous, id} -> from t in query, where: t.id < ^id, order_by: [desc: t.id]
      end

    rows = Repo.all(limit(query, ^(limit + 1)))
    {:ok, finish_page(rows, limit, scope, cursor, & &1.id)}
  end

  @doc "Approves only the displayed preview and queues application atomically."
  def confirm(actor, section_id, %{run_id: id, preview_ref: ref}) when is_binary(ref) do
    result =
      Repo.transact(fn ->
        with {:ok, section, actor} <-
               authorized_actor(actor, section_id, true, :approve_roster_sync),
             {:ok, run} <- find_run(section.id, id, true) do
          cond do
            run.preview_ref != ref ->
              {:error, :stale_preview}

            run.approver && run.status in [:queued, :running, :completed] ->
              {:ok, run}

            run.status != :awaiting_confirmation ->
              {:error, :not_reviewable}

            true ->
              case current_preview(section, run) do
                {:error, :stale_preview} ->
                  {:ok, {:refresh, refresh!(run)}}

                :ok ->
                  with :ok <- reviewer(actor, section, run) do
                    run = update!(run, approver: actor_key(actor), step: :apply, status: :queued)
                    enqueue!(run)
                    record_sync(actor, :roster_sync_approved, section, run)
                  end

                error ->
                  error
              end
          end
        end
      end)

    case result do
      {:ok, {:refresh, run}} ->
        notify(run)
        {:error, :stale_preview}

      other ->
        notify_result(other)
    end
  end

  def confirm(_, _, _), do: {:error, :stale_preview}

  @doc "Queues retrieval for the exact stale preview shown to a reviewer. Approval is always separate."
  def refresh_preview(actor, section_id, %{run_id: id, preview_ref: ref}) when is_binary(ref) do
    result =
      Repo.transact(fn ->
        with {:ok, section} <- authorized(actor, section_id, true, :request_roster_sync),
             {:ok, run} <- find_run(section_id, id, true) do
          case {run.status, run.preview_ref} do
            {:awaiting_confirmation, ^ref} ->
              case current_preview(section, run) do
                {:error, :stale_preview} -> {:ok, refresh!(run)}
                :ok -> {:error, :not_stale}
                error -> error
              end

            _ ->
              {:error, :stale_preview}
          end
        end
      end)

    notify_result(result)
  end

  def refresh_preview(_, _, _), do: {:error, :stale_preview}

  @doc "Subscribes to committed section invalidations. Read run data through the authorized API."
  def subscribe(actor, section_id) do
    with {:ok, _} <- authorized(actor, section_id),
         do: Phoenix.PubSub.subscribe(Oli.PubSub, "roster_sync:#{section_id}")
  end

  @doc false
  def authorized(actor, section_id, lock \\ false, action \\ :read_roster_sync) do
    with {:ok, section, _} <- authorized_actor(actor, section_id, lock, action),
         do: {:ok, section}
  end

  defp authorized_actor(actor, section_id, lock, action) do
    query = from s in Section, where: s.id == ^section_id
    query = if lock, do: lock(query, "FOR UPDATE"), else: query
    section = Repo.one(query) |> Repo.preload(lti_1p3_deployment: :registration)

    actor = current_actor(actor)

    if section && section.status == :active && RoleDesignation.lti?(section) &&
         manager?(actor, section, action),
       do: {:ok, section, actor},
       else: {:error, :unauthorized}
  end

  defp current_actor(%Author{id: id}), do: Accounts.get_author(id)
  defp current_actor(%User{id: id}), do: Repo.get(User, id)
  defp current_actor(_), do: nil

  defp manager?(%Author{locked_at: nil} = actor, section, action),
    do: Oli.Delivery.AuthorizationPolicy.access(actor, action, section)

  defp manager?(%User{is_preview: false, hidden: false, locked_at: nil} = actor, section, action),
    do: Oli.Delivery.AuthorizationPolicy.access(actor, action, section)

  defp manager?(_, _, _), do: false

  @doc false
  def scope(section) do
    deployment = section.lti_1p3_deployment

    policy =
      Map.get(Application.get_env(:oli, :roster_sync_scopes, %{}), to_string(section.id), %{})

    with true <-
           section.nrps_enabled and not is_nil(deployment) and not is_nil(section.context_id),
         true <- deployment.institution_id == section.institution_id,
         :ok <- check_authority(section),
         %{"deployment_id" => dep, "context_id" => context, "endpoint" => url} <- policy,
         true <-
           dep == deployment.id and context == section.context_id and
             url == section.nrps_context_memberships_url,
         {:ok, _} <- Client.endpoint(url),
         false <-
           Repo.exists?(
             from s in Section,
               where:
                 s.id != ^section.id and s.status == :active and s.context_id == ^context and
                   s.lti_1p3_deployment_id == ^dep
           ),
         {_, _, %{id: ^dep}} <-
           Oli.Institutions.get_institution_registration_deployment(
             deployment.registration.issuer,
             deployment.registration.client_id,
             deployment.deployment_id
           ) do
      :ok
    else
      {:error, :scope_changed} = error -> error
      _ -> {:error, :unavailable}
    end
  end

  defp check_authority(%{roster_authority: nil}), do: :ok

  defp check_authority(section) do
    if Oli.Lti.LmsIdentity.authority(section) == section.roster_authority,
      do: :ok,
      else: {:error, :scope_changed}
  end

  @doc false
  def scope_fingerprint(section) do
    d = section.lti_1p3_deployment

    digest(
      {section.institution_id, d.id, d.deployment_id, d.registration_id, d.registration.issuer,
       d.registration.client_id, section.context_id, section.nrps_context_memberships_url}
    )
  end

  @doc false
  def digest(value),
    do:
      :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
      |> Base.url_encode64(padding: false)

  @doc false
  def preview_ref(section, run, plan, expiry) do
    plan =
      Map.update!(plan, :changes, fn changes -> Enum.map(changes, &Map.drop(&1, [:name])) end)

    digest(
      {1, run.id, run.attempt, run.binding, section.roster_version, section.uses_facilitator,
       expiry, plan}
    )
  end

  @doc "Checks approval safeguards for a preview that has passed `current_preview/2`."
  def reviewer(actor, section, run) do
    case run.reason do
      "last_manager" ->
        {:error, :last_manager}

      reason when reason in ["self_demotion", "empty_roster"] ->
        admin =
          Oli.Delivery.AuthorizationPolicy.access(
            actor,
            :approve_high_impact_roster_sync,
            section
          )

        if admin and independent_reviewer?(actor, run.requester),
          do: :ok,
          else: {:error, :independent_admin_required}

      _ ->
        :ok
    end
  end

  @doc false
  def current_preview(section, run) do
    cond do
      scope(section) != :ok or run.binding != scope_fingerprint(section) ->
        {:error, :scope_changed}

      DateTime.compare(DateTime.utc_now(), run.expires_at) != :lt ->
        {:error, :preview_expired}

      run.reason == "stale_preview" or section.roster_version != run.version ->
        {:error, :stale_preview}

      true ->
        :ok
    end
  end

  # Resolve actors in batches even when a history page spans both account types.
  defp present_runs(actor, section, runs) do
    distinct = runs |> Enum.reject(&is_nil/1) |> Enum.uniq_by(& &1.id)
    keys = Enum.flat_map(distinct, &[&1.requester, &1.approver])
    names = Map.merge(actor_names(keys, "user", User), actor_names(keys, "author", Author))
    views = Map.new(distinct, &{&1.id, present(actor, section, &1, names)})
    Enum.map(runs, fn run -> run && views[run.id] end)
  end

  defp actor_names(keys, type, schema) do
    ids = for %{^type => id} <- keys, do: id

    actors =
      from a in schema, where: a.id in ^ids, select: {a.id, a.name, a.given_name, a.family_name}

    Map.new(Repo.all(actors), fn {id, name, given, family} ->
      label =
        if name in [nil, ""],
          do: Enum.join(Enum.reject([given, family], &is_nil/1), " "),
          else: name

      {%{type => id}, String.trim(label)}
    end)
  end

  defp actor_label(nil, _), do: nil

  defp actor_label(key, names) do
    key = Map.take(key, ["user", "author"])

    case Map.get(names, key, "") do
      "" ->
        [{type, id}] = Map.to_list(key)
        "#{String.capitalize(type)} ##{id}"

      label ->
        label
    end
  end

  defp present(actor, section, run, names) do
    approval =
      if run.status == :awaiting_confirmation do
        with :ok <- current_preview(section, run), do: reviewer(actor, section, run)
      else
        {:error, :not_reviewable}
      end

    run
    |> Map.from_struct()
    |> Map.drop([:__meta__, :section, :binding])
    |> Map.put(:requester, Map.take(run.requester, ["user", "author"]))
    |> Map.put(:requester_label, actor_label(run.requester, names))
    |> Map.put(:approver_label, actor_label(run.approver, names))
    |> Map.put(
      :can_inspect?,
      run.status == :completed or
        (run.status == :awaiting_confirmation and
           approval not in [
             {:error, :preview_expired},
             {:error, :scope_changed},
             {:error, :stale_preview}
           ])
    )
    |> Map.put(:can_refresh?, approval == {:error, :stale_preview})
    |> Map.put(:can_confirm?, approval == :ok)
    |> Map.put(:approval, approval)
    |> Map.put(
      :committed_changes,
      case run.status do
        :completed ->
          Enum.sum(
            for key <- ~w(new reactivated unenrolled updated), do: Map.get(run.counts, key, 0)
          )

        _ ->
          0
      end
    )
  end

  defp page_size(opts) do
    limit = Keyword.get(opts, :limit, 50)
    if is_integer(limit) and limit in 1..200, do: {:ok, limit}, else: {:error, :invalid_page}
  end

  defp read_cursor(opts, scope) do
    case opts[:cursor] do
      nil ->
        {:ok, nil}

      token when is_binary(token) and byte_size(token) < 2048 ->
        case Phoenix.Token.verify(OliWeb.Endpoint, "roster-sync-page", token, max_age: 86_400) do
          {:ok, {^scope, {direction, _} = cursor}} when direction in [:next, :previous] ->
            {:ok, cursor}

          _ ->
            {:error, :invalid_page}
        end

      _ ->
        {:error, :invalid_page}
    end
  end

  defp finish_page(rows, limit, scope, cursor, position) do
    {page, extra} = Enum.split(rows, limit)
    reverse? = match?({:previous, _}, cursor)
    page = if reverse?, do: Enum.reverse(page), else: page
    more? = extra != []
    previous? = if reverse?, do: more?, else: cursor != nil
    next? = if reverse?, do: true, else: more?

    page
    |> put_cursor(previous?, 0, :previous_cursor, :previous, scope, position)
    |> put_cursor(next?, -1, :cursor, :next, scope, position)
  end

  defp put_cursor(page, false, _, _, _, _, _), do: page

  defp put_cursor(page, true, index, key, direction, scope, position) do
    List.update_at(page, index, fn row ->
      token =
        Phoenix.Token.sign(
          OliWeb.Endpoint,
          "roster-sync-page",
          {scope, {direction, position.(row)}}
        )

      Map.put(row, key, token)
    end)
  end

  @doc false
  def find_run(section_id, id, lock \\ false) do
    query = from r in Run, where: r.section_id == ^section_id and r.id == ^id

    case Repo.one(if lock, do: lock(query, "FOR UPDATE"), else: query) do
      nil -> {:error, :not_found}
      run -> {:ok, run}
    end
  end

  defp open_run(section_id),
    do:
      Repo.one(
        from r in Run, where: r.section_id == ^section_id and r.status in ^Run.open_statuses()
      )

  @doc false
  def actor(%{"author" => id}), do: Accounts.get_author(id)
  def actor(%{"user" => id}), do: Repo.get(User, id)
  def actor(_), do: nil

  @doc false
  def update!(run, attrs), do: run |> Ecto.Changeset.change(attrs) |> Repo.update!()

  @doc false
  def refresh!(run) do
    run =
      update!(run,
        status: :queued,
        step: :retrieve,
        job_generation: run.job_generation + 1,
        preview_ref: nil,
        approver: nil,
        expires_at: nil,
        retry_at: nil,
        reason: nil,
        pages: 0,
        retrieved: 0,
        counts: %{}
      )

    enqueue!(run)
    run
  end

  defp enqueue!(run),
    do:
      Oban.insert!(
        Worker.new(%{
          id: run.id,
          section_id: run.section_id,
          step: run.step,
          generation: run.job_generation,
          ref: run.preview_ref
        })
      )

  @doc false
  def notify(run) do
    Phoenix.PubSub.broadcast(
      Oli.PubSub,
      "roster_sync:#{run.section_id}",
      {:roster_sync_updated, run.section_id, run.id}
    )

    :telemetry.execute(
      [:oli, :roster_sync, :run],
      %{count: 1, pages: run.pages, members: run.retrieved},
      %{status: run.status, step: run.step}
    )
  end

  defp notify_result({:ok, run} = result) do
    notify(run)
    result
  end

  defp notify_result(error), do: error
end
