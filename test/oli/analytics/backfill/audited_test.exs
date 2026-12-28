defmodule Oli.Analytics.Backfill.AuditedTest do
  use Oli.DataCase, async: false
  use Oban.Testing, repo: Oli.Repo

  alias Oli.Accounts.SystemRole
  alias Oli.Analytics.Backfill
  alias Oli.Analytics.Backfill.{Audited, BackfillRun, Inventory, InventoryBatch, InventoryRun}
  alias Oli.Analytics.Backfill.Notifier
  alias Oli.Auditing.Context
  alias Oli.Repo

  @s3_pattern "s3://secret-bucket/private/**/*.jsonl"

  setup do
    admin = author_fixture(%{system_role_id: SystemRole.role_id().system_admin})
    %{admin: admin, context: Context.for_actor(admin, source: :ui)}
  end

  describe "schedule_backfill/3" do
    test "records the scheduling with the run and stores the context for its outcome", %{
      admin: admin,
      context: context
    } do
      assert {:ok, %BackfillRun{} = run} =
               Audited.schedule_backfill(context, admin, backfill_attrs())

      assert_enqueued(worker: Oli.Analytics.Backfill.Worker, args: %{"run_id" => run.id})

      assert run.metadata["audit_context"] ==
               Map.delete(Context.to_job_args(context), "actor_snapshot")

      refute inspect(run.metadata) =~ admin.email

      event =
        assert_audited(:clickhouse_backfill_scheduled,
          actor: admin,
          source: :ui,
          entity_type: :clickhouse_backfill_run,
          entity_id: "backfill_run:#{run.id}",
          event_key: "clickhouse_backfill:backfill:scheduled"
        )

      assert event.details == %{
               "run_kind" => "backfill",
               "target_table" => "analytics.raw_events",
               "format" => "JSONAsString",
               "dry_run" => true
             }

      refute inspect(stored_audit_fields(event)) =~ "secret-bucket"
    end

    test "an event that cannot be recorded schedules nothing", %{admin: admin, context: context} do
      assert {:error, _reason} =
               Audited.schedule_backfill(
                 invalid_audit_context(context),
                 admin,
                 backfill_attrs()
               )

      assert Repo.aggregate(BackfillRun, :count) == 0
      refute_enqueued(worker: Oli.Analytics.Backfill.Worker)
    end

    test "rejects an author who is not the account of the context", %{context: context} do
      other = author_fixture(%{system_role_id: SystemRole.role_id().system_admin})

      assert {:error, :invalid_author} =
               Audited.schedule_backfill(context, other, backfill_attrs())

      assert Repo.aggregate(BackfillRun, :count) == 0
      assert audit_events(:clickhouse_backfill_scheduled) == []
    end
  end

  describe "schedule_inventory_run/3" do
    defmodule UninsertableWorker do
      def new(args), do: Oban.Job.new(args, worker: "Unused", max_attempts: 0)
    end

    test "a job that cannot be enqueued schedules and records nothing", %{
      admin: admin,
      context: context
    } do
      previous = Application.get_env(:oli, :inventory_orchestrator_worker)
      Application.put_env(:oli, :inventory_orchestrator_worker, UninsertableWorker)

      on_exit(fn ->
        case previous do
          nil -> Application.delete_env(:oli, :inventory_orchestrator_worker)
          worker -> Application.put_env(:oli, :inventory_orchestrator_worker, worker)
        end
      end)

      assert {:error, %Ecto.Changeset{}} =
               Audited.schedule_inventory_run(context, admin, inventory_attrs())

      assert Repo.aggregate(InventoryRun, :count) == 0
      assert audit_events(:clickhouse_backfill_scheduled) == []
    end
  end

  describe "cancel_inventory_run/2" do
    test "records the cancellation, no outcome, and broadcasts after commit", %{
      admin: admin,
      context: context
    } do
      run = insert_inventory_run(:running, context)
      batch = insert_batch(run, :running)
      Notifier.subscribe()

      assert {:ok, %InventoryRun{status: :cancelled}} =
               Audited.cancel_inventory_run(context, run)

      assert Repo.get!(InventoryBatch, batch.id).status == :cancelled

      assert_audited(:clickhouse_backfill_canceled,
        actor: admin,
        entity_id: "inventory_run:#{run.id}",
        event_key: "clickhouse_backfill:inventory:canceled"
      )

      assert audit_events(:clickhouse_backfill_finished) == []

      batch_id = batch.id
      run_id = run.id

      assert_received {:clickhouse_backfill_updated,
                       %{source: :inventory_batch, metadata: %{batch_id: ^batch_id}}}

      assert_received {:clickhouse_backfill_updated,
                       %{
                         source: :inventory_run,
                         metadata: %{action: :cancelled, run_id: ^run_id}
                       }}
    end

    test "an event that cannot be recorded cancels nothing and broadcasts nothing", %{
      context: context
    } do
      run = insert_inventory_run(:running, context)
      batch = insert_batch(run, :running)
      Notifier.subscribe()

      assert {:error, _reason} =
               Audited.cancel_inventory_run(invalid_audit_context(context), run)

      assert Repo.get!(InventoryRun, run.id).status == :running
      assert Repo.get!(InventoryBatch, batch.id).status == :running
      refute_received {:clickhouse_backfill_updated, _}
    end

    test "a finished run is not cancellable and records nothing", %{context: context} do
      run = insert_inventory_run(:completed, context)

      assert {:error, :not_cancellable} = Audited.cancel_inventory_run(context, run)
      assert audit_events(:clickhouse_backfill_canceled) == []
    end
  end

  describe "delete_backfill_run/2 and delete_inventory_run/2" do
    test "record the deletion of a finished run", %{admin: admin, context: context} do
      backfill = insert_backfill_run(:completed)
      inventory = insert_inventory_run(:failed, context)

      assert {:ok, _} = Audited.delete_backfill_run(context, backfill)
      assert {:ok, _} = Audited.delete_inventory_run(context, inventory)

      refute Repo.get(BackfillRun, backfill.id)
      refute Repo.get(InventoryRun, inventory.id)

      assert_audited(:clickhouse_backfill_deleted,
        actor: admin,
        entity_id: "backfill_run:#{backfill.id}",
        event_key: "clickhouse_backfill:backfill:deleted"
      )

      assert_audited(:clickhouse_backfill_deleted,
        actor: admin,
        entity_id: "inventory_run:#{inventory.id}",
        event_key: "clickhouse_backfill:inventory:deleted"
      )
    end

    test "a run in progress is not deletable and records nothing", %{context: context} do
      assert {:error, :not_deletable} =
               Audited.delete_backfill_run(context, insert_backfill_run(:running))

      assert {:error, :not_deletable} =
               Audited.delete_inventory_run(context, insert_inventory_run(:running, context))

      assert audit_events(:clickhouse_backfill_deleted) == []
    end

    test "an event that cannot be recorded deletes nothing", %{context: context} do
      run = insert_backfill_run(:completed)

      assert {:error, _reason} =
               Audited.delete_backfill_run(invalid_audit_context(context), run)

      assert Repo.get(BackfillRun, run.id)
    end
  end

  describe "terminal outcomes" do
    test "a completed backfill records succeeded as the scheduling admin with source job", %{
      admin: admin,
      context: context
    } do
      {:ok, run} = Audited.schedule_backfill(context, admin, backfill_attrs())

      assert {:ok, _} = Backfill.transition_to(run, :completed)

      event =
        assert_audited(:clickhouse_backfill_finished,
          actor: admin,
          source: :job,
          outcome: :succeeded,
          entity_id: "backfill_run:#{run.id}",
          event_key: "clickhouse_backfill:backfill:finished"
        )

      assert event.parent_operation_id == context.operation_id
      assert event.actor_snapshot == context.actor_snapshot
    end

    test "a failure that will be retried records nothing; the last one records a bounded code",
         %{admin: admin, context: context} do
      {:ok, run} = Audited.schedule_backfill(context, admin, backfill_attrs())
      error = "Code: 60. Table secret_db.hidden does not exist"

      assert {:ok, run} =
               Backfill.transition_to(run, :failed, %{error: error}, final_attempt: false)

      assert audit_events(:clickhouse_backfill_finished) == []

      {:ok, run} = Backfill.transition_to(run, :running)
      assert {:ok, _} = Backfill.transition_to(run, :failed, %{error: error}, final_attempt: true)

      event = assert_audited(:clickhouse_backfill_finished, actor: admin, outcome: :failed)
      assert event.details["error_code"] == "query_failed"
      refute inspect(stored_audit_fields(event)) =~ "secret_db"
    end

    test "a repeated terminal status records one outcome", %{admin: admin, context: context} do
      {:ok, run} = Audited.schedule_backfill(context, admin, backfill_attrs())

      {:ok, run} = Backfill.transition_to(run, :failed, %{error: "boom"})
      {:ok, _} = Backfill.transition_to(run, :failed, %{error: "boom again"})

      assert [_event] = audit_events(:clickhouse_backfill_finished)
    end

    test "a run without stored context records scheduled maintenance" do
      run = insert_backfill_run(:running)

      assert {:ok, _} = Backfill.transition_to(run, :completed)

      assert_audited(:clickhouse_backfill_finished,
        actor: {:system, :scheduled_maintenance},
        source: :job,
        outcome: :succeeded
      )
    end

    test "an outcome that cannot be recorded keeps the run's previous status", %{
      admin: admin,
      context: context
    } do
      {:ok, run} = Audited.schedule_backfill(context, admin, backfill_attrs())
      reject_audit_inserts()

      assert {:error, _reason} = Backfill.transition_to(run, :completed)
      assert Repo.get!(BackfillRun, run.id).status == :pending
    end

    test "an inventory run completed by its batches records succeeded", %{
      admin: admin,
      context: context
    } do
      run = insert_inventory_run(:running, context)
      insert_batch(run, :completed)

      assert {:ok, %InventoryRun{status: :completed}} = Inventory.recompute_run_aggregates(run)

      assert_audited(:clickhouse_backfill_finished,
        actor: admin,
        source: :job,
        outcome: :succeeded,
        entity_id: "inventory_run:#{run.id}",
        event_key: "clickhouse_backfill:inventory:finished"
      )
    end

    test "an inventory run failed by its batches records batch_failed", %{
      admin: admin,
      context: context
    } do
      run = insert_inventory_run(:running, context)
      insert_batch(run, :failed)

      assert {:ok, %InventoryRun{status: :failed}} = Inventory.recompute_run_aggregates(run)

      event = assert_audited(:clickhouse_backfill_finished, actor: admin, outcome: :failed)
      assert event.details["error_code"] == "batch_failed"
    end

    test "a failed batch with an automatic retry pending keeps the run running", %{
      context: context
    } do
      run = insert_inventory_run(:running, context)
      batch = insert_batch(run, :failed)

      {:ok, _job} =
        %{"batch_id" => batch.id}
        |> Inventory.BatchWorker.new(scheduled_at: DateTime.add(DateTime.utc_now(), 60))
        |> Oban.insert()

      assert {:ok, %InventoryRun{status: :running}} = Inventory.recompute_run_aggregates(run)
      assert audit_events(:clickhouse_backfill_finished) == []
    end

    test "a failed batch whose job is still executing with attempts left keeps the run running",
         %{context: context} do
      run = insert_inventory_run(:running, context)
      retrying = insert_batch(run, :failed)
      exhausted = insert_batch(run, :failed)

      insert_batch_job(retrying, state: "executing", attempt: 1, max_attempts: 3)
      insert_batch_job(exhausted, state: "executing", attempt: 3, max_attempts: 3)

      assert {:ok, %InventoryRun{status: :running}} = Inventory.recompute_run_aggregates(run)
      assert audit_events(:clickhouse_backfill_finished) == []
    end

    test "a failed batch whose job is executing its last attempt records failed", %{
      context: context
    } do
      run = insert_inventory_run(:running, context)
      batch = insert_batch(run, :failed)
      insert_batch_job(batch, state: "executing", attempt: 3, max_attempts: 3)

      assert {:ok, %InventoryRun{status: :failed}} = Inventory.recompute_run_aggregates(run)
      assert [%{outcome: :failed}] = audit_events(:clickhouse_backfill_finished)
    end
  end

  test "an inventory orchestration failure that will be retried records nothing", %{
    admin: admin,
    context: context
  } do
    run = insert_inventory_run(:preparing, context)

    assert {:ok, run} =
             Inventory.transition_run(run, :failed, %{error: "boom"}, final_attempt: false)

    assert audit_events(:clickhouse_backfill_finished) == []

    {:ok, run} = Inventory.transition_run(run, :preparing)
    assert {:ok, _} = Inventory.transition_run(run, :failed, %{error: "boom"})

    event = assert_audited(:clickhouse_backfill_finished, actor: admin, outcome: :failed)
    assert event.details["error_code"] == "orchestration_failed"
  end

  defmodule EmptyManifestClient do
    @behaviour ExAws.Request.HttpClient

    @impl true
    def request(_method, _url, _body, _headers, _opts),
      do: {:ok, %{status_code: 200, headers: [], body: ~s({"files": []})}}
  end

  test "an empty inventory whose outcome cannot be recorded is retried", %{
    admin: admin,
    context: context
  } do
    original = Application.get_env(:ex_aws, :http_client)
    Application.put_env(:ex_aws, :http_client, EmptyManifestClient)

    on_exit(fn ->
      case original do
        nil -> Application.delete_env(:ex_aws, :http_client)
        client -> Application.put_env(:ex_aws, :http_client, client)
      end
    end)

    run = insert_inventory_run(:pending, context)
    job = %Oban.Job{args: %{"run_id" => run.id}, attempt: 1, max_attempts: 5}
    reject_audit_inserts()

    assert {:error, _reason} = Inventory.OrchestratorWorker.perform(job)
    refute Repo.get!(InventoryRun, run.id).status == :completed

    Repo.query!("DROP TRIGGER reject_audit_insert ON audit_log_events")

    assert :ok = Inventory.OrchestratorWorker.perform(%{job | attempt: 2})
    assert Repo.get!(InventoryRun, run.id).status == :completed
    assert_audited(:clickhouse_backfill_finished, actor: admin, outcome: :succeeded)
  end

  defp inventory_attrs do
    %{
      inventory_date: "2025-10-05",
      manifest_bucket: "secret-bucket",
      manifest_prefix: "inventory",
      target_table: "analytics.raw_events",
      format: "JSONAsString"
    }
  end

  defp backfill_attrs do
    %{
      s3_pattern: @s3_pattern,
      target_table: "analytics.raw_events",
      format: "JSONAsString",
      dry_run: true
    }
  end

  defp insert_backfill_run(status) do
    %BackfillRun{status: status}
    |> BackfillRun.creation_changeset(backfill_attrs())
    |> Repo.insert!()
  end

  defp insert_inventory_run(status, context) do
    %InventoryRun{}
    |> InventoryRun.creation_changeset(%{
      inventory_date: ~D[2025-10-05],
      inventory_prefix: "inventory/2025-10-05",
      manifest_url: "https://secret-bucket.example.com/manifest.json",
      manifest_bucket: "secret-bucket",
      target_table: "analytics.raw_events",
      format: "JSONAsString",
      status: status,
      metadata: %{"audit_context" => Context.to_job_args(context)}
    })
    |> Repo.insert!()
  end

  defp insert_batch(run, status) do
    %InventoryBatch{}
    |> InventoryBatch.creation_changeset(%{
      run_id: run.id,
      sequence: System.unique_integer([:positive]),
      parquet_key: "inventory/2025-10-05/batch.parquet",
      status: status,
      object_count: 3
    })
    |> Repo.insert!()
  end

  defp insert_batch_job(batch, fields) do
    {:ok, job} = %{"batch_id" => batch.id} |> Inventory.BatchWorker.new() |> Oban.insert()

    from(j in Oban.Job, where: j.id == ^job.id)
    |> Repo.update_all(set: fields)
  end
end
