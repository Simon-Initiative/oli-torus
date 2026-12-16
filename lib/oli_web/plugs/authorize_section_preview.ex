defmodule Oli.Plugs.AuthorizeSectionPreview do
  import Plug.Conn
  import Phoenix.Controller
  alias Oli.Delivery.AuthorizationPolicy

  # We only allow access to preview mode if the user is logged in as an instructor
  # enrolled in the course section. If the user is enrolled as a student,
  # we redirect out of this mode to render the page in regular delivery mode.

  def init(opts), do: opts

  def call(conn, _opts) do
    user = conn.assigns[:current_user]
    section_slug = conn.path_params["section_slug"]

    permissions = AuthorizationPolicy.resolve(conn.assigns, section_slug)

    cond do
      AuthorizationPolicy.allowed?(permissions, :preview_instructor_content) ->
        conn

      AuthorizationPolicy.allowed?(permissions, :enter_section) ->
        redirect_path =
          conn
          |> current_path()
          |> String.replace(~r{^(/sections/[^/]+)/(?:preview|instructor)(?=/|\?|$)}, "\\1")

        conn
        |> redirect(to: redirect_path)
        |> halt()

      is_nil(user) ->
        request_path = current_path(conn) |> URI.encode_www_form()

        conn
        |> redirect(to: "/users/log_in?request_path=#{request_path}")
        |> halt()

      true ->
        conn
        |> put_view(OliWeb.PageDeliveryView)
        |> put_status(403)
        |> render("not_authorized.html")
        |> halt()
    end
  end
end
