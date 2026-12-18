defmodule OliWeb.UserSocket do
  use Phoenix.Socket

  alias Oli.Accounts
  alias Oli.Accounts.Author
  alias Oli.Delivery.PreviewContext, as: Context
  alias OliWeb.PreviewContext

  ## Channels
  # channel "room:*", OliWeb.RoomChannel

  channel "user_global_state:*", OliWeb.GlobalUserStateChannel
  channel "user_section_state:*", OliWeb.SectionUserStateChannel
  channel "directed_discussion:*", OliWeb.DirectedDiscussionChannel
  channel "clickhouse_chunk_logs:*", OliWeb.ClickhouseChunkLogsChannel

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
  #
  # In a preview the token is a preview context token (see `OliWeb.Plugs.SetToken`). It is
  # accepted only for the author logged in to the browser session, and identifies the
  # author's current preview user.
  def connect(%{"token" => token}, socket, connect_info) do
    # max_age: 1209600 is equivalent to two weeks in seconds
    case Phoenix.Token.verify(socket, "user socket", token, max_age: 1_209_600) do
      {:ok, user_id} ->
        {:ok, assign(socket, :user, user_id)}

      {:error, _} ->
        connect_preview(token, socket, connect_info)
    end
  end

  defp connect_preview(token, socket, connect_info) do
    with {:ok, %{author_id: author_id, preview_user_id: preview_user_id}} <-
           PreviewContext.verify(token),
         %Author{id: ^author_id} = author <- session_author(connect_info),
         {:ok, context} <- Context.validate(author, preview_user_id, nil) do
      {:ok, assign(socket, :user, context.preview_user.sub)}
    else
      _ -> :error
    end
  end

  defp session_author(%{session: %{"author_token" => author_token}}),
    do: Accounts.get_author_by_session_token(author_token)

  defp session_author(_connect_info), do: nil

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
