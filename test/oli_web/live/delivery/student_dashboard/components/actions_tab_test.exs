defmodule OliWeb.Delivery.StudentDashboard.Components.ActionsTabTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Oli.Factory
  import Phoenix.LiveViewTest
  import Ecto.Query, only: [where: 3, limit: 2]
  import ExUnit.CaptureLog

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Enrollment
  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.Payment
  alias OliWeb.Components.Delivery.Actions

  defp live_view_students_actions_route(
         section_slug,
         student_id,
         tab
       ) do
    Routes.live_path(
      OliWeb.Endpoint,
      OliWeb.Delivery.StudentDashboard.StudentDashboardLive,
      section_slug,
      student_id,
      tab
    )
  end

  defp enrolled_student_and_instructor(%{section: section, instructor: instructor}) do
    student = insert(:user)

    {:ok, student_enrollment} =
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

    Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
    %{student: student, student_enrollment: student_enrollment}
  end

  defp create_section_with_requires_payment(_) do
    section =
      insert(:section, %{
        requires_payment: true,
        amount: Money.new(1000, "USD")
      })

    [section: section]
  end

  describe "user" do
    test "cannot access page when it is not logged in", %{conn: conn} do
      section = insert(:section)
      student = insert(:user)

      redirect_path =
        "/users/log_in"

      assert {:error, {:redirect, %{to: ^redirect_path}}} =
               live(
                 conn,
                 live_view_students_actions_route(section.slug, student.id, :actions)
               )
    end
  end

  describe "student" do
    setup [:user_conn]

    test "cannot access page", %{user: user, conn: conn} do
      section = insert(:section)
      redirect_path = "/unauthorized"

      assert {:error, {:redirect, %{to: ^redirect_path}}} =
               live(
                 conn,
                 live_view_students_actions_route(section.slug, user.id, :actions)
               )
    end
  end

  describe "instructor" do
    setup [:instructor_conn, :section_without_pages]

    test "cannot access page if not enrolled to section", %{
      conn: conn,
      section: section
    } do
      student = insert(:user)
      redirect_path = "/unauthorized"

      assert {:error, {:redirect, %{to: ^redirect_path}}} =
               live(
                 conn,
                 live_view_students_actions_route(section.slug, student.id, :actions)
               )
    end

    test "can access page if enrolled to section", %{
      conn: conn,
      section: section,
      instructor: instructor
    } do
      student = insert(:user)
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, view, _html} =
        live(
          conn,
          live_view_students_actions_route(section.slug, student.id, :actions)
        )

      # Actions tab is the selected one
      assert has_element?(
               view,
               ~s{a[href="#{live_view_students_actions_route(section.slug, student.id, :actions)}"].border-b-2},
               "Actions"
             )
    end

    test "an instructor cannot bypass or invalidate payment through component events", ctx do
      %{student: student, student_enrollment: enrollment} = enrolled_student_and_instructor(ctx)

      {:ok, section} =
        Oli.TestHelpers.put_section_fields(ctx.section, %{
          requires_payment: true,
          amount: Money.new(1000, "USD")
        })

      {:ok, view, _} = open_actions(ctx.conn, section, student)
      target = with_target(view, "#student_actions")

      render_click(target, "bypass_payment", %{
        "enrollment_id" => enrollment.id,
        "bypassed_by_user_id" => ctx.instructor.id
      })

      refute Paywall.has_paid?(enrollment)

      {:ok, payment} =
        Paywall.create_payment(%{
          generation_date: DateTime.utc_now(),
          amount: Money.new(50, "USD"),
          section_id: section.id,
          enrollment_id: enrollment.id
        })

      render_click(target, "invalidate_payment")
      assert Oli.Repo.get!(Payment, payment.id).type == :direct
    end

    test "enrollment events recheck instructor privileges on an open component", ctx do
      %{student: student, student_enrollment: enrollment} = enrolled_student_and_instructor(ctx)
      {:ok, view, _} = open_actions(ctx.conn, ctx.section, student)
      instructor_enrollment = Sections.get_enrollment(ctx.section.slug, ctx.instructor.id)
      instructor_enrollment |> Ecto.Changeset.change(status: :suspended) |> Oli.Repo.update!()
      target = with_target(view, "#student_actions")
      render_click(target, "unenroll")
      assert Oli.Repo.get!(Enrollment, enrollment.id).status == :enrolled
      enrollment |> Ecto.Changeset.change(status: :suspended) |> Oli.Repo.update!()
      render_click(target, "re_enroll")
      assert Oli.Repo.get!(Enrollment, enrollment.id).status == :suspended
    end

    test "can unenroll students", %{
      section: section,
      conn: conn,
      instructor: instructor
    } do
      student = insert(:user)
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, view, _html} =
        live(conn, live_view_students_actions_route(section.slug, student.id, :actions))

      # Actions tab is the selected one
      assert has_element?(
               view,
               ~s{a[href="#{live_view_students_actions_route(section.slug, student.id, :actions)}"].border-b-2},
               "Actions"
             )

      assert has_element?(view, "button", "Unenroll")
      assert has_element?(view, "select[name=filter_by_role_id]")
      refute has_element?(view, "button", "Re-enroll")

      view
      |> with_target("#student_actions")
      |> render_click("unenroll", %{})

      assert_redirected(
        view,
        ~p"/sections/#{section.slug}/manage"
      )

      assert Enrollment
             |> where([e], e.user_id == ^student.id and e.section_id == ^section.id)
             |> limit(1)
             |> Oli.Repo.one()
             |> Map.get(:status) == :suspended

      event =
        assert_audited(:enrollment_changed,
          section_id: section.id,
          affected_user_id: student.id,
          actor: instructor,
          source: :ui
        )

      assert event.changes["status"]["after"] == "suspended"
    end

    test "can re-enroll students that were suspended", %{
      section: section,
      conn: conn,
      instructor: instructor
    } do
      student = insert(:user)
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])
      unenroll_fixture(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, view, _html} =
        live(conn, live_view_students_actions_route(section.slug, student.id, :actions))

      # Actions tab is the selected one
      assert has_element?(
               view,
               ~s{a[href="#{live_view_students_actions_route(section.slug, student.id, :actions)}"].border-b-2},
               "Actions"
             )

      assert has_element?(view, "button", "Re-enroll")
      refute has_element?(view, "button", "Unenroll")

      view
      |> with_target("#student_actions")
      |> render_click("re_enroll", %{})

      assert_redirected(
        view,
        ~p"/sections/#{section.slug}/manage"
      )

      assert Enrollment
             |> where([e], e.user_id == ^student.id and e.section_id == ^section.id)
             |> limit(1)
             |> Oli.Repo.one()
             |> Map.get(:status) == :enrolled

      event =
        assert_audited(:enrollment_changed,
          affected_user_id: student.id,
          actor: instructor,
          source: :ui
        )

      assert event.changes["status"] == %{
               "operation" => "set",
               "before" => "suspended",
               "after" => "enrolled"
             }
    end

    test "displays an error message when enrollment was not found", %{
      section: section,
      conn: conn,
      instructor: instructor
    } do
      student = insert(:user)
      # Does not enroll student
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} =
        live(conn, live_view_students_actions_route(section.slug, student.id, :actions))

      # Actions tab is the selected one
      assert has_element?(
               view,
               ~s{a[href="#{live_view_students_actions_route(section.slug, student.id, :actions)}"].border-b-2},
               "Actions"
             )

      assert has_element?(view, "button", "Re-enroll")
      refute has_element?(view, "button", "Unenroll")

      view
      |> with_target("#student_actions")
      |> render_click("re_enroll", %{})

      assert render(view) =~ "Could not re-enroll the student. Previous enrollment was not found."
    end
  end

  describe "Change enrolled user role" do
    setup [:instructor_conn, :section_without_pages, :enrolled_student_and_instructor]

    test "direct delivery replaces all assigned roles without an override", %{
      instructor: instructor,
      section: section,
      conn: conn,
      student: student
    } do
      {:ok, view, _} =
        live(conn, live_view_students_actions_route(section.slug, student.id, :actions))

      refute has_element?(view, "#enrollment-role option", "Facilitator")
      assert has_element?(view, "#enrollment-role option[selected]", "Student")

      select_role(view, :context_instructor)
      assert has_element?(view, "#change_role_modal", "Change the role")
      view |> element("#change_role_modal button", "Cancel") |> render_click()
      assert_roles(section, student, [:context_learner], false)

      select_role(view, :context_instructor)
      view |> element("#change_role_modal-confirm") |> render_click()
      assert_roles(section, student, [:context_instructor], false)

      assert_audited(:instructor_access_changed,
        section_id: section.id,
        affected_user_id: student.id,
        actor: instructor,
        source: :ui
      )

      assert has_element?(view, "#enrollment-role option[selected]", "Instructor")
      refute has_element?(view, "#clear_role_override_modal")
      refute has_element?(view, "button", "Override current role")

      select_role(view, :context_learner)
      view |> element("#change_role_modal-confirm") |> render_click()
      assert_roles(section, student, [:context_learner], false)
    end

    test "an instructor can enable Facilitator in direct delivery and assign only Mentor", %{
      section: section,
      conn: conn,
      student: student
    } do
      {:ok, settings, _} = live(conn, ~p"/sections/#{section.slug}/edit")

      settings
      |> form("#section-edit-form", section: %{uses_facilitator: true})
      |> render_submit()

      {:ok, view, _} =
        live(conn, live_view_students_actions_route(section.slug, student.id, :actions))

      assert has_element?(view, "#enrollment-role option", "Facilitator")
      select_role(view, :context_mentor)
      view |> element("#change_role_modal-confirm") |> render_click()
      assert_roles(section, student, [:context_mentor], false)
      assert has_element?(view, "#enrollment-role option[selected]", "Facilitator")
      refute has_element?(view, "button", "Override current role")
      refute has_element?(view, "button", "Clear role override")
    end

    test "LTI designates only Mentor and clearing releases the override without changing roles",
         %{section: section, conn: conn, student: student} do
      section =
        section
        |> Ecto.Changeset.change(open_and_free: false, uses_facilitator: true)
        |> Oli.Repo.update!()

      Sections.enroll(
        student.id,
        section.id,
        Enum.map([:context_instructor, :context_learner], &ContextRoles.get_role/1)
      )

      path = live_view_students_actions_route(section.slug, student.id, :actions)
      {:ok, view, _} = live(conn, path)
      select_role(view, :context_mentor)
      view |> element("#change_role_modal-confirm") |> render_click()
      assert_roles(section, student, [:context_mentor], true)

      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#enrollment-role option[selected]", "Facilitator")
      assert has_element?(view, "span", "Role override active")
      view |> element("#enrolled_student_actions button", "Clear role override") |> render_click()

      assert has_element?(
               view,
               "#clear_role_override_modal",
               "The current role will stay in place"
             )

      view |> element("#clear_role_override_modal button", "Cancel") |> render_click()
      assert_roles(section, student, [:context_mentor], true)
      view |> element("#enrolled_student_actions button", "Clear role override") |> render_click()
      view |> element("#clear_role_override_modal-confirm") |> render_click()
      assert_roles(section, student, [:context_mentor], false)
      refute has_element?(view, "#clear_role_override_modal")

      assert assert_audited(:enrollment_changed,
               section_id: section.id,
               affected_user_id: student.id
             ).changes["role_overridden"]["after"] == false

      view |> element("button", "Override current role") |> render_click()
      view |> element("#change_role_modal-confirm") |> render_click()
      assert_roles(section, student, [:context_mentor], true)
    end

    test "losing instructor access while the dialog is open prevents the role change",
         %{section: section, conn: conn, student: student, instructor: actor} do
      {:ok, view, _} =
        live(conn, live_view_students_actions_route(section.slug, student.id, :actions))

      select_role(view, :context_instructor)
      Sections.enroll(actor.id, section.id, [ContextRoles.get_role(:context_learner)])
      view |> element("#change_role_modal-confirm") |> render_click()
      assert_roles(section, student, [:context_learner], false)
      refute has_element?(view, "#enrollment-role")
    end

    test "rechecks the section setting at confirmation", %{
      section: section,
      conn: conn,
      student: student,
      instructor: actor
    } do
      section =
        section
        |> Ecto.Changeset.change(open_and_free: false, uses_facilitator: true)
        |> Oli.Repo.update!()

      {:ok, view, _} =
        live(conn, live_view_students_actions_route(section.slug, student.id, :actions))

      select_role(view, :context_mentor)
      {:ok, _} = Sections.update_section_details(section, %{"uses_facilitator" => "false"}, actor)
      view |> element("#change_role_modal-confirm") |> render_click()
      assert_roles(section, student, [:context_learner], false)
      refute has_element?(view, "#enrollment-role option", "Facilitator")
    end
  end

  describe "administrator role designation" do
    setup [:admin_conn, :section_without_pages]

    test "can designate an LTI learner or instructor with Facilitator disabled", %{
      conn: conn,
      section: section
    } do
      section = section |> Ecto.Changeset.change(open_and_free: false) |> Oli.Repo.update!()
      student = insert(:user)
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, view, _} =
        live(conn, live_view_students_actions_route(section.slug, student.id, :actions))

      refute has_element?(view, "#enrollment-role option", "Facilitator")

      for role <- [:context_instructor, :context_learner] do
        select_role(view, role)
        view |> element("#change_role_modal-confirm") |> render_click()
        assert_roles(section, student, [role], true)
      end
    end
  end

  defp select_role(view, role) do
    view
    |> element("form[phx-change=display_confirm_modal]")
    |> render_change(%{filter_by_role_id: to_string(ContextRoles.get_role(role).id)})
  end

  defp assert_roles(section, user, roles, overridden) do
    enrollment =
      Sections.get_enrollment(section.slug, user.id) |> Oli.Repo.preload(:context_roles)

    assert enrollment.role_overridden == overridden

    assert Enum.map(enrollment.context_roles, & &1.id) ==
             Enum.map(roles, &ContextRoles.get_role(&1).id)
  end

  describe "Bypass payment as an admin user" do
    setup [:admin_conn, :create_section_with_requires_payment]

    test "an admin unenrolling a student is the actor", %{
      conn: conn,
      section: section,
      admin: admin
    } do
      student = insert(:user)
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, view, _html} =
        live(conn, live_view_students_actions_route(section.slug, student.id, :actions))

      view
      |> with_target("#student_actions")
      |> render_click("unenroll", %{})

      # The admin author, not the hidden instructor the admin signs in as
      assert_audited(:enrollment_changed,
        affected_user_id: student.id,
        actor: admin,
        source: :ui
      )
    end

    test "gets rendered correctly", %{
      conn: conn,
      section: section
    } do
      student = insert(:user)

      Sections.enroll(student.id, section.id, [
        ContextRoles.get_role(:context_learner)
      ])

      {:ok, view, _html} =
        live(
          conn,
          live_view_students_actions_route(section.slug, student.id, :actions)
        )

      # Actions tab is the selected one
      assert has_element?(
               view,
               ~s{a[href="#{live_view_students_actions_route(section.slug, student.id, :actions)}"].border-b-2},
               "Actions"
             )

      assert has_element?(view, "#student-payment-heading", "Payment")
      assert has_element?(view, "button", "Apply Bypass Payment")
      assert has_element?(view, "#student-payment-details dd", "Not paid")
    end

    test "bypass uses the mounted student and signed-in admin and ignores repeated requests", %{
      conn: conn,
      admin: admin,
      section: section
    } do
      student = insert(:user)
      {:ok, enrollment} = enroll_learner(student, section)
      {:ok, other} = enroll_learner(insert(:user), insert(:section))
      {:ok, view, _} = open_actions(conn, section, student)
      target = with_target(view, "#student_actions")

      render_click(target, "bypass_payment", %{
        "enrollment_id" => other.id,
        "bypassed_by_user_id" => -1
      })

      render_click(target, "bypass_payment", %{})
      refute Paywall.has_paid?(other)

      assert [%{type: :bypass, bypassed_by_user_id: id}] =
               Oli.Repo.all(where(Payment, [p], p.enrollment_id == ^enrollment.id))

      assert id == admin.id

      admin
      |> Ecto.Changeset.change(system_role_id: Oli.Accounts.SystemRole.role_id().author)
      |> Oli.Repo.update!()

      render_click(target, "invalidate_payment")
      assert Paywall.has_paid?(enrollment)
    end

    test "allow bypass payment for a user", %{conn: conn, section: section, admin: admin} do
      student = insert(:user)

      {:ok, enrollment} =
        Sections.enroll(student.id, section.id, [
          ContextRoles.get_role(:context_learner)
        ])

      {:ok, view, _html} =
        live(
          conn,
          live_view_students_actions_route(section.slug, student.id, :actions)
        )

      assert has_element?(view, "button", "Apply Bypass Payment")

      # Button to bypass payment is enabled by default
      view
      |> element("button[phx-click='display_bypass_modal']")
      |> render_click()

      # and the update payment status action is not visible (since there is no active payment)
      refute has_element?(view, "span", "Update payment status")

      assert view
             |> element("div.modal-body")
             |> render() =~
               "Are you sure you want to bypass payment for #{student.given_name} #{student.family_name}"

      view
      |> element("button", "Ok")
      |> render_click()

      # Button to byppas payment is disabled after bypassing payment
      assert view
             |> element("button[phx-click='display_bypass_modal'][disabled]")
             |> render() =~
               "Apply Bypass Payment"

      # and the update payment status action is now visible (since there is an active payment that could be invalidated)
      assert has_element?(view, "span", "Update payment status")
      assert has_element?(view, "#student-payment-details dd", "Bypassed")

      event =
        assert_audited(:payment_status_changed,
          entity_id: "#{enrollment.id}",
          affected_user_id: student.id,
          actor: admin,
          source: :ui
        )

      assert event.changes["type"]["after"] == "bypass"
    end

    test "a bypass ignores the enrollment and admin sent by the client", %{
      conn: conn,
      section: section,
      admin: admin
    } do
      student = insert(:user)
      other_section = insert(:section, requires_payment: true, amount: Money.new(1000, "USD"))

      {:ok, enrollment} =
        Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, foreign} =
        Sections.enroll(insert(:user).id, other_section.id, [
          ContextRoles.get_role(:context_learner)
        ])

      {:ok, view, _html} =
        live(conn, live_view_students_actions_route(section.slug, student.id, :actions))

      view
      |> with_target("#student_actions")
      |> render_click("bypass_payment", %{
        "bypassed_by_user_id" => 999_999,
        "enrollment_id" => foreign.id
      })

      refute Oli.Repo.get_by(Payment, enrollment_id: foreign.id)

      payment = Oli.Repo.get_by!(Payment, enrollment_id: enrollment.id)
      assert {payment.type, payment.bypassed_by_user_id} == {:bypass, admin.id}

      assert_audited(:payment_status_changed, entity_id: "#{enrollment.id}", actor: admin)
    end
  end

  describe "Bypass payment as an instructor user" do
    setup [:instructor_conn, :section_without_pages, :enrolled_student_and_instructor]

    test "button to bypass payment is not rendered if the user is not an admin user", %{
      conn: conn,
      student: student,
      section: section
    } do
      {:ok, updated_section} =
        put_section_fields(section, %{
          requires_payment: true,
          amount: Money.new(1000, "USD")
        })

      {:ok, view, _html} =
        live(
          conn,
          live_view_students_actions_route(updated_section.slug, student.id, :actions)
        )

      # Actions tab is the selected one
      assert has_element?(
               view,
               ~s{a[href="#{live_view_students_actions_route(updated_section.slug, student.id, :actions)}"].border-b-2},
               "Actions"
             )

      refute has_element?(view, "span", "Bypass payment")
      refute has_element?(view, "button", "Apply Bypass Payment")
    end
  end

  describe "Transfer section data as an admin user" do
    setup [:admin_conn, :sections_with_same_publications]

    test "shows rendered button to transfer enrollment correctly", %{
      conn: conn,
      section_1: section_1,
      user_1: user_1
    } do
      Sections.enroll(user_1.id, section_1.id, [
        ContextRoles.get_role(:context_learner)
      ])

      {:ok, view, _html} =
        live(
          conn,
          live_view_students_actions_route(section_1.slug, user_1.id, :actions)
        )

      # Actions tab is the selected one
      assert has_element?(
               view,
               ~s{a[href="#{live_view_students_actions_route(section_1.slug, user_1.id, :actions)}"].border-b-2},
               "Actions"
             )

      assert has_element?(view, "span", "Transfer Enrollment")
      assert has_element?(view, "button", "Transfer Enrollment")
    end

    test "transfer rejects an unrelated section, a mismatched student, and a revoked administrator",
         ctx do
      %{section_1: source, section_2: target, user_1: student, user_2: recipient, admin: admin} =
        ctx

      {:ok, _} = enroll_learner(student, source)
      {:ok, _} = enroll_learner(recipient, target)
      other = insert(:section)
      {:ok, _} = enroll_learner(recipient, other)

      transfer = fn section, id ->
        Oli.Delivery.Transfer.transfer_enrollment(admin, source, student.id, section, id)
      end

      assert {:error, :forbidden} = transfer.(other, recipient.id)
      assert {:error, :forbidden} = transfer.(target, student.id)

      admin
      |> Ecto.Changeset.change(system_role_id: Oli.Accounts.SystemRole.role_id().author)
      |> Oli.Repo.update!()

      assert {:error, :forbidden} = transfer.(target, recipient.id)
    end

    test "allow transfer enrollment to another section", %{
      conn: conn,
      admin: admin,
      section_1: section_1,
      section_2: section_2,
      user_1: user_1,
      user_2: user_2
    } do
      Sections.enroll(user_1.id, section_1.id, [
        ContextRoles.get_role(:context_learner)
      ])

      Sections.enroll(user_1.id, section_2.id, [
        ContextRoles.get_role(:context_learner)
      ])

      Sections.enroll(user_2.id, section_2.id, [
        ContextRoles.get_role(:context_learner)
      ])

      {:ok, view, _html} =
        live(
          conn,
          live_view_students_actions_route(section_1.slug, user_1.id, :actions)
        )

      assert has_element?(view, "button", "Transfer Enrollment")

      # click button to transfer enrollment
      view
      |> with_target("#transfer_enrollment_modal")
      |> render_click("open", %{})

      # text in modal is correct
      assert view
             |> element("p[class=\"mb-2\"]")
             |> render() =~
               "This will transfer this student&#39;s enrollment, and all their current progress, to the selected course section. If this student is already enrolled in the selected course section, that progress will be lost."

      assert view
             |> element("tr:first-child > td:first-child")
             |> render() =~ "#{section_2.title}"

      # click on section_2 row
      view
      |> element(
        "tr[phx-value-id='#{section_2.id}']",
        "#{section_2.title}"
      )
      |> render_click()

      # shows the table element with the target students
      assert view
             |> element("tr:first-child > td:first-child")
             |> render() =~ "#{user_1.name}"

      assert view
             |> element("tr:last-child > td:first-child")
             |> render() =~ "#{user_2.name}"

      # click on user_2 row
      view
      |> element(
        "tr[phx-value-id='#{user_2.id}']",
        "#{user_2.name}"
      )
      |> render_click()

      assert element(view, "p[class=\"my-4\"]") |> render() =~
               ~s"\n    Are you sure you want to transfer the <strong>#{user_1.name}</strong>\n    enrollment&#39;s in <strong>#{section_1.title}</strong>\n    to <strong>#{user_2.name}</strong>\n    in <strong>#{section_2.title}</strong>?\n"

      # click on confirm button
      view
      |> with_target("#transfer_enrollment")
      |> render_click("finish_transfer_enrollment")

      # shows success message
      assert has_element?(view, "div.alert.alert-info", "Enrollment successfully transferred")

      target_enrollment = Sections.get_enrollment(section_2.slug, user_2.id)

      assert %{affected_user_id: affected_user_id, section_id: section_id} =
               assert_audited(:enrollment_transferred,
                 actor: admin,
                 entity_id: "#{target_enrollment.id}"
               )

      assert {affected_user_id, section_id} == {user_2.id, section_2.id}
    end

    test "a section the student may not be transferred to changes nothing", %{
      conn: conn,
      section_1: section_1,
      user_1: user_1
    } do
      Sections.enroll(user_1.id, section_1.id, [ContextRoles.get_role(:context_learner)])
      other = insert(:section)
      other_student = insert(:user)
      Sections.enroll(other_student.id, other.id, [ContextRoles.get_role(:context_learner)])
      other_access = insert(:resource_access, user: other_student, section: other)

      {:ok, view, _html} =
        live(conn, live_view_students_actions_route(section_1.slug, user_1.id, :actions))

      # Values a modified client can send; the view never lists this section
      transfer_from_client(view, other.id, other_student.id)

      assert has_element?(
               view,
               "div.alert.alert-danger",
               "Couldn't transfer enrollment data. Please try again"
             )

      assert Oli.Repo.get(Oli.Delivery.Attempts.Core.ResourceAccess, other_access.id)
      assert audit_events(:enrollment_transferred) == []
    end

    test "a student is never transferred onto their own enrollment", %{
      conn: conn,
      section_1: section_1,
      user_1: user_1
    } do
      Sections.enroll(user_1.id, section_1.id, [ContextRoles.get_role(:context_learner)])
      own_access = insert(:resource_access, user: user_1, section: section_1)

      {:ok, view, _html} =
        live(conn, live_view_students_actions_route(section_1.slug, user_1.id, :actions))

      transfer_from_client(view, section_1.id, user_1.id)

      assert Oli.Repo.get(Oli.Delivery.Attempts.Core.ResourceAccess, own_access.id)
      assert audit_events(:enrollment_transferred) == []
    end

    test "shows text if there are no sections to transfer data", %{conn: conn, user_1: user_1} do
      section = insert(:section)

      Sections.enroll(user_1.id, section.id, [
        ContextRoles.get_role(:context_learner)
      ])

      {:ok, view, _html} =
        live(
          conn,
          live_view_students_actions_route(section.slug, user_1.id, :actions)
        )

      assert has_element?(view, "button", "Transfer Enrollment")

      # click button to transfer enrollment
      view
      |> with_target("#transfer_enrollment_modal")
      |> render_click("open", %{})

      # shows text when there are not sections to transfer data
      assert view
             |> element("p.mt-4")
             |> render() =~
               "There are no other sections to transfer this student to."
    end

    test "shows text if there are no students to transfer data", %{
      conn: conn,
      section_1: section_1,
      section_2: section_2,
      user_1: user_1
    } do
      # section = insert(:section)

      Sections.enroll(user_1.id, section_1.id, [
        ContextRoles.get_role(:context_learner)
      ])

      {:ok, view, _html} =
        live(
          conn,
          live_view_students_actions_route(section_1.slug, user_1.id, :actions)
        )

      assert has_element?(view, "button", "Transfer Enrollment")

      # click button to transfer enrollment
      view
      |> with_target("#transfer_enrollment_modal")
      |> render_click("open", %{})

      assert view
             |> element("tr:first-child > td:first-child")
             |> render() =~ "#{section_2.title}"

      # click on section_2 row
      view
      |> element(
        "tr[phx-value-id='#{section_2.id}']",
        "#{section_2.title}"
      )
      |> render_click()

      # shows text when there are not sections to transfer data
      assert view
             |> element("p.mt-4")
             |> render() =~
               "There are no other students to transfer this student to."
    end
  end

  describe "Transfer section data as an instructor user" do
    setup [:instructor_conn, :sections_with_same_publications]

    test "button to transfer enrollment is not rendered if the user is not an admin user", %{
      conn: conn,
      section_1: section_1,
      instructor: instructor,
      user_1: user_1
    } do
      Sections.enroll(user_1.id, section_1.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(instructor.id, section_1.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} =
        live(
          conn,
          live_view_students_actions_route(section_1.slug, user_1.id, :actions)
        )

      # Actions tab is the selected one
      assert has_element?(
               view,
               ~s{a[href="#{live_view_students_actions_route(section_1.slug, user_1.id, :actions)}"].border-b-2},
               "Actions"
             )

      refute has_element?(view, "span", "Transfer Enrollment")
      refute has_element?(view, "button", "Transfer")
    end
  end

  describe "Update payment status for admin" do
    setup [:admin_conn, :create_section_with_requires_payment]

    test "is not visible for an admin if there is no payment for that student", %{
      conn: conn,
      section: section
    } do
      student = insert(:user)

      Sections.enroll(student.id, section.id, [
        ContextRoles.get_role(:context_learner)
      ])

      {:ok, view, _html} =
        live(
          conn,
          live_view_students_actions_route(section.slug, student.id, :actions)
        )

      refute has_element?(view, "span", "Update payment status")
    end

    test "can be set to not paid by an admin", %{
      conn: conn,
      section: section,
      admin: admin
    } do
      # insert, enroll and set payment for a student
      student = insert(:user)

      {:ok, %Oli.Delivery.Sections.Enrollment{id: enrollment_id}} =
        Sections.enroll(student.id, section.id, [
          ContextRoles.get_role(:context_learner)
        ])

      {:ok, payment} =
        Paywall.create_payment(%{
          generation_date: DateTime.utc_now(),
          amount: Money.new(50, "USD"),
          section_id: section.id,
          enrollment_id: enrollment_id
        })

      assert payment.type == :direct
      refute payment.invalidated_by_user_id

      {:ok, view, _html} =
        live(
          conn,
          live_view_students_actions_route(section.slug, student.id, :actions)
        )

      assert has_element?(view, "span", "Update payment status")

      assert has_element?(
               view,
               "#payment_status_modal",
               "Are you sure you want to change the payment status of #{student.name} in the course #{section.title} to NOT PAID?"
             )

      # we directly confirm the change in the modal since we cannot trigger the modal
      # from the test (JS is not executed)

      view
      |> element("button[id=payment_status_modal-confirm]", "Confirm")
      |> render_click()

      # the action is not visible anymore and the student's payment status in invalidated
      refute has_element?(view, "span", "Update payment status")
      assert has_element?(view, "#student-payment-details dd", "Not paid")

      updated_payment = Oli.Repo.get(Payment, payment.id)

      assert updated_payment.type == :invalidated
      assert updated_payment.invalidated_by_user_id == admin.id

      event =
        assert_audited(:payment_status_changed,
          entity_id: "#{enrollment_id}",
          affected_user_id: student.id,
          actor: admin,
          source: :ui
        )

      assert event.changes == %{
               "type" => %{"operation" => "set", "before" => "direct", "after" => "invalidated"}
             }
    end
  end

  describe "Update payment status for instructor" do
    setup [:instructor_conn, :section_without_pages, :enrolled_student_and_instructor]

    test "is not visible (even for students that have already paid)", %{
      conn: conn,
      section: section,
      student: student,
      student_enrollment: student_enrollment
    } do
      insert(:payment,
        section: section,
        enrollment: student_enrollment,
        provider_id: "private-student-reference"
      )

      {:ok, view, html} =
        live(
          conn,
          live_view_students_actions_route(section.slug, student.id, :actions)
        )

      refute has_element?(view, "span", "Update payment status")
      refute has_element?(view, "#student-payment-details")
      refute html =~ "private-student-reference"
    end
  end

  defp transfer_from_client(view, section_id, student_id) do
    view
    |> with_target("#transfer_enrollment")
    |> render_click("paged_table_selection_section_change", %{"id" => "#{section_id}"})

    view
    |> with_target("#transfer_enrollment")
    |> render_click("paged_table_selection_student_change", %{"id" => "#{student_id}"})

    view
    |> with_target("#transfer_enrollment")
    |> render_click("finish_transfer_enrollment")
  end

  describe "Payment details as an admin" do
    setup [:admin_conn, :create_section_with_requires_payment]

    setup %{section: section} do
      student = insert(:user)
      {:ok, enrollment} = enroll_learner(student, section)
      %{student: student, enrollment: enrollment}
    end

    test "skips payment queries on component updates for the same enrollment", %{
      admin: admin,
      section: section,
      student: student
    } do
      other_section = insert(:section)
      {:ok, _} = enroll_learner(student, other_section)
      handler = make_ref()

      :ok =
        :telemetry.attach(
          handler,
          [:oli, :repo, :query],
          &__MODULE__.record_payment_query/4,
          {self(), handler}
        )

      on_exit(fn -> :telemetry.detach(handler) end)

      assigns = %{
        section: section,
        user: student,
        is_admin: true,
        actor: admin
      }

      {:ok, socket} = Actions.update(assigns, %Phoenix.LiveView.Socket{})
      assert_received {:payment_query, ^handler}

      {:ok, socket} = Actions.update(assigns, socket)
      refute_received {:payment_query, ^handler}

      {:ok, _socket} =
        Actions.update(
          %{
            assigns
            | section: other_section
          },
          socket
        )

      assert_received {:payment_query, ^handler}
    end

    test "shows a template-issued code only on the matching student and section profile", %{
      conn: conn,
      section: section,
      student: student,
      enrollment: enrollment
    } do
      template = insert(:section, type: :blueprint)
      code = 123_456_789

      insert(:payment,
        type: :deferred,
        code: code,
        section: template,
        payment_code_batch: insert(:payment_code_batch, section: template),
        enrollment: enrollment,
        application_date: DateTime.utc_now()
      )

      {:ok, view, _html} = open_actions(conn, section, student)
      assert has_element?(view, "#student-payment-details dd", Payment.to_human_readable(code))

      assert has_element?(
               view,
               "#student-payment-details dd",
               Money.to_string!(section.amount)
             )

      other_student = insert(:user)
      {:ok, _enrollment} = enroll_learner(other_student, section)
      {:ok, other_student_view, _html} = open_actions(conn, section, other_student)
      assert has_element?(other_student_view, "#student-payment-details dd", "Not paid")

      other_section = insert(:section, requires_payment: true, amount: Money.new(750, "USD"))
      {:ok, _enrollment} = enroll_learner(student, other_section)
      {:ok, other_section_view, _html} = open_actions(conn, other_section, student)
      assert has_element?(other_section_view, "#student-payment-details dd", "Not paid")
    end

    test "shows the CASHNet transaction number and omits other provider data", %{
      conn: conn,
      section: section,
      student: student,
      enrollment: enrollment
    } do
      insert(:payment,
        section: section,
        enrollment: enrollment,
        application_date: DateTime.utc_now(),
        provider_type: :cashnet,
        provider_id: "cashnet-checkout-ref",
        provider_payload: %{
          "tx" => "452313",
          "ref1val1" => "cashnet-checkout-ref",
          "private" => "private-provider-payload"
        }
      )

      {:ok, view, html} = open_actions(conn, section, student)
      assert has_element?(view, "#student-payment-details dd", "Card (CASHNet)")
      assert has_element?(view, "#student-payment-details dd", "452313")
      refute html =~ "cashnet-checkout-ref"
      refute html =~ "private-provider-payload"
    end

    test "shows the full checkout UUID when the CASHNet transaction number is unavailable", %{
      conn: conn,
      section: section,
      student: student,
      enrollment: enrollment
    } do
      checkout_uuid = UUID.uuid4()

      payment =
        insert(:payment,
          section: section,
          enrollment: enrollment,
          application_date: DateTime.utc_now(),
          provider_type: :cashnet,
          provider_id: checkout_uuid
        )

      {:ok, view, _html} = open_actions(conn, section, student)
      assert has_element?(view, "#student-payment-details dd", "Card (CASHNet)")
      assert has_element?(view, "#student-payment-details dd", checkout_uuid)

      {:ok, _payment} = Paywall.update_payment(payment, %{provider_payload: %{"tx" => "  "}})
      {:ok, view, _html} = open_actions(conn, section, student)
      assert has_element?(view, "#student-payment-details dd", checkout_uuid)
    end

    test "shows unavailable when neither CASHNet reference exists", %{
      conn: conn,
      section: section,
      student: student,
      enrollment: enrollment
    } do
      insert(:payment, section: section, enrollment: enrollment, provider_type: :cashnet)

      {:ok, view, _html} = open_actions(conn, section, student)
      assert has_element?(view, "#student-payment-details dd", "Card (CASHNet)")
      assert has_element?(view, "#student-payment-details dd", "Unavailable")
    end

    test "preserves the Stripe method when the reference is missing", %{
      conn: conn,
      section: section,
      student: student,
      enrollment: enrollment
    } do
      insert(:payment,
        section: section,
        enrollment: enrollment,
        provider_type: :stripe,
        provider_id: " "
      )

      {:ok, view, _html} = open_actions(conn, section, student)
      assert has_element?(view, "#student-payment-details dd", "Card (Stripe)")
      assert has_element?(view, "#student-payment-details dd", "Unavailable")
    end

    test "shows the payment reference after suspension without offering payment actions", %{
      conn: conn,
      section: section,
      student: student,
      enrollment: enrollment
    } do
      insert(:payment,
        section: section,
        enrollment: enrollment,
        provider_type: :stripe,
        provider_id: "suspended-payment-reference"
      )

      assert {:ok, %Enrollment{status: :suspended}} =
               Oli.Delivery.Sections.Audited.suspend_enrollment(
                 audit_context(),
                 section,
                 student.id
               )

      {:ok, view, _html} = open_actions(conn, section, student)

      assert has_element?(view, "#student-payment-details dd", "suspended-payment-reference")
      assert has_element?(view, "button", "Re-enroll")
      refute has_element?(view, "button", "Apply Bypass Payment")
      refute has_element?(view, "#payment_status_modal")
    end

    test "does not show payment details for an enrollment pending confirmation", %{
      conn: conn,
      section: section,
      student: student,
      enrollment: enrollment
    } do
      insert(:payment,
        section: section,
        enrollment: enrollment,
        provider_id: "pending-enrollment-payment-reference"
      )

      {:ok, _enrollment} =
        Sections.enroll(
          student.id,
          section.id,
          [ContextRoles.get_role(:context_learner)],
          :pending_confirmation
        )

      {:ok, view, html} = open_actions(conn, section, student)

      assert has_element?(
               view,
               "#student-payment-details",
               "No active enrollment for this section."
             )

      refute html =~ "pending-enrollment-payment-reference"
    end

    test "a pending checkout is not a completed payment", %{
      conn: conn,
      section: section,
      student: student
    } do
      {:ok, _payment} =
        Paywall.create_pending_payment(student, section, %{
          type: :direct,
          generation_date: DateTime.utc_now(),
          amount: section.amount,
          section_id: section.id,
          provider_type: :cashnet,
          provider_id: "pending-reference"
        })

      {:ok, view, html} = open_actions(conn, section, student)
      assert has_element?(view, "#student-payment-details dd", "Not paid")
      refute html =~ "pending-reference"
    end

    test "distinguishes no fee, institution-paid, and missing enrollment", %{conn: conn} do
      student = insert(:user)
      no_fee = insert(:section, requires_payment: false, amount: Money.new(99, "USD"))

      institution_paid =
        insert(:section,
          requires_payment: true,
          pay_by_institution: true,
          amount: Money.new(50, "USD")
        )

      {:ok, _enrollment} = enroll_learner(student, no_fee)
      {:ok, view, _html} = open_actions(conn, no_fee, student)
      assert has_element?(view, "#student-payment-details dd", "No fee")

      assert has_element?(
               view,
               "#student-payment-details dd",
               Money.to_string!(Money.new(0, "USD"))
             )

      {:ok, view, _html} = open_actions(conn, institution_paid, student)

      assert has_element?(
               view,
               "#student-payment-details",
               "No active enrollment for this section."
             )

      {:ok, _enrollment} = enroll_learner(student, institution_paid)
      {:ok, view, _html} = open_actions(conn, institution_paid, student)
      assert has_element?(view, "#student-payment-details dd", "Paid by institution")
    end

    test "displays an error when the payment lookup fails", %{
      conn: conn,
      section: section,
      student: student,
      enrollment: enrollment
    } do
      # Shadow the payments table only on this test's sandbox connection.
      Oli.Repo.query!("CREATE TEMP TABLE payments (id bigint) ON COMMIT DROP")
      Oli.Repo.query!("SET LOCAL search_path TO pg_temp, public")

      log =
        capture_log([metadata: [:enrollment_id, :section_id, :postgresql_code]], fn ->
          {:ok, view, _html} = open_actions(conn, section, student)

          assert has_element?(
                   view,
                   "#student-payment-details",
                   "Could not load payment details."
                 )

          refute has_element?(view, "#student-payment-details dd", "Not paid")
        end)

      assert log =~ "Could not read enrollment payment details"
      assert log =~ "enrollment_id=#{enrollment.id}"
      assert log =~ "section_id=#{section.id}"
      assert log =~ "postgresql_code=42703"
    end
  end

  def record_payment_query(_event, _measurements, %{source: "payments"}, {pid, handler})
      when pid == self(),
      do: send(pid, {:payment_query, handler})

  def record_payment_query(_event, _measurements, _metadata, _config), do: :ok

  defp enroll_learner(student, section) do
    Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])
  end

  defp open_actions(conn, section, student) do
    live(conn, live_view_students_actions_route(section.slug, student.id, :actions))
  end
end
