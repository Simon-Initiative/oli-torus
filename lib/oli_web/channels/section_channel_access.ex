defmodule OliWeb.SectionChannelAccess do
  @moduledoc false
  import Phoenix.Channel, only: [push: 3]
  import Phoenix.Socket, only: [assign: 3]

  alias Oli.Delivery.AuthorizationPolicy
  alias Oli.Delivery.Sections.Section
  alias Phoenix.PubSub

  @doc "Subscribes before checking membership so a concurrent roster change is queued."
  def join(socket, %Section{id: id, slug: slug}) do
    PubSub.subscribe(Oli.PubSub, "roster_access:#{id}")
    socket = assign(socket, :section_slug, slug)

    case recheck(socket) do
      {:noreply, socket} -> {:ok, socket}
      {:stop, :normal, _} -> {:error, %{reason: "unauthorized"}}
    end
  end

  @doc "Revalidates a channel when its user is named in a roster notification."
  def roster_changed(socket, users) do
    if MapSet.member?(users, socket.assigns.user_id),
      do: recheck(socket),
      else: {:noreply, socket}
  end

  @doc "Checks the current role before pushing protected section data."
  def deliver(socket, event, payload) do
    case recheck(socket) do
      {:noreply, socket} ->
        push(socket, event, payload)
        {:noreply, socket}

      stop ->
        stop
    end
  end

  defp recheck(socket) do
    if AuthorizationPolicy.access(
         %Oli.Accounts.User{id: socket.assigns.user_id},
         :read_section_state,
         socket.assigns.section_slug
       ) do
      {:noreply, socket}
    else
      {:stop, :normal, socket}
    end
  end
end
