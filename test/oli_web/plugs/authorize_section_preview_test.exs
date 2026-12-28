defmodule Oli.Plugs.AuthorizeSectionPreviewTest do
  use OliWeb.ConnCase, async: true

  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.{PreviewUsers, SystemRole}
  alias Oli.Delivery.PreviewContext, as: Context
  alias Oli.Delivery.Sections
  alias Oli.Plugs.AuthorizeSectionPreview
  alias Oli.Repo
  alias OliWeb.LiveSessionPlugs.AuthorizeSectionPreview, as: AuthorizeSectionPreviewHook
  alias Phoenix.LiveView.Socket

  # An author who is no longer an admin, previewing with an existing token: their preview user
  # was enrolled as an instructor while they were an admin.
  setup do
    section = insert(:section)
    author = insert(:author, system_role_id: SystemRole.role_id().author)
    preview_user = Repo.insert!(PreviewUsers.new_preview_user_changeset(author.id))
    Sections.enroll(preview_user.id, section.id, [ContextRoles.get_role(:context_instructor)])

    preview_assigns = %{
      current_author: author,
      current_user: preview_user,
      real_user: nil,
      preview_context: %Context{author: author, preview_user: preview_user, section: section}
    }

    %{section: section, preview_assigns: preview_assigns}
  end

  defp call_plug(section, assigns) do
    conn =
      build_conn(:get, "/sections/#{section.slug}/instructor/learn")
      |> init_test_session(%{})
      |> Map.put(:path_params, %{"section_slug" => section.slug})

    assigns
    |> Enum.reduce(conn, fn {key, value}, conn -> assign(conn, key, value) end)
    |> AuthorizeSectionPreview.call([])
  end

  defp mount_hook(section, assigns) do
    socket = %Socket{endpoint: OliWeb.Endpoint, assigns: Map.put(assigns, :__changed__, %{})}
    AuthorizeSectionPreviewHook.on_mount(:default, %{"section_slug" => section.slug}, %{}, socket)
  end

  describe "in a preview" do
    test "the preview user's instructor enrollment does not grant Instructor View", %{
      section: section,
      preview_assigns: preview_assigns
    } do
      conn = call_plug(section, preview_assigns)

      assert conn.halted
      assert redirected_to(conn) == "/sections/#{section.slug}/learn"

      assert {:halt, socket} = mount_hook(section, preview_assigns)
      assert {:redirect, %{to: "/sections/" <> _}} = socket.redirected
    end

    test "an admin author keeps Instructor View", %{
      section: section,
      preview_assigns: preview_assigns
    } do
      admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      assigns = %{preview_assigns | current_author: admin}

      refute call_plug(section, assigns).halted
      assert {:cont, _socket} = mount_hook(section, assigns)
    end

    test "a real instructor logged in to the browser keeps Instructor View", %{
      section: section,
      preview_assigns: preview_assigns
    } do
      instructor = insert(:user)
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      assigns = %{preview_assigns | real_user: instructor}

      refute call_plug(section, assigns).halted
      assert {:cont, _socket} = mount_hook(section, assigns)
    end
  end

  test "outside a preview, a section instructor keeps Instructor View", %{section: section} do
    instructor = insert(:user)
    Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
    assigns = %{current_author: nil, current_user: instructor}

    refute call_plug(section, assigns).halted
    assert {:cont, _socket} = mount_hook(section, assigns)
  end
end
