defmodule OliWeb.ActivityBankControllerTest do
  use OliWeb.ConnCase

  import Oli.Factory

  setup [:project_seed]

  describe "index" do
    test "can launch activity bank editor", %{conn: conn, project: project} do
      conn = get(conn, Routes.activity_bank_path(conn, :index, project.slug))

      assert html_response(conn, 200) =~
               "<div data-react-class=\"Components.ActivityBank\" data-react-props=\""
    end

    test "shows revision history link for admin users", %{conn: conn, project: project} do
      admin_author =
        insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)

      conn = conn |> log_in_author(admin_author)
      conn = get(conn, Routes.activity_bank_path(conn, :index, project.slug))

      assert html_response(conn, 200) =~ ~s[&quot;revisionHistoryLink&quot;:true]
    end

    test "does not show revision history link for non-admin users", %{
      conn: conn,
      project: project
    } do
      conn = get(conn, Routes.activity_bank_path(conn, :index, project.slug))

      assert html_response(conn, 200) =~ ~s[&quot;revisionHistoryLink&quot;:false]
    end

    test "returns not found for non-existent project", %{conn: conn} do
      conn = get(conn, Routes.activity_bank_path(conn, :index, "non-existent-project"))

      assert response(conn, 302)
    end
  end

  describe "question_preview" do
    setup [:banked_activity]

    test "renders only the selected banked question in a standalone preview", %{
      conn: conn,
      project: project,
      publication: publication,
      author: author,
      banked: banked
    } do
      %{revision: other_banked} =
        create_activity(
          %{scope: :banked, title: "Other banked question"},
          publication,
          project,
          author
        )

      conn = get(conn, question_preview_path(project, banked.resource_id))
      document = conn |> html_response(200) |> Floki.parse_document!()

      assert Floki.attribute(document, "html", "class") == ["delivery"]
      assert Floki.find(document, ".workspace") == []
      assert [banner] = Floki.find(document, "header#bank-question-preview-banner")
      assert Floki.attribute(banner, "aria-labelledby") == ["bank-question-preview-heading"]
      assert Floki.attribute(banner, "data-activity-id") == ["#{banked.resource_id}"]

      assert [heading] = Floki.find(document, "h1#bank-question-preview-heading")
      assert String.trim(Floki.text(heading)) == "Student Preview: Banked question"
      assert Floki.attribute(heading, "tabindex") == ["-1"]

      assert [exit] = Floki.find(document, "a#bank-question-preview-exit")
      assert Floki.text(exit) =~ "Exit preview"
      assert [_icon] = Floki.find(exit, ~s(span[aria-hidden="true"] svg))

      assert Floki.attribute(exit, "href") ==
               ["/workspaces/course_author/#{project.slug}/activity_bank"]

      assert [activity] = Floki.find(document, "#eventIntercept .activity-container")
      assert Floki.attribute(activity, "id") == ["activity-#{banked.resource_id}"]
      assert Floki.attribute(activity, "mode") == ["author_preview"]

      assert Floki.find(document, "#activity-#{other_banked.resource_id}") == []
      assert Floki.find(document, "#header") == []
      assert Floki.find(document, "[data-react-class='Components.ActivityBank']") == []
    end

    test "does not persist any authoring or delivery state", %{
      conn: conn,
      project: project,
      banked: banked
    } do
      counts = fn ->
        Enum.map(
          [
            Oli.Resources.Revision,
            Oli.Resources.Resource,
            Oli.Publishing.Publications.Publication,
            Oli.Publishing.PublishedResource,
            Oli.Delivery.Sections.Section,
            Oli.Delivery.Sections.Enrollment,
            Oli.Delivery.Attempts.Core.ResourceAccess,
            Oli.Delivery.Attempts.Core.ActivityAttempt
          ],
          &Oli.Repo.aggregate(&1, :count)
        )
      end

      before = counts.()
      revision_before = Oli.Repo.get!(Oli.Resources.Revision, banked.id)

      conn = get(conn, question_preview_path(project, banked.resource_id))
      assert html_response(conn, 200)

      assert counts.() == before
      assert Oli.Repo.get!(Oli.Resources.Revision, banked.id) == revision_before
    end

    test "redirects authors without access to the project", %{
      conn: conn,
      project: project,
      banked: banked
    } do
      conn =
        conn
        |> log_in_author(insert(:author))
        |> get(question_preview_path(project, banked.resource_id))

      assert redirected_to(conn) == "/workspaces/course_author"
    end

    test "redirects unauthenticated requests to log in", %{project: project, banked: banked} do
      conn = get(build_conn(), question_preview_path(project, banked.resource_id))

      assert redirected_to(conn) =~ "/authors/log_in"
    end

    test "redirects when the project does not exist", %{conn: conn, banked: banked} do
      conn = get(conn, "/authoring/project/missing-project/bank/preview/#{banked.resource_id}")

      assert redirected_to(conn) == "/workspaces/course_author"
    end

    test "renders not found without content for forged, missing, or non-banked activities", %{
      conn: conn,
      project: project,
      publication: publication,
      author: author
    } do
      %{revision: embedded} =
        create_activity(
          %{scope: :embedded, title: "Embedded secret"},
          publication,
          project,
          author
        )

      %{revision: deleted} =
        create_activity(
          %{scope: :banked, deleted: true, title: "Deleted secret"},
          publication,
          project,
          author
        )

      other = Oli.Seeder.base_project_with_resource2()

      %{revision: other_project_banked} =
        create_activity(
          %{scope: :banked, title: "Other project secret"},
          other.publication,
          other.project,
          other.author
        )

      for activity_id <- [
            "#{embedded.resource_id}",
            "#{deleted.resource_id}",
            "#{other_project_banked.resource_id}",
            "999999999",
            "9223372036854775808",
            "not-an-id"
          ] do
        html = conn |> get(question_preview_path(project, activity_id)) |> html_response(200)

        assert html =~ "Not Found"
        refute html =~ "bank-question-preview-banner"
        refute html =~ "secret"
      end
    end
  end

  defp question_preview_path(project, activity_id),
    do: "/authoring/project/#{project.slug}/bank/preview/#{activity_id}"

  defp banked_activity(%{project: project, publication: publication, author: author}) do
    %{revision: banked} =
      create_activity(%{scope: :banked, title: "Banked question"}, publication, project, author)

    {:ok, banked: banked}
  end

  defp create_activity(attrs, publication, project, author) do
    Oli.Seeder.create_activity(
      Map.merge(%{content: activity_model()}, attrs),
      publication,
      project,
      author
    )
  end

  defp activity_model do
    %{
      "stem" => %{"content" => [%{"type" => "p", "children" => [%{"text" => "Question"}]}]},
      "choices" => [],
      "authoring" => %{
        "parts" => [%{"id" => "1", "responses" => [], "hints" => [], "scoringStrategy" => "best"}],
        "transformations" => [],
        "previewText" => "Question"
      }
    }
  end

  def project_seed(%{conn: conn}) do
    map = Oli.Seeder.base_project_with_resource2()

    conn =
      log_in_author(
        conn,
        map.author
      )

    {:ok, Map.merge(%{conn: conn}, map)}
  end
end
