defmodule OliWeb.DeliveryControllerTest do
  use OliWeb.ConnCase

  alias Oli.Accounts
  alias Oli.Publishing
  alias Oli.Seeder
  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Attempts.Core
  alias Phoenix.{Controller, Flash}

  import Mox
  import Oli.Factory

  describe "delivery_controller index" do
    setup [:setup_lti_session]

    test "handles student with no section", %{conn: conn, student_no_section: student_no_section} do
      conn =
        conn
        |> log_in_user(student_no_section)
        |> get(Routes.delivery_path(conn, :index))

      assert html_response(conn, 200) =~
               "This course section is not available"
    end

    test "handles user with student and instructor roles with no section", %{
      conn: conn,
      student_instructor_no_section: student_instructor_no_section
    } do
      conn =
        conn
        |> log_in_user(student_instructor_no_section)

      conn =
        conn
        |> get(Routes.delivery_path(conn, :index))

      assert redirected_to(conn) == "/sections/new/some-new-context-id"
    end

    test "handles instructor with no section or linked account", %{
      conn: conn,
      instructor_no_section: instructor_no_section
    } do
      conn =
        conn
        |> log_in_user(instructor_no_section)
        |> get(Routes.delivery_path(conn, :index))

      assert redirected_to(conn) == "/sections/new/some-new-context-id"
    end

    test "handles LMS instructor with section and redirects to instructor dashboard", %{
      conn: conn,
      section: section,
      instructor: instructor
    } do
      author_id =
        Accounts.list_authors()
        |> hd()
        |> Map.get(:id, 1)

      {:ok, _user} = Oli.TestHelpers.update_account_fixture(instructor, %{author_id: author_id})

      conn =
        conn
        |> log_in_user(instructor)
        |> get(Routes.delivery_path(conn, :index))

      assert redirected_to(conn) == ~p"/sections/#{section.slug}/manage"
    end
  end

  describe "delivery_controller research_consent" do
    test "renders SAYG saved work notice static mount point", %{conn: conn} do
      student = user_fixture(%{independent_learner: true, research_opt_out: nil})

      conn =
        conn
        |> log_in_user(student)
        |> get(Routes.delivery_path(conn, :show_research_consent))

      html = html_response(conn, 200)

      assert html =~ ~s(id="sayg_saved_work_notice")
    end
  end

  describe "delivery_controller deleted_project" do
    setup [:setup_lti_session]

    test "removes deleted project from available publications", %{
      project: project,
      author: author,
      institution: institution
    } do
      Oli.TestHelpers.publish_project_fixture(project, "some changes", author.id)

      Oli.TestHelpers.update_project_fixture(project, %{status: :deleted})

      available_publications = Publishing.available_publications(author, institution)
      assert available_publications == []
    end
  end

  describe "delivery_controller - show_enroll" do
    setup [:setup_lti_session]

    test "redirect unenrolled user to enrollment page", %{
      conn: conn,
      section: section
    } do
      enrolled_user = user_fixture(%{independent_learner: false})
      other_user = user_fixture(%{independent_learner: false})

      {:ok, _enrollment} =
        Sections.enroll(enrolled_user.id, section.id, [ContextRoles.get_role(:context_learner)])

      conn =
        Plug.Test.init_test_session(conn, lti_session: nil)
        |> log_in_user(other_user)

      {:ok, section} =
        put_section_fields(section, %{
          end_date: Timex.now() |> Timex.subtract(Timex.Duration.from_days(1))
        })

      conn = get(conn, Routes.delivery_path(conn, :show_enroll, section.slug))

      assert html_response(conn, 403) =~ "Section Has Concluded"
    end

    test "handles open and free user access when registration is closed", %{
      conn: conn,
      section: section
    } do
      enrolled_user = user_fixture(%{independent_learner: false})
      other_user = user_fixture(%{independent_learner: false})

      {:ok, _enrollment} =
        Sections.enroll(enrolled_user.id, section.id, [ContextRoles.get_role(:context_learner)])

      conn =
        Plug.Test.init_test_session(conn, lti_session: nil)
        |> log_in_user(other_user)

      {:ok, section} = put_section_fields(section, %{registration_open: false})

      conn = get(conn, Routes.delivery_path(conn, :show_enroll, section.slug))

      assert html_response(conn, 403) =~ "Section Not Available"
    end

    test "allow cognito users manual enrollment in section", %{
      conn: conn,
      section: section,
      student: student
    } do
      # Assert that the user is a cognito user
      assert student.independent_learner == false

      conn =
        conn
        |> log_in_user(student)

      enrollment_path = ~p"/sections/#{section.slug}/enroll"
      conn = get(conn, enrollment_path)

      html = response(conn, 200)

      assert html =~ "Enroll in Course Section"
      assert html =~ ~s(class="text-sm my-1 break-words")
    end

    test "redirect to requested path after login", %{conn: conn, section: section} do
      {:ok, section} = put_section_fields(section, %{requires_enrollment: true})

      conn =
        conn
        |> log_out_user()

      enrollment_path = ~p"/sections/#{section.slug}/enroll"

      conn = get(conn, enrollment_path)

      assert_redirect_to_login(conn, section.slug)
    end

    test "suspended learner using invitation link is redirected to login", %{
      conn: conn,
      section: section
    } do
      suspended_user = user_fixture(%{independent_learner: false})
      insert(:enrollment, user: suspended_user, section: section, status: :suspended)
      invite = insert(:section_invite, section: section)

      conn =
        conn
        |> log_in_user(suspended_user)
        |> get(Routes.delivery_path(conn, :enroll_independent, invite.slug))
        |> Controller.fetch_flash()

      assert redirected_to(conn) ==
               "/users/log_in?request_path=%2Fsections%2F#{section.slug}"

      assert Flash.get(conn.assigns.flash, :error) ==
               "This enrollment has been suspended. Please contact your instructor or technical support for further details or to reinstate the enrollment."
    end
  end

  describe "show_research_consent" do
    setup %{conn: conn} do
      Oli.Institutions.Audited.update_system_research_consent(
        Oli.TestHelpers.audit_context(),
        :oli_form
      )

      user = insert(:user, independent_learner: true, research_opt_out: nil)
      {:ok, conn: log_in_user(conn, user), user: user}
    end

    defp direct_section(institution) do
      insert(:section,
        open_and_free: true,
        institution: institution,
        lti_1p3_deployment: nil,
        lti_1p3_deployment_id: nil
      )
    end

    test "renders the form when the return-to section requires consent", %{conn: conn} do
      section = direct_section(insert(:institution, research_consent: :oli_form))

      conn =
        get(conn, ~p"/research_consent?user_return_to=/sections/#{section.slug}")

      assert html_response(conn, 200) =~ "Consent"
    end

    test "redirects away when the return-to section institution disables consent (MER-5717)", %{
      conn: conn
    } do
      section = direct_section(insert(:institution, research_consent: :no_form))

      conn =
        get(conn, ~p"/research_consent?user_return_to=/sections/#{section.slug}")

      assert redirected_to(conn) == Routes.delivery_path(conn, :index)
    end

    test "falls back to the global setting for a non-section return path", %{conn: conn} do
      conn = get(conn, ~p"/research_consent?user_return_to=/not/a/section")

      assert html_response(conn, 200) =~ "Consent"
    end
  end

  describe "download_course_content_info" do
    setup [:setup_lti_session, :create_project_with_units_and_modules]

    test "downloads the course content when section exists and filters by units", %{
      conn: conn,
      section: section,
      instructor: instructor
    } do
      # Filter by units
      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          Routes.delivery_path(conn, :download_course_content_info, section.slug,
            container_filter_by: :units
          )
        )

      assert get_resp_header(conn, "content-disposition") == [
               "attachment; filename=\"#{section.slug}_course_content.csv\""
             ]

      assert Enum.any?(
               get_resp_header(conn, "content-type"),
               &String.starts_with?(&1, "text/csv")
             )

      assert conn.resp_body =~ "Unit Container"
      refute conn.resp_body =~ "Module Container"
      refute conn.resp_body =~ "Loading..."

      assert response(conn, 200)
    end

    test "returns 403 when user is only a student in the section", %{
      conn: conn,
      section: section,
      student: student
    } do
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      conn =
        conn
        |> log_in_user(student)
        |> get(Routes.delivery_path(conn, :download_course_content_info, section.slug))

      assert conn.status == 403
    end

    test "returns 403 when user is an instructor of a different section", %{
      conn: conn,
      section: section
    } do
      other_instructor = user_fixture()
      other_section = insert(:section)

      Sections.enroll(other_instructor.id, other_section.id, [
        ContextRoles.get_role(:context_instructor)
      ])

      conn =
        conn
        |> log_in_user(other_instructor)
        |> get(Routes.delivery_path(conn, :download_course_content_info, section.slug))

      assert conn.status == 403
    end

    test "downloads the course content when section exists and filters by modules", %{
      conn: conn,
      section: section,
      instructor: instructor
    } do
      # Filter by modules
      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          Routes.delivery_path(conn, :download_course_content_info, section.slug,
            container_filter_by: :modules
          )
        )

      assert get_resp_header(conn, "content-disposition") == [
               "attachment; filename=\"#{section.slug}_course_content.csv\""
             ]

      assert Enum.any?(
               get_resp_header(conn, "content-type"),
               &String.starts_with?(&1, "text/csv")
             )

      refute conn.resp_body =~ "Unit Container"
      assert conn.resp_body =~ "Module Container"
      refute conn.resp_body =~ "Loading..."

      assert response(conn, 200)
    end

    test "Redirects to \"Not found\" page if the section doesn't exist", %{
      conn: conn,
      student: student
    } do
      conn =
        conn
        |> log_in_user(student)
        |> get(Routes.delivery_path(conn, :download_course_content_info, "invalid_section_slug"))

      assert response(conn, 404)
    end

    test "downloads course content metrics for only the selected student", %{conn: conn} do
      %{instructor: instructor, section: section, student2: student} =
        prepare_student_progress_data()

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          Routes.delivery_path(conn, :download_course_content_info, section.slug,
            container_filter_by: :units,
            student_id: student.id
          )
        )

      [headers, row] = NimbleCSV.RFC4180.parse_string(response(conn, 200), skip_headers: false)

      assert headers == ["title", "progress", "student_proficiency"]
      assert [_, progress, "Low"] = row
      assert_in_delta String.to_float(progress), 0.11111, 0.00001
    end

    test "returns 403 when the selected student is not enrolled in the section", %{
      conn: conn,
      section: section,
      instructor: instructor
    } do
      outsider = user_fixture()

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          Routes.delivery_path(conn, :download_course_content_info, section.slug,
            student_id: outsider.id
          )
        )

      assert response(conn, 403)
    end

    test "returns 403 when the selected student id is malformed", %{
      conn: conn,
      section: section,
      instructor: instructor
    } do
      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          Routes.delivery_path(conn, :download_course_content_info, section.slug,
            student_id: "not-a-student-id"
          )
        )

      assert response(conn, 403)
    end

    test "returns 403 when the selected user is not a learner", %{
      conn: conn,
      section: section,
      instructor: instructor
    } do
      other_instructor = user_fixture()

      Sections.enroll(other_instructor.id, section.id, [
        ContextRoles.get_role(:context_instructor)
      ])

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          Routes.delivery_path(conn, :download_course_content_info, section.slug,
            student_id: other_instructor.id
          )
        )

      assert response(conn, 403)
    end

    test "returns 403 when the selected learner also has an instructor role", %{
      conn: conn,
      section: section,
      instructor: instructor
    } do
      learner_instructor = user_fixture()

      Sections.enroll(learner_instructor.id, section.id, [
        ContextRoles.get_role(:context_learner),
        ContextRoles.get_role(:context_instructor)
      ])

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          Routes.delivery_path(conn, :download_course_content_info, section.slug,
            student_id: learner_instructor.id
          )
        )

      assert response(conn, 403)
    end
  end

  describe "download_container_progress/2" do
    test "downloads student progress per container", %{conn: conn} do
      %{instructor: instructor, section: section, unit_1_revision: unit_1_revision} =
        prepare_student_progress_data()

      container_id =
        Oli.Repo.all(Oli.Delivery.Sections.ContainedPage)
        |> Enum.reject(&is_nil(&1.container_id))
        |> List.first()
        |> Map.get(:id)

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          ~p"/sections/#{section.slug}/instructor_dashboard/downloads/progress/#{container_id}/#{unit_1_revision.slug}"
        )

      assert get_resp_header(conn, "content-disposition") == [
               "attachment; filename=\"progress__#{section.slug}__Intro_to_Physics_Module_1_2025.csv\""
             ]

      # Verify CSV content
      resp = conn.resp_body

      [headers | students] = NimbleCSV.RFC4180.parse_string(resp, skip_headers: false)
      # CSV Headers
      assert [
               "Status",
               "Name",
               "Email",
               "LMS ID",
               "Last Interaction",
               "Progress (Pct)",
               "Proficiency"
             ] == headers

      #  We have 8 students and 1 instructor
      assert Enum.count(students) == 8

      # CSV Student data
      assert ["Enrolled", "Five, Student", _, _, _, _, _] = Enum.at(students, 0)
      assert ["Enrolled", "Four, Student", _, _, _, _, _] = Enum.at(students, 1)
      assert ["Enrolled", "One, Student", _, _, _, _, _] = Enum.at(students, 2)
      assert ["Enrolled", "Three, Student", _, _, _, _, _] = Enum.at(students, 3)
      assert ["Enrolled", "Two, Student", _, _, _, _, _] = Enum.at(students, 4)
      assert ["Pending confirmation", "Seven, Student", _, _, _, _, _] = Enum.at(students, 5)
      assert ["Rejected invitation", "Eight, Student", _, _, _, _, _] = Enum.at(students, 6)
      assert ["Suspended", "Six, Student", _, _, _, _, _] = Enum.at(students, 7)
    end
  end

  describe "download_students_progress/2" do
    test "downloads student progress with different proficiency levels", %{conn: conn} do
      %{instructor: instructor, section: section, student1: student_1} =
        prepare_student_progress_data()

      # Download the CSV
      conn =
        conn
        |> log_in_user(instructor)
        |> get(~p"/sections/#{section.slug}/instructor_dashboard/downloads/students_progress")

      assert get_resp_header(conn, "content-disposition") == [
               "attachment; filename=\"#{section.slug}_students.csv\""
             ]

      assert get_resp_header(conn, "content-type") == ["text/csv"]
      assert response(conn, 200)

      # Verify CSV content
      resp = conn.resp_body

      [headers | students] = NimbleCSV.RFC4180.parse_string(resp, skip_headers: false)
      # CSV Headers
      assert [
               "Name",
               "Email",
               "LMS ID",
               "Enrollment Date",
               "Last Interaction",
               "Progress (Pct)",
               "Proficiency",
               "Requires Payment",
               "Status"
             ] == headers

      #  We have 8 students and 1 instructor
      assert Enum.count(students) == 8

      # CSV Student data
      assert ["Five, Student", _, _, _, _, "100", "High", "N/A", "Enrolled"] =
               Enum.at(students, 0)

      assert ["Four, Student", _, _, _, _, "33.03", "High", "N/A", "Enrolled"] =
               Enum.at(students, 1)

      assert ["One, Student", _, _, enrollment_date, _, "0", "Not enough data", "N/A", "Enrolled"] =
               Enum.at(students, 2)

      enrollment = Sections.get_enrollment(section.slug, student_1.id, filter_by_status: false)

      assert enrollment_date ==
               OliWeb.Common.FormatDateTime.format_datetime(enrollment.inserted_at,
                 show_timezone: false
               )

      assert ["Three, Student", _, _, _, _, "22.22", "Medium", "N/A", "Enrolled"] =
               Enum.at(students, 3)

      assert ["Two, Student", _, _, _, _, "11.11", "Low", "N/A", "Enrolled"] =
               Enum.at(students, 4)

      assert ["Seven, Student", _, _, _, _, "0", "Not enough data", "N/A", "Pending confirmation"] =
               Enum.at(students, 5)

      assert ["Eight, Student", _, _, _, _, "0", "Not enough data", "N/A", "Rejected invitation"] =
               Enum.at(students, 6)

      assert ["Six, Student", _, _, _, _, "0", "Not enough data", "N/A", "Suspended"] =
               Enum.at(students, 7)
    end

    test "downloads student progress with certificate status", %{conn: conn} do
      %{instructor: instructor, section: section, student1: student_1, student2: student_2} =
        prepare_student_progress_data()

      {:ok, section} = put_section_fields(section, %{certificate_enabled: true})
      certificate = insert(:certificate, section: section)

      insert(:granted_certificate, %{
        certificate: certificate,
        user: student_1,
        state: :earned
      })

      insert(:granted_certificate, %{
        certificate: certificate,
        user: student_2,
        state: :denied
      })

      # Download the CSV
      conn =
        conn
        |> log_in_user(instructor)
        |> get(~p"/sections/#{section.slug}/instructor_dashboard/downloads/students_progress")

      assert get_resp_header(conn, "content-disposition") == [
               "attachment; filename=\"#{section.slug}_students.csv\""
             ]

      assert get_resp_header(conn, "content-type") == ["text/csv"]
      assert response(conn, 200)

      # Verify CSV content
      resp = conn.resp_body

      [headers | students] = NimbleCSV.RFC4180.parse_string(resp, skip_headers: false)
      # CSV Headers
      assert [
               "Name",
               "Email",
               "LMS ID",
               "Enrollment Date",
               "Last Interaction",
               "Progress (Pct)",
               "Proficiency",
               "Requires Payment",
               "Status",
               "Certificate Status"
             ] == headers

      #  We have 8 students and 1 instructor
      assert Enum.count(students) == 8

      # CSV Student data
      assert ["Five, Student", _, _, _, _, "100", "High", "N/A", "Enrolled", "In Progress"] =
               Enum.at(students, 0)

      assert ["Four, Student", _, _, _, _, "33.03", "High", "N/A", "Enrolled", "In Progress"] =
               Enum.at(students, 1)

      assert ["One, Student", _, _, _, _, "0", "Not enough data", "N/A", "Enrolled", "Approved"] =
               Enum.at(students, 2)

      assert ["Three, Student", _, _, _, _, "22.22", "Medium", "N/A", "Enrolled", "In Progress"] =
               Enum.at(students, 3)

      assert ["Two, Student", _, _, _, _, "11.11", "Low", "N/A", "Enrolled", "Denied"] =
               Enum.at(students, 4)

      assert [
               "Seven, Student",
               _,
               _,
               _,
               _,
               "0",
               "Not enough data",
               "N/A",
               "Pending confirmation",
               "In Progress"
             ] =
               Enum.at(students, 5)

      assert [
               "Eight, Student",
               _,
               _,
               _,
               _,
               "0",
               "Not enough data",
               "N/A",
               "Rejected invitation",
               "In Progress"
             ] =
               Enum.at(students, 6)

      assert [
               "Six, Student",
               _,
               _,
               _,
               _,
               "0",
               "Not enough data",
               "N/A",
               "Suspended",
               "In Progress"
             ] =
               Enum.at(students, 7)
    end

    test "returns 403 for learners", %{conn: conn} do
      %{section: section, student1: student} = prepare_student_progress_data()

      conn =
        conn
        |> log_in_user(student)
        |> get(~p"/sections/#{section.slug}/instructor_dashboard/downloads/students_progress")

      assert conn.status == 403
    end

    test "prevents slug swapping across sections", %{conn: conn} do
      %{instructor: instructor} = prepare_student_progress_data()
      other_section = insert(:section)

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          ~p"/sections/#{other_section.slug}/instructor_dashboard/downloads/students_progress"
        )

      assert conn.status == 403
    end

    test "Redirects to \"Not found\" page if the section doesn't exist", %{conn: conn} do
      %{instructor: instructor, section: _section} = prepare_student_progress_data()

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          ~p"/sections/invalid_section_slug/instructor_dashboard/downloads/students_progress"
        )

      assert response(conn, 404)
    end
  end

  describe "download_learning_objectives" do
    setup [:setup_lti_session]

    test "downloads the learning objectives when section exists", %{
      conn: conn,
      section: section,
      instructor: instructor
    } do
      conn =
        conn
        |> log_in_user(instructor)
        |> get(Routes.delivery_path(conn, :download_learning_objectives, section.slug))

      Enum.any?(conn.resp_headers, fn h ->
        h ==
          {"content-disposition", "attachment; filename=\"#{section.slug}_students.csv\""}
      end)

      Enum.any?(conn.resp_headers, fn h -> h == {"content-type", "text/csv"} end)
      assert response(conn, 200)
    end

    test "Redirects to \"Not found\" page if the section doesn't exist", %{
      conn: conn,
      student: student
    } do
      conn =
        conn
        |> log_in_user(student)

      conn =
        conn
        |> get(Routes.delivery_path(conn, :download_learning_objectives, "invalid_section_slug"))

      assert response(conn, 404)
    end

    test "returns 403 when the selected student is not enrolled in the section", %{
      conn: conn,
      section: section,
      instructor: instructor
    } do
      outsider = user_fixture()

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          Routes.delivery_path(conn, :download_learning_objectives, section.slug,
            student_id: outsider.id
          )
        )

      assert response(conn, 403)
    end
  end

  describe "download_learning_objectives with objectives that left the course content" do
    setup [:instructor_conn, :create_project_with_objectives]

    test "omits objectives that no active page or activity references", %{
      conn: conn,
      instructor: instructor,
      section: section,
      project: project,
      publication: publication,
      obj_revision_1: obj_revision_1
    } do
      %{authors: [author]} = project

      # An objective that was deleted in authoring, and so is not attached to any page or
      # activity of the section, but still has its own section resource.
      orphan_resource = insert(:resource)

      orphan_revision =
        insert(:revision,
          resource: orphan_resource,
          resource_type_id: Oli.Resources.ResourceType.id_for_objective(),
          slug: "orphan_objective",
          title: "Orphan Objective",
          deleted: true
        )

      insert(:project_resource, project_id: project.id, resource_id: orphan_resource.id)

      insert(:published_resource,
        publication: publication,
        resource: orphan_resource,
        revision: orphan_revision
      )

      {:ok, _publication} = Publishing.update_publication(publication, %{published: nil})

      {:ok, publication} =
        Oli.TestHelpers.publish_project_fixture(project, "some changes", author.id)

      Sections.update_section_project_publication(section, project.id, publication.id)
      Sections.rebuild_section_resources(section: section, publication: publication)
      {:ok, _} = Sections.rebuild_contained_objectives(section)
      Sections.PostProcessing.apply(section, :all)

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      assert Enum.any?(
               Oli.Delivery.Sections.SectionResourceDepot.objectives(section.id),
               &(&1.resource_id == orphan_resource.id)
             )

      conn =
        conn
        |> log_in_user(instructor)
        |> get(Routes.delivery_path(conn, :download_learning_objectives, section.slug))

      csv = response(conn, 200)

      assert csv =~ obj_revision_1.title
      refute csv =~ orphan_revision.title
    end

    test "downloads proficiency for only the selected student", %{
      conn: conn,
      instructor: instructor,
      section: section,
      obj_revision_1: objective
    } do
      student = user_fixture()
      other_student = user_fixture()
      learner_role = [ContextRoles.get_role(:context_learner)]
      objective_type_id = Oli.Resources.ResourceType.id_for_objective()

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(student.id, section.id, learner_role)
      Sections.enroll(other_student.id, section.id, learner_role)

      insert(:resource_summary,
        section_id: section.id,
        user_id: student.id,
        resource_id: objective.resource_id,
        resource_type_id: objective_type_id,
        num_first_attempts: 3,
        num_first_attempts_correct: 3
      )

      insert(:resource_summary,
        section_id: section.id,
        user_id: other_student.id,
        resource_id: objective.resource_id,
        resource_type_id: objective_type_id,
        num_first_attempts: 3,
        num_first_attempts_correct: 0
      )

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          Routes.delivery_path(conn, :download_learning_objectives, section.slug,
            student_id: student.id
          )
        )

      assert response(conn, 200) =~ "#{objective.title},,High,"
    end
  end

  describe "download_student_progress" do
    test "downloads student-specific progress csv", %{conn: conn} do
      %{instructor: instructor, section: section, student1: student} =
        prepare_student_progress_data()

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          ~p"/sections/#{section.slug}/instructor_dashboard/downloads/student_progress/#{student.id}"
        )

      assert get_resp_header(conn, "content-disposition") == [
               "attachment; filename=\"#{section.slug}_student_#{student.id}_progress.csv\""
             ]

      assert get_resp_header(conn, "content-type") == ["text/csv"]
      assert response(conn, 200)

      [headers | rows] = NimbleCSV.RFC4180.parse_string(conn.resp_body, skip_headers: false)

      assert headers == [
               "#",
               "Resource Title",
               "Type",
               "Score",
               "# Attempts",
               "# Accesses",
               "First Visited",
               "Last Visited"
             ]

      assert length(rows) > 0
    end

    test "returns 403 for learners", %{conn: conn} do
      %{section: section, student1: student} = prepare_student_progress_data()

      conn =
        conn
        |> log_in_user(student)
        |> get(
          ~p"/sections/#{section.slug}/instructor_dashboard/downloads/student_progress/#{student.id}"
        )

      assert conn.status == 403
    end

    test "returns 403 when student id is invalid", %{conn: conn} do
      %{instructor: instructor, section: section} = prepare_student_progress_data()

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          ~p"/sections/#{section.slug}/instructor_dashboard/downloads/student_progress/not-a-number"
        )

      assert conn.status == 403
    end

    test "returns 403 when target user is not enrolled in the section", %{conn: conn} do
      %{instructor: instructor, section: section} = prepare_student_progress_data()
      outsider = user_fixture()

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          ~p"/sections/#{section.slug}/instructor_dashboard/downloads/student_progress/#{outsider.id}"
        )

      assert conn.status == 403
    end

    test "redirects to not found for invalid section", %{conn: conn} do
      %{instructor: instructor, student1: student} = prepare_student_progress_data()

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          ~p"/sections/invalid_section_slug/instructor_dashboard/downloads/student_progress/#{student.id}"
        )

      assert response(conn, 404)
    end
  end

  describe "download_quiz_scores" do
    setup [:setup_lti_session]

    test "downloads the quiz scores when section exists", %{
      conn: conn,
      instructor: instructor
    } do
      %{section: section} = basic_section(nil)
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      conn =
        conn
        |> log_in_user(instructor)
        |> get(Routes.delivery_path(conn, :download_quiz_scores, section.slug))

      Enum.any?(conn.resp_headers, fn h ->
        h ==
          {"content-disposition", "attachment; filename=\"#{section.slug}_quiz_scores.csv\""}
      end)

      Enum.any?(conn.resp_headers, fn h -> h == {"content-type", "text/csv"} end)
      assert response(conn, 200)
    end

    test "Redirects to \"Not found\" page if the section doesn't exist", %{
      conn: conn,
      instructor: instructor
    } do
      conn =
        conn
        |> log_in_user(instructor)
        |> get(Routes.delivery_path(conn, :download_quiz_scores, "invalid_section_slug"))

      assert response(conn, 404)
    end

    test "downloads quiz scores for only the selected student", %{
      conn: conn,
      instructor: instructor
    } do
      %{section: section} = basic_section(nil)
      student = user_fixture(%{email: "selected@example.edu"})
      other_student = user_fixture(%{email: "other@example.edu"})
      learner_role = [ContextRoles.get_role(:context_learner)]

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(student.id, section.id, learner_role)
      Sections.enroll(other_student.id, section.id, learner_role)

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          Routes.delivery_path(conn, :download_quiz_scores, section.slug, student_id: student.id)
        )

      csv = response(conn, 200)
      assert csv =~ student.email
      refute csv =~ other_student.email
    end

    test "returns 403 when the selected student is not enrolled in the section", %{
      conn: conn,
      instructor: instructor
    } do
      %{section: section} = basic_section(nil)
      outsider = user_fixture()
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          Routes.delivery_path(conn, :download_quiz_scores, section.slug, student_id: outsider.id)
        )

      assert response(conn, 403)
    end
  end

  describe "download_scored_pages" do
    setup [:setup_lti_session]

    test "downloads scored pages csv when section exists", %{
      conn: conn,
      section: section,
      instructor: instructor
    } do
      conn =
        conn
        |> log_in_user(instructor)
        |> get(Routes.delivery_path(conn, :download_scored_pages, section.slug))

      assert Enum.any?(conn.resp_headers, fn
               {"content-disposition", value} ->
                 value =~ "#{section.slug}_scored_pages.csv"

               _ ->
                 false
             end)

      assert Enum.any?(conn.resp_headers, fn h -> h == {"content-type", "text/csv"} end)
      assert response(conn, 200)
    end

    test "redirects to not found for invalid section", %{conn: conn, instructor: instructor} do
      conn =
        conn
        |> log_in_user(instructor)
        |> get(Routes.delivery_path(conn, :download_scored_pages, "invalid_section_slug"))

      assert response(conn, 404)
    end
  end

  describe "download_practice_pages" do
    setup [:setup_lti_session]

    test "downloads practice pages csv when section exists", %{
      conn: conn,
      section: section,
      instructor: instructor
    } do
      conn =
        conn
        |> log_in_user(instructor)
        |> get(Routes.delivery_path(conn, :download_practice_pages, section.slug))

      assert Enum.any?(conn.resp_headers, fn
               {"content-disposition", value} ->
                 value =~ "#{section.slug}_practice_pages.csv"

               _ ->
                 false
             end)

      assert Enum.any?(conn.resp_headers, fn h -> h == {"content-type", "text/csv"} end)
      assert response(conn, 200)
    end

    test "redirects to not found for invalid section", %{conn: conn, instructor: instructor} do
      conn =
        conn
        |> log_in_user(instructor)
        |> get(Routes.delivery_path(conn, :download_practice_pages, "invalid_section_slug"))

      assert response(conn, 404)
    end
  end

  describe "independent learner" do
    setup [:setup_independent_learner_session]

    test "shows enroll page if user is not enrolled", %{conn: conn, oaf_section_1: section} do
      conn = get(conn, Routes.delivery_path(conn, :show_enroll, section.slug))

      assert html_response(conn, 200) =~ section.title
      assert html_response(conn, 200) =~ Routes.delivery_path(conn, :process_enroll, section.slug)
    end

    test "enroll redirects to section overview if user is already enrolled", %{
      conn: conn,
      oaf_section_1: section,
      user: user
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])

      conn = get(conn, Routes.delivery_path(conn, :show_enroll, section.slug))

      assert html_response(conn, 302) =~
               ~p"/sections/#{section.slug}"
    end

    test "handles open and free user access when date is before start date", %{
      conn: conn,
      oaf_section_1: section
    } do
      enrolled_user = user_fixture(%{independent_learner: true})
      other_user = user_fixture(%{independent_learner: true})

      {:ok, _enrollment} =
        Sections.enroll(enrolled_user.id, section.id, [ContextRoles.get_role(:context_learner)])

      conn =
        Plug.Test.init_test_session(conn, lti_session: nil)
        |> log_in_user(other_user)

      {:ok, section} =
        put_section_fields(section, %{
          start_date: Timex.now() |> Timex.add(Timex.Duration.from_days(1))
        })

      conn = get(conn, Routes.delivery_path(conn, :show_enroll, section.slug))

      assert html_response(conn, 403) =~ "Section Has Not Started"
    end
  end

  @moduletag :capture_log
  describe "enroll independent (without user logged in)" do
    test "redirects to invalid join when invite slug does not exist", %{conn: conn} do
      conn = get(conn, Routes.delivery_path(conn, :enroll_independent, "some_invitation"))

      assert html_response(conn, 302) =~
               "You are being <a href=\"/sections/join/invalid\">redirected"
    end

    test "shows enroll page with options for enrolling as guest, signing in, and signing up",
         %{conn: conn} do
      section = insert(:section)
      section_invite = insert(:section_invite, %{section: section})

      conn = get(conn, Routes.delivery_path(conn, :enroll_independent, section_invite.slug))

      assert html_response(conn, 200) =~ section.title
      assert html_response(conn, 200) =~ "Enroll in Course Section"
      assert html_response(conn, 200) =~ "Enroll as Guest"
      assert html_response(conn, 200) =~ "Sign In"
      assert html_response(conn, 200) =~ "Sign Up"
    end

    test "shows enroll page when section is open and free and does not require enrollment",
         %{conn: conn} do
      section = insert(:section, requires_enrollment: false, open_and_free: true)
      section_invite = insert(:section_invite, %{section: section})

      conn = get(conn, Routes.delivery_path(conn, :enroll_independent, section_invite.slug))

      assert html_response(conn, 200) =~ section.title
      assert html_response(conn, 200) =~ "Enroll in Course Section"
    end

    test "redirects enrollment link to account creation when section requires enrollment",
         %{conn: conn} do
      section = direct_delivery_section(%{requires_enrollment: true})
      section_invite = insert(:section_invite, %{section: section})

      conn = get(conn, Routes.delivery_path(conn, :enroll_independent, section_invite.slug))

      assert redirected_to(conn) ==
               ~p"/users/register?#{[section: section.slug, from_invitation_link?: true]}"
    end

    test "redirects an LMS enrollment link to login when section requires enrollment",
         %{conn: conn} do
      section = insert(:section, open_and_free: false, requires_enrollment: true)
      section_invite = insert(:section_invite, %{section: section})

      conn = get(conn, Routes.delivery_path(conn, :enroll_independent, section_invite.slug))

      assert_redirect_to_login(conn, section.slug)
    end
  end

  @moduletag :capture_log
  describe "enroll independent (with user logged in)" do
    setup [:user_conn]

    test "redirects to invalid join view", %{conn: conn} do
      section = insert(:section)
      date_expires = DateTime.add(DateTime.utc_now(), -3600)
      section_invite = insert(:section_invite, %{section: section, date_expires: date_expires})

      conn = get(conn, Routes.delivery_path(conn, :enroll_independent, section_invite.slug))

      assert html_response(conn, 302) =~
               "You are being <a href=\"/sections/join/invalid\">redirected"
    end

    test "redirects to section unavailable when section has yet to be started", %{conn: conn} do
      section = direct_delivery_section()
      later = DateTime.add(DateTime.utc_now(), 100_000)

      {:ok, section} = put_section_fields(section, %{start_date: later})
      assert {:unavailable, :before_start_date} == Oli.Delivery.Sections.available?(section)

      section_invite = insert(:section_invite, %{section: section})
      refute Oli.Delivery.Sections.SectionInvites.link_expired?(section_invite)

      conn = get(conn, Routes.delivery_path(conn, :enroll_independent, section_invite.slug))

      assert html_response(conn, 403) =~
               "You are attempting to access a section before its scheduled start date."
    end

    test "redirects to section unavailable when section has already ended", %{conn: conn} do
      section = direct_delivery_section()
      in_the_past = DateTime.add(DateTime.utc_now(), -100_000)

      {:ok, section} = put_section_fields(section, %{end_date: in_the_past})
      assert {:unavailable, :after_end_date} == Oli.Delivery.Sections.available?(section)

      section_invite = insert(:section_invite, %{section: section})
      refute Oli.Delivery.Sections.SectionInvites.link_expired?(section_invite)

      conn = get(conn, Routes.delivery_path(conn, :enroll_independent, section_invite.slug))

      assert html_response(conn, 403) =~
               "You are attempting to access a section after its scheduled end date."
    end

    test "shows enroll view", %{conn: conn} do
      section = direct_delivery_section()
      section_invite = insert(:section_invite, %{section: section})

      conn = get(conn, Routes.delivery_path(conn, :enroll_independent, section_invite.slug))

      assert html_response(conn, 200) =~ "Enroll in Course Section"
    end

    test "does not display Sign Up link", %{conn: conn} do
      section = direct_delivery_section()
      section_invite = insert(:section_invite, %{section: section})

      conn = get(conn, Routes.delivery_path(conn, :enroll_independent, section_invite.slug))

      refute html_response(conn, 200) =~ "Sign Up"

      refute html_response(conn, 200) =~
               ~s(<a href="/registration/new?section=#{section.slug}&amp;from_invitation_link%3F=true")
    end
  end

  describe "enroll independent (as guest user)" do
    setup [:guest_conn]

    test "redirects to invalid join view", %{conn: conn} do
      section = direct_delivery_section()
      date_expires = DateTime.add(DateTime.utc_now(), -3600)
      section_invite = insert(:section_invite, %{section: section, date_expires: date_expires})

      conn = get(conn, Routes.delivery_path(conn, :enroll_independent, section_invite.slug))

      assert html_response(conn, 302) =~
               "You are being <a href=\"/sections/join/invalid\">redirected"
    end

    test "redirects to section unavailable when section has yet to be started", %{conn: conn} do
      section = direct_delivery_section()
      later = DateTime.add(DateTime.utc_now(), 100_000)

      {:ok, section} = put_section_fields(section, %{start_date: later})
      assert {:unavailable, :before_start_date} == Oli.Delivery.Sections.available?(section)

      section_invite = insert(:section_invite, %{section: section})
      refute Oli.Delivery.Sections.SectionInvites.link_expired?(section_invite)

      conn = get(conn, Routes.delivery_path(conn, :enroll_independent, section_invite.slug))

      assert html_response(conn, 403) =~
               "You are attempting to access a section before its scheduled start date."
    end

    test "redirects to section unavailable when section has already ended", %{conn: conn} do
      section = direct_delivery_section()
      in_the_past = DateTime.add(DateTime.utc_now(), -100_000)

      {:ok, section} = put_section_fields(section, %{end_date: in_the_past})
      assert {:unavailable, :after_end_date} == Oli.Delivery.Sections.available?(section)

      section_invite = insert(:section_invite, %{section: section})
      refute Oli.Delivery.Sections.SectionInvites.link_expired?(section_invite)

      conn = get(conn, Routes.delivery_path(conn, :enroll_independent, section_invite.slug))

      assert html_response(conn, 403) =~
               "You are attempting to access a section after its scheduled end date."
    end

    test "redirects to account creation with section slug and from_invitation_link? as true as query params",
         %{conn: conn} do
      section = direct_delivery_section(%{requires_enrollment: true})
      section_invite = insert(:section_invite, %{section: section})

      conn =
        get(
          conn,
          Routes.delivery_path(conn, :enroll_independent, section_invite.slug,
            from_invitation_link?: true
          )
        )

      assert redirected_to(conn) ==
               ~p"/users/register?#{[section: section.slug, from_invitation_link?: true]}"
    end

    test "shows enroll view and Sign In link", %{conn: conn} do
      section = direct_delivery_section()
      section_invite = insert(:section_invite, %{section: section})

      conn =
        get(
          conn,
          Routes.delivery_path(conn, :enroll_independent, section_invite.slug,
            from_invitation_link?: true
          )
        )

      assert html_response(conn, 200) =~ "Enroll in Course Section"

      assert html_response(conn, 200) =~
               ~s(<a href="/users/log_in?section=#{section.slug}&amp;from_invitation_link%3F=true" )
    end

    test "shows enroll view and Sign Up link", %{conn: conn} do
      section = direct_delivery_section()
      section_invite = insert(:section_invite, %{section: section})

      conn =
        get(
          conn,
          Routes.delivery_path(conn, :enroll_independent, section_invite.slug,
            from_invitation_link?: true
          )
        )

      assert html_response(conn, 200) =~ "Sign Up"

      assert html_response(conn, 200) =~
               ~s(<a href="/users/register?section=#{section.slug}&amp;from_invitation_link%3F=true")
    end
  end

  describe "enroll in the section while logged in" do
    setup [:user_conn]

    test "a signed-in learner who enrolls is the actor", %{conn: conn, user: user} do
      section = direct_delivery_section(%{requires_enrollment: true})
      expect(Oli.Test.RecaptchaMock, :verify, fn _ -> {:success, true} end)

      conn =
        post(conn, Routes.delivery_path(conn, :process_enroll, section.slug), %{
          "g-recaptcha-response" => "some-valid-capcha-data"
        })

      assert redirected_to(conn) == "/sections/#{section.slug}"

      assert_audited(:enrollment_changed,
        section_id: section.id,
        affected_user_id: user.id,
        actor: user,
        source: :ui
      )
    end

    test "redirects to overview section screen if section requires enrollment", %{conn: conn} do
      section = direct_delivery_section(%{requires_enrollment: true})
      conn = get(conn, Routes.delivery_path(conn, :show_enroll, section.slug))

      assert html_response(conn, 200) =~
               "Enroll"

      expect_recaptcha_failure()
      conn = post(conn, Routes.delivery_path(conn, :process_enroll, section.slug))

      assert html_response(conn, 200) =~
               section.title
    end

    test "redirects to overview section screen if section does not requires enrollment", %{
      conn: conn
    } do
      section = direct_delivery_section(%{requires_enrollment: false})
      conn = get(conn, Routes.delivery_path(conn, :show_enroll, section.slug))

      assert html_response(conn, 200) =~
               "Enroll"

      expect_recaptcha_failure()
      conn = post(conn, Routes.delivery_path(conn, :process_enroll, section.slug))

      assert html_response(conn, 200) =~
               section.title
    end
  end

  describe "enroll in the section without being logged in" do
    test "redirects to login screen if section requires enrollment", %{conn: conn} do
      section = direct_delivery_section(%{requires_enrollment: true})
      conn = get(conn, Routes.delivery_path(conn, :show_enroll, section.slug))

      assert_redirect_to_login(conn, section.slug)

      conn = mock_captcha(conn, section)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "Cannot enroll guest users in a course section that requires enrollment"

      assert response(conn, 302) =~
               "<html><body>You are being <a href=\"/users/log_in?request_path=/sections/#{section.slug}/enroll\">redirected</a>.</body></html>"
    end

    test "does not treat the invitation-link query flag as an enrollment link", %{conn: conn} do
      section = direct_delivery_section(%{requires_enrollment: true})

      conn =
        get(
          conn,
          Routes.delivery_path(conn, :show_enroll, section.slug, from_invitation_link?: true)
        )

      assert_redirect_to_login(conn, section.slug)
    end

    test "redirects to overview section screen if section does not requires enrollment", %{
      conn: conn
    } do
      section = direct_delivery_section(%{requires_enrollment: false})
      conn = get(conn, Routes.delivery_path(conn, :show_enroll, section.slug))

      assert html_response(conn, 200) =~
               "Enroll as Guest"

      conn = mock_captcha(conn, section)

      assert response(conn, 302) =~
               "<html><body>You are being <a href=\"/sections/#{section.slug}\">redirected</a>.</body></html>"

      # the guest created for the visit enrolls themselves
      [enrollment] = Sections.list_enrollments(section.slug)
      guest = Oli.Accounts.get_user!(enrollment.user_id)

      assert_audited(:enrollment_changed,
        section_id: section.id,
        affected_user_id: guest.id,
        actor: guest,
        source: :ui
      )
    end
  end

  defp mock_captcha(conn, section) do
    expect(Oli.Test.RecaptchaMock, :verify, fn _ -> {:success, true} end)

    conn
    |> recycle(conn)
    |> post(Routes.delivery_path(conn, :process_enroll, section.slug), %{
      "g-recaptcha-response" => "some-valid-capcha-data"
    })
  end

  defp setup_lti_session(%{conn: conn}) do
    author = author_fixture()

    %{project: project, publication: base_publication} = insert_project_with_resource(author)
    institution = insert(:institution, institution_email: author.email)

    tool_jwk = jwk_fixture()

    registration = registration_fixture(%{tool_jwk_id: tool_jwk.id})

    deployment =
      deployment_fixture(%{institution_id: institution.id, registration_id: registration.id})

    section =
      section_fixture(%{
        institution_id: institution.id,
        lti_1p3_deployment_id: deployment.id,
        base_project_id: project.id
      })

    {:ok, section} = Sections.create_section_resources(section, base_publication)

    institution_no_rc = insert(:institution, research_consent: :no_form)
    deployment_no_rc = insert(:lti_deployment, institution: institution_no_rc)

    section_no_rc =
      insert(:section, institution: institution_no_rc, lti_1p3_deployment: deployment_no_rc)

    student = user_fixture(%{independent_learner: false})
    student_no_section = user_fixture(%{independent_learner: false})
    student_no_rc = user_fixture(%{independent_learner: false})
    instructor = user_fixture(%{independent_learner: false})
    instructor_no_rc = user_fixture(%{independent_learner: false})
    instructor_no_section = user_fixture(%{independent_learner: false})
    student_instructor_no_section = user_fixture(%{independent_learner: false})

    instructor_ctx = [ContextRoles.get_role(:context_instructor)]
    Sections.enroll(instructor.id, section.id, instructor_ctx)
    Sections.enroll(instructor_no_rc.id, section_no_rc.id, instructor_ctx)

    %{project: project, publication: publication} = project_fixture(author)

    conn = Plug.Test.init_test_session(conn, lti_session: nil)

    _lti_param_ids = %{
      student:
        cache_lti_params(
          %{
            "iss" => registration.issuer,
            "aud" => [registration.client_id],
            "sub" => student.sub,
            "exp" => Timex.now() |> Timex.add(Timex.Duration.from_hours(1)) |> Timex.to_unix(),
            "https://purl.imsglobal.org/spec/lti/claim/context" => %{
              "id" => section.context_id,
              "title" => section.title
            },
            "https://purl.imsglobal.org/spec/lti/claim/roles" => [
              "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"
            ],
            "https://purl.imsglobal.org/spec/lti/claim/deployment_id" => deployment.deployment_id
          },
          student.id
        ),
      student_no_section:
        cache_lti_params(
          %{
            "iss" => registration.issuer,
            "aud" => [registration.client_id],
            "sub" => student_no_section.sub,
            "exp" => Timex.now() |> Timex.add(Timex.Duration.from_hours(1)) |> Timex.to_unix(),
            "https://purl.imsglobal.org/spec/lti/claim/context" => %{
              "id" => "some-new-context-id",
              "title" => "some new title"
            },
            "https://purl.imsglobal.org/spec/lti/claim/roles" => [
              "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"
            ],
            "https://purl.imsglobal.org/spec/lti/claim/deployment_id" => deployment.deployment_id
          },
          student_no_section.id
        ),
      student_no_rc:
        cache_lti_params(
          %{
            "iss" => deployment_no_rc.registration.issuer,
            "aud" => [deployment_no_rc.registration.client_id],
            "sub" => student.sub,
            "exp" => Timex.now() |> Timex.add(Timex.Duration.from_hours(1)) |> Timex.to_unix(),
            "https://purl.imsglobal.org/spec/lti/claim/context" => %{
              "id" => section_no_rc.context_id,
              "title" => section_no_rc.title
            },
            "https://purl.imsglobal.org/spec/lti/claim/roles" => [
              "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"
            ],
            "https://purl.imsglobal.org/spec/lti/claim/deployment_id" =>
              deployment_no_rc.deployment_id
          },
          student_no_rc.id
        ),
      instructor_no_rc:
        cache_lti_params(
          %{
            "iss" => deployment_no_rc.registration.issuer,
            "aud" => [deployment_no_rc.registration.client_id],
            "sub" => instructor.sub,
            "exp" => Timex.now() |> Timex.add(Timex.Duration.from_hours(1)) |> Timex.to_unix(),
            "https://purl.imsglobal.org/spec/lti/claim/context" => %{
              "id" => section_no_rc.context_id,
              "title" => section_no_rc.title
            },
            "https://purl.imsglobal.org/spec/lti/claim/roles" => [
              "http://purl.imsglobal.org/vocab/lis/v2/membership#Instructor"
            ],
            "https://purl.imsglobal.org/spec/lti/claim/deployment_id" =>
              deployment_no_rc.deployment_id
          },
          instructor_no_rc.id
        ),
      instructor:
        cache_lti_params(
          %{
            "iss" => registration.issuer,
            "aud" => [registration.client_id],
            "sub" => instructor.sub,
            "exp" => Timex.now() |> Timex.add(Timex.Duration.from_hours(1)) |> Timex.to_unix(),
            "https://purl.imsglobal.org/spec/lti/claim/context" => %{
              "id" => section.context_id,
              "title" => section.title
            },
            "https://purl.imsglobal.org/spec/lti/claim/roles" => [
              "http://purl.imsglobal.org/vocab/lis/v2/membership#Instructor"
            ],
            "https://purl.imsglobal.org/spec/lti/claim/deployment_id" => deployment.deployment_id
          },
          instructor.id
        ),
      instructor_no_section:
        cache_lti_params(
          %{
            "iss" => registration.issuer,
            "aud" => [registration.client_id],
            "sub" => instructor_no_section.sub,
            "exp" => Timex.now() |> Timex.add(Timex.Duration.from_hours(1)) |> Timex.to_unix(),
            "https://purl.imsglobal.org/spec/lti/claim/context" => %{
              "id" => "some-new-context-id",
              "title" => "some new title"
            },
            "https://purl.imsglobal.org/spec/lti/claim/roles" => [
              "http://purl.imsglobal.org/vocab/lis/v2/membership#Instructor"
            ],
            "https://purl.imsglobal.org/spec/lti/claim/deployment_id" => deployment.deployment_id
          },
          instructor_no_section.id
        ),
      student_instructor_no_section:
        cache_lti_params(
          %{
            "iss" => registration.issuer,
            "aud" => [registration.client_id],
            "sub" => student_instructor_no_section.sub,
            "exp" => Timex.now() |> Timex.add(Timex.Duration.from_hours(1)) |> Timex.to_unix(),
            "https://purl.imsglobal.org/spec/lti/claim/context" => %{
              "id" => "some-new-context-id",
              "title" => "some new title"
            },
            "https://purl.imsglobal.org/spec/lti/claim/roles" => [
              "http://purl.imsglobal.org/vocab/lis/v2/membership#Instructor",
              "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"
            ],
            "https://purl.imsglobal.org/spec/lti/claim/deployment_id" => deployment.deployment_id
          },
          student_instructor_no_section.id
        )
    }

    {:ok,
     conn: conn,
     author: author,
     institution: institution,
     section: section,
     student: student,
     student_no_rc: student_no_rc,
     student_no_section: student_no_section,
     instructor: instructor,
     instructor_no_section: instructor_no_section,
     student_instructor_no_section: student_instructor_no_section,
     project: project,
     publication: publication,
     section_no_rc: section_no_rc}
  end

  defp setup_independent_learner_session(%{conn: conn}) do
    user = user_fixture()

    conn =
      Plug.Test.init_test_session(conn, [])
      |> log_in_user(user)

    map = Seeder.base_project_with_resource4()

    Map.merge(%{conn: conn, user: user}, map)
  end

  defp assert_redirect_to_login(conn, section_slug) do
    enrollment_path = ~p"/sections/#{section_slug}/enroll"

    redirected_path =
      ~p"/users/log_in?#{[section: section_slug, from_invitation_link?: true, request_path: enrollment_path]}"

    {:safe, link} =
      Phoenix.HTML.Link.link("redirected", to: redirected_path) |> Phoenix.HTML.raw()

    assert html_response(conn, 302) =~ "You are being #{link}."
  end

  describe "download_intelligent_dashboard/2" do
    test "downloads the intelligent dashboard export zip for instructors", %{conn: conn} do
      %{instructor: instructor, section: section} = prepare_student_progress_data()

      conn =
        conn
        |> log_in_user(instructor)
        |> get(
          ~p"/sections/#{section.slug}/instructor_dashboard/downloads/intelligent_dashboard?dashboard_scope=course&tile_progress[threshold]=80&timezone=America/New_York"
        )

      assert response(conn, 200)

      assert get_resp_header(conn, "content-type") == ["application/zip"]

      [content_disposition] = get_resp_header(conn, "content-disposition")
      assert content_disposition =~ "attachment;"
      assert content_disposition =~ "#{section.slug}_intelligent_dashboard_export_"

      zip_path =
        Path.join(
          System.tmp_dir!(),
          "intelligent_dashboard_export_test_#{System.unique_integer([:positive])}.zip"
        )

      File.write!(zip_path, conn.resp_body)
      {:ok, entries} = :zip.unzip(String.to_charlist(zip_path), [:memory])
      File.rm!(zip_path)

      entry_names =
        entries
        |> Enum.map(fn {name, _content} -> name end)
        |> Enum.sort()

      assert ~c"dashboard_metadata.csv" in entry_names
      assert ~c"student_progress.csv" in entry_names
      assert ~c"student_support_list.csv" in entry_names

      metadata_csv =
        entries
        |> Enum.find_value(fn
          {~c"dashboard_metadata.csv", content} -> to_string(content)
          _ -> nil
        end)

      assert metadata_csv =~ "course_name,Test project"
      assert metadata_csv =~ "course_section,Section title"
    end

    test "downloads the intelligent dashboard export zip for content admins", %{conn: conn} do
      %{section: section} = prepare_student_progress_data()

      content_admin =
        author_fixture(%{system_role_id: Accounts.SystemRole.role_id().content_admin})

      conn =
        conn
        |> log_in_author(content_admin)
        |> get(
          ~p"/sections/#{section.slug}/instructor_dashboard/downloads/intelligent_dashboard?dashboard_scope=course"
        )

      assert response(conn, 200)
      assert %{id: hidden_instructor_id} = conn.assigns.current_user
      assert is_integer(hidden_instructor_id)
      assert hidden_instructor_id != content_admin.id

      assert get_resp_header(conn, "content-type") == ["application/zip"]

      [content_disposition] = get_resp_header(conn, "content-disposition")
      assert content_disposition =~ "attachment;"
      assert content_disposition =~ "#{section.slug}_intelligent_dashboard_export_"
    end
  end

  defp prepare_student_progress_data() do
    project = insert(:project, title: "Test project")

    container_id = Oli.Resources.ResourceType.id_for_container()
    type_for_page = Oli.Resources.ResourceType.id_for_page()

    page_revision =
      insert(:revision, resource_type_id: type_for_page, graded: true)

    unit_1_revision =
      insert(:revision,
        resource_type_id: container_id,
        children: [page_revision.resource_id],
        slug: "Intro to Physics! 🚀 - Module #1 @2025"
      )

    root_container_revision =
      insert(:revision, resource_type_id: container_id, children: [unit_1_revision.resource_id])

    # Link resources to project
    [root_container_revision, unit_1_revision, page_revision]
    |> Enum.each(fn revision ->
      insert(:project_resource, project: project, resource: revision.resource)
    end)

    # Create publication
    publication =
      insert(:publication, project: project, root_resource: root_container_revision.resource)

    # Create published resources
    [root_container_revision, unit_1_revision, page_revision]
    |> Enum.each(fn revision ->
      insert(:published_resource,
        publication: publication,
        resource: revision.resource,
        revision: revision
      )
    end)

    # Create section
    section = insert(:section, base_project: project, title: "Section title")

    # Create section resources
    {:ok, section} = Sections.create_section_resources(section, publication)
    Sections.rebuild_contained_pages(section)

    # Create students with different profiles
    # Student 1: Progress: 0% | Proficiency: "Not enough data"
    # Student 2: Progress: 11.11% | Proficiency: "Low"
    # Student 3: Progress: 22.22% | Proficiency: "Medium"
    # Student 4: Progress: 33.03% | Proficiency: "High"
    # Student 5: Progress: 100% | Proficiency: "High"
    # Student 6-8: Progress: 0% | Proficiency: "Not enough data" | Enrollment different from enrolled
    [student_1, student_2, student_3, student_4, student_5 | _rest] =
      students =
      ~w(One Two Three Four Five Six Seven Eight)
      |> Enum.with_index(1)
      |> Enum.map(fn {id, i} ->
        user_fixture(%{
          name: "Student #{1}",
          given_name: "Student",
          family_name: "#{id}",
          email: "student_#{i}@example.edu"
        })
      end)

    # Enroll students
    student_ctx = [ContextRoles.get_role(:context_learner)]

    student_ids = Enum.map(students, & &1.id)

    enrollment_statuses =
      List.duplicate(:enrolled, 5) ++ [:suspended, :pending_confirmation, :rejected]

    Enum.zip(student_ids, enrollment_statuses)
    |> Enum.each(fn {student_id, status} ->
      Sections.enroll(student_id, section.id, student_ctx, status)
    end)

    # Set up progress and attempts for each student
    section_resources = Sections.get_section_resources(section.id)
    page_resource = Enum.find(section_resources, &(&1.children == []))

    # Student 1: No progress equals to 0%
    page_resource.resource_id
    |> Core.track_access(section.id, student_1.id)

    # Student 2: 11.11% progress
    page_resource.resource_id
    |> Core.track_access(section.id, student_2.id)
    |> Core.update_resource_access(%{progress: 0.11111})

    # Student 3: 22.22% progress
    page_resource.resource_id
    |> Core.track_access(section.id, student_3.id)
    |> Core.update_resource_access(%{progress: 0.22222})

    # Student 4: 33.03% progress
    page_resource.resource_id
    |> Core.track_access(section.id, student_4.id)
    |> Core.update_resource_access(%{progress: 0.33030})

    # Student 5: 100% progress
    page_resource.resource_id
    |> Core.track_access(section.id, student_5.id)
    |> Core.update_resource_access(%{progress: 1.00000})

    # Create summary records for analytics
    page_type_id = Oli.Resources.ResourceType.id_for_page()

    # Student 1: "Not enough data" when "num_first_attempts < 3"
    insert(:resource_summary, %{
      section_id: section.id,
      user_id: student_1.id,
      resource_id: page_resource.resource_id,
      resource_type_id: page_type_id,
      num_first_attempts: 2
    })

    # Student 2: "Low" proficiency when (2+0.2*(10-2))/10 = 0.36 < 0.4
    insert(:resource_summary, %{
      section_id: section.id,
      user_id: student_2.id,
      resource_id: page_resource.resource_id,
      resource_type_id: page_type_id,
      num_first_attempts: 10,
      num_first_attempts_correct: 2
    })

    # Student 3: "Medium" proficiency when (7+0.2*(10-7))/10 = 0.76 < 0.8
    insert(:resource_summary, %{
      section_id: section.id,
      user_id: student_3.id,
      resource_id: page_resource.resource_id,
      resource_type_id: page_type_id,
      num_first_attempts: 10,
      num_first_attempts_correct: 7
    })

    # Student 4: "High" proficiency
    insert(:resource_summary, %{
      section_id: section.id,
      user_id: student_4.id,
      resource_id: page_resource.resource_id,
      resource_type_id: page_type_id,
      num_first_attempts: 10,
      num_first_attempts_correct: 9
    })

    # Student 5: High proficiency
    insert(:resource_summary, %{
      section_id: section.id,
      user_id: student_5.id,
      resource_id: page_resource.resource_id,
      resource_type_id: page_type_id,
      num_first_attempts: 10,
      num_first_attempts_correct: 10
    })

    # Create an instructor
    instructor =
      user_fixture(%{
        given_name: "Euler",
        family_name: "Leonard",
        name: "Leo Eul",
        can_create_sections: true
      })

    instructor_ctx = [ContextRoles.get_role(:context_instructor)]
    Sections.enroll(instructor.id, section.id, instructor_ctx)

    %{
      instructor: instructor,
      section: section,
      unit_1_revision: unit_1_revision,
      student1: student_1,
      student2: student_2
    }
  end

  defp direct_delivery_section(attrs \\ %{}) do
    insert(
      :section,
      Map.merge(
        %{
          open_and_free: true,
          lti_1p3_deployment: nil,
          lti_1p3_deployment_id: nil
        },
        attrs
      )
    )
  end
end
