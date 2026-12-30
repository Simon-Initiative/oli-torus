defmodule OliWeb.ResourceControllerTest do
  use OliWeb.ConnCase

  alias Oli.Authoring.Editing.PageEditor
  alias Oli.Authoring.Editing.ObjectiveEditor
  alias Oli.Repo

  setup [:project_seed]

  describe "edit" do
    test "renders resource editor", %{conn: conn, project: project, revision1: revision} do
      conn = get(conn, Routes.resource_path(conn, :edit, project.slug, revision.slug))

      assert html_response(conn, 200) =~
               "<div data-react-class=\"Components.PageEditor\" data-react-props=\""
    end

    test "enables A/B Test content when experiments are enabled for the project", %{
      conn: conn,
      project: project,
      revision1: revision
    } do
      assert project.experiments_enabled == false

      project
      |> Ecto.Changeset.change(experiments_enabled: true)
      |> Repo.update!()

      conn = get(conn, Routes.resource_path(conn, :edit, project.slug, revision.slug))

      html = html_response(conn, 200)

      assert html =~ "&quot;experimentsEnabled&quot;:true"
    end

    test "renders truncate title when page title is too long", %{
      conn: conn,
      project: project,
      revision1: revision
    } do
      conn = get(conn, Routes.resource_path(conn, :edit, project.slug, revision.slug))

      assert html_response(conn, 200) =~
               "<h3 class=\"truncate min-w-0\">\n      #{revision.title}"
    end

    test "renders truncate breadcrumbs when page title is too long", %{
      conn: conn,
      project: project,
      revision1: revision
    } do
      conn = get(conn, Routes.resource_path(conn, :edit, project.slug, revision.slug))

      assert html_response(conn, 200) =~
               "<li class=\"breadcrumb-item active truncate\" aria-current=\"page\">\n  #{revision.title}\n</li>"
    end

    test "renders adaptive editor", %{
      conn: conn,
      project: project,
      adaptive_page_revision: revision
    } do
      conn = get(conn, Routes.resource_path(conn, :edit, project.slug, revision.slug))

      assert html_response(conn, 200) =~
               "<div data-react-class=\"Components.Authoring\" data-react-props=\""
    end

    test "renders error when resource does not exist", %{conn: conn, project: project} do
      conn = get(conn, Routes.resource_path(conn, :edit, project.slug, "does_not_exist"))
      assert html_response(conn, 200) =~ "Not Found"
    end

    test "renders next page links", %{
      conn: conn,
      project: project,
      revision1: revision1,
      revision2: revision2
    } do
      conn = get(conn, Routes.resource_path(conn, :preview, project.slug, revision1.slug))

      assert html_response(conn, 200) =~
               "<a class=\"page-nav-link btn\" href=\"/authoring/project/#{project.slug}/preview/#{revision2.slug}\">"
    end

    test "renders prev page links", %{
      conn: conn,
      project: project,
      revision1: revision1,
      revision2: revision2
    } do
      conn = get(conn, Routes.resource_path(conn, :preview, project.slug, revision2.slug))

      assert html_response(conn, 200) =~
               "<a class=\"page-nav-link btn\" href=\"/authoring/project/#{project.slug}/preview/#{revision1.slug}\">"
    end
  end

  describe "update resource" do
    test "valid response on valid update", %{
      conn: conn,
      project: project,
      revision1: revision,
      author: author
    } do
      PageEditor.acquire_lock(project.slug, revision.slug, author.email)

      conn =
        put(
          conn,
          Routes.resource_path(conn, :update, project.slug, revision.slug, %{
            "update" => %{"title" => "new title"}
          })
        )

      assert %{"type" => "success"} = json_response(conn, 200)
    end

    test "error response on invalid update", %{conn: conn, project: project} do
      conn =
        put(
          conn,
          Routes.resource_path(conn, :update, project.slug, "does_not_exist", %{
            "update" => %{"title" => "new title"}
          })
        )

      assert response(conn, 404)
    end
  end

  describe "preview" do
    test "renders page-tagged objectives in Introduction and Summary", %{
      conn: conn,
      project: project,
      revision1: page,
      author: author
    } do
      {:ok, %{revision: objective}} =
        ObjectiveEditor.add_new(%{title: "Objective tagged only on the page"}, author, project)

      blocks =
        Enum.map(["introduction", "summary"], fn mode ->
          %{
            "type" => "learning_objectives",
            "id" => mode,
            "mode" => mode,
            "include_sub_objectives" => true,
            "learning_objectives" => []
          }
        end)

      {:ok, page} =
        Oli.Resources.update_revision(page, %{
          objectives: %{"attached" => [objective.resource_id]},
          content: %{"model" => blocks}
        })

      html =
        conn
        |> get(Routes.resource_path(conn, :preview, project.slug, page.slug))
        |> html_response(200)
        |> Floki.parse_document!()

      assert Floki.find(html, ".learning-objectives-element h2")
             |> Enum.map(&Floki.text/1) == [
               "Learning Objectives",
               "Learning Objective Summary"
             ]

      assert Floki.find(
               html,
               ".learning-objectives-element .learning-objectives-delivery__objective-title"
             )
             |> Enum.map(&Floki.text/1) == [objective.title, objective.title]

      refute Floki.text(html) =~ "Learning Objectives You're Applying"
    end

    test "renders an advanced lesson preview", %{
      conn: conn,
      project: project,
      adaptive_page_revision: adaptive_page_revision
    } do
      conn =
        get(conn, Routes.resource_path(conn, :preview, project.slug, adaptive_page_revision.slug))

      assert html_response(conn, 200) =~
               "<div data-react-class=\"Components.Delivery\" data-react-props=\""

      refute html_response(conn, 200) =~ "instructor-preview-header"
    end

    test "threads adaptive preview_sequence_id into advanced lesson preview props", %{
      conn: conn,
      project: project,
      adaptive_page_revision: adaptive_page_revision
    } do
      conn =
        get(
          conn,
          Routes.resource_path(conn, :preview, project.slug, adaptive_page_revision.slug, %{
            "preview_sequence_id" => "screen_sequence_123"
          })
        )

      html = html_response(conn, 200)

      assert html =~ "previewSequenceId"
      assert html =~ "screen_sequence_123"
    end

    test "renders page preview with next page links", %{
      conn: conn,
      project: project,
      revision1: revision1,
      revision2: revision2
    } do
      conn = get(conn, Routes.resource_path(conn, :preview, project.slug, revision1.slug))

      assert html_response(conn, 200) =~
               "<nav class=\"previous-next-nav d-flex flex-row\" aria-label=\"Page navigation\">"

      assert html_response(conn, 200) =~
               "<a class=\"page-nav-link btn\" href=\"/authoring/project/#{project.slug}/preview/#{revision2.slug}\">"

      assert html_response(conn, 200) =~ "<div class=\"nav-label\">Next</div>"
      assert html_response(conn, 200) =~ "<div class=\"nav-title\">#{revision2.title}</div>"
    end

    test "renders page preview with prev page links", %{
      conn: conn,
      project: project,
      revision1: revision1,
      revision2: revision2
    } do
      conn = get(conn, Routes.resource_path(conn, :preview, project.slug, revision2.slug))

      assert html_response(conn, 200) =~
               "<a class=\"page-nav-link btn\" href=\"/authoring/project/#{project.slug}/preview/#{revision1.slug}\">"

      assert html_response(conn, 200) =~ "<div class=\"nav-label\">Previous</div>"
      assert html_response(conn, 200) =~ "<div class=\"nav-title\">#{revision1.title}</div>"
    end

    test "renders a collaborative space placeholder only when the page has one configured", %{
      conn: conn,
      project: project,
      revision1: revision1
    } do
      html =
        conn
        |> get(Routes.resource_path(conn, :preview, project.slug, revision1.slug))
        |> html_response(200)

      refute html =~ "Collaborative spaces are not available in page preview."

      for status <- [:disabled, :archived] do
        {:ok, _revision} =
          Oli.Resources.update_revision(revision1, %{collab_space_config: %{status: status}})

        html =
          conn
          |> get(Routes.resource_path(conn, :preview, project.slug, revision1.slug))
          |> html_response(200)

        refute html =~ "Collaborative spaces are not available in page preview."
      end

      {:ok, _revision} =
        Oli.Resources.update_revision(revision1, %{collab_space_config: %{status: :enabled}})

      html =
        conn
        |> get(Routes.resource_path(conn, :preview, project.slug, revision1.slug))
        |> html_response(200)

      assert html =~ ~s|aria-label="Collaborative space"|
      assert html =~ "Collaborative spaces are not available in page preview."
    end

    test "renders page preview with hyperlink to another page", %{
      conn: conn,
      project: project,
      revision1: revision1,
      revision2: revision2
    } do
      {:ok, revision} =
        Oli.Resources.update_revision(revision1, %{
          content: create_hyperlink_content(revision2.slug)
        })

      conn = get(conn, Routes.resource_path(conn, :preview, project.slug, revision.slug))

      assert html_response(conn, 200) =~
               "<a class=\"internal-link\" href=\"/authoring/project/#{project.slug}/preview/#{revision2.slug}\">"
    end

    test "renders selection fulfillment errors", %{
      conn: conn,
      project: project,
      revision1: revision1
    } do
      {:ok, revision} =
        Oli.Resources.update_revision(revision1, %{
          content: %{
            "model" => [
              %{
                "type" => "selection",
                "count" => 1,
                "purpose" => "none",
                "logic" => %{
                  "conditions" => %{
                    "fact" => "tags",
                    "operator" => "contains",
                    "value" => "not-a-list"
                  }
                },
                "id" => "broken-selection"
              }
            ]
          }
        })

      conn = get(conn, Routes.resource_path(conn, :preview, project.slug, revision.slug))
      html = html_response(conn, 200)

      assert html =~ "Activity bank selection issues detected"
      assert html =~ "Selection #1 failed to fulfill: invalid expression"
    end

    test "renders error when resource does not exist", %{conn: conn, project: project} do
      conn = get(conn, Routes.resource_path(conn, :preview, project.slug, "does_not_exist"))
      assert html_response(conn, 200) =~ "Not Found"
    end

    test "redirects to first resource if no revision slug is given", %{
      conn: conn,
      project: project,
      revision1: revision1
    } do
      conn = get(conn, Routes.resource_path(conn, :preview, project.slug))

      assert html_response(conn, 302) =~
               Routes.resource_path(conn, :preview, project.slug, revision1.slug)
    end
  end

  def project_seed(%{conn: conn}) do
    seeds =
      Oli.Seeder.base_project_with_resource2()
      |> Oli.Seeder.add_adaptive_page()

    conn =
      log_in_author(
        conn,
        seeds.author
      )

    {:ok, Map.merge(%{conn: conn}, seeds)}
  end
end
