defmodule Oli.Auditing.LegacyAdapterTest do
  use Oli.DataCase

  import Oli.Factory

  alias Oli.Auditing
  alias Oli.Auditing.{Error, EventCatalog, LegacyAdapter}

  setup do
    %{admin: insert(:author), user: insert(:user)}
  end

  test "covers the remaining legacy event types, all in the catalog" do
    events = LegacyAdapter.events()

    assert Enum.sort(events) ==
             Enum.sort(~w(clickhouse_admin_operation_initiated)a)

    assert events -- EventCatalog.names() == []
  end

  test "events whose producers moved to audited facades are rejected", %{admin: admin} do
    for event <- ~w(user_deleted author_deleted author_role_changed account_internal_flag_changed
                    feature_flag_enabled feature_rollout_stage_changed project_published
                    google_doc_imported section_created resource_attempt_deleted)a do
      assert {:error, %Error{code: :invalid_event}} = Auditing.capture(admin, event, admin, %{})
    end
  end

  test "ClickHouse operations are recorded as initiated", %{admin: admin} do
    assert {:ok, event} =
             Auditing.log_admin_action(admin, :clickhouse_admin_operation_initiated, nil, %{
               "operation_id" => 512,
               "kind" => "migrate_up",
               "operation_label" => "Run ClickHouse migrations"
             })

    assert {event.outcome, event.entity_type, event.entity_id} ==
             {:initiated, :clickhouse_operation, "512"}

    assert event.entity_snapshot == %{"label" => "Run ClickHouse migrations"}
  end

  test "every legacy event is written as an application event with a new operation", %{
    admin: admin
  } do
    assert {:ok, first} =
             Auditing.capture(admin, :clickhouse_admin_operation_initiated, nil, operation())

    assert {:ok, second} =
             Auditing.capture(admin, :clickhouse_admin_operation_initiated, nil, operation())

    assert first.source == :application
    assert first.schema_version == 2
    assert first.operation_id != second.operation_id
  end

  test "rejects a nil actor and shapes it cannot map", %{admin: admin} do
    assert {:error, %Error{code: :invalid_event}} =
             Auditing.capture(nil, :clickhouse_admin_operation_initiated, nil, operation())

    assert {:error, %Error{code: :invalid_event}} =
             Auditing.capture(admin, :clickhouse_admin_operation_initiated, nil, %{})
  end

  defp operation do
    %{
      "operation_id" => System.unique_integer([:positive]),
      "kind" => "migrate_up",
      "operation_label" => "Run ClickHouse migrations"
    }
  end
end
