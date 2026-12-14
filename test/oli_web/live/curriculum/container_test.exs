defmodule OliWeb.Curriculum.ContainerLiveTest do
  use OliWeb.ConnCase

  @moduletag sandbox_owner: true

  alias Oli.Seeder
  alias Oli.Publishing
  alias Oli.Publishing.AuthoringResolver
  alias Oli.Resources.ResourceType

  import Oli.Factory
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint OliWeb.Endpoint

  describe "cannot access when is not logged in" do
    test "redirect to new session when accessing the container view", %{
      conn: conn
    } do
      project = insert(:project)

      redirect_path =
        "/authors/log_in"

      {:error, {:redirect, %{to: ^redirect_path}}} =
        live(conn, Routes.container_path(@endpoint, :index, project.slug))
    end
  end

  describe "cannot access when is not an author" do
    setup [:user_conn]

    test "redirect to new session when accessing the container view", %{
      conn: conn
    } do
      project = insert(:project)

      redirect_path =
        "/authors/log_in"

      {:error, {:redirect, %{to: ^redirect_path}}} =
        live(conn, Routes.container_path(@endpoint, :index, project.slug))
    end
  end

  describe "container live test" do
    setup [:setup_session]

    test "disconnected and connected mount", %{
      conn: conn,
      author: author,
      project: project,
      map: map
    } do
      conn =
        get(
          conn,
          "/authoring/project/#{project.slug}/curriculum/#{AuthoringResolver.root_container(project.slug).slug}"
        )

      # Routing to the root container redirects to the `curriculum` path
      redir_path = "/authoring/project/#{project.slug}/curriculum"
      assert redirected_to(conn, 302) =~ redir_path

      conn =
        recycle(conn)
        |> log_in_author(author)

      conn = get(conn, redir_path)

      # The implicit root container path (/curriculum/) should show the root container resources
      {:ok, view, _} = live(conn)

      # the container should have two pages
      page1 = Map.get(map, :page1)
      page2 = Map.get(map, :page2)

      assert view
             |> element("##{Integer.to_string(page1.id)}")
             |> has_element?()

      assert view
             |> element("##{Integer.to_string(page2.id)}")
             |> has_element?()
    end

    test "shows the author name editing the page correctly", %{
      conn: conn,
      project: project,
      map: %{
        published_resource1: published_resource1
      }
    } do
      editing_author = insert(:author)

      Publishing.update_published_resource(published_resource1, %{
        locked_by_id: editing_author.id,
        lock_updated_at: now()
      })

      {:ok, view, _} = live(conn, Routes.container_path(@endpoint, :index, project.slug))

      assert has_element?(view, "span", "#{editing_author.name} is editing")
    end

    test "shows duplicate action for pages", %{
      conn: conn,
      author: author,
      project: project,
      revision1: revision_page_one,
      revision2: revision_page_two
    } do
      conn =
        recycle(conn)
        |> log_in_author(author)
        |> get("/authoring/project/#{project.slug}/curriculum/")

      {:ok, view, _html} = live(conn)

      # Duplicate action is present with the right revision id
      assert view
             |> element(
               "div[phx-value-slug='#{revision_page_one.slug}'] button[data-role=\"duplicate_page\"]"
             )
             |> render =~ "phx-value-id=\"#{revision_page_one.id}\""

      # Clicking on duplicate action creates a new entry with the right title name
      view
      |> element(
        "div[phx-value-slug='#{revision_page_two.slug}'] button[data-role=\"duplicate_page\"]"
      )
      |> render_click =~
        "entry-title\">Copy of #{revision_page_two.title}</span>"

      GenServer.stop(view.pid)
    end

    test "does not show duplicate action for adaptive pages when feature is disabled", %{
      conn: conn,
      author: author,
      project: project,
      adaptive_page_revision: adaptive_page_revision
    } do
      {:ok, _} =
        Oli.ScopedFeatureFlags.Audited.upsert_rollout(
          Oli.Auditing.Context.for_actor(author, source: :ui),
          :adaptive_duplication,
          :global,
          nil,
          :off
        )

      conn =
        recycle(conn)
        |> log_in_author(author)
        |> get("/authoring/project/#{project.slug}/curriculum/")

      {:ok, view, _html} = live(conn)

      assert view
             |> has_element?("div[phx-value-slug='#{adaptive_page_revision.slug}']")

      refute view
             |> has_element?(
               "div[phx-value-slug='#{adaptive_page_revision.slug}'] button[phx-click='duplicate_page']"
             )
    end

    test "shows duplicate action for adaptive pages when feature is enabled", %{
      conn: conn,
      author: author,
      project: project,
      adaptive_page_revision: adaptive_page_revision
    } do
      {:ok, _} =
        Oli.ScopedFeatureFlags.Audited.upsert_rollout(
          Oli.Auditing.Context.for_actor(author, source: :ui),
          :adaptive_duplication,
          :global,
          nil,
          :full
        )

      conn =
        recycle(conn)
        |> log_in_author(author)
        |> get("/authoring/project/#{project.slug}/curriculum/")

      {:ok, view, _html} = live(conn)

      assert view
             |> has_element?(
               "div[phx-value-slug='#{adaptive_page_revision.slug}'] button[data-role='duplicate_page']"
             )

      view
      |> element(
        "div[phx-value-slug='#{adaptive_page_revision.slug}'] button[data-role='duplicate_page']"
      )
      |> render_click() =~
        "entry-title\">Copy of #{adaptive_page_revision.title}</span>"

      GenServer.stop(view.pid)
    end

    test "shows an error flash when adaptive duplication fails", %{
      conn: conn,
      author: author,
      project: project,
      map: map
    } do
      {:ok, _} =
        Oli.ScopedFeatureFlags.Audited.upsert_rollout(
          Oli.Auditing.Context.for_actor(author, source: :ui),
          :adaptive_duplication,
          :global,
          nil,
          :full
        )

      %{resource: broken_page_resource, revision: broken_page_revision} =
        Seeder.create_page(
          "Broken Adaptive Page",
          map.publication,
          project,
          author,
          %{
            "advancedAuthoring" => true,
            "advancedDelivery" => true,
            "displayApplicationChrome" => false,
            "model" => [
              %{
                "id" => "deck-root",
                "type" => "group",
                "layout" => "deck",
                "children" => [
                  %{
                    "id" => "screen-1",
                    "type" => "activity-reference",
                    "activity_id" => 999_999,
                    "custom" => %{"sequenceId" => "screen-1", "sequenceName" => "Screen 1"}
                  }
                ]
              }
            ]
          }
        )

      _updated_container_revision =
        Seeder.attach_pages_to(
          [broken_page_resource],
          map.container.resource,
          map.container.revision,
          map.publication
        )

      conn =
        recycle(conn)
        |> log_in_author(author)
        |> get("/authoring/project/#{project.slug}/curriculum/")

      {:ok, view, _html} = live(conn)

      view
      |> element(
        "div[phx-value-slug='#{broken_page_revision.slug}'] button[data-role='duplicate_page']"
      )
      |> render_click()

      assert has_element?(view, "div.alert-danger", "Could not duplicate page")
    end

    test "show the correct fields for the page option modal", %{
      conn: conn,
      author: author,
      project: project,
      revision1: revision_page_one
    } do
      conn =
        recycle(conn)
        |> log_in_author(author)
        |> get("/authoring/project/#{project.slug}/curriculum/")

      {:ok, view, _html} = live(conn)

      view
      |> element(
        "div[phx-value-slug='#{revision_page_one.slug}'] button[data-role=\"show_options_modal\"]"
      )
      |> render_click() =~ "Page Settings"

      assert has_element?(
               view,
               "form#revision-settings-form [name=\"revision[title]\"]"
             )

      assert has_element?(
               view,
               "form#revision-settings-form [name=\"revision[graded]\"]"
             )

      assert has_element?(
               view,
               "form#revision-settings-form [name=\"revision[explanation_strategy][type]\"]"
             )

      assert has_element?(
               view,
               "form#revision-settings-form [name=\"revision[max_attempts]\"]"
             )

      assert has_element?(
               view,
               "form#revision-settings-form [name=\"revision[scoring_strategy_id]\"]"
             )

      assert has_element?(
               view,
               "form#revision-settings-form [name=\"revision[retake_mode]\"]"
             )

      assert has_element?(
               view,
               "form#revision-settings-form [name=\"revision[assessment_mode]\"]"
             )

      assert has_element?(
               view,
               "form#revision-settings-form [name=\"revision[purpose]\"]"
             )

      assert has_element?(
               view,
               "form#revision-settings-form div#related-resources-selector"
             )
    end

    test "creating a container does not leave page creation actions disabled", %{
      conn: conn,
      project: project
    } do
      {:ok, view, _html} = live(conn, Routes.container_path(@endpoint, :index, project.slug))

      view
      |> element(
        "button[data-create-container-action='true'][phx-value-type='Container'][phx-value-scored='Unscored']"
      )
      |> render_click()

      assert has_element?(
               view,
               "button[data-create-page-action='true'][phx-value-type='Basic'][phx-value-scored='Unscored']:not([disabled])",
               "Practice"
             )

      assert has_element?(
               view,
               "button[data-create-container-action='true'][phx-value-type='Container'][phx-value-scored='Unscored']:not([disabled])"
             )
    end

    test "when the page is of type 'foundation', the related resources selector is disabled",
         %{
           conn: conn,
           author: author,
           project: project,
           revision1: revision_page_one
         } do
      conn =
        recycle(conn)
        |> log_in_author(author)
        |> get("/authoring/project/#{project.slug}/curriculum/")

      {:ok, view, _html} = live(conn)

      view
      |> element(
        "div[phx-value-slug='#{revision_page_one.slug}'] button[data-role=\"show_options_modal\"]"
      )
      |> render_click()

      view
      |> form("form#revision-settings-form", %{
        "revision" => %{
          "purpose" => "foundation"
        }
      })

      assert view
             |> element("div#related-resources-selector")
             |> render() =~ "disabled"
    end

    test "the related resources get updated in the database", %{
      conn: conn,
      author: author,
      project: project,
      revision1: revision_page_one,
      revision2: revision_page_two
    } do
      conn =
        recycle(conn)
        |> log_in_author(author)
        |> get("/authoring/project/#{project.slug}/curriculum/")

      {:ok, view, _html} = live(conn)

      view
      |> element(
        "div[phx-value-slug='#{revision_page_one.slug}'] button[data-role=\"show_options_modal\"]"
      )
      |> render_click()

      view
      |> form("form#revision-settings-form")
      |> render_submit(%{
        "revision" => %{
          "purpose" => "application",
          "relates_to" => [revision_page_two.resource_id]
        }
      })

      assert Oli.Publishing.AuthoringResolver.from_revision_slug(
               project.slug,
               revision_page_one.slug
             )
             |> Map.get(:relates_to) == [revision_page_two.resource_id]
    end

    test "an author can not see the `view revision history` link", %{
      conn: conn,
      author: author,
      project: project
    } do
      conn =
        recycle(conn)
        |> log_in_author(author)
        |> get("/authoring/project/#{project.slug}/curriculum")
        |> Map.put(
          :request_path,
          "/authoring/project/#{project.slug}/curriculum#show_links"
        )

      {:ok, view, _html} = live(conn)

      refute render(view) =~ "View revision history"
    end

    test "deleting a page removes it from the curriculum and records the removal", %{
      conn: conn,
      author: author,
      project: project,
      revision1: page
    } do
      {:ok, view, _html} = live(conn, Routes.container_path(@endpoint, :index, project.slug))

      render_click(view, "show_delete_modal", %{"slug" => page.slug})
      render_click(view, "DeleteModal.delete", %{"slug" => page.slug})

      event =
        assert_audited(:authoring_content_removed,
          project_id: project.id,
          actor: author,
          source: :ui
        )

      assert event.resource_id == page.resource_id
    end

    test "removing an entry through the move modal records the container's children", %{
      conn: conn,
      author: author,
      project: project,
      revision1: page
    } do
      {:ok, view, _html} = live(conn, ~p"/authoring/project/#{project.slug}/curriculum")

      render_hook(view, "show_move_modal", %{"slug" => page.slug})
      view |> element(~s{button[phx-click="MoveModal.remove"]}) |> render_click()

      event =
        assert_audited(:curriculum_changed, project_id: project.id, actor: author, source: :ui)

      assert event.entity_type == :container
      refute page.resource_id in event.changes["children"]["after"]
    end

    test "reordering an entry records the container's children", %{
      conn: conn,
      author: author,
      project: project
    } do
      {:ok, view, _html} = live(conn, ~p"/authoring/project/#{project.slug}/curriculum")

      render_hook(view, "reorder", %{"sourceIndex" => "0", "dropIndex" => "2"})

      event =
        assert_audited(:curriculum_changed, project_id: project.id, actor: author, source: :ui)

      assert event.changes["children"]["before"] != event.changes["children"]["after"]
    end
  end

  describe "container live test (as admin)" do
    setup [:setup_session, :admin_conn]

    test "can see the `view revision history` link if the url has #show_links",
         %{
           conn: conn,
           project: project
         } do
      conn =
        conn
        |> get("/authoring/project/#{project.slug}/curriculum")
        |> Map.put(
          :request_path,
          "/authoring/project/#{project.slug}/curriculum#show_links"
        )

      {:ok, view, _html} = live(conn)

      assert render(view) =~ "View revision history"
    end

    test "can not see the `view revision history` link if the url does not have #show_links",
         %{
           conn: conn,
           project: project
         } do
      conn =
        conn
        |> get("/authoring/project/#{project.slug}/curriculum")

      {:ok, view, _html} = live(conn)

      refute render(view) =~ "View revision history"
    end

    test "can navigate to all pages view", %{conn: conn, project: project} do
      conn =
        conn
        |> get("/authoring/project/#{project.slug}/curriculum")

      {:ok, view, _html} = live(conn)

      view
      |> element("a[role='go_to_all_pages']", "All Pages")
      |> render_click()

      assert_redirect(
        view,
        ~p"/authoring/project/#{project.slug}/pages"
      )
    end
  end

  describe "options modal" do
    setup [:create_project, :admin_conn]

    test "can be opened for a page", %{
      conn: conn,
      project: project,
      page_2: page_2
    } do
      {:ok, view, _html} =
        live(conn, ~p"/authoring/project/#{project.slug}/curriculum")

      refute view
             |> has_element?(
               ~s{div[id='options_modal-container'] h1[id="options_modal-title"]},
               "Page Settings"
             )

      view
      |> element(
        ~s{button[data-role="show_options_modal"][phx-value-slug="#{page_2.slug}"]},
        "Settings"
      )
      |> render_click()

      assert view
             |> has_element?(
               ~s{div[id='options_modal-container'] h1[id="options_modal-title"]},
               "Page Settings"
             )
    end

    test "can be opened for a container", %{
      conn: conn,
      project: project,
      unit: unit
    } do
      {:ok, view, _html} =
        live(conn, ~p"/authoring/project/#{project.slug}/curriculum")

      refute view
             |> has_element?(
               ~s{div[id='options_modal-container'] h1[id="options_modal-title"]},
               "Container Settings"
             )

      view
      |> element(
        ~s{button[data-role="show_options_modal"][phx-value-slug="#{unit.slug}"]},
        "Settings"
      )
      |> render_click()

      assert view
             |> has_element?(
               ~s{div[id='options_modal-container'] h1[id="options_modal-title"]},
               "Container Settings"
             )
    end

    test "updates a revision data when a `save-options` event is handled after submitting the options modal",
         %{
           conn: conn,
           project: project,
           page_2: page_2,
           admin: admin
         } do
      {:ok, view, _html} =
        live(conn, ~p"/authoring/project/#{project.slug}/curriculum")

      assert has_element?(view, "span", "Page 2")

      assert %Oli.Resources.Revision{
               retake_mode: :normal,
               assessment_mode: :traditional,
               duration_minutes: nil,
               graded: false,
               max_attempts: 0,
               purpose: :foundation,
               scoring_strategy_id: 1,
               explanation_strategy: nil
             } =
               _initial_revision =
               Oli.Publishing.AuthoringResolver.from_revision_slug(
                 project.slug,
                 page_2.slug
               )

      view
      |> element(
        ~s{button[data-role="show_options_modal"][phx-value-slug="#{page_2.slug}"]},
        "Settings"
      )
      |> render_click()

      view
      |> render_hook("save-options", %{
        "revision" => %{
          "duration_minutes" => "5",
          "explanation_strategy" => %{"type" => "after_max_resource_attempts_exhausted"},
          "graded" => "true",
          "max_attempts" => "10",
          "poster_image" => "some_poster_image_url",
          "purpose" => "application",
          "retake_mode" => "targeted",
          "assessment_mode" => "one_at_a_time",
          "scoring_strategy_id" => "2",
          "title" => "New Title!!",
          "intro_content" =>
            Jason.encode!(%{
              "type" => "p",
              "children" => [
                %{
                  "id" => "3477687079",
                  "type" => "p",
                  "children" => [%{"text" => "Some new intro content text!"}]
                }
              ]
            })
        }
      })

      {path, flash} = assert_redirect(view)

      assert path =~ "/authoring/project/#{project.slug}/curriculum/root_container"
      assert flash == %{"info" => "Page options saved"}

      {:ok, view, _html} =
        live(conn, ~p"/authoring/project/#{project.slug}/curriculum")

      assert has_element?(view, "span", "New Title!!")

      assert %Oli.Resources.Revision{
               retake_mode: :targeted,
               assessment_mode: :one_at_a_time,
               duration_minutes: 5,
               graded: true,
               max_attempts: 10,
               purpose: :application,
               scoring_strategy_id: 2,
               explanation_strategy: %Oli.Resources.ExplanationStrategy{
                 type: :after_max_resource_attempts_exhausted,
                 set_num_attempts: nil
               },
               poster_image: "some_poster_image_url",
               intro_content: %{
                 "children" => [
                   %{
                     "children" => [%{"text" => "Some new intro content text!"}],
                     "id" => "3477687079",
                     "type" => "p"
                   }
                 ],
                 "type" => "p"
               }
             } =
               _updated_revision =
               Oli.Publishing.AuthoringResolver.from_revision_slug(
                 project.slug,
                 page_2.slug
               )

      event =
        assert_audited(:authoring_settings_changed,
          project_id: project.id,
          actor: admin,
          source: :ui
        )

      assert event.changes["max_attempts"]["after"] == 10
    end

    test "updates a revision data when a `save-options` event is handled after submitting the options modal with no intro content defined (when submitting a page, for instance)",
         %{
           conn: conn,
           project: project,
           page_2: page_2
         } do
      {:ok, view, _html} =
        live(conn, ~p"/authoring/project/#{project.slug}/curriculum")

      assert has_element?(view, "span", "Page 2")

      assert %Oli.Resources.Revision{
               retake_mode: :normal,
               assessment_mode: :traditional,
               duration_minutes: nil,
               graded: false,
               max_attempts: 0,
               purpose: :foundation,
               scoring_strategy_id: 1,
               explanation_strategy: nil
             } =
               _initial_revision =
               Oli.Publishing.AuthoringResolver.from_revision_slug(
                 project.slug,
                 page_2.slug
               )

      view
      |> element(
        ~s{button[data-role="show_options_modal"][phx-value-slug="#{page_2.slug}"]},
        "Settings"
      )
      |> render_click()

      view
      |> render_hook("save-options", %{
        "revision" => %{
          "duration_minutes" => "5",
          "explanation_strategy" => %{"type" => "after_max_resource_attempts_exhausted"},
          "graded" => "true",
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

      assert path =~ "/authoring/project/#{project.slug}/curriculum/root_container"
      assert flash == %{"info" => "Page options saved"}

      {:ok, view, _html} =
        live(conn, ~p"/authoring/project/#{project.slug}/curriculum")

      assert has_element?(view, "span", "New Title!!")

      assert %Oli.Resources.Revision{
               retake_mode: :targeted,
               assessment_mode: :one_at_a_time,
               duration_minutes: 5,
               graded: true,
               max_attempts: 10,
               purpose: :application,
               scoring_strategy_id: 2,
               explanation_strategy: %Oli.Resources.ExplanationStrategy{
                 type: :after_max_resource_attempts_exhausted,
                 set_num_attempts: nil
               },
               poster_image: "some_poster_image_url"
             } =
               _updated_revision =
               Oli.Publishing.AuthoringResolver.from_revision_slug(
                 project.slug,
                 page_2.slug
               )
    end

    test "an explanation strategy text input has a default value if after set num attempts option is selected",
         %{
           conn: conn,
           project: project,
           page_2: page_2
         } do
      {:ok, view, _html} =
        live(conn, ~p"/authoring/project/#{project.slug}/curriculum")

      # open options modal
      view
      |> element(
        ~s{button[data-role="show_options_modal"][phx-value-slug="#{page_2.slug}"]},
        "Settings"
      )
      |> render_click()

      # change explanation strategy to 'after set num attempts'
      view
      |> form("form#revision-settings-form")
      |> render_change(%{
        "revision" => %{
          "explanation_strategy" => %{"type" => "after_set_num_attempts"}
        }
      })

      # assert that input to set num attempts value is present with default value 2
      assert has_element?(
               view,
               "input[id='revision_explanation_strategy_0_set_num_attempts'][value='2']"
             )

      # change value to 5
      view
      |> form("form#revision-settings-form")
      |> render_change(%{
        "revision" => %{
          "explanation_strategy" => %{
            "type" => "after_set_num_attempts",
            "set_num_attempts" => "5"
          }
        }
      })

      # submit the form
      view
      |> form("form#revision-settings-form")
      |> render_submit(%{})

      {:ok, view, _html} =
        live(conn, ~p"/authoring/project/#{project.slug}/curriculum")

      # open options modal again
      view
      |> element(
        ~s{button[data-role="show_options_modal"][phx-value-slug="#{page_2.slug}"]},
        "Settings"
      )
      |> render_click()

      # assert that explanation strategy is set to 'after set num attempts'
      assert has_element?(
               view,
               "option[value='after_set_num_attempts'][selected]"
             )

      # assert that input to set num attempts value is present with value 5
      assert has_element?(
               view,
               "input[id='revision_explanation_strategy_0_set_num_attempts'][value='5']"
             )
    end
  end

  describe "Delete page" do
    setup [:admin_conn]

    test "renders deletion restriction message and lists linking resources", %{conn: conn} do
      author = insert(:author)

      project = insert(:project, authors: [author])

      page_1_revision =
        insert(:revision, %{
          slug: "page_1",
          title: "Page 1",
          resource_type_id: ResourceType.id_for_page(),
          author_id: author.id
        })

      page_2_revision =
        insert(:revision, %{
          slug: "page_2",
          title: "Page 2",
          resource_type_id: ResourceType.id_for_page(),
          author_id: author.id
        })

      page_3_revision =
        insert(:revision, %{
          slug: "page_3",
          title: "Page 3",
          resource_type_id: ResourceType.id_for_page(),
          author_id: author.id
        })

      container_revision =
        insert(:revision, %{
          objectives: %{},
          resource_type_id: ResourceType.id_for_container(),
          children: [
            page_1_revision.resource_id,
            page_2_revision.resource_id,
            page_3_revision.resource_id
          ],
          content: %{},
          slug: "root_container",
          title: "Root Container",
          author_id: author.id
        })

      all_revisions = [page_1_revision, page_2_revision, page_3_revision, container_revision]

      # asociate resources to project
      Enum.each(all_revisions, fn revision ->
        insert(:project_resource, %{project_id: project.id, resource_id: revision.resource_id})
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
          author: author
        })
      end)

      # Replace content to have a hyperlink pointing to page 3
      Oli.Resources.update_revision(page_1_revision, %{
        content: create_hyperlink_content("page_3")
      })

      # Replace content to have a page link pointing to page 3
      Oli.Resources.update_revision(page_2_revision, %{
        content: create_page_link_content(page_3_revision.resource_id)
      })

      {:ok, view, _html} = live(conn, ~p"/authoring/project/#{project.slug}/curriculum")

      render_click(view, "show_delete_modal", %{"slug" => "#{page_3_revision.slug}"})

      # Extract titles and hyperlinks all in one list
      results =
        view
        |> element("#not_empty_#{page_3_revision.slug}")
        |> render()
        |> Floki.parse_document!()
        |> Floki.find("li")
        |> Enum.reduce([], fn a_tag, acc ->
          href = Floki.find(a_tag, "a") |> Floki.attribute("href") |> List.first()
          text = Floki.text(a_tag)
          [text, href | acc]
        end)

      assert Enum.any?(results, fn result -> result =~ page_1_revision.title end)
      assert Enum.any?(results, fn result -> result =~ page_2_revision.title end)
      assert Enum.any?(results, fn result -> result =~ page_1_revision.slug end)
      assert Enum.any?(results, fn result -> result =~ page_2_revision.slug end)
    end

    test "renders deletion restriction message for adaptive dynamic links", %{conn: conn} do
      handler = attach_telemetry([:delete_blocked])
      author = insert(:author)
      project = insert(:project, authors: [author])
      adaptive_registration = Oli.Activities.get_registration_by_slug("oli_adaptive")

      source_page_revision =
        insert(:revision, %{
          slug: "source_page",
          title: "Source Page",
          resource_type_id: ResourceType.id_for_page(),
          author_id: author.id
        })

      target_page_revision =
        insert(:revision, %{
          slug: "target_page",
          title: "Target Page",
          resource_type_id: ResourceType.id_for_page(),
          author_id: author.id
        })

      adaptive_activity_revision =
        insert(:revision, %{
          title: "Adaptive Activity",
          resource_type_id: ResourceType.id_for_activity(),
          activity_type_id: adaptive_registration.id,
          author_id: author.id,
          content: %{
            "authoring" => %{
              "parts" => [
                %{
                  "type" => "janus-text-flow",
                  "custom" => %{
                    "nodes" => [
                      %{
                        "tag" => "p",
                        "children" => [
                          %{
                            "tag" => "a",
                            "idref" => target_page_revision.resource_id,
                            "children" => [
                              %{"tag" => "text", "text" => "Go", "children" => []}
                            ]
                          }
                        ]
                      }
                    ]
                  }
                }
              ]
            }
          }
        })

      source_page_revision =
        source_page_revision
        |> Ecto.Changeset.change(%{
          relates_to: [adaptive_activity_revision.resource_id],
          content: %{
            "model" => [
              %{
                "type" => "activity-reference",
                "activityTypeSlug" => "oli_adaptive",
                "activityId" => adaptive_activity_revision.slug,
                "id" => "adaptive-ref"
              }
            ]
          }
        })
        |> Oli.Repo.update!()

      container_revision =
        insert(:revision, %{
          objectives: %{},
          resource_type_id: ResourceType.id_for_container(),
          children: [source_page_revision.resource_id, target_page_revision.resource_id],
          content: %{},
          slug: "root_container",
          title: "Root Container",
          author_id: author.id
        })

      all_revisions = [
        source_page_revision,
        target_page_revision,
        adaptive_activity_revision,
        container_revision
      ]

      Enum.each(all_revisions, fn revision ->
        insert(:project_resource, %{project_id: project.id, resource_id: revision.resource_id})
      end)

      publication =
        insert(:publication, %{
          project: project,
          root_resource_id: container_revision.resource_id,
          published: nil
        })

      Enum.each(all_revisions, fn revision ->
        insert(:published_resource, %{
          publication: publication,
          resource: revision.resource,
          revision: revision,
          author: author
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/authoring/project/#{project.slug}/curriculum")

      render_click(view, "show_delete_modal", %{"slug" => target_page_revision.slug})

      assert_receive {:telemetry_event, [:oli, :adaptive, :dynamic_link, :delete_blocked],
                      %{count: 1}, metadata}

      assert metadata.project_id == project.id
      assert metadata.project_slug == project.slug
      assert metadata.target_resource_id == target_page_revision.resource_id
      assert metadata.reason == "inbound_links_present"
      assert metadata.source == "curriculum_delete_modal"

      results =
        view
        |> element("#not_empty_#{target_page_revision.slug}")
        |> render()
        |> Floki.parse_document!()
        |> Floki.find("li")
        |> Enum.map(&Floki.text/1)

      assert Enum.any?(results, fn text -> text =~ source_page_revision.title end)
      :telemetry.detach(handler)
    end

    test "reports iframe source context for adaptive iframe delete dependencies", %{conn: conn} do
      handler = attach_telemetry([:delete_blocked])
      author = insert(:author)
      project = insert(:project, authors: [author])
      adaptive_registration = Oli.Activities.get_registration_by_slug("oli_adaptive")

      source_page_revision =
        insert(:revision, %{
          slug: "iframe_source_page",
          title: "Iframe Source Page",
          resource_type_id: ResourceType.id_for_page(),
          author_id: author.id
        })

      target_page_revision =
        insert(:revision, %{
          slug: "iframe_target_page",
          title: "Iframe Target Page",
          resource_type_id: ResourceType.id_for_page(),
          author_id: author.id
        })

      adaptive_activity_revision =
        insert(:revision, %{
          title: "Adaptive Activity Iframe Dependency",
          resource_type_id: ResourceType.id_for_activity(),
          activity_type_id: adaptive_registration.id,
          author_id: author.id,
          content: %{
            "authoring" => %{
              "parts" => [
                %{
                  "type" => "janus-capi-iframe",
                  "sourceType" => "page",
                  "linkType" => "page",
                  "idref" => target_page_revision.resource_id,
                  "src" => "/course/link/iframe_target_page"
                }
              ]
            }
          }
        })

      source_page_revision =
        source_page_revision
        |> Ecto.Changeset.change(%{
          relates_to: [adaptive_activity_revision.resource_id],
          content: %{
            "model" => [
              %{
                "type" => "activity-reference",
                "activityTypeSlug" => "oli_adaptive",
                "activityId" => adaptive_activity_revision.slug,
                "id" => "adaptive-iframe-ref"
              }
            ]
          }
        })
        |> Oli.Repo.update!()

      container_revision =
        insert(:revision, %{
          objectives: %{},
          resource_type_id: ResourceType.id_for_container(),
          children: [source_page_revision.resource_id, target_page_revision.resource_id],
          content: %{},
          slug: "iframe_root_container",
          title: "Iframe Root Container",
          author_id: author.id
        })

      all_revisions = [
        source_page_revision,
        target_page_revision,
        adaptive_activity_revision,
        container_revision
      ]

      Enum.each(all_revisions, fn revision ->
        insert(:project_resource, %{project_id: project.id, resource_id: revision.resource_id})
      end)

      publication =
        insert(:publication, %{
          project: project,
          root_resource_id: container_revision.resource_id,
          published: nil
        })

      Enum.each(all_revisions, fn revision ->
        insert(:published_resource, %{
          publication: publication,
          resource: revision.resource,
          revision: revision,
          author: author
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/authoring/project/#{project.slug}/curriculum")

      render_click(view, "show_delete_modal", %{"slug" => target_page_revision.slug})

      assert_receive {:telemetry_event, [:oli, :adaptive, :dynamic_link, :delete_blocked],
                      %{count: 1}, metadata}

      assert metadata.project_id == project.id
      assert metadata.project_slug == project.slug
      assert metadata.target_resource_id == target_page_revision.resource_id
      assert metadata.reason == "inbound_links_present"
      assert metadata.source == "curriculum_delete_modal_iframe"

      results =
        view
        |> element("#not_empty_#{target_page_revision.slug}")
        |> render()
        |> Floki.parse_document!()
        |> Floki.find("li")
        |> Enum.map(&Floki.text/1)

      assert Enum.any?(results, fn text -> text =~ source_page_revision.title end)
      :telemetry.detach(handler)
    end
  end

  defp setup_session(%{conn: conn}) do
    map =
      Seeder.base_project_with_resource2()
      |> Seeder.add_adaptive_page()

    conn =
      Plug.Test.init_test_session(conn, lti_session: nil)
      |> log_in_author(map.author)

    {:ok,
     conn: conn,
     map: map,
     author: map.author,
     project: map.project,
     adaptive_page_revision: map.adaptive_page_revision,
     revision1: map.revision1,
     revision2: map.revision2,
     container: map.container.revision}
  end

  defp create_project(_) do
    author = insert(:author)

    project = insert(:project, authors: [author])

    page_revision =
      insert(:revision, %{
        objectives: %{"attached" => []},
        scoring_strategy_id: Oli.Resources.ScoringStrategy.get_id_by_type("average"),
        resource_type_id: Oli.Resources.ResourceType.id_for_page(),
        children: [],
        content: %{"model" => []},
        deleted: false,
        title: "Page 1",
        author_id: author.id
      })

    page_2_revision =
      insert(:revision, %{
        objectives: %{"attached" => []},
        scoring_strategy_id: Oli.Resources.ScoringStrategy.get_id_by_type("average"),
        resource_type_id: Oli.Resources.ResourceType.id_for_page(),
        children: [],
        content: %{"model" => []},
        deleted: false,
        title: "Page 2",
        author_id: author.id
      })

    unit_revision =
      insert(:revision, %{
        objectives: %{},
        resource_type_id: Oli.Resources.ResourceType.id_for_container(),
        children: [page_revision.resource_id],
        content: %{"model" => []},
        deleted: false,
        title: "The first unit",
        slug: "first_unit",
        author_id: author.id
      })

    container_revision =
      insert(:revision, %{
        objectives: %{},
        resource_type_id: Oli.Resources.ResourceType.id_for_container(),
        children: [unit_revision.resource_id, page_2_revision.resource_id],
        content: %{},
        deleted: false,
        slug: "root_container",
        title: "Root Container",
        author_id: author.id
      })

    all_revisions =
      [
        page_revision,
        page_2_revision,
        unit_revision,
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
        author: author
      })
    end)

    %{
      publication: publication,
      project: project,
      unit: unit_revision,
      page: page_revision,
      page_2: page_2_revision
    }
  end

  defp attach_telemetry(events) do
    handler_id = "adaptive-container-telemetry-test-#{System.unique_integer([:positive])}"
    parent = self()

    telemetry_events =
      Enum.map(events, fn event ->
        [:oli, :adaptive, :dynamic_link, event]
      end)

    :ok =
      :telemetry.attach_many(
        handler_id,
        telemetry_events,
        fn event_name, measurements, metadata, _config ->
          send(parent, {:telemetry_event, event_name, measurements, metadata})
        end,
        nil
      )

    handler_id
  end
end
