defmodule OliWeb.Delivery.Student.FullCoursePreviewShellTest do
  use OliWeb.ConnCase, async: true
  use Oban.Testing, repo: Oli.Repo

  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.{ProjectPreview, Sections}
  alias Oli.Repo
  alias Oli.Seeder

  setup %{conn: conn} do
    %{project: project, author: author, revision1: page} = Seeder.base_project_with_resource2()
    {:ok, _publication} = Oli.TestHelpers.publish_project_fixture(project, "publish", author.id)
    ProjectPreview.request(project)
    Oban.drain_queue(queue: :updates, with_safety: true, with_scheduled: true)
    %{slug: slug} = ProjectPreview.current_section(project.id)

    section = Sections.get_section_by_slug(slug)
    %{conn: log_in_author(conn, author), section: section, page: page}
  end

  describe "shell" do
    test "every student page shows the banner and no instructor controls", %{
      conn: conn,
      section: section,
      page: page
    } do
      for path <- [
            ~p"/sections/#{section.slug}",
            ~p"/sections/#{section.slug}/learn",
            ~p"/sections/#{section.slug}/student_schedule",
            ~p"/sections/#{section.slug}/assignments"
          ] do
        html = conn |> get(path) |> html_response(200)

        assert_student_only_shell(html, path)
      end

      # The lesson layout renders its chrome once the page scripts have loaded.
      {:ok, view, _html} = live(conn, ~p"/sections/#{section.slug}/lesson/#{page.slug}")
      html = render_hook(view, "survey_scripts_loaded", %{"loaded" => true})
      assert_student_only_shell(html, "lesson")
    end

    test "an admin's instructor-role preview user still gets the student-only shell", %{
      section: section
    } do
      conn = log_in_author(build_conn(), admin())

      html = conn |> get(~p"/sections/#{section.slug}/learn") |> html_response(200)
      assert_student_only_shell(html, "learn")
      refute html =~ ~s(id="preview-view-selector")

      redirected = get(conn, ~p"/sections/#{section.slug}/instructor/learn")
      assert URI.parse(redirected_to(redirected)).path == ~p"/sections/#{section.slug}/learn"
    end

    test "Instructor View redirects admins to student delivery", %{
      section: section,
      page: page
    } do
      admin = admin()
      student = insert(:user)

      for {path, delivery_path} <- [
            {~p"/sections/#{section.slug}/instructor/learn", ~p"/sections/#{section.slug}/learn"},
            {~p"/sections/#{section.slug}/instructor/lesson/#{page.slug}",
             ~p"/sections/#{section.slug}/lesson/#{page.slug}"},
            {~p"/sections/#{section.slug}/preview/learn", ~p"/sections/#{section.slug}/learn"}
          ] do
        conn = build_conn() |> log_in_user(student) |> log_in_author(admin) |> get(path)

        # The redirect may also carry the admin's preview context in its query.
        assert URI.parse(redirected_to(conn)).path == delivery_path, path
      end

      # LiveView navigation into the section skips the HTTP plug, so the mount hook also redirects.
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          section: section,
          current_user: student,
          current_author: admin
        }
      }

      assert {:halt, %{redirected: {:redirect, %{to: to}}}} =
               OliWeb.LiveSessionPlugs.AuthorizeSectionPreview.on_mount(
                 :default,
                 %{"section_slug" => section.slug},
                 %{},
                 socket
               )

      assert to == ~p"/sections/#{section.slug}"
    end
  end

  describe "management features" do
    test "exports, bulk enrollment and scheduling are closed, also for admins", %{
      section: section
    } do
      conn = log_in_author(build_conn(), admin())
      # Exports and enrollment need the context on POST requests.
      token = get(conn, ~p"/sections/#{section.slug}/learn").assigns.preview_token
      with_token = &put_req_header(&1, "x-torus-preview-context", token)

      assert conn |> get(~p"/sections/#{section.slug}/grades/export") |> response(403)

      assert conn
             |> with_token.()
             |> post(~p"/sections/#{section.slug}/enrollments/export")
             |> response(403)

      assert conn
             |> with_token.()
             |> post(~p"/sections/#{section.slug}/enrollments", %{})
             |> response(403)

      assert conn
             |> with_token.()
             |> get(~p"/api/v1/scheduling/#{section.slug}")
             |> response(401)

      # The authoring model of an activity, with its answers.
      assert conn
             |> with_token.()
             |> get(~p"/api/v1/storage/course/#{section.slug}/resource/1?mode=preview")
             |> response(403)
    end
  end

  describe "learner flows that do not apply" do
    test "the course opens without the onboarding redirect, and has no survey or payment to require",
         %{
           conn: conn,
           section: section
         } do
      refute section.required_survey_resource_id
      refute section.requires_payment

      conn = get(conn, ~p"/sections/#{section.slug}")
      assert html_response(conn, 200) =~ ~s(id="full-course-preview-banner")
    end

    test "the course opens without the research consent form", %{conn: conn, section: section} do
      institution = insert(:institution, research_consent: :oli_form)
      section |> Ecto.Changeset.change(institution_id: institution.id) |> Repo.update!()

      conn = get(conn, ~p"/sections/#{section.slug}/learn")
      assert html_response(conn, 200) =~ ~s(id="full-course-preview-banner")
    end
  end

  describe "ordinary sections" do
    test "keep the onboarding redirect and show no Full Course Preview banner", %{conn: conn} do
      section = insert(:section, type: :enrollable, open_and_free: true)
      student = insert(:user)
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      conn = conn |> log_in_user(student) |> get(~p"/sections/#{section.slug}")

      assert redirected_to(conn) == ~p"/sections/#{section.slug}/welcome"

      conn =
        conn |> recycle() |> log_in_user(student) |> get(~p"/sections/#{section.slug}/welcome")

      refute html_response(conn, 200) =~ "full-course-preview-banner"
    end
  end

  defp admin,
    do: author_fixture(%{system_role_id: Oli.Accounts.SystemRole.role_id().system_admin})

  defp assert_student_only_shell(html, path) do
    assert html =~ ~s(id="full-course-preview-banner"), path
    assert html =~ ~s(id="full-course-preview-exit"), path
    assert html =~ ~s(onclick="window.close\(\)"), path
    refute html =~ ~s(id="template-preview-banner"), path
    refute html =~ ~s(id="instructor-preview-header"), path
  end
end
