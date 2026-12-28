defmodule Oli.Analytics.Backfill.WorkerTest do
  use Oli.DataCase, async: false
  use Oban.Testing, repo: Oli.Repo

  alias Oli.Analytics.Backfill.BackfillRun
  alias Oli.Analytics.Backfill.Worker
  alias Oli.Auditing.Context
  alias Oli.Repo

  defmodule DryRunAnalytics do
    def raw_events_table, do: "analytics.raw_events"

    def execute_query(_query, _desc, _opts) do
      body = ~s({"data":[{"total_rows":"5","total_bytes":"250"}]})

      {:ok,
       %{
         body: body,
         parsed_body: %{"data" => [%{"total_rows" => "5", "total_bytes" => "250"}]},
         execution_time_ms: 12.5
       }}
    end

    def query_status(_query_id, _opts), do: {:ok, %{status: :completed}}
  end

  defmodule InsertAnalytics do
    def raw_events_table, do: "analytics.raw_events"

    def execute_query(_query, _desc, _opts) do
      {:ok, %{body: "", execution_time_ms: 80.0}}
    end

    def query_status(_query_id, _opts) do
      {:ok,
       %{
         status: :completed,
         rows_read: 1_000,
         rows_written: 980,
         bytes_read: 65_536,
         bytes_written: 32_768,
         query_duration_ms: 4_200
       }}
    end
  end

  defmodule CountingAnalytics do
    def raw_events_table, do: "analytics.raw_events"

    def execute_query(query, _desc, _opts) do
      case String.starts_with?(query, "OPTIMIZE TABLE") do
        true -> send(self(), :optimize_query)
        false -> send(self(), :insert_query)
      end

      {:ok, %{body: "", execution_time_ms: 80.0}}
    end

    def query_status(_query_id, _opts),
      do: {:ok, %{status: :completed, rows_written: 980, query_duration_ms: 4_200}}
  end

  defmodule OptimizeAnalytics do
    alias Oli.Analytics.Backfill.BackfillRun
    alias Oli.Repo

    def raw_events_table, do: "analytics.raw_events"

    def execute_query(query, _desc, opts) do
      if String.starts_with?(query, "OPTIMIZE TABLE") do
        run_id = Process.get(:backfill_run_id)
        send(self(), {:optimize_run_status, Repo.get!(BackfillRun, run_id).status})
        Process.put(:optimize_query_id, extract_query_id(opts))
      end

      {:ok, %{body: "", execution_time_ms: 80.0}}
    end

    def query_status(query_id, _opts) do
      optimize_query_id = Process.get(:optimize_query_id)

      cond do
        query_id == optimize_query_id and Process.get(:optimize_should_fail, false) ->
          {:ok, %{status: :failed, error: "optimize failed", query_duration_ms: 2_000}}

        query_id == optimize_query_id ->
          {:ok, %{status: :completed, query_duration_ms: 2_000}}

        true ->
          {:ok,
           %{
             status: :completed,
             rows_read: 1_000,
             rows_written: 980,
             bytes_read: 65_536,
             bytes_written: 32_768,
             query_duration_ms: 4_200
           }}
      end
    end

    defp extract_query_id(opts) do
      opts
      |> Keyword.get(:headers, [])
      |> Enum.find_value(fn
        {"X-ClickHouse-Query-Id", value} -> value
        _ -> nil
      end)
    end
  end

  defmodule ErrorAnalytics do
    def raw_events_table, do: "analytics.raw_events"

    def execute_query(_query, _desc, _opts), do: {:error, "boom"}
    def query_status(_query_id, _opts), do: {:error, :not_called}
  end

  setup do
    original = %{
      aws_access_key_id: System.get_env("AWS_ACCESS_KEY_ID"),
      aws_secret_access_key: System.get_env("AWS_SECRET_ACCESS_KEY"),
      aws_s3_access_key_id: System.get_env("AWS_S3_ACCESS_KEY_ID"),
      aws_s3_secret_access_key: System.get_env("AWS_S3_SECRET_ACCESS_KEY"),
      analytics_module: Application.get_env(:oli, :clickhouse_analytics_module)
    }

    System.put_env("AWS_ACCESS_KEY_ID", "test-key")
    System.put_env("AWS_SECRET_ACCESS_KEY", "test-secret")
    System.put_env("AWS_S3_ACCESS_KEY_ID", "test-key")
    System.put_env("AWS_S3_SECRET_ACCESS_KEY", "test-secret")

    on_exit(fn ->
      Enum.each(original, fn
        {:analytics_module, module} ->
          if module do
            Application.put_env(:oli, :clickhouse_analytics_module, module)
          else
            Application.delete_env(:oli, :clickhouse_analytics_module)
          end

        {:aws_access_key_id, nil} ->
          System.delete_env("AWS_ACCESS_KEY_ID")

        {:aws_secret_access_key, nil} ->
          System.delete_env("AWS_SECRET_ACCESS_KEY")

        {:aws_s3_access_key_id, nil} ->
          System.delete_env("AWS_S3_ACCESS_KEY_ID")

        {:aws_s3_secret_access_key, nil} ->
          System.delete_env("AWS_S3_SECRET_ACCESS_KEY")

        {:aws_access_key_id, value} ->
          System.put_env("AWS_ACCESS_KEY_ID", value)

        {:aws_secret_access_key, value} ->
          System.put_env("AWS_SECRET_ACCESS_KEY", value)

        {:aws_s3_access_key_id, value} ->
          System.put_env("AWS_S3_ACCESS_KEY_ID", value)

        {:aws_s3_secret_access_key, value} ->
          System.put_env("AWS_S3_SECRET_ACCESS_KEY", value)
      end)
    end)

    :ok
  end

  describe "perform/1" do
    test "completes dry run and stores metrics" do
      Application.put_env(:oli, :clickhouse_analytics_module, DryRunAnalytics)

      run = insert_run(%{dry_run: true})

      assert :ok = Worker.perform(%Oban.Job{args: %{"run_id" => run.id}})

      run = Repo.get!(BackfillRun, run.id)
      assert run.status == :completed
      assert run.rows_read == 5
      assert run.rows_written == 0
      assert run.bytes_read == 250
      assert run.metadata["dry_run"]
      assert run.finished_at != nil
    end

    test "completes insert run and captures query status metrics" do
      Application.put_env(:oli, :clickhouse_analytics_module, InsertAnalytics)

      run = insert_run(%{dry_run: false, target_table: "analytics.custom_events"})

      assert :ok = Worker.perform(%Oban.Job{args: %{"run_id" => run.id}})

      run = Repo.get!(BackfillRun, run.id)
      assert run.status == :completed
      assert run.rows_read == 1_000
      assert run.rows_written == 980
      assert run.bytes_read == 65_536
      assert run.bytes_written == 32_768
      assert run.duration_ms == 4_200
      assert %{"query_id" => _} = run.metadata
    end

    test "transitions eligible runs through optimizing before completion" do
      Application.put_env(:oli, :clickhouse_analytics_module, OptimizeAnalytics)

      run = insert_run(%{dry_run: false})
      Process.put(:backfill_run_id, run.id)

      assert :ok = Worker.perform(%Oban.Job{args: %{"run_id" => run.id}})
      assert_receive {:optimize_run_status, :optimizing}

      run = Repo.get!(BackfillRun, run.id)
      optimization = run.metadata["optimization"] || %{}

      assert run.status == :completed
      assert optimization["status"] == "completed"
      assert optimization["query_id"]
      assert optimization["query_id"] != run.query_id
      assert optimization["duration_ms"] == 2_000
    end

    test "skips optimization when the run disables post-backfill optimize" do
      Application.put_env(:oli, :clickhouse_analytics_module, OptimizeAnalytics)

      run =
        insert_run(%{
          dry_run: false,
          metadata: %{"optimize_after_backfill" => false}
        })

      assert :ok = Worker.perform(%Oban.Job{args: %{"run_id" => run.id}})
      refute_received {:optimize_run_status, :optimizing}

      run = Repo.get!(BackfillRun, run.id)

      assert run.status == :completed
      assert run.metadata["query_id"]
      refute Map.has_key?(run.metadata, "optimization")
    end

    test "records optimization failure explicitly" do
      Application.put_env(:oli, :clickhouse_analytics_module, OptimizeAnalytics)

      run = insert_run(%{dry_run: false})
      Process.put(:backfill_run_id, run.id)
      Process.put(:optimize_should_fail, true)

      assert {:error, error} = Worker.perform(%Oban.Job{args: %{"run_id" => run.id}})
      assert error =~ "optimize failed"

      run = Repo.get!(BackfillRun, run.id)
      optimization = run.metadata["optimization"] || %{}

      assert run.status == :failed
      assert run.error =~ "optimize failed"
      assert optimization["status"] == "failed"
      assert optimization["error"] =~ "optimize failed"
    end

    test "fails optimization when the target table is invalid" do
      import Ecto.Query

      Application.put_env(:oli, :clickhouse_analytics_module, OptimizeAnalytics)

      run = insert_run(%{dry_run: false})
      Process.put(:backfill_run_id, run.id)

      from(r in BackfillRun, where: r.id == ^run.id)
      |> Repo.update_all(set: [target_table: "analytics"])

      assert {:error, error} = Worker.perform(%Oban.Job{args: %{"run_id" => run.id}})
      assert error =~ "invalid target_table"

      run = Repo.get!(BackfillRun, run.id)

      assert run.status == :failed
      assert run.error =~ "invalid target_table"
    end

    test "marks run as failed when ClickHouse returns an error" do
      Application.put_env(:oli, :clickhouse_analytics_module, ErrorAnalytics)

      run = insert_run(%{dry_run: false})

      assert {:error, _} = Worker.perform(%Oban.Job{args: %{"run_id" => run.id}})

      run = Repo.get!(BackfillRun, run.id)
      assert run.status == :failed
      assert run.error =~ "boom"
      refute run.finished_at == nil
    end

    test "records the outcome of a failed run only on its last attempt" do
      Application.put_env(:oli, :clickhouse_analytics_module, ErrorAnalytics)

      run = insert_run(%{dry_run: false})
      job = %Oban.Job{args: %{"run_id" => run.id}, max_attempts: 3}

      assert {:error, _} = Worker.perform(%{job | attempt: 1})
      assert Repo.get!(BackfillRun, run.id).status == :failed
      assert audit_events(:clickhouse_backfill_finished) == []

      assert {:error, _} = Worker.perform(%{job | attempt: 3})

      event =
        assert_audited(:clickhouse_backfill_finished,
          actor: {:system, :scheduled_maintenance},
          source: :job,
          outcome: :failed,
          entity_id: "backfill_run:#{run.id}"
        )

      assert event.details["error_code"] == "query_failed"
      refute inspect(stored_audit_fields(event)) =~ "boom"
    end

    test "records the outcome of a failed optimization on the last attempt" do
      Application.put_env(:oli, :clickhouse_analytics_module, OptimizeAnalytics)

      run = insert_run(%{dry_run: false})
      Process.put(:backfill_run_id, run.id)
      Process.put(:optimize_should_fail, true)

      job = %Oban.Job{args: %{"run_id" => run.id}, attempt: 3, max_attempts: 3}
      assert {:error, _} = Worker.perform(job)

      event = assert_audited(:clickhouse_backfill_finished, outcome: :failed)
      assert event.details["error_code"] == "optimization_failed"
    end

    for {label, target_table} <- [
          {"without", "analytics.custom_events"},
          {"with", "analytics.raw_events"}
        ] do
      test "a retry after an outcome that cannot be recorded does not repeat the insert, #{label} optimization" do
        Application.put_env(:oli, :clickhouse_analytics_module, CountingAnalytics)

        run = insert_run(%{dry_run: false, target_table: unquote(target_table)})
        job = %Oban.Job{args: %{"run_id" => run.id}, attempt: 1, max_attempts: 3}
        reject_audit_inserts()

        assert {:error, _} = Worker.perform(job)
        assert_received :insert_query

        Repo.query!("DROP TRIGGER reject_audit_insert ON audit_log_events")

        assert :ok = Worker.perform(%{job | attempt: 2})
        refute_received :insert_query

        run = Repo.get!(BackfillRun, run.id)
        assert run.status == :completed
        assert run.rows_written == 980
        assert [%{outcome: :succeeded}] = audit_events(:clickhouse_backfill_finished)
      end
    end

    test "records the outcome of a completed run as the admin who scheduled it" do
      Application.put_env(:oli, :clickhouse_analytics_module, DryRunAnalytics)

      context = author_audit_context()

      run =
        insert_run(%{dry_run: true, metadata: %{"audit_context" => Context.to_job_args(context)}})

      assert :ok = Worker.perform(%Oban.Job{args: %{"run_id" => run.id}})

      event =
        assert_audited(:clickhouse_backfill_finished,
          actor_type: :author,
          author_id: context.author_id,
          source: :job,
          outcome: :succeeded
        )

      assert event.parent_operation_id == context.operation_id
    end
  end

  defp insert_run(attrs) do
    defaults = %{
      target_table: "analytics.raw_events",
      s3_pattern: "s3://bucket/section/**/*.jsonl",
      format: "JSONAsString",
      options: %{},
      clickhouse_settings: %{},
      dry_run: false
    }

    attrs = Map.merge(defaults, attrs)

    %BackfillRun{}
    |> BackfillRun.creation_changeset(attrs)
    |> Repo.insert!()
  end
end
