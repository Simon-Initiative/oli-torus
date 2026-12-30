defmodule OliWeb.ObserveGradeUpdatesLiveTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Oli.Delivery.Attempts.PageLifecycle.GradeUpdateWorker
  alias OliWeb.Grades.ObserveGradeUpdatesView

  setup [:admin_conn, :section_with_assessment]

  test "only shows the updates of real users", %{
    conn: conn,
    section: section,
    page_revision: page_revision
  } do
    [learner, preview, hidden] =
      users = [
        insert(:user),
        insert(:user, is_preview: true, author: nil),
        insert(:user, hidden: true)
      ]

    {:ok, view, _html} =
      live(conn, Routes.live_path(OliWeb.Endpoint, ObserveGradeUpdatesView, section.slug))

    for user <- users do
      access =
        insert(:resource_access, user: user, section: section, resource: page_revision.resource)

      {:ok, _job} = GradeUpdateWorker.create(section.id, access.id, :inline)
    end

    html = render(view)

    assert html =~ learner.email
    assert html =~ page_revision.title
    refute html =~ preview.email
    refute html =~ hidden.email
  end
end
