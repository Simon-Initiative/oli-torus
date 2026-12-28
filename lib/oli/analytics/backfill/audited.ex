defmodule Oli.Analytics.Backfill.Audited do
  @moduledoc """
  Application boundary for audited ClickHouse backfills: the manual backfill runs and the
  inventory runs an admin schedules, cancels, and deletes from the backfill dashboard, and
  their terminal outcomes.

  Each command writes the run and its event in one transaction and broadcasts after commit:
  `clickhouse_backfill_scheduled`, `clickhouse_backfill_canceled`, and
  `clickhouse_backfill_deleted`, with `run_kind` (`backfill` or `inventory`), target table,
  format, and dry run. Events never carry S3 patterns, ClickHouse settings, SQL, or manifest
  URLs. Scheduling stores the context in the run's `metadata["audit_context"]`.

  Every run write in `Oli.Analytics.Backfill` and `Oli.Analytics.Backfill.Inventory` calls
  `record_transition/3`, which records `clickhouse_backfill_finished` (`succeeded` or `failed`)
  when the run enters `completed` or `failed`, as the admin who scheduled it with source `:job`.
  A worker attempt that Oban will retry records no failure; a cancellation records only
  `clickhouse_backfill_canceled`. A failure records a bounded code, never the error text.

  Pausing, resuming, retrying, and re-tuning runs record nothing. The writes moved into a
  private module under this namespace; the Boundary compiler rejects references to it from
  outside the facade.
  """

  # This configuration is what makes CI fail when code outside this facade references its
  # private modules.
  # Keep the boundary top-level and never export internal modules. Outgoing checks are off
  # because this boundary calls into Oli, which depends on it; incoming checks stay on.
  use Boundary, top_level?: true, exports: [], check: [out: false]

  alias Oli.Accounts.Author
  alias Oli.Analytics.Backfill.{BackfillRun, InventoryRun}
  alias Oli.Analytics.Backfill.Audited.{Events, Runs}
  alias Oli.Auditing.Context

  @doc """
  Schedules a manual backfill run from `attrs` for `author`, the account of `context`, and
  enqueues its worker.

  Returns `:invalid_author` when `author` is not the account of `context`, the run changeset
  when `attrs` are invalid, or the error that stopped the job or the event.
  """
  @spec schedule_backfill(Context.t(), %Author{}, map() | keyword()) ::
          {:ok, BackfillRun.t()} | {:error, term()}
  def schedule_backfill(
        %Context{actor_type: :author, author_id: author_id} = context,
        %Author{id: author_id} = author,
        attrs
      ),
      do: Runs.schedule_backfill(context, author, attrs)

  def schedule_backfill(_context, _author, _attrs), do: {:error, :invalid_author}

  @doc """
  Schedules an inventory run from `attrs` for `author`, the account of `context`, and
  enqueues its orchestrator.

  Returns `:invalid_author` when `author` is not the account of `context`, the validation
  errors of the inventory configuration, or the error that stopped the job or the event.
  """
  @spec schedule_inventory_run(Context.t(), %Author{}, map() | keyword()) ::
          {:ok, InventoryRun.t()} | {:error, term()}
  def schedule_inventory_run(
        %Context{actor_type: :author, author_id: author_id} = context,
        %Author{id: author_id} = author,
        attrs
      ),
      do: Runs.schedule_inventory_run(context, author, attrs)

  def schedule_inventory_run(_context, _author, _attrs), do: {:error, :invalid_author}

  @doc """
  Cancels an inventory run with its outstanding batches and queued jobs, for the author of
  `context`.

  Returns `:not_cancellable` for a run that already finished and `:invalid_author` for a
  context without an author.
  """
  @spec cancel_inventory_run(Context.t(), InventoryRun.t()) ::
          {:ok, InventoryRun.t()} | {:error, term()}
  def cancel_inventory_run(%Context{actor_type: :author} = context, %InventoryRun{} = run),
    do: Runs.cancel_inventory_run(context, run)

  def cancel_inventory_run(_context, _run), do: {:error, :invalid_author}

  @doc """
  Deletes a finished manual backfill run for the author of `context`.

  Returns `:not_deletable` for a run still in progress and `:invalid_author` for a context
  without an author.
  """
  @spec delete_backfill_run(Context.t(), BackfillRun.t()) ::
          {:ok, BackfillRun.t()} | {:error, term()}
  def delete_backfill_run(%Context{actor_type: :author} = context, %BackfillRun{} = run),
    do: Runs.delete_backfill_run(context, run)

  def delete_backfill_run(_context, _run), do: {:error, :invalid_author}

  @doc """
  Deletes a finished inventory run for the author of `context`.

  Returns `:not_deletable` for a run still in progress and `:invalid_author` for a context
  without an author.
  """
  @spec delete_inventory_run(Context.t(), InventoryRun.t()) ::
          {:ok, InventoryRun.t()} | {:error, term()}
  def delete_inventory_run(%Context{actor_type: :author} = context, %InventoryRun{} = run),
    do: Runs.delete_inventory_run(context, run)

  def delete_inventory_run(_context, _run), do: {:error, :invalid_author}

  @doc """
  Records the terminal outcome of a run write, given the run's status before the write.

  Called by the run writers of `Oli.Analytics.Backfill` and `Oli.Analytics.Backfill.Inventory`
  inside their transaction. Entering `completed` records `succeeded`; entering `failed` records
  `failed`, unless `opts` has `final_attempt: false`. A run that already had the status, and
  any other status, records nothing.
  """
  @spec record_transition(BackfillRun.t() | InventoryRun.t(), atom() | nil, keyword()) ::
          :ok | {:error, term()}
  def record_transition(%{status: status}, status, _opts), do: :ok

  def record_transition(%{status: :completed} = run, _previous_status, _opts),
    do: Events.record_outcome(run, :succeeded)

  def record_transition(%{status: :failed} = run, _previous_status, opts) do
    case Keyword.get(opts, :final_attempt, true) do
      true -> Events.record_outcome(run, :failed)
      false -> :ok
    end
  end

  def record_transition(_run, _previous_status, _opts), do: :ok
end
