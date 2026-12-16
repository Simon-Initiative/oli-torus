defmodule Oli.Delivery.Sections.RoleDesignation do
  @moduledoc "Manual section role assignments and LMS enrollment role reconciliation."

  import Ecto.Changeset
  import Ecto.Query

  alias Lti_1p3.DataProviders.EctoProvider.Marshaler
  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts
  alias Oli.Accounts.{Author, User}
  alias Oli.Delivery.{Enrollments, Sections}
  alias Oli.Delivery.Sections.{Enrollment, Section}
  alias Oli.Repo

  @instructor ContextRoles.get_role(:context_instructor)
  @learner ContextRoles.get_role(:context_learner)
  @mentor ContextRoles.get_role(:context_mentor)
  @manager_ids Enum.map(
                 [:context_administrator, :context_instructor, :context_content_developer],
                 &ContextRoles.get_role(&1).id
               )

  @doc "Whether this section can receive role updates from an LMS."
  def lti?(%Section{type: :enrollable, open_and_free: false}), do: true
  def lti?(_), do: false

  @doc "The role choices offered by the section's manual role editor."
  def options(section) do
    roles = [{"Instructor", @instructor}, {"Student", @learner}]
    if section.uses_facilitator, do: roles ++ [{"Facilitator", @mentor}], else: roles
  end

  @doc "Whether the section recognizes the assigned Mentor role as Facilitator."
  def facilitator?(section, roles) do
    section.uses_facilitator and ContextRoles.contains_role?(roles, @mentor)
  end

  @doc "The displayed designation for the enrollment's assigned roles, or nil for an unmapped set."
  def selected_role_id(section, roles) do
    cond do
      facilitator?(section, roles) -> @mentor.id
      ContextRoles.contains_role?(roles, @instructor) -> @instructor.id
      ContextRoles.contains_role?(roles, @learner) -> @learner.id
      true -> nil
    end
  end

  @doc "Checks the current section roles or administrator rights of the signed-in actor."
  def can_manage?(%Author{id: id}, %Section{type: :enrollable}),
    do: Accounts.is_admin?(Accounts.get_author(id))

  def can_manage?(%User{is_preview: true}, _section), do: false

  def can_manage?(%User{} = user, %Section{type: :enrollable} = section) do
    case Sections.get_enrollment(section.slug, user.id) |> Repo.preload(:context_roles) do
      nil ->
        lti?(section) and Sections.platform_admin_for_section?(user, section.slug)

      enrollment ->
        ids = Enum.map(enrollment.context_roles, & &1.id)

        cond do
          facilitator?(section, enrollment.context_roles) -> false
          Enum.any?(ids, &(&1 in @manager_ids)) -> true
          true -> Sections.platform_admin_for_section?(user, section.slug)
        end
    end
  end

  def can_manage?(_, _), do: false

  @doc "Replaces all assigned roles with the chosen role, or clears only the LTI override."
  def change_role(actor, section_id, user_id, choice) do
    Repo.transact(fn ->
      with %Section{status: :active} = section <- lock_section(section_id),
           true <- can_manage?(actor, section),
           %Enrollment{status: :enrolled} = enrollment <- locked_enrollment(user_id, section_id) do
        with {:ok, updated} <- designate(enrollment, section, choice) do
          Enrollments.record(enrollment, updated, "designation", actor)
          {:ok, updated}
        end
      else
        _ -> {:error, :not_allowed}
      end
    end)
  end

  defp designate(enrollment, section, :clear_override) do
    case lti?(section) do
      true -> enrollment |> change(role_overridden: false) |> Repo.update()
      false -> {:error, :not_allowed}
    end
  end

  defp designate(enrollment, section, role_id) do
    case Enum.find(options(section), fn {_label, role} -> role.id == role_id end) do
      nil ->
        {:error, :invalid_role}

      {_label, role} ->
        changeset =
          if lti?(section),
            do: change(enrollment, role_overridden: true),
            else: change(enrollment)

        changeset
        |> put_assoc(:context_roles, Marshaler.to([role]))
        |> Repo.update()
    end
  end

  @doc """
  Applies an active LMS membership during launch or roster sync. Preserves suspended
  enrollments and manually overridden roles. Locks the same enrollment as the editor.
  """
  def reconcile_lms_enrollment(%User{} = user, %Section{} = section, roles) do
    Repo.transact(fn ->
      section = lock_section(section.id)

      with :ok <- Sections.ensure_enrollment_allowed(user, section),
           false <- section.open_and_free,
           :ok <- Oli.Lti.LmsIdentity.pin_authority(section) do
        previous = locked_enrollment(user.id, section.id)
        enrollment = previous || insert_lms_enrollment(user.id, section.id)

        case enrollment do
          %{status: :suspended} ->
            {:ok, enrollment}

          %{role_overridden: true} ->
            persist_launch(
              previous,
              change(enrollment, status: :enrolled, lms_membership_status: :active)
            )

          _ ->
            changeset =
              enrollment
              |> change(status: :enrolled, lms_membership_status: :active)
              |> put_assoc(:context_roles, Marshaler.to(roles))

            persist_launch(previous, changeset)
        end
      else
        true -> {:error, :not_lti_section}
        error -> error
      end
    end)
  end

  defp persist_launch(previous, changeset) do
    with {:ok, updated} <- Repo.update(changeset) do
      Enrollments.record(previous, updated, "lti_launch", %User{id: updated.user_id})
      {:ok, updated}
    end
  end

  defp lock_section(id), do: Repo.one!(from s in Section, where: s.id == ^id, lock: "FOR UPDATE")

  defp insert_lms_enrollment(user_id, section_id) do
    Repo.insert!(%Enrollment{user_id: user_id, section_id: section_id, managed_by: :lms},
      on_conflict: :nothing,
      conflict_target: [:user_id, :section_id]
    )

    locked_enrollment(user_id, section_id)
  end

  defp locked_enrollment(user_id, section_id) do
    Repo.one(
      from e in Enrollment,
        where: e.user_id == ^user_id and e.section_id == ^section_id,
        lock: "FOR UPDATE",
        preload: :context_roles
    )
  end

  @doc "Checks for active enrollments whose entire section role set is Mentor."
  def mentor_only_enrollment?(section_id) do
    Repo.exists?(
      from e in Enrollment,
        join: role in assoc(e, :context_roles),
        where: e.section_id == ^section_id and e.status == :enrolled,
        group_by: e.id,
        having: count(role.id) == 1 and min(role.id) == ^@mentor.id
    )
  end
end
