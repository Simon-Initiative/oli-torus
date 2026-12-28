defmodule Oli.Delivery.Attempts.ProgressMergePlan do
  @moduledoc """
  Plans the merge of a learner's progress from a source enrollment into a target enrollment
  of the same section: the target is the learner's true account, the source another of their
  accounts. Reads only; `Oli.Delivery.Attempts.Audited.merge_progress/3` applies the plan.

  For each page the source account visited:

    * on a practice page the target never opened, the source's access is reassigned to the
      target (`{:reassign, access_id}`);
    * on a graded page the target never opened, the source's most recently scored access is
      reassigned to the target;
    * on a graded page the target opened without a score, the score of the source's most
      recently scored access is copied to the target's access, and its attempts move with it
      when the target has none (`{:copy_score, from_access_id, to_access_id}`).

  Pages the target already has progress on are left untouched.
  """

  import Ecto.Query, only: [from: 2]

  alias Oli.Delivery.Attempts.Core.ResourceAccess
  alias Oli.Delivery.Sections.Enrollment
  alias Oli.Repo
  alias Oli.Resources.Revision

  @type change ::
          {:reassign, pos_integer()} | {:copy_score, pos_integer(), pos_integer()}

  @doc """
  Returns the changes that merge the progress of `source` into `target`, two enrollments of
  the same section, in page order.
  """
  @spec plan(%Enrollment{}, %Enrollment{}) :: [change()]
  def plan(
        %Enrollment{section_id: section_id, user_id: target_user_id},
        %Enrollment{section_id: section_id, user_id: source_user_id}
      )
      when target_user_id != source_user_id do
    section_id
    |> accesses([target_user_id, source_user_id])
    |> Enum.group_by(& &1.resource_id)
    |> Enum.sort_by(fn {resource_id, _accesses} -> resource_id end)
    |> Enum.flat_map(fn {resource_id, accesses} ->
      {target, others} = Enum.split_with(accesses, &(&1.user_id == target_user_id))

      page_change(graded?(resource_id), List.first(target), others)
    end)
  end

  def plan(%Enrollment{}, %Enrollment{}), do: []

  # A practice page: only one the target never opened
  defp page_change(false, nil, [most_recent | _]), do: [{:reassign, most_recent.id}]
  defp page_change(false, _target, _others), do: []

  # A graded page: the most recently scored access of the source, unless the target has a score
  defp page_change(true, target, others) do
    case {target, Enum.find(others, &(not is_nil(&1.score)))} do
      {_target, nil} -> []
      {nil, scored} -> [{:reassign, scored.id}]
      {%ResourceAccess{score: nil, id: to_id}, scored} -> [{:copy_score, scored.id, to_id}]
      {_scored_target, _scored} -> []
    end
  end

  # Most recent first, as the most recent access of the source wins
  defp accesses(section_id, user_ids) do
    from(access in ResourceAccess,
      where: access.section_id == ^section_id and access.user_id in ^user_ids,
      order_by: [desc: access.inserted_at]
    )
    |> Repo.all()
  end

  defp graded?(resource_id) do
    from(revision in Revision,
      where: revision.resource_id == ^resource_id,
      limit: 1,
      select: revision.graded
    )
    |> Repo.one()
    |> Kernel.==(true)
  end
end
