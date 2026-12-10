defmodule OliWeb.Sections.PreviewSectionManagementTest do
  @moduledoc """
  A project's Full Course Preview section has no section-management screens: views that
  resolve the section through `OliWeb.Sections.Mount.for/2` treat it as not found, even
  for system admins.
  """
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory

  alias OliWeb.Sections.Mount

  setup [:admin_conn]

  setup do
    project = insert(:project)
    %{preview: insert(:section, type: :preview, base_project: project)}
  end

  test "Mount.for/2 rejects a preview section for an admin", %{admin: admin, preview: preview} do
    socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, current_author: admin}}

    assert Mount.for(preview.slug, socket) == {:error, :not_found}
  end

  test "Mount.for/2 rejects a preview section for an enrolled instructor", %{preview: preview} do
    user = insert(:user)

    Oli.Delivery.Sections.enroll(user.id, preview.id, [
      Lti_1p3.Roles.ContextRoles.get_role(:context_instructor)
    ])

    socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, current_user: user}}

    assert Mount.for(preview.slug, socket) == {:error, :not_found}
  end

  test "learner delivery still resolves a preview section by slug", %{preview: preview} do
    conn =
      build_conn()
      |> Map.put(:path_params, %{"section_slug" => preview.slug})
      |> Plug.Test.init_test_session(%{})
      |> Oli.Plugs.RequireSection.call([])

    refute conn.halted
    assert conn.assigns.section.id == preview.id
  end

  for {name, path} <- [
        {"overview", "/sections/:slug/manage"},
        {"edit", "/sections/:slug/edit"},
        {"remix", "/sections/:slug/remix"},
        {"schedule", "/sections/:slug/schedule"},
        {"instructor dashboard", "/sections/:slug/instructor_dashboard/insights/dashboard"}
      ] do
    @path path
    test "the #{name} screen redirects an admin to not found", %{conn: conn, preview: preview} do
      path = String.replace(@path, ":slug", preview.slug)

      assert {:error, {:redirect, %{to: "/not_found"}}} = live(conn, path)
    end
  end

  test "instructor dashboard downloads are not found for a preview section", %{
    conn: conn,
    preview: preview
  } do
    conn = get(conn, "/sections/#{preview.slug}/instructor_dashboard/downloads/course_content")

    assert conn.status == 404
  end
end
