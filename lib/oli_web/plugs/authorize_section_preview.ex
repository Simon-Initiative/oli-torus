defmodule Oli.Plugs.AuthorizeSectionPreview do
  import Plug.Conn
  import Phoenix.Controller

  alias Oli.Accounts
  alias Oli.Delivery.Sections
  alias OliWeb.PreviewContext

  # We only allow access to preview mode if the user is logged in as an instructor
  # enrolled in the course section, or as an admin author. If the user is enrolled as a student,
  # we redirect out of this mode to render the page in regular delivery mode. In a preview the
  # instructor role is read from the real login, not from the preview user (see
  # `OliWeb.PreviewContext.real_user/1`), so a preview reaches the student view instead.
  # A Full Course Preview section (`type: :preview`) is student-only, so everyone,
  # including instructors and admins, is sent to regular delivery mode.

  def init(opts), do: opts

  def call(conn, _opts) do
    user = conn.assigns[:current_user]
    author = conn.assigns[:current_author]
    section_slug = conn.path_params["section_slug"]

    cond do
      match?(%{type: :preview}, conn.assigns[:section]) ->
        redirect_to_delivery(conn)

      Accounts.is_admin?(author) or
          Sections.is_instructor?(PreviewContext.real_user(conn.assigns), section_slug) ->
        conn

      not is_nil(user) and Sections.is_enrolled?(user.id, section_slug) ->
        redirect_to_delivery(conn)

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

  defp redirect_to_delivery(conn) do
    redirect_path =
      conn
      |> current_path()
      |> String.replace(~r{^(/sections/[^/]+)/(?:preview|instructor)(?=/|\?|$)}, "\\1")

    conn
    |> redirect(to: redirect_path)
    |> halt()
  end
end
