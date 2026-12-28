defmodule Oli.Delivery.Attempts.Audited.ProgressMerge do
  @moduledoc false
  # Merge of a learner's progress from another of their accounts for
  # `Oli.Delivery.Attempts.Audited`. Moved here from the private `process/2` of
  # `OliWeb.Admin.RestoreUserProgress`, which applied the change list of the preview with
  # `{:ok, _} =` matches; the plan is now computed again under locks, so a stale preview is
  # never applied, and a failed write rolls the merge back with an error.

  import Ecto.Query, only: [from: 2]

  alias Oli.Auditing.Context
  alias Oli.Delivery.Attempts.Audited.Support
  alias Oli.Delivery.Attempts.Core.{ResourceAccess, ResourceAttempt}
  alias Oli.Delivery.Attempts.ProgressMergePlan
  alias Oli.Delivery.Sections.{Enrollment, Section}
  alias Oli.Repo

  # Pages listed in the event; `page_count` keeps the total
  @max_pages 80

  def merge(%Context{} = context, target_enrollment_id, source_enrollment_id) do
    Support.transaction(fn ->
      with {:ok, target, source} <- lock_enrollments(target_enrollment_id, source_enrollment_id) do
        lock_accesses(target, source)

        with {:ok, pages} <- apply_plan(ProgressMergePlan.plan(target, source), target),
             :ok <- record(context, target, source, pages) do
          {:ok, map_size(pages)}
        end
      end
    end)
  end

  # Both enrollments, locked in ID order, which must belong to the same section
  defp lock_enrollments(target_id, source_id) do
    from(e in Enrollment,
      where: e.id in ^[target_id, source_id],
      order_by: e.id,
      lock: "FOR UPDATE"
    )
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
    |> case do
      %{
        ^target_id => %{section_id: section_id} = target,
        ^source_id => %{section_id: section_id} = source
      } ->
        {:ok, target, source}

      _ ->
        {:error, :not_found}
    end
  end

  defp lock_accesses(target, source) do
    from(access in ResourceAccess,
      where:
        access.section_id == ^target.section_id and
          access.user_id in ^[target.user_id, source.user_id],
      order_by: access.id,
      lock: "FOR UPDATE"
    )
    |> Repo.all()
  end

  # Applies each change and returns what happened to each page, by resource ID
  defp apply_plan(changes, target) do
    Enum.reduce_while(changes, {:ok, %{}}, fn change, {:ok, pages} ->
      case apply_change(change, target) do
        {:ok, resource_id, page} -> {:cont, {:ok, Map.put(pages, resource_id, page)}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp apply_change({:reassign, access_id}, target) do
    access = Repo.get!(ResourceAccess, access_id)

    access
    |> Ecto.Changeset.change(user_id: target.user_id)
    |> Ecto.Changeset.unique_constraint(:entry, name: :resource_accesses_unique_index)
    |> Repo.update()
    |> case do
      {:ok, _} ->
        {:ok, access.resource_id,
         %{
           "action" => "reassigned",
           "resource_access_id" => access.id,
           "score" => access.score,
           "out_of" => access.out_of
         }}

      error ->
        error
    end
  end

  defp apply_change({:copy_score, from_id, to_id}, _target) do
    from_access = Repo.get!(ResourceAccess, from_id)
    to_access = Repo.get!(ResourceAccess, to_id)

    with {:ok, _} <-
           to_access
           |> Ecto.Changeset.change(score: from_access.score, out_of: from_access.out_of)
           |> Repo.update() do
      moved = move_attempts(from_id, to_id)

      {:ok, to_access.resource_id,
       %{
         "action" => "score_copied",
         "from_access_id" => from_id,
         "to_access_id" => to_id,
         "score_before" => to_access.score,
         "score_after" => from_access.score,
         "out_of" => from_access.out_of,
         "attempts_moved" => moved
       }}
    end
  end

  # The source's attempts move only when the target's access has none
  defp move_attempts(from_id, to_id) do
    case Repo.exists?(from(ra in ResourceAttempt, where: ra.resource_access_id == ^to_id)) do
      true ->
        0

      false ->
        {moved, _} =
          from(ra in ResourceAttempt, where: ra.resource_access_id == ^from_id)
          |> Repo.update_all(
            set: [
              resource_access_id: to_id,
              updated_at: DateTime.truncate(DateTime.utc_now(), :second)
            ]
          )

        moved
    end
  end

  # A merge that moved nothing records nothing
  defp record(_context, _target, _source, pages) when map_size(pages) == 0, do: :ok

  defp record(context, target, source, pages) do
    section = Repo.get!(Section, target.section_id)
    source_label = user_label(source.user_id)

    listed =
      pages
      |> Enum.sort_by(fn {resource_id, _page} -> resource_id end)
      |> Enum.take(@max_pages)
      |> Map.new(fn {resource_id, page} -> {Integer.to_string(resource_id), page} end)

    Support.record(context, %{
      event_type: :learner_progress_merged,
      entity: {:enrollment, target.id, %{}},
      scope: Support.scope(section, nil),
      affected: {:user, target.user_id},
      event_key: "enrollment:#{target.id}:progress_merged:#{source.id}",
      refs: [%{role: :source, type: :user, id: source.user_id, label: source_label}],
      details:
        %{
          "source_enrollment_id" => source.id,
          "page_count" => map_size(pages),
          "pages" => listed
        }
        |> maybe_put("pages_truncated", map_size(pages) > @max_pages)
    })
  end

  defp user_label(user_id) do
    from(u in Oli.Accounts.User, where: u.id == ^user_id, select: u.name)
    |> Repo.one()
  end

  defp maybe_put(map, key, true), do: Map.put(map, key, true)
  defp maybe_put(map, _key, false), do: map
end
