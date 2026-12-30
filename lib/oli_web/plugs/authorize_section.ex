defmodule Oli.Plugs.AuthorizeSection do
  import Plug.Conn
  import Phoenix.Controller

  alias Oli.Accounts
  alias Oli.Delivery.Sections

  def init(opts), do: opts

  # A project preview section (`type: :preview`) has no management features, not even for admins.
  def call(%{assigns: %{section: %{type: :preview}}} = conn, _opts), do: not_authorized(conn)

  def call(conn, _opts) do
    case Accounts.is_admin?(conn.assigns[:current_author]) or is_instructor?(conn) do
      true -> conn
      false -> not_authorized(conn)
    end
  end

  defp not_authorized(conn) do
    conn
    |> put_view(OliWeb.PageDeliveryView)
    |> put_status(403)
    |> render("not_authorized.html")
    |> halt()
  end

  defp is_instructor?(conn),
    do: Sections.is_instructor?(conn.assigns[:current_user], conn.path_params["section_slug"])
end
