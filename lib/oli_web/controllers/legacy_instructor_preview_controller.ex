defmodule OliWeb.LegacyInstructorPreviewController do
  @moduledoc """
  Redirects legacy `/sections/:section_slug/preview/...` instructor preview links to the
  matching `/sections/:section_slug/instructor/...` route, preserving the remaining path
  and the query string (including `return_to`).

  Authorization runs in the router pipeline before this action.
  """

  use OliWeb, :controller

  @doc """
  Redirects the current legacy preview request to its `/instructor` equivalent.
  """
  def redirect_to_instructor(conn, _params) do
    path =
      conn.path_params
      |> Map.get("path", [])
      |> Enum.map_join(fn segment -> "/" <> URI.encode(segment, &URI.char_unreserved?/1) end)

    query =
      case Plug.Conn.Query.encode(conn.query_params) do
        "" -> ""
        query_string -> "?" <> query_string
      end

    redirect(conn, to: "/sections/#{conn.assigns.section.slug}/instructor#{path}#{query}")
  end
end
