defmodule Oli.Delivery.RoleDesignationTest do
  use Oli.DataCase, async: true

  import Oli.Factory

  alias Lti_1p3.Roles.{ContextRoles, PlatformRoles}
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.RoleDesignation

  @instructor ContextRoles.get_role(:context_instructor)
  @learner ContextRoles.get_role(:context_learner)
  @mentor ContextRoles.get_role(:context_mentor)

  test "a locked administrator cannot use stale credentials for role or setting changes" do
    section = insert(:section, type: :enrollable, uses_facilitator: false)
    admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)
    target = insert(:user)
    Sections.enroll(target.id, section.id, [@learner])

    admin
    |> Ecto.Changeset.change(locked_at: DateTime.utc_now() |> DateTime.truncate(:second))
    |> Repo.update!()

    assert {:error, :not_allowed} =
             RoleDesignation.change_role(admin, section.id, target.id, @instructor.id)

    assert {:error, changeset} =
             Sections.update_section_details(section, %{"uses_facilitator" => true}, admin)

    assert changeset.errors[:uses_facilitator]
  end

  test "checks current permissions, target enrollment, role choice and delivery mode on each write" do
    section = insert(:section, type: :enrollable)
    actor = insert(:user)
    target = insert(:user)
    {:ok, enrollment} = Sections.enroll(target.id, section.id, [@learner])
    Sections.enroll(actor.id, section.id, [@instructor])

    assert {:error, :invalid_role} =
             RoleDesignation.change_role(actor, section.id, target.id, @mentor.id)

    assert {:error, :invalid_role} =
             RoleDesignation.change_role(actor, section.id, target.id, 999)

    assert {:error, :not_allowed} =
             RoleDesignation.change_role(nil, section.id, target.id, @instructor.id)

    assert {:error, :not_allowed} =
             RoleDesignation.change_role(
               actor,
               insert(:section, type: :enrollable).id,
               target.id,
               @instructor.id
             )

    for role <- [@learner, @mentor] do
      Sections.enroll(actor.id, section.id, [role])

      assert {:error, :not_allowed} =
               RoleDesignation.change_role(actor, section.id, target.id, @instructor.id)

      assert {:error, changeset} =
               Sections.update_section_details(section, %{"uses_facilitator" => "true"}, actor)

      assert changeset.errors[:uses_facilitator]
    end

    refute Repo.reload!(enrollment).role_overridden

    admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)

    {:ok, section} =
      Sections.update_section_details(section, %{"uses_facilitator" => "true"}, admin)

    Sections.enroll(actor.id, section.id, [@instructor, @mentor])
    refute RoleDesignation.can_manage?(actor, section)

    assert {:ok, %{role_overridden: true}} =
             RoleDesignation.change_role(admin, section.id, target.id, @learner.id)

    Sections.enroll(target.id, section.id, [@learner], :suspended)

    assert {:error, :not_allowed} =
             RoleDesignation.change_role(admin, section.id, target.id, :clear_override)

    archived = insert(:section, type: :enrollable, status: :archived)
    Sections.enroll(target.id, archived.id, [@learner])

    assert {:error, :not_allowed} =
             RoleDesignation.change_role(admin, archived.id, target.id, @instructor.id)

    dd = insert(:section, type: :enrollable, open_and_free: true)
    Sections.enroll(target.id, dd.id, [@learner])

    assert {:error, :not_allowed} =
             RoleDesignation.change_role(admin, dd.id, target.id, :clear_override)
  end

  for role <- [:institution_administrator, :system_administrator] do
    @platform_role PlatformRoles.get_role(role)

    test "LMS #{role} authority stays within its issuing institution, including after enrollment" do
      home = insert(:section, type: :enrollable)
      other = insert(:section, type: :enrollable)
      admin = insert(:user, independent_learner: false, lti_institution_id: home.institution_id)
      {:ok, admin} = Oli.TestHelpers.put_platform_roles_fixture(admin, [@platform_role])

      # Simulate existing sections whose institution differs from their deployment's owner.
      home |> change(institution_id: other.institution_id) |> Repo.update!()
      other |> change(institution_id: admin.lti_institution_id) |> Repo.update!()
      section_without_deployment = insert(:section, type: :enrollable, lti_1p3_deployment: nil)

      section_without_deployment
      |> change(institution_id: admin.lti_institution_id)
      |> Repo.update!()

      assert Sections.is_admin?(admin, home.slug)
      refute Sections.is_admin?(admin, other.slug)
      refute Sections.is_admin?(admin, section_without_deployment.slug)
      assert RoleDesignation.can_manage?(admin, home)
      refute RoleDesignation.can_manage?(admin, other)
      refute RoleDesignation.can_manage?(%{admin | is_preview: true}, home)

      {:ok, _} = Sections.enroll(admin.id, home.id, [@learner])
      {:ok, _} = Sections.enroll(admin.id, other.id, [@learner])
      assert RoleDesignation.can_manage?(admin, home)
      refute RoleDesignation.can_manage?(admin, other)

      student = insert(:user)
      {:ok, _} = Sections.enroll(student.id, other.id, [@learner])

      assert {:error, :not_allowed} =
               RoleDesignation.change_role(admin, other.id, student.id, @instructor.id)

      assert {:error, changeset} =
               Sections.update_section_details(other, %{"uses_facilitator" => true}, admin)

      assert changeset.errors[:uses_facilitator]

      {:ok, _} = Sections.enroll(admin.id, other.id, [@instructor])
      assert RoleDesignation.can_manage?(admin, other)
    end
  end

  test "an open session rechecks the administrator's current institution" do
    section = insert(:section, type: :enrollable)
    admin = insert(:user, independent_learner: false, lti_institution_id: section.institution_id)

    {:ok, admin} =
      Oli.TestHelpers.put_platform_roles_fixture(admin, [
        PlatformRoles.get_role(:institution_administrator)
      ])

    {:ok, _} = Sections.enroll(admin.id, section.id, [@learner])
    assert RoleDesignation.can_manage?(admin, section)

    admin |> change(lti_institution_id: nil) |> Repo.update!()
    refute RoleDesignation.can_manage?(admin, section)
  end

  test "reconciliation provisions once and preserves the entire overridden role set" do
    section = insert(:section, type: :enrollable)
    user = insert(:user, independent_learner: false)

    {:ok, enrollment} =
      RoleDesignation.reconcile_lms_enrollment(user, section, [@instructor, @learner])

    refute enrollment.role_overridden
    enrollment |> change(role_overridden: true) |> Repo.update!()
    assert {:ok, preserved} = RoleDesignation.reconcile_lms_enrollment(user, section, [@mentor])
    assert preserved.id == enrollment.id
    assert Enum.sort(Enum.map(preserved.context_roles, & &1.id)) == [@instructor.id, @learner.id]

    assert RoleDesignation.selected_role_id(section, []) == nil
    assert RoleDesignation.selected_role_id(section, [@mentor, @learner]) == @learner.id

    assert RoleDesignation.selected_role_id(%{section | uses_facilitator: true}, [
             @instructor,
             @mentor
           ]) == @mentor.id
  end
end
