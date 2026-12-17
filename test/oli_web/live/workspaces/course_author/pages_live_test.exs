defmodule OliWeb.Workspaces.CourseAuthor.PagesLiveTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Ecto.Query, only: [from: 2]
  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Oli.Authoring.Course
  alias Oli.Resources
  alias OliWeb.Workspaces.CourseAuthor.PagesLive

  defp live_view_all_pages_route(project_slug) do
    Routes.live_path(OliWeb.Endpoint, PagesLive, project_slug)
  end

  defp insert_pages(project, publication, count) do
    Enum.map(3..count, fn index ->
      nested_page_resource = insert(:resource)

      nested_page_revision =
        insert(:revision, %{
          objectives: %{"attached" => []},
          scoring_strategy_id: Oli.Resources.ScoringStrategy.get_id_by_type("average"),
          resource_type_id: Oli.Resources.ResourceType.id_for_page(),
          children: [],
          content: %{"model" => []},
          deleted: false,
          ai_enabled: true,
          title: "Nested page #{index}",
          resource: nested_page_resource
        })

      insert(:project_resource, %{project_id: project.id, resource_id: nested_page_resource.id})

      insert(:published_resource, %{
        publication: publication,
        resource: nested_page_resource,
        revision: nested_page_revision
      })
    end)
  end

  defp insert_adaptive_page(project, publication, author) do
    adaptive_page_resource = insert(:resource)

    adaptive_page_revision =
      insert(:revision, %{
        objectives: %{"attached" => []},
        scoring_strategy_id: Oli.Resources.ScoringStrategy.get_id_by_type("average"),
        resource_type_id: Oli.Resources.ResourceType.id_for_page(),
        children: [],
        content: %{
          "advancedAuthoring" => true,
          "advancedDelivery" => true,
          "model" => [
            %{
              "id" => "deck-root",
              "type" => "group",
              "layout" => "deck",
              "children" => []
            }
          ]
        },
        deleted: false,
        ai_enabled: true,
        title: "Adaptive page",
        resource: adaptive_page_resource,
        author_id: author.id
      })

    insert(:project_resource, %{project_id: project.id, resource_id: adaptive_page_resource.id})

    insert(:published_resource, %{
      publication: publication,
      resource: adaptive_page_resource,
      revision: adaptive_page_revision,
      author: author
    })

    adaptive_page_revision
  end

  defp release_lock(revision) do
    Oli.Repo.update_all(
      from(mapping in Oli.Publishing.PublishedResource,
        where: mapping.resource_id == ^revision.resource_id
      ),
      set: [locked_by_id: nil, lock_updated_at: nil]
    )
  end

  defp insert_unattached_page(project, publication, author) do
    page =
      insert(:revision, %{
        objectives: %{"attached" => []},
        scoring_strategy_id: Oli.Resources.ScoringStrategy.get_id_by_type("average"),
        resource_type_id: Oli.Resources.ResourceType.id_for_page(),
        children: [],
        content: %{"model" => []},
        deleted: false,
        title: "Unattached page",
        author_id: author.id
      })

    insert(:project_resource, %{project_id: project.id, resource_id: page.resource_id})

    insert(:published_resource, %{
      publication: publication,
      resource: page.resource,
      revision: page,
      author: author
    })

    page
  end

  defp create_project(_) do
    author_1 = insert(:author)
    author_2 = insert(:author)

    project = insert(:project, authors: [author_1, author_2])

    nested_page_revision =
      insert(:revision, %{
        objectives: %{"attached" => []},
        scoring_strategy_id: Oli.Resources.ScoringStrategy.get_id_by_type("average"),
        resource_type_id: Oli.Resources.ResourceType.id_for_page(),
        children: [],
        content: %{"model" => []},
        deleted: false,
        ai_enabled: true,
        title: "Nested page 1",
        author_id: author_1.id
      })

    nested_page_revision_2 =
      insert(:revision, %{
        objectives: %{"attached" => []},
        scoring_strategy_id: Oli.Resources.ScoringStrategy.get_id_by_type("average"),
        resource_type_id: Oli.Resources.ResourceType.id_for_page(),
        children: [],
        content: %{"model" => []},
        deleted: false,
        title: "Nested page 2",
        graded: true,
        ai_enabled: false,
        author_id: author_1.id
      })

    unit_one_revision =
      insert(:revision, %{
        objectives: %{},
        resource_type_id: Oli.Resources.ResourceType.id_for_container(),
        children: [nested_page_revision.resource_id, nested_page_revision_2.resource_id],
        content: %{"model" => []},
        deleted: false,
        title: "The first unit",
        slug: "first_unit",
        author_id: author_1.id
      })

    container_revision =
      insert(:revision, %{
        objectives: %{},
        resource_type_id: Oli.Resources.ResourceType.id_for_container(),
        children: [unit_one_revision.resource_id],
        content: %{},
        deleted: false,
        slug: "root_container",
        title: "Root Container",
        author_id: author_1.id
      })

    all_revisions =
      [
        nested_page_revision,
        nested_page_revision_2,
        unit_one_revision,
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
      insert(:publication, %{
        project: project,
        root_resource_id: container_revision.resource_id,
        published: nil
      })

    # publish resources
    Enum.each(all_revisions, fn revision ->
      insert(:published_resource, %{
        publication: publication,
        resource: revision.resource,
        revision: revision,
        author: author_1
      })
    end)

    %{
      publication: publication,
      project: project,
      author_1: author_1,
      author_2: author_2,
      unit_one_revision: unit_one_revision,
      nested_page_revision: nested_page_revision,
      nested_page_revision_2: nested_page_revision_2
    }
  end

  defp create_project_without_pages(_conn) do
    project = insert(:project)
    container_resource = insert(:resource)

    insert(:project_resource, %{project_id: project.id, resource_id: container_resource.id})

    container_revision =
      insert(:revision, %{
        resource: container_resource,
        objectives: %{},
        resource_type_id: Oli.Resources.ResourceType.id_for_container(),
        children: [],
        content: %{},
        deleted: false,
        slug: "root_container",
        title: "Root Container"
      })

    publication =
      insert(:publication, %{
        project: project,
        published: nil,
        root_resource_id: container_resource.id
      })

    insert(:published_resource, %{
      publication: publication,
      resource: container_resource,
      revision: container_revision
    })

    [project: project]
  end

  describe "user cannot access when is not logged in" do
    test "redirects to overview when accessing the all pages view", %{
      conn: conn
    } do
      project = insert(:project)

      redirect_path =
        "/authors/log_in"

      {:error,
       {:redirect,
        %{
          to: ^redirect_path
        }}} =
        live(conn, live_view_all_pages_route(project.slug))
    end
  end

  describe "all pages view" do
    setup [:admin_conn, :create_project]

    test "removing a page from its container through the move modal records the container", %{
      conn: conn,
      admin: admin,
      project: project,
      nested_page_revision: page
    } do
      {:ok, view, _html} = live(conn, live_view_all_pages_route(project.slug))

      render_hook(view, "show_move_modal", %{"slug" => page.slug})
      view |> element(~s{button[phx-click="MoveModal.remove"]}) |> render_click()

      event =
        assert_audited(:curriculum_changed, project_id: project.id, actor: admin, source: :ui)

      refute page.resource_id in event.changes["children"]["after"]
    end

    test "loads all pages view correctly", %{
      conn: conn,
      project: project,
      nested_page_revision: nested_page_revision
    } do
      {:ok, view, _html} = live(conn, live_view_all_pages_route(project.slug))

      assert view
             |> element("#header_id")
             |> render() =~
               "Browse All Pages"

      assert has_element?(view, "button", "Create")
      assert render(view) =~ ~r/Last Updated \([A-Z]{2,4}\)/

      assert has_element?(
               view,
               "input[id=\"text-search-input\"]"
             )

      assert has_element?(
               view,
               "select[name=\"graded\"][id=\"select_graded\"]"
             )

      assert has_element?(
               view,
               "select[name=\"type\"][id=\"select_type\"]"
             )

      assert has_element?(
               view,
               "table tbody tr:nth-child(1) td:nth-child(1)",
               nested_page_revision.title
             )

      assert has_element?(view, "#header_paging")
      assert has_element?(view, "#footer_paging")
    end

    test "loads correctly when there are no pages in the project", %{
      conn: conn
    } do
      [project: project] = create_project_without_pages(conn)

      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      assert has_element?(view, "p", "There are no pages in this project")
    end

    test "applies filtering", %{
      conn: conn,
      project: project,
      nested_page_revision: nested_page_revision,
      nested_page_revision_2: nested_page_revision_2
    } do
      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      assert has_element?(
               view,
               "table tbody tr:nth-child(1) td:nth-child(1)",
               nested_page_revision.title
             )

      assert has_element?(
               view,
               "table tbody tr:nth-child(2) td:nth-child(1)",
               nested_page_revision_2.title
             )

      view
      |> element("form[phx-change='change_graded']")
      |> render_change(%{"graded" => true})

      assert has_element?(
               view,
               "table tbody tr:nth-child(1) td:nth-child(1)",
               nested_page_revision_2.title
             )

      refute has_element?(
               view,
               "table tbody tr:nth-child(2) td:nth-child(1)",
               nested_page_revision.title
             )
    end

    test "applies searching", %{
      conn: conn,
      project: project,
      nested_page_revision: nested_page_revision,
      nested_page_revision_2: nested_page_revision_2
    } do
      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      assert has_element?(
               view,
               "table tbody tr:nth-child(1) td:nth-child(1)",
               nested_page_revision.title
             )

      assert has_element?(
               view,
               "table tbody tr:nth-child(2) td:nth-child(1)",
               nested_page_revision_2.title
             )

      view
      |> element("#text-search-input")
      |> render_hook("text_search_change", %{value: nested_page_revision.title})

      assert has_element?(
               view,
               "table tbody tr:nth-child(1) td:nth-child(1)",
               nested_page_revision.title
             )

      refute has_element?(
               view,
               "table tbody tr:nth-child(2) td:nth-child(1)",
               nested_page_revision_2.title
             )
    end

    test "applies sorting", %{
      conn: conn,
      project: project,
      nested_page_revision: nested_page_revision,
      nested_page_revision_2: nested_page_revision_2
    } do
      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      assert view
             |> element("tr:first-child > td:first-child > div")
             |> render() =~
               nested_page_revision.title

      # Sort by title desc
      view
      |> element("th[phx-click='paged_table_sort']:first-of-type")
      |> render_click(%{sort_by: "title"})

      assert view
             |> element("tr:first-child > td:first-child > div")
             |> render() =~
               nested_page_revision_2.title
    end

    test "applies paging", %{
      conn: conn,
      project: project,
      publication: publication,
      nested_page_revision: nested_page_revision
    } do
      [_first_page | tail] =
        insert_pages(project, publication, 26) |> Enum.sort_by(& &1.revision.title)

      last_page = List.last(tail)

      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      assert view
             |> element("tr:first-child > td:first-child")
             |> render() =~
               nested_page_revision.title

      refute view
             |> element("tr:first-child > td:first-child")
             |> render() =~
               last_page.revision.title

      view
      |> element("#header_paging button[phx-click='paged_table_page_change']", "2")
      |> render_click()

      refute view
             |> element("tr:first-child > td:first-child")
             |> render() =~
               nested_page_revision.title

      assert view
             |> element("tr:first-child > td:first-child")
             |> render() =~
               last_page.revision.title
    end

    test "can open the options modal for a page", %{
      conn: conn,
      project: project,
      nested_page_revision: nested_page_revision
    } do
      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      refute view
             |> has_element?(
               ~s{div[id='options_modal-container'] h1[id="options_modal-title"]},
               "Page Settings"
             )

      view
      |> element(
        ~s{button[data-role="show_options_modal"][phx-value-slug="#{nested_page_revision.slug}"]},
        "Settings"
      )
      |> render_click()

      assert view
             |> has_element?(
               ~s{div[id='options_modal-container'] h1[id="options_modal-title"]},
               "Page Settings"
             )
    end

    test "shows preview actions for basic and adaptive pages", %{
      admin: admin,
      conn: conn,
      project: project,
      publication: publication,
      nested_page_revision: nested_page_revision
    } do
      adaptive_page_revision = insert_adaptive_page(project, publication, admin)

      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      assert has_element?(
               view,
               ~s{a[href="/authoring/project/#{project.slug}/preview/#{nested_page_revision.slug}"]},
               "Preview"
             )

      assert has_element?(
               view,
               ~s{a[href="/authoring/project/#{project.slug}/preview_fullscreen/#{adaptive_page_revision.slug}"]},
               "Preview"
             )
    end

    test "shows duplicate action for adaptive pages when the feature is enabled", %{
      admin: admin,
      conn: conn,
      project: project,
      publication: publication
    } do
      adaptive_page_revision = insert_adaptive_page(project, publication, admin)

      {:ok, _} =
        Oli.ScopedFeatureFlags.Audited.upsert_rollout(
          Oli.Auditing.Context.for_actor(admin, source: :ui),
          :adaptive_duplication,
          :project,
          project.id,
          :full
        )

      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      assert view
             |> has_element?(
               "button[data-role='duplicate_page'][phx-value-id='#{adaptive_page_revision.id}']"
             )
    end

    test "updates the page revision data when a `save-options` event is handled after submitting the options modal",
         %{
           conn: conn,
           project: project,
           nested_page_revision: nested_page_revision,
           author_1: author_1,
           author_2: author_2
         } do
      author_1_id = author_1.id
      author_2_id = author_2.id

      assert %Oli.Resources.Revision{
               retake_mode: :normal,
               assessment_mode: :traditional,
               duration_minutes: nil,
               graded: false,
               ai_enabled: true,
               max_attempts: 0,
               purpose: :foundation,
               scoring_strategy_id: 1,
               explanation_strategy: nil,
               author_id: ^author_1_id
             } =
               _initial_revision =
               Oli.Publishing.AuthoringResolver.from_revision_slug(
                 project.slug,
                 nested_page_revision.slug
               )

      # author 2 logs in and edits the page
      conn = recycle_author_session(conn, author_2)

      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      assert has_element?(view, "a", "Nested page 1")

      view
      |> element(
        ~s{button[data-role="show_options_modal"][phx-value-slug="#{nested_page_revision.slug}"]},
        "Settings"
      )
      |> render_click()

      view
      |> render_hook("save-options", %{
        "revision" => %{
          "duration_minutes" => "5",
          "explanation_strategy" => %{"type" => "after_max_resource_attempts_exhausted"},
          "graded" => "true",
          "ai_enabled" => "false",
          "max_attempts" => "10",
          "poster_image" => "some_poster_image_url",
          "purpose" => "application",
          "retake_mode" => "targeted",
          "assessment_mode" => "one_at_a_time",
          "scoring_strategy_id" => "2",
          "title" => "New Title!!"
        }
      })

      {path, flash} = assert_redirect(view)

      assert path =~ "/workspaces/course_author/#{project.slug}/pages"
      assert flash == %{"info" => "Page options saved"}

      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      assert has_element?(view, "a", "New Title!!")

      assert %Oli.Resources.Revision{
               retake_mode: :targeted,
               assessment_mode: :one_at_a_time,
               duration_minutes: 5,
               graded: true,
               ai_enabled: false,
               max_attempts: 10,
               purpose: :application,
               scoring_strategy_id: 2,
               explanation_strategy: %Oli.Resources.ExplanationStrategy{
                 type: :after_max_resource_attempts_exhausted,
                 set_num_attempts: nil
               },
               poster_image: "some_poster_image_url",
               author_id: ^author_2_id
             } =
               _updated_revision =
               Oli.Publishing.AuthoringResolver.from_revision_slug(
                 project.slug,
                 nested_page_revision.slug
               )

      event =
        assert_audited(:authoring_settings_changed,
          project_id: project.id,
          actor: author_2,
          source: :ui
        )

      assert event.changes["max_attempts"]["after"] == 10
    end

    test "create a practice page works correctly", %{conn: conn, project: project, admin: admin} do
      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      ## Create a new practice page
      view
      |> element(
        "button[phx-click='create_page'][phx-value-scored='Unscored'][phx-value-type='Basic']",
        "Practice Page"
      )
      |> render_click()

      ## Get created practice page
      new_practice_page =
        project.id
        |> Course.list_project_resources()
        |> Enum.max_by(& &1.resource_id)
        |> Map.get(:resource_id)
        |> then(&Resources.get_revisions_by_resource_id([&1]))
        |> List.first()

      assert new_practice_page.ai_enabled == true

      conn = recycle_author_session(conn, admin)

      ## Go to the new practice page edit view
      {:ok, view, _html} =
        live(
          conn,
          "/workspaces/course_author/#{project.slug}/curriculum/#{new_practice_page.slug}/edit"
        )

      assert view
             |> element("li[aria-current=\"page\"]")
             |> render() =~ new_practice_page.title
    end

    test "create a scored page works correctly", %{conn: conn, project: project, admin: admin} do
      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      ## Create a new scored page
      view
      |> element(
        "button[phx-click='create_page'][phx-value-scored='Scored'][phx-value-type='Basic']",
        "Scored Assessment"
      )
      |> render_click()

      ## Get created scored page
      new_scored_page =
        project.id
        |> Course.list_project_resources()
        |> Enum.max_by(& &1.resource_id)
        |> Map.get(:resource_id)
        |> then(&Resources.get_revisions_by_resource_id([&1]))
        |> List.first()

      assert new_scored_page.ai_enabled == false

      conn = recycle_author_session(conn, admin)

      ## Go to the new scored page edit view
      {:ok, view, _html} =
        live(
          conn,
          "/workspaces/course_author/#{project.slug}/curriculum/#{new_scored_page.slug}/edit"
        )

      assert view
             |> element("li[aria-current=\"page\"]")
             |> render() =~ new_scored_page.title
    end

    test "create an adaptive page works correctly", %{conn: conn, project: project, admin: admin} do
      Oli.Features.change_state("adaptivity", :enabled)

      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      ## Create a new adaptive page
      view
      |> element(
        "button[phx-click='create_page'][phx-value-scored='Unscored'][phx-value-type='Adaptive']",
        "Adaptive Page"
      )
      |> render_click()

      ## Get created adaptive page
      new_adaptive_page =
        project.id
        |> Course.list_project_resources()
        |> Enum.max_by(& &1.resource_id)
        |> Map.get(:resource_id)
        |> then(&Resources.get_revisions_by_resource_id([&1]))
        |> List.first()

      assert new_adaptive_page.ai_enabled == true

      conn = recycle_author_session(conn, admin)

      ## Go to the new adaptive page edit view
      {:ok, view, _html} =
        live(
          conn,
          "/workspaces/course_author/#{project.slug}/curriculum/#{new_adaptive_page.slug}/edit"
        )

      assert view
             |> element("li[aria-current=\"page\"]")
             |> render() =~ new_adaptive_page.title
    end

    test "create a page and back to the all pages view works correctly", %{
      conn: conn,
      project: project,
      admin: admin
    } do
      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      ## Create a new page
      view
      |> element(
        "button[phx-click='create_page'][phx-value-scored='Unscored']",
        "Practice Page"
      )
      |> render_click()

      ## Get created page
      new_page =
        project.id
        |> Course.list_project_resources()
        |> Enum.max_by(& &1.resource_id)
        |> Map.get(:resource_id)
        |> then(&Resources.get_revisions_by_resource_id([&1]))
        |> List.first()

      conn = recycle_author_session(conn, admin)

      ## Go to the new page edit view
      {:ok, view, _html} =
        live(conn, "/workspaces/course_author/#{project.slug}/curriculum/#{new_page.slug}/edit")

      assert view
             |> element("li[aria-current=\"page\"]")
             |> render() =~ new_page.title

      ## Go back to the all pages
      view
      |> element("a[href=\"/workspaces/course_author/#{project.slug}/pages\"]", "All Pages")
      |> render_click()

      conn = recycle_author_session(conn, admin)

      {:ok, view, _html} =
        live(conn, live_view_all_pages_route(project.slug))

      ## Check the new page is in the list
      assert view
             |> element(
               "a[href=\"/workspaces/course_author/#{project.slug}/curriculum/#{new_page.slug}/edit\"]"
             )
             |> render() =~
               new_page.title
    end

    test "deleting a page in a unit removes it from the curriculum and records the removal", %{
      conn: conn,
      admin: admin,
      project: project,
      nested_page_revision: page
    } do
      # The fixture leaves every page locked by its author; deleting needs the page lock
      release_lock(page)
      {:ok, view, _html} = live(conn, live_view_all_pages_route(project.slug))

      render_click(view, "show_delete_modal", %{"slug" => page.slug})
      render_click(view, "DeleteModal.delete", %{"slug" => page.slug})

      event =
        assert_audited(:authoring_content_removed,
          project_id: project.id,
          actor: admin,
          source: :ui
        )

      assert event.resource_id == page.resource_id
    end

    test "deleting a page outside the curriculum records the removal", %{
      conn: conn,
      admin: admin,
      project: project,
      publication: publication,
      author_1: author
    } do
      page = insert_unattached_page(project, publication, author)
      {:ok, view, _html} = live(conn, live_view_all_pages_route(project.slug))

      render_click(view, "show_delete_modal", %{"slug" => page.slug})
      render_click(view, "DeleteModal.delete", %{"slug" => page.slug})

      event =
        assert_audited(:authoring_content_removed,
          project_id: project.id,
          actor: admin,
          source: :ui
        )

      assert event.resource_id == page.resource_id

      assert Oli.Publishing.AuthoringResolver.from_resource_id(project.slug, page.resource_id).deleted
    end
  end
end
