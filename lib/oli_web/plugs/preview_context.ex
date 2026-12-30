defmodule OliWeb.Plugs.PreviewContext do
  @moduledoc """
  Resolves the request's preview context (see `OliWeb.PreviewContext.resolve/5`) and, when
  there is one, makes the author's preview user the request's `current_user`.

    * A valid token is applied.
    * An invalid, expired or stale token on an HTML GET of a route that loads the section
      (`:require_section`) re-enters the preview with a fresh context; on any other request it
      is rejected with 403. It never falls back.
    * Without a token, an admin entering a section with no real user, or an Instructor View
      route or a preview entry link (`OliWeb.PreviewContext.entry_path/1`) as an admin who is
      not an instructor of the section, gets a new context. LiveViews
      then put the token in the URL (see `OliWeb.LiveSessionPlugs.SetPreviewContext`).
    * Without a token in a project preview section, an HTML GET enters the preview as the
      logged-in author and any other request is rejected, even with a real user logged in.
    * Anything else is left unchanged.
  """

  import Plug.Conn
  import Phoenix.Controller

  alias Oli.Delivery.Sections
  alias OliWeb.PreviewContext

  @doc false
  def init(opts), do: opts

  @doc """
  Resolves and applies the preview context, or halts with 403 as described in the module doc.
  """
  def call(conn, _opts) do
    conn = fetch_query_params(conn)
    html_get? = html_get?(conn)
    token = PreviewContext.token_from_conn(conn)

    case PreviewContext.resolve(
           token,
           conn.assigns[:current_author],
           conn.assigns[:current_user],
           section(conn, token),
           instructor_view:
             instructor_view?(conn) or PreviewContext.entry_requested?(conn.query_params),
           # A section loaded only from the path (see `section/2`) never starts a preview.
           remint: html_get? and not is_nil(conn.assigns[:section])
         ) do
      :none ->
        conn

      {:ok, context, token, _} ->
        PreviewContext.apply_to_conn(conn, context, token)

      {:error, _reason} when html_get? ->
        # A static layout: the plug may run before the delivery layout is set, and the authoring
        # layout, which would render for a logged-in author, needs assigns that are missing here.
        conn
        |> put_root_layout({OliWeb.LayoutView, :secure_restricted})
        |> put_layout(false)
        |> put_view(OliWeb.PageDeliveryView)
        |> put_status(403)
        |> render("not_authorized.html")
        |> halt()

      {:error, _reason} ->
        conn
        |> send_resp(403, "Forbidden")
        |> halt()
    end
  end

  # Routes without `:require_section` (student dashboard, instructor dashboard preview) never
  # started a preview; the section in the path is loaded only to check a token against it.
  defp section(%Plug.Conn{assigns: %{section: section}}, _token)
       when not is_nil(section),
       do: section

  defp section(%Plug.Conn{path_params: %{"section_slug" => slug}}, token)
       when is_binary(token),
       do: Sections.get_section_by_slug(slug)

  defp section(_conn, _token), do: nil

  defp html_get?(conn), do: conn.method == "GET" and get_format(conn) == "html"

  defp instructor_view?(%Plug.Conn{path_info: ["sections", _slug, "instructor" | _]}), do: true
  defp instructor_view?(_conn), do: false
end
