# This module must stay synchronous (the default for ConnCase): the temporary check failure
# test renames `oban_jobs` inside its sandbox transaction.
defmodule OliWeb.Workspaces.CourseAuthor.FullCoursePreviewLiveTest do
  use OliWeb.ConnCase
  use Oban.Testing, repo: Oli.Repo

  import Ecto.Query, warn: false
  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.{Author, SystemRole}
  alias Oli.Accounts.PreviewUsers
  alias Oli.Delivery.ProjectPreview
  alias Oli.Delivery.ProjectPreview.Worker
  alias Oli.Delivery.Sections
  alias Oli.Repo
  alias Oli.Seeder
  alias OliWeb.PreviewContext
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

      assert_enters_learn(view, section.slug)
      refute_enqueued(worker: Worker)
    end
  end

  describe "preview user" do
    setup %{project: project, author: author} do
      publish(project, author)
      {:ok, {:created, section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)
      drain_preview_jobs()
      %{section: section}
    end

    test "enters as the author's preview user with a learner enrollment, and an admin with an instructor one",
         %{conn: conn, project: project, author: author, section: section} do
      admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)

      for {launcher, role} <- [{author, :context_learner}, {admin, :context_instructor}] do
        {:ok, view, _html} = live(log_in_author(conn, launcher), launch_path(project))
        claims = assert_enters_learn(view, section.slug)

        {:ok, preview_user} = PreviewUsers.resolve_preview_user(launcher)
        assert claims.author_id == launcher.id
        assert claims.preview_user_id == preview_user.id

        assert [%{id: role_id}] =
                 Sections.get_enrollment(section.slug, preview_user.id)
                 |> Repo.preload(:context_roles)
                 |> Map.fetch!(:context_roles)

        assert role_id == ContextRoles.get_role(role).id
      end
    end

    test "a later launch after resetting the preview user uses the replacement", %{
      conn: conn,
      project: project,
      author: author,
      section: section
    } do
      {:ok, view, _html} = live(conn, launch_path(project))
      %{preview_user_id: first_id} = assert_enters_learn(view, section.slug)

      {:ok, replacement} =
        Oli.Accounts.Audited.reset_preview_user(
          Oli.Auditing.Context.for_actor(author, source: :ui),
          author
        )

      {:ok, view, _html} = live(conn, launch_path(project))
      %{preview_user_id: second_id} = assert_enters_learn(view, section.slug)

      assert second_id == replacement.id
      refute second_id == first_id
    end

    @tag capture_log: true
    test "a preview user that cannot be provisioned keeps the author waiting, then recovers", %{
      conn: conn,
      project: project,
      section: section
    } do
      # Makes the enrollment insert fail without breaking the readiness check.
      Repo.query!(
        "ALTER TABLE enrollments ADD CONSTRAINT refuse_all CHECK (section_id <> #{section.id}) NOT VALID"
      )

      {:ok, view, _html} = live(conn, launch_path(project))
      assert eventually(fn -> has_element?(view, "#preview-check-failed") end)

      Repo.query!("ALTER TABLE enrollments DROP CONSTRAINT refuse_all")
      assert_enters_learn(view, section.slug)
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
      assert_enters_learn(view, slug)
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
      assert_enters_learn(view, section.slug)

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
      assert_enters_learn(view, slug)

      {:ok, remounted, _html} = live(conn, launch_path(project))
      assert_enters_learn(remounted, slug)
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

      assert has_element?(view, "button#exit-preview[onclick='window.close()']", "Exit Preview")

      refute render(view) =~ @updating_text

      assert has_element?(view, "#preview-reset-warning[hidden]")
      view |> element("#reset-preview", "Reset Preview") |> render_click()
      assert render_async(view) =~ @updating_text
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
      assert has_element?(view, "button#exit-preview", "Exit Preview")
      refute_enqueued(worker: Worker)

      publish(project, author)
      assert eventually(fn -> render(view) =~ @updating_text end)

      drain_preview_jobs()
      assert_enters_learn(view, section.slug)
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

      {:ok, _} =
        Oli.Delivery.Sections.Audited.delete_section(Oli.TestHelpers.audit_context(), section)

      delete_preview_jobs()

      {:ok, view, _html} = live(conn, launch_path(project))
      assert render_async(view) =~ @updating_text
      assert [_one] = all_enqueued(worker: Worker, args: %{"mode" => "ensure"})

      finish_launch(view, project)
    end
  end

  describe "Reset Preview" do
    setup %{project: project, author: author} do
      publish(project, author)
      {:ok, {:created, section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)
      publish(project, author)
      delete_preview_jobs()
      %{section: section}
    end

    test "starts with one click and deduplicates requests from an author and an admin", %{
      conn: conn,
      project: project,
      section: section
    } do
      admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      {:ok, author_view, _html} = live(conn, launch_path(project))
      {:ok, admin_view, _html} = live(log_in_author(conn, admin), launch_path(project))
      render_async(author_view)
      render_async(admin_view)

      assert has_element?(author_view, "#preview-reset-warning", "everyone using this project")

      assert has_element?(
               admin_view,
               "button#reset-preview[aria-describedby='preview-reset-warning']",
               "Reset Preview"
             )

      render_click(admin_view, "reset_preview", %{"target" => "-1", "project_id" => -1})
      refute_enqueued(worker: Worker, args: %{"mode" => "reset"})

      render_click(admin_view, "reset_preview", %{"target" => to_string(section.id)})
      render_click(author_view, "reset_preview", %{"target" => to_string(section.id)})
      assert render_async(admin_view) =~ @updating_text
      assert render_async(author_view) =~ @updating_text
      assert has_element?(admin_view, "#reset-preview[aria-busy='true'][disabled]")

      assert [%{args: %{"section_id" => id}}] =
               all_enqueued(worker: Worker, args: %{"mode" => "reset"})

      assert id == section.id

      drain_preview_jobs()
      %{slug: slug} = ProjectPreview.current_section(project.id)
      refute slug == section.slug
      assert_enters_learn(admin_view, slug)
      assert_enters_learn(author_view, slug)
    end

    test "checks revoked access at submission", %{
      conn: conn,
      project: project,
      author: author,
      section: section
    } do
      {:ok, view, _html} = live(conn, launch_path(project))
      render_async(view)
      assert has_element?(view, "#reset-preview")

      from(ap in "authors_projects",
        where: ap.author_id == ^author.id and ap.project_id == ^project.id
      )
      |> Repo.delete_all()

      render_click(view, "reset_preview", %{"target" => to_string(section.id)})
      assert_redirect(view, "/workspaces/course_author", 1_000)
      refute_enqueued(worker: Worker, args: %{"mode" => "reset"})
    end

    test "follows the latest readiness when Publish makes the displayed failure stale", %{
      conn: conn,
      project: project,
      author: author,
      section: section
    } do
      {:ok, view, _html} = live(conn, launch_path(project))
      render_async(view)
      assert has_element?(view, "#reset-preview")
      publish(project, author)

      render_click(view, "reset_preview", %{"target" => to_string(section.id)})
      assert render_async(view) =~ @updating_text
      refute_enqueued(worker: Worker, args: %{"mode" => "reset"})
      drain_preview_jobs()
      assert_enters_learn(view, section.slug)
    end

    @tag capture_log: true
    test "shows recoverable feedback when the reset request cannot be queued", %{
      conn: conn,
      project: project
    } do
      {:ok, view, _html} = live(conn, launch_path(project))
      render_async(view)
      assert has_element?(view, "#reset-preview")

      Repo.query!("ALTER TABLE oban_jobs RENAME TO oban_jobs_unavailable")
      view |> element("#reset-preview") |> render_click()
      assert render_async(view) =~ "Try Reset Preview again."
      assert has_element?(view, "#reset-preview:not([disabled])")

      Repo.query!("ALTER TABLE oban_jobs_unavailable RENAME TO oban_jobs")
      view |> element("#reset-preview") |> render_click()
      assert render_async(view) =~ @updating_text
      finish_launch(view, project)
    end

    test "blocks retired HTTP and LiveView requests, including admin auto-enrollment", %{
      conn: conn,
      project: project,
      section: section
    } do
      {:ok, open_preview, _html} = live(conn, learn_path(section.slug))

      assert {:updating, _} = ProjectPreview.request_reset(project.id, section.id)
      assert %{success: 1} = drain_preview_jobs()
      render_click(open_preview, "clear_search", %{})

      assert %{"error" => "Reopen the preview from the project to continue."} =
               assert_redirect(open_preview, "/workspaces/student")

      author_html = conn |> get(learn_path(section.slug)) |> html_response(404)
      assert author_html =~ "Reopen the preview from the project"
      refute author_html =~ ~s(data-layout-id="authoring")

      admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      assert conn |> log_in_author(admin) |> get(learn_path(section.slug)) |> response(404)

      path = ~p"/api/v1/state/course/#{section.slug}/activity_attempt/stale"

      assert build_conn()
             |> log_in_author(admin)
             |> put_req_header("accept", "application/json")
             |> patch(path, %{"partInputs" => []})
             |> response(404)

      replacement = ProjectPreview.current_section(project.id)
      assert {:ok, _view, _html} = live(conn, learn_path(replacement.slug))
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
    {:ok, publication} = Oli.TestHelpers.publish_project_fixture(project, "publish", author.id)
    publication
  end

  # The launch hands Learn a signed preview context, which is returned.
  defp assert_enters_learn(view, slug) do
    {to, _flash} = assert_redirect(view, 1_000)
    %URI{path: path, query: query} = URI.parse(to)

    assert path == learn_path(slug)
    assert %{"preview_ctx" => token} = URI.decode_query(query)
    assert {:ok, claims} = PreviewContext.verify(token)
    assert claims.section_id == Sections.get_section_by_slug(slug).id

    claims
  end

  # Completes the pending creation so the view redirects and stops checking before the
  # test (and its database ownership) ends.
  defp finish_launch(view, project) do
    drain_preview_jobs()
    %{slug: slug} = ProjectPreview.current_section(project.id)
    assert_enters_learn(view, slug)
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
