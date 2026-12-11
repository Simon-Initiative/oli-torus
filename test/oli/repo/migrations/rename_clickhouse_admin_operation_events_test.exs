defmodule Oli.Repo.Migrations.RenameClickhouseAdminOperationEventsTest do
  # Runs the migration's down/0 and up/0 inside the test's sandbox transaction, so the test
  # database is left as it was.
  use Oli.DataCase, async: false

  alias Oli.Auditing
  alias Oli.Auditing.Context

  @version 20_261_203_182_252
  @migration Oli.Repo.Migrations.RenameClickhouseAdminOperationEvents

  # `mix test` migrates the test database in this VM first, which already loads the migration.
  unless Code.ensure_loaded?(@migration) do
    Code.require_file(
      "priv/repo/migrations/20261203182252_rename_clickhouse_admin_operation_events.exs"
    )
  end

  test "down/0 restores the old name of every request and up/0 renames them back" do
    requested = record(:clickhouse_schema_change_requested, :initiated)
    finished = record(:clickhouse_schema_change_finished, :succeeded)

    migrate(:down)

    assert event_types() == [
             {requested.id, "clickhouse_admin_operation_initiated"},
             {finished.id, "clickhouse_schema_change_finished"}
           ]

    migrate(:up)

    assert event_types() == [
             {requested.id, "clickhouse_schema_change_requested"},
             {finished.id, "clickhouse_schema_change_finished"}
           ]
  end

  test "rows stay append-only outside the migration" do
    record(:clickhouse_schema_change_requested, :initiated)

    assert_raise Postgrex.Error, ~r/append-only/, fn ->
      Repo.query!("UPDATE audit_log_events SET event_type = 'clickhouse_schema_change_finished'")
    end
  end

  defp record(event_type, outcome) do
    {:ok, changeset} =
      Auditing.build(Context.for_actor(insert_admin(), source: :ui), %{
        event_type: event_type,
        entity: {:clickhouse_operation, Ecto.UUID.generate(), %{label: "Setup database"}},
        outcome: outcome,
        event_key: "clickhouse:setup:#{event_type}",
        details: %{"kind" => "setup"}
      })

    {:ok, event} = Auditing.insert(changeset)
    event
  end

  defp insert_admin, do: Oli.Factory.insert(:author)

  defp event_types do
    Repo.query!("SELECT id, event_type FROM audit_log_events ORDER BY id").rows
    |> Enum.map(&List.to_tuple/1)
  end

  defp migrate(direction) do
    Ecto.Migrator.run(Repo, [{@version, @migration}], direction,
      all: true,
      log: false,
      migration_lock: false
    )
  end
end
