defmodule Oli.Delivery.Sections.Audited do
  @moduledoc """
  Application boundary for audited changes to sections and products (course section
  templates): their lifecycle, settings, discussion configuration, remixes, publication
  updates, schedules, and enrollments (invitations, invitation links, roles, suspension, LTI
  provisioning, and self-enrollment).

  Enrollment events name the enrolled person as the affected user; the actor is the
  instructor or admin who made the change, the invitee for an acceptance or rejection, the
  learner for a self-enrollment, the author for a preview enrollment, and the system actor
  `provider_provisioning` for an LTI launch. A launch or visit that changes nothing records nothing.

  Enrollment commands that a person uses to give a role (`invite_to_section/4`,
  `change_enrollment_role/4`, `enroll_users/4`) take `:student` or `:instructor` and map it
  to the LTI context role. Role designation also supports a facilitator when enabled. LTI launches keep
  the roles the platform sends (`provision_lti_enrollment/4`), and `Sections.enroll/4`
  stays available for setup without recording.

  Each command writes its change and its audit events in one transaction, so a change is never
  committed without its events and a failed or rolled-back change records nothing. Sections of
  type `:blueprint` record `product_*` events, which the Audit Log labels "Template"; other
  sections record `section_*` events.

  Settings commands write only the fields the caller allows, the fields its form renders for
  that user, and record one event per family that changed (`<kind>_settings_changed`,
  `publication_update_policy_changed`, the DOT events, `discussion_settings_changed`,
  `notes_settings_changed`, the payment and pricing events, and `certificate_settings_changed`
  when certificates are turned on or off); a save that changes nothing records nothing.

  Commands do not authorize the actor: callers keep their existing authorization, and checks
  that already lived in a moved function (such as the course builder's creation rights) still
  run inside the transaction. The writes moved into private modules under this namespace; the
  Boundary compiler rejects references to those modules from outside the facade. It does not
  detect writes through other public functions or the Repo; the restricted generic writers and
  the caller inventory cover those.
  """

  # This configuration is what makes CI fail when code outside this facade references its
  # private modules.
  # Keep the boundary top-level and never export internal modules. Outgoing checks are off
  # because this boundary calls into Oli, which depends on it; incoming checks stay on.
  use Boundary, top_level?: true, exports: [], check: [out: false]

  alias Oli.Auditing.Context
  alias Oli.Delivery.SectionCreationRequest
  alias Oli.Delivery.Sections.{Enrollment, Section, SectionInvite}
  alias Oli.Accounts.{Author, User}
  alias Oli.Delivery.Remix.State, as: RemixState

  alias Oli.Delivery.Sections.Audited.{
    Discussions,
    Enrollments,
    Lifecycle,
    PublicationUpdates,
    Remix,
    Schedule,
    Support
  }

  alias Oli.Delivery.Sections.Audited.SectionSettings
  alias Oli.Publishing.Publications.Publication
  alias Oli.Resources.Collaboration.CollabSpaceConfig

  @doc "Records a roster preview request, approval or application inside the sync transaction."
  def record_roster_sync(%Context{} = context, event, %Section{} = section, run_id)
      when event in [:roster_sync_requested, :roster_sync_applied, :roster_sync_approved] do
    Support.record(context, %{
      event_type: event,
      entity: {:section, section.id, section},
      scope: Support.scope(section),
      details: %{run_id: run_id},
      event_key: "roster_sync:#{run_id}:#{event}"
    })
  end

  @doc "Audits the role designation operation in the caller's locked transaction."
  defdelegate record_designation(context, section, user_id, operation), to: Enrollments

  @doc "Saves the section details form with deployment and facilitator validation."
  def update_details(section, attrs, actor) do
    context = Context.for_actor(actor, source: :ui)

    SectionSettings.write_details(context, section, attrs, fn current, attrs ->
      Oli.Delivery.Sections.details_changeset(current, attrs, actor, section.uses_facilitator)
    end)
  end

  @type command_error ::
          :invalid_request
          | :not_found
          | :nested_transaction
          | :unauthorized
          | Ecto.Changeset.t()
          | Oli.Auditing.Error.t()
          | term()

  @doc """
  Creates a section from a course builder request and records `section_created`.

  Keeps the course builder's behavior: the request's actor is reloaded and authorized for its
  delivery mode, an LTI context that already has a section for the authorized deployment
  returns that section without creating or recording anything, and the source (publication,
  product, or previous section) is resolved inside the creation transaction. A user actor is
  enrolled as instructor; that enrollment is part of the creation, not a separate event.

  `context` must name the request's actor; otherwise the command returns `:invalid_request`.
  Returns `{:ok, section_id, section_slug}`.
  """
  @spec create_section(Context.t(), SectionCreationRequest.t()) ::
          {:ok, pos_integer(), String.t()} | {:error, command_error()}
  def create_section(%Context{} = context, %SectionCreationRequest{} = request),
    do: Lifecycle.create_section(context, request)

  def create_section(_context, _request), do: {:error, :invalid_request}

  @doc """
  Creates a section from `publication` with `attrs` and records `section_created`, for
  creation paths outside the course builder (independent instructors, Scenarios, automation
  setup). It runs in the caller's transaction when there is one.

  Options:
    * `:rebuild` - `true` rebuilds the contained pages and objectives (default `false`)
    * `:enroll` - a `User` enrolled as instructor (default none)
    * `:post_processing` - the post-processing steps to apply, such as `:all` (default none)
  """
  @spec create_section_from_publication(Context.t(), Publication.t(), map(), keyword()) ::
          {:ok, Section.t()} | {:error, command_error()}
  def create_section_from_publication(context, publication, attrs, opts \\ [])

  def create_section_from_publication(
        %Context{} = context,
        %Publication{} = publication,
        attrs,
        opts
      )
      when is_map(attrs) and is_list(opts),
      do: Lifecycle.create_section_from_publication(context, publication, attrs, opts)

  def create_section_from_publication(_context, _publication, _attrs, _opts),
    do: {:error, :invalid_request}

  @doc """
  Creates a section from `product` with `attrs`, rebuilds its contained pages and objectives,
  and records `section_created` with the product's ID, for creation paths outside the course
  builder. It runs in the caller's transaction when there is one.

  Options: `:enroll` (a `User` enrolled as instructor) and `:post_processing`, as in
  `create_section_from_publication/4`.
  """
  @spec create_section_from_product(Context.t(), Section.t(), map(), keyword()) ::
          {:ok, Section.t()} | {:error, command_error()}
  def create_section_from_product(context, product, attrs, opts \\ [])

  def create_section_from_product(
        %Context{} = context,
        %Section{type: :blueprint} = product,
        attrs,
        opts
      )
      when is_map(attrs) and is_list(opts),
      do: Lifecycle.create_section_from_product(context, product, attrs, opts)

  def create_section_from_product(_context, _product, _attrs, _opts),
    do: {:error, :invalid_request}

  @doc """
  Creates a product (course section template) from the latest publication of the project with
  `base_project_slug` and records `product_created`.

  `labels`, `hierarchy`, and `attrs` are the custom labels, the optional custom hierarchy, and
  the additional attributes `Oli.Delivery.Sections.Blueprint.create_blueprint/5` takes.
  """
  @spec create_product(Context.t(), String.t(), String.t(), map() | nil, term(), map()) ::
          {:ok, Section.t()} | {:error, command_error()}
  def create_product(context, base_project_slug, title, labels, hierarchy \\ nil, attrs \\ %{})

  def create_product(%Context{} = context, base_project_slug, title, labels, hierarchy, attrs)
      when is_binary(base_project_slug) and is_map(attrs),
      do: Lifecycle.create_product(context, base_project_slug, title, labels, hierarchy, attrs)

  def create_product(_context, _slug, _title, _labels, _hierarchy, _attrs),
    do: {:error, :invalid_request}

  @doc """
  Duplicates `product` with `attrs` and records `product_created` for the copy, with
  `creation_source: "product_copy"` and the source product's ID.
  """
  @spec duplicate_product(Context.t(), Section.t(), map()) ::
          {:ok, Section.t()} | {:error, command_error()}
  def duplicate_product(context, product, attrs \\ %{})

  def duplicate_product(%Context{} = context, %Section{} = product, attrs) when is_map(attrs),
    do: Lifecycle.duplicate_product(context, product, attrs)

  def duplicate_product(_context, _product, _attrs), do: {:error, :invalid_request}

  @doc """
  Archives `section` (status `:archived`) and records `section_archived` or `product_archived`
  with the status before and after. A section already archived records nothing.
  """
  @spec archive_section(Context.t(), Section.t()) ::
          {:ok, Section.t()} | {:error, command_error()}
  def archive_section(%Context{} = context, %Section{} = section),
    do: Lifecycle.archive_section(context, section)

  def archive_section(_context, _section), do: {:error, :invalid_request}

  @doc """
  Deletes `section` (status `:deleted`; the row is kept) and records `section_deleted` or
  `product_deleted`. A section already deleted records nothing.
  """
  @spec delete_section(Context.t(), Section.t()) ::
          {:ok, Section.t()} | {:error, command_error()}
  def delete_section(%Context{} = context, %Section{} = section),
    do: Lifecycle.delete_section(context, section)

  def delete_section(_context, _section), do: {:error, :invalid_request}

  @doc """
  Removes `section` permanently with its rows and records `section_deleted` or
  `product_deleted` in the same transaction, for the end-to-end automation teardown, which
  deletes the disposable sections it created. The event keeps the section's identity after its
  rows are gone. Product code deletes sections with `delete_section/2`, which keeps the row.
  """
  @spec teardown_section(Context.t(), Section.t()) ::
          {:ok, Section.t()} | {:error, command_error()}
  def teardown_section(%Context{} = context, %Section{} = section),
    do: Lifecycle.teardown_section(context, section)

  def teardown_section(_context, _section), do: {:error, :invalid_request}

  @doc """
  Writes the keys of `attrs` (atom or string keys, as a form submits them) named in `allowed`
  to `section` and records what changed: `<kind>_settings_changed` for the section settings,
  `<kind>_archived` or `<kind>_deleted` when the status moves to that value,
  `publication_update_policy_changed` for `apply_major_updates`, `payment_settings_changed` for
  the payment requirements and grace period, `pricing_changed` for the price, with its
  currency, and `certificate_settings_changed` for `certificate_enabled`. Other keys of `attrs`
  are ignored, so a form writes only the fields it renders.

  `allowed` lists the fields the caller's form offers to the user. Any other field (LTI service
  fields, system-derived fields, DOT settings) returns `:invalid_request`.
  """
  @spec update_section_settings(Context.t(), Section.t(), map(), [atom()]) ::
          {:ok, Section.t()} | {:error, command_error()}
  def update_section_settings(%Context{} = context, %Section{} = section, attrs, allowed)
      when is_map(attrs) and is_list(allowed),
      do:
        SectionSettings.update(
          context,
          section,
          attrs,
          allowed,
          SectionSettings.settings_fields()
        )

  def update_section_settings(_context, _section, _attrs, _allowed),
    do: {:error, :invalid_request}

  @doc """
  Writes the DOT settings of `attrs` named in `allowed` (`assistant_enabled`, `triggers_enabled`,
  `page_prompt_template`, `instructor_recommendations_enabled`,
  `instructor_recommendation_prompt_template`) and records `dot_settings_changed`,
  `activation_settings_changed`, or `instructor_ai_recommendation_changed` for each that
  changed. Prompts are recorded up to 2,000 characters, with `prompt_truncated` in the details
  when cut.
  """
  @spec update_section_dot(Context.t(), Section.t(), map(), [atom()]) ::
          {:ok, Section.t()} | {:error, command_error()}
  def update_section_dot(%Context{} = context, %Section{} = section, attrs, allowed)
      when is_map(attrs) and is_list(allowed),
      do: SectionSettings.update(context, section, attrs, allowed, SectionSettings.dot_fields())

  def update_section_dot(_context, _section, _attrs, _allowed), do: {:error, :invalid_request}

  @doc """
  Turns certificates on or off for `section` (a section or a product) and records
  `certificate_settings_changed` when the value changed. The certificate's requirements and
  design are written by `Oli.Delivery.Certificates.Audited`.
  """
  @spec set_certificate_enabled(Context.t(), Section.t(), boolean()) ::
          {:ok, Section.t()} | {:error, command_error()}
  def set_certificate_enabled(%Context{} = context, %Section{} = section, enabled)
      when is_boolean(enabled),
      do:
        SectionSettings.update(
          context,
          section,
          %{certificate_enabled: enabled},
          [:certificate_enabled],
          [:certificate_enabled]
        )

  def set_certificate_enabled(_context, _section, _enabled), do: {:error, :invalid_request}

  @doc """
  Requires the students of `section` to take its base project's survey before starting, and
  records `<kind>_settings_changed`. Returns `:survey_already_required` when the section already
  requires one and `:no_project_survey` when the project has none.
  """
  @spec create_section_survey(Context.t(), Section.t()) ::
          {:ok, Section.t()} | {:error, command_error()}
  def create_section_survey(%Context{} = context, %Section{} = section),
    do: SectionSettings.create_survey(context, section)

  def create_section_survey(_context, _section), do: {:error, :invalid_request}

  @doc """
  Stops requiring the survey in `section` and records `<kind>_settings_changed`. Returns
  `:no_required_survey` when the section requires none.
  """
  @spec delete_section_survey(Context.t(), Section.t()) ::
          {:ok, Section.t()} | {:error, command_error()}
  def delete_section_survey(%Context{} = context, %Section{} = section),
    do: SectionSettings.delete_survey(context, section)

  def delete_section_survey(_context, _section), do: {:error, :invalid_request}

  @doc """
  Changes the course discussion board of `section`: merges `config_changes` (fields of
  `CollabSpaceConfig`, such as `:status` or `:auto_accept`) into the root container's
  configuration and, when the status changes, sets `contains_discussions` to match. Records
  `discussion_settings_changed` for the section with the fields that changed.

  Returns the updated section and root section resource. A section without a root container
  returns `:not_found`.
  """
  @spec update_course_discussions(Context.t(), Section.t(), map()) ::
          {:ok, %{section: Section.t(), section_resource: struct()}}
          | {:error, command_error()}
  def update_course_discussions(%Context{} = context, %Section{} = section, config_changes)
      when is_map(config_changes),
      do: Discussions.update_course(context, section, config_changes)

  def update_course_discussions(_context, _section, _config_changes),
    do: {:error, :invalid_request}

  @doc """
  Writes `config_attrs` as the notes configuration of the page with `resource_id` in
  `section`, sets `contains_discussions` to match an enabled or disabled status, and records
  `notes_settings_changed` for the page.

  Returns the updated section and section resource.
  """
  @spec update_page_discussions(Context.t(), Section.t(), pos_integer(), map()) ::
          {:ok, %{section: Section.t(), section_resource: struct()}}
          | {:error, command_error()}
  def update_page_discussions(%Context{} = context, %Section{} = section, resource_id, attrs)
      when is_integer(resource_id) and is_map(attrs),
      do: Discussions.update_page(context, section, resource_id, attrs)

  def update_page_discussions(_context, _section, _resource_id, _attrs),
    do: {:error, :invalid_request}

  @doc """
  Enables notes on every page of `section` with `config`, or disables them with `:disabled`,
  and records one `notes_settings_changed` for the section with the number of pages written.
  Returns that number.
  """
  @spec set_section_notes(Context.t(), Section.t(), %CollabSpaceConfig{} | :disabled) ::
          {:ok, non_neg_integer()} | {:error, command_error()}
  def set_section_notes(%Context{} = context, %Section{} = section, :disabled),
    do: Discussions.set_notes(context, section, :disabled)

  def set_section_notes(
        %Context{} = context,
        %Section{} = section,
        %CollabSpaceConfig{} = config
      ),
      do: Discussions.set_notes(context, section, config)

  def set_section_notes(_context, _section, _config), do: {:error, :invalid_request}

  @doc """
  Saves a remix: materializes draft containers, writes template container edits, rebuilds the
  curriculum and pinned publications of the remix state's section, and initializes the Deep
  Link selections of added pages, all in one transaction under the section lock.

  Records one `section_remix_saved` per curriculum entry whose parent, position, visibility,
  numbering, or source publication changed, including added and removed entries. `author`
  is the author the materialized containers and template edits are written as; the actor is
  `context`'s, so an instructor who is a `User` is recorded as such.

  Returns `{:ok, section}` with the section read again, or `{:error, reason}` with nothing
  written or recorded; `{:error, :nested_transaction}` inside another transaction.
  """
  @spec save_remix(Context.t(), RemixState.t(), Author.t() | nil) ::
          {:ok, Section.t()} | {:error, command_error()}
  def save_remix(%Context{} = context, %RemixState{} = state, author),
    do: Remix.save(context, state, author)

  def save_remix(_context, _state, _author), do: {:error, :invalid_request}

  @doc """
  Applies the publication with `publication_id` to `section`, keeping the section's own
  curriculum changes, in one transaction under the section lock.

  Records `publication_applied` with the previous and resulting publications when the
  section's publication of that project changes; re-applying the publication already in place
  records nothing. Section caches are cleared and progress is broadcast after the commit.

  Returns `{:ok, section}` or `{:error, reason}` with nothing written or recorded;
  `{:error, :nested_transaction}` inside another transaction.
  """
  @spec apply_publication_update(Context.t(), Section.t(), pos_integer()) ::
          {:ok, Section.t()} | {:error, command_error()}
  def apply_publication_update(%Context{} = context, %Section{} = section, publication_id)
      when is_integer(publication_id),
      do: PublicationUpdates.apply(context, section, publication_id)

  def apply_publication_update(_context, _section, _publication_id),
    do: {:error, :invalid_request}

  @doc """
  Enqueues a job that applies the publication with `publication_id` to `section` with
  `apply_publication_update/3`. The job carries `context`, so its event records the same actor
  with source `:job`, linked to `context`'s operation.
  """
  @spec enqueue_publication_update(Context.t(), Section.t(), pos_integer()) ::
          {:ok, Oban.Job.t()} | {:error, term()}
  def enqueue_publication_update(%Context{} = context, %Section{} = section, publication_id)
      when is_integer(publication_id),
      do: PublicationUpdates.enqueue(context, section, publication_id)

  def enqueue_publication_update(_context, _section, _publication_id),
    do: {:error, :invalid_request}

  @doc """
  Writes the schedule `updates` of section resources of `section` in one statement, under the
  section lock, and records one `curriculum_schedule_changed` per section resource whose
  scheduling type, dates, manual scheduling, or removal from the schedule changed.

  Each update has "id", "scheduling_type", "start_date", "end_date", "manually_scheduled", and
  "removed_from_schedule" (atom or string keys); dates without a time are read in `timezone`
  at the section's preferred scheduling time. Section resources of other sections are not
  written. Section caches are cleared after the commit, also for an empty update, which
  records nothing.

  Returns `{:ok, count}` with the number of rows written, or `{:error,
  :missing_update_parameters}` when an update lacks an attribute.
  """
  @spec update_schedule(Context.t(), Section.t(), [map()], String.t()) ::
          {:ok, non_neg_integer()} | {:error, command_error()}
  def update_schedule(%Context{} = context, %Section{} = section, updates, timezone)
      when is_list(updates),
      do: Schedule.update(context, section, updates, timezone)

  def update_schedule(_context, _section, _updates, _timezone), do: {:error, :invalid_request}

  @doc """
  Clears the start and end dates (and the removal from the schedule) of every section resource
  of `section` that has a date, under the section lock, and records one
  `curriculum_schedule_changed` per cleared section resource. Returns `{:ok, count}`.
  """
  @spec clear_schedule(Context.t(), Section.t()) ::
          {:ok, non_neg_integer()} | {:error, command_error()}
  def clear_schedule(%Context{} = context, %Section{} = section),
    do: Schedule.clear(context, section)

  def clear_schedule(_context, _section), do: {:error, :invalid_request}

  ## Enrollment, invitations, and instructor access

  @doc """
  Invites `emails` to `section` as `role` (`:student` or `:instructor`) in one transaction:
  creates accounts for unknown emails (`account_created`), enrolls people who are not enrolled
  as pending, returns pending, rejected, and suspended enrollments to pending, and replaces
  their invitation tokens, which invalidates earlier invitation emails. Records one
  `invitation_created` per invited person; people already enrolled are left out. Invitation
  tokens are never recorded.

  Returns `{:ok, [%{sent_to: email, token: token}]}` so the caller sends the emails after the
  commit.
  """
  @spec invite_to_section(Context.t(), Section.t(), [String.t()], :student | :instructor) ::
          {:ok, [%{sent_to: String.t(), token: String.t()}]} | {:error, command_error()}
  def invite_to_section(%Context{} = context, %Section{} = section, emails, role)
      when is_list(emails) and role in [:student, :instructor],
      do: Enrollments.invite(context, section, emails, role)

  def invite_to_section(_context, _section, _emails, _role), do: {:error, :invalid_request}

  @doc """
  Accepts `user`'s invitation to `section`: sets the enrollment to enrolled and records
  `invitation_accepted` with the invitee as actor when the status changed. Returns
  `{:ok, nil}` when `user` has no enrollment in `section`.
  """
  @spec accept_invitation(Context.t(), Section.t(), User.t()) ::
          {:ok, Enrollment.t() | nil} | {:error, command_error()}
  def accept_invitation(%Context{} = context, %Section{} = section, %User{} = user),
    do: Enrollments.accept_invitation(context, section, user)

  def accept_invitation(_context, _section, _user), do: {:error, :invalid_request}

  @doc """
  Adds `accept_invitation/3` for `enrollment` to `multi` under `name`, for callers that accept
  the invitation together with the account change (`Oli.Accounts.accept_user_invitation/3`). A
  `nil` enrollment adds nothing but `name`.
  """
  @spec accept_invitation_multi(
          Ecto.Multi.t(),
          Ecto.Multi.name(),
          Context.t(),
          Enrollment.t() | nil
        ) ::
          Ecto.Multi.t()
  def accept_invitation_multi(%Ecto.Multi{} = multi, name, %Context{} = context, enrollment)
      when is_nil(enrollment) or is_struct(enrollment, Enrollment),
      do: Enrollments.accept_invitation_multi(multi, name, context, enrollment)

  def accept_invitation_multi(%Ecto.Multi{} = multi, name, _context, _enrollment),
    do: Ecto.Multi.error(multi, name, :invalid_request)

  @doc """
  Rejects `user`'s invitation to `section`: sets the enrollment to rejected and records
  `enrollment_changed` with the invitee as actor.
  """
  @spec reject_invitation(Context.t(), Section.t(), User.t()) ::
          {:ok, Enrollment.t() | nil} | {:error, command_error()}
  def reject_invitation(%Context{} = context, %Section{} = section, %User{} = user),
    do: Enrollments.reject_invitation(context, section, user)

  def reject_invitation(_context, _section, _user), do: {:error, :invalid_request}

  @doc """
  Creates an invitation link to `section` that expires at `date_expires` and records
  `invitation_created`. The link's slug, which grants access, is never recorded.
  """
  @spec create_section_invite(Context.t(), Section.t(), DateTime.t() | NaiveDateTime.t()) ::
          {:ok, SectionInvite.t()} | {:error, command_error()}
  def create_section_invite(%Context{} = context, %Section{} = section, expires)
      when is_struct(expires, DateTime) or is_struct(expires, NaiveDateTime),
      do: Enrollments.create_link(context, section, expires)

  def create_section_invite(_context, _section, _expires), do: {:error, :invalid_request}

  @doc """
  Deletes the invitation link with `invite_id` of `section` and records `invitation_revoked`.
  A link of another section returns `:not_found`.
  """
  @spec delete_section_invite(Context.t(), Section.t(), pos_integer()) ::
          {:ok, SectionInvite.t()} | {:error, command_error()}
  def delete_section_invite(%Context{} = context, %Section{} = section, invite_id)
      when is_integer(invite_id),
      do: Enrollments.delete_link(context, section, invite_id)

  def delete_section_invite(_context, _section, _invite_id), do: {:error, :invalid_request}

  @doc """
  Gives the enrollment of `user_id` in `section` the single `role` (`:student` or
  `:instructor`). Records `instructor_access_changed` when the instructor role was granted or
  removed and `enrollment_changed` for any other change; an unchanged role records nothing. A
  person without an enrollment in `section` returns `:not_found`.
  """
  @spec change_enrollment_role(Context.t(), Section.t(), pos_integer(), :student | :instructor) ::
          {:ok, Enrollment.t()} | {:error, command_error()}
  def change_enrollment_role(%Context{} = context, %Section{} = section, user_id, role)
      when is_integer(user_id) and role in [:student, :instructor],
      do: Enrollments.change_role(context, section, user_id, role)

  def change_enrollment_role(_context, _section, _user_id, _role), do: {:error, :invalid_request}

  @doc """
  Removes the learner role of `user_id` in `section`; an enrollment left without roles is
  suspended. Records `enrollment_changed` when the enrollment changed.
  """
  @spec suspend_enrollment(Context.t(), Section.t(), pos_integer()) ::
          {:ok, Enrollment.t()} | {:error, command_error()}
  def suspend_enrollment(%Context{} = context, %Section{} = section, user_id)
      when is_integer(user_id),
      do: Enrollments.suspend(context, section, user_id)

  def suspend_enrollment(_context, _section, _user_id), do: {:error, :invalid_request}

  @doc """
  Returns the suspended enrollment of `user_id` in `section` to enrolled and records
  `enrollment_changed`. An enrollment that is not suspended returns `:not_found`.
  """
  @spec reinstate_enrollment(Context.t(), Section.t(), pos_integer()) ::
          {:ok, Enrollment.t()} | {:error, command_error()}
  def reinstate_enrollment(%Context{} = context, %Section{} = section, user_id)
      when is_integer(user_id),
      do: Enrollments.reinstate(context, section, user_id)

  def reinstate_enrollment(_context, _section, _user_id), do: {:error, :invalid_request}

  @doc """
  Enrolls `user` in `section` with the `context_roles` of an LTI launch, in the launch's
  transaction when there is one; `context` is `Context.for_system(:provider_provisioning)`.
  The roles replace the enrollment's roles and the status becomes enrolled, except that a
  suspended enrollment is left as it is (`{:ok, :suspended}`). Records an event only when the
  enrollment was created or its roles or status changed, so a repeated launch records nothing.
  """
  @spec provision_lti_enrollment(Context.t(), Section.t(), User.t(), [map()]) ::
          {:ok, Enrollment.t() | :suspended} | {:error, command_error()}
  def provision_lti_enrollment(%Context{} = context, %Section{} = section, %User{} = user, roles)
      when is_list(roles),
      do: Enrollments.provision_lti(context, section, user, roles)

  def provision_lti_enrollment(_context, _section, _user, _roles), do: {:error, :invalid_request}

  @doc """
  Enrolls `user` in `section` as a learner, as the open-and-free and guest enrollment pages
  do, with `user` as actor, and records `enrollment_changed` when the enrollment was created or
  changed.
  """
  @spec self_enroll(Context.t(), Section.t(), User.t()) ::
          {:ok, Enrollment.t()} | {:error, command_error()}
  def self_enroll(%Context{} = context, %Section{} = section, %User{} = user),
    do: Enrollments.self_enroll(context, section, user)

  def self_enroll(_context, _section, _user), do: {:error, :invalid_request}

  @doc """
  Creates or reactivates the author's preview enrollment and records `enrollment_changed`.
  Existing enrollments keep their roles. An already active enrollment records nothing and is
  not read again. Returns `{:ok, enrollment_id}`.

  `Oli.Accounts.PreviewUsers` calls this command inside its transaction after locking the
  author and section and resolving the author's current preview user.
  """
  @spec ensure_preview_enrollment(
          Context.t(),
          Section.t(),
          User.t(),
          :context_learner | :context_instructor
        ) :: {:ok, pos_integer()} | {:error, command_error()}
  def ensure_preview_enrollment(
        %Context{actor_type: :author, author_id: author_id} = context,
        %Section{} = section,
        %User{is_preview: true, preview_owner_author_id: author_id, preview_superseded_at: nil} =
          user,
        role
      )
      when is_integer(author_id) and role in [:context_learner, :context_instructor],
      do: Enrollments.ensure_preview_enrollment(context, section, user, role)

  def ensure_preview_enrollment(_context, _section, _user, _role), do: {:error, :invalid_request}

  @doc """
  Adds `role` (`:student` or `:instructor`) to the enrollments of `user_ids` in `section`,
  creating missing enrollments as enrolled and keeping the status of existing ones, and records
  one event per enrollment created or changed. For Scenarios and automation setup; it runs in
  the caller's transaction when there is one.
  """
  @spec enroll_users(Context.t(), Section.t(), [pos_integer()], :student | :instructor) ::
          {:ok, [map()]} | {:error, command_error()}
  def enroll_users(%Context{} = context, %Section{} = section, user_ids, role)
      when is_list(user_ids) and role in [:student, :instructor],
      do: Enrollments.enroll(context, section, user_ids, role)

  def enroll_users(_context, _section, _user_ids, _role), do: {:error, :invalid_request}
end
