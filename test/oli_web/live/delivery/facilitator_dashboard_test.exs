defmodule OliWeb.FacilitatorDashboardTest do
  use OliWeb.ConnCase
  import Phoenix.LiveViewTest
  import Oli.Factory
  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.{AuthorizationPolicy, Capabilities, Sections}

  setup %{conn: conn} do
    {:ok, data} = section_with_assessment(%{})

    section =
      data[:section] |> Ecto.Changeset.change(uses_facilitator: true) |> Oli.Repo.update!()

    actor = insert(:user, independent_learner: true)
    learner = insert(:user, independent_learner: true)

    roles =
      Enum.map(
        [:context_mentor, :context_instructor, :context_learner, :context_administrator],
        &ContextRoles.get_role/1
      )

    {:ok, _} = Sections.enroll(actor.id, section.id, roles)
    {:ok, _} = Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])

    %{
      conn: log_in_user(conn, actor),
      actor: actor,
      section: section,
      learner: learner,
      page: data[:page_revision],
      second: data[:page_2_revision]
    }
  end

  test "resolution runs one query and permission checks reuse it only for that user and section",
       %{actor: actor, learner: learner, section: section} do
    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        [:oli, :repo, :query],
        &__MODULE__.record_query/4,
        {self(), handler}
      )

    on_exit(fn -> :telemetry.detach(handler) end)
    permissions = AuthorizationPolicy.resolve(actor, section)
    assert_received {:query, ^handler}
    assigns = %{current_user: actor, delivery_permissions: permissions}
    assert AuthorizationPolicy.user_permissions(assigns, section.slug) == permissions
    assert AuthorizationPolicy.allowed?(permissions, :read_dashboard)
    refute AuthorizationPolicy.allowed?(permissions, :manage_section)
    refute AuthorizationPolicy.allowed?(permissions, :send_emails)
    refute_received {:query, ^handler}

    refute AuthorizationPolicy.allowed?(
             AuthorizationPolicy.user_permissions(%{assigns | current_user: learner}, section),
             :read_dashboard
           )

    refute AuthorizationPolicy.allowed?(
             AuthorizationPolicy.user_permissions(assigns, "another-section"),
             :read_dashboard
           )
  end

  @doc false
  def record_query(_, _, _, {pid, handler}) when pid == self(), do: send(pid, {:query, handler})
  def record_query(_, _, _, _), do: :ok

  test "dashboard entry resolves permissions once per HTTP request, connection and live navigation",
       %{conn: conn, section: section} do
    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        [:oli, :repo, :query],
        &__MODULE__.record_resolution/4,
        {self(), handler}
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    path = "/sections/#{section.slug}/instructor_dashboard/overview"
    {:ok, view, _} = live(conn, path <> "/students")
    pid = view.pid
    caller = self()
    assert_received {:resolved, ^handler, ^caller}
    assert_received {:resolved, ^handler, ^pid}
    refute_received {:resolved, ^handler, _}

    render_patch(view, path <> "/course_content")
    assert_received {:resolved, ^handler, ^pid}
    refute_received {:resolved, ^handler, _}
  end

  @doc false
  def record_resolution(
        _,
        _,
        %{options: [operation: :resolve_delivery_permissions]},
        {pid, handler}
      ),
      do: send(pid, {:resolved, handler, self()})

  def record_resolution(_, _, _, _), do: :ok

  test "the read-only dashboard shows roster emails and rejects other sections' students", %{
    conn: conn,
    section: s,
    learner: learner
  } do
    path = "/sections/#{s.slug}/instructor_dashboard/overview/students"
    assert redirected_to(get(conn, "/sections/#{s.slug}")) == path
    {:ok, view, html} = live(conn, path)
    refute has_element?(view, "#students_table_add_enrollments_modal")
    refute has_element?(view, "a", "Manage")
    refute has_element?(view, "[download]")

    for event <- ~w(show_email_modal add_enrollments_go_to_step_2 select_all_students) do
      view |> with_target("#students_table") |> render_click(event, %{})

      refute has_element?(
               view,
               "#draft_email_modal_students_table, #students_table_add_enrollments_modal"
             )
    end

    render_patch(view, "/sections/#{s.slug}/instructor_dashboard/insights/dashboard")
    assert_redirect(view)
    assert html =~ learner.email
    refute html =~ "Send Email"

    assert {:error, {:redirect, _}} =
             live(conn, "/sections/#{s.slug}/student_dashboard/99999999/progress")

    assert response(
             get(conn, "/sections/#{s.slug}/instructor_dashboard/downloads/quiz_scores"),
             403
           )

    assert response(get(conn, "/sections/#{s.slug}/manage"), 403)
    assert response(get(conn, "/sections/#{s.slug}/page/example/attempt"), 403)
    assert response(get(conn, "/api/v1/storage/course/#{s.slug}/resource/123"), 403)
  end

  test "dashboard and student reads stay scoped to the facilitator", %{
    conn: conn,
    section: s,
    learner: learner,
    page: page
  } do
    path = "/sections/#{s.slug}/instructor_dashboard"

    for tab <-
          ~w(overview/course_content overview/quiz_scores overview/recommended_actions insights/content insights/learning_objectives insights/scored_pages insights/practice_pages insights/surveys discussions) do
      {:ok, view, _} = live(conn, path <> "/" <> tab)
      refute has_element?(view, "[download]"), tab
      refute has_element?(view, "#toggle_show_all_links"), tab
    end

    for tab <- ~w(content learning_objectives quizz_scores progress) do
      {:ok, view, _} = live(conn, "/sections/#{s.slug}/student_dashboard/#{learner.id}/#{tab}")
      refute has_element?(view, "a", "Actions")
      refute has_element?(view, "[download]")
    end

    assert html_response(get(conn, path <> "/overview/course_content", page: page.slug), 200) =~
             "cannot start"

    assert {:error, {:redirect, _}} =
             live(log_in_user(conn, learner), path <> "/overview/students")

    assert {:error, {:redirect, _}} = live(conn, path <> "/insights/dashboard")
    assert response(get(conn, "/sections/#{s.slug}/student_dashboard/#{learner.id}/actions"), 403)
  end

  test "scored page links stay on the shared dashboard", %{conn: conn, section: s, page: page} do
    path = "/sections/#{s.slug}/instructor_dashboard"
    {:ok, view, _} = live(conn, path <> "/insights/scored_pages")
    resource = Sections.get_section_resource(s.id, page.resource_id)

    view
    |> element("a[phx-value-id='#{resource.id}']")
    |> render_click()

    assert_patch(view, path <> "/overview/course_content?page=" <> page.slug)
    assert render(view) =~ "cannot start"
    refute has_element?(view, "[phx-click=open_resource]")
  end

  test "opt-in changes apply immediately and independent author privileges remain scoped", %{
    section: s,
    actor: actor
  } do
    admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().content_admin)
    session = %{current_user: actor, current_author: admin}
    assert AuthorizationPolicy.access(session, :send_emails, s)
    refute AuthorizationPolicy.access(session, :start_attempt, s)
    refute AuthorizationPolicy.access(session, :request_roster_sync, s)
    s |> Ecto.Changeset.change(uses_facilitator: false) |> Oli.Repo.update!()
    assert AuthorizationPolicy.access(actor, :send_emails, s)
    assert AuthorizationPolicy.access(actor, :start_attempt, s)

    Sections.get_enrollment(s.slug, actor.id)
    |> Ecto.Changeset.change(status: :unenrolled)
    |> Oli.Repo.update!()

    refute AuthorizationPolicy.access(actor, :read_dashboard, s)
  end

  test "practice inspection excludes banked and shared scored questions", %{
    conn: conn,
    section: s,
    page: page,
    second: second
  } do
    publication =
      Oli.Publishing.get_publication_id_for_resource(s.slug, page.resource_id)
      |> Oli.Publishing.get_publication!()

    project = Oli.Repo.preload(s, :base_project).base_project

    [safe, shared, bank] =
      for {stem, scope} <- [
            {"Practice only", :embedded},
            {"Also scored", :embedded},
            {"Bank draw", :banked}
          ] do
        revision =
          insert(:revision,
            scope: scope,
            resource_type_id: Oli.Resources.ResourceType.id_for_activity(),
            content: %{"stem" => %{"content" => [%{"text" => stem}]}}
          )

        insert(:published_resource,
          publication: publication,
          resource: revision.resource,
          revision: revision,
          author: insert(:author)
        )

        insert(:section_resource,
          section: s,
          project: project,
          resource_id: revision.resource_id,
          resource_type_id: revision.resource_type_id
        )

        revision.resource_id
      end

    {:ok, _} = Sections.SectionResourceMigration.ensure_current(s.id)
    practice = Sections.get_section_resource(s.id, page.resource_id)
    scored = Sections.get_section_resource(s.id, second.resource_id)

    {:ok, _} =
      Sections.update_section_resource(practice, %{
        graded: false,
        related_activities: [safe, shared, bank]
      })

    {:ok, _} = Sections.update_section_resource(scored, %{related_activities: [shared]})

    html =
      html_response(
        get(conn, "/sections/#{s.slug}/instructor_dashboard/overview/course_content",
          page: page.slug
        ),
        200
      )

    assert html =~ "Practice only"
    refute html =~ "Also scored"
    refute html =~ "Bank draw"
  end

  test "Mentor precedence follows the saved setting and active roles", %{actor: actor, section: s} do
    assert AuthorizationPolicy.access(actor, :read_dashboard, s)

    for action <- [
          :manage_section,
          :send_emails,
          :start_attempt,
          :post_discussion,
          :read_roster_sync,
          :unknown
        ] do
      assert {:error, :forbidden} = AuthorizationPolicy.authorize(actor, action, s)
    end

    other = insert(:section, open_and_free: true)
    refute AuthorizationPolicy.access(actor, :read_dashboard, other)
    Sections.enroll(actor.id, other.id, [ContextRoles.get_role(:context_instructor)])
    assert AuthorizationPolicy.access(actor, :send_emails, other)
    Sections.enroll(actor.id, s.id, [ContextRoles.get_role(:context_learner)])
    assert AuthorizationPolicy.access(actor, :start_attempt, s)
    refute AuthorizationPolicy.access(actor, :read_dashboard, s)
    refute Capabilities.allows?(:content_developer, :request_roster_sync)
    refute Capabilities.allows?(:instructor, :approve_high_impact_roster_sync)
    assert Capabilities.allows?(:system_admin, :approve_high_impact_roster_sync)
  end
end
