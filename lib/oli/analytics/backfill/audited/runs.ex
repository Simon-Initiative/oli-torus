defmodule Oli.Analytics.Backfill.Audited.Runs do
  @moduledoc false
  # Scheduling, cancellation, and deletion of ClickHouse backfill and inventory runs for
  # `Oli.Analytics.Backfill.Audited`. The writes moved here from `Oli.Analytics.Backfill`
  # (`schedule_backfill/2`, `delete_run/1`) and `Oli.Analytics.Backfill.Inventory`
  # (`schedule_run/2`, `cancel_run/1`, `delete_run/1`) unchanged, except that each records its
  # event in the same transaction and cancellation broadcasts after commit. A failed schedule
  # no longer deletes its run: the rollback already removed it, and the delete raised.

  require Logger

  import Oli.Analytics.Backfill.Audited.Events, only: [put_context: 2, record: 3]

  alias Ecto.Multi
  alias Oli.Accounts.Author
  alias Oli.Analytics.Backfill
  alias Oli.Analytics.Backfill.{BackfillRun, Inventory, InventoryRun, Notifier, Worker}
  alias Oli.Auditing.Context
  alias Oli.Repo

  @terminal_statuses [:completed, :failed, :cancelled]

  def schedule_backfill(%Context{} = context, %Author{} = initiated_by, attrs) do
    attrs =
      attrs
      |> normalize_attrs()
      |> maybe_apply_default_target_table()
      |> drop_server_fields()

    changeset =
      %BackfillRun{}
      |> BackfillRun.creation_changeset(attrs)
      |> Ecto.Changeset.put_change(:initiated_by_id, initiated_by.id)

    changeset =
      Ecto.Changeset.put_change(
        changeset,
        :metadata,
        put_context(Ecto.Changeset.get_field(changeset, :metadata), context)
      )

    multi =
      Multi.new()
      |> Multi.insert(:run, changeset)
      |> Multi.run(:job, fn _repo, %{run: run} ->
        args = %{"run_id" => run.id}

        args
        |> Worker.new()
        |> Oban.insert()
      end)
      |> Multi.run(:audit, fn _repo, %{run: run} ->
        with :ok <- record(context, :clickhouse_backfill_scheduled, run), do: {:ok, :recorded}
      end)

    case Repo.transaction(multi) do
      {:ok, %{run: run}} ->
        _ = Notifier.broadcast(:manual_backfill)
        {:ok, Repo.preload(run, :initiated_by)}

      {:error, :run, changeset, _} ->
        {:error, changeset}

      {:error, :job, reason, _changes} ->
        {:error, reason}

      {:error, _step, reason, _} ->
        {:error, reason}
    end
  end

  def schedule_inventory_run(%Context{} = context, %Author{} = initiated_by, attrs) do
    attrs
    |> normalize_attrs()
    |> Inventory.build_run_attrs(initiated_by)
    |> case do
      {:ok, run_attrs} ->
        run_attrs
        |> Map.update(:metadata, put_context(%{}, context), &put_context(&1, context))
        |> persist_run_and_enqueue(context)

      {:error, reason} ->
        {:error, reason}
    end
  end

  def cancel_inventory_run(%Context{} = context, %InventoryRun{} = run) do
    run = Repo.preload(run, :batches)

    if run.status in @terminal_statuses do
      {:error, :not_cancellable}
    else
      Logger.info("Cancel requested for inventory run #{run.id} in status #{run.status}")

      Repo.transaction(fn ->
        _ = Inventory.cancel_orchestrator_job(run)

        cancelled_batches =
          Enum.flat_map(run.batches, fn batch ->
            if batch.status in [:pending, :queued, :running, :paused] do
              case Inventory.cancel_batch(batch, recompute: false, notify: false) do
                {:ok, cancelled} -> [cancelled]
                {:error, :not_cancellable} -> []
                {:error, reason} -> Repo.rollback(reason)
              end
            else
              []
            end
          end)

        attrs = %{
          error: nil,
          metadata: put_cancel_metadata(run.metadata)
        }

        with {:ok, run} <- Inventory.transition_run(run, :cancelled, attrs, notify: false),
             {:ok, run} <- Inventory.recompute_run_aggregates(run, notify: false),
             :ok <- record(context, :clickhouse_backfill_canceled, run) do
          {run, cancelled_batches}
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
      |> case do
        {:ok, {run, cancelled_batches}} ->
          Enum.each(cancelled_batches, fn batch ->
            Notifier.broadcast(:inventory_batch, batch_meta(batch))
          end)

          _ = Notifier.broadcast(:inventory_run, run_meta(run, :cancelled))
          {:ok, run}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  def delete_backfill_run(%Context{} = context, %BackfillRun{} = run) do
    if run.status in @terminal_statuses do
      delete_and_record(context, run)
      |> tap(fn
        {:ok, _run} -> Notifier.broadcast(:manual_backfill)
        _ -> :ok
      end)
    else
      {:error, :not_deletable}
    end
  end

  def delete_inventory_run(%Context{} = context, %InventoryRun{} = run) do
    if run.status in @terminal_statuses do
      delete_and_record(context, run)
      |> tap(fn
        {:ok, run} -> Notifier.broadcast(:inventory_run, run_meta(run, :deleted))
        _ -> :ok
      end)
    else
      {:error, :not_deletable}
    end
  end

  defp delete_and_record(context, run) do
    Repo.transaction(fn ->
      with {:ok, deleted} <- Repo.delete(run),
           :ok <- record(context, :clickhouse_backfill_deleted, run) do
        deleted
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp persist_run_and_enqueue(run_attrs, context) do
    multi =
      Multi.new()
      |> Multi.insert(:run, InventoryRun.creation_changeset(%InventoryRun{}, run_attrs))
      |> Multi.run(:job, fn _repo, %{run: run} ->
        args = %{"run_id" => run.id}

        case orchestrator_worker().new(args) |> Oban.insert() do
          {:ok, job} -> {:ok, job}
          {:error, reason} -> {:error, reason}
        end
      end)
      |> Multi.update(:annotated_run, fn %{run: run, job: job} ->
        metadata =
          run.metadata
          |> ensure_map()
          |> Map.put("orchestrator_job_id", job.id)

        InventoryRun.changeset(run, %{metadata: metadata})
      end)
      |> Multi.run(:audit, fn _repo, %{annotated_run: run} ->
        with :ok <- record(context, :clickhouse_backfill_scheduled, run), do: {:ok, :recorded}
      end)

    case Repo.transaction(multi) do
      {:ok, %{annotated_run: run}} ->
        _ = Notifier.broadcast(:inventory_run, run_meta(run))
        {:ok, Repo.preload(run, :initiated_by)}

      {:error, :run, changeset, _} ->
        {:error, changeset}

      {:error, :job, reason, _changes} ->
        {:error, reason}

      {:error, :annotated_run, changeset, _changes} ->
        {:error, changeset}

      {:error, _step, reason, _} ->
        {:error, reason}
    end
  end

  defp run_meta(run, action \\ nil) do
    %{"run_id" => run.id, run_id: run.id}
    |> then(fn meta ->
      case action do
        nil -> meta
        action -> Map.put(meta, :action, action)
      end
    end)
  end

  defp batch_meta(batch) do
    %{
      "batch_id" => batch.id,
      "run_id" => batch.run_id,
      action: :cancelled,
      batch_id: batch.id,
      run_id: batch.run_id
    }
  end

  defp put_cancel_metadata(metadata) do
    metadata
    |> ensure_map()
    |> Map.put("cancelled_at", DateTime.utc_now())
  end

  defp maybe_apply_default_target_table(attrs) do
    case Map.get(attrs, :target_table) do
      nil -> Map.put(attrs, :target_table, Backfill.default_target_table())
      "" -> Map.put(attrs, :target_table, Backfill.default_target_table())
      target when is_binary(target) -> Map.put(attrs, :target_table, String.trim(target))
    end
  end

  defp drop_server_fields(attrs) when is_map(attrs),
    do: Map.drop(attrs, [:initiated_by_id, :status])

  defp drop_server_fields(attrs), do: attrs

  defp normalize_attrs(attrs) when is_list(attrs), do: Enum.into(attrs, %{})
  defp normalize_attrs(%{} = attrs), do: attrs
  defp normalize_attrs(_), do: %{}

  defp ensure_map(nil), do: %{}
  defp ensure_map(map) when is_map(map), do: map
  defp ensure_map(_), do: %{}

  defp orchestrator_worker do
    Application.get_env(
      :oli,
      :inventory_orchestrator_worker,
      Oli.Analytics.Backfill.Inventory.OrchestratorWorker
    )
  end
end
