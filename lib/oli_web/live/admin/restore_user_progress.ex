defmodule OliWeb.Admin.RestoreUserProgress do
  use OliWeb, :live_view

  on_mount {OliWeb.AuthorAuth, :ensure_authenticated}

  alias Oli.Auditing.Context
  alias Oli.Delivery.Attempts.{Audited, ProgressMergePlan}
  alias Oli.Delivery.Sections.Enrollment
  alias Oli.Repo

  def mount(_, _, socket) do
    {:ok,
     assign(socket,
       merge_enrollment_ids: nil,
       title: "Restore User Progress",
       target_enrollment_id: nil,
       source_enrollment_id: nil,
       result: "",
       true_user: nil,
       all_users: [],
       changes: [],
       user_enrollments: %{},
       commit_done: false
     )}
  end

  defp parse_enrollment_id(value) when is_binary(value) do
    case String.trim(value) do
      "" ->
        nil

      trimmed ->
        case Integer.parse(trimmed) do
          {id, ""} -> id
          _ -> nil
        end
    end
  end

  defp parse_enrollment_id(_), do: nil

  defp build_preview(nil, _), do: {:error, "Set a target enrollment ID."}
  defp build_preview(_, nil), do: {:error, "Set a source enrollment ID."}

  defp build_preview(target_enrollment_id, source_enrollment_id) do
    with {:ok, target_enrollment} <- fetch_enrollment_with_user(target_enrollment_id),
         {:ok, source_enrollment} <- fetch_enrollment_with_user(source_enrollment_id),
         :ok <- ensure_same_section(target_enrollment, source_enrollment) do
      {all_users, true_user, changes} = preview(target_enrollment, source_enrollment)

      {:ok,
       %{
         all_users: all_users,
         true_user: true_user,
         changes: changes,
         user_enrollments: build_user_enrollment_map([target_enrollment, source_enrollment])
       }}
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp ensure_same_section(%Enrollment{section_id: section_id}, %Enrollment{
         section_id: section_id
       }),
       do: :ok

  defp ensure_same_section(_, _),
    do: {:error, "Target and source enrollments must belong to the same section."}

  defp fetch_enrollment_with_user(enrollment_id) do
    case Repo.get(Enrollment, enrollment_id) |> Repo.preload(:user) do
      nil -> {:error, "Enrollment #{enrollment_id} not found."}
      %Enrollment{user: nil} -> {:error, "Enrollment #{enrollment_id} is missing a user."}
      enrollment -> {:ok, enrollment}
    end
  end

  defp build_user_enrollment_map(enrollments) do
    Enum.reduce(enrollments, %{}, fn %Enrollment{id: id, user_id: user_id}, acc ->
      Map.put(acc, user_id, id)
    end)
  end

  def render(assigns) do
    ~H"""
    <div class="alert alert-danger" role="alert">
      <strong>Warning!</strong>
      This is a developer tool and should only be used by developers.  This can result in data loss.
    </div>

    <div class="alert alert-info" role="alert">
      This tool allows you to merge user progress across multiple enrollments into a single, target enrollment.
      This is useful in scenarios where a user is incorrectly enrolled multiple times in a section from different user accounts, and you want to consolidate their progress.
    </div>

    <div>
      <div class="flex flex-col gap-4 md:flex-row">
        <div class="flex-1">
          <label class="block font-semibold" for="target_enrollment_id">Target Enrollment ID</label>
          <input
            type="text"
            id="target_enrollment_id"
            value={@target_enrollment_id || ""}
            phx-hook="TextInputListener"
            phx-value-change="target_enrollment"
            class="w-full p-2 border border-gray-300 rounded"
          />
        </div>

        <div class="flex-1">
          <label class="block font-semibold" for="source_enrollment_id">Source Enrollment ID</label>
          <input
            type="text"
            id="source_enrollment_id"
            value={@source_enrollment_id || ""}
            phx-hook="TextInputListener"
            phx-value-change="source_enrollment"
            class="w-full p-2 border border-gray-300 rounded"
          />
        </div>
      </div>

      <button
        phx-click="preview"
        class="bg-blue-500 hover:bg-blue-700 text-white font-bold py-2 px-4 rounded"
      >
        Preview Changes
      </button>

      <button
        phx-click="commit"
        class="bg-blue-500 hover:bg-blue-700 text-white font-bold py-2 px-4 rounded disabled:opacity-50"
        disabled={@commit_done}
      >
        <%= if @commit_done do %>
          Done!
        <% else %>
          Commit Changes
        <% end %>
      </button>

      <div>{@result}</div>

      <h3>User Records</h3>

      <table>
        <thead>
          <tr>
            <th>TARGET</th>
            <th>ENROLLMENT ID</th>
            <th>ID</th>
            <th>GIVEN NAME</th>
            <th>FAMILY NAME</th>
            <th>EMAIL</th>
          </tr>
        </thead>
        <tbody>
          <%= for user <- @all_users do %>
            <tr>
              <td>
                {if user.id == @true_user.id do
                  "TRUE"
                else
                  ""
                end}
              </td>
              <td>{Map.get(@user_enrollments, user.id, "")}</td>
              <td>{user.id}</td>
              <td>{user.given_name}</td>
              <td>{user.family_name}</td>
              <td>{user.email}</td>
            </tr>
          <% end %>
        </tbody>
      </table>

      <h3>Changes</h3>

      <%= for change <- @changes do %>
        <div>{inspect(change)}</div>
      <% end %>
    </div>
    """
  end

  def handle_event("target_enrollment", %{"value" => value}, socket) do
    {:noreply, assign(socket, target_enrollment_id: parse_enrollment_id(value))}
  end

  def handle_event("source_enrollment", %{"value" => value}, socket) do
    {:noreply, assign(socket, source_enrollment_id: parse_enrollment_id(value))}
  end

  def handle_event("preview", _, socket) do
    case build_preview(socket.assigns.target_enrollment_id, socket.assigns.source_enrollment_id) do
      {:ok,
       %{
         all_users: all_users,
         true_user: true_user,
         changes: changes,
         user_enrollments: user_enrollments
       }} ->
        {:noreply,
         assign(socket,
           all_users: all_users,
           true_user: true_user,
           changes: changes,
           user_enrollments: user_enrollments,
           merge_enrollment_ids:
             {socket.assigns.target_enrollment_id, socket.assigns.source_enrollment_id},
           result: ""
         )}

      {:error, reason} ->
        {:noreply,
         assign(socket,
           result: reason,
           changes: [],
           all_users: [],
           true_user: nil,
           user_enrollments: %{},
           merge_enrollment_ids: nil
         )}
    end
  end

  def handle_event("commit", _, socket) do
    case socket.assigns.merge_enrollment_ids do
      nil ->
        {:noreply, assign(socket, result: "Preview changes before committing.")}

      {target_enrollment_id, source_enrollment_id} ->
        Audited.merge_progress(
          Context.for_actor(socket.assigns.current_author, source: :ui),
          target_enrollment_id,
          source_enrollment_id
        )
        |> case do
          {:ok, _merged} ->
            {:noreply, assign(socket, changes: [], result: "success", commit_done: true)}

          {:error, reason} ->
            {:noreply,
             assign(socket,
               changes: [],
               result: "failed: #{inspect(reason)}",
               commit_done: false
             )}
        end
    end
  end

  defp preview(
         %Enrollment{user: true_user} = target_enrollment,
         %Enrollment{user: source_user} = source_enrollment
       ) do
    # The true user is derived from the target enrollment. Additional enrollments
    # represent alternate accounts whose progress we want to merge in.
    all_users =
      [true_user, source_user]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq_by(& &1.id)

    {all_users, true_user, ProgressMergePlan.plan(target_enrollment, source_enrollment)}
  end
end
