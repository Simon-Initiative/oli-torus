defmodule OliWeb.SectionUserStateChannel do
  use Phoenix.Channel

  alias Oli.Delivery.{ExtrinsicState, Sections}
  alias Phoenix.PubSub

  def join("user_section_state:" <> scope, _, %{assigns: %{user: actor_id}} = socket) do
    with [slug, id] <- String.split(scope, ":"),
         {user_id, ""} <- Integer.parse(id),
         true <- to_string(actor_id) == id and Sections.is_enrolled?(user_id, slug) do
      send(self(), :after_join)
      {:ok, assign(socket, section_slug: slug, user_id: user_id)}
    else
      _ -> {:error, %{reason: "unauthorized"}}
    end
  end

  def join(_, _, _), do: {:error, %{reason: "unauthorized"}}

  def handle_info(:after_join, socket) do
    %{section_slug: slug, user_id: user_id} = socket.assigns
    PubSub.subscribe(Oli.PubSub, socket.topic)

    with true <- Sections.is_enrolled?(user_id, slug),
         {:ok, state} <- ExtrinsicState.read_section(user_id, slug) do
      push(socket, "state", state)
      {:noreply, socket}
    else
      _ -> {:stop, :normal, socket}
    end
  end

  def handle_info({event, msg}, socket) when event in [:delta, :deletion] do
    if Sections.is_enrolled?(socket.assigns.user_id, socket.assigns.section_slug) do
      push(socket, Atom.to_string(event), msg)
      {:noreply, socket}
    else
      {:stop, :normal, socket}
    end
  end
end
