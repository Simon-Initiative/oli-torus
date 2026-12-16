defmodule Oli.Plugs.AuthorizeSection do
  import Plug.Conn
  import Phoenix.Controller

  def init(opts), do: opts

  def call(conn, _opts) do
    if Oli.Delivery.AuthorizationPolicy.access(
         conn.assigns,
         action_name(conn),
         conn.path_params["section_slug"]
       ) do
      conn
    else
      conn
      |> put_view(OliWeb.PageDeliveryView)
      |> put_status(403)
      |> render("not_authorized.html")
      |> halt()
    end
  end
end
