defmodule OliWeb.Sections.OverviewViewTest do
  use OliWeb.ConnCase

  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.PreviewContext
  alias Oli.Delivery.Sections

  setup [:admin_conn, :section_with_assessment]

  test "the instructor list leaves out hidden and preview users", %{
    conn: conn,
    admin: admin,
    section: section
  } do
    instructor = insert(:user, name: "Real Instructor")
    hidden_user = insert(:user, name: "Legacy Hidden", hidden: true)

    for user <- [instructor, hidden_user] do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
    end

    {:ok, %{preview_user: preview_user}} = PreviewContext.establish(admin, section)
    assert Sections.is_instructor?(preview_user, section.slug)

    {:ok, view, _html} = live(conn, ~p"/sections/#{section.slug}/manage")

    instructor_ids = Enum.map(:sys.get_state(view.pid).socket.assigns.instructors, & &1.id)

    assert instructor.id in instructor_ids
    refute hidden_user.id in instructor_ids
    refute preview_user.id in instructor_ids
  end
end
