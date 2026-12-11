defmodule Oli.Authoring.Audited do
  @moduledoc """
  Application boundary for audited authoring commands: project lifecycle, collaborators,
  project settings, and content and media removal.

  Each command writes its change and its events in one transaction. A project's owner is the
  author who creates, copies, or imports it, and is recorded as the affected author of the
  creation event; ownership never changes afterwards. Collaborator changes record
  `project_collaborator_changed` with the collaborator as the affected author and the `status`
  and `role` before and after.

  Project settings commands record `project_settings_changed` with the fields that changed, and
  record nothing when no field changed. Each settings form passes the fields it edits; any other
  key returns `{:error, :protected}`. The trigger switch records `activation_settings_changed`.

  Alternatives group changes record `project_settings_changed` with the group's title, strategy,
  and options before and after. Page notes settings record `notes_settings_changed`, per page
  or once for the whole project.

  Page saves record the settings, objectives, DOT settings, and triggers they change, and the
  activities whose references they remove; activity saves record their objectives and triggers.
  Saving only content text records nothing. Learning objective commands record
  `learning_objectives_changed` for each objective they create, edit, delete, or relink. Page
  options record their settings; curriculum moves record `curriculum_changed` per container.

  Removing a page, container, activity, alternatives group, or bibliography entry records
  `authoring_content_removed` (`bank_question_deleted` for a banked activity) with the previous
  and resulting revisions; a curriculum removal also records `curriculum_changed` for the
  container it left. Deleting media records `media_deleted` per item. Content that was already
  deleted records nothing.

  Commands do not authorize the actor; callers keep their existing authorization. Checks that
  lived in the migrated functions (the owner cannot be removed, only project authors upgrade
  the learning model) run inside the transaction.

  This module validates arguments and documents each command; the private modules under
  `Oli.Authoring.Audited` implement them, one per section below.
  """

  # This configuration makes CI fail when code outside this boundary references its private
  # modules, which hold the raw writes. It does not detect writes made through other public
  # functions or directly through the Repo.
  # Generic revision writers (`Resources.update_revision/2`, `ChangeTracker.track_revision/3`)
  # stay public; see the PR-04 design ("Generic revision writers stay public").
  # Keep the boundary top-level and never export internal modules. Outgoing checks are off
  # because this boundary calls into Oli, which depends on it; incoming checks stay on.
  use Boundary, top_level?: true, exports: [], check: [out: false]

  alias Ecto.Multi
  alias Oli.Accounts.Author
  alias Oli.Auditing.Context

  alias Oli.Authoring.Audited.{
    Activities,
    Alternatives,
    Collaborators,
    Content,
    Curriculum,
    Discussions,
    History,
    Imports,
    LearningParameters,
    Objectives,
    Pages,
    Projects,
    Repair,
    Settings
  }

  alias Oli.Authoring.Authors.AuthorProject
  alias Oli.Authoring.Course.Project
  alias Oli.Repo
  alias Oli.Resources.Collaboration.CollabSpaceConfig
  alias Oli.Resources.Revision

  @type command_error ::
          :invalid_request | :not_found | :nested_transaction | :protected | term()

  ## Projects

  @doc """
  Creates a project titled `title` owned by `author`, with its root container and initial
  working publication, and records `project_created`.

  Options:

    * `:learning_model_version` - defaults to `:lkt_aoa`, the application default.
    * `:lo_well_formed` - sets the trusted learning-objective flag instead of the schema default.

  Only trusted setup (Scenarios) passes options.

  Returns the same map as before (`:project`, `:resource_revision`, `:publication`, ...).
  """
  @spec create_project(Context.t(), String.t(), %Author{}, map(), keyword()) ::
          {:ok, map()} | {:error, command_error()}
  def create_project(context, title, author, attrs \\ %{}, opts \\ [])

  def create_project(%Context{} = context, title, %Author{} = author, attrs, opts)
      when is_map(attrs) do
    Projects.create_project(context, title, author, attrs, opts)
  end

  def create_project(_context, _title, _author, _attrs, _opts), do: {:error, :invalid_request}

  @doc """
  Creates the project of an imported course archive with its validated learning model and
  records `project_imported`. Runs inside the archive ingest transaction, so a failed import
  rolls the project and its event back.
  """
  @spec import_project(Context.t(), String.t(), %Author{}, :naive | :lkt_aoa, map()) ::
          {:ok, map()} | {:error, command_error()}
  def import_project(
        %Context{} = context,
        title,
        %Author{} = author,
        learning_model_version,
        attrs
      )
      when learning_model_version in [:naive, :lkt_aoa] and is_map(attrs) do
    Projects.import_project(context, title, author, learning_model_version, attrs)
  end

  def import_project(_context, _title, _author, _learning_model_version, _attrs),
    do: {:error, :invalid_request}

  @doc """
  Copies the project with `project_slug` for `author`, who becomes the owner of the copy, and
  records `project_duplicated` with the source project, copied LTI grants, and copied activity
  registration statuses.

  Options: `:author_in_project_title` appends the author's email to the title instead of
  " Copy", as before.
  """
  @spec duplicate_project(Context.t(), String.t(), %Author{}, keyword()) ::
          {:ok, %Project{}} | {:error, command_error()}
  def duplicate_project(context, project_slug, author, opts \\ [])

  def duplicate_project(%Context{} = context, project_slug, %Author{} = author, opts)
      when is_binary(project_slug) do
    Projects.duplicate_project(context, project_slug, author, opts)
  end

  def duplicate_project(_context, _project_slug, _author, _opts), do: {:error, :invalid_request}

  @doc """
  Marks the project with ID `project_id` deleted and records `project_deleted`. A project that
  is already deleted returns it unchanged, without an event.
  """
  @spec delete_project(Context.t(), pos_integer()) ::
          {:ok, %Project{}} | {:error, command_error()}
  def delete_project(%Context{} = context, project_id) when is_integer(project_id),
    do: Projects.delete_project(context, project_id)

  def delete_project(_context, _project_id), do: {:error, :invalid_request}

  @doc """
  Records `project_deleted` for `project`, which the caller removes permanently in its own
  transaction: the end-to-end automation teardown deletes its disposable projects with their
  rows. Call it inside that transaction, so the deletion and its event commit together. The
  event keeps the project's identity after its rows are gone.
  """
  @spec record_project_teardown(Context.t(), %Project{}) :: :ok | {:error, command_error()}
  def record_project_teardown(%Context{} = context, %Project{} = project),
    do: Projects.record_teardown(context, project)

  def record_project_teardown(_context, _project), do: {:error, :invalid_request}

  ## Project settings

  @doc """
  Updates the settings of the project with ID `project_id` from `attrs` and records
  `project_settings_changed` with the fields that changed.

  `allowed` lists the fields the calling form edits; a key of `attrs` outside it returns
  `{:error, :protected}` and writes nothing. Keys may be atoms or strings, as forms send them.
  `attributes` is merged into the persisted embed, so omitted attribute fields keep their
  values. An update that changes nothing records no event.
  """
  @spec update_project_settings(Context.t(), pos_integer(), map(), [atom()]) ::
          {:ok, %Project{}} | {:error, command_error()}
  def update_project_settings(%Context{} = context, project_id, attrs, allowed)
      when is_integer(project_id) and is_map(attrs) and is_list(allowed) do
    Settings.update_project_settings(context, project_id, attrs, allowed)
  end

  def update_project_settings(_context, _project_id, _attrs, _allowed),
    do: {:error, :invalid_request}

  @doc """
  Returns every project field a settings command may write, for callers that edit any setting
  (Scenario directives).
  """
  @spec project_settings_fields() :: [atom()]
  def project_settings_fields, do: Settings.settings_fields()

  @doc """
  Enables activation points (triggers) for the project with ID `project_id` and records
  `activation_settings_changed`. A project that already allows them records nothing.
  """
  @spec enable_triggers(Context.t(), pos_integer()) ::
          {:ok, %Project{}} | {:error, command_error()}
  def enable_triggers(%Context{} = context, project_id) when is_integer(project_id),
    do: Settings.enable_triggers(context, project_id)

  def enable_triggers(_context, _project_id), do: {:error, :invalid_request}

  @doc """
  Moves the project with ID `project_id` and its product templates from the legacy learning model
  to LKT-AOA, and records the change with the number of templates in `blueprint_count`.

  Only an author with access to the project may upgrade (`:not_authorized`); a project that is
  not active or already upgraded returns `:not_upgradable`. Course sections, content, and learner
  proficiency are unchanged.
  """
  @spec upgrade_learning_model(Context.t(), pos_integer()) ::
          {:ok, %Project{}} | {:error, command_error()}
  def upgrade_learning_model(%Context{} = context, project_id) when is_integer(project_id),
    do: Settings.upgrade_learning_model(context, project_id)

  def upgrade_learning_model(_context, _project_id), do: {:error, :invalid_request}

  @doc """
  Creates the survey page that students take before starting the course, links it to the
  project with ID `project_id`, and records the change. Returns the survey revision, or an
  error message when the project already has a survey.
  """
  @spec create_project_survey(Context.t(), pos_integer()) ::
          {:ok, Oli.Resources.Revision.t()} | {:error, command_error()}
  def create_project_survey(%Context{author_id: author_id} = context, project_id)
      when is_integer(project_id) and is_integer(author_id) do
    Settings.create_project_survey(context, project_id)
  end

  def create_project_survey(_context, _project_id), do: {:error, :invalid_request}

  @doc """
  Unlinks and deletes the survey page of the project with ID `project_id`, and records the
  change. Returns an error message when the project has no survey.
  """
  @spec delete_project_survey(Context.t(), pos_integer()) ::
          {:ok, %Project{}} | {:error, command_error()}
  def delete_project_survey(%Context{} = context, project_id) when is_integer(project_id),
    do: Settings.delete_project_survey(context, project_id)

  def delete_project_survey(_context, _project_id), do: {:error, :invalid_request}

  @doc """
  Writes the settings an archive import learns only after creating the project: its custom
  labels and its survey page. The import's `project_imported` event covers them, so no event is
  recorded.

  Accepts only `customizations` and `required_survey_resource_id` (`:protected` otherwise), and
  only inside the transaction of the import that recorded `project_imported` for this project
  under `context` (`:not_importing` otherwise).
  """
  @spec complete_import(Context.t(), %Project{}, map()) ::
          {:ok, %Project{}} | {:error, command_error()}
  def complete_import(%Context{} = context, %Project{} = project, attrs) when is_map(attrs),
    do: Settings.complete_import(context, project, attrs)

  def complete_import(_context, _project, _attrs), do: {:error, :invalid_request}

  ## Page discussions

  @doc """
  Writes the notes configuration `attrs` of the page with `page_slug` as a new working
  revision authored by `author`, and records `notes_settings_changed` with the
  configuration fields that changed and the previous and resulting revisions. A save that
  changes no field still creates the revision, as before, and records nothing.

  Returns the map the page editor expects (`:project`, `:publication`, `:page_resource`,
  `:next_page_revision`).
  """
  @spec update_project_page_discussions(Context.t(), %Project{}, String.t(), map(), %Author{}) ::
          {:ok, map()} | {:error, command_error()}
  def update_project_page_discussions(
        %Context{} = context,
        %Project{} = project,
        page_slug,
        attrs,
        %Author{id: author_id}
      )
      when is_binary(page_slug) and is_map(attrs),
      do: Discussions.update_page(context, project, page_slug, attrs, author_id)

  def update_project_page_discussions(_context, _project, _page_slug, _attrs, _author),
    do: {:error, :invalid_request}

  @doc """
  Writes `config` (a `CollabSpaceConfig`) as the notes configuration of every page in the
  project's working publication, or disables notes on every page with `:disabled`, and records
  one `notes_settings_changed` for the project with the number of pages written.
  Returns that number.
  """
  @spec set_project_discussions(Context.t(), %Project{}, %CollabSpaceConfig{} | :disabled) ::
          {:ok, non_neg_integer()} | {:error, command_error()}
  def set_project_discussions(%Context{} = context, %Project{} = project, :disabled),
    do: Discussions.set_project(context, project, :disabled)

  def set_project_discussions(
        %Context{} = context,
        %Project{} = project,
        %CollabSpaceConfig{} = config
      ),
      do: Discussions.set_project(context, project, config)

  def set_project_discussions(_context, _project, _config), do: {:error, :invalid_request}

  ## Alternatives groups

  @doc """
  Creates an alternatives group in the project with slug `project_slug` and records it as added
  to `alternatives_groups`. `attrs` are the revision attributes (`title`, `content`). Returns the
  group's revision or the editor's error, as before.
  """
  @spec create_alternatives_group(Context.t(), String.t(), %Author{}, map()) ::
          {:ok, Oli.Resources.Revision.t()} | {:error, term()}
  def create_alternatives_group(%Context{} = context, project_slug, %Author{} = author, attrs)
      when is_binary(project_slug) and is_map(attrs),
      do: Alternatives.create_alternatives_group(context, project_slug, author, attrs)

  def create_alternatives_group(_context, _project_slug, _author, _attrs),
    do: {:error, :invalid_request}

  @doc """
  Applies `update` to the alternatives group with resource ID `resource_id` and records the
  group's title, strategy, and options before and after. An update that changes none of them
  records nothing. Returns the new revision or the editor's error, as before.
  """
  @spec edit_alternatives_group(Context.t(), String.t(), pos_integer(), %Author{}, map()) ::
          {:ok, Oli.Resources.Revision.t()} | {:error, term()}
  def edit_alternatives_group(
        %Context{} = context,
        project_slug,
        resource_id,
        %Author{} = author,
        update
      )
      when is_binary(project_slug) and is_map(update),
      do: Alternatives.edit_alternatives_group(context, project_slug, resource_id, author, update)

  def edit_alternatives_group(_context, _project_slug, _resource_id, _author, _update),
    do: {:error, :invalid_request}

  @doc """
  Moves option `option_id` of the group with resource ID `resource_id` (found in `groups`) to
  `drop_index`, and records the new option order. Returns what
  `Oli.Authoring.Editing.AlternativesOptionEditor.move_to/6` returns, as before.
  """
  @spec move_alternatives_option(
          Context.t(),
          String.t(),
          %Author{},
          [map()],
          integer() | String.t(),
          String.t(),
          integer() | String.t()
        ) :: {:ok, [map()], map()} | {:ok, :unchanged} | {:error, term()}
  def move_alternatives_option(
        %Context{} = context,
        project_slug,
        %Author{} = author,
        groups,
        resource_id,
        option_id,
        drop_index
      )
      when is_binary(project_slug) and is_list(groups) do
    Alternatives.move_alternatives_option(
      context,
      project_slug,
      author,
      groups,
      resource_id,
      option_id,
      drop_index
    )
  end

  def move_alternatives_option(
        _context,
        _project_slug,
        _author,
        _groups,
        _resource_id,
        _option_id,
        _drop_index
      ),
      do: {:error, :invalid_request}

  ## Content and media removal

  @doc """
  Removes a page or container from `container` and marks it as deleted, with the activities it
  embeds, and records `authoring_content_removed` with the IDs of those activities, and
  `curriculum_changed` for `container` with its children before and after, as a move does. The
  container is locked with the page and read after the lock, so children that another author
  changed meanwhile are kept. Fails while another author holds the page's lock. Broadcasts the
  container, and the release of the page's lock, after commit.
  """
  @spec remove_from_curriculum(Context.t(), Revision.t(), Project.t(), Author.t(), String.t()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def remove_from_curriculum(
        %Context{} = context,
        %Revision{} = container,
        %Project{} = project,
        %Author{} = author,
        revision_slug
      )
      when is_binary(revision_slug) do
    Content.remove_from_curriculum(context, container, project, author, revision_slug)
  end

  def remove_from_curriculum(_context, _container, _project, _author, _revision_slug),
    do: {:error, :invalid_request}

  @doc """
  Marks a page that belongs to no container as deleted and records `authoring_content_removed`.
  Takes no lock and leaves the page's activities as they are, as before.
  """
  @spec delete_unattached_page(Context.t(), Project.t(), String.t()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def delete_unattached_page(%Context{} = context, %Project{} = project, revision_slug)
      when is_binary(revision_slug) do
    Content.delete_unattached_page(context, project, revision_slug)
  end

  def delete_unattached_page(_context, _project, _revision_slug), do: {:error, :invalid_request}

  @doc """
  Deletes an activity within the lock of `lock_id` and records `bank_question_deleted` for a
  banked activity or `authoring_content_removed` otherwise. Keeps the activity editor's
  results and errors.
  """
  @spec delete_activity(Context.t(), String.t(), term(), term(), Author.t()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def delete_activity(
        %Context{} = context,
        project_slug,
        lock_id,
        activity_id,
        %Author{} = author
      )
      when is_binary(project_slug) do
    Content.delete_activity(context, project_slug, lock_id, activity_id, author)
  end

  def delete_activity(_context, _project_slug, _lock_id, _activity_id, _author),
    do: {:error, :invalid_request}

  @doc """
  Deletes several activities all or nothing, and records one event per activity as
  `delete_activity/5` does, under the same operation.
  """
  @spec delete_activities(Context.t(), String.t(), [term()], Author.t()) ::
          {:ok, term()} | {:error, command_error()}
  def delete_activities(%Context{} = context, project_slug, activity_ids, %Author{} = author)
      when is_binary(project_slug) and is_list(activity_ids) do
    Content.delete_activities(context, project_slug, activity_ids, author)
  end

  def delete_activities(_context, _project_slug, _activity_ids, _author),
    do: {:error, :invalid_request}

  @doc "Deletes an alternatives group and records `authoring_content_removed`."
  @spec delete_alternatives_group(Context.t(), String.t(), pos_integer(), Author.t()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def delete_alternatives_group(%Context{} = context, project_slug, resource_id, author)
      when is_binary(project_slug) do
    Content.delete_alternatives_group(context, project_slug, resource_id, author)
  end

  def delete_alternatives_group(_context, _project_slug, _resource_id, _author),
    do: {:error, :invalid_request}

  @doc "Deletes a bibliography entry and records `authoring_content_removed`."
  @spec delete_bib_entry(Context.t(), String.t(), term(), Author.t()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def delete_bib_entry(%Context{} = context, project_slug, resource_id, author)
      when is_binary(project_slug) do
    Content.delete_bib_entry(context, project_slug, resource_id, author)
  end

  def delete_bib_entry(_context, _project_slug, _resource_id, _author),
    do: {:error, :invalid_request}

  @doc """
  Marks media items as deleted and records one `media_deleted` per item that was not deleted
  yet, scoped to the item's own project. Items are selected by ID only, as before; the stored
  files are kept. Returns the number of selected items.
  """
  @spec delete_media(Context.t(), String.t(), [term()]) ::
          {:ok, non_neg_integer()} | {:error, command_error()}
  def delete_media(%Context{} = context, project_slug, media_ids)
      when is_binary(project_slug) and is_list(media_ids) do
    Content.delete_media(context, project_slug, media_ids)
  end

  def delete_media(_context, _project_slug, _media_ids), do: {:error, :invalid_request}

  ## Page editing

  @doc """
  Saves an edit of the page with `revision_slug` by the author with `author_email`, within the
  lock that author holds, as `Oli.Authoring.Editing.PageEditor` did: `update` holds revision
  attributes as the editors send them (activity references by slug, `"releaseLock"`). Identity,
  placement, and `children` cannot be set by a save: any of them returns `{:error, :protected}`
  and writes nothing. The saving author is the revision's author; an `author_id` in `update` is
  ignored.

  Records what the save changed, compared with the revision read under the lock:

    * `authoring_content_removed` for each activity whose reference was removed (or for the page,
      listing those activities, when the save deletes it);
    * `authoring_settings_changed` for page settings and bank selections (`selection_rules`);
    * `learning_objectives_changed` for attached objectives;
    * `dot_settings_changed` for `ai_enabled`;
    * `activation_settings_changed` for triggers (`triggers`, see `Oli.Auditing.DotPolicy`).

  A save that changes only content text records nothing. Broadcasts the page and the activities
  whose deleted flag changed after commit. Returns the page revision or the editor's error, as
  before.
  """
  @spec edit_page(Context.t(), String.t(), String.t(), String.t(), map()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def edit_page(%Context{} = context, project_slug, revision_slug, author_email, update)
      when is_binary(project_slug) and is_binary(revision_slug) and is_binary(author_email) and
             is_map(update),
      do: Pages.edit_page(context, project_slug, revision_slug, author_email, update)

  def edit_page(_context, _project_slug, _revision_slug, _author_email, _update),
    do: {:error, :invalid_request}

  ## Activity editing

  @doc """
  Saves an edit of the activity with `activity_id`, within the lock `lock_id` (the page that
  embeds it, or the activity itself in the bank) held by the author with `author_email`, as
  `Oli.Authoring.Editing.ActivityEditor` did, including signed LTI selection saves.

  Records what the save changed, compared with the revision read before it:
  `learning_objectives_changed` for the objectives of its parts, `activation_settings_changed`
  for its triggers (`triggers`, see `Oli.Auditing.DotPolicy`). Other content changes record
  nothing. Broadcasts the activity after
  commit. Returns the revision or the editor's error, as before.
  """
  @spec edit_activity(Context.t(), String.t(), term(), term(), String.t(), map()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def edit_activity(
        %Context{} = context,
        project_slug,
        lock_id,
        activity_id,
        author_email,
        update
      )
      when is_binary(project_slug) and is_binary(author_email) and is_map(update),
      do:
        Activities.edit_activity(
          context,
          project_slug,
          lock_id,
          activity_id,
          author_email,
          update
        )

  def edit_activity(_context, _project_slug, _lock_id, _activity_id, _author_email, _update),
    do: {:error, :invalid_request}

  @doc """
  Saves several activity edits within the lock `lock_id`, all or nothing, and records each
  activity's changes as `edit_activity/6` does, under the same operation. Each update names its
  activity in `"resource_id"`.
  """
  @spec edit_activities(Context.t(), String.t(), term(), String.t(), [map()]) ::
          {:ok, [Revision.t()]} | {:error, command_error()}
  def edit_activities(%Context{} = context, project_slug, lock_id, author_email, updates)
      when is_binary(project_slug) and is_binary(author_email) and is_list(updates),
      do: Activities.edit_activities(context, project_slug, lock_id, author_email, updates)

  def edit_activities(_context, _project_slug, _lock_id, _author_email, _updates),
    do: {:error, :invalid_request}

  ## Learning objectives

  @doc """
  Creates a learning objective in `project`, as a sub-objective of the objective with
  `container_slug` when given, and records `learning_objectives_changed` for the new objective
  (its title) and for the parent (its sub-objectives). Returns the editor's result map, as
  before.
  """
  @spec create_objective(Context.t(), map(), Author.t(), Project.t(), String.t() | nil) ::
          {:ok, map()} | {:error, command_error()}
  def create_objective(context, attrs, author, project, container_slug \\ nil)

  def create_objective(
        %Context{} = context,
        attrs,
        %Author{} = author,
        %Project{} = project,
        container_slug
      )
      when is_map(attrs),
      do: Objectives.create_objective(context, attrs, author, project, container_slug)

  def create_objective(_context, _attrs, _author, _project, _container_slug),
    do: {:error, :invalid_request}

  @doc """
  Adds the objective with `slug` as a sub-objective of the objective with `container_slug` and
  records the parent's sub-objectives before and after.
  """
  @spec link_sub_objective(Context.t(), String.t(), String.t(), String.t(), Author.t()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def link_sub_objective(
        %Context{} = context,
        slug,
        container_slug,
        project_slug,
        %Author{} = author
      )
      when is_binary(slug) and is_binary(container_slug) and is_binary(project_slug),
      do: Objectives.link_sub_objective(context, slug, container_slug, project_slug, author)

  def link_sub_objective(_context, _slug, _container_slug, _project_slug, _author),
    do: {:error, :invalid_request}

  @doc """
  Edits the objective with `revision_slug` (its title or sub-objectives) and records what
  changed.
  """
  @spec edit_objective(Context.t(), String.t(), map(), Author.t(), Project.t()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def edit_objective(
        %Context{} = context,
        revision_slug,
        attrs,
        %Author{} = author,
        %Project{} = project
      )
      when is_binary(revision_slug) and is_map(attrs),
      do: Objectives.edit_objective(context, revision_slug, attrs, author, project)

  def edit_objective(_context, _revision_slug, _attrs, _author, _project),
    do: {:error, :invalid_request}

  @doc """
  Marks the objective with `revision_slug` as deleted, removes it from `parent_objective` when
  given, and records both changes. Callers detach it from pages and activities first with
  `detach_objective/4`, as before.
  """
  @spec delete_objective(Context.t(), String.t(), Author.t(), Project.t(), Revision.t() | nil) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def delete_objective(context, revision_slug, author, project, parent_objective \\ nil)

  def delete_objective(
        %Context{} = context,
        revision_slug,
        %Author{} = author,
        %Project{} = project,
        parent_objective
      )
      when is_binary(revision_slug),
      do: Objectives.delete_objective(context, revision_slug, author, project, parent_objective)

  def delete_objective(_context, _revision_slug, _author, _project, _parent_objective),
    do: {:error, :invalid_request}

  @doc """
  Removes a shared sub-objective from one of its parents and records the parent's
  sub-objectives. Refuses to remove its last parent (`:last_association`), as before.
  """
  @spec unlink_sub_objective(
          Context.t(),
          String.t(),
          Author.t(),
          Project.t(),
          Revision.t() | String.t()
        ) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def unlink_sub_objective(
        %Context{} = context,
        revision_slug,
        %Author{} = author,
        %Project{} = project,
        parent
      )
      when is_binary(revision_slug),
      do: Objectives.unlink_sub_objective(context, revision_slug, author, project, parent)

  def unlink_sub_objective(_context, _revision_slug, _author, _project, _parent),
    do: {:error, :invalid_request}

  @doc """
  Deletes an untagged sub-objective with its last parent association and records both changes.
  Refuses tagged or still shared sub-objectives, as before.
  """
  @spec delete_sub_objective(Context.t(), String.t(), Author.t(), Project.t(), String.t()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def delete_sub_objective(
        %Context{} = context,
        revision_slug,
        %Author{} = author,
        %Project{} = project,
        parent_slug
      )
      when is_binary(revision_slug) and is_binary(parent_slug),
      do: Objectives.delete_sub_objective(context, revision_slug, author, project, parent_slug)

  def delete_sub_objective(_context, _revision_slug, _author, _project, _parent_slug),
    do: {:error, :invalid_request}

  @doc """
  Detaches the objective with resource ID `objective_id` from every unlocked page and activity
  that references it. Each detachment is its own page or activity save (`edit_page/5`,
  `edit_activity/6`) and records its own `learning_objectives_changed`; locked resources are
  skipped, as before. Returns `:ok`, or `[]` when nothing references the objective, as before.
  """
  @spec detach_objective(Context.t(), pos_integer(), Project.t(), Author.t()) ::
          :ok | [] | {:error, :invalid_request}
  def detach_objective(
        %Context{} = context,
        objective_id,
        %Project{} = project,
        %Author{} = author
      ),
      do: Objectives.detach_objective(context, objective_id, project, author)

  def detach_objective(_context, _objective_id, _project, _author), do: {:error, :invalid_request}

  ## Page options and curriculum

  @doc """
  Saves the options of the page or container with `revision_slug` from the curriculum options
  modal, as `Oli.Authoring.Editing.ContainerEditor` did: content and objectives are never
  changed, and a page made practice gets no attempt limit. Only the fields the options modal
  edits are accepted: the page settings, `ai_enabled`, `author_id`, `intro_content`,
  `intro_video`, `poster_image`, and `relates_to`; any other key returns `{:error, :protected}`
  and writes nothing. Records `authoring_settings_changed` for the settings and
  `dot_settings_changed` for `ai_enabled`. Broadcasts after commit.
  """
  @spec update_page_options(Context.t(), Project.t(), String.t(), map()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def update_page_options(%Context{} = context, %Project{} = project, revision_slug, change)
      when is_binary(revision_slug) and is_map(change),
      do: Curriculum.update_page_options(context, project, revision_slug, change)

  def update_page_options(_context, _project, _revision_slug, _change),
    do: {:error, :invalid_request}

  @doc """
  Moves `revision` from `old_container` to `new_container` (either may be `nil`, to take it out
  of or put it into the curriculum), all or nothing, and records `curriculum_changed` with the
  children before and after for each container. Moving a deleted page into a container restores
  it, as before. Broadcasts the containers after commit.
  """
  @spec move_curriculum_entry(
          Context.t(),
          Revision.t(),
          Revision.t() | nil,
          Revision.t() | nil,
          Author.t(),
          Project.t()
        ) :: {:ok, Revision.t()} | {:error, command_error()}
  def move_curriculum_entry(
        %Context{} = context,
        %Revision{} = revision,
        old_container,
        new_container,
        %Author{} = author,
        %Project{} = project
      ),
      do:
        Curriculum.move_curriculum_entry(
          context,
          revision,
          old_container,
          new_container,
          author,
          project
        )

  def move_curriculum_entry(_context, _revision, _old, _new, _author, _project),
    do: {:error, :invalid_request}

  @doc """
  Moves the entry with `source_slug` to position `index` of `container` and records the
  container's children before and after. Returns the container's new revision, as before.
  """
  @spec reorder_curriculum_entry(
          Context.t(),
          Revision.t(),
          Project.t(),
          Author.t(),
          String.t(),
          integer()
        ) :: {:ok, Revision.t()} | {:error, command_error()}
  def reorder_curriculum_entry(
        %Context{} = context,
        %Revision{} = container,
        %Project{} = project,
        %Author{} = author,
        source_slug,
        index
      )
      when is_binary(source_slug) and is_integer(index),
      do:
        Curriculum.reorder_curriculum_entry(
          context,
          container,
          project,
          author,
          source_slug,
          index
        )

  def reorder_curriculum_entry(_context, _container, _project, _author, _source_slug, _index),
    do: {:error, :invalid_request}

  ## Imports

  @doc """
  Creates the page of a Google Doc import in `container` from `attrs`, as `Oli.Authoring.Editing.ContainerEditor.add_new/4` does, and
  records `google_doc_imported` in the same transaction with the details `details` returns for
  the new revision. The container update is broadcast only after the transaction commits. A
  failed page creation records nothing; media and activities the import created before stay,
  as before.
  """
  @spec import_google_doc_page(
          Context.t(),
          Project.t(),
          Revision.t(),
          Author.t(),
          map(),
          (Revision.t() -> map())
        ) :: {:ok, Revision.t()} | {:error, command_error()}
  def import_google_doc_page(
        %Context{} = context,
        %Project{} = project,
        %Revision{} = container,
        %Author{} = author,
        attrs,
        details
      )
      when is_map(attrs) and is_function(details, 1),
      do: Imports.import_google_doc_page(context, project, container, author, attrs, details)

  def import_google_doc_page(_context, _project, _container, _author, _attrs, _details),
    do: {:error, :invalid_request}

  @doc """
  Applies one row of the metadata CSV import to the working revision with `revision_slug`:
  sets `duration_minutes`, `poster_image`, `intro_video`, and `intro_content` from `change`
  (other keys are ignored), in place, as the import did. Returns `{:ok, :unchanged}` when the
  revision already has those values; otherwise records `authoring_content_replaced` with
  `reason` `"metadata_csv"` and the duration change. Each row commits on its own, as before.
  """
  @spec import_metadata_row(Context.t(), Project.t(), String.t(), map()) ::
          {:ok, Revision.t() | :unchanged} | {:error, command_error()}
  def import_metadata_row(%Context{} = context, %Project{} = project, revision_slug, change)
      when is_binary(revision_slug) and is_map(change),
      do: Imports.import_metadata_row(context, project, revision_slug, change)

  def import_metadata_row(_context, _project, _revision_slug, _change),
    do: {:error, :invalid_request}

  @doc """
  Imports learning model parameters from CSV `lines` into the project, all or nothing, as
  `Oli.LearningModel.ParameterCsv` did: `author` must be a content administrator with access
  to the project, and each changed resource gets a new revision. Records
  `authoring_content_replaced` with `reason` `"parameter_csv"` for each changed resource.
  Returns the changed and unchanged counts, or a message for the author.
  """
  @spec import_learning_parameters(Context.t(), Project.t(), Author.t(), Enumerable.t()) ::
          {:ok, %{changed: non_neg_integer(), unchanged: non_neg_integer()}}
          | {:error, String.t() | command_error()}
  def import_learning_parameters(
        %Context{} = context,
        %Project{} = project,
        %Author{} = author,
        lines
      ),
      do: LearningParameters.import_learning_parameters(context, project, author, lines)

  def import_learning_parameters(_context, _project, _author, _lines),
    do: {:error, :invalid_request}

  ## Repairs

  @doc """
  Repairs every cross-page shared activity of the project (a `Project` or its slug), as
  `Oli.Authoring.ProjectRepair` did: `actor` must be a system administrator, the plan comes
  from a fresh analysis under durable locks, and each restored activity and each changed page
  commits on its own. Each committed restoration of a deleted activity still referenced by a
  page records `authoring_activity_restored` with the previous and resulting revisions,
  `deleted` changed to `false`, and `reason` `"repair"`. Each committed page records
  `authoring_content_replaced` with the previous and resulting revisions, `reason` `"repair"`,
  and the number of activities copied for it. Restorations and pages that roll back record
  nothing. See `Oli.Authoring.ProjectRepair.analyze_project/3` for `opts`.
  """
  @spec repair_project(Context.t(), Project.t() | String.t(), Author.t(), keyword()) ::
          {:ok, Oli.Authoring.ProjectRepair.RepairResult.t()} | {:error, term()}
  def repair_project(context, project_or_slug, actor, opts \\ [])

  def repair_project(%Context{} = context, project_or_slug, actor, opts) when is_list(opts),
    do: Repair.repair_project(context, project_or_slug, actor, opts)

  def repair_project(_context, _project_or_slug, _actor, _opts), do: {:error, :invalid_request}

  ## Revision history

  @doc """
  Restores the revision with `revision_id` of the resource with `resource_id`: creates a new
  head revision with its content, title, objectives, and scoring settings, as the history view
  did, after clearing any editing lock on the resource. Records `authoring_content_replaced`
  with `reason` `"history_restore"`, the replaced and new revisions, and the changed settings.
  Broadcasts after commit.
  """
  @spec restore_revision(Context.t(), Project.t(), pos_integer(), pos_integer()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def restore_revision(%Context{} = context, %Project{} = project, resource_id, revision_id)
      when is_integer(resource_id) and is_integer(revision_id),
      do: History.restore_revision(context, project, resource_id, revision_id)

  def restore_revision(_context, _project, _resource_id, _revision_id),
    do: {:error, :invalid_request}

  @doc """
  Replaces the content of the resource with `resource_id` with `content` (edited or uploaded
  JSON, already validated by the caller) in a new head revision, after clearing any editing
  lock on the resource. Records `authoring_content_replaced` with `reason` `"json_edit"`.
  Broadcasts after commit.
  """
  @spec replace_revision_content(Context.t(), Project.t(), pos_integer(), map()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def replace_revision_content(%Context{} = context, %Project{} = project, resource_id, content)
      when is_integer(resource_id) and is_map(content),
      do: History.replace_revision_content(context, project, resource_id, content)

  def replace_revision_content(_context, _project, _resource_id, _content),
    do: {:error, :invalid_request}

  @doc """
  Sets the attribute `key` of the project revision with `revision_id` to `value`, in place, as
  the history view did. Only `:children` and `:objectives` can be edited; any other key
  returns `{:error, :protected}` and writes nothing. Records `authoring_content_replaced` with
  `reason` `"attribute_edit"` and the attribute's change.
  """
  @spec update_revision_attribute(Context.t(), Project.t(), pos_integer(), atom(), term()) ::
          {:ok, Revision.t()} | {:error, command_error()}
  def update_revision_attribute(
        %Context{} = context,
        %Project{} = project,
        revision_id,
        key,
        value
      )
      when is_integer(revision_id) and is_atom(key),
      do: History.update_revision_attribute(context, project, revision_id, key, value)

  def update_revision_attribute(_context, _project, _revision_id, _key, _value),
    do: {:error, :invalid_request}

  ## Collaborators

  @doc """
  Adds `author` to `project` as an accepted collaborator (the owner when the project has no
  collaborators yet) and records `project_collaborator_changed`.
  """
  @spec add_collaborator(Context.t(), %Author{}, %Project{}) ::
          {:ok, %AuthorProject{}} | {:error, command_error()}
  def add_collaborator(%Context{} = context, %Author{} = author, %Project{} = project) do
    Collaborators.add_collaborator(context, author, project)
  end

  def add_collaborator(_context, _author, _project), do: {:error, :invalid_request}

  @doc """
  Invites `email` to collaborate on the project with `project_slug`: creates the invited author
  when there is none (`account_created`, with `context` as the inviter), the pending
  collaboration (`project_collaborator_changed`), and the invitation token, in one transaction.
  The email is sent after the commit.

  Returns `{:ok, author_project}` or `{:error, message}` with the message shown to the inviter,
  as before.
  """
  @spec invite_collaborator(Context.t(), String.t(), String.t(), String.t(), String.t()) ::
          {:ok, %AuthorProject{}} | {:error, term()}
  def invite_collaborator(%Context{} = context, inviter_name, inviter_email, email, project_slug)
      when is_binary(email) and is_binary(project_slug) do
    Collaborators.invite_collaborator(context, inviter_name, inviter_email, email, project_slug)
  end

  def invite_collaborator(_context, _inviter_name, _inviter_email, _email, _project_slug),
    do: {:error, :invalid_request}

  @doc """
  Adds to `multi` the answer of the invited author to a pending collaboration
  (`:accepted` or `:rejected`) and records `project_collaborator_changed` with the invited
  author as actor. A collaboration that is no longer pending is left unchanged, without an event.
  The result under `name` is the collaboration.
  """
  @spec respond_to_invitation_multi(
          Multi.t(),
          Multi.name(),
          Context.t(),
          {pos_integer(), pos_integer(), :accepted | :rejected}
        ) :: Multi.t()
  def respond_to_invitation_multi(
        %Multi{} = multi,
        name,
        %Context{} = context,
        {author_id, project_id, status}
      )
      when status in [:accepted, :rejected] do
    Multi.run(multi, name, fn _repo, _changes ->
      Collaborators.respond_to_invitation(context, author_id, project_id, status)
    end)
  end

  def respond_to_invitation_multi(%Multi{} = multi, name, _context, _args),
    do: Multi.error(multi, name, :invalid_request)

  @doc """
  Adds an administrator's response to a pending project invitation with a current token to
  `multi`. Records `project_collaborator_changed` with the administrator as actor and returns
  the updated collaboration under `name`. Missing or resolved invitations fail the transaction.
  """
  @spec admin_respond_to_invitation_multi(
          Multi.t(),
          Multi.name(),
          Context.t(),
          {pos_integer(), integer(), :accepted | :rejected, DateTime.t()}
        ) :: Multi.t()
  def admin_respond_to_invitation_multi(
        %Multi{} = multi,
        name,
        %Context{actor_type: :author} = context,
        {author_id, project_id, status, %DateTime{} = now}
      )
      when is_integer(author_id) and author_id > 0 and is_integer(project_id) and
             status in [:accepted, :rejected] do
    Multi.run(multi, name, fn _repo, _changes ->
      Collaborators.admin_respond_to_invitation(context, author_id, project_id, status, now)
    end)
  end

  def admin_respond_to_invitation_multi(%Multi{} = multi, name, _context, _args),
    do: Multi.error(multi, name, :invalid_request)

  @doc "Runs `respond_to_invitation_multi/4` in its own transaction."
  @spec respond_to_invitation(Context.t(), {pos_integer(), pos_integer(), :accepted | :rejected}) ::
          {:ok, %AuthorProject{}} | {:error, command_error()}
  def respond_to_invitation(context, args) do
    Multi.new()
    |> respond_to_invitation_multi(:author_project, context, args)
    |> Repo.transaction()
    |> case do
      {:ok, %{author_project: author_project}} -> {:ok, author_project}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  @doc """
  Adds to `multi` the removal of the author with `author_email` from the project with
  `project_slug` and records `project_collaborator_changed`. The owner cannot be removed, as
  before. The result under `name` is the removed collaboration.
  """
  @spec remove_collaborator_multi(Multi.t(), Multi.name(), Context.t(), {String.t(), String.t()}) ::
          Multi.t()
  def remove_collaborator_multi(
        %Multi{} = multi,
        name,
        %Context{} = context,
        {author_email, project_slug}
      )
      when is_binary(author_email) and is_binary(project_slug) do
    Multi.run(multi, name, fn _repo, _changes ->
      Collaborators.remove_collaborator(context, author_email, project_slug)
    end)
  end

  def remove_collaborator_multi(%Multi{} = multi, name, _context, _args),
    do: Multi.error(multi, name, :invalid_request)
end
