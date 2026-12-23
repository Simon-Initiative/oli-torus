defmodule Oli.Delivery.Sections.Audited.Schedule do
  @moduledoc false
  # The schedule of a section: moved here from `Oli.Delivery.Sections.Scheduling.update/3`,
  # which ran its `UPDATE` without a lock or a before-state, and `clear/1`.
  #
  # Both take the section lock (`FOR NO KEY UPDATE`: it serializes with the other writers of
  # the section's resources without blocking inserts that reference the section, such as a
  # student's first page access), lock and read the affected rows in ID order as the
  # before-state, take the written schedule from the write itself (`RETURNING`), and record one
  # `curriculum_schedule_changed` per section resource whose schedule changed, in one insert.
  # Caches are cleared after the commit, as before.

  import Ecto.Query, only: [from: 2]

  alias Oli.Auditing.{Changes, Context, EntityId}
  alias Oli.Auditing.EventCatalog.Fields
  alias Oli.Delivery.DepotCoordinator
  alias Oli.Delivery.Sections.{Scheduling, Section, SectionCache, SectionResource}
  alias Oli.Delivery.Sections.SectionResourceDepot
  alias Oli.Delivery.Sections.Audited.Support
  alias Oli.Delivery.Settings.InProgressDeadlines
  alias Oli.Delivery.Settings.TimeReductionGuard
  alias Oli.Repo
  alias Oli.Resources.Revision

  @doc "Reconciles open attempts using the schedule actually returned by the update."
  def update(%Context{} = context, %Section{} = section, updates, timezone) do
    with false <- Repo.in_transaction?(),
         {:ok, sql, params, ids} <-
           Scheduling.update_statement(updates, timezone, section.preferred_scheduling_time) do
      Repo.transaction(fn ->
        with {:ok, _section} <- Support.lock_section(section.id),
             before = schedule(section.id, :id, ids),
             {:ok, result} <- write_schedule(sql, section.id, params),
             after_write = written(result, before),
             {:ok, summary, counts} <- reconcile(section, before, after_write),
             :ok <- record(context, section.id, before, after_write, counts) do
          {result.num_rows, summary}
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
      |> invalidate(section)
    else
      true ->
        {:error, :nested_transaction}

      # Nothing to write: the caches are cleared, as before, and nothing is recorded
      {:ok, :empty} ->
        invalidate({:ok, {0, nil}}, section)

      {:error, _reason} = error ->
        error
    end
  end

  @doc "Clears dates and recomputes any remaining individual or time-limit cutoffs."
  def clear(%Context{} = context, %Section{} = section) do
    case Repo.in_transaction?() do
      true ->
        {:error, :nested_transaction}

      false ->
        Repo.transaction(fn ->
          with {:ok, _section} <- Support.lock_section(section.id),
               before = schedule(section.id, :dated, nil),
               {count, rows} <- clear_dates(Map.keys(before)),
               after_write = cleared(rows, before),
               {:ok, summary, counts} <- reconcile(section, before, after_write),
               :ok <- record(context, section.id, before, after_write, counts) do
            {count, summary}
          else
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
        |> invalidate(section)
    end
  end

  # The raw write of an update: the statement of `Scheduling.update_statement/3`
  defp write_schedule(sql, section_id, params), do: Repo.query(sql, [section_id | params])

  # The raw write of a clear
  defp clear_dates(ids) do
    from(sr in SectionResource,
      where: sr.id in ^ids,
      select: %{
        id: sr.id,
        scheduling_type: sr.scheduling_type,
        start_date: sr.start_date,
        end_date: sr.end_date,
        manually_scheduled: sr.manually_scheduled,
        removed_from_schedule: sr.removed_from_schedule
      }
    )
    |> Repo.update_all(set: [start_date: nil, end_date: nil, removed_from_schedule: false])
  end

  # The cleared schedule returned by the update, completed with the resource and title.
  defp cleared(rows, before) do
    Map.new(rows, fn %{id: id} = row ->
      %{resource_id: resource_id, title: title} = Map.fetch!(before, id)
      {id, row |> Map.delete(:id) |> Map.merge(%{resource_id: resource_id, title: title})}
    end)
  end

  # A start-date shift can move the end date too. Compare the persisted schedule
  # against the locked settings so time limits and student overrides still apply.
  # Runs before the audit so each event can carry its open-attempt counts.
  defp reconcile(section, before, after_write) do
    # Time reduction guard: nothing of the schedule is saved if any change takes time away
    InProgressDeadlines.reconcile_bulk(
      section,
      pairs(before, after_write),
      &TimeReductionGuard.check/1
    )
  end

  defp pairs(before, after_write) do
    for {id, schedule} <- after_write do
      resource = Map.fetch!(before, id)
      {resource, Map.merge(resource, schedule)}
    end
  end

  defp invalidate({:ok, {count, summary}}, section) do
    SectionCache.clear(section.slug)
    DepotCoordinator.clear(SectionResourceDepot.depot_desc(), section.id)
    maybe_broadcast(summary)
    {:ok, count}
  end

  defp invalidate(error, _section), do: error

  # Open-attempt counts only when the change could move a cutoff, as for settings edits.
  defp impact_details(old, new, counts) do
    case InProgressDeadlines.timing_changed?(old, Map.merge(old, new)) do
      true -> InProgressDeadlines.audit_details(Map.get(counts, old.resource_id))
      false -> %{}
    end
  end

  defp maybe_broadcast(nil), do: :ok
  defp maybe_broadcast(summary), do: InProgressDeadlines.broadcast(summary)

  # The schedule the `UPDATE` returned, by ID, loaded into the schedule's types (so it compares
  # with the before-state) and completed with the resource and title, which it does not change.
  defp written(%{columns: columns, rows: rows}, before) do
    Map.new(rows, fn row ->
      %SectionResource{} = written = Repo.load(SectionResource, {columns, row})
      %{resource_id: resource_id, title: title} = Map.fetch!(before, written.id)

      {written.id,
       %{
         resource_id: resource_id,
         title: title,
         scheduling_type: written.scheduling_type,
         start_date: written.start_date,
         end_date: written.end_date,
         manually_scheduled: written.manually_scheduled,
         removed_from_schedule: written.removed_from_schedule
       }}
    end)
  end

  # The schedule of the section's resources with `ids` (`:id`) or with a date (`:dated`), by
  # ID, with the title for the snapshot. The rows are locked in ID order, so the before-state
  # holds until the write and concurrent writers of the same rows lock them in the same order.
  defp schedule(section_id, filter, ids) do
    from(sr in SectionResource,
      left_join: rev in Revision,
      on: rev.id == sr.revision_id,
      where: sr.section_id == ^section_id,
      order_by: sr.id,
      # Only the section resources: the revision is on the nullable side of the join
      lock: "FOR NO KEY UPDATE OF s0",
      select: {sr, coalesce(sr.title, rev.title)}
    )
    |> schedule_filter(filter, ids)
    |> Repo.all()
    |> Map.new(fn {resource, title} -> {resource.id, %{resource | title: title}} end)
  end

  defp schedule_filter(query, :id, ids), do: from(sr in query, where: sr.id in ^ids)

  defp schedule_filter(query, :dated, _ids),
    do: from(sr in query, where: not is_nil(sr.start_date) or not is_nil(sr.end_date))

  defp record(context, section_id, before, after_write, counts) do
    proposals =
      Enum.flat_map(before, fn {id, old} ->
        new = Map.fetch!(after_write, id)

        case Changes.diff(old, new, Fields.gating()) do
          changes when changes == %{} ->
            []

          changes ->
            [
              %{
                event_type: :curriculum_schedule_changed,
                entity:
                  {:section_resource,
                   EntityId.compose(section: section_id, resource: new.resource_id),
                   %{title: new.title}},
                scope: %{section_id: section_id, resource_id: new.resource_id},
                event_key: "schedule:#{new.resource_id}:changed",
                details: impact_details(old, new, counts),
                changes: changes
              }
            ]
        end
      end)

    Support.record_many(context, proposals)
  end
end
