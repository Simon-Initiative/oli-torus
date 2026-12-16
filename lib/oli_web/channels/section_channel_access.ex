defmodule OliWeb.SectionChannelAccess do
  @moduledoc false
  import Phoenix.Channel, only: [push: 3]
  import Phoenix.Socket, only: [assign: 3]

  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Section
  alias Phoenix.PubSub

  # Bound the lifetime of the cached decision for changes outside roster sync
  # and missed notifications, without polling idle channels.
  @recheck_ms 1_000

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

  @doc "Delivers an event with a bounded cache for the active membership decision."
  def deliver(socket, event, payload) do
    validation =
      if System.monotonic_time(:millisecond) < socket.assigns.recheck_at,
        do: {:noreply, socket},
        else: recheck(socket)

    case validation do
      {:noreply, socket} ->
        push(socket, event, payload)
        {:noreply, socket}

      stop ->
        stop
    end
  end

  defp recheck(socket) do
    checked_at = System.monotonic_time(:millisecond)

    if Sections.is_enrolled?(socket.assigns.user_id, socket.assigns.section_slug) do
      {:noreply, assign(socket, :recheck_at, checked_at + @recheck_ms)}
    else
      {:stop, :normal, socket}
    end
  end
end
