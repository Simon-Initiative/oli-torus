defmodule OliWeb.UserSocket do
  use Phoenix.Socket

  ## Channels
  # channel "room:*", OliWeb.RoomChannel

  channel "user_global_state:*", OliWeb.GlobalUserStateChannel
  channel "user_section_state:*", OliWeb.SectionUserStateChannel
  channel "directed_discussion:*", OliWeb.DirectedDiscussionChannel
  channel "clickhouse_chunk_logs:*", OliWeb.ClickhouseChunkLogsChannel

  @doc "Signs the local account ID used by delivery channels."
  def delivery_token(conn_or_socket, %Oli.Accounts.User{id: id}) do
    Phoenix.Token.sign(conn_or_socket, "user socket", {:delivery_user, id})
  end

  # Socket params are passed from the client and can
  # be used to verify and authenticate a user. After
  # verification, you can put default assigns into
  # the socket that will be set for all channels, ie
  #
  #     {:ok, assign(socket, :user_id, verified_user_id)}
  #
  # To deny connection, return `:error`.
  #
  # See `Phoenix.Token` documentation for examples in
  # performing token verification on connect.
  def connect(%{"token" => token}, socket, _connect_info) do
    # max_age: 1209600 is equivalent to two weeks in seconds
    case Phoenix.Token.verify(socket, "user socket", token, max_age: 1_209_600) do
      {:ok, {:delivery_user, id}} when is_integer(id) ->
        {:ok, assign(socket, :user_id, id)}

      {:ok, user_id} ->
        {:ok, assign(socket, :user, user_id)}

      {:error, _} ->
        :error
    end
  end

  # Socket id's are topics that allow you to identify all sockets for a given user:
  #
  #     def id(socket), do: "user_socket:#{socket.assigns.user_id}"
  #
  # Would allow you to broadcast a "disconnect" event and terminate
  # all active sockets and channels for a given user:
  #
  #     OliWeb.Endpoint.broadcast("user_socket:#{user.id}", "disconnect", %{})
  #
  # Returning `nil` makes this socket anonymous.
  def id(_socket), do: nil
end
