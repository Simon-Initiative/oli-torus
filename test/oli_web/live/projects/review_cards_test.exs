defmodule OliWeb.Projects.ReviewCardsTest do
  use OliWeb.ConnCase, async: true

  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Oli.Publishing
  alias Oli.Resources.ResourceType
  alias Oli.Seeder

  setup %{conn: conn} do
    %{project: project, author: author} = Seeder.base_project_with_resource2()
    %{conn: log_in_author(conn, author), project: project, author: author}
  end

  for {name, base_path} <- [
        {"workspace Review", "/workspaces/course_author"},
        {"legacy Review", "/authoring/project"}
      ] do
    describe "#{name}" do
      @describetag base_path: base_path

      test "asks to publish a project that was never published", context do
        view = open_review(context)

        assert has_element?(view, "#full-course-preview-status", "Publish to unlock")

        assert has_element?(
                 view,
                 "#full-course-preview p",
                 "Publish your project to enable full course preview."
               )

        assert_go_to_publish(view, context)
        refute has_element?(view, "#open-full-course-preview")
        refute has_element?(view, "#full-course-preview-draft-changes")
      end

      test "offers the preview of a published project without draft changes", context do
        version = publish(context)
        view = open_review(context)

        assert has_element?(view, "#full-course-preview-status", "Published #{version}")

        assert has_element?(
                 view,
                 "#full-course-preview p",
                 "Uses published #{version}. Draft edits do not appear here."
               )

        button = view |> element("button#open-full-course-preview") |> render()

        assert button =~ "Open full course preview"
        assert button =~ "(opens in a new tab)"
        assert button =~ "phx:template-preview-open"
        assert button =~ "/workspaces/course_author/#{context.project.slug}/full_course_preview"

        refute has_element?(view, "#full-course-preview-draft-changes")
        refute has_element?(view, "#go-to-publish")
      end

      test "shows how many draft changes the preview excludes", context do
        version = publish(context)
        add_draft_page(context)
        view = open_review(context)

        assert has_element?(view, "#full-course-preview-status", "Published #{version}")

        assert has_element?(
                 view,
                 "#full-course-preview-draft-changes",
                 "1 draft change is not included."
               )

        assert has_element?(view, "#open-full-course-preview")
        assert_go_to_publish(view, context)

        add_draft_page(context)

        assert context
               |> open_review()
               |> has_element?(
                 "#full-course-preview-draft-changes",
                 "2 draft changes are not included."
               )
      end

      test "labels each card with its heading and drops the working-content preview", context do
        view = open_review(context)

        for {id, title} <- [
              {"automated-review", "Automated Review"},
              {"full-course-preview", "Full Course Preview"}
            ] do
          assert has_element?(view, "section##{id}[aria-labelledby='#{id}-title']")
          assert has_element?(view, "h3##{id}-title", title)
        end

        refute has_element?(view, "a", "Preview Course")
      end

      test "keeps the automated review and its warnings working below the cards", context do
        version = publish(context)
        view = open_review(context)

        refute has_element?(view, ".review-link")

        view |> element("button#button-publish", "Run review") |> render_click()

        assert render(view) =~ "Last reviewed"
        warnings = warning_ids(view)
        assert length(warnings) > 1

        last = List.last(warnings)
        view |> element(".review-link[phx-value-warning='#{last}']") |> render_click()
        assert has_element?(view, ".review-card.active[id='#{last}']")

        view |> element("button[phx-click='dismiss']") |> render_click()
        assert warning_ids(view) == List.delete(warnings, last)

        view |> element("input#filter-pedagogy") |> render_click()
        assert length(warning_ids(view)) < length(warnings) - 1

        assert has_element?(view, "#full-course-preview-status", "Published #{version}")
      end
    end
  end

  defp open_review(%{conn: conn, base_path: base_path, project: project}) do
    {:ok, view, _html} = live(conn, "#{base_path}/#{project.slug}/review")
    view
  end

  defp assert_go_to_publish(view, %{base_path: base_path, project: project}) do
    assert has_element?(
             view,
             "a#go-to-publish[href='#{base_path}/#{project.slug}/publish']",
             "Go to Publish"
           )
  end

  defp publish(%{project: project, author: author}) do
    {:ok, publication} = Publishing.publish_project(project, "changes", author.id)
    "v#{publication.edition}.#{publication.major}.#{publication.minor}"
  end

  defp add_draft_page(%{project: project}) do
    revision = insert(:revision, resource_type_id: ResourceType.id_for_page())

    project.slug
    |> Publishing.project_working_publication()
    |> Publishing.upsert_published_resource(revision)
  end

  defp warning_ids(view) do
    view
    |> render()
    |> Floki.parse_document!()
    |> Floki.attribute(".review-link", "phx-value-warning")
  end
end
