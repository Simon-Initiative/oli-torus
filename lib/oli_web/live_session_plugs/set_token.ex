defmodule OliWeb.LiveSessionPlugs.SetToken do
  @moduledoc """
  Set the client facing 'user_token' in the socket assigns.

  Not to be confused with the 'user_token' in the session which is used for server side
  authentication. In a preview the token is the preview context token, so a preview user is
  never signed.
  """

  import Phoenix.Component, only: [assign: 2]

  alias Oli.Accounts.User

  def on_mount(:default, _params, _session, socket) do
    case {socket.assigns[:current_user], socket.assigns[:user_session],
          socket.assigns[:preview_token]} do
      {%User{}, %{scope: scope}, _} when not is_nil(scope) ->
        {:cont, assign(socket, user_token: nil)}

      {%User{}, _, preview_token} when is_binary(preview_token) ->
        {:cont, assign(socket, user_token: preview_token)}

      {%User{sub: sub}, _, _} ->
        token = Phoenix.Token.sign(socket, "user socket", sub)

        {:cont, assign(socket, user_token: token)}

      _ ->
        {:cont, socket}
    end
  end
end
