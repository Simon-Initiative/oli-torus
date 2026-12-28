defmodule Oli.Repo.Migrations.RenameClickhouseAdminOperationEvents do
  @moduledoc """
  Renames `clickhouse_admin_operation_initiated` to `clickhouse_schema_change_requested` in
  `audit_log_events`.

  The event has been written since the ClickHouse admin operations shipped: first to the legacy
  table, whose rows `20261030155349` converted to version 1 rows, and then as version 2 rows.
  The catalog now names it `clickhouse_schema_change_requested`, and the old name left the
  catalog, so every stored row takes the new name to stay readable with its label and filters.
  No other column changes.

  Rows are append-only: `up/0` and `down/0` enable the documented mutation setting for their own
  transaction only. No check names either event, and no row uses the new name before `up/0`.
  `down/0` restores the old name on every row with the new one, so a later rollback of
  `20261030155349` finds the legacy name it rebuilds. This migration owns its SQL and calls no
  application module. Each direction is one transaction.
  """

  use Ecto.Migration

  @previous "clickhouse_admin_operation_initiated"
  @current "clickhouse_schema_change_requested"

  def up, do: rename_event(@previous, @current)

  def down, do: rename_event(@current, @previous)

  defp rename_event(from, to) do
    execute("SET LOCAL oli.audit_log_allow_mutation = 'on'")
    execute("UPDATE audit_log_events SET event_type = '#{to}' WHERE event_type = '#{from}'")
  end
end
