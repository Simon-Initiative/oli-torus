defmodule Oli.Clickhouse.AuditedTest do
  use Oli.DataCase, async: false

  import ExUnit.CaptureLog

  alias Oli.Auditing.{Context, LogEvent}
  alias Oli.Clickhouse.{AdminOperations, Audited}
  alias Oli.Accounts.SystemRole

  defmodule FakeAnalytics do
    def admin_capabilities do
      {:ok,
       %{
         reachable: true,
         database_exists: false,
         initialized: false,
         setup_enabled: true,
         migrate_up_enabled: false,
         migrate_down_enabled: false,
         allowed_operations: [:setup]
       }}
    end
  end

  defmodule FakeAnalyticsInitialized do
    def admin_capabilities do
      {:ok,
       %{
         reachable: true,
         database_exists: true,
         initialized: true,
         setup_enabled: false,
         migrate_up_enabled: true,
         migrate_down_enabled: true,
         allowed_operations: [:migrate_up, :migrate_down]
       }}
    end
  end

  defmodule FakeTasks do
    def run(kind, opts) do
      sink = Keyword.fetch!(opts, :sink)
      sink.(%{level: :info, message: "#{kind} started", metadata: %{step: "start"}})
      sink.(%{level: :info, message: "#{kind} finished", metadata: %{step: "finish"}})
      :ok
    end
  end

  defmodule FailingTasks do
    def run(_kind, _opts), do: {:error, "SELECT * FROM secret_host.raw_events failed"}
  end

  # Runs after the request was recorded, so only the finish fails to be recorded
  defmodule AuditRejectingTasks do
    def run(_kind, _opts) do
      Oli.TestHelpers.reject_audit_inserts()
      :ok
    end
  end

  defmodule RaisingTasks do
    def run(_kind, _opts), do: raise("connection to clickhouse://admin:pw@host refused")
  end

  setup do
    original_tasks = Application.get_env(:oli, :clickhouse_tasks_module)
    original_analytics = Application.get_env(:oli, :clickhouse_admin_analytics_module)
    original_mode = Application.get_env(:oli, :clickhouse_admin_operations_mode)

    Application.put_env(:oli, :clickhouse_tasks_module, FakeTasks)
    Application.put_env(:oli, :clickhouse_admin_analytics_module, FakeAnalytics)
    Application.put_env(:oli, :clickhouse_admin_operations_mode, :sync)

    Repo.delete_all(LogEvent)

    on_exit(fn ->
      restore_env(:clickhouse_tasks_module, original_tasks)
      restore_env(:clickhouse_admin_analytics_module, original_analytics)
      restore_env(:clickhouse_admin_operations_mode, original_mode)
    end)

    :ok
  end

  test "records the request and then the finish as the requesting admin" do
    author = admin_author()
    context = Context.for_actor(author, source: :ui)

    assert {:ok, operation} = Audited.start_operation(context, author, :setup)

    requested =
      assert_audited(:clickhouse_schema_change_requested,
        actor: author,
        entity_type: :clickhouse_operation,
        entity_id: operation.id
      )

    assert {requested.source, requested.outcome, requested.operation_id} ==
             {:ui, :initiated, context.operation_id}

    assert requested.event_key == "clickhouse:setup:schema_change_requested"

    assert requested.details == %{
             "operation_id" => operation.id,
             "kind" => "setup",
             "operation_label" => "Setup database",
             "message" => "Setup database requested.",
             "actor_name" => operation.actor_name
           }

    finished =
      assert_audited(:clickhouse_schema_change_finished, actor: author, entity_id: operation.id)

    assert {finished.source, finished.outcome, finished.parent_operation_id} ==
             {:job, :succeeded, context.operation_id}

    assert finished.details == %{
             "operation_id" => operation.id,
             "kind" => "setup",
             "operation_label" => "Setup database"
           }
  end

  test "a failed migration records a bounded code, never the error text" do
    Application.put_env(:oli, :clickhouse_admin_analytics_module, FakeAnalyticsInitialized)
    Application.put_env(:oli, :clickhouse_tasks_module, FailingTasks)
    author = admin_author()

    assert {:ok, _operation} =
             Audited.start_operation(audit_context(author), author, :migrate_up)

    finished = assert_audited(:clickhouse_schema_change_finished, actor: author)
    assert finished.outcome == :failed
    assert finished.details["result_summary"] == "migration_failed"
    refute inspect(stored_audit_fields(finished)) =~ "secret_host"
  end

  test "a failed setup records setup_failed and an exception records exception" do
    Application.put_env(:oli, :clickhouse_tasks_module, FailingTasks)
    author = admin_author()

    assert {:ok, _operation} = Audited.start_operation(audit_context(author), author, :setup)

    Application.put_env(:oli, :clickhouse_tasks_module, RaisingTasks)

    assert {:ok, _operation} = Audited.start_operation(audit_context(author), author, :setup)

    summaries =
      :clickhouse_schema_change_finished
      |> audit_events()
      |> Enum.map(&{&1.outcome, &1.details["result_summary"]})

    assert summaries == [{:failed, "setup_failed"}, {:failed, "exception"}]

    refute :clickhouse_schema_change_finished
           |> audit_events()
           |> stored_audit_fields()
           |> inspect() =~ "admin:pw"
  end

  test "nothing starts when the request cannot be recorded" do
    author = admin_author()
    AdminOperations.subscribe()

    assert {:error, %Ecto.Changeset{}} =
             Audited.start_operation(
               invalid_audit_context(audit_context(author)),
               author,
               :setup
             )

    refute_received {:clickhouse_admin_operation_started, _operation}
    refute_received {:clickhouse_admin_operation_finished, _operation}
    assert Repo.aggregate(LogEvent, :count, :id) == 0
  end

  test "a finish that cannot be recorded is logged and the operation still finishes" do
    author = admin_author()
    AdminOperations.subscribe()

    Application.put_env(:oli, :clickhouse_tasks_module, AuditRejectingTasks)

    log =
      capture_log(fn ->
        assert {:ok, _operation} =
                 Audited.start_operation(audit_context(author), author, :setup)
      end)

    assert log =~ "Could not record the finish of ClickHouse operation"
    assert_received {:clickhouse_admin_operation_finished, %{status: :completed}}
  end

  test "rejects setup when initialization is not available" do
    Application.put_env(:oli, :clickhouse_admin_analytics_module, FakeAnalyticsInitialized)
    author = admin_author()

    assert {:error, :setup_not_available} =
             Audited.start_operation(audit_context(author), author, :setup)

    assert Repo.aggregate(LogEvent, :count, :id) == 0
  end

  test "rejects migrations when the database is not set up" do
    author = admin_author()

    assert {:error, :database_not_setup} =
             Audited.start_operation(audit_context(author), author, :migrate_up)

    assert {:error, :database_not_setup} =
             Audited.start_operation(audit_context(author), author, :migrate_down)

    assert Repo.aggregate(LogEvent, :count, :id) == 0
  end

  test "rejects unauthorized authors" do
    author = author_fixture()

    assert {:error, :unauthorized} =
             Audited.start_operation(audit_context(author), author, :setup)

    assert Repo.aggregate(LogEvent, :count, :id) == 0
  end

  test "rejects an author who is not the account of the context, and unknown kinds" do
    author = admin_author()

    assert {:error, :invalid_author} =
             Audited.start_operation(audit_context(admin_author()), author, :setup)

    assert {:error, :invalid_author} = Audited.start_operation(nil, nil, :setup)

    assert {:error, :unsupported_operation} =
             Audited.start_operation(audit_context(author), author, :reset)

    assert Repo.aggregate(LogEvent, :count, :id) == 0
  end

  defp audit_context(author), do: Context.for_actor(author, source: :ui)

  defp admin_author do
    author_fixture(%{system_role_id: SystemRole.role_id().system_admin})
  end

  defp restore_env(key, nil), do: Application.delete_env(:oli, key)
  defp restore_env(key, value), do: Application.put_env(:oli, key, value)
end
