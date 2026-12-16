defmodule OliWeb.Plugs.SetToken do
  @moduledoc """
  Set the client facing 'user_token' in the socket assigns.

  Not to be confused with the 'user_token' in the session which is used for server side
  authentication.
  """
  import Plug.Conn
  alias OliWeb.UserSocket

  def init(_opts), do: nil

  def call(conn, _opts) do
    case {conn.assigns[:current_user], conn.assigns[:user_session]} do
      {nil, _} ->
        conn

      {_, %{scope: scope}} when not is_nil(scope) ->
        assign(conn, :user_token, nil)

      {user, _} ->
        assign(conn, :user_token, UserSocket.delivery_token(conn, user))
    end
  end
end
