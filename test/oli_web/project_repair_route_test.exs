defmodule OliWeb.ProjectRepairRouteTest do
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Oli.Accounts.SystemRole
  alias Oli.Publishing.AuthoringResolver
  alias Oli.Seeder

  @moduletag capture_log: true

  setup do
    # Use a real seeded authoring project so the LiveView mount exercises the
    # normal workspace project assignment hooks and the read-only analysis path.
    seed = Seeder.base_project_with_resource2()

    system_admin =
      author_fixture(%{system_role_id: SystemRole.role_id().system_admin})

    {:ok, Map.put(seed, :system_admin, system_admin)}
  end

  describe "system-admin project repair route" do
    test "allows a system admin to mount the project-scoped tool", %{
      conn: conn,
      project: project,
      system_admin: system_admin
    } do
      conn = log_in_author(conn, system_admin)

      {:ok, view, html} = live(conn, repair_tool_path(project.slug))
      html = html <> render_async(view, 5_000)

      assert html =~ "Project Repair Tool"
      assert has_element?(view, "h2", "Current analysis")
      assert has_element?(view, "h3", "Basic pages scanned")
      assert has_element?(view, "h3", "Pages with repairable shared activities")

      assert has_element?(
               view,
               "[aria-labelledby='deleted-activity-heading'] .alert-success",
               "No referenced deleted activities were found in Basic pages."
             )
    end

    test "deleted-only repair is available and shows restored count", %{conn: conn} = seed do
      activity =
        Seeder.create_activity(
          %{title: "Deleted activity"},
          seed.publication,
          seed.project,
          seed.author
        )

      {:ok, _} =
        Oli.Publishing.ChangeTracker.track_revision(seed.project.slug, activity.revision, %{
          deleted: true
        })

      Seeder.create_page(
        "Deleted reference page",
        seed.publication,
        seed.project,
        seed.author,
        activity_reference_content(activity.resource.id)
      )

      conn = log_in_author(conn, seed.system_admin)
      {:ok, view, _} = live(conn, repair_tool_path(seed.project.slug))
      html = render_async(view, 5_000)
      assert html =~ "References to deleted activities"
      assert html =~ "1 distinct deleted activity"
      assert html =~ "1 page/activity reference across 1 Basic page."
      assert html =~ "0 of these activities are also shared"
      refute has_element?(view, "[aria-labelledby='deleted-activity-heading'] .alert-success")
      assert has_element?(view, "#project-repair-show-confirmation")
      view |> element("#project-repair-show-confirmation") |> render_click()
      assert render(view) =~ "This will restore 1 deleted activity"

      # The analysis and the confirmation record nothing
      assert audit_events(:authoring_activity_restored, project_id: seed.project.id) == []

      view |> element("#project-repair-confirm-make-changes") |> render_click()
      html = render_async(view, 5_000)
      assert html =~ "Repair completed"
      assert html =~ "Restored 1 deleted activity"
      assert has_element?(view, "[aria-labelledby='deleted-activity-heading'] .alert-success")
      refute AuthoringResolver.from_resource_id(seed.project.slug, activity.resource.id).deleted

      event =
        assert_audited(:authoring_activity_restored,
          project_id: seed.project.id,
          actor: seed.system_admin,
          source: :ui
        )

      assert event.resource_id == activity.resource.id
      assert event.details == %{"reason" => "repair"}
    end

    test "requires confirmation before invoking repair and renders the async result", %{
      author: author,
      conn: conn,
      project: project,
      publication: publication,
      system_admin: system_admin
    } do
      # Build the smallest repairable project shape through real authoring seed
      # helpers: two Basic pages reference one resolvable activity. The route test
      # then proves the Phase 5 LiveView wiring reaches the already-covered context
      # repair path without trusting client-supplied ids.
      activity =
        Seeder.create_activity(%{title: "Shared activity"}, publication, project, author)

      Seeder.create_page(
        "Shared page one",
        publication,
        project,
        author,
        activity_reference_content(activity.resource.id)
      )

      Seeder.create_page(
        "Shared page two",
        publication,
        project,
        author,
        activity_reference_content(activity.resource.id)
      )

      conn = log_in_author(conn, system_admin)

      {:ok, view, _html} = live(conn, repair_tool_path(project.slug))
      html = render_async(view, 5_000)

      assert html =~ "Repair activity references"
      refute html =~ "Confirm activity repair"

      # AC-002/AC-015: confirmation is enforced by the server handler, not only by
      # the button visibility. A forged direct event before confirmation is ignored.
      html = render_click(view, "make_changes", %{})
      refute html =~ "Repair completed"
      assert audit_events(:authoring_content_replaced, project_id: project.id) == []

      assert {:ok, unrepaired_report} =
               Oli.Authoring.ProjectRepair.analyze_project(project, system_admin)

      assert unrepaired_report.summary.repairable_shared_activity_resource_count == 1

      view
      |> element("#project-repair-show-confirmation")
      |> render_click()

      assert has_element?(view, "#project-repair-confirmation")
      assert render(view) =~ "1 shared activity group affecting 2 Basic pages."

      view
      |> element("#project-repair-confirm-make-changes")
      |> render_click()

      html = render_async(view, 10_000)

      assert html =~ "Repair completed"
      assert html =~ "updated 1 page and cloned 1 activity"

      event =
        assert_audited(:authoring_content_replaced,
          project_id: project.id,
          actor: system_admin,
          source: :ui
        )

      assert event.details["reason"] == "repair"
      assert event.details["remapped_activity_count"] == 1

      assert {:ok, report} =
               Oli.Authoring.ProjectRepair.analyze_project(project, system_admin)

      assert report.summary.repairable_shared_activity_resource_count == 0
      assert AuthoringResolver.from_resource_id(project.slug, activity.resource.id)
    end

    test "shows a page failure and leaves the page unchanged when its audit event cannot be written",
         %{
           author: author,
           conn: conn,
           project: project,
           publication: publication,
           system_admin: system_admin
         } do
      activity =
        Seeder.create_activity(%{title: "Shared activity"}, publication, project, author)

      pages =
        for title <- ["Shared page one", "Shared page two"] do
          Seeder.create_page(
            title,
            publication,
            project,
            author,
            activity_reference_content(activity.resource.id)
          )
        end

      conn = log_in_author(conn, system_admin)
      {:ok, view, _html} = live(conn, repair_tool_path(project.slug))
      render_async(view, 5_000)

      view |> element("#project-repair-show-confirmation") |> render_click()
      reject_audit_inserts()
      view |> element("#project-repair-confirm-make-changes") |> render_click()
      html = render_async(view, 10_000)

      assert html =~ "Repair failed"
      assert html =~ "updated 0 pages and cloned 0 activities"

      [failed_page_id] =
        Regex.run(~r/Reason: page update failed; page resource id: (\d+)/, html,
          capture: :all_but_first
        )

      assert String.to_integer(failed_page_id) in Enum.map(pages, & &1.resource.id)

      for %{resource: resource, revision: revision} <- pages do
        assert AuthoringResolver.from_resource_id(project.slug, resource.id).content ==
                 revision.content
      end
    end

    test "keeps full shared page count visible when the display list is truncated", %{
      author: author,
      conn: conn,
      project: project,
      publication: publication,
      system_admin: system_admin
    } do
      activity =
        Seeder.create_activity(%{title: "Large shared activity"}, publication, project, author)

      # The LiveView caps per-group page links at 100 to bound diffs, but AC-012
      # still requires the actual page count to remain visible for the group.
      for index <- 1..101 do
        Seeder.create_page(
          "Large shared page #{index}",
          publication,
          project,
          author,
          activity_reference_content(activity.resource.id)
        )
      end

      conn = log_in_author(conn, system_admin)

      {:ok, view, _html} = live(conn, repair_tool_path(project.slug))
      html = render_async(view, 5_000)

      assert html =~ "Referenced by 101 Basic pages"
      assert html =~ "Showing the first 100"
    end

    test "redirects a non-system-admin author before the LiveView mounts", %{
      conn: conn,
      project: project
    } do
      # A normal author may be able to access ordinary project authoring routes,
      # but this repair tool is intentionally gated by the stricter system-admin
      # pipeline before project analysis can run.
      conn = log_in_author(conn, author_fixture())

      assert {:error,
              {:redirect,
               %{
                 flash: %{"error" => "You must be a system admin to access this page."},
                 to: "/workspaces/course_author"
               }}} = live(conn, repair_tool_path(project.slug))
    end
  end

  defp repair_tool_path(project_slug),
    do: ~p"/workspaces/course_author/#{project_slug}/repair_tool"

  defp activity_reference_content(activity_resource_id) do
    %{
      "model" => [
        %{
          "id" => "route-test-group",
          "type" => "group",
          "children" => [
            %{
              "id" => "route-test-activity-reference",
              "type" => "activity-reference",
              "activity_id" => activity_resource_id,
              "children" => []
            }
          ]
        }
      ]
    }
  end
end
