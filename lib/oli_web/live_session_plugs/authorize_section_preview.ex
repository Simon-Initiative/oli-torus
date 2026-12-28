defmodule OliWeb.LiveSessionPlugs.AuthorizeSectionPreview do
  @moduledoc """
  Authorizes Instructor View LiveView mounts for instructors of the section in the URL and admins.
  In a preview the instructor role is read from the real login, not from the preview user (see
  `OliWeb.PreviewContext.real_user/1`).

  `Oli.Plugs.AuthorizeSectionPreview` only runs on HTTP requests, so this hook applies the same
  check when LiveView navigates within a live session (for example, into another section).
  Anyone else is redirected to the section's ordinary delivery, where the HTTP pipeline decides
  what they can access. A Full Course Preview section (`type: :preview`) is student-only, so every
  mount into it is redirected to ordinary delivery, also for instructors and admins.
  """

  use OliWeb, :verified_routes

  import Phoenix.LiveView, only: [redirect: 2]

  alias Oli.Accounts
  alias Oli.Delivery.Sections
  alias OliWeb.PreviewContext

  @doc """
  Continues the mount for section instructors and admins; halts with a redirect otherwise, and
  always for Full Course Preview sections.

  Child LiveViews rendered with `live_render` (`:not_mounted_at_router`) continue, since they
  only exist inside a parent view that already passed this check.
  """
  def on_mount(:default, :not_mounted_at_router, _session, socket), do: {:cont, socket}

  def on_mount(
        :default,
        %{"section_slug" => section_slug},
        _session,
        %{
          assigns: %{section: %{type: :preview}}
        } = socket
      ),
      do: {:halt, redirect(socket, to: ~p"/sections/#{section_slug}")}

  def on_mount(:default, %{"section_slug" => section_slug}, _session, socket) do
    case Accounts.is_admin?(socket.assigns[:current_author]) or
           Sections.is_instructor?(PreviewContext.real_user(socket.assigns), section_slug) do
      true -> {:cont, socket}
      false -> {:halt, redirect(socket, to: ~p"/sections/#{section_slug}")}
    end
  end
end
