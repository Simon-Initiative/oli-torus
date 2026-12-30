defmodule OliWeb.Delivery.Student.FullCoursePreviewIdentityTest do
  @moduledoc """
  End-to-end identity checks of the Full Course Preview over real preview sections: every
  request goes through the router with the author's and, optionally, a real learner's login in
  the same browser session.
  """
  use OliWeb.ConnCase
  use Oban.Testing, repo: Oli.Repo

  import Ecto.Query, warn: false
  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.{PreviewUsers, SystemRole}
  alias Oli.Delivery.Attempts.Core
  alias Oli.Delivery.Attempts.PageLifecycle
  alias Oli.Delivery.Attempts.PageLifecycle.VisitContext
  alias Oli.Delivery.Attempts.Core.{ActivityAttempt, ResourceAccess, ResourceAttempt}
  alias Oli.Delivery.{ProjectPreview, Sections}
  alias Oli.Repo
  alias Oli.Seeder
  alias OliWeb.PreviewContext

  @correct "yes"

  setup do
    author = insert(:author)
    {:ok, Map.put(published_preview(author), :author, author)}
  end

  for learner? <- [false, true] do
    describe "launch to a page (real learner logged in: #{learner?})" do
      @describetag learner?: learner?

      test "attempts, score and progress belong only to the author's preview user", %{
        author: author,
        project: project,
        section: section,
        page: page,
        learner?: learner?
      } do
        learner = insert(:user)
        Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])
        conn = browser(author, learner? && learner)

        learn_path = launch(conn, project)
        {:ok, learn, _html} = live(conn, learn_path)
        assert_preview_user(learn, author, section)

        token = token_in(learn_path)

        {:ok, prologue, _html} =
          live(
            conn,
            PreviewContext.with_token(~p"/sections/#{section.slug}/prologue/#{page.slug}", token)
          )

        assert_preview_user(prologue, author, section)

        # `PageLifecycle.start/6` sets the isolation level, which the test sandbox refuses, so the
        # graded attempt is started one level below for the user the page request resolved.
        start_graded_attempt(assigns(prologue).current_user, section, page)

        preview_user = preview_user(author)

        assert %ResourceAttempt{lifecycle_state: :active} =
                 attempt =
                 Core.get_latest_resource_attempt(page.resource_id, section.slug, preview_user.id)

        {:ok, lesson, _html} =
          live(
            conn,
            PreviewContext.with_token(~p"/sections/#{section.slug}/lesson/#{page.slug}", token)
          )

        assert_preview_user(lesson, author, section)

        activity_attempt =
          Repo.get_by!(ActivityAttempt, resource_attempt_id: attempt.id)
          |> Repo.preload(:part_attempts)

        [part_attempt] = activity_attempt.part_attempts

        assert %{"type" => "success"} =
                 conn
                 |> put_req_header("x-torus-preview-context", token)
                 |> patch(
                   ~p"/api/v1/state/course/#{section.slug}/activity_attempt/#{activity_attempt.attempt_guid}",
                   %{
                     "partInputs" => [
                       %{
                         "attemptGuid" => part_attempt.attempt_guid,
                         "response" => %{"input" => @correct}
                       }
                     ]
                   }
                 )
                 |> json_response(200)

        assert %{"commandResult" => "success", "redirectTo" => redirect_to} =
                 conn
                 |> put_req_header("x-torus-preview-context", token)
                 |> post(~p"/api/v1/page_lifecycle", %{
                   "action" => "finalize",
                   "section_slug" => section.slug,
                   "revision_slug" => page.slug,
                   "attempt_guid" => attempt.attempt_guid
                 })
                 |> json_response(200)

        assert redirect_to =~ "preview_ctx=#{token}"

        access =
          Repo.get_by!(ResourceAccess,
            user_id: preview_user.id,
            section_id: section.id,
            resource_id: page.resource_id
          )

        assert access.score == access.out_of
        assert access.score > 0
        assert access.progress == 1.0
        assert only_users_with_progress(section) == [preview_user.id]
      end

      test "a practice page visit and its evaluated answer belong only to the preview user", %{
        author: author,
        project: project,
        section: section,
        practice_page: page,
        learner?: learner?
      } do
        learner = insert(:user)
        Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])
        conn = browser(author, learner? && learner)
        token = conn |> launch(project) |> token_in()

        {:ok, lesson, _html} =
          live(
            conn,
            PreviewContext.with_token(~p"/sections/#{section.slug}/lesson/#{page.slug}", token)
          )

        assert_preview_user(lesson, author, section)
        preview_user = preview_user(author)

        attempt =
          Core.get_latest_resource_attempt(page.resource_id, section.slug, preview_user.id)

        activity_attempt =
          Repo.get_by!(ActivityAttempt, resource_attempt_id: attempt.id)
          |> Repo.preload(:part_attempts)

        [part_attempt] = activity_attempt.part_attempts

        submit = fn conn ->
          put(
            conn,
            ~p"/api/v1/state/course/#{section.slug}/activity_attempt/#{activity_attempt.attempt_guid}",
            %{
              "partInputs" => [
                %{
                  "attemptGuid" => part_attempt.attempt_guid,
                  "response" => %{"input" => @correct}
                }
              ]
            }
          )
        end

        # Without the tab's context the browser's learner cannot submit it.
        assert conn |> submit.() |> response(403)
        assert Repo.reload!(activity_attempt).lifecycle_state == :active

        assert %{"type" => "success"} =
                 conn
                 |> put_req_header("x-torus-preview-context", token)
                 |> submit.()
                 |> json_response(200)

        assert %{lifecycle_state: :evaluated, score: 1.0} = Repo.reload!(activity_attempt)
        assert only_users_with_progress(section) == [preview_user.id]
      end
    end
  end

  describe "tabs of one browser" do
    test "two project previews, a course and an admin preview of it keep their own user and section" do
      admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      %{project: project_a, section: preview_a} = published_preview(admin)
      %{project: project_b, section: preview_b} = published_preview(admin)

      %{section: course} = published_course(admin)
      learner = insert(:user)
      Sections.enroll(learner.id, course.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(course, learner)

      conn = browser(admin, learner)
      path_a = launch(conn, project_a)
      path_b = launch(conn, project_b)
      course_path = ~p"/sections/#{course.slug}/learn"

      {:ok, course_context} = Oli.Delivery.PreviewContext.establish(admin, course)

      course_preview_path =
        PreviewContext.with_token(course_path, PreviewContext.sign(course_context))

      {:ok, tab_a, _html} = live(conn, path_a)
      {:ok, tab_b, _html} = live(conn, path_b)
      {:ok, course_tab, _html} = live(conn, course_path)
      {:ok, course_preview_tab, _html} = live(conn, course_preview_path)

      check = fn tab_a, tab_b, course_tab, course_preview_tab ->
        assert_preview_user(tab_a, admin, preview_a)
        assert_preview_user(tab_b, admin, preview_b)
        assert_preview_user(course_preview_tab, admin, course)

        assert %{current_user: %{id: id}, preview_context: nil} = assigns(course_tab)
        assert id == learner.id
      end

      check.(tab_a, tab_b, course_tab, course_preview_tab)

      # Interacting in one tab does not affect the others, and a reload keeps each context.
      for tab <- [tab_a, tab_b, course_tab, course_preview_tab],
          do: render_click(tab, "clear_search", %{})

      check.(tab_a, tab_b, course_tab, course_preview_tab)

      [tab_a, tab_b, course_tab, course_preview_tab] =
        for path <- [path_a, path_b, course_path, course_preview_path] do
          {:ok, tab, _html} = live(conn, path)
          tab
        end

      check.(tab_a, tab_b, course_tab, course_preview_tab)
    end

    test "a reconnect without the token in the URL keeps the context", %{
      author: author,
      project: project,
      section: section
    } do
      conn = browser(author, insert(:user))
      token = conn |> launch(project) |> token_in()

      {:ok, view, _html} =
        conn
        |> put_connect_params(%{"preview_ctx" => token})
        |> live(~p"/sections/#{section.slug}/learn")

      assert_preview_user(view, author, section)
      assert assigns(view).preview_token == token
    end

    test "the browser's logins are not changed", %{author: author, project: project} do
      learner = insert(:user)
      conn = browser(author, learner)
      before = Plug.Conn.get_session(conn)

      after_preview = conn |> get(launch(conn, project)) |> Plug.Conn.get_session()

      for key <- ["user_token", "author_token", "current_user_id"],
          do: assert(after_preview[key] == before[key])
    end
  end

  describe "people without a valid context" do
    @describetag capture_log: true

    test "a learner enrolled in the preview section is refused everywhere", %{
      section: section,
      page: page
    } do
      learner = insert(:user)
      Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])
      conn = log_in_user(build_conn(), learner)

      for path <- [
            ~p"/sections/#{section.slug}/learn",
            ~p"/sections/#{section.slug}/page/#{page.slug}",
            ~p"/sections/#{section.slug}/lesson/#{page.slug}",
            ~p"/sections/#{section.slug}/welcome"
          ] do
        assert conn |> get(path) |> html_response(403) =~ "Not authorized"
      end

      assert conn |> get(~p"/api/v1/state/course/#{section.slug}") |> response(403)
      assert only_users_with_progress(section) == []
    end

    test "API requests that name the section only by id need its own context too", %{
      author: author,
      project: project,
      section: section,
      page: graded_page,
      practice_page: page
    } do
      learner = insert(:user)
      Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])
      conn = browser(author, learner)
      token = conn |> launch(project) |> token_in()
      attempt = start_graded_attempt(preview_user(author), section, graded_page)
      %{project: other_project} = published_preview(author)
      other_token = conn |> launch(other_project) |> token_in()

      emit = fn conn, key ->
        conn
        |> post(~p"/api/v1/xapi/delivery", %{
          "event" => %{
            "category" => "video",
            "event_type" => "played",
            "video_url" => "https://example.com/video",
            "video_title" => "Video",
            "video_length" => 60,
            "video_play_time" => 0,
            "content_element_id" => "1"
          },
          "key" => key
        })
        |> json_response(200)
      end

      with_token = &put_req_header(conn, "x-torus-preview-context", &1)

      for key <- [
            %{"resource_id" => page.resource_id, "section_id" => section.id},
            %{"page_attempt_guid" => attempt.attempt_guid}
          ] do
        assert %{"result" => "failure"} = emit.(conn, key)
        assert %{"result" => "failure"} = emit.(with_token.(other_token), key)
        assert %{"result" => "success"} = emit.(with_token.(token), key)
      end

      assert conn
             |> get(~p"/api/v1/activity/report/#{section.id}/#{page.resource_id}")
             |> response(403)
    end

    test "nobody logged in, or an author outside the project, is refused", %{section: section} do
      outsider = insert(:author)

      for conn <- [build_conn(), browser(outsider, nil), browser(outsider, insert(:user))] do
        assert conn |> get(~p"/sections/#{section.slug}/learn") |> response(403)
      end

      assert PreviewUsers.current_preview_user(outsider.id) == nil
    end

    test "API requests need the section's own context, even with the author logged in", %{
      author: author,
      project: project,
      section: section
    } do
      %{project: other_project} = published_preview(author)
      conn = browser(author, insert(:user))
      token = conn |> launch(project) |> token_in()
      other_token = conn |> launch(other_project) |> token_in()

      state = fn conn -> get(conn, ~p"/api/v1/state/course/#{section.slug}") end
      with_token = &put_req_header(conn, "x-torus-preview-context", &1)

      assert conn |> state.() |> response(403)
      assert with_token.(other_token) |> state.() |> response(403)
      assert with_token.(token <> "x") |> state.() |> response(403)
      assert with_token.(token) |> state.() |> json_response(200)
    end

    test "removing the author from the project closes an open preview", %{
      author: author,
      project: project,
      section: section
    } do
      conn = browser(author, insert(:user))
      learn_path = launch(conn, project)
      token = token_in(learn_path)
      assert conn |> get(learn_path) |> html_response(200)

      Repo.delete_all(from(ap in "authors_projects", where: ap.author_id == ^author.id))

      assert conn |> get(learn_path) |> response(403)

      for path <- [~p"/api/v1/state/course/#{section.slug}", ~p"/api/v1/state"] do
        assert conn
               |> put_req_header("x-torus-preview-context", token)
               |> get(path)
               |> response(403)
      end
    end

    test "after resetting the preview user, the old context is refused and a new launch starts fresh",
         %{author: author, project: project, section: section, page: page} do
      conn = browser(author, insert(:user))
      token = conn |> launch(project) |> token_in()
      old_user = preview_user(author)

      insert(:resource_access,
        user: old_user,
        section: section,
        resource: Repo.get!(Oli.Resources.Resource, page.resource_id)
      )

      replacement = reset_preview_user(author)

      assert conn
             |> put_req_header("x-torus-preview-context", token)
             |> get(~p"/api/v1/state/course/#{section.slug}")
             |> response(403)

      {:ok, view, _html} = live(conn, launch(conn, project))
      assert assigns(view).current_user.id == replacement.id
      # Only the superseded user has progress; the replacement starts from zero.
      assert only_users_with_progress(section) == [old_user.id]
    end
  end

  describe "a lesson left open" do
    setup %{author: author, project: project, section: section, page: page} do
      conn = browser(author, insert(:user))
      token = conn |> launch(project) |> token_in()
      attempt = start_graded_attempt(preview_user(author), section, page)

      path = PreviewContext.with_token(~p"/sections/#{section.slug}/lesson/#{page.slug}", token)
      {:ok, lesson, _html} = live(conn, path)

      {:ok, lesson: lesson, attempt: attempt}
    end

    test "submits the attempt while the context is valid", %{lesson: lesson, attempt: attempt} do
      render_hook(lesson, "finalize_attempt", %{})

      refute Repo.reload!(attempt).lifecycle_state == :active
    end

    test "cannot submit the attempt after the preview user is reset", %{
      author: author,
      lesson: lesson,
      attempt: attempt
    } do
      reset_preview_user(author)

      assert_closed_without_changes(lesson, attempt)
    end

    test "cannot submit the attempt after the author loses access to the project", %{
      author: author,
      lesson: lesson,
      attempt: attempt
    } do
      Repo.delete_all(from(ap in "authors_projects", where: ap.author_id == ^author.id))

      assert_closed_without_changes(lesson, attempt)
    end

    test "cannot submit the attempt after the author is locked", %{
      author: author,
      lesson: lesson,
      attempt: attempt
    } do
      author
      |> Ecto.Changeset.change(locked_at: DateTime.utc_now(:second))
      |> Repo.update!()

      assert_closed_without_changes(lesson, attempt)
    end
  end

  describe "student-only content" do
    test "an admin reads the page as a student, without instructor-only content", %{
      project: project,
      section: section,
      practice_page: page
    } do
      admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      conn = browser(admin, nil)
      token = conn |> launch(project) |> token_in()

      {:ok, view, _html} =
        live(
          conn,
          PreviewContext.with_token(~p"/sections/#{section.slug}/lesson/#{page.slug}", token)
        )

      html = render_hook(view, "survey_scripts_loaded", %{"loaded" => true})
      assert html =~ "Shown to everyone"
      refute html =~ "Only for instructors"
    end

    test "an admin gets the student header, not the authoring account menu", %{
      project: project,
      section: section,
      practice_page: page
    } do
      admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      conn = browser(admin, nil)
      learn_path = launch(conn, project)

      lesson_path =
        PreviewContext.with_token(
          ~p"/sections/#{section.slug}/lesson/#{page.slug}",
          token_in(learn_path)
        )

      {:ok, learn, _html} = live(conn, learn_path)
      {:ok, lesson, _html} = live(conn, lesson_path)
      # A lesson renders its header once the page scripts are loaded.
      render_hook(lesson, "survey_scripts_loaded", %{"loaded" => true})

      for view <- [learn, lesson] do
        refute has_element?(view, ~s{a[href="/authors/log_out"]})
        refute has_element?(view, ~s{a[href="/workspaces/course_author"]})
        assert has_element?(view, ~s{a[href="/users/log_out"]})
      end
    end

    test "an admin's preview user is not listed as an instructor", %{
      project: project,
      section: section
    } do
      admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      launch(browser(admin, nil), project)

      assert [%{user_id: user_id}] = Sections.list_enrollments(section.slug)
      assert user_id == preview_user(admin).id
      assert Sections.fetch_instructors(section.slug) == []
    end
  end

  defp browser(author, learner) do
    conn = log_in_author(build_conn(), author)

    case learner do
      %Oli.Accounts.User{} -> log_in_user(conn, learner)
      _ -> conn
    end
  end

  # Opens the launch view and returns the Learn path it redirects to.
  defp launch(conn, project) do
    {:ok, view, _html} =
      live(conn, ~p"/workspaces/course_author/#{project.slug}/full_course_preview")

    {path, _flash} = assert_redirect(view, 2_000)
    path
  end

  defp start_graded_attempt(user, section, page) do
    # A page visit records the access that the attempt belongs to.
    Core.track_access(page.resource_id, section.id, user.id)

    {:ok, _attempt_state} =
      PageLifecycle.Graded.start(%VisitContext{
        publication_id:
          Oli.Publishing.get_publication_id_for_resource(section.slug, page.resource_id),
        blacklisted_activity_ids: [],
        latest_resource_attempt: nil,
        page_revision: page,
        section_slug: section.slug,
        user: user,
        audience_role: Oli.Delivery.Audience.audience_role(user, section.slug),
        datashop_session_id: Ecto.UUID.generate(),
        effective_settings:
          Oli.Delivery.Settings.get_combined_settings(page, section.id, user.id),
        activity_provider: &Oli.Delivery.ActivityProvider.provide/6
      })

    Core.get_latest_resource_attempt(page.resource_id, section.slug, user.id)
  end

  defp reset_preview_user(author) do
    {:ok, replacement} =
      Oli.Accounts.Audited.reset_preview_user(
        Oli.Auditing.Context.for_actor(author, source: :ui),
        author
      )

    replacement
  end

  defp assert_closed_without_changes(lesson, attempt) do
    render_hook(lesson, "finalize_attempt", %{})

    assert %{"error" => "Reopen the preview from the project to continue."} =
             assert_redirect(lesson, "/workspaces/student")

    assert %ResourceAttempt{lifecycle_state: :active, date_submitted: nil, score: nil} =
             Repo.reload!(attempt)
  end

  defp token_in(path),
    do:
      path |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("preview_ctx")

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp preview_user(author), do: PreviewUsers.current_preview_user(author.id)

  defp assert_preview_user(view, author, section) do
    assigns = assigns(view)
    assert assigns.current_user.id == preview_user(author).id
    assert assigns.ctx.user.id == assigns.current_user.id
    assert assigns.section.id == section.id
  end

  defp only_users_with_progress(section) do
    Repo.all(
      from(a in ResourceAccess,
        where: a.section_id == ^section.id,
        distinct: true,
        select: a.user_id
      )
    )
  end

  defp published_preview(author) do
    %{project: project} = published = published_project(author)
    {:ok, {:created, section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)
    Oban.drain_queue(queue: :updates, with_safety: true, with_scheduled: true)
    Map.put(published, :section, Sections.get_section_by_slug(section.slug))
  end

  defp published_course(author) do
    %{project: project, publication: publication} = published_project(author)
    section = insert(:section, type: :enrollable, base_project: project, open_and_free: true)
    {:ok, section} = Sections.create_section_resources(section, publication)
    %{section: section}
  end

  # A published project with a graded and a practice page, each holding one question and instructor-only content.
  defp published_project(author) do
    map =
      Seeder.base_project_with_resource2()
      |> Seeder.add_activity(%{title: "question", content: question()}, :activity)

    insert(:author_project, author_id: author.id, project_id: map.project.id)

    content = %{
      "model" => [
        group("always", "Shown to everyone"),
        group("instructor", "Only for instructors"),
        %{
          "type" => "activity-reference",
          "id" => "ref",
          "activity_id" => map.activity.revision.resource_id
        }
      ]
    }

    map =
      map
      |> Seeder.add_page(%{title: "Graded page", graded: true, content: content}, :page)
      |> Seeder.add_page(%{title: "Practice page", content: content}, :practice_page)

    {:ok, publication} =
      Oli.TestHelpers.publish_project_fixture(map.project, "publish", map.author.id)

    %{
      project: map.project,
      publication: publication,
      page: map.page.revision,
      practice_page: map.practice_page.revision
    }
  end

  defp group(audience, text) do
    %{
      "type" => "group",
      "id" => "group-#{audience}",
      "layout" => "vertical",
      "purpose" => "none",
      "audience" => audience,
      "children" => [
        %{
          "type" => "content",
          "id" => "content-#{audience}",
          "children" => [%{"type" => "p", "id" => "p", "children" => [%{"text" => text}]}]
        }
      ]
    }
  end

  defp question do
    %{
      "stem" => %{"id" => "s", "content" => []},
      "authoring" => %{
        "parts" => [
          %{
            "id" => "1",
            "scoringStrategy" => "best",
            "evaluationStrategy" => "regex",
            "hints" => [],
            "responses" => [
              %{
                "id" => "r1",
                "rule" => "input like {#{@correct}}",
                "score" => 1,
                "feedback" => %{"id" => "f1", "content" => []}
              },
              %{
                "id" => "r2",
                "rule" => "input like {.*}",
                "score" => 0,
                "feedback" => %{"id" => "f2", "content" => []}
              }
            ]
          }
        ]
      }
    }
  end
end
