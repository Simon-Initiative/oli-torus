defmodule OliWeb.Users.UsersDetailViewTest do
  use OliWeb.ConnCase

  import ExUnit.CaptureLog
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import Oli.Factory

  alias Oli.Seeder
  alias Oli.Accounts
  alias Oli.Auditing
  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.Sections

  @role_institution_instructor Lti_1p3.Roles.PlatformRoles.get_role(:institution_instructor)

  describe "user details live test" do
    setup [:setup_session]

    test "mount as administrator", %{
      conn: conn,
      admin: admin,
      lms_student: lms_student,
      independent_student: independent_student
    } do
      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)

      conn =
        get(
          conn,
          Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, lms_student.id)
        )

      {:ok, _view, html} = live(conn)

      assert html =~ "User details"
      assert html =~ lms_student.name
      assert html =~ "#{lms_student.family_name}, #{lms_student.given_name}"

      conn =
        recycle_author_session(conn, admin)
        |> get(~p"/admin/users/#{independent_student.id}")

      {:ok, _view, html} = live(conn)

      assert html =~ "User details"
      assert html =~ independent_student.name
      assert html =~ "#{independent_student.family_name}, #{independent_student.given_name}"
    end

    test "admins can accept a pending section invitation and audit the enrollment and account", %{
      conn: conn,
      admin: admin
    } do
      user =
        insert(:user,
          independent_learner: false,
          email_verified: false,
          email_confirmed_at: nil,
          invitation_accepted_at: nil
        )

      project = insert(:project, title: "Pending Course")
      section = insert(:section, base_project: project, title: "Pending Section")

      enrollment =
        insert(:enrollment, user: user, section: section, status: :pending_confirmation)

      insert(:user_token,
        user: user,
        context: "enrollment_invitation:#{section.slug}",
        non_hashed_token: "pending-course-invitation"
      )

      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)
        |> get(Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, user.id))

      {:ok, view, _html} = live(conn)
      render_async(view)

      assert has_element?(view, "#user_pending_invitations", "Pending Section")

      assert has_element?(
               view,
               "#user_pending_invitations a[href='/sections/#{section.slug}/student_dashboard/#{user.id}/content']",
               "Pending Section"
             )

      view
      |> element("#user_pending_invitations button", "Accept")
      |> render_click()

      assert Oli.Repo.get!(Oli.Delivery.Sections.Enrollment, enrollment.id).status == :enrolled

      filters = [actor: admin, source: :ui, affected_user_id: user.id, section_id: section.id]
      event = assert_audited(:invitation_accepted, filters)

      assert event.entity_id == to_string(enrollment.id)

      assert event.changes == %{
               "status" => %{
                 "operation" => "set",
                 "before" => "pending_confirmation",
                 "after" => "enrolled"
               }
             }

      account = assert_audited(:account_updated, filters)
      permissions = assert_audited(:account_permissions_changed, filters)
      assert account.operation_id == event.operation_id
      assert permissions.operation_id == event.operation_id

      render_async(view)
      refute has_element?(view, "#user_pending_invitations")
    end

    test "admins can decline a pending section invitation and audit the enrollment", %{
      conn: conn,
      admin: admin,
      independent_student: user
    } do
      section = insert(:section)

      enrollment =
        insert(:enrollment, user: user, section: section, status: :pending_confirmation)

      insert(:user_token, user: user, context: "enrollment_invitation:#{section.slug}")

      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)
        |> get(~p"/admin/users/#{user.id}")

      {:ok, view, _html} = live(conn)
      render_async(view)

      view
      |> element("#user_pending_invitations button", "Decline")
      |> render_click()

      view
      |> element("#decline_invitation_modal button", "Decline")
      |> render_click()

      assert Oli.Repo.get!(Oli.Delivery.Sections.Enrollment, enrollment.id).status == :rejected

      filters = [actor: admin, source: :ui, affected_user_id: user.id, section_id: section.id]
      event = assert_audited(:enrollment_changed, filters)

      assert event.entity_id == to_string(enrollment.id)

      assert event.changes == %{
               "status" => %{
                 "operation" => "set",
                 "before" => "pending_confirmation",
                 "after" => "rejected"
               }
             }

      assert audit_events(:account_updated, filters) == []
      assert audit_events(:account_permissions_changed, filters) == []

      render_async(view)
      refute has_element?(view, "#user_pending_invitations")
    end

    test "reports a failed acceptance and keeps the invitation pending when the audit fails", %{
      conn: conn,
      admin: admin,
      independent_student: user
    } do
      section = insert(:section, title: "Pending Section")

      enrollment =
        insert(:enrollment, user: user, section: section, status: :pending_confirmation)

      insert(:user_token, user: user, context: "enrollment_invitation:#{section.slug}")

      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)
        |> get(~p"/admin/users/#{user.id}")

      {:ok, view, _html} = live(conn)
      render_async(view)
      reject_audit_inserts()

      {html, _log} =
        with_log(fn ->
          view |> element("#user_pending_invitations button", "Accept") |> render_click()
        end)

      assert html =~ "Invitation could not be accepted."
      refute html =~ "Invitation accepted."

      assert Oli.Repo.get!(Oli.Delivery.Sections.Enrollment, enrollment.id).status ==
               :pending_confirmation

      assert has_element?(view, "#user_pending_invitations", "Pending Section")
    end

    test "reports a failed decline and keeps the invitation pending when the audit fails", %{
      conn: conn,
      admin: admin,
      independent_student: user
    } do
      section = insert(:section, title: "Pending Section")

      enrollment =
        insert(:enrollment, user: user, section: section, status: :pending_confirmation)

      insert(:user_token, user: user, context: "enrollment_invitation:#{section.slug}")

      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)
        |> get(~p"/admin/users/#{user.id}")

      {:ok, view, _html} = live(conn)
      render_async(view)

      view
      |> element("#user_pending_invitations button", "Decline")
      |> render_click()

      reject_audit_inserts()

      {html, _log} =
        with_log(fn ->
          view |> element("#decline_invitation_modal button", "Decline") |> render_click()
        end)

      assert html =~ "Invitation could not be declined."
      refute html =~ "Invitation declined."

      assert Oli.Repo.get!(Oli.Delivery.Sections.Enrollment, enrollment.id).status ==
               :pending_confirmation

      assert has_element?(view, "#user_pending_invitations", "Pending Section")
    end

    test "system admin toggles internal flag and records audit event", %{
      conn: conn,
      admin: admin,
      independent_student: user
    } do
      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)
        |> get(Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, user.id))

      {:ok, view, _html} = live(conn)

      assert has_element?(view, "input[name='user[is_internal]']")

      view
      |> element("button", "Edit")
      |> render_click()

      params = %{
        "user" => %{
          "given_name" => user.given_name,
          "family_name" => user.family_name,
          "email" => user.email,
          "is_internal" => "true"
        }
      }

      render_submit(element(view, "form"), params)

      updated = Accounts.get_user!(user.id)
      assert updated.is_internal

      [event] = Auditing.list_events(event_type: :account_internal_flag_changed, limit: 1)
      assert event.details["account_type"] == "user"
      assert event.details["is_internal"] == true
      assert event.details["previous"] == false
    end

    test "toggling internal checkbox preserves name display", %{
      conn: conn,
      admin: admin,
      independent_student: user
    } do
      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)
        |> get(Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, user.id))

      {:ok, view, _html} = live(conn)

      view
      |> element("button", "Edit")
      |> render_click()

      view
      |> element("form")
      |> render_change(%{"user" => %{"is_internal" => "true"}})

      assert render(view) =~ "#{user.given_name} #{user.family_name}"
    end

    test "shows lms user lti params", %{
      conn: conn,
      lms_student: lms_student,
      admin: admin
    } do
      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)

      conn =
        get(
          conn,
          Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, lms_student.id)
        )

      {:ok, _view, html} = live(conn)

      [lti_params] = Oli.Lti.LtiParams.all_user_lti_params(lms_student.id)

      assert html =~ "LTI 1.3 details"
      assert html =~ lti_params.issuer
    end

    test "doesnt show independent user lti params", %{
      conn: conn,
      independent_student: independent_student,
      admin: admin
    } do
      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)

      conn =
        get(
          conn,
          Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, independent_student.id)
        )

      {:ok, _view, html} = live(conn)

      assert html =~ "LTI 1.3 details" == false
      assert html =~ "LTI users are managed by the LMS" == false
    end

    test "admin fails to update with an invalid user data", ctx do
      {:ok, view, _html} =
        Plug.Test.init_test_session(ctx.conn, [])
        |> log_in_author(ctx.admin)
        |> live(~p"/admin/users/#{ctx.independent_student.id}")

      view
      |> element("button[phx-click='start_edit']", "Edit")
      |> render_click()

      # Params with invalid data to display errors
      params = %{
        "user" => %{
          "can_create_sections" => "false",
          "email" => "@test.com",
          "family_name" => "",
          "given_name" => ""
        }
      }

      document =
        view
        |> element("form[phx-change='change']")
        |> render_change(params)
        |> Floki.parse_document!()

      assert document
             |> Floki.find("p")
             |> Floki.text() =~
               "must be a valid email address"

      assert has_element?(view, "[type='submit'][disabled]")

      {:ok, instructor_2} =
        Oli.TestHelpers.put_platform_roles_fixture(
          user_fixture(%{can_create_sections: true, independent_learner: true}),
          [@role_institution_instructor]
        )

      # Params to hit the users_email_independent_learner_index DB constraint
      params = %{
        "user" => %{
          "can_create_sections" => "false",
          "email" => "#{instructor_2.email}",
          "family_name" => "John",
          "given_name" => "Doe"
        }
      }

      assert view
             |> element("form[phx-submit='submit']")
             |> render_submit(params)
             |> Floki.parse_document!()
             |> Floki.find("p")
             |> Floki.text() =~
               "has already been taken"

      assert has_element?(view, "[type='submit'][disabled]")
    end

    test "edit author details", %{
      conn: conn,
      admin: admin,
      independent_student: independent_student
    } do
      new_given_name = "New Given Name"
      new_last_name = "New Last Name"
      new_email = "new_email@example.com"

      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)

      conn =
        get(
          conn,
          Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, independent_student.id)
        )

      {:ok, view, _html} = live(conn)

      # Assert that fields are disabled
      assert has_element?(view, "input[value=\"#{independent_student.given_name}\"][disabled]")
      assert has_element?(view, "input[value=\"#{independent_student.family_name}\"][disabled]")
      assert has_element?(view, "input[value=\"#{independent_student.email}\"][disabled]")

      view
      |> element("button[phx-click='start_edit']", "Edit")
      |> render_click()

      # Assert that there is a save button
      assert has_element?(view, "button[type=\"submit\"]", "Save")

      # Refute that fields are disabled
      refute has_element?(view, "input[value=\"#{independent_student.given_name}\"][disabled]")
      refute has_element?(view, "input[value=\"#{independent_student.family_name}\"][disabled]")
      refute has_element?(view, "input[value=\"#{independent_student.email}\"][disabled]")

      view
      |> element("form[phx-submit='submit']")
      |> render_submit(%{
        "user" => %{
          "given_name" => new_given_name,
          "family_name" => new_last_name,
          "email" => new_email
        }
      })

      # Assert that fields are updated correctly
      assert view |> element("input[value=\"#{new_given_name}\"][disabled]") |> render() =~
               new_given_name

      assert view |> element("input[value=\"#{new_last_name}\"][disabled]") |> render() =~
               new_last_name

      assert view |> element("input[value=\"#{new_email}\"][disabled]") |> render() =~ new_email

      # Assert that the name field was updated correctly
      assert view
             |> element("input[value=\"#{new_given_name} #{new_last_name}\"][disabled]")
             |> render() =~ "#{new_given_name} #{new_last_name}"
    end

    test "shows error message when First Name is empty", %{
      conn: conn,
      admin: admin,
      independent_student: independent_student
    } do
      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)

      conn =
        get(
          conn,
          ~p"/admin/users/#{independent_student.id}"
        )

      {:ok, view, _html} = live(conn)

      view
      |> element("button[phx-click='start_edit']", "Edit")
      |> render_click()

      view
      |> element("form[phx-submit='submit']")
      |> render_submit(%{
        "user" => %{
          "given_name" => "",
          "family_name" => independent_student.family_name,
          "email" => independent_student.email
        }
      })

      assert render(view) =~ "Please enter a First Name"
    end

    test "shows error message when Last Name is shorter than 2 characters", %{
      conn: conn,
      admin: admin,
      independent_student: independent_student
    } do
      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)

      conn =
        get(
          conn,
          ~p"/admin/users/#{independent_student.id}"
        )

      {:ok, view, _html} = live(conn)

      view
      |> element("button[phx-click='start_edit']", "Edit")
      |> render_click()

      view
      |> element("form[phx-submit='submit']")
      |> render_submit(%{
        "user" => %{
          "given_name" => independent_student.given_name,
          "family_name" => "",
          "email" => independent_student.email
        }
      })

      assert render(view) =~ "Please enter a Last Name"
    end

    test "shows both error messages when First Name is empty and Last Name has less than 2 characters on form submit",
         %{
           conn: conn,
           admin: admin,
           independent_student: independent_student
         } do
      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)

      conn =
        get(
          conn,
          ~p"/admin/users/#{independent_student.id}"
        )

      {:ok, view, _html} = live(conn)

      view
      |> element("button[phx-click='start_edit']", "Edit")
      |> render_click()

      view
      |> element("form[phx-submit='submit']")
      |> render_submit(%{
        "user" => %{
          "given_name" => "",
          "family_name" => "",
          "email" => independent_student.email
        }
      })

      assert render(view) =~ "Please enter a First Name"
      assert render(view) =~ "Please enter a Last Name"
    end
  end

  describe "user cannot access when is not logged in" do
    test "redirects to new session when accessing the user details view", %{conn: conn} do
      student = insert(:user)

      conn =
        conn
        |> get(Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id))

      assert redirected_to(conn) =~ "/authors/log_in"

      assert Plug.Conn.get_session(conn, :author_return_to) == "/admin/users/#{student.id}"
    end
  end

  describe "student" do
    setup [:user_conn]

    test "redirects to new session when accessing the user details view as student", %{conn: conn} do
      student = insert(:user)

      conn =
        conn
        |> get(Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id))

      assert redirected_to(conn) =~ "/authors/log_in"

      assert Plug.Conn.get_session(conn, :author_return_to) == "/admin/users/#{student.id}"
    end
  end

  describe "instructor" do
    setup [:instructor_conn]

    test "redirects to new session when accessing the user details view as instructor", %{
      conn: conn
    } do
      student = insert(:user)

      conn =
        conn
        |> get(Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id))

      assert redirected_to(conn) =~ "/authors/log_in"

      assert Plug.Conn.get_session(conn, :author_return_to) == "/admin/users/#{student.id}"
    end
  end

  describe "Institution and Communities display" do
    setup [:setup_session]

    test "shows institution name with link for LTI user", %{
      conn: conn,
      admin: admin,
      lms_student: lms_student
    } do
      institution = insert(:institution)

      # Create a section with institution and enroll user
      section =
        insert(:section,
          type: :enrollable,
          institution: institution,
          status: :active
        )

      Sections.enroll(lms_student.id, section.id, [ContextRoles.get_role(:context_learner)])

      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)
        |> get(Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, lms_student.id))

      {:ok, view, html} = live(conn)

      assert html =~ "Institution"
      assert has_element?(view, "a", institution.name)
    end

    test "shows 'Direct Delivery' for independent user without institution", %{
      conn: conn,
      admin: admin,
      independent_student: independent_student
    } do
      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)
        |> get(
          Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, independent_student.id)
        )

      {:ok, _view, html} = live(conn)

      assert html =~ "Institution"
      assert html =~ "Direct Delivery"
    end

    test "shows Communities section", %{
      conn: conn,
      admin: admin,
      independent_student: independent_student
    } do
      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)
        |> get(
          Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, independent_student.id)
        )

      {:ok, _view, html} = live(conn)

      assert html =~ "Communities"
    end

    test "shows user's direct communities", %{
      conn: conn,
      admin: admin,
      independent_student: independent_student
    } do
      community = insert(:community, name: "Test Community")

      {:ok, _} =
        Oli.Groups.create_community_account(Oli.TestHelpers.audit_context(), %{
          user_id: independent_student.id,
          community_id: community.id
        })

      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)
        |> get(
          Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, independent_student.id)
        )

      {:ok, _view, html} = live(conn)

      assert html =~ "Test Community"
    end

    test "shows institution communities for LTI user", %{
      conn: conn,
      admin: admin,
      lms_student: lms_student
    } do
      institution = insert(:institution)
      community = insert(:community, name: "Institution Community")

      # Link community to institution
      {:ok, _} =
        Oli.Groups.create_community_institution(Oli.TestHelpers.audit_context(), %{
          institution_id: institution.id,
          community_id: community.id
        })

      # Create a section with institution and enroll user
      section =
        insert(:section,
          type: :enrollable,
          institution: institution,
          status: :active
        )

      Sections.enroll(lms_student.id, section.id, [ContextRoles.get_role(:context_learner)])

      conn =
        Plug.Test.init_test_session(conn, %{})
        |> log_in_author(admin)
        |> get(Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, lms_student.id))

      {:ok, _view, html} = live(conn)

      assert html =~ "Institution Community"
    end
  end

  describe "Enrolled sections info" do
    setup [:admin_conn, :enrolled_student_to_sections, :stub_real_current_time]

    test "shows enrolled sections section", %{
      conn: conn,
      student: student
    } do
      {:ok, view, _html} =
        live(conn, Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id))

      assert view |> element("h4", "Enrolled Sections")
      assert view |> element("div", "Course sections to which the user is enrolled.")
    end

    test "shows message when student is not enrolled to any course section", %{
      conn: conn
    } do
      student = insert(:user)

      {:ok, view, _html} =
        live(conn, Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id))

      assert view |> element("h6", "User is not enrolled in any course section")
    end

    test "shows enrolled sections info for a given student", %{
      conn: conn,
      student: student,
      section_1: section_1,
      section_2: section_2,
      section_3: section_3,
      suspended_section: suspended_section
    } do
      {:ok, view, _html} =
        live(conn, Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id))

      assert has_element?(
               view,
               "a",
               "#{section_1.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{section_2.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{section_3.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{suspended_section.title}"
             )

      assert has_element?(
               view,
               "td",
               "Suspended"
             )
    end

    test "applies searching", %{
      conn: conn,
      student: student,
      section_1: section_1,
      section_2: section_2,
      section_3: section_3
    } do
      {:ok, view, _html} =
        live(conn, Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id))

      assert has_element?(
               view,
               "a",
               "#{section_1.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{section_2.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{section_3.title}"
             )

      # searching by section
      params = %{
        text_search: section_2.title
      }

      {:ok, view, _html} =
        live(
          conn,
          Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id, params)
        )

      refute has_element?(
               view,
               "a",
               "#{section_1.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{section_2.title}"
             )

      refute has_element?(
               view,
               "a",
               "#{section_3.title}"
             )

      # searching by other section
      params = %{
        text_search: "other section"
      }

      {:ok, view, _html} =
        live(
          conn,
          Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id, params)
        )

      assert has_element?(
               view,
               "h6",
               "There are no sections to show"
             )
    end

    test "applies sorting", %{
      conn: conn,
      student: student,
      section_1: section_1,
      section_2: section_2,
      section_3: section_3,
      suspended_section: suspended_section
    } do
      sections = [section_1, section_2, section_3, suspended_section]
      sorted_titles = sections |> Enum.map(& &1.title) |> Enum.sort()

      {:ok, view, _html} =
        live(conn, Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id))

      assert view
             |> element("table.instructor_dashboard_table > tbody > tr:first-child")
             |> render() =~ hd(sorted_titles)

      assert view
             |> element("table.instructor_dashboard_table > tbody > tr:last-child")
             |> render() =~ List.last(sorted_titles)

      ## sorting by section
      params = %{
        sort_order: :desc
      }

      {:ok, view, _html} =
        live(
          conn,
          Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id, params)
        )

      assert view
             |> element("table.instructor_dashboard_table > tbody > tr:last-child")
             |> render() =~ hd(sorted_titles)

      assert view
             |> element("table.instructor_dashboard_table > tbody > tr:first-child")
             |> render() =~ List.last(sorted_titles)
    end

    test "ignores pagination params", %{
      conn: conn,
      student: student,
      section_1: section_1,
      section_2: section_2,
      section_3: section_3,
      suspended_section: suspended_section
    } do
      {:ok, view, _html} =
        live(
          conn,
          Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id)
        )

      assert has_element?(
               view,
               "a",
               "#{section_1.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{section_2.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{section_3.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{suspended_section.title}"
             )

      ## pagination params are ignored for this table
      params = %{
        limit: 2,
        sort_order: "asc"
      }

      {:ok, view, _html} =
        live(
          conn,
          Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id, params)
        )

      assert has_element?(
               view,
               "a",
               "#{section_1.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{section_2.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{section_3.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{suspended_section.title}"
             )

      ## pagination params are ignored for this table
      params = %{
        limit: 2,
        offset: 2,
        sort_order: "asc"
      }

      {:ok, view, _html} =
        live(
          conn,
          Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersDetailView, student.id, params)
        )

      assert has_element?(
               view,
               "a",
               "#{section_1.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{section_2.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{section_3.title}"
             )

      assert has_element?(
               view,
               "a",
               "#{suspended_section.title}"
             )
    end
  end

  defp enrolled_student_to_sections(%{conn: _conn}) do
    section_1 =
      insert(:section,
        type: :enrollable,
        start_date: yesterday(),
        end_date: tomorrow(),
        requires_payment: true
      )

    section_2 =
      insert(:section,
        type: :enrollable,
        start_date: yesterday(),
        end_date: tomorrow()
      )

    section_3 =
      insert(:section,
        type: :enrollable,
        start_date: yesterday(),
        end_date: tomorrow(),
        has_grace_period: true,
        grace_period_days: 10,
        requires_payment: true
      )

    suspended_section =
      insert(:section,
        type: :enrollable,
        start_date: yesterday(),
        end_date: tomorrow()
      )

    student = insert(:user)
    Sections.enroll(student.id, section_1.id, [ContextRoles.get_role(:context_learner)])
    Sections.enroll(student.id, section_2.id, [ContextRoles.get_role(:context_learner)])
    Sections.enroll(student.id, section_3.id, [ContextRoles.get_role(:context_learner)])
    Sections.enroll(student.id, suspended_section.id, [ContextRoles.get_role(:context_learner)])

    {:ok, _} =
      unenroll_fixture(student.id, suspended_section.id, [ContextRoles.get_role(:context_learner)])

    %{
      student: student,
      section_1: section_1,
      section_2: section_2,
      section_3: section_3,
      suspended_section: suspended_section
    }
  end

  defp setup_session(%{conn: conn}) do
    map = Seeder.base_project_with_resource4()

    {:ok, instructor} =
      Oli.TestHelpers.put_platform_roles_fixture(
        user_fixture(%{can_create_sections: true, independent_learner: true}),
        [
          Lti_1p3.Roles.PlatformRoles.get_role(:institution_instructor)
        ]
      )

    {:ok, independent_student} =
      Oli.TestHelpers.put_platform_roles_fixture(
        user_fixture(%{independent_learner: true}),
        [
          Lti_1p3.Roles.PlatformRoles.get_role(:institution_student)
        ]
      )

    {:ok, lms_student} =
      Oli.TestHelpers.put_platform_roles_fixture(
        user_fixture(%{independent_learner: false}),
        [
          Lti_1p3.Roles.PlatformRoles.get_role(:institution_student)
        ]
      )

    {:ok, _} =
      Oli.Lti.LtiParams.create_or_update_lti_params(
        Oli.Lti.TestHelpers.all_default_claims(),
        lms_student.id
      )

    admin = author_fixture(%{system_role_id: Oli.Accounts.SystemRole.role_id().system_admin})

    conn =
      Plug.Test.init_test_session(conn, lti_session: nil, section_slug: map.section_1.slug)
      |> log_in_user(instructor)

    {:ok,
     conn: conn,
     admin: admin,
     independent_student: independent_student,
     lms_student: lms_student,
     instructor: instructor}
  end
end
