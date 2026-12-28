defmodule OliWeb.Admin.AuditLogLiveTest do
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory
  import ExUnit.CaptureLog

  alias Oli.Auditing
  alias Oli.Auditing.{EventCatalog, EventExamples, LogEvent}
  alias Oli.Repo

  # The rows load in an async task; under a loaded suite, 100 ms is not always enough.
  @async_timeout 2_000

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

    test "rejects an account admin who navigates from another admin page", %{conn: conn} do
      account_admin =
        insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().account_admin)

      conn = log_in_author(conn, account_admin)
      {:ok, view, _html} = live(conn, ~p"/admin/products")

      # The audit log lives in the system admin session, so navigation forces a full reload.
      assert {:error, {:redirect, %{to: to}}} = live_redirect(view, to: ~p"/admin/audit_log")

      assert {:error, {:redirect, %{to: "/workspaces/course_author", flash: flash}}} =
               live(conn, URI.parse(to).path)

      assert flash["error"] == "You must be a system admin to access this page."
    end

    test "renders audit log page for system admin", %{conn: conn} do
      admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)

      {:ok, view, html} =
        conn
        |> log_in_author(admin)
        |> live(~p"/admin/audit_log")

      assert html =~ "Audit Log"
      assert html =~ "Search audit log"
      assert html =~ "Event families"
      assert html =~ "All events"
      assert html =~ "All actors"

      assert view.module == OliWeb.Admin.AuditLogLive

      log = capture_log(fn -> render_hook(view, "unknown_event", %{"a" => 1}) end)

      assert log =~ "unknown_event"
      assert log =~ "OliWeb.Admin.AuditLogLive"
      assert render(view) =~ "Audit Log"
      render_loaded(view)
    end
  end

  describe "browsing and filtering" do
    setup %{conn: conn} do
      admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)

      user1 = insert(:user, name: "Test User 1")
      user2 = insert(:user, name: "Test User 2")
      author1 = insert(:author, name: "Test Author 1")
      project = insert(:project, title: "Test Project")
      section = insert(:section, title: "Test Section")

      {:ok, event1} = user_deleted_event(user1, insert(:user))
      {:ok, event2} = section_created_event(user2, section)
      {:ok, event3} = published_event(author1, project, "1.0")
      {:ok, event4} = user_deleted_event(user1, insert(:user))

      {:ok,
       %{
         conn: log_in_author(conn, admin),
         events: [event1, event2, event3, event4],
         user1: user1,
         author1: author1,
         project: project,
         section: section
       }}
    end

    test "loads rows after mount and shows the count", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")
      html = render_loaded(view)

      assert html =~ "Showing 1–4 of 4 events"
      assert has_element?(view, ~s([id^="event-help-"][id$="-content"][class*="w-[30rem]"]))
      assert rows_include?(view, "User deleted")
      assert rows_include?(view, "Section created")
      assert rows_include?(view, "Project published")
    end

    test "the URL holds the filters, so loading it again shows the same page", %{
      conn: conn,
      user1: user1
    } do
      path = ~p"/admin/audit_log?event=user_deleted&actor=user:#{user1.id}&sort=asc"

      for _load <- 1..2 do
        {:ok, view, _html} = live(conn, path)
        html = render_loaded(view)

        assert rows_include?(view, "User deleted")
        refute rows_include?(view, "Section created")
        refute rows_include?(view, "Project published")
        assert html =~ "Event: User deleted"
        assert html =~ "Actor: Test User 1"
        assert html =~ "Showing 1–2 of 2 events"
      end
    end

    test "drops invalid URL values instead of failing", %{conn: conn} do
      {:ok, view, _html} =
        live(
          conn,
          ~p"/admin/audit_log?event=nope&actor=robot:1&offset=-5&limit=7&from=2027-13-01"
        )

      html = render_loaded(view)

      assert html =~ "Showing 1–4 of 4 events"
      refute has_element?(view, "#applied-filters")
    end

    test "a search marks its words in the rows", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?q=proj")
      render_loaded(view)

      assert has_element?(view, "mark.search-highlight", "Proj")

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")
      render_loaded(view)

      refute has_element?(view, "mark")
    end

    test "a search that matches more than 200 sections says its results may be incomplete", %{
      conn: conn
    } do
      insert_list(200, :section, title: "Xylophonics Seminar")

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?q=xylophonics")
      render_loaded(view)

      refute has_element?(view, "#search-capped-notice")

      insert(:section, title: "Xylophonics Seminar")

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?q=xylophonics")
      render_loaded(view)

      assert has_element?(
               view,
               ~s(#search-capped-notice[role="status"]),
               "More than 200 sections match this search"
             )

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")
      render_loaded(view)

      refute has_element?(view, "#search-capped-notice")
    end

    test "a search value that is not text clears the search", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?q=Test")
      render_loaded(view)

      render_hook(view, "search", %{"q" => %{"x" => "y"}})
      assert_patch_loaded(view, ~p"/admin/audit_log")
    end

    test "each control patches the URL", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")

      render_change(view, "search", %{"q" => "Test Project"})
      assert_patch_loaded(view, audit_path(%{q: "Test Project"}))

      render_change(view, "select_event", %{"event" => "project_published"})
      assert_patch_loaded(view, audit_path(%{event: "project_published", q: "Test Project"}))

      view
      |> element("#actor-type-form")
      |> render_change(%{"actor_type" => "system"})

      assert_patch_loaded(
        view,
        audit_path(%{actor_type: "system", event: "project_published", q: "Test Project"})
      )

      render_change(view, "change_dates", %{"from" => "2027-01-01", "to" => ""})

      assert_patch_loaded(
        view,
        audit_path(%{
          actor_type: "system",
          event: "project_published",
          from: "2027-01-01",
          q: "Test Project"
        })
      )

      render_click(view, "clear_all_filters")
      assert_patch_loaded(view, ~p"/admin/audit_log")
      render_loaded(view)
    end

    test "the date pickers keep From before To, and a reversed range says so", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?from=2026-12-01&to=2026-12-09")
      render_loaded(view)

      assert has_element?(view, ~s(#date_from[max="2026-12-09"]))
      assert has_element?(view, ~s(#date_to[min="2026-12-01"]))
      refute has_element?(view, "#date-range-notice")
      refute has_element?(view, "#date_from[aria-invalid]")
      refute has_element?(view, "#date_to[aria-invalid]")

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?from=2026-12-09&to=2026-12-01")
      render_loaded(view)

      assert has_element?(view, ~s(#date-range-notice[role="status"]), "From is after To")
      assert has_element?(view, ~s(#date_from[aria-describedby="date-range-notice"]))
      assert has_element?(view, ~s(#date_from[aria-invalid="true"]))
      assert has_element?(view, ~s(#date_to[aria-invalid="true"]))
    end

    test "families and the events of each family are listed alphabetically", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/admin/audit_log")
      render_loaded(view)
      document = LazyHTML.from_fragment(html)

      families =
        document
        |> LazyHTML.query("#family-filter label")
        |> Enum.map(&String.trim(LazyHTML.text(&1)))

      assert families == Enum.sort_by(families, &String.downcase/1)

      for group <- LazyHTML.query(document, "#select_event optgroup") do
        events = group |> LazyHTML.query("option") |> Enum.map(&String.trim(LazyHTML.text(&1)))
        assert events == Enum.sort_by(events, &String.downcase/1)
      end
    end

    test "the family filter shows the applied families, and applying none clears it", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?family=account,project")
      render_loaded(view)

      assert has_element?(view, "#family-filter summary", "Family: Account, Project")
      assert has_element?(view, ~s(#family-filter input[value="account"][checked]))

      # Opening the panel resets the form to the applied families; a click outside it or
      # Escape only closes it.
      assert has_element?(
               view,
               ~s(#family-filter[phx-click-away][phx-window-keydown][phx-key="Escape"])
             )

      assert has_element?(view, ~s(#family-filter button[type="reset"]), "Cancel")
      assert has_element?(view, ~s(#family-filter summary[phx-click]))

      # Those close actions run on every click on the page, so they must not dispatch a click:
      # one landing outside the open detail modal would close it.
      [filter] =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#family-filter")
        |> Enum.to_list()

      for attribute <- ["phx-click-away", "phx-window-keydown"] do
        [close] = LazyHTML.attribute(filter, attribute)
        refute close =~ "dispatch"
      end

      # Unchecking every box submits no `families` key, as a browser does.
      render_submit(view, "apply_families", %{})
      assert_patch_loaded(view, ~p"/admin/audit_log")
      assert has_element?(view, "#family-filter summary", "Family")
    end

    test "families apply together and narrow the event list", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?event=section_created")

      view
      |> element("#family-filter form")
      |> render_submit(%{"families" => ["account", "project", "not_a_family"]})

      # The selected event is not in these families, so it is cleared.
      assert_patch_loaded(view, audit_path(%{family: "account,project"}))

      render_loaded(view)

      assert rows_include?(view, "User deleted")
      assert rows_include?(view, "Project published")
      refute rows_include?(view, "Section created")
      assert has_element?(view, ~s(#select_event optgroup[label="Account"]))

      refute has_element?(
               view,
               ~s(#select_event optgroup[label="Section lifecycle and settings"])
             )
    end

    test "a chip removes only its own filter", %{conn: conn} do
      {:ok, view, _html} =
        live(conn, ~p"/admin/audit_log?family=account,project&event=user_deleted&q=test")

      view
      |> element(~s(button[aria-label="Remove filter Family: Account"]))
      |> render_click()

      # The selected event is an Account event, so it goes with its family.
      assert_patch_loaded(view, audit_path(%{family: "project", q: "test"}))

      view
      |> element(~s(button[aria-label="Remove filter Search: test"]))
      |> render_click()

      assert_patch_loaded(view, audit_path(%{family: "project"}))
      render_loaded(view)
    end

    test "chips name the project, section, and accounts of their filters", %{
      conn: conn,
      author1: author1,
      project: project,
      section: section
    } do
      {:ok, view, _html} =
        live(
          conn,
          ~p"/admin/audit_log?project=#{project.id}&section=#{section.id}&actor=author:#{author1.id}&affected=user:999999"
        )

      assert has_element?(view, "#applied-filters", "Project: Test Project")
      assert has_element?(view, "#applied-filters", "Section: Test Section")
      assert has_element?(view, "#applied-filters", "Actor: Test Author 1")
      assert has_element?(view, "#applied-filters", "Affected: User #999999")
      render_loaded(view)
    end

    test "rows keep the database order, newest first by default", %{conn: conn} do
      # A later day of an earlier month: comparing the timestamps as structs would put it first.
      for at <- [~U[2026-11-24 13:23:00.000000Z], ~U[2026-12-07 17:45:00.000000Z]] do
        %LogEvent{}
        |> LogEvent.v2_changeset(EventExamples.example(:account_created))
        |> Ecto.Changeset.put_change(:inserted_at, at)
        |> Repo.insert!()
      end

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?event=account_created")
      render_loaded(view)
      html = view |> element(".audit-log-table tbody") |> render()

      assert position(html, "Dec 7, 2026") < position(html, "Nov 24, 2026")

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?event=account_created&sort=asc")
      render_loaded(view)
      html = view |> element(".audit-log-table tbody") |> render()

      assert position(html, "Nov 24, 2026") < position(html, "Dec 7, 2026")
    end

    test "the timestamp header is a sort button and the pager shows no second total", %{
      conn: conn
    } do
      for _ <- 1..21, do: user_deleted_event(insert(:user), insert(:user))

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?event=user_deleted")
      html = render_loaded(view)

      assert html =~ "Showing 1–20 of 23 events"
      refute html =~ "Showing result"
      assert has_element?(view, ~s(th[aria-sort="descending"] button), "Timestamp")
    end

    test "paging keeps the chip names; changing a named filter looks them up again", %{
      conn: conn,
      author1: author1,
      project: project
    } do
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?actor=author:#{author1.id}")
      render_loaded(view)

      author1 |> Ecto.Changeset.change(name: "Renamed Author") |> Repo.update!()

      render_click(view, "paged_table_page_change", %{"limit" => "20", "offset" => "20"})
      assert_patch_loaded(view, audit_path(%{actor: "author:#{author1.id}", offset: "20"}))
      assert has_element?(view, "#applied-filters", "Actor: Test Author 1")

      render_click(view, "add_filter", %{"filter" => "project", "item" => to_string(project.id)})
      render_loaded(view)
      assert has_element?(view, "#applied-filters", "Actor: Renamed Author")
    end

    test "a search resolves the names it matches once; sorting reuses them", %{
      conn: conn,
      project: project
    } do
      project |> Ecto.Changeset.change(title: "Zanzibar Primer") |> Repo.update!()

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?q=zanzibar")
      assert render_loaded(view) =~ "Showing 1–1 of 1 events"

      project |> Ecto.Changeset.change(title: "Other Title") |> Repo.update!()

      render_click(view, "paged_table_sort", %{"sort_by" => "inserted_at"})
      assert_patch_loaded(view, audit_path(%{q: "zanzibar", sort: "asc"}))
      assert rows_include?(view, "Project published")

      render_click(view, "paged_table_sort", %{"sort_by" => "inserted_at"})
      assert_patch_loaded(view, audit_path(%{q: "zanzibar"}))
      assert rows_include?(view, "Project published")

      render_change(view, "search", %{"q" => "zanzib"})
      assert_patch_loaded(view, audit_path(%{q: "zanzib"}))
      refute rows_include?(view, "Project published")
    end

    test "sorting toggles the direction and paging keeps the filters", %{conn: conn} do
      for _ <- 1..21, do: user_deleted_event(insert(:user), insert(:user))

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?event=user_deleted")
      assert render_loaded(view) =~ "Showing 1–20 of 23 events"

      render_click(view, "paged_table_sort", %{"sort_by" => "inserted_at"})
      assert_patch_loaded(view, audit_path(%{event: "user_deleted", sort: "asc"}))

      render_click(view, "paged_table_page_change", %{"limit" => "20", "offset" => "20"})

      assert_patch_loaded(
        view,
        audit_path(%{event: "user_deleted", offset: "20", sort: "asc"})
      )

      assert render_loaded(view) =~ "Showing 21–23 of 23 events"

      render_change(view, "paged_table_limit_change", %{"limit" => "50"})

      assert_patch_loaded(
        view,
        audit_path(%{event: "user_deleted", limit: "50", sort: "asc"})
      )

      render_loaded(view)
    end

    test "no button sends a value key, which the browser would overwrite", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?family=account&event=user_deleted")
      render_loaded(view)

      assert has_element?(view, "#applied-filters button[phx-value-item]")
      assert has_element?(view, ".audit-log-table button[phx-value-item]")
      refute has_element?(view, "button[phx-value-value]")
    end

    test "a name in a row adds its filter", %{conn: conn, user1: user1} do
      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?event=user_deleted")
      render_loaded(view)

      assert has_element?(
               view,
               ~s(button[phx-click="add_filter"][phx-value-filter="actor"][phx-value-item="user:#{user1.id}"]),
               "Test User 1"
             )

      render_click(view, "add_filter", %{"filter" => "actor", "item" => "user:#{user1.id}"})

      assert_patch_loaded(view, audit_path(%{actor: "user:#{user1.id}", event: "user_deleted"}))

      # Only the four row filters are accepted.
      log =
        capture_log(fn ->
          render_click(view, "add_filter", %{"filter" => "q", "item" => "x"})
        end)

      assert log =~ "add_filter"
    end

    test "rows of a bulk operation say so once loaded, and filter to that operation", %{
      conn: conn,
      user1: user1
    } do
      [first | _] = bulk_user_deletions(user1, 3)

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")
      html = render_loaded(view)

      # Only the three rows of the bulk operation; the four single events say nothing.
      assert length(:binary.matches(html, "Part of 3 changes made together")) == 3

      view
      |> element(~s(#view-details-#{first.id}))
      |> render_click()

      assert has_element?(
               view,
               ~s(#audit-event-details button[phx-value-item="#{first.operation_id}"]),
               "Part of 3 changes made together"
             )

      render_click(view, "add_filter", %{"filter" => "operation", "item" => first.operation_id})
      assert_patch_loaded(view, audit_path(%{operation: first.operation_id}))

      assert render(view) =~ "Showing 1–3 of 3 events"

      assert has_element?(
               view,
               ~s(#applied-filters span[title="Operation: #{first.operation_id}"])
             )
    end

    test "View details opens the row's event from the loaded page", %{conn: conn, events: events} do
      [_, _, published, _] = events

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")
      render_loaded(view)

      # The help icon is 16 px; its button keeps the 24 px minimum target.
      assert has_element?(view, "#event-help-#{published.id}-trigger.min-h-6.min-w-6")

      html =
        view
        |> element("#view-details-#{published.id}")
        |> render_click()

      assert html =~ "Event details"
      assert html =~ "Test Author 1"
      assert html =~ "Technical details"
      assert html =~ published.event_key
      refute html =~ "schema_version"

      # The event's own data comes first; the generic help of its type closes the modal.
      modal = view |> element("#audit-event-details") |> render()

      # The modal's title is the page's h1 inside the dialog, so the event's label is an h2
      # and its sections are h3.
      assert has_element?(view, "#audit-event-details h2", "Project published")

      assert position(modal, "Recorded") < position(modal, "Technical details")
      assert position(modal, "Technical details") < position(modal, "About this event type")

      assert position(modal, "About this event type") <
               position(modal, "A new publication of a project was created")

      refute render_click(view, "close_details") =~ "Event details"

      html = render_click(view, "show_details", %{"id" => "999999999"})
      assert html =~ "This event is no longer on the page."
    end
  end

  describe "catalog and migrated rows" do
    setup %{conn: conn} do
      admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)
      {:ok, %{conn: log_in_author(conn, admin)}}
    end

    test "renders every catalog event with its label, family, and help, page by family", %{
      conn: conn
    } do
      for name <- EventCatalog.names(), name != :assessment_setting_changed do
        %LogEvent{}
        |> LogEvent.v2_changeset(EventExamples.example(name))
        |> Repo.insert!()
      end

      for family <- EventCatalog.families() do
        {:ok, view, _html} = live(conn, ~p"/admin/audit_log?family=#{family}&limit=100")
        html = render_loaded(view)

        refute html =~ "Could not load audit events."
        refute html =~ "schema_version"

        for name <- EventCatalog.family_events(family), name != :assessment_setting_changed do
          contract = EventCatalog.contract!(name)

          assert rows_include?(view, contract.label), "#{name}: label missing"

          assert html =~
                   Phoenix.HTML.html_escape(contract.description) |> Phoenix.HTML.safe_to_string(),
                 "#{name}: help missing"
        end

        assert rows_include?(view, EventCatalog.family_label(family))
      end
    end

    test "names a system actor by its label and a migrated row without an actor as Unknown", %{
      conn: conn
    } do
      %LogEvent{}
      |> LogEvent.v2_changeset(EventExamples.example(:account_created))
      |> Repo.insert!()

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

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")
      render_loaded(view)

      %{actor_key: key} = EventExamples.example(:account_created)
      label = Oli.Auditing.Context.system_label(String.to_existing_atom(key))

      assert rows_include?(view, label)
      assert rows_include?(view, "System")
      assert rows_include?(view, "Unknown")
    end

    test "renders converted assessment settings history, with passwords redacted", %{
      conn: conn
    } do
      {2, [_, %{id: max_attempts_id}]} =
        Repo.insert_all(
          LogEvent,
          [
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
              changes: %{
                "max_attempts" => %{"operation" => "set", "before" => "1", "after" => "3"}
              },
              details: %{"legacy_user_id" => 55, "legacy_user_type" => nil}
            }
          ],
          returning: [:id]
        )

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log?event=assessment_setting_changed")
      html = render_loaded(view)

      assert rows_include?(view, Oli.Auditing.EventCatalog.label(:assessment_setting_changed))
      assert rows_include?(view, "Password changed (hidden)")
      assert rows_include?(view, "Max attempts (# Attempts) 1 → 3")
      assert rows_include?(view, "Section #301")
      assert rows_include?(view, "Resource #4512")
      refute html =~ "schema_version"

      render_click(view, "show_details", %{"id" => to_string(max_attempts_id)})
      assert has_element?(view, ~s(table[aria-labelledby="audit-event-changes"] th[scope="col"]))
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

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")
      html = render_loaded(view)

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

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")
      html = render_loaded(view)

      # Check for project link
      assert html =~ project.slug
      assert html =~ "/workspaces/course_author/#{project.slug}"
    end

    test "shows links to sections", %{conn: conn, admin: admin} do
      section = insert(:section, title: "My Section")
      {:ok, _event} = section_created_event(admin, section)

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")
      html = render_loaded(view)

      # Check for section link
      assert html =~ section.slug
      assert html =~ ~p"/sections/#{section.slug}/instructor_dashboard/overview"
    end

    test "shows links to users", %{conn: conn, admin: _admin} do
      user = insert(:user, name: "John Doe")
      {:ok, _event} = user_deleted_event(user, insert(:user))

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")
      html = render_loaded(view)

      # Check for user link and name
      assert html =~ user.name
      assert html =~ ~p"/admin/users/#{user.id}"
    end

    test "shows links to authors", %{conn: conn, admin: _admin} do
      author = insert(:author, name: "Jane Author")
      {:ok, _event} = deleted_event(author, :author, insert(:author))

      {:ok, view, _html} = live(conn, ~p"/admin/audit_log")
      html = render_loaded(view)

      # Check for author link and name
      assert html =~ author.name
      assert html =~ ~p"/admin/authors/#{author.id}"
    end
  end

  describe "affected account recorded only by ID" do
    test "shows its current name, then its ID marked deleted, and its ID filter finds its deletion",
         %{conn: conn} do
      admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)
      conn = log_in_author(conn, admin)
      learner = insert(:user, name: "Original Learner")
      section = insert(:section)
      {:ok, changed} = enrollment_changed_event(admin, section, learner)

      learner |> Ecto.Changeset.change(name: "Renamed Learner") |> Repo.update!()
      path = ~p"/admin/audit_log?affected=user:#{learner.id}"

      {:ok, view, _html} = live(conn, path)
      html = render_loaded(view)

      assert row_text(html, changed.id) =~ "Renamed Learner"
      refute row_text(html, changed.id) =~ "Original Learner"

      context = Oli.Auditing.Context.for_actor(admin, source: :ui)
      {:ok, _} = Oli.Accounts.Audited.delete_user(context, learner.id)

      deletion =
        Repo.get_by!(LogEvent, event_type: :user_deleted, affected_user_id: learner.id)

      {:ok, view, _html} = live(conn, path)
      html = render_loaded(view)

      assert html =~ "Showing 1–2 of 2 events"
      assert row_text(html, changed.id) =~ "User ##{learner.id}"
      assert row_text(html, changed.id) =~ "deleted"
      assert row_text(html, deletion.id) =~ "Renamed Learner"
      assert row_text(html, deletion.id) =~ learner.email
    end
  end

  # Builds an Audit Log path the way the page does: string keys, in a stable order.
  # Events one operation records share its context, so they share its operation ID.
  defp bulk_user_deletions(actor, count) do
    context = Oli.Auditing.Context.for_actor(actor, source: :ui)

    for _ <- 1..count do
      deleted = insert(:user)

      {:ok, changeset} =
        Auditing.build(context, %{
          event_type: :user_deleted,
          entity: {:user, deleted.id, deleted},
          affected: {:user, deleted.id},
          event_key: "account:#{deleted.id}:deleted",
          details: %{"email" => deleted.email, "name" => deleted.name}
        })

      {:ok, event} = Auditing.insert(changeset)
      event
    end
  end

  defp audit_path(params),
    do: ~p"/admin/audit_log?#{Map.new(params, fn {key, value} -> {to_string(key), value} end)}"

  # A search first resolves the names it matches, then loads the rows, which, once they arrive,
  # start the count of their operations; so this waits three times: no query outlives the
  # test, and rows show their operations.
  defp render_loaded(view) do
    render_async(view, @async_timeout)
    render_async(view, @async_timeout)
    render_async(view, @async_timeout)
  end

  # Waits for the loads the patch started, so no query outlives the test.
  defp assert_patch_loaded(view, path) do
    assert_patch(view, path)
    render_loaded(view)
  end

  defp position(html, text) do
    {index, _length} = :binary.match(html, text)
    index
  end

  defp rows_include?(view, text), do: has_element?(view, ".audit-log-table tbody", text)

  # The text of the table row whose "View details" button opens `event_id`.
  defp row_text(html, event_id) do
    html
    |> Floki.parse_document!()
    |> Floki.find(".audit-log-table tbody tr")
    |> Enum.find(&(Floki.find(&1, "#view-details-#{event_id}") != []))
    |> Floki.text(sep: " ")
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

  # Enrollment events record the learner only by ID, with no name or email.
  defp enrollment_changed_event(actor, section, user) do
    {:ok, changeset} =
      Auditing.build(Oli.Auditing.Context.for_actor(actor, source: :ui), %{
        event_type: :enrollment_changed,
        entity: {:enrollment, 1, %{}},
        scope: %{section_id: section.id},
        affected: {:user, user.id},
        event_key: "enrollment:1:enrollment_changed",
        changes: %{
          "status" => %{"operation" => "set", "before" => "enrolled", "after" => "suspended"}
        }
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
