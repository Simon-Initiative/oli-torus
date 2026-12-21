defmodule Oli.Plugs.RequireIndependentInstructor do
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    current_user = conn.assigns[:current_user]

    if Oli.Delivery.AuthorizationPolicy.access(current_user, :create_section, :direct) do
      conn
    else
      conn
      |> resp(403, "Forbidden")
      |> halt()
    end
  end
end
