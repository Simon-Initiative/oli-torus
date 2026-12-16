defmodule Oli.Analytics.Backfill.Audited.Events do
  @moduledoc false
  # Event helpers shared by the commands of `Oli.Analytics.Backfill.Audited`: the entity and
  # details of a run, the context stored with it, and the terminal outcome.

  alias Oli.Accounts.Author
  alias Oli.Auditing
  alias Oli.Auditing.{Context, EntityId}
  alias Oli.Analytics.Backfill.{BackfillRun, InventoryRun}
  alias Oli.Repo

  @context_key "audit_context"

  # The run keeps the actor's ID and the operation, not the actor's name or email: its metadata
  # is shown on the backfill dashboard and outlives the audit log's redaction.
  def put_context(metadata, %Context{} = context) do
    args = context |> Context.to_job_args() |> Map.delete("actor_snapshot")
    Map.put(metadata || %{}, @context_key, args)
  end

  def record(%Context{} = context, event_type, run, extra_details \\ %{}) do
    with {:ok, changeset} <-
           Auditing.build(context, %{
             event_type: event_type,
             entity: entity(run),
             event_key: "clickhouse_backfill:#{run_kind(run)}:#{event_name(event_type)}",
             details: Map.merge(details(run), extra_details)
           }),
         {:ok, _event} <- Auditing.insert(changeset) do
      :ok
    end
  end

  # The run's stored context names the admin who scheduled it, with source `:job`; a run
  # scheduled before its context was stored records `scheduled_maintenance`.
  def record_outcome(run, outcome) when outcome in [:succeeded, :failed] do
    extra =
      case outcome do
        :failed -> %{"error_code" => error_code(run)}
        :succeeded -> %{}
      end

    with {:ok, changeset} <-
           Auditing.build(job_context(run), %{
             event_type: :clickhouse_backfill_finished,
             entity: entity(run),
             outcome: outcome,
             event_key: "clickhouse_backfill:#{run_kind(run)}:finished",
             details: Map.merge(details(run), extra)
           }),
         {:ok, _event} <- Auditing.insert(changeset) do
      :ok
    end
  end

  defp job_context(run) do
    with %{} = args <- Map.get(run.metadata || %{}, @context_key),
         {:ok, context} <- args |> put_actor_snapshot() |> Context.from_job_args() do
      context
    else
      _ -> Context.for_system(:scheduled_maintenance, source: :job)
    end
  end

  # The snapshot of the scheduling author, taken when the outcome is recorded; only the ID when
  # the account no longer exists.
  defp put_actor_snapshot(%{"actor_type" => "author", "actor_id" => id} = args)
       when is_integer(id) do
    Map.put_new_lazy(args, "actor_snapshot", fn ->
      case Repo.get(Author, id) do
        %Author{} = author -> Context.for_actor(author, source: :job).actor_snapshot
        nil -> %{"id" => id}
      end
    end)
  end

  defp put_actor_snapshot(args), do: args

  defp entity(run),
    do: {:clickhouse_backfill_run, EntityId.compose([{entity_kind(run), run.id}]), %{}}

  defp details(run) do
    %{
      "run_kind" => run_kind(run),
      "target_table" => run.target_table,
      "format" => run.format,
      "dry_run" => run.dry_run
    }
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp run_kind(%BackfillRun{}), do: "backfill"
  defp run_kind(%InventoryRun{}), do: "inventory"

  defp entity_kind(%BackfillRun{}), do: :backfill_run
  defp entity_kind(%InventoryRun{}), do: :inventory_run

  defp event_name(:clickhouse_backfill_scheduled), do: "scheduled"
  defp event_name(:clickhouse_backfill_canceled), do: "canceled"
  defp event_name(:clickhouse_backfill_deleted), do: "deleted"

  # Bounded codes: the error text can contain SQL, bucket paths, or hosts
  defp error_code(%BackfillRun{metadata: %{"optimization" => %{"status" => "failed"}}}),
    do: "optimization_failed"

  defp error_code(%BackfillRun{}), do: "query_failed"

  defp error_code(%InventoryRun{failed_batches: count}) when is_integer(count) and count > 0,
    do: "batch_failed"

  defp error_code(%InventoryRun{}), do: "orchestration_failed"
end
