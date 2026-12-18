defmodule Oli.Delivery.Sections.AuditedEnrollmentsTest do
  use Oli.DataCase

  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.{User, UserToken}
  alias Oli.Auditing.Context
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{Audited, Enrollment, SectionInvite, SectionInvites}

  @learner ContextRoles.get_role(:context_learner)
  @instructor ContextRoles.get_role(:context_instructor)

  setup do
    section = insert(:section, open_and_free: true, registration_open: true)
    instructor = insert(:user)
    {:ok, _} = Sections.enroll(instructor.id, section.id, [@instructor])

    %{
      section: section,
      instructor: instructor,
      context: Context.for_actor(instructor, source: :ui)
    }
  end

  describe "invite_to_section/4" do
    test "creates accounts for new emails and invites them as pending", %{
      section: section,
      context: context,
      instructor: instructor
    } do
      assert {:ok, [%{sent_to: "new.person@example.edu", token: token}]} =
               Audited.invite_to_section(context, section, ["New.Person@example.edu"], :student)

      user = Repo.get_by!(User, email: "new.person@example.edu")
      enrollment = Repo.get_by!(Enrollment, user_id: user.id, section_id: section.id)
      assert enrollment.status == :pending_confirmation

      assert_audited(:account_created, affected_user_id: user.id, actor: instructor)

      event =
        assert_audited(:invitation_created,
          section_id: section.id,
          affected_user_id: user.id,
          actor: instructor
        )

      assert {event.entity_type, event.entity_id} == {:enrollment, to_string(enrollment.id)}

      assert event.changes == %{
               "status" => %{"operation" => "set", "after" => "pending_confirmation"},
               "context_roles" => %{"operation" => "set", "after" => ["learner"]}
             }

      refute inspect(stored_audit_fields(event)) =~ token
    end

    test "invites a person who is not enrolled with the instructor role", %{
      section: section,
      context: context
    } do
      user = insert(:user, independent_learner: true)

      assert {:ok, [_]} = Audited.invite_to_section(context, section, [user.email], :instructor)

      event = assert_audited(:invitation_created, affected_user_id: user.id)
      assert event.changes["context_roles"] == %{"operation" => "set", "after" => ["instructor"]}
    end

    test "returns rejected and suspended people to pending and replaces only this section's tokens",
         %{section: section, context: context} do
      rejected = insert(:user, independent_learner: true)
      suspended = insert(:user, independent_learner: true)
      other_section = insert(:section)

      {:ok, _} = Sections.enroll(rejected.id, section.id, [@learner], :rejected)
      {:ok, _} = Sections.enroll(suspended.id, section.id, [@learner], :suspended)

      for user <- [rejected, suspended] do
        insert(:user_token, user: user, context: "enrollment_invitation:#{section.slug}")
        insert(:user_token, user: user, context: "enrollment_invitation:#{other_section.slug}")
      end

      assert {:ok, email_data} =
               Audited.invite_to_section(
                 context,
                 section,
                 [rejected.email, suspended.email, rejected.email],
                 :student
               )

      assert length(email_data) == 2

      for {user, previous} <- [{rejected, "rejected"}, {suspended, "suspended"}] do
        assert Repo.get_by!(Enrollment, user_id: user.id, section_id: section.id).status ==
                 :pending_confirmation

        event = assert_audited(:invitation_created, affected_user_id: user.id)

        assert event.changes == %{
                 "status" => %{
                   "operation" => "set",
                   "before" => previous,
                   "after" => "pending_confirmation"
                 }
               }

        tokens =
          Repo.all(from(t in UserToken, where: t.user_id == ^user.id, select: t.context))

        assert Enum.sort(tokens) ==
                 Enum.sort([
                   "enrollment_invitation:#{section.slug}",
                   "enrollment_invitation:#{other_section.slug}"
                 ])
      end
    end

    test "re-inviting a pending person records a new invitation without status changes", %{
      section: section,
      context: context
    } do
      pending = insert(:user, independent_learner: true)
      {:ok, _} = Sections.enroll(pending.id, section.id, [@learner], :pending_confirmation)

      assert {:ok, [_]} = Audited.invite_to_section(context, section, [pending.email], :student)

      assert assert_audited(:invitation_created, affected_user_id: pending.id).changes == %{}
    end

    test "leaves enrolled people out", %{section: section, context: context} do
      enrolled = insert(:user, independent_learner: true)
      {:ok, _} = Sections.enroll(enrolled.id, section.id, [@learner])

      assert {:ok, []} = Audited.invite_to_section(context, section, [enrolled.email], :student)
      assert audit_events(:invitation_created, affected_user_id: enrolled.id) == []
    end

    test "nothing is invited when the events cannot be recorded", %{
      section: section,
      context: context
    } do
      reject_audit_inserts()

      assert {:error, %Oli.Auditing.Error{code: :insert_failed}} =
               capture_log_result(fn ->
                 Audited.invite_to_section(context, section, ["unrecorded@example.edu"], :student)
               end)

      refute Repo.get_by(User, email: "unrecorded@example.edu")
    end

    test "nothing is invited when an event is invalid", %{section: section, context: context} do
      user = insert(:user, independent_learner: true)

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.invite_to_section(
                 invalid_audit_context(context),
                 section,
                 [user.email],
                 :student
               )

      refute Repo.get_by(Enrollment, user_id: user.id, section_id: section.id)
    end
  end

  describe "accepting and rejecting an invitation" do
    setup %{section: section} do
      invitee = insert(:user, independent_learner: true)
      {:ok, _} = Sections.enroll(invitee.id, section.id, [@learner], :pending_confirmation)
      %{invitee: invitee}
    end

    test "acceptance enrolls the invitee, who is the actor", %{section: section, invitee: invitee} do
      context = Context.for_actor(invitee, source: :ui)

      assert {:ok, %Enrollment{status: :enrolled} = enrollment} =
               Audited.accept_invitation(context, section, invitee)

      event = assert_audited(:invitation_accepted, affected_user_id: invitee.id, actor: invitee)
      assert event.entity_id == to_string(enrollment.id)
      assert enrollment.user_id == invitee.id

      assert event.changes == %{
               "status" => %{
                 "operation" => "set",
                 "before" => "pending_confirmation",
                 "after" => "enrolled"
               }
             }

      assert {:ok, _} = Audited.accept_invitation(context, section, invitee)
      assert length(audit_events(:invitation_accepted, affected_user_id: invitee.id)) == 1
    end

    test "acceptance with the account change records both", %{section: section, invitee: invitee} do
      enrollment = Repo.get_by!(Enrollment, user_id: invitee.id, section_id: section.id)

      assert {:ok, _} =
               Oli.Accounts.accept_user_invitation(invitee, enrollment, %{
                 "given_name" => "Ada",
                 "family_name" => "Student",
                 "password" => "a valid password 1",
                 "password_confirmation" => "a valid password 1"
               })

      assert_audited(:account_updated, affected_user_id: invitee.id, actor: invitee)
      assert_audited(:invitation_accepted, affected_user_id: invitee.id, actor: invitee)
    end

    test "rejection records the status change", %{section: section, invitee: invitee} do
      context = Context.for_actor(invitee, source: :ui)

      assert {:ok, %Enrollment{status: :rejected}} =
               Audited.reject_invitation(context, section, invitee)

      event = assert_audited(:enrollment_changed, affected_user_id: invitee.id, actor: invitee)
      assert event.changes["status"]["after"] == "rejected"
    end
  end

  describe "invitation links" do
    test "creation and deletion record the link without its code", %{
      section: section,
      context: context
    } do
      expires = SectionInvites.expire_after(section, Oli.Utils.Time.now(), :one_day)

      assert {:ok, invite} = Audited.create_section_invite(context, section, expires)

      created = assert_audited(:invitation_created, entity_id: to_string(invite.id))
      assert {created.entity_type, created.affected_user_id} == {:invitation, nil}
      assert Map.keys(created.changes) == ["date_expires"]
      refute inspect(stored_audit_fields(created)) =~ invite.slug

      assert {:ok, _} = Audited.delete_section_invite(context, section, invite.id)

      revoked = assert_audited(:invitation_revoked, entity_id: to_string(invite.id))
      assert revoked.section_id == section.id
      refute Repo.get(SectionInvite, invite.id)
    end

    test "a link of another section is not found", %{section: section, context: context} do
      other_section = insert(:section)
      expires = SectionInvites.expire_after(other_section, Oli.Utils.Time.now(), :one_day)
      {:ok, invite} = Audited.create_section_invite(context, other_section, expires)

      assert {:error, :not_found} = Audited.delete_section_invite(context, section, invite.id)
      assert Repo.get(SectionInvite, invite.id)
    end
  end

  describe "role changes, suspension, and reinstatement" do
    setup %{section: section} do
      student = insert(:user)
      {:ok, enrollment} = Sections.enroll(student.id, section.id, [@learner])
      %{student: student, enrollment: enrollment}
    end

    test "granting the instructor role records instructor access", %{
      section: section,
      context: context,
      instructor: instructor,
      student: student,
      enrollment: enrollment
    } do
      assert {:ok, _} = Audited.change_enrollment_role(context, section, student.id, :instructor)

      assert Sections.get_user_role_from_enrollment(
               Sections.get_enrollment(section.slug, student.id)
             ) ==
               3

      event =
        assert_audited(:instructor_access_changed,
          affected_user_id: student.id,
          actor: instructor
        )

      assert event.entity_id == to_string(enrollment.id)

      assert event.changes == %{
               "context_roles" => %{
                 "operation" => "set",
                 "before" => ["learner"],
                 "after" => ["instructor"]
               }
             }

      assert {:ok, _} = Audited.change_enrollment_role(context, section, student.id, :instructor)
      assert length(audit_events(:instructor_access_changed, affected_user_id: student.id)) == 1
    end

    test "a person without an enrollment is not found", %{section: section, context: context} do
      assert {:error, :not_found} =
               Audited.change_enrollment_role(context, section, insert(:user).id, :student)
    end

    test "suspending a learner and reinstating them", %{
      section: section,
      context: context,
      student: student
    } do
      assert {:ok, %Enrollment{status: :suspended}} =
               Audited.suspend_enrollment(context, section, student.id)

      [suspended] = audit_events(:enrollment_changed, affected_user_id: student.id)

      assert suspended.changes["status"] == %{
               "operation" => "set",
               "before" => "enrolled",
               "after" => "suspended"
             }

      assert {:ok, %Enrollment{status: :enrolled}} =
               Audited.reinstate_enrollment(context, section, student.id)

      assert [_suspended, reinstated] =
               audit_events(:enrollment_changed, affected_user_id: student.id)

      assert reinstated.changes["status"]["after"] == "enrolled"

      assert {:error, :not_found} = Audited.reinstate_enrollment(context, section, student.id)
    end

    test "suspending a learner who is also an instructor removes only the learner role", %{
      section: section,
      context: context,
      student: student
    } do
      {:ok, _} = Sections.enroll(student.id, section.id, [@learner, @instructor])

      assert {:ok, %Enrollment{status: :enrolled}} =
               Audited.suspend_enrollment(context, section, student.id)

      event = assert_audited(:enrollment_changed, affected_user_id: student.id)

      assert event.changes == %{
               "context_roles" => %{
                 "operation" => "set",
                 "before" => ["instructor", "learner"],
                 "after" => ["instructor"]
               }
             }
    end

    test "suspending an instructor-only enrollment changes nothing", %{
      section: section,
      context: context,
      instructor: instructor
    } do
      assert {:ok, %Enrollment{status: :enrolled}} =
               Audited.suspend_enrollment(context, section, instructor.id)

      assert audit_events(:enrollment_changed, affected_user_id: instructor.id) == []
    end

    test "nothing changes when the event is invalid", %{
      section: section,
      context: context,
      student: student
    } do
      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.suspend_enrollment(invalid_audit_context(context), section, student.id)

      assert Repo.get_by!(Enrollment, user_id: student.id, section_id: section.id).status ==
               :enrolled
    end
  end

  describe "provision_lti_enrollment/4" do
    setup do
      %{context: Context.for_system(:provider_provisioning)}
    end

    test "records a new enrollment and a role change, but not a repeated launch", %{
      section: section,
      context: context
    } do
      user = insert(:user)

      assert {:ok, %Enrollment{}} =
               Audited.provision_lti_enrollment(context, section, user, [@learner])

      created =
        assert_audited(:enrollment_changed,
          affected_user_id: user.id,
          actor: {:system, :provider_provisioning}
        )

      assert created.changes["status"] == %{"operation" => "set", "after" => "enrolled"}

      assert {:ok, _} = Audited.provision_lti_enrollment(context, section, user, [@learner])
      assert length(audit_events(:enrollment_changed, affected_user_id: user.id)) == 1

      assert {:ok, _} = Audited.provision_lti_enrollment(context, section, user, [@instructor])
      assert_audited(:instructor_access_changed, affected_user_id: user.id)
    end

    test "leaves a suspended enrollment as it is", %{section: section, context: context} do
      user = insert(:user)
      {:ok, _} = Sections.enroll(user.id, section.id, [@learner], :suspended)

      assert {:ok, :suspended} =
               Audited.provision_lti_enrollment(context, section, user, [@learner])

      assert Repo.get_by!(Enrollment, user_id: user.id, section_id: section.id).status ==
               :suspended

      assert audit_events(:enrollment_changed, affected_user_id: user.id) == []
    end

    test "joins the launch's transaction", %{section: section, context: context} do
      user = insert(:user)

      assert {:ok, {:ok, %Enrollment{}}} =
               Repo.transaction(fn ->
                 Audited.provision_lti_enrollment(context, section, user, [@learner])
               end)

      assert_audited(:enrollment_changed, affected_user_id: user.id)
    end
  end

  describe "self_enroll/3 and enroll_users/4" do
    test "a learner enrolling themselves is the actor", %{section: section} do
      user = insert(:user, independent_learner: true)
      context = Context.for_actor(user, source: :ui)

      assert {:ok, %Enrollment{}} = Audited.self_enroll(context, section, user)
      assert_audited(:enrollment_changed, affected_user_id: user.id, actor: user)

      assert {:ok, _} = Audited.self_enroll(context, section, user)
      assert length(audit_events(:enrollment_changed, affected_user_id: user.id)) == 1
    end

    test "taking over an LMS enrollment records the ownership change", %{
      section: section,
      context: context
    } do
      student = insert(:user)
      {:ok, enrollment} = Sections.enroll(student.id, section.id, [@learner])
      enrollment |> Ecto.Changeset.change(managed_by: :lms) |> Repo.update!()
      assert {:ok, _} = Audited.enroll_users(context, section, [student.id], :student)
      event = assert_audited(:enrollment_changed, affected_user_id: student.id)
      assert %{"before" => "lms", "after" => "torus"} = event.changes["managed_by"]
    end

    test "enrolling several people records one event each and keeps existing status", %{
      section: section,
      context: context
    } do
      [first, second] = insert_pair(:user)
      {:ok, _} = Sections.enroll(second.id, section.id, [@instructor], :pending_confirmation)

      assert {:ok, [_, _]} =
               Audited.enroll_users(context, section, [first.id, second.id, first.id], :student)

      assert_audited(:enrollment_changed, affected_user_id: first.id)

      event = assert_audited(:enrollment_changed, affected_user_id: second.id)

      assert event.changes == %{
               "context_roles" => %{
                 "operation" => "set",
                 "before" => ["instructor"],
                 "after" => ["instructor", "learner"]
               }
             }

      assert Repo.get_by!(Enrollment, user_id: second.id, section_id: section.id).status ==
               :pending_confirmation
    end

    test "commands with their own transaction refuse to nest", %{
      section: section,
      context: context
    } do
      user = insert(:user)

      assert {:ok, {:error, :nested_transaction}} =
               Repo.transaction(fn -> Audited.self_enroll(context, section, user) end)
    end
  end

  test "the generic enrollment writer refuses access fields", %{section: section} do
    user = insert(:user)
    {:ok, enrollment} = Sections.enroll(user.id, section.id, [@learner])

    assert {:error, :protected} = Sections.update_enrollment(enrollment, %{status: :suspended})
    assert {:ok, _} = Sections.update_enrollment(enrollment, %{state: %{"visited" => true}})
  end

  defp capture_log_result(fun) do
    {result, _log} = ExUnit.CaptureLog.with_log(fun)
    result
  end
end
