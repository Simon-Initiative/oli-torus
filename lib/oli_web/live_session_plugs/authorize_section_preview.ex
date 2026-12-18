defmodule OliWeb.LiveSessionPlugs.AuthorizeSectionPreview do
  @moduledoc """
  Authorizes Instructor View LiveView mounts for instructors of the section in the URL and admins.

  `Oli.Plugs.AuthorizeSectionPreview` only runs on HTTP requests, so this hook applies the same
  check when LiveView navigates within a live session (for example, into another section).
  Anyone else is redirected to the section's ordinary delivery, where the HTTP pipeline decides
  what they can access.
  """

  use OliWeb, :verified_routes

  import Phoenix.LiveView, only: [redirect: 2]
  alias Oli.Delivery.AuthorizationPolicy

  @doc """
  Continues the mount for section instructors and admins; halts with a redirect otherwise.

  Child LiveViews rendered with `live_render` (`:not_mounted_at_router`) continue, since they
  only exist inside a parent view that already passed this check.
  """
  def on_mount(:default, :not_mounted_at_router, _session, socket), do: {:cont, socket}

  def on_mount(:default, %{"section_slug" => section_slug}, _session, socket) do
    permissions = AuthorizationPolicy.resolve(socket.assigns, section_slug)

    case AuthorizationPolicy.allowed?(permissions, :preview_instructor_content) do
      true -> {:cont, socket}
      false -> {:halt, redirect(socket, to: ~p"/sections/#{section_slug}")}
    end
  end
end
