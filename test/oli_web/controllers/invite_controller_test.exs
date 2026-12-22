defmodule OliWeb.InviteControllerTest do
  use OliWeb.ConnCase
  import Swoosh.TestAssertions

  import Oli.Factory
  import Ecto.Query, warn: false

  alias Oli.Repo
  alias Oli.Accounts
  alias Oli.Accounts.Author

  @invite_email "invite@example.com"
  setup [:create_admin]

  describe "`create_bulk` authorization" do
    setup do
      section =
        insert(:section, open_and_free: true, lti_1p3_deployment: nil, lti_1p3_deployment_id: nil)

      {:ok, section: section, caller: user_fixture()}
    end

    for path <- ["enrollments", "instructor_dashboard/enrollments"] do
      @path path

      test "rejects a logged-in user who is not enrolled in the section (#{@path})", %{
        section: section,
        caller: caller
      } do
        conn = post_invite(caller, section, @path, [caller.email], "instructor")

        assert response(conn, 403)
        refute_invited(section, caller)
      end
    end

    test "rejects a student of the section", %{section: section, caller: caller} do
      enroll_user_to_section(caller, section, :context_learner)

      conn = post_invite(caller, section, "enrollments", [@invite_email], "instructor")

      assert response(conn, 403)
      refute Accounts.get_user_by(email: @invite_email)
      assert_no_email_sent()
    end

    test "rejects an instructor of a different section", %{section: section, caller: caller} do
      other_section =
        insert(:section, open_and_free: true, lti_1p3_deployment: nil, lti_1p3_deployment_id: nil)

      enroll_user_to_section(caller, other_section, :context_instructor)

      conn = post_invite(caller, section, "enrollments", [caller.email], "instructor")

      assert response(conn, 403)
      refute_invited(section, caller)
    end

    test "allows an instructor of the section to invite", %{section: section, caller: caller} do
      enroll_user_to_section(caller, section, :context_instructor)
      invitee = user_fixture()

      conn = post_invite(caller, section, "enrollments", [invitee.email], "instructor")

      assert redirected_to(conn) ==
               ~p"/sections/#{section.slug}/instructor_dashboard/overview/students?filter_by=pending_confirmation"

      enrollment =
        Oli.Delivery.Sections.get_enrollment(section.slug, invitee.id, filter_by_status: false)

      assert enrollment.status == :pending_confirmation
      assert_email_sent(to: invitee.email)
    end

    test "uses the logged-in user as inviter when the request names an author who is not logged in",
         %{section: section, caller: caller} do
      enroll_user_to_section(caller, section, :context_instructor)
      invitee = user_fixture()

      conn =
        post_invite(caller, section, "enrollments", [invitee.email], "instructor", "author")

      assert redirected_to(conn) =~ "filter_by=pending_confirmation"
      assert_email_sent(to: invitee.email, reply_to: {caller.name, caller.email})
    end
  end

  describe "`create_bulk` action" do
    test "for a new instructor: creates new user, enrolls user to the given section, creates invitation token and delivers email invitation",
         %{conn: conn, author: author} do
      expect_recaptcha_success()
      stub_real_current_time()
      section = insert_direct_delivery_section()

      post(
        conn,
        Routes.invite_path(conn, :create_bulk, section.slug,
          non_existing_users_emails: Jason.encode!([@invite_email]),
          not_enrolled_users_emails: Jason.encode!([]),
          not_active_enrolled_users_emails: Jason.encode!([]),
          role: "instructor",
          "g-recaptcha-response": "any",
          inviter: "author"
        )
      )

      # user is created
      new_user = Accounts.get_user_by(email: @invite_email)
      assert new_user

      # user is enrolled to the section as an instructor with :pending_confirmation status
      enrollment =
        Oli.Delivery.Sections.get_enrollment(section.slug, new_user.id, filter_by_status: false)
        |> Repo.preload(:context_roles)

      assert enrollment.section_id == section.id

      assert enrollment.status == :pending_confirmation

      assert hd(enrollment.context_roles).uri ==
               "http://purl.imsglobal.org/vocab/lis/v2/membership#Instructor"

      # the inviting author is the actor of the account and the invitation
      assert_audited(:account_created, affected_user_id: new_user.id, actor: author, source: :ui)

      invitation =
        assert_audited(:invitation_created,
          section_id: section.id,
          affected_user_id: new_user.id,
          actor: author,
          source: :ui
        )

      assert invitation.entity_id == to_string(enrollment.id)
      assert invitation.changes["context_roles"]["after"] == ["instructor"]

      # invitation user_token is created
      context = "enrollment_invitation:#{section.slug}"

      assert from(ut in Oli.Accounts.UserToken,
               where:
                 ut.user_id == ^new_user.id and ut.context == ^context and
                   ut.sent_to == @invite_email
             )
             |> Repo.one()

      # and email is sent with correct reply_to header
      assert_email_sent(
        to: @invite_email,
        subject: "You were invited as an instructor to \"#{section.title}\"",
        reply_to: {"First Last", "test@test.com"}
      )
    end

    test "for a new student: creates new user, enrolls user to the given section, creates invitation token and delivers email invitation",
         %{conn: conn} do
      expect_recaptcha_success()
      stub_real_current_time()
      section = insert_direct_delivery_section()

      post(
        conn,
        Routes.invite_path(conn, :create_bulk, section.slug,
          non_existing_users_emails: Jason.encode!([@invite_email]),
          not_enrolled_users_emails: Jason.encode!([]),
          not_active_enrolled_users_emails: Jason.encode!([]),
          role: "student",
          "g-recaptcha-response": "any",
          inviter: "author"
        )
      )

      # user is created
      new_user = Accounts.get_user_by(email: @invite_email)
      assert new_user

      # user is enrolled to the section as a student with :pending_confirmation status
      enrollment =
        Oli.Delivery.Sections.get_enrollment(section.slug, new_user.id, filter_by_status: false)
        |> Repo.preload(:context_roles)

      assert enrollment.section_id == section.id

      assert enrollment.status == :pending_confirmation

      assert hd(enrollment.context_roles).uri ==
               "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"

      # invitation user_token is created
      context = "enrollment_invitation:#{section.slug}"

      assert from(ut in Oli.Accounts.UserToken,
               where:
                 ut.user_id == ^new_user.id and ut.context == ^context and
                   ut.sent_to == @invite_email
             )
             |> Repo.one()

      # and email is sent with correct reply_to header
      assert_email_sent(
        to: @invite_email,
        subject: "You were invited as a student to \"#{section.title}\"",
        reply_to: {"First Last", "test@test.com"}
      )
    end

    test "for an existing instructor: enrolls user to the given section, creates invitation token and delivers email invitation",
         %{conn: conn} do
      expect_recaptcha_success()
      stub_real_current_time()
      section = insert_direct_delivery_section()
      existing_instructor = user_fixture(email: @invite_email)

      post(
        conn,
        Routes.invite_path(conn, :create_bulk, section.slug,
          non_existing_users_emails: Jason.encode!([]),
          not_enrolled_users_emails: Jason.encode!([@invite_email]),
          not_active_enrolled_users_emails: Jason.encode!([]),
          role: "instructor",
          "g-recaptcha-response": "any",
          inviter: "author"
        )
      )

      # user is enrolled to the section as an instructor with :pending_confirmation status
      enrollment =
        Oli.Delivery.Sections.get_enrollment(section.slug, existing_instructor.id,
          filter_by_status: false
        )
        |> Repo.preload(:context_roles)

      assert enrollment.section_id == section.id

      assert enrollment.status == :pending_confirmation

      assert hd(enrollment.context_roles).uri ==
               "http://purl.imsglobal.org/vocab/lis/v2/membership#Instructor"

      # invitation user_token is created
      context = "enrollment_invitation:#{section.slug}"

      assert from(ut in Oli.Accounts.UserToken,
               where:
                 ut.user_id == ^existing_instructor.id and ut.context == ^context and
                   ut.sent_to == @invite_email
             )
             |> Repo.one()

      # and email is sent with correct reply_to header
      assert_email_sent(
        to: @invite_email,
        subject: "You were invited as an instructor to \"#{section.title}\"",
        reply_to: {"First Last", "test@test.com"}
      )
    end

    test "for an existing student: enrolls user to the given section, creates invitation token and delivers email invitation",
         %{conn: conn} do
      expect_recaptcha_success()
      stub_real_current_time()
      section = insert_direct_delivery_section()
      existing_student = user_fixture(email: @invite_email)

      post(
        conn,
        Routes.invite_path(conn, :create_bulk, section.slug,
          non_existing_users_emails: Jason.encode!([]),
          not_enrolled_users_emails: Jason.encode!([@invite_email]),
          not_active_enrolled_users_emails: Jason.encode!([]),
          role: "student",
          "g-recaptcha-response": "any",
          inviter: "author"
        )
      )

      # user is enrolled to the section as a student with :pending_confirmation status
      enrollment =
        Oli.Delivery.Sections.get_enrollment(section.slug, existing_student.id,
          filter_by_status: false
        )
        |> Repo.preload(:context_roles)

      assert enrollment.section_id == section.id

      assert enrollment.status == :pending_confirmation

      assert hd(enrollment.context_roles).uri ==
               "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"

      # invitation user_token is created
      context = "enrollment_invitation:#{section.slug}"

      assert from(ut in Oli.Accounts.UserToken,
               where:
                 ut.user_id == ^existing_student.id and ut.context == ^context and
                   ut.sent_to == @invite_email
             )
             |> Repo.one()

      # and email is sent with correct reply_to header
      assert_email_sent(
        to: @invite_email,
        subject: "You were invited as a student to \"#{section.title}\"",
        reply_to: {"First Last", "test@test.com"}
      )
    end

    test "regression: mixed-case overlap across submitted lists does not 500 and does not create duplicate user",
         %{conn: conn} do
      stub_real_current_time()
      section = insert_direct_delivery_section()
      existing_user = user_fixture(email: "MIhachi@DallasCollege.edu")

      # This reproduces the incident shape where one normalized email appeared in both
      # non_existing and not_enrolled submitted lists.
      conn =
        post(
          conn,
          Routes.invite_path(conn, :create_bulk, section.slug,
            non_existing_users_emails: Jason.encode!(["MIhachi@dallascollege.edu"]),
            not_enrolled_users_emails: Jason.encode!(["MIhachi@DallasCollege.edu"]),
            not_active_enrolled_users_emails: Jason.encode!([]),
            role: "instructor",
            inviter: "author"
          )
        )

      # The admin runs as their preview user here, so the redirect also keeps `preview_ctx`.
      %URI{path: path, query: query} = URI.parse(redirected_to(conn))
      assert path == ~p"/sections/#{section.slug}/instructor_dashboard/overview/students"

      assert %{"filter_by" => "pending_confirmation", "preview_ctx" => token} =
               URI.decode_query(query)

      assert token == conn.assigns.preview_token

      assert 1 ==
               from(u in Oli.Accounts.User,
                 where: fragment("lower(?)", u.email) == ^"mihachi@dallascollege.edu",
                 select: count(u.id)
               )
               |> Repo.one()

      enrollment =
        Oli.Delivery.Sections.get_enrollment(section.slug, existing_user.id,
          filter_by_status: false
        )

      assert enrollment.status == :pending_confirmation
    end

    test "a new invitation sent: updates the original enrollment to pending_confirmation, removes old invitation token, creates a new invitation token and delivers email invitation",
         %{conn: conn, author: author} do
      expect_recaptcha_success()
      stub_real_current_time()
      section = insert_direct_delivery_section()
      existing_student = user_fixture(email: @invite_email)

      # send the first invitation and mark it as rejected
      post(
        conn,
        Routes.invite_path(conn, :create_bulk, section.slug,
          non_existing_users_emails: Jason.encode!([]),
          not_enrolled_users_emails: Jason.encode!([@invite_email]),
          not_active_enrolled_users_emails: Jason.encode!([]),
          role: "student",
          "g-recaptcha-response": "any",
          inviter: "author"
        )
      )

      put_enrollment_status_fixture(section.id, [existing_student.id], :rejected)

      context = "enrollment_invitation:#{section.slug}"

      original_invitation_token =
        from(ut in Oli.Accounts.UserToken,
          where:
            ut.user_id == ^existing_student.id and ut.context == ^context and
              ut.sent_to == @invite_email
        )
        |> Repo.one()

      original_enrollment =
        Oli.Delivery.Sections.get_enrollment(section.slug, existing_student.id,
          filter_by_status: false
        )

      assert original_enrollment.status == :rejected

      # send the a new invitation to the same user
      post(
        conn,
        Routes.invite_path(conn, :create_bulk, section.slug,
          non_existing_users_emails: Jason.encode!([]),
          not_enrolled_users_emails: Jason.encode!([]),
          not_active_enrolled_users_emails: Jason.encode!([@invite_email]),
          role: "student",
          "g-recaptcha-response": "any",
          inviter: "author"
        )
      )

      # enrollment was updated to with :pending_confirmation status
      updated_enrollment =
        Repo.get!(Oli.Delivery.Sections.Enrollment, original_enrollment.id)
        |> Repo.preload(:context_roles)

      assert updated_enrollment.section_id == section.id

      assert updated_enrollment.status == :pending_confirmation

      assert hd(updated_enrollment.context_roles).uri ==
               "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"

      # second invitation user_token is created (the old one is removed)

      assert from(ut in Oli.Accounts.UserToken,
               where:
                 ut.user_id == ^existing_student.id and ut.context == ^context and
                   ut.sent_to == @invite_email
             )
             |> Repo.one()

      refute Repo.one(
               from(ut in Oli.Accounts.UserToken, where: ut.id == ^original_invitation_token.id)
             )

      # each invitation records its own event; the second returns the rejection to pending
      assert [_first, second] =
               audit_events(:invitation_created,
                 affected_user_id: existing_student.id,
                 actor: author
               )

      assert second.changes == %{
               "status" => %{
                 "operation" => "set",
                 "before" => "rejected",
                 "after" => "pending_confirmation"
               }
             }

      # and a new email is sent with correct reply_to header
      assert_email_sent(
        to: @invite_email,
        subject: "You were invited as a student to \"#{section.title}\"",
        reply_to: {"First Last", "test@test.com"}
      )
    end
  end

  describe "accept_user_invitation action" do
    setup [:create_section_and_user]

    test "logs in the user and redirects to the section", %{
      conn: conn,
      section: section,
      user: user
    } do
      conn =
        post(
          conn,
          ~p"/users/accept_invitation?email=#{user.email}&section_slug=#{section.slug}",
          %{"user" => %{"password" => "hello world!", "remember_me" => "false"}}
        )

      assert conn.resp_body ==
               "<html><body>You are being <a href=\"/sections/#{section.slug}\">redirected</a>.</body></html>"
    end

    test "does not log in the user and redirects to the section if the provided password is invalid",
         %{
           conn: conn,
           section: section,
           user: user
         } do
      conn =
        post(
          conn,
          ~p"/users/accept_invitation?email=#{user.email}&section_slug=#{section.slug}",
          %{"user" => %{"password" => "invalid_password", "remember_me" => "false"}}
        )

      assert conn.private.plug_session["phoenix_flash"]["error"] == "Invalid email or password"
    end
  end

  describe "accept_collaborator_invitation action" do
    setup [:create_project_and_author]

    test "logs in the author and redirects to the project", %{
      conn: conn,
      project: project,
      author: author
    } do
      conn =
        post(
          conn,
          ~p"/collaborators/accept_invitation?email=#{author.email}&project_slug=#{project.slug}",
          %{"author" => %{"password" => "hello world!", "remember_me" => "false"}}
        )

      assert conn.resp_body ==
               "<html><body>You are being <a href=\"/workspaces/course_author/#{project.slug}/overview\">redirected</a>.</body></html>"
    end

    test "does not log in the author and redirects to the project if the provided password is invalid",
         %{
           conn: conn,
           project: project,
           author: author
         } do
      conn =
        post(
          conn,
          ~p"/collaborators/accept_invitation?email=#{author.email}&project_slug=#{project.slug}",
          %{"author" => %{"password" => "invalid_password", "remember_me" => "false"}}
        )

      assert conn.private.plug_session["phoenix_flash"]["error"] == "Invalid email or password"
    end
  end

  describe "accept_author_invitation action" do
    setup [:create_author]

    test "logs in the author and redirects to the project", %{
      conn: conn,
      author: author
    } do
      conn =
        post(
          conn,
          ~p"/authors/accept_invitation?email=#{author.email}",
          %{"author" => %{"password" => "hello world!", "remember_me" => "false"}}
        )

      assert conn.resp_body ==
               "<html><body>You are being <a href=\"/workspaces/course_author/\">redirected</a>.</body></html>"
    end

    test "does not log in the author if the provided password is invalid",
         %{
           conn: conn,
           author: author
         } do
      conn =
        post(
          conn,
          ~p"/authors/accept_invitation?email=#{author.email}",
          %{"author" => %{"password" => "invalid_password", "remember_me" => "false"}}
        )

      assert conn.private.plug_session["phoenix_flash"]["error"] == "Invalid email or password"
    end
  end

  defp post_invite(caller, section, path, emails, role, inviter \\ "user") do
    build_conn()
    |> log_in_user(caller)
    |> post("/sections/#{section.slug}/#{path}", %{
      "role" => role,
      "inviter" => inviter,
      "non_existing_users_emails" => Jason.encode!([]),
      "not_active_enrolled_users_emails" => Jason.encode!([]),
      "not_enrolled_users_emails" => Jason.encode!(emails)
    })
  end

  defp refute_invited(section, user) do
    refute Oli.Delivery.Sections.get_enrollment(section.slug, user.id, filter_by_status: false)

    refute from(ut in Oli.Accounts.UserToken,
             where:
               ut.user_id == ^user.id and
                 ut.context == ^"enrollment_invitation:#{section.slug}"
           )
           |> Repo.exists?()

    assert_no_email_sent()
  end

  defp create_admin(%{conn: conn}) do
    {:ok, author} =
      Author.noauth_changeset(%Author{}, %{
        email: "test@test.com",
        given_name: "First",
        family_name: "Last",
        provider: "foo",
        system_role_id: Accounts.SystemRole.role_id().system_admin
      })
      |> Repo.insert()

    conn =
      log_in_author(conn, author)

    {:ok, conn: conn, author: author}
  end

  defp create_section_and_user(%{conn: conn}) do
    {:ok, conn: conn, section: insert_direct_delivery_section(), user: user_fixture()}
  end

  defp create_project_and_author(%{conn: conn}) do
    {:ok, conn: conn, project: insert(:project), author: author_fixture()}
  end

  defp create_author(%{conn: conn}) do
    {:ok, conn: conn, author: author_fixture()}
  end

  defp insert_direct_delivery_section do
    insert(:section,
      open_and_free: true,
      lti_1p3_deployment: nil,
      lti_1p3_deployment_id: nil
    )
  end
end
