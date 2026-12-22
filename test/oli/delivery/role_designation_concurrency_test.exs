defmodule Oli.Delivery.RoleDesignationConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Oli.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.User
  alias Oli.Auditing.LogEvent
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{RoleDesignation, Section}
  alias Oli.Repo

  test "an LMS update waiting on a manual change observes the committed override" do
    instructor = ContextRoles.get_role(:context_instructor)
    learner = ContextRoles.get_role(:context_learner)

    {admin, user, section, enrollment} =
      Sandbox.unboxed_run(Repo, fn ->
        admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)
        user = Repo.insert!(%User{sub: UUID.uuid4(), independent_learner: false})
        section = Repo.insert!(%Section{slug: UUID.uuid4()})
        {:ok, enrollment} = Sections.enroll(user.id, section.id, [learner])
        {admin, user, section, enrollment}
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.transaction(fn ->
          Repo.query!("SET LOCAL oli.audit_log_allow_mutation = 'on'")
          Repo.delete_all(from e in LogEvent, where: e.section_id == ^section.id)
        end)

        Repo.delete_all(
          from r in "enrollments_context_roles", where: r.enrollment_id == ^enrollment.id
        )

        Enum.each([enrollment, section, user, admin], &Repo.delete!/1)
      end)
    end)

    parent = self()

    editor =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact(fn ->
            result = RoleDesignation.change_role(admin, section.id, user.id, instructor.id)
            send(parent, :designated)

            receive do
              :commit -> result
            after
              5_000 -> flunk("Timed out waiting to commit role designation")
            end
          end)
        end)
      end)

    assert_receive :designated, 5_000

    launch =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          send(parent, :reconciling)
          RoleDesignation.reconcile_lms_enrollment(user, section, [learner])
        end)
      end)

    assert_receive :reconciling, 5_000
    assert Task.yield(launch, 50) == nil
    send(editor.pid, :commit)
    assert {:ok, %{role_overridden: true}} = Task.await(editor)
    assert {:ok, %{role_overridden: true, context_roles: [role]}} = Task.await(launch)
    assert role.id == instructor.id
  end
end
