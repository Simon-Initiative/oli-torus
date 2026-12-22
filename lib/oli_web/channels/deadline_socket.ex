defmodule OliWeb.DeadlineSocket do
  @moduledoc """
  Read-only socket that keeps an adaptive exam's timer in step with its deadline.

  Adaptive lessons are plain controller pages, with no LiveView process to push a
  deadline change. `OliWeb.UserSocket` cannot be used: it authenticates with a
  client token that secure assessment sessions deliberately do not receive. This
  socket authenticates with the browser session instead, which Phoenix only loads
  when the request carries a valid CSRF token.

  The socket id is the session's live socket id, so signing out, including
  `POST /secure-assessment/exit`, disconnects it with the session's LiveViews. Other
  revocations do not disconnect it, so the channel checks the session again by its id.
  """
  use Phoenix.Socket

  alias Oli.Accounts

  channel "deadline:*", OliWeb.AttemptDeadlineChannel

  @impl true
  def connect(_params, socket, %{session: %{"user_token" => token} = session}) do
    case Accounts.get_user_session(token) do
      {:ok, %{user: user, token_id: token_id, scope: scope}} ->
        {:ok,
         assign(socket,
           user_id: user.id,
           token_id: token_id,
           scope: scope,
           socket_id: session["user_live_socket_id"]
         )}

      _ ->
        :error
    end
  end

  def connect(_params, _socket, _connect_info), do: :error

  @impl true
  def id(socket), do: socket.assigns.socket_id
end
