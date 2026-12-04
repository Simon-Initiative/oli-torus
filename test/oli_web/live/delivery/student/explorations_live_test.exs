defmodule OliWeb.Delivery.Student.ExplorationsLiveTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory
  import Ecto.Query, warn: false

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.Sections
  alias Oli.Resources.ResourceType
  alias OliWeb.Delivery.Student.Utils, as: StudentUtils

  defp assert_same_url(left, right) do
    left = URI.parse(left)
    right = URI.parse(right)

    assert left.path == right.path
    assert URI.decode_query(left.query || "") == URI.decode_query(right.query || "")
  end

  defp create_elixir_project(_) do
    author = insert(:author)
    project = insert(:project, authors: [author])

    # revisions...
    ## exploration pages...
    exploration_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "A Great Exploration",
        graded: true,
        duration_minutes: 10,
        purpose: :application
      )

    exploration_2_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Another Great Exploration",
        duration_minutes: 10,
        purpose: :application
      )

    orphan_exploration_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Orphan Exploration",
        duration_minutes: 10,
        purpose: :application,
        relates_to: [exploration_1_revision.resource_id]
      )

    basic_exploration_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Basic Exploration Page",
        duration_minutes: 10,
        purpose: :application,
        graded: true
      )

    adaptive_exploration_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Adaptive Exploration Page",
        duration_minutes: 10,
        purpose: :application,
        graded: true,
        content: %{
          "model" => [],
          "advancedDelivery" => true,
          "displayApplicationChrome" => false
        }
      )

    non_exploration_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Non Exploration Page",
        duration_minutes: 10,
        purpose: :foundation,
        graded: true
      )

    ## units...
    unit_1_revision =
      insert(:revision, %{
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("container"),
        children: [exploration_1_revision.resource_id, exploration_2_revision.resource_id],
        title: "Introduction"
      })

    ## root container...
    container_revision =
      insert(:revision, %{
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("container"),
        children: [
          unit_1_revision.resource_id,
          basic_exploration_revision.resource_id,
          adaptive_exploration_revision.resource_id,
          non_exploration_revision.resource_id
        ],
        title: "Root Container"
      })

    all_revisions =
      [
        exploration_1_revision,
        exploration_2_revision,
        basic_exploration_revision,
        adaptive_exploration_revision,
        non_exploration_revision,
        orphan_exploration_revision,
        unit_1_revision,
        container_revision
      ]

    # asociate resources to project
    Enum.each(all_revisions, fn revision ->
      insert(:project_resource, %{
        project_id: project.id,
        resource_id: revision.resource_id
      })
    end)

    # publish project
    publication =
      insert(:publication, %{project: project, root_resource_id: container_revision.resource_id})

    # publish resources
    Enum.each(all_revisions, fn revision ->
      insert(:published_resource, %{
        publication: publication,
        resource: revision.resource,
        revision: revision,
        author: author
      })
    end)

    # create section...
    section =
      insert(:section,
        base_project: project,
        title: "The best course ever!",
        start_date: ~U[2023-10-30 20:00:00Z],
        analytics_version: :v2,
        open_and_free: true,
        lti_1p3_deployment: nil,
        lti_1p3_deployment_id: nil
      )

    {:ok, section} = Sections.create_section_resources(section, publication)
    {:ok, _} = Sections.rebuild_contained_pages(section)
    section = Oli.Delivery.Sections.PostProcessing.apply(section, :all)

    %{
      author: author,
      section: section,
      project: project,
      publication: publication,
      container: container_revision,
      exploration_1: exploration_1_revision,
      exploration_2: exploration_2_revision,
      basic_exploration: basic_exploration_revision,
      adaptive_exploration: adaptive_exploration_revision,
      orphan_exploration: orphan_exploration_revision,
      non_exploration: non_exploration_revision
    }
  end

  describe "user" do
    test "can not access page when it is not logged in", %{conn: conn} do
      section =
        insert(:section,
          open_and_free: true,
          requires_enrollment: true,
          lti_1p3_deployment: nil,
          lti_1p3_deployment_id: nil
        )

      student = insert(:user)

      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:error, {:redirect, %{to: redirect_path}}} =
        live(conn, ~p"/sections/#{section.slug}/explorations")

      assert redirect_path ==
               "/users/log_in"
    end
  end

  describe "student" do
    setup [:user_conn, :create_elixir_project]

    test "can not access when not enrolled to course", %{conn: conn, section: section} do
      {:ok, section} =
        Sections.update_section(section, %{
          requires_enrollment: true
        })

      {:error, {:redirect, %{to: redirect_path, flash: _flash_msg}}} =
        live(conn, ~p"/sections/#{section.slug}/explorations")

      assert redirect_path == "/sections/#{section.slug}/enroll"
    end

    test "can access when enrolled to course", %{conn: conn, user: user, section: section} do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, ~p"/sections/#{section.slug}/explorations")

      assert has_element?(view, "h1", "Your Explorations")
      assert has_element?(view, "h2", "Unit 1: Introduction")
      assert has_element?(view, "h5", "A Great Exploration")
      assert has_element?(view, "h5", "Another Great Exploration")
    end

    test "hides container headings when curriculum numbering is disabled", %{
      conn: conn,
      user: user,
      section: section,
      exploration_1: exploration_1,
      basic_exploration: basic_exploration
    } do
      {:ok, section} =
        Sections.update_section(section, %{display_curriculum_item_numbering: false})

      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, ~p"/sections/#{section.slug}/explorations")

      refute has_element?(view, "h2", "Unit 1: Introduction")
      refute has_element?(view, "h2", "Curriculum 1: Root Container")
      assert has_element?(view, "h5", exploration_1.title)
      assert has_element?(view, "h5", basic_exploration.title)
    end

    test "hides headings for excluded unnumbered units", %{
      conn: conn,
      user: user,
      section: section,
      container: _container,
      exploration_1: exploration_1
    } do
      unit_1 =
        Sections.get_top_level_unit_resources(section.id)
        |> List.first()

      {:ok, section} =
        Sections.update_section(section, %{unnumbered_unit_ids: [unit_1.resource_id]})

      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, ~p"/sections/#{section.slug}/explorations")

      refute has_element?(view, "h2", "Unit 1: Introduction")
      refute has_element?(view, "h2", "Introduction")
      assert has_element?(view, "h5", exploration_1.title)
    end

    test "can navigate to an exploration page", %{
      conn: conn,
      user: user,
      section: section,
      exploration_1: exploration_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, ~p"/sections/#{section.slug}/explorations")

      view
      |> element("div[id=exploration_card_#{exploration_1.id}] a", "Let's Begin")
      |> render_click()

      assert_redirected(
        view,
        StudentUtils.lesson_live_path(section.slug, exploration_1.slug,
          request_path: StudentUtils.explorations_live_path(section.slug, sidebar_expanded: true)
        )
      )

      # the redirected page will show the prologue or go directly to the exploration
      # if there is an attempt in progress
    end

    test "preview explorations keep links in preview mode", %{
      conn: conn,
      user: user,
      section: section,
      exploration_1: exploration_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.mark_section_visited_for_student(section, user)

      return_to = "/sections/#{section.slug}/instructor_dashboard/overview/course_content"

      {:ok, view, _html} =
        live(conn, ~p"/sections/#{section.slug}/instructor/explorations?return_to=#{return_to}")

      {:error, {:redirect, %{to: actual}}} =
        view
        |> element("div[id=exploration_card_#{exploration_1.id}] a", "Let's Begin")
        |> render_click()

      assert_same_url(
        actual,
        OliWeb.Delivery.Instructor.PreviewRoutes.adaptive_page_path(
          section.slug,
          exploration_1.slug,
          return_to: return_to,
          request_path:
            StudentUtils.explorations_live_path(section.slug,
              instructor_view: true,
              sidebar_expanded: true,
              return_to: return_to
            )
        )
      )

      # the redirected page will show the prologue or go directly to the exploration
      # if there is an attempt in progress
    end

    test "pages that belong to the root container are shown correctly in the explorations tab", %{
      conn: conn,
      user: user,
      section: section,
      basic_exploration: basic_exploration,
      adaptive_exploration: adaptive_exploration,
      container: container
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, ~p"/sections/#{section.slug}/explorations")

      # assert the container title and the pages belonging to the container are shown
      assert has_element?(view, "h2", "Curriculum 1: #{container.title}")
      assert has_element?(view, "h5", basic_exploration.title)
      assert has_element?(view, "h5", adaptive_exploration.title)
    end

    test "orphaned pages are shown correctly in the explorations tab", %{
      conn: conn,
      user: user,
      section: section,
      orphan_exploration: orphan_exploration
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, ~p"/sections/#{section.slug}/explorations")

      # assert the container title and the orphaned pages are shown
      assert has_element?(view, "h2", "Other Pages")
      assert has_element?(view, "h5", orphan_exploration.title)
    end

    test "a non exploration page is not shown in the explorations tab", %{
      conn: conn,
      user: user,
      section: section,
      non_exploration: non_exploration
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, ~p"/sections/#{section.slug}/explorations")

      refute has_element?(view, "h5", non_exploration.title)
    end
  end
end
