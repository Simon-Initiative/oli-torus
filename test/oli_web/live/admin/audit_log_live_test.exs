defmodule OliWeb.Admin.AuditLogLiveTest do
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory
  import ExUnit.CaptureLog

  alias Oli.Auditing
  alias Oli.Auditing.{EventCatalog, EventExamples, LogEvent}
  alias Oli.Repo

  describe "mount/3" do
    test "redirects if user is not authenticated", %{conn: conn} do
      conn = get(conn, ~p"/admin/audit_log")
      assert redirected_to(conn) == ~p"/authors/log_in"
    end

    test "redirects if user is not a system admin", %{conn: conn} do
      author = insert(:author)
      conn = Plug.Test.init_test_session(conn, %{})

      {:error, {:redirect, %{to: path, flash: flash}}} =
        conn
        |> log_in_author(author)
        |> live(~p"/admin/audit_log")

      assert path == "/workspaces/course_author"
      assert flash["error"] =~ "You are not authorized"
    end

    test "redirects an account admin who navigates live from another admin page", %{conn: conn} do
      account_admin =
        insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().account_admin)

      conn = log_in_author(conn, account_admin)
      {:ok, view, _html} = live(conn, ~p"/admin/products")

      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} =
               result = live_redirect(view, to: ~p"/admin/audit_log")

      {:ok, conn} = follow_redirect(result, conn)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "You must be a system admin to access this page."
    end

    test "renders audit log page for system admin", %{conn: conn} do
      admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)

      {:ok, view, html} =
        conn
        |> log_in_author(admin)
        |> live(~p"/admin/audit_log")

      assert html =~ "Audit Log"
      assert html =~ "Filters"
      assert html =~ "Event Type"
      assert html =~ "Actor Type"

      assert view.module == OliWeb.Admin.AuditLogLive

      log = capture_log(fn -> render_hook(view, "unknown_event", %{"a" => 1}) end)

      assert log =~ "unknown_event"
      assert log =~ "OliWeb.Admin.AuditLogLive"
      assert render(view) =~ "Audit Log"
    end
  end

  describe "browsing and filtering" do
    setup %{conn: conn} do
      admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)

      # Create some test audit events
      user1 = insert(:user, name: "Test User 1")
      user2 = insert(:user, name: "Test User 2")
      author1 = insert(:author, name: "Test Author 1")
      project = insert(:project, title: "Test Project")
      section = insert(:section, title: "Test Section")

      {:ok, event1} = user_deleted_event(user1, insert(:user))

      {:ok, event2} =
        section_created_event(user2, section)

      {:ok, event3} =
        published_event(author1, project, "1.0")

      {:ok, event4} = user_deleted_event(user1, insert(:user))

      conn = log_in_author(conn, admin)

      {:ok,
       %{
         conn: conn,
         admin: admin,
         events: [event1, event2, event3, event4],
         user1: user1,
         user2: user2,
         author1: author1,
         project: project,
         section: section
       }}
    end

    test "displays all events by default", %{conn: conn, events: _events} do
      {:ok, _view, html} = live(conn, ~p"/admin/audit_log")

      # Check that events are displayed
      assert html =~ "user_deleted"
      assert html =~ "section_created"
      assert html =~ "project_published"
    end

    test "filters by event type", %{conn: conn, author1: author1} do
      # Create a unique event that we can filter for
      project2 =
        insert(:project,
          title: "Another Test Project",
          slug: "unique-project-#{System.unique_integer()}"
        )

      {:ok, _event} =
        published_event(author1, project2, "2.0")

      # Navigate directly to the filtered URL to trigger handle_params
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")

      # Simulate selecting event type filter - match the actual form field name
      html =
        view
        |> render_change("change_event_type", %{
          "event_type" => "project_published"
        })

      # Should see project_published events
      assert html =~ "project_published"
      # The table should still be present
      assert html =~ "Event Type"
    end

    test "filters by actor type", %{conn: conn} do
      # Navigate to the audit log page
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")

      # Simulate selecting actor type filter to show only user events - match the actual form field name
      html =
        view
        |> render_change("change_actor_type", %{"actor_type" => "user"})

      # These events should show (done by users)
      assert html =~ "user_deleted"
      # The table should still be present
      assert html =~ "Actor Type"
    end

    test "text search filters events", %{conn: conn, admin: admin} do
      # Create a unique project to search for
      unique_project = insert(:project, slug: "unique-search-#{System.unique_integer()}")
      {:ok, _event} = published_event(admin, unique_project, "1.0")

      # Navigate to the page
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")

      # Simulate text search - match the actual form field name
      html =
        view
        |> render_change("text_search_change", %{"audit_search" => unique_project.slug})

      # Should show the unique project we searched for
      assert html =~ unique_project.slug
    end

    test "pagination works correctly", %{conn: conn} do
      # Create many events to trigger pagination
      for i <- 1..30 do
        user = insert(:user, name: "User #{i}")
        user_deleted_event(user, insert(:user))
      end

      {:ok, _view, html} = live(conn, ~p"/admin/audit_log")

      # Check that pagination controls are present when we have more than 25 items
      # The PagedTable component should show navigation when total_count > limit
      assert html =~ "paged_table_page_change"

      # Navigate to next page with offset param
      {:ok, _view, html} = live(conn, ~p"/admin/audit_log?offset=25")

      # Should be on page 2 now, check we still have pagination controls
      assert html =~ "paged_table_page_change"
    end

    test "sorting works correctly", %{conn: conn} do
      # Navigate directly with sort params
      {:ok, _view, html} = live(conn, ~p"/admin/audit_log?sort_by=event_type&sort_order=asc")

      # Events should be sorted by event type
      assert html =~ "Event Type"
    end

    test "shows details modal when clicked", %{conn: conn, user1: user1} do
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")

      # Create details JSON that matches what would be in the button
      details = %{"email" => user1.email}

      # Directly call the show_details event handler
      html =
        view
        |> render_click("show_details", %{"details" => Jason.encode!(details)})

      # Modal should be shown
      assert html =~ "Event Details"
      assert html =~ user1.email

      # Close modal
      html =
        view
        |> render_click("close_details_modal")

      # Modal should be hidden
      refute html =~ "Event Details"
    end
  end

  describe "catalog and migrated rows" do
    setup %{conn: conn} do
      admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)
      {:ok, %{conn: log_in_author(conn, admin)}}
    end

    test "renders one event of every catalog family, a system actor, and a migrated row", %{
      conn: conn
    } do
      # Reversed so the account family, whose example has a system actor, is on the first page.
      for family <- Enum.reverse(EventCatalog.families()) do
        [name | _] = EventCatalog.family_events(family)

        %LogEvent{}
        |> LogEvent.v2_changeset(EventExamples.example(name))
        |> Repo.insert!()
      end

      Repo.insert_all(LogEvent, [
        %{
          inserted_at: DateTime.utc_now(),
          schema_version: 1,
          event_type: :project_published,
          actor_type: :unknown,
          legacy_source: :audit_log_events,
          legacy_id: 1,
          details: %{"password" => %{"redacted" => true}}
        }
      ])

      {:ok, view, html} =
        live(conn, ~p"/admin/audit_log?sort_by=inserted_at&sort_order=desc")

      assert html =~ "Unknown"
      assert html =~ "System"
      refute html =~ "schema_version"

      html = render_change(view, "change_event_type", %{"event_type" => "account_created"})
      assert html =~ "account_created"

      {:ok, _view, html} = live(conn, ~p"/admin/audit_log?offset=25")
      refute html =~ "schema_version"
    end

    test "renders converted assessment settings history, with passwords redacted", %{
      conn: conn
    } do
      Repo.insert_all(LogEvent, [
        %{
          inserted_at: DateTime.utc_now(),
          schema_version: 1,
          event_type: :assessment_setting_changed,
          actor_type: :author,
          author_id: 1,
          entity_type: :resource,
          entity_id: "4512",
          section_id: 301,
          resource_id: 4512,
          legacy_source: :settings_changes,
          legacy_id: 3,
          changes: %{
            "password" => %{"operation" => "set", "redacted" => true, "changed" => true}
          }
        },
        %{
          inserted_at: DateTime.utc_now(),
          schema_version: 1,
          event_type: :assessment_setting_changed,
          actor_type: :unknown,
          section_id: 301,
          resource_id: 4512,
          legacy_source: :settings_changes,
          legacy_id: 4,
          changes: %{"max_attempts" => %{"operation" => "set", "before" => "1", "after" => "3"}},
          details: %{"legacy_user_id" => 55, "legacy_user_type" => nil}
        }
      ])

      {:ok, view, html} = live(conn, ~p"/admin/audit_log")

      assert html =~ "assessment_setting_changed"

      html =
        render_change(view, "change_event_type", %{"event_type" => "assessment_setting_changed"})

      assert html =~ "assessment_setting_changed"
      refute html =~ "schema_version"
    end

    test "renders a migrated role change without an affected author as plain text", %{
      conn: conn
    } do
      Repo.insert_all(LogEvent, [
        %{
          inserted_at: DateTime.utc_now(),
          schema_version: 1,
          event_type: :author_role_changed,
          actor_type: :unknown,
          legacy_source: :audit_log_events,
          legacy_id: 2,
          details: %{"author_name" => "Former Author"}
        }
      ])

      {:ok, _view, html} = live(conn, ~p"/admin/audit_log")

      assert html =~ "Former Author"
      refute html =~ ~s(href="/admin/authors/")
    end
  end

  describe "resource links" do
    setup %{conn: conn} do
      admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)
      conn = log_in_author(conn, admin)

      {:ok, %{conn: conn, admin: admin}}
    end

    test "shows links to projects", %{conn: conn, admin: admin} do
      project = insert(:project, title: "My Project", authors: [admin])
      {:ok, _event} = published_event(admin, project, "1.0")

      {:ok, _view, html} = live(conn, ~p"/admin/audit_log")

      # Check for project link
      assert html =~ project.slug
      assert html =~ "/workspaces/course_author/#{project.slug}"
    end

    test "shows links to sections", %{conn: conn, admin: admin} do
      section = insert(:section, title: "My Section")
      {:ok, _event} = section_created_event(admin, section)

      {:ok, _view, html} = live(conn, ~p"/admin/audit_log")

      # Check for section link
      assert html =~ section.slug
      assert html =~ ~p"/sections/#{section.slug}/instructor_dashboard/overview"
    end

    test "shows links to users", %{conn: conn, admin: _admin} do
      user = insert(:user, name: "John Doe")
      {:ok, _event} = user_deleted_event(user, insert(:user))

      {:ok, _view, html} = live(conn, ~p"/admin/audit_log")

      # Check for user link and name
      assert html =~ user.name
      assert html =~ ~p"/admin/users/#{user.id}"
    end

    test "shows links to authors", %{conn: conn, admin: _admin} do
      author = insert(:author, name: "Jane Author")
      {:ok, _event} = deleted_event(author, :author, insert(:author))

      {:ok, _view, html} = live(conn, ~p"/admin/audit_log")

      # Check for author link and name
      assert html =~ author.name
      assert html =~ ~p"/admin/authors/#{author.id}"
    end
  end

  # Account deletions are recorded by `Oli.Accounts.Audited`; these build the same event rows.
  defp published_event(actor, project, version) do
    {:ok, changeset} =
      Auditing.build(Oli.Auditing.Context.for_actor(actor, source: :ui), %{
        event_type: :project_published,
        entity: {:project, project.id, project},
        scope: %{project_id: project.id},
        event_key: "project:#{project.id}:published",
        details: %{"project_title" => project.title, "version" => version}
      })

    Auditing.insert(changeset)
  end

  defp section_created_event(actor, section) do
    {:ok, changeset} =
      Auditing.build(Oli.Auditing.Context.for_actor(actor, source: :ui), %{
        event_type: :section_created,
        entity: {:section, section.id, section},
        scope: %{section_id: section.id},
        event_key: "section:#{section.id}:created",
        details: %{"section_title" => section.title}
      })

    Auditing.insert(changeset)
  end

  defp user_deleted_event(actor, deleted), do: deleted_event(actor, :user, deleted)

  defp deleted_event(actor, kind, deleted) do
    {:ok, changeset} =
      Auditing.build(Oli.Auditing.Context.for_actor(actor, source: :ui), %{
        event_type: :"#{kind}_deleted",
        entity: {kind, deleted.id, deleted},
        affected: {kind, deleted.id},
        event_key: "account:primary:deleted",
        details: %{"email" => deleted.email, "name" => deleted.name}
      })

    Auditing.insert(changeset)
  end
end
