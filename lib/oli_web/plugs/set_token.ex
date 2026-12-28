defmodule OliWeb.Plugs.SetToken do
  @moduledoc """
  Set the client facing 'user_token' in the socket assigns.

  Not to be confused with the 'user_token' in the session which is used for server side
  authentication. In a preview the token is the preview context token, so a preview user is
  never signed.
  """
  import Plug.Conn

  def init(_opts), do: nil

  def call(conn, _opts) do
    case {conn.assigns[:current_user], conn.assigns[:user_session], conn.assigns[:preview_token]} do
      {nil, _, _} ->
        conn

      {_, %{scope: scope}, _} when not is_nil(scope) ->
        assign(conn, :user_token, nil)

      {_, _, preview_token} when is_binary(preview_token) ->
        assign(conn, :user_token, preview_token)

      {user, _, _} ->
        token = Phoenix.Token.sign(conn, "user socket", user.sub)
        assign(conn, :user_token, token)
    end
  end
end
