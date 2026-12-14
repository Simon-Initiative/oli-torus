defmodule OliWeb.DirectedDiscussionChannel do
  use Phoenix.Channel
  alias Oli.Delivery.Sections
  alias Oli.Resources.Collaboration.Post
  alias Phoenix.PubSub

  def join("directed_discussion:" <> section_resource, _, socket) do
    case String.split(section_resource, ":") do
      [section_slug, resource_id] ->
        if Sections.is_enrolled?(socket.assigns.user, section_slug) do
          PubSub.subscribe(Oli.PubSub, collab_space_topic(section_slug, resource_id))
          {:ok, assign(socket, :section_slug, section_slug)}
        else
          {:error, %{reason: "unauthorized"}}
        end

      _ ->
        {:error, %{reason: "unauthorized"}}
    end
  end

  def join(_, _params, _socket) do
    {:error, %{reason: "unauthorized"}}
  end

  def handle_info({:post_created, post, user_id}, socket) do
    deliver(socket, "post_created", %{post: Post.post_response(post), user_id: user_id})
  end

  def handle_info({:post_deleted, post_id, user_id}, socket) do
    deliver(socket, "post_deleted", %{post_id: post_id, user_id: user_id})
  end

  defp deliver(socket, event, data) do
    if Sections.is_enrolled?(socket.assigns.user, socket.assigns.section_slug) do
      push(socket, event, data)
      {:noreply, socket}
    else
      {:stop, :normal, socket}
    end
  end

  def collab_space_topic(section_slug, resource_id),
    do: "collab_space_#{section_slug}_#{resource_id}"
end
