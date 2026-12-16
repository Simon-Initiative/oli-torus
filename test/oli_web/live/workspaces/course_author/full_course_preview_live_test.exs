# This module must stay synchronous (the default for ConnCase): the temporary check failure
# test renames `oban_jobs` inside its sandbox transaction.
defmodule OliWeb.Workspaces.CourseAuthor.FullCoursePreviewLiveTest do
  use OliWeb.ConnCase
  use Oban.Testing, repo: Oli.Repo

  import Ecto.Query, warn: false
  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Oli.Accounts.{Author, SystemRole}
  alias Oli.Delivery.ProjectPreview
  alias Oli.Delivery.ProjectPreview.Worker
  alias Oli.Delivery.Sections
  alias Oli.Publishing
  alias Oli.Repo
  alias Oli.Seeder
  alias OliWeb.Workspaces.CourseAuthor.FullCoursePreviewLive

  @updating_text "Preview is updating. You will be taken to the course when it is ready."

  setup %{conn: conn} do
    %{project: project, author: author} = Seeder.base_project_with_resource2()
    %{conn: log_in_author(conn, author), project: project, author: author}
  end

  defp launch_path(project), do: ~p"/workspaces/course_author/#{project.slug}/full_course_preview"
  defp learn_path(slug), do: ~p"/sections/#{slug}/learn"

  describe "authorization" do
    test "redirects an author who is not a member of the project", %{conn: conn, project: project} do
      conn = log_in_author(conn, insert(:author))

      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} =
               live(conn, launch_path(project))

      refute_enqueued(worker: Worker)
    end

    test "stops and redirects when access is revoked while waiting", %{
      conn: conn,
      project: project,
      author: author
    } do
      publish(project, author)
      {:ok, view, _html} = live(conn, launch_path(project))
      assert render_async(view) =~ @updating_text

      from(ap in "authors_projects",
        where: ap.author_id == ^author.id and ap.project_id == ^project.id
      )
      |> Repo.delete_all()

      flash = assert_redirect(view, "/workspaces/course_author", 1_000)
      assert flash["error"] == "You don't have access to that project"
    end

    test "stops when an admin who is not a member loses the admin role while waiting", %{
      conn: conn,
      project: project,
      author: author
    } do
      publish(project, author)
      admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)

      {:ok, view, _html} = live(log_in_author(conn, admin), launch_path(project))
      assert render_async(view) =~ @updating_text

      from(a in Author, where: a.id == ^admin.id)
      |> Repo.update_all(set: [system_role_id: SystemRole.role_id().author])

      assert_redirect(view, "/workspaces/course_author", 1_000)
    end
  end

  describe "never-published project" do
    test "explains that publishing is required, then follows a publish made elsewhere", %{
      conn: conn,
      project: project,
      author: author
    } do
      {:ok, view, _html} = live(conn, launch_path(project))
      html = render_async(view)

      assert html =~ "This project has not been published yet."

      assert has_element?(
               view,
               "a#go-to-publish[href='/workspaces/course_author/#{project.slug}/publish']"
             )

      refute_enqueued(worker: Worker)

      publish(project, author)
      assert eventually(fn -> render(view) =~ @updating_text end)
      finish_launch(view, project)
    end
  end

  describe "ready preview" do
    test "enters Learn immediately", %{conn: conn, project: project, author: author} do
      publish(project, author)
      {:ok, {:created, section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)
      drain_preview_jobs()

      {:ok, view, _html} = live(conn, launch_path(project))

      assert_redirect(view, learn_path(section.slug), 1_000)
      refute_enqueued(worker: Worker)
    end
  end

  describe "updating preview" do
    test "waits, then enters Learn in the same view once the creation completes", %{
      conn: conn,
      project: project,
      author: author
    } do
      publish(project, author)

      {:ok, view, _html} = live(conn, launch_path(project))
      assert render_async(view) =~ @updating_text

      drain_preview_jobs()

      %{slug: slug} = ProjectPreview.current_section(project.id)
      assert_redirect(view, learn_path(slug), 1_000)
    end

    test "rechecks without enqueuing more work or repeating the announcement", %{
      conn: conn,
      project: project,
      author: author
    } do
      publish(project, author)

      {:ok, view, _html} = live(conn, launch_path(project))
      assert render_async(view) =~ @updating_text
      status_region = view |> element("#preview-status") |> render()
      assert status_region =~ ~s(role="status")
      assert status_region =~ ~s(aria-live="polite")

      # Let several status checks run.
      Process.sleep(150)

      assert view |> element("#preview-status") |> render() == status_region
      assert [_one] = all_enqueued(worker: Worker, args: %{"mode" => "ensure"})

      finish_launch(view, project)
    end

    test "waits for a publish made while the view is open", %{
      conn: conn,
      project: project,
      author: author
    } do
      publish(project, author)

      {:ok, view, _html} = live(conn, launch_path(project))
      assert render_async(view) =~ @updating_text

      # Creates the section from the first publication, then publishes again.
      {:ok, {:created, section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)
      second = publish(project, author)
      Process.sleep(100)
      assert render(view) =~ @updating_text

      drain_preview_jobs()
      assert_redirect(view, learn_path(section.slug), 1_000)

      assert Sections.get_current_publication(section.id, project.id).id == second.id
    end

    test "a remount after the preview became ready enters Learn", %{
      conn: conn,
      project: project,
      author: author
    } do
      publish(project, author)

      {:ok, view, _html} = live(conn, launch_path(project))
      assert render_async(view) =~ @updating_text

      drain_preview_jobs()
      %{slug: slug} = ProjectPreview.current_section(project.id)
      assert_redirect(view, learn_path(slug), 1_000)

      {:ok, remounted, _html} = live(conn, launch_path(project))
      assert_redirect(remounted, learn_path(slug), 1_000)
    end
  end

  describe "failed preview" do
    test "shows that the creation failed, then follows a recovery started elsewhere", %{
      conn: conn,
      project: project,
      author: author
    } do
      publish(project, author)

      {:ok, view, _html} = live(conn, launch_path(project))
      assert render_async(view) =~ @updating_text

      from(j in Oban.Job, where: j.worker == ^inspect(Worker))
      |> Repo.update_all(set: [state: "discarded"])

      assert eventually(fn -> render(view) =~ "The preview couldn&#39;t be created." end)

      assert has_element?(
               view,
               "a#exit-preview[onclick='window.close()'][href='/workspaces/course_author/#{project.slug}/overview']",
               "Exit Preview"
             )

      refute render(view) =~ @updating_text

      # The same request a reset or a new launch makes.
      assert ProjectPreview.request(project) == {:updating, nil}
      finish_launch(view, project)
    end

    test "shows that the update failed, then follows a publish made elsewhere", %{
      conn: conn,
      project: project,
      author: author
    } do
      publish(project, author)
      {:ok, {:created, section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)
      drain_preview_jobs()
      publish(project, author)
      # The sync job ran out of attempts and was pruned.
      delete_preview_jobs()

      {:ok, view, _html} = live(conn, launch_path(project))
      html = render_async(view)

      assert html =~ "The preview couldn&#39;t be updated to the latest publication."
      assert has_element?(view, "#exit-preview", "Exit Preview")
      refute_enqueued(worker: Worker)

      publish(project, author)
      assert eventually(fn -> render(view) =~ @updating_text end)

      drain_preview_jobs()
      assert_redirect(view, learn_path(section.slug), 1_000)
    end

    test "a reconnect checks the status, so a failed creation stays failed and nothing is enqueued",
         %{project: project, author: author} do
      # The test client always joins with `_mounts: 0`, so the rejoin decision is checked
      # directly and the check it selects is run against a failed creation.
      assert FullCoursePreviewLive.initial_check(%{"_mounts" => 0}) == :request
      assert FullCoursePreviewLive.initial_check(nil) == :request
      assert FullCoursePreviewLive.initial_check(%{"_mounts" => 1}) == :status

      publish(project, author)
      assert ProjectPreview.request(project) == {:updating, nil}

      from(j in Oban.Job, where: j.worker == ^inspect(Worker))
      |> Repo.update_all(set: [state: "discarded"])

      # What a rejoin runs: the failure stays visible and nothing new is enqueued.
      assert ProjectPreview.status(project.id) == {:failed, nil}
      refute_enqueued(worker: Worker)
    end

    test "a reopened launch requests the creation again", %{
      conn: conn,
      project: project,
      author: author
    } do
      publish(project, author)
      {:ok, {:created, section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)
      {:ok, _} = Sections.soft_delete_section(section)
      delete_preview_jobs()

      {:ok, view, _html} = live(conn, launch_path(project))
      assert render_async(view) =~ @updating_text
      assert [_one] = all_enqueued(worker: Worker, args: %{"mode" => "ensure"})

      finish_launch(view, project)
    end
  end

  describe "temporary check failure" do
    @tag capture_log: true
    test "shows feedback and retries without settling on a result", %{
      conn: conn,
      project: project,
      author: author
    } do
      publish(project, author)

      {:ok, view, _html} = live(conn, launch_path(project))
      assert render_async(view) =~ @updating_text
      status_region = view |> element("#preview-status") |> render()

      # Status checks fail while the jobs table is unavailable.
      Repo.query!("ALTER TABLE oban_jobs RENAME TO oban_jobs_unavailable")
      assert eventually(fn -> has_element?(view, "#preview-check-failed") end)
      assert view |> element("#preview-status") |> render() == status_region

      Repo.query!("ALTER TABLE oban_jobs_unavailable RENAME TO oban_jobs")
      assert eventually(fn -> not has_element?(view, "#preview-check-failed") end)
      assert render(view) =~ @updating_text

      finish_launch(view, project)
    end
  end

  defp publish(project, author) do
    {:ok, publication} = Publishing.publish_project(project, "publish", author.id)
    publication
  end

  # Completes the pending creation so the view redirects and stops checking before the
  # test (and its database ownership) ends.
  defp finish_launch(view, project) do
    drain_preview_jobs()
    %{slug: slug} = ProjectPreview.current_section(project.id)
    assert_redirect(view, learn_path(slug), 1_000)
  end

  defp drain_preview_jobs do
    Oban.drain_queue(queue: :updates, with_safety: true, with_scheduled: true)
  end

  defp delete_preview_jobs do
    from(j in Oban.Job, where: j.worker == ^inspect(Worker)) |> Repo.delete_all()
  end

  defp eventually(fun, attempts \\ 50) do
    cond do
      fun.() -> true
      attempts == 0 -> false
      true -> Process.sleep(20) && eventually(fun, attempts - 1)
    end
  end
end
