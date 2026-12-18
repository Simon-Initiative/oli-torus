defmodule OliWeb.SectionUserStateChannel do
  use Phoenix.Channel

  alias Oli.Delivery.{ExtrinsicState, Sections}
  alias Oli.Delivery.Sections.Section
  alias OliWeb.SectionChannelAccess
  alias Phoenix.PubSub

  def join("user_section_state:" <> scope, _, %{assigns: %{user_id: user_id}} = socket) do
    with [slug, id] <- String.split(scope, ":"),
         true <- Integer.to_string(user_id) == id,
         %Section{} = section <- Sections.get_section_by(slug: slug),
         {:ok, socket} <- SectionChannelAccess.join(socket, section) do
      send(self(), :after_join)
      {:ok, socket}
    else
      _ -> {:error, %{reason: "unauthorized"}}
    end
  end

  def join(_, _, _), do: {:error, %{reason: "unauthorized"}}

  def handle_info(:after_join, socket) do
    %{section_slug: slug, user_id: user_id} = socket.assigns
    PubSub.subscribe(Oli.PubSub, socket.topic)

    with true <-
           Oli.Delivery.AuthorizationPolicy.access(
             %Oli.Accounts.User{id: user_id},
             :read_section_state,
             slug
           ),
         {:ok, state} <- ExtrinsicState.read_section(user_id, slug) do
      push(socket, "state", state)
      {:noreply, socket}
    else
      _ -> {:stop, :normal, socket}
    end
  end

  def handle_info({event, msg}, socket) when event in [:delta, :deletion] do
    SectionChannelAccess.deliver(socket, Atom.to_string(event), msg)
  end

  def handle_info({:roster_access_changed, users}, socket) do
    SectionChannelAccess.roster_changed(socket, users)
  end
end
