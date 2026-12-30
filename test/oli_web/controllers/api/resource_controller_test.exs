defmodule OliWeb.Api.ResourceControllerTest do
  use OliWeb.ConnCase

  import Oli.Factory

  alias Oli.Resources
  alias Oli.Authoring.Editing.ResourceEditor
  alias Oli.Publishing
  alias Oli.Utils.Time

  describe "GET /api/v1/project/:project/link" do
    setup [:author_conn, :create_project_with_pages]

    test "returns pages with numbering_index sorted by curriculum order", %{
      conn: conn,
      project: project,
      page_1: page_1,
      page_2: page_2,
      page_3: page_3,
      orphan_page: orphan_page
    } do
      conn =
        get(
          conn,
          "/api/v1/project/#{project.slug}/link"
        )

      assert %{"type" => "success", "pages" => pages} = json_response(conn, 200)

      # Verify all pages have numbering_index
      assert Enum.all?(pages, &Map.has_key?(&1, "numbering_index"))

      # Extract numbering indices and verify they're in order
      numbering_indices =
        pages
        |> Enum.map(& &1["numbering_index"])
        |> Enum.reject(&is_nil/1)

      # Verify pages are sorted by numbering_index (curriculum order)
      assert numbering_indices == Enum.sort(numbering_indices)

      # Verify pages are in the response
      page_titles = Enum.map(pages, & &1["title"])
      assert page_1.title in page_titles
      assert page_2.title in page_titles
      assert page_3.title in page_titles
      assert orphan_page.title in page_titles
    end

    test "returns only hierarchy pages from hierarchy link endpoint", %{
      conn: conn,
      project: project,
      page_1: page_1,
      page_2: page_2,
      page_3: page_3,
      orphan_page: orphan_page
    } do
      conn =
        get(
          conn,
          "/api/v1/project/#{project.slug}/link/hierarchy"
        )

      assert %{"type" => "success", "pages" => pages} = json_response(conn, 200)

      page_titles = Enum.map(pages, & &1["title"])
      page_ids = Enum.map(pages, & &1["id"])

      assert page_1.title in page_titles
      assert page_2.title in page_titles
      assert page_3.title in page_titles
      refute orphan_page.title in page_titles

      assert page_1.resource_id in page_ids
      assert page_2.resource_id in page_ids
      assert page_3.resource_id in page_ids
      refute orphan_page.resource_id in page_ids
    end

    test "returns 404 when project does not exist", %{conn: conn} do
      conn =
        get(
          conn,
          "/api/v1/project/non-existent-project/link"
        )

      assert response(conn, 404)
    end

    test "returns 403 when the author cannot access the project", %{conn: conn} do
      other_project = insert(:project)

      conn =
        get(
          conn,
          "/api/v1/project/#{other_project.slug}/link"
        )

      assert response(conn, 403)
    end
  end

  describe "GET /api/v1/project/:project/resource/:resource/learning_objectives" do
    setup [:author_conn]

    test "returns page- and activity-tagged objectives before the page contains the element", %{
      conn: conn
    } do
      %{project: project, resources: resources, revisions: revisions} =
        create_full_project_with_objectives()

      author = hd(project.authors)

      {:ok, _} =
        Resources.update_revision(revisions.page_revision_2, %{
          author_id: author.id,
          activity_refs: [resources.act_resource_y.id]
        })

      conn =
        conn
        |> log_in_author(author)
        |> get(
          "/api/v1/project/#{project.slug}/resource/#{revisions.page_revision_2.slug}/learning_objectives"
        )

      assert %{"type" => "success", "learningObjectives" => learning_objectives} =
               json_response(conn, 200)

      assert Enum.map(learning_objectives, & &1["resource_id"]) == [
               resources.obj_resource_b.id,
               resources.obj_resource_c.id,
               resources.obj_resource_c1.id
             ]
    end

    test "returns 403 when the author cannot access the project", %{conn: conn} do
      %{project: other_project, revisions: revisions} = create_full_project_with_objectives()

      conn =
        get(
          conn,
          "/api/v1/project/#{other_project.slug}/resource/#{revisions.page_revision_2.slug}/learning_objectives"
        )

      assert response(conn, 403)
    end
  end

  describe "PUT /api/v1/project/:project/resource/:resource" do
    setup [:author_conn, :create_project_with_pages]

    test "returns forbidden when adding a content element for a disabled project feature", %{
      author: author,
      conn: conn,
      project: project,
      page_1: page
    } do
      {:ok, project} =
        Oli.TestHelpers.update_project_fixture(project, %{
          alternatives_enabled: false,
          experiments_enabled: true
        })

      {:ok, alternatives_group} =
        ResourceEditor.create(
          project.slug,
          author,
          Oli.Resources.ResourceType.id_for_alternatives(),
          %{
            title: "Alternatives Group",
            content: %{"options" => [], "strategy" => "user_section_preference"}
          }
        )

      project.slug
      |> Publishing.project_working_publication()
      |> then(&Publishing.get_published_resource!(&1.id, page.resource_id))
      |> Publishing.update_published_resource(%{
        lock_updated_at: Time.now(),
        locked_by_id: author.id
      })

      conn =
        put(conn, "/api/v1/project/#{project.slug}/resource/#{page.slug}", %{
          "update" => %{
            "content" => %{
              "version" => "0.1.0",
              "model" => [
                %{
                  "type" => "alternatives",
                  "id" => "new-alternatives",
                  "alternatives_id" => alternatives_group.resource_id,
                  "children" => []
                }
              ]
            }
          }
        })

      assert response(conn, 403) == "alternatives authoring is not enabled for this project"
      assert audit_events(:authoring_settings_changed, project_id: project.id) == []
    end

    test "records the page settings an editor save changes for the author", %{
      author: author,
      conn: conn,
      project: project,
      page_1: page
    } do
      project.slug
      |> Publishing.project_working_publication()
      |> then(&Publishing.get_published_resource!(&1.id, page.resource_id))
      |> Publishing.update_published_resource(%{
        lock_updated_at: Time.now(),
        locked_by_id: author.id
      })

      conn =
        put(conn, "/api/v1/project/#{project.slug}/resource/#{page.slug}", %{
          "update" => %{"title" => "Renamed Page", "releaseLock" => false}
        })

      assert %{"type" => "success"} = json_response(conn, 200)

      event =
        assert_audited(:authoring_settings_changed,
          project_id: project.id,
          actor: author,
          source: :api
        )

      assert event.resource_id == page.resource_id

      assert event.changes["title"] == %{
               "operation" => "set",
               "before" => "First Page",
               "after" => "Renamed Page"
             }
    end
  end

  describe "update/2 with protected fields" do
    setup [:author_conn, :create_project_with_pages]

    test "rejects a save that sets a page's children", %{
      conn: conn,
      project: project,
      page_1: page
    } do
      conn =
        put(conn, "/api/v1/project/#{project.slug}/resource/#{page.slug}", %{
          "update" => %{"children" => [], "releaseLock" => false}
        })

      assert response(conn, 400) == "the update includes fields that cannot be changed"
    end
  end

  describe "create_objective/2" do
    setup [:author_conn]

    # The action has no route; it is called directly to cover its audit event.
    test "records the created objective for the author", %{conn: conn, author: author} do
      {:ok, %{project: project}} = create_project_fixture("Objectives", author)

      conn =
        conn
        |> Plug.Conn.assign(:current_author, author)
        |> OliWeb.Api.ResourceController.create_objective(%{
          "project_id" => project.slug,
          "title" => "Explain diffusion"
        })

      assert %{"type" => "success"} = json_response(conn, 200)

      event =
        assert_audited(:learning_objectives_changed,
          project_id: project.id,
          actor: author,
          source: :api
        )

      assert event.changes["title"]["after"] == "Explain diffusion"
    end
  end

  defp create_project_with_pages(%{author: author}) do
    project = insert(:project, authors: [author])

    # Create pages first
    page_1_resource = insert(:resource)

    page_1_revision =
      insert(:revision,
        resource: page_1_resource,
        title: "First Page",
        resource_type_id: Oli.Resources.ResourceType.id_for_page(),
        deleted: false
      )

    page_2_resource = insert(:resource)

    page_2_revision =
      insert(:revision,
        resource: page_2_resource,
        title: "Second Page",
        resource_type_id: Oli.Resources.ResourceType.id_for_page(),
        deleted: false
      )

    page_3_resource = insert(:resource)

    page_3_revision =
      insert(:revision,
        resource: page_3_resource,
        title: "Third Page",
        resource_type_id: Oli.Resources.ResourceType.id_for_page(),
        deleted: false
      )

    orphan_page_resource = insert(:resource)

    orphan_page_revision =
      insert(:revision,
        resource: orphan_page_resource,
        title: "Orphan Page",
        resource_type_id: Oli.Resources.ResourceType.id_for_page(),
        deleted: false
      )

    # Create root container with pages as children
    container_resource = insert(:resource)

    container_revision =
      insert(:revision,
        resource: container_resource,
        resource_type_id: Oli.Resources.ResourceType.id_for_container(),
        children: [page_1_resource.id, page_2_resource.id, page_3_resource.id],
        deleted: false
      )

    # Create publication with root container
    publication =
      insert(:publication,
        project: project,
        published: nil,
        root_resource_id: container_resource.id
      )

    # Publish all resources - container first
    insert(:published_resource,
      publication: publication,
      resource: container_resource,
      revision: container_revision
    )

    insert(:published_resource,
      publication: publication,
      resource: page_1_resource,
      revision: page_1_revision
    )

    insert(:published_resource,
      publication: publication,
      resource: page_2_resource,
      revision: page_2_revision
    )

    insert(:published_resource,
      publication: publication,
      resource: page_3_resource,
      revision: page_3_revision
    )

    insert(:published_resource,
      publication: publication,
      resource: orphan_page_resource,
      revision: orphan_page_revision
    )

    # Associate resources to project
    insert(:project_resource, project_id: project.id, resource_id: container_resource.id)
    insert(:project_resource, project_id: project.id, resource_id: page_1_resource.id)
    insert(:project_resource, project_id: project.id, resource_id: page_2_resource.id)
    insert(:project_resource, project_id: project.id, resource_id: page_3_resource.id)
    insert(:project_resource, project_id: project.id, resource_id: orphan_page_resource.id)

    %{
      project: project,
      page_1: page_1_revision,
      page_2: page_2_revision,
      page_3: page_3_revision,
      orphan_page: orphan_page_revision
    }
  end
end
