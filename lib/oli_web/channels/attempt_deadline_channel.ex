defmodule OliWeb.AttemptDeadlineChannel do
  @moduledoc """
  Pushes the deadline of one open graded attempt to its adaptive lesson.

  Joining checks the same policy as the attempt's other requests: the attempt must
  belong to the session's user and still be open, and a secure assessment session
  may only watch the exam it was admitted to. The channel then sends the current
  deadline, which also corrects a timer that loaded before a change, and forwards
  every later change. It never accepts input from the browser.

  Like the secure assessment LiveView hook, it checks the session and the attempt
  again before every push. A revoked session, a submitted attempt, or an exam made
  secure for an ordinary session closes the channel instead.
  """
  use Phoenix.Channel

  alias Oli.Accounts
  alias Oli.Delivery.Attempts.Core
  alias Oli.Delivery.SecureAssessments
  alias Oli.Delivery.Settings.InProgressDeadlines
  alias OliWeb.Delivery.Student.Utils

  @impl true
  def join("deadline:" <> guid, _payload, socket) do
    # Subscribe before reading the attempt, so a change saved meanwhile still arrives.
    # This PubSub topic differs from the channel topic, which Phoenix also subscribes to.
    # A refused join ends the channel process, which drops the subscription.
    with :ok <- authorize(socket, guid),
         :ok <- InProgressDeadlines.subscribe(guid),
         %{revision: %{graded: true}} = attempt <- open_attempt(guid) do
      send(self(), {:snapshot, attempt})
      {:ok, assign(socket, attempt_guid: guid, deadline_version: 0)}
    else
      _ -> {:error, %{reason: "unauthorized"}}
    end
  end

  @impl true
  # A change that arrived while joining was already pushed. The attempt read before
  # it may lack its extra time, so the snapshot would undo it.
  def handle_info({:snapshot, _attempt}, %{assigns: %{deadline_version: version}} = socket)
      when version > 0,
      do: {:noreply, socket}

  def handle_info({:snapshot, attempt}, socket) do
    case authorize(socket, socket.assigns.attempt_guid) do
      :ok ->
        attempt
        |> InProgressDeadlines.current_timing()
        |> push_deadline(socket)

        {:noreply, socket}

      _ ->
        {:stop, :normal, socket}
    end
  end

  # Versions only grow, so a change that arrives after a newer one is stale.
  def handle_info({:deadline_changed, %{version: version} = change}, socket) do
    case version > socket.assigns.deadline_version do
      true -> push_if_authorized(change, version, socket)
      false -> {:noreply, socket}
    end
  end

  @impl true
  def handle_in(_event, _payload, socket), do: {:noreply, socket}

  defp push_if_authorized(change, version, socket) do
    case authorize(socket, socket.assigns.attempt_guid) do
      :ok ->
        push_deadline(change, socket)
        {:noreply, assign(socket, deadline_version: version)}

      _ ->
        {:stop, :normal, socket}
    end
  end

  # The session must still exist with the scope it connected with, and the attempt
  # must still be this user's open attempt under the current secure delivery policy.
  defp authorize(socket, guid) do
    %{user_id: user_id, token_id: token_id, scope: scope} = socket.assigns

    with {:ok, %{user: %{id: ^user_id}, scope: ^scope}} <-
           Accounts.get_user_session_by_id(token_id),
         {:ok, [%{user_id: ^user_id, lifecycle_state: :active} = target]} <-
           SecureAssessments.resolve_attempts(:resource, [guid]),
         {:ok, _} <- SecureAssessments.authorize(scope, user_id, :dependency_read, target) do
      :ok
    else
      _ -> :unauthorized
    end
  end

  defp open_attempt(guid) do
    case Core.get_resource_attempt(attempt_guid: guid) do
      nil -> nil
      attempt -> Oli.Repo.preload(attempt, [:revision, :resource_access])
    end
  end

  defp push_deadline(timing, socket),
    do: push(socket, "deadline_changed", Utils.deadline_reply(timing, DateTime.utc_now()))
end
