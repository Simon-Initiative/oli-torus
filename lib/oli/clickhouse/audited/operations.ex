defmodule Oli.Clickhouse.Audited.Operations do
  @moduledoc false
  # ClickHouse setup and migrations requested from the analytics dashboard, for
  # `Oli.Clickhouse.Audited`. The start, execution, and finish moved here from
  # `Oli.Clickhouse.AdminOperations.start/2`, which keeps the PubSub topic. The request is
  # recorded before anything starts; the finish is recorded by the task, as the requesting
  # admin with source `:job`, before it is broadcast.

  require Logger

  alias Oli.Accounts
  alias Oli.Accounts.Author
  alias Oli.Auditing
  alias Oli.Auditing.Context
  alias Oli.Clickhouse.AdminOperations
  alias Oli.FeatureTelemetry
  alias Oli.Utils.Appsignal
  alias Phoenix.PubSub

  @max_events 200

  def start(%Context{} = context, %Author{} = author, kind) do
    with :ok <- authorize_admin(author),
         {:ok, capabilities} <- analytics_module().admin_capabilities(),
         {:ok, _} <- validate_capabilities(kind, capabilities),
         operation = new_operation(kind, author, capabilities),
         :ok <- record_requested(context, operation) do
      broadcast({:clickhouse_admin_operation_started, operation})
      job_args = Context.to_job_args(context)

      start_result =
        case execution_mode() do
          :sync ->
            _ = execute_operation(operation, job_args)
            :ok

          _ ->
            case Task.start(fn -> execute_operation(operation, job_args) end) do
              {:ok, _pid} ->
                :ok

              {:error, reason} ->
                {:error, reason}
            end
        end

      case start_result do
        :ok ->
          {:ok, operation}

        {:error, reason} ->
          {:error, reason}
      end
    else
      {:error, reason} ->
        {:error, reason}
    end
  end

  defp execute_operation(operation, job_args) do
    action = Atom.to_string(operation.kind)

    FeatureTelemetry.span(
      :clickhouse_admin_operations,
      "phase_4",
      action,
      fn ->
        sink = &handle_task_event(operation, &1)

        {result, result_summary} =
          try do
            case task_module().run(operation.kind, sink: sink) do
              :ok -> {:ok, nil}
              {:ok, _} = ok -> {ok, nil}
              other -> {{:error, other}, failure_code(operation.kind)}
            end
          rescue
            exception ->
              {{:error, Exception.message(exception)}, "exception"}
          end

        finalize_operation(operation, result, result_summary, job_args)
      end,
      %{kind: action, operation_id: operation.id}
    )
  end

  defp finalize_operation(operation, :ok, _summary, job_args),
    do: complete_operation(operation, nil, job_args)

  defp finalize_operation(operation, {:ok, _}, _summary, job_args),
    do: complete_operation(operation, nil, job_args)

  defp finalize_operation(operation, {:error, reason}, summary, job_args),
    do: fail_operation(operation, reason, summary, job_args)

  defp complete_operation(operation, error, job_args) do
    completed_operation =
      operation
      |> Map.put(:status, :completed)
      |> Map.put(:error, error)
      |> Map.put(:finished_at, DateTime.utc_now())
      |> append_event(event("success", "Operation completed successfully."))

    emit_telemetry(:complete, completed_operation.kind, completed_operation, %{})
    record_finished(job_args, completed_operation, :succeeded, nil)
    broadcast({:clickhouse_admin_operation_finished, completed_operation})
    :ok
  end

  defp fail_operation(operation, reason, summary, job_args) do
    message = normalize_reason(reason)

    failed_operation =
      operation
      |> Map.put(:status, :failed)
      |> Map.put(:error, message)
      |> Map.put(:finished_at, DateTime.utc_now())
      |> append_event(event("error", "Operation failed.", %{"reason" => message}))

    emit_telemetry(:failure, failed_operation.kind, failed_operation, %{reason: message})

    Appsignal.capture_error("ClickHouse admin operation failed", %{
      kind: failed_operation.kind,
      error: message
    })

    record_finished(job_args, failed_operation, :failed, summary)
    broadcast({:clickhouse_admin_operation_finished, failed_operation})
    {:error, message}
  end

  defp handle_task_event(operation, %{message: _message} = task_event) do
    event_entry =
      event(
        Map.get(task_event, :level, "info"),
        Map.get(task_event, :message),
        normalize_metadata(Map.get(task_event, :metadata, %{}))
      )

    emit_telemetry(:progress, operation.kind, operation, Map.get(task_event, :metadata, %{}))

    broadcast(
      {:clickhouse_admin_operation_progress, %{operation_id: operation.id, event: event_entry}}
    )

    :ok
  end

  defp validate_capabilities(:setup, %{setup_enabled: true}), do: {:ok, :allowed}
  defp validate_capabilities(:setup, _), do: {:error, :setup_not_available}

  defp validate_capabilities(:migrate_up, %{initialized: false}),
    do: {:error, :database_not_setup}

  defp validate_capabilities(:migrate_up, %{migrate_up_enabled: true}), do: {:ok, :allowed}

  defp validate_capabilities(:migrate_up, %{initialized: true}),
    do: {:error, :migrate_up_not_available}

  defp validate_capabilities(:migrate_down, %{initialized: true}), do: {:ok, :allowed}

  defp validate_capabilities(:migrate_down, %{initialized: false}),
    do: {:error, :database_not_setup}

  defp validate_capabilities(kind, _capabilities) when kind in [:migrate_up, :migrate_down],
    do: {:error, :clickhouse_unreachable}

  defp new_operation(kind, author, capabilities) do
    %{
      id: Ecto.UUID.generate(),
      kind: kind,
      operation_label: operation_label(kind),
      status: :running,
      error: nil,
      started_at: DateTime.utc_now(),
      finished_at: nil,
      events: [event("info", operation_label(kind) <> " requested.")],
      metadata: %{"capabilities" => capabilities},
      initiated_by_id: author.id,
      actor_name: actor_name(author)
    }
  end

  defp record_requested(context, operation) do
    with {:ok, changeset} <-
           Auditing.build(context, %{
             event_type: :clickhouse_schema_change_requested,
             entity: entity(operation),
             outcome: :initiated,
             event_key: "clickhouse:#{operation.kind}:schema_change_requested",
             details: %{
               "operation_id" => operation.id,
               "kind" => Atom.to_string(operation.kind),
               "operation_label" => operation.operation_label,
               "message" => "#{operation.operation_label} requested.",
               "actor_name" => operation.actor_name
             }
           }),
         {:ok, _event} <- Auditing.insert(changeset) do
      :ok
    end
  end

  # A finish that cannot be recorded is logged; the operation's result does not change.
  defp record_finished(job_args, operation, outcome, result_summary) do
    details =
      %{
        "operation_id" => operation.id,
        "kind" => Atom.to_string(operation.kind),
        "operation_label" => operation.operation_label,
        "result_summary" => result_summary
      }
      |> Map.reject(fn {_key, value} -> is_nil(value) end)

    with {:ok, context} <- Context.from_job_args(job_args),
         {:ok, changeset} <-
           Auditing.build(context, %{
             event_type: :clickhouse_schema_change_finished,
             entity: entity(operation),
             outcome: outcome,
             event_key: "clickhouse:#{operation.kind}:schema_change_finished",
             details: details
           }),
         {:ok, _event} <- Auditing.insert(changeset) do
      :ok
    else
      error ->
        Logger.error(
          "Could not record the finish of ClickHouse operation #{operation.id}: " <>
            inspect(error_code(error))
        )

        :ok
    end
  end

  defp entity(operation),
    do: {:clickhouse_operation, operation.id, %{label: operation.operation_label}}

  # Bounded codes: the error text can contain SQL, hosts, or account names
  defp failure_code(:setup), do: "setup_failed"
  defp failure_code(_migration), do: "migration_failed"

  defp error_code({:error, %Auditing.Error{code: code}}), do: code
  defp error_code({:error, %Ecto.Changeset{}}), do: :invalid_event
  defp error_code(other), do: other

  defp append_event(operation, event_entry) do
    Map.update!(operation, :events, fn events ->
      [event_entry | events]
      |> Enum.take(@max_events)
    end)
  end

  defp event(level, message, metadata \\ %{}) do
    %{
      "ts" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
      "level" => normalize_level(level),
      "message" => message,
      "metadata" => normalize_metadata(metadata)
    }
  end

  defp normalize_metadata(metadata) when is_map(metadata), do: metadata
  defp normalize_metadata(metadata) when is_list(metadata), do: Map.new(metadata)
  defp normalize_metadata(_), do: %{}

  defp normalize_level(level) when is_atom(level), do: Atom.to_string(level)
  defp normalize_level(level) when is_binary(level), do: level
  defp normalize_level(level), do: to_string(level)

  defp normalize_reason(reason) when is_binary(reason), do: reason
  defp normalize_reason(reason), do: inspect(reason)

  defp authorize_admin(%Author{} = author) do
    if Accounts.is_admin?(author), do: :ok, else: {:error, :unauthorized}
  end

  defp actor_name(author) do
    author.name || author.email || "Author ##{author.id}"
  end

  defp operation_label(:setup), do: "Setup database"
  defp operation_label(:migrate_up), do: "Migrate up"
  defp operation_label(:migrate_down), do: "Migrate down"

  defp broadcast(message), do: PubSub.broadcast(Oli.PubSub, AdminOperations.topic(), message)

  defp emit_telemetry(event, kind, operation, extra) do
    :telemetry.execute(
      [:oli, :clickhouse, :admin_operation, event],
      %{count: 1},
      %{
        kind: Atom.to_string(kind),
        operation_id: operation.id,
        status: operation.status && Atom.to_string(operation.status)
      }
      |> Map.merge(normalize_metadata(extra))
    )
  end

  defp execution_mode do
    Application.get_env(:oli, :clickhouse_admin_operations_mode, :async)
  end

  defp task_module do
    Application.get_env(:oli, :clickhouse_tasks_module, Oli.Clickhouse.Tasks)
  end

  defp analytics_module do
    Application.get_env(
      :oli,
      :clickhouse_admin_analytics_module,
      Oli.Analytics.ClickhouseAnalytics
    )
  end
end
