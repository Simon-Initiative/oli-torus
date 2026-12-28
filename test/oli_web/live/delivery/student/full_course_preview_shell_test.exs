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
    student = insert(:user, independent_learner: true)
    Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

    %{conn: log_in_user(conn, student), section: section, page: page, student: student}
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

    test "an instructor-role enrollment still gets the student-only shell", %{
      conn: conn,
      section: section
    } do
      instructor = insert(:user)
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      html =
        conn
        |> log_in_user(instructor)
        |> get(~p"/sections/#{section.slug}/learn")
        |> html_response(200)

      assert html =~ ~s(id="full-course-preview-banner")
      refute html =~ ~s(id="instructor-preview-header")
      refute html =~ ~s(id="preview-view-selector")

      instructor_conn =
        conn
        |> recycle()
        |> log_in_user(instructor)
        |> get(~p"/sections/#{section.slug}/instructor/learn")

      assert redirected_to(instructor_conn) == ~p"/sections/#{section.slug}/learn"
    end

    test "Instructor View redirects admins to student delivery", %{
      section: section,
      page: page,
      student: student
    } do
      admin = author_fixture(%{system_role_id: Oli.Accounts.SystemRole.role_id().system_admin})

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

  defp assert_student_only_shell(html, path) do
    assert html =~ ~s(id="full-course-preview-banner"), path
    assert html =~ ~s(id="full-course-preview-exit"), path
    assert html =~ ~s(onclick="window.close\(\)"), path
    refute html =~ ~s(id="template-preview-banner"), path
    refute html =~ ~s(id="instructor-preview-header"), path
  end
end
