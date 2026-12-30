defmodule Oli.Delivery.Settings.TimeReductionGuard do
  @moduledoc """
  Refuses a settings change that would take time away from a student who has the
  assessment open. It reads the impact `InProgressDeadlines` computes, so every writer
  applies the same rule inside its own transaction, before it repairs any job.

  A change takes time away from an open attempt when:

    * its cutoff appears, or moves earlier than a cutoff still in the future, or
    * its deadline is still in the future and moves earlier, even with late submissions
      allowed, because the work would be marked late.

  A deadline added where there was none, with late submissions allowed, is permitted:
  abandoned attempts stay open and would otherwise block the assessment's settings. A
  deadline that already passed does not count.
  """

  import Ecto.Query, only: [from: 2]

  alias Oli.Accounts.User
  alias Oli.Repo

  @type conflict :: %{
          resource_id: pos_integer(),
          cut_off: [pos_integer()],
          marked_late: [pos_integer()]
        }

  @doc "Returns `:ok`, or the conflicts of a change that would take time away."
  @spec check([map()]) :: :ok | {:error, {:shortens_in_progress, [conflict()]}}
  def check(impacts) do
    case conflicts(impacts) do
      [] -> :ok
      conflicts -> {:error, {:shortens_in_progress, conflicts}}
    end
  end

  @doc """
  Lists, per assessment in resource ID order, the students who would lose time. A student
  who would be cut off earlier is not repeated among those who would be marked late.
  """
  @spec conflicts([map()]) :: [conflict()]
  def conflicts(impacts) do
    now = DateTime.utc_now()

    impacts
    |> Enum.group_by(& &1.resource_id)
    |> Enum.sort()
    |> Enum.flat_map(fn {resource_id, rows} ->
      {cut_off, kept} = Enum.split_with(rows, &cut_off?(&1, now))
      marked_late = Enum.filter(kept, &marked_late?(&1, now))

      case {cut_off, marked_late} do
        {[], []} ->
          []

        _ ->
          [%{resource_id: resource_id, cut_off: users(cut_off), marked_late: users(marked_late)}]
      end
    end)
  end

  @doc "Returns, by ID, the students with `ids`, with only the fields their display name needs."
  @spec students([pos_integer()]) :: %{pos_integer() => User.t()}
  def students(ids) do
    from(u in User,
      where: u.id in ^ids,
      select: {u.id, struct(u, [:id, :guest, :name, :given_name, :family_name])}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp users(rows), do: rows |> Enum.map(& &1.user_id) |> Enum.uniq() |> Enum.sort()

  defp cut_off?(%{current: %{cutoff: nil}}, _now), do: false
  defp cut_off?(%{previous: %{cutoff: nil}}, _now), do: true

  defp cut_off?(%{previous: previous, current: current}, now),
    do: moved_earlier?(previous.cutoff, current.cutoff, now)

  defp marked_late?(%{previous: %{deadline: nil}}, _now), do: false
  defp marked_late?(%{current: %{deadline: nil}}, _now), do: false

  defp marked_late?(%{previous: previous, current: current}, now),
    do: moved_earlier?(previous.deadline, current.deadline, now)

  defp moved_earlier?(old, new, now),
    do: DateTime.compare(old, now) == :gt and DateTime.compare(new, old) == :lt
end
