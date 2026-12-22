defmodule Oli.Delivery.Sections.Audited.Enrollments do
  @moduledoc false
  # Enrollment, invitation, and instructor access changes of a section. Moved here:
  #
  #   * `OliWeb.InviteController.create_bulk/2`'s transaction: the bulk invitation, with
  #     `Oli.Delivery.Sections.bulk_update_enrollment_status/3`,
  #     `Oli.Accounts.delete_enrollment_invitation_tokens/2`, and the controller's token insert;
  #   * `Oli.Accounts.update_user_context_role/2` (role change);
  #   * `Oli.Delivery.Sections.unenroll/3`, `unenroll_learner/2`, and `re_enroll_learner/2`
  #     (suspension and reinstatement);
  #   * the status writes of invitation acceptance and rejection
  #     (`OliWeb.Users.Invitations.UsersInviteView`, `Oli.Accounts.accept_user_invitation/3`,
  #     `accept_user_invitation_via_sso/3`, the SSO sign-in in
  #     `OliWeb.UserAuthorizationController`);
  #   * `OliWeb.Sections.InviteView`'s invitation link insert and delete.
  #
  # `Oli.Delivery.Sections.enroll/4` stays public: seeders and many tests use it for setup. The
  # commands here call it as the raw write of LTI launches, self-enrollment, invitations,
  # author preview, and Scenarios.
  #
  # Every command locks the existing enrollments it changes (`FOR NO KEY UPDATE`, in ID order)
  # and reads their status and roles as the before-state, writes, reads them again, and records
  # one event per person whose enrollment changed. A new enrollment has no row to lock; the
  # unique index on `(user_id, section_id)` serializes concurrent creations. The section row is
  # not locked, so LTI launches of different learners do not wait for each other.

  import Ecto.Query, only: [from: 2]

  alias Ecto.Multi
  alias Lti_1p3.DataProviders.EctoProvider
  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts
  alias Oli.Accounts.{User, UserToken}
  alias Oli.Auditing.{Changes, Context}
  alias Oli.Auditing.EventCatalog.Fields
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.RoleDesignation
  alias Oli.Delivery.Sections.{Enrollment, EnrollmentContextRole, InvitePartitioner}
  alias Oli.Delivery.Sections.{Section, SectionInvite}
  alias Oli.Delivery.Sections.Audited.Support
  alias Oli.Repo

  @instructor_role_id ContextRoles.get_role(:context_instructor).id
  @role_names Map.new(ContextRoles.list_roles(), fn role ->
                {role.id, role.uri |> String.split("#") |> List.last() |> Macro.underscore()}
              end)

  ## Invitations

  @doc """
  Invites `emails` to `section` with `role` (`:student` or `:instructor`): creates accounts
  for unknown emails (`account_created`, through `Oli.Accounts.Audited`), enrolls people who
  are not enrolled as pending, returns pending, rejected, and suspended enrollments to pending,
  replaces their invitation tokens, and records one `invitation_created` per invited person.
  Enrolled people are left out. Returns `{:ok, [%{sent_to: email, token: token}]}`: the caller
  sends the emails after the commit.
  """
  def invite(%Context{} = context, %Section{} = section, emails, role) do
    transaction(fn ->
      groups = InvitePartitioner.partition(section.slug, emails)

      reinvited_emails = groups.suspended ++ groups.pending_confirmation ++ groups.rejected

      with {:ok, new_users} <- create_invited_users(context, groups.non_existing_users),
           not_enrolled = Accounts.get_users_by_email(groups.not_enrolled_users),
           reinvited = Accounts.get_users_by_email(reinvited_emails),
           to_enroll = new_users ++ not_enrolled,
           invited = Enum.uniq_by(to_enroll ++ reinvited, & &1.id),
           user_ids = Enum.map(invited, & &1.id),
           :ok <- Sections.ensure_batch_enrollment_allowed(Enum.map(to_enroll, & &1.id), section),
           before = states(section.id, user_ids, :lock),
           {:ok, _enrollments} <- enroll_pending(to_enroll, section, role),
           :ok <- set_status(section.id, Enum.map(reinvited, & &1.id), :pending_confirmation),
           {:ok, email_data} <- replace_invitation_tokens(invited, section.slug),
           :ok <-
             record(context, section, user_ids, before, states(section.id, user_ids),
               event: :invitation_created
             ) do
        {:ok, email_data}
      end
    end)
  end

  defp create_invited_users(_context, []), do: {:ok, []}

  defp create_invited_users(context, emails) do
    Multi.new()
    |> Accounts.Audited.invite_users_multi(:users, context, emails)
    |> Repo.transaction()
    |> case do
      {:ok, %{users: {_count, users}}} -> {:ok, users}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  # The raw write of new pending enrollments
  defp enroll_pending([], _section, _role), do: {:ok, []}

  defp enroll_pending(users, section, role) do
    case Sections.enroll(
           Enum.map(users, & &1.id),
           section.id,
           [context_role(role)],
           :pending_confirmation
         ) do
      {:ok, {:ok, enrollments}} -> {:ok, enrollments}
      {:error, reason} -> {:error, reason}
    end
  end

  # The raw write of a status change of the enrollments of `user_ids`
  defp set_status(_section_id, [], _status), do: :ok

  defp set_status(section_id, user_ids, status) do
    from(e in Enrollment, where: e.section_id == ^section_id and e.user_id in ^user_ids)
    |> Repo.update_all(set: [status: status, updated_at: now()])

    :ok
  end

  # The raw write of the invitation tokens: previous tokens of each invited person for this
  # section are deleted, which invalidates earlier invitation emails.
  defp replace_invitation_tokens(users, section_slug) do
    token_context = "enrollment_invitation:#{section_slug}"
    user_ids = Enum.map(users, & &1.id)

    from(t in UserToken, where: t.context == ^token_context and t.user_id in ^user_ids)
    |> Repo.delete_all()

    inserted_at = now()

    {email_data, rows} =
      users
      |> Enum.map(fn user ->
        {token, user_token} = UserToken.build_email_token(user, token_context)

        {%{sent_to: user_token.sent_to, token: token},
         %{
           user_id: user_token.user_id,
           token: user_token.token,
           context: user_token.context,
           sent_to: user_token.sent_to,
           inserted_at: inserted_at
         }}
      end)
      |> Enum.unzip()

    Repo.insert_all(UserToken, rows)
    {:ok, email_data}
  end

  @doc """
  Sets `user`'s enrollment in `section` to enrolled and records `invitation_accepted` when its
  status changed. Returns the enrollment, or `{:ok, nil}` when `user` has no enrollment in
  `section`.
  """
  def accept_invitation(%Context{} = context, %Section{} = section, %User{} = user) do
    transaction(fn ->
      change_status(context, section, user.id, :enrolled, :invitation_accepted)
    end)
  end

  @doc "Adds `accept_invitation/3` to `multi` under `name`; a `nil` enrollment is skipped."
  def accept_invitation_multi(%Multi{} = multi, name, _context, nil),
    do: Multi.put(multi, name, nil)

  def accept_invitation_multi(%Multi{} = multi, name, %Context{} = context, %Enrollment{} = e) do
    Multi.run(multi, name, fn repo, _changes ->
      case repo.get(Section, e.section_id) do
        nil -> {:error, :not_found}
        section -> change_status(context, section, e.user_id, :enrolled, :invitation_accepted)
      end
    end)
  end

  @doc "Sets `user`'s enrollment in `section` to rejected and records `enrollment_changed`."
  def reject_invitation(%Context{} = context, %Section{} = section, %User{} = user) do
    transaction(fn ->
      change_status(context, section, user.id, :rejected, :enrollment_changed)
    end)
  end

  defp change_status(context, section, user_id, status, event) do
    before = states(section.id, [user_id], :lock)

    case Map.fetch(before, user_id) do
      :error ->
        {:ok, nil}

      {:ok, state} ->
        with {:ok, enrollment} <- write_status(state.enrollment_id, status),
             :ok <-
               record(context, section, [user_id], before, states(section.id, [user_id]),
                 event: event
               ) do
          {:ok, enrollment}
        end
    end
  end

  # The raw write of one enrollment's status
  defp write_status(enrollment_id, status) do
    Enrollment
    |> Repo.get!(enrollment_id)
    |> Enrollment.changeset(%{status: status})
    |> Repo.update()
  end

  ## Invitation links

  @doc """
  Creates an invitation link to `section` expiring at `date_expires` and records
  `invitation_created`. The link's slug is never recorded.
  """
  def create_link(%Context{} = context, %Section{} = section, date_expires) do
    transaction(fn ->
      with {:ok, invite} <- write_link(section.id, date_expires),
           :ok <- record_link(context, section, invite, :invitation_created, nil, invite) do
        {:ok, invite}
      end
    end)
  end

  @doc """
  Deletes the invitation link of `section` with `invite_id` and records `invitation_revoked`.
  A link of another section is `:not_found`.
  """
  def delete_link(%Context{} = context, %Section{} = section, invite_id) do
    transaction(fn ->
      with {:ok, invite} <- lock_link(section.id, invite_id),
           {:ok, deleted} <- Repo.delete(invite),
           :ok <- record_link(context, section, invite, :invitation_revoked, invite, nil) do
        {:ok, deleted}
      end
    end)
  end

  # The raw write of a new invitation link (from `SectionInvites.create_section_invite/1`)
  defp write_link(section_id, date_expires) do
    %SectionInvite{}
    |> SectionInvite.changeset(%{section_id: section_id, date_expires: date_expires})
    |> Repo.insert()
  end

  defp lock_link(section_id, invite_id) do
    from(i in SectionInvite,
      where: i.id == ^invite_id and i.section_id == ^section_id,
      lock: "FOR UPDATE"
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      invite -> {:ok, invite}
    end
  end

  defp record_link(context, section, invite, event_type, before, after_state) do
    Support.record(context, %{
      event_type: event_type,
      # The snapshot is empty on purpose: the link's slug is its secret
      entity: {:invitation, invite.id, %{}},
      scope: Support.scope(section),
      event_key: "invitation:#{invite.id}:#{event_type}",
      changes: Changes.diff(before, after_state, Map.take(Fields.enrollment(), [:date_expires]))
    })
  end

  ## Access changes by an instructor or admin

  @doc """
  Gives `user_id` the single `role` (`:student` or `:instructor`) in `section` and records
  `instructor_access_changed` when the instructor role was granted or removed,
  `enrollment_changed` otherwise.
  """
  def change_role(%Context{} = context, %Section{} = section, user_id, role) do
    transaction(fn ->
      before = states(section.id, [user_id], :lock)

      with {:ok, state} <- fetch(before, user_id),
           {:ok, enrollment} <- write_roles(state.enrollment_id, [context_role(role)]),
           :ok <- record(context, section, [user_id], before, states(section.id, [user_id])) do
        {:ok, enrollment}
      end
    end)
  end

  @doc "Rechecks management rights and applies a manual role choice under lock."
  def designate_role(actor, section_id, user_id, choice) do
    Repo.transact(fn ->
      with %Section{status: :active} = section <-
             Repo.one(from s in Section, where: s.id == ^section_id, lock: "FOR SHARE"),
           true <- RoleDesignation.can_manage?(actor, section),
           %Enrollment{status: :enrolled} = enrollment <- locked_enrollment(user_id, section_id) do
        with {:ok, changeset} <- designate(enrollment, section, choice) do
          save_designation(Context.for_actor(actor, source: :ui), section, changeset)
        end
      else
        _ -> {:error, :not_allowed}
      end
    end)
  end

  defp designate(enrollment, section, :clear_override) do
    case RoleDesignation.lti?(section) do
      true -> {:ok, Ecto.Changeset.change(enrollment, role_overridden: false)}
      false -> {:error, :not_allowed}
    end
  end

  defp designate(enrollment, section, role_id) do
    case Enum.find(RoleDesignation.options(section), fn {_label, role} -> role.id == role_id end) do
      nil ->
        {:error, :invalid_role}

      {_label, role} ->
        changeset =
          if RoleDesignation.lti?(section),
            do: Ecto.Changeset.change(enrollment, role_overridden: true),
            else: Ecto.Changeset.change(enrollment)

        {:ok,
         Ecto.Changeset.put_assoc(changeset, :context_roles, EctoProvider.Marshaler.to([role]))}
    end
  end

  defp locked_enrollment(user_id, section_id) do
    Repo.one(
      from e in Enrollment,
        where: e.user_id == ^user_id and e.section_id == ^section_id,
        lock: "FOR UPDATE",
        preload: :context_roles
    )
  end

  defp save_designation(
         %Context{} = context,
         section,
         %{data: %Enrollment{user_id: user_id}} = changeset
       ) do
    before = states(section.id, [user_id])

    with {:ok, enrollment} <- Repo.update(changeset),
         :ok <- record(context, section, [user_id], before, states(section.id, [user_id])) do
      {:ok, enrollment}
    end
  end

  # The raw write of a role change (from `Oli.Accounts.update_user_context_role/2`)
  defp write_roles(enrollment_id, context_roles) do
    Enrollment
    |> Repo.get!(enrollment_id)
    |> Repo.preload(:context_roles)
    |> Enrollment.changeset(%{})
    |> Ecto.Changeset.put_assoc(:context_roles, EctoProvider.Marshaler.to(context_roles))
    |> Repo.update()
  end

  @doc """
  Removes the learner role of `user_id` in `section`; an enrollment left without roles is
  suspended. Records `enrollment_changed` when something changed.
  """
  def suspend(%Context{} = context, %Section{} = section, user_id) do
    transaction(fn ->
      before = states(section.id, [user_id], :lock)

      with {:ok, state} <- fetch(before, user_id),
           {:ok, enrollment} <- remove_learner_role(state),
           :ok <- record(context, section, [user_id], before, states(section.id, [user_id])) do
        {:ok, enrollment}
      end
    end)
  end

  # The raw write of a suspension (from `Oli.Delivery.Sections.unenroll/3`)
  defp remove_learner_role(state) do
    learner = ContextRoles.get_role(:context_learner)
    enrollment = Enrollment |> Repo.get!(state.enrollment_id) |> Repo.preload(:context_roles)

    case Enum.reject(enrollment.context_roles, &(&1.id == learner.id)) do
      [] ->
        enrollment |> Enrollment.changeset(%{status: :suspended}) |> Repo.update()

      remaining ->
        enrollment
        |> Enrollment.changeset(%{})
        |> Ecto.Changeset.put_assoc(:context_roles, remaining)
        |> Repo.update()
    end
  end

  @doc """
  Returns a suspended enrollment of `user_id` in `section` to enrolled and records
  `enrollment_changed`. An enrollment that is not suspended is `:not_found`.
  """
  def reinstate(%Context{} = context, %Section{} = section, user_id) do
    transaction(fn ->
      before = states(section.id, [user_id], :lock)

      with {:ok, %{status: :suspended} = state} <- fetch(before, user_id),
           {:ok, enrollment} <- write_status(state.enrollment_id, :enrolled),
           :ok <- record(context, section, [user_id], before, states(section.id, [user_id])) do
        {:ok, enrollment}
      else
        {:ok, _state} -> {:error, :not_found}
        error -> error
      end
    end)
  end

  ## Provisioning and self-enrollment

  @doc """
  Enrolls `user` in `section` with the roles of an LTI launch, joining the launch's
  transaction. A suspended enrollment is left as it is (`{:ok, :suspended}`). Records an
  event only when the enrollment was created or its roles or status changed.
  """
  def provision_lti(%Context{} = context, %Section{} = section, %User{} = user, context_roles) do
    transaction(
      fn ->
        before = states(section.id, [user.id], :lock)

        case Map.get(before, user.id) do
          %{status: :suspended} ->
            {:ok, :suspended}

          _ ->
            with {:ok, enrollment} <-
                   apply_lms_roles(section.id, user.id, context_roles, before[user.id]),
                 :ok <- record(context, section, [user.id], before, states(section.id, [user.id])) do
              {:ok, enrollment}
            end
        end
      end,
      :join
    )
  end

  defp apply_lms_roles(section_id, user_id, roles, previous) do
    if is_nil(previous) do
      Repo.insert!(%Enrollment{user_id: user_id, section_id: section_id},
        on_conflict: :nothing,
        conflict_target: [:user_id, :section_id]
      )
    end

    enrollment = locked_enrollment(user_id, section_id)

    case enrollment do
      %{status: :suspended} ->
        {:ok, :suspended}

      %{role_overridden: true} ->
        enrollment |> Ecto.Changeset.change(status: :enrolled) |> Repo.update()

      _ ->
        enrollment
        |> Ecto.Changeset.change(status: :enrolled)
        |> Ecto.Changeset.put_assoc(:context_roles, EctoProvider.Marshaler.to(roles))
        |> Repo.update()
    end
  end

  @doc """
  Enrolls `user` in `section` as a learner, as the open-and-free and guest enrollment pages
  do, and records `enrollment_changed` when the enrollment was created or changed.
  """
  def self_enroll(%Context{} = context, %Section{} = section, %User{} = user) do
    transaction(fn ->
      before = states(section.id, [user.id], :lock)

      with {:ok, enrollment} <-
             Sections.enroll(user.id, section.id, [context_role(:student)]),
           :ok <- record(context, section, [user.id], before, states(section.id, [user.id])) do
        {:ok, enrollment}
      end
    end)
  end

  # Returns the enrollment ID. An already active enrollment returns the ID read by the locked
  # `states/3`, without reading the row again.
  def ensure_preview_enrollment(context, section, user, role) do
    transaction(
      fn ->
        user_ids = [user.id]
        before = states(section.id, user_ids, :lock)

        case Map.get(before, user.id) do
          %{status: :enrolled, enrollment_id: id} ->
            {:ok, id}

          previous ->
            with {:ok, enrollment} <-
                   activate_preview_enrollment(previous, section.id, user.id, role),
                 :ok <-
                   record(context, section, user_ids, before, states(section.id, user_ids),
                     event: :enrollment_changed
                   ) do
              {:ok, enrollment.id}
            end
        end
      end,
      :join
    )
  end

  defp activate_preview_enrollment(nil, section_id, user_id, role),
    do: Sections.enroll(user_id, section_id, [ContextRoles.get_role(role)])

  defp activate_preview_enrollment(%{enrollment_id: id}, _section_id, _user_id, _role),
    do: write_status(id, :enrolled)

  @doc """
  Adds `role` to the enrollments of `user_ids` in `section`, creating the missing ones as
  enrolled and keeping the status of existing ones, and records one event per enrollment that
  was created or changed. Used by Scenarios and automation setup. Joins the caller's
  transaction when there is one.
  """
  def enroll(%Context{} = context, %Section{} = section, user_ids, role) do
    user_ids = Enum.uniq(user_ids)

    transaction(
      fn ->
        before = states(section.id, user_ids, :lock)

        with {:ok, enrollments} <- enroll_many(user_ids, section, role),
             :ok <- record(context, section, user_ids, before, states(section.id, user_ids)) do
          {:ok, enrollments}
        end
      end,
      :join
    )
  end

  defp enroll_many(user_ids, section, role) do
    case Sections.enroll(user_ids, section.id, [context_role(role)]) do
      {:ok, {:ok, enrollments}} -> {:ok, enrollments}
      {:error, reason} -> {:error, reason}
    end
  end

  ## Before and after states, events

  # The status and role names of the enrollments of `user_ids` in `section_id`, by user ID.
  # With `:lock`, the enrollment rows are locked in ID order.
  defp states(section_id, user_ids, lock \\ :no_lock) do
    query =
      from(e in Enrollment,
        where: e.section_id == ^section_id and e.user_id in ^user_ids,
        order_by: e.id,
        select: %{
          enrollment_id: e.id,
          user_id: e.user_id,
          status: e.status,
          role_overridden: e.role_overridden
        }
      )

    enrollments =
      case lock do
        :lock -> from(e in query, lock: "FOR NO KEY UPDATE")
        :no_lock -> query
      end
      |> Repo.all()

    enrollment_ids = Enum.map(enrollments, & &1.enrollment_id)

    roles =
      from(r in EnrollmentContextRole,
        where: r.enrollment_id in ^enrollment_ids,
        select: {r.enrollment_id, r.context_role_id}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Map.new(enrollments, fn enrollment ->
      role_ids = Map.get(roles, enrollment.enrollment_id, [])

      {enrollment.user_id,
       Map.merge(enrollment, %{
         role_ids: role_ids,
         context_roles: role_ids |> Enum.map(&role_name/1) |> Enum.sort()
       })}
    end)
  end

  defp role_name(role_id), do: Map.get(@role_names, role_id, "role_#{role_id}")

  defp fetch(states, user_id) do
    case Map.fetch(states, user_id) do
      {:ok, state} -> {:ok, state}
      :error -> {:error, :not_found}
    end
  end

  # Records one event per user of `user_ids` whose enrollment changed. `event:` fixes the
  # event type; otherwise a change that grants or removes the instructor role records
  # `instructor_access_changed` and any other change `enrollment_changed`.
  # `invitation_created` is recorded for every invited person, even when the enrollment was
  # already pending: a new invitation was sent.
  defp record(context, section, user_ids, before, after_states, opts \\ []) do
    proposals =
      Enum.flat_map(user_ids, fn user_id ->
        old = Map.get(before, user_id)
        new = Map.get(after_states, user_id)
        changes = Changes.diff(fields(old), fields(new), Fields.enrollment())
        event_type = Keyword.get_lazy(opts, :event, fn -> access_event(old, new) end)

        case {new || old, event_type, map_size(changes)} do
          {nil, _event_type, _size} ->
            []

          {_state, :invitation_created, _size} ->
            [proposal(section, user_id, new || old, event_type, changes)]

          {_state, _event_type, 0} ->
            []

          {state, event_type, _size} ->
            [proposal(section, user_id, state, event_type, changes)]
        end
      end)

    Support.record_many(context, proposals)
  end

  # New enrollments start without an override. Record only explicit changes to that default.
  defp fields(nil), do: %{role_overridden: false}
  defp fields(state), do: Map.take(state, [:status, :context_roles, :role_overridden])

  defp access_event(old, new) do
    instructor? = fn state -> state != nil and @instructor_role_id in state.role_ids end

    case instructor?.(old) == instructor?.(new) do
      true -> :enrollment_changed
      false -> :instructor_access_changed
    end
  end

  defp proposal(section, user_id, state, event_type, changes) do
    %{
      event_type: event_type,
      entity: {:enrollment, state.enrollment_id, %{}},
      scope: Support.scope(section),
      affected: {:user, user_id},
      event_key: "enrollment:#{state.enrollment_id}:#{event_type}",
      changes: changes
    }
  end

  ## Helpers

  defp context_role(:instructor), do: ContextRoles.get_role(:context_instructor)
  defp context_role(:student), do: ContextRoles.get_role(:context_learner)

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  # Runs `fun` (returning `{:ok, result}` or `{:error, reason}`) in a transaction that rolls
  # back on error. With `:join`, it runs in the caller's transaction when there is one (an
  # error there aborts the caller's transaction too: Ecto has no savepoints); otherwise a
  # caller's transaction is `:nested_transaction`.
  defp transaction(fun, mode \\ :own) do
    case {Repo.in_transaction?(), mode} do
      {true, :join} ->
        fun.()

      {true, :own} ->
        {:error, :nested_transaction}

      {false, _mode} ->
        Repo.transaction(fn ->
          case fun.() do
            {:ok, result} -> result
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
    end
  end
end
