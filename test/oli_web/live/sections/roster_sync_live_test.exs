defmodule OliWeb.Sections.RosterSyncLiveTest do
  use OliWeb.ConnCase
  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.{RosterSync, Sections}
  alias Oli.Delivery.RosterSync.Run
  alias Oli.Repo
  alias Oli.Test.RosterSyncLMS

  @url "https://lms.example.edu/course/roster"

  setup [:admin_conn]

  setup do
    deployment = insert(:lti_deployment)
    {:ok, data} = section_with_assessment(%{}, deployment)
    section = Repo.preload(data[:section], lti_1p3_deployment: :registration)

    section =
      section
      |> Ecto.Changeset.change(
        institution_id: deployment.institution_id,
        nrps_enabled: true,
        nrps_context_memberships_url: @url
      )
      |> Repo.update!()

    :ok = RosterSyncLMS.configure(section)

    member = %{
      user_id: "new-student",
      name: "New Student",
      roles: [ContextRoles.get_role(:context_learner).uri]
    }

    Process.put(:lms_pages, %{@url => RosterSyncLMS.page(section, [member])})
    %{section: section, path: ~p"/sections/#{section.slug}/manage/roster_sync"}
  end

  test "Manage and direct navigation respect section and actor eligibility", %{
    conn: conn,
    admin: admin,
    section: section,
    path: path
  } do
    {:ok, manage, _} = live(conn, ~p"/sections/#{section.slug}/manage")
    assert has_element?(manage, "a[href='#{path}']", "Roster Synchronization")
    instructor = insert(:user)
    Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
    {:ok, instructor_page, _} = live(log_in_user(build_conn(), instructor), path)
    assert has_element?(instructor_page, "#request-roster")
    assert {:ok, run} = RosterSync.request(admin, section.id)
    Application.put_env(:oli, :roster_sync_scopes, %{})
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "p", "check the LMS connection")
    refute has_element?(view, "#request-roster")
    assert has_element?(view, "#roster-history", "Run ##{run.id}")
    user = insert(:user)
    Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])

    assert {:error, {:redirect, %{to: "/unauthorized"}}} =
             live(log_in_user(build_conn(), user), path)

    {:ok, data} = section_with_assessment(%{})
    dd = data[:section]
    {:ok, manage, _} = live(conn, ~p"/sections/#{dd.slug}/manage")
    refute has_element?(manage, "a", "Roster Synchronization")

    assert {:error, {:redirect, %{to: "/unauthorized"}}} =
             live(conn, ~p"/sections/#{dd.slug}/manage/roster_sync")
  end

  test "a bookmarked run survives leaving, progress updates and history pagination", %{
    conn: conn,
    admin: admin,
    section: section,
    path: path
  } do
    for _ <- 1..20 do
      Repo.insert!(%Run{
        section_id: section.id,
        requester: %{"author" => admin.id},
        status: :completed,
        binding: "previous"
      })
    end

    {:ok, view, _} = live(conn, path)
    refute has_element?(view, "a", "Next runs")
    view |> element("#request-roster") |> render_click()
    {:ok, %{open: run}} = RosterSync.summary(admin, section.id)
    location = assert_patch(view)
    assert location =~ "run_id=#{run.id}"
    GenServer.stop(view.pid)
    {:ok, returning, _} = live(conn, location)
    assert has_element?(returning, "#roster-run [role=status]", "Queued")
    assert %{success: 1} = Oban.drain_queue(queue: :roster_sync)
    # Drive the same debounced refresh message used by the PubSub subscription.
    send(returning.pid, :refresh_progress)
    assert has_element?(returning, "#roster-run [role=status]", "Awaiting confirmation")
    returning |> element("a", "Next runs") |> render_click()
    assert has_element?(returning, "#roster-history tbody tr:only-child")
    assert has_element?(returning, "#roster-run", "Run ##{run.id}")
  end

  test "a full final page of roster changes has no next link", %{
    conn: conn,
    section: section,
    path: path
  } do
    members =
      for number <- 1..40 do
        suffix = number |> Integer.to_string() |> String.pad_leading(2, "0")
        %{user_id: "member-#{suffix}", name: "Member #{suffix}", roles: ["Learner"]}
      end

    Process.put(:lms_pages, %{@url => RosterSyncLMS.page(section, members)})

    {:ok, view, _} = live(conn, path)
    view |> element("#request-roster") |> render_click()
    assert %{success: 1} = Oban.drain_queue(queue: :roster_sync)
    send(view.pid, :refresh_progress)

    view |> element("a", "View proposed changes") |> render_click()
    assert has_element?(view, "#roster-changes tbody tr:last-child", "Member 20")
    view |> element("a", "Next changes") |> render_click()
    assert has_element?(view, "#roster-changes tbody tr:first-child", "Member 21")
    assert has_element?(view, "#roster-changes tbody tr:last-child", "Member 40")
    refute has_element?(view, "a", "Next changes")
  end

  test "only the displayed preview can be approved and committed results come from the worker", %{
    conn: conn,
    admin: admin,
    section: section,
    path: path
  } do
    # The first management visit provisions the local administrator delivery identity.
    {:ok, first_visit, _} = live(conn, path)
    GenServer.stop(first_visit.pid)
    {:ok, run} = RosterSync.request(admin, section.id)
    assert %{success: 1} = Oban.drain_queue(queue: :roster_sync)
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#confirm-roster", "Apply changes")
    view |> element("a", "View proposed changes") |> render_click()
    assert has_element?(view, "#roster-changes", "New Student")
    {:ok, %{preview_ref: old_ref}} = RosterSync.get_run(admin, section.id, run.id)
    Sections.enroll(insert(:user).id, section.id, [ContextRoles.get_role(:context_learner)])
    send(view.pid, :poll_roster)
    assert has_element?(view, "#refresh-roster")
    refute has_element?(view, "#confirm-roster")
    refute has_element?(view, "#roster-changes")
    view |> element("#refresh-roster") |> render_click()
    assert %{success: 1} = Oban.drain_queue(queue: :roster_sync)
    send(view.pid, :refresh_progress)
    render_click(view, "confirm", %{"id" => to_string(run.id), "ref" => old_ref})
    assert has_element?(view, "#confirm-roster")
    view |> element("#confirm-roster") |> render_click()
    assert %{success: 1} = Oban.drain_queue(queue: :roster_sync)
    send(view.pid, :refresh_progress)
    assert has_element?(view, "#roster-run", "Committed enrollment changes: 1")
    view |> element("a", "View affected people") |> render_click()
    assert has_element?(view, "#roster-changes", "New Student")

    assert {:ok, %{status: :completed, committed_changes: 1}} =
             RosterSync.get_run(admin, section.id, run.id)
  end
end
