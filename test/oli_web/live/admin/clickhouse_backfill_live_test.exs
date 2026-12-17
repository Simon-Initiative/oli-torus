defmodule OliWeb.Admin.ClickhouseBackfillLiveTest do
  use OliWeb.ConnCase, async: false
  use Oban.Testing, repo: Oli.Repo

  import Phoenix.LiveViewTest
  import Oli.Factory

  alias Oli.Repo
  alias Oli.Analytics.Backfill.{BackfillRun, Inventory, InventoryBatch, InventoryRun, Notifier}
  alias OliWeb.Admin.ClickhouseBackfillLive

  @route Routes.live_path(OliWeb.Endpoint, ClickhouseBackfillLive)

  defp clear_oban_jobs do
    Repo.delete_all(Oban.Job)
    :ok
  end

  defp open_manual_tab(view) do
    view
    |> element("button[phx-value-tab=\"manual\"]")
    |> render_click()

    view
  end

  defp enable_clickhouse_feature(_) do
    Application.put_env(:oli, :clickhouse_olap_enabled?, true)
    Oli.Features.bootstrap_feature_states()
    Oli.Features.change_state("clickhouse-olap", :enabled)
    Oli.Features.change_state("clickhouse-olap-bulk-ingest", :enabled)
    :ok
  end

  defp stub_clickhouse_config(_) do
    original_clickhouse = Application.get_env(:oli, :clickhouse)

    Application.put_env(:oli, :clickhouse, %{
      host: "http://localhost",
      http_port: 8123,
      native_port: 9000,
      query_user: "test",
      query_password: "secret",
      admin_user: "admin",
      admin_password: "admin-secret",
      database: "analytics"
    })

    on_exit(fn ->
      if original_clickhouse do
        Application.put_env(:oli, :clickhouse, original_clickhouse)
      else
        Application.delete_env(:oli, :clickhouse)
      end
    end)

    :ok
  end

  describe "access control" do
    test "redirects unauthenticated visitor to author login", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/authors/log_in"}}} = live(conn, @route)
    end

    test "redirects non-admin author to workspace", %{conn: conn} do
      author = insert(:author)
      conn = log_in_author(conn, author)
      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} = live(conn, @route)
    end
  end

  describe "system admin" do
    setup [:admin_conn, :enable_clickhouse_feature, :stub_clickhouse_config]

    test "shows batch orchestration tab by default", %{conn: conn} do
      {:ok, _view, html} = live(conn, @route)

      assert html =~ "ClickHouse Backfills"
      assert html =~ "Schedule Backfill"
      assert html =~ "Inventory Backfill Runs"
    end

    test "can switch to manual backfill tab", %{conn: conn} do
      {:ok, view, html} = live(conn, @route)

      assert html =~ "Inventory Backfill"

      view
      |> element("button[phx-value-tab=\"manual\"]")
      |> render_click()

      assert_patch(view, ~p"/admin/clickhouse/backfill?active_tab=manual")

      rendered = render(view)
      assert rendered =~ "Schedule Backfill"
      assert rendered =~ "Recent Runs"
    end

    test "manual dry-run form shows post-backfill optimize unchecked and disabled by default", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, @route)
      view |> open_manual_tab()

      html = render(view)

      assert html =~ "Run final table optimization after backfill is completed"

      refute has_element?(
               view,
               "#backfill-optimize-after-backfill-disabled[checked]"
             )

      assert has_element?(
               view,
               "#backfill-optimize-after-backfill-disabled[disabled]"
             )
    end

    test "shows derived target table and no editable target table input", %{conn: conn} do
      {:ok, view, _html} = live(conn, @route)
      view |> open_manual_tab()

      html = render(view)

      assert html =~ "analytics.raw_events"
      refute has_element?(view, "input[name=\"backfill[target_table]\"]")
      refute has_element?(view, "input[name=\"inventory[target_table]\"]")
    end

    test "respects active_tab param", %{conn: conn} do
      {:ok, _view, html} = live(conn, @route <> "?active_tab=manual")

      assert html =~ "Schedule Backfill"
      assert html =~ "Recent Runs"
    end

    test "treats batch param as inventory tab", %{conn: conn} do
      {:ok, _view, html} = live(conn, @route <> "?active_tab=batch")

      assert html =~ "Schedule Backfill"
      assert html =~ "Inventory Backfill Runs"
    end

    test "inventory form defaults to previous day", %{conn: conn} do
      {:ok, _view, html} = live(conn, @route)

      yesterday =
        Date.utc_today()
        |> Date.add(-1)
        |> Date.to_iso8601()

      assert html =~ "value=\"#{yesterday}\""
    end

    test "inventory backfill form enables post-backfill optimize by default", %{conn: conn} do
      {:ok, view, _html} = live(conn, @route)

      assert has_element?(
               view,
               "#inventory-optimize-after-backfill-enabled[checked]"
             )

      refute has_element?(
               view,
               "#inventory-optimize-after-backfill-enabled[disabled]"
             )
    end

    test "inventory dry run disables and unchecks post-backfill optimize", %{conn: conn} do
      {:ok, view, _html} = live(conn, @route)

      params = %{
        "inventory_date" => "2024-07-01",
        "dry_run" => "true"
      }

      render_change(view, "inventory_validate", %{"inventory" => params})

      refute has_element?(
               view,
               "#inventory-optimize-after-backfill-disabled[checked]"
             )

      assert has_element?(
               view,
               "#inventory-optimize-after-backfill-disabled[disabled]"
             )
    end

    test "inventory restores optimize preference after dry run is turned off", %{conn: conn} do
      {:ok, view, _html} = live(conn, @route)

      params = %{
        "inventory_date" => "2024-07-01",
        "dry_run" => "true"
      }

      render_change(view, "inventory_validate", %{"inventory" => params})

      refute has_element?(
               view,
               "#inventory-optimize-after-backfill-disabled[checked]"
             )

      params =
        params
        |> Map.delete("dry_run")
        |> Map.put("optimize_after_backfill_preference", "true")

      render_change(view, "inventory_validate", %{"inventory" => params})

      assert has_element?(
               view,
               "#inventory-optimize-after-backfill-enabled[checked]"
             )

      refute has_element?(
               view,
               "#inventory-optimize-after-backfill-enabled[disabled]"
             )
    end

    test "changing inventory checkbox does not open advanced section", %{conn: conn} do
      {:ok, view, _html} = live(conn, @route)

      refute has_element?(view, "details[open] summary", "Advanced")

      params = %{
        "inventory_date" => "2024-07-01",
        "optimize_after_backfill_preference" => "false"
      }

      render_change(view, "inventory_validate", %{"inventory" => params})

      refute has_element?(view, "details[open] summary", "Advanced")

      advanced_params = Map.put(params, "batch_chunk_size", "25")

      render_change(view, "inventory_validate", %{"inventory" => advanced_params})

      assert has_element?(view, "details[open] summary", "Advanced")
    end

    test "shows batch progress", %{conn: conn} do
      run =
        %InventoryRun{
          inventory_date: ~D[2024-07-01],
          inventory_prefix: "prefix",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :running,
          total_batches: 1
        }
        |> Repo.insert!()

      %InventoryBatch{
        run_id: run.id,
        sequence: 1,
        parquet_key: "key",
        processed_objects: 5,
        object_count: 10,
        status: :running
      }
      |> Repo.insert!()

      {:ok, _view, html} = live(conn, @route)

      assert html =~ "50.0% complete"
    end

    test "schedules inventory dry run", %{conn: conn, admin: admin} do
      Repo.delete_all(InventoryRun)
      clear_oban_jobs()

      {:ok, view, _html} = live(conn, @route)

      params = %{
        "inventory_date" => "2024-07-01",
        "dry_run" => "true"
      }

      view
      |> form("form[phx-submit=\"inventory_schedule\"]", %{"inventory" => params})
      |> render_submit()

      assert [%InventoryRun{} = run] = Repo.all(InventoryRun)
      assert run.dry_run
      assert run.metadata["dry_run"]
      assert run.metadata["optimize_after_backfill"] == false
      assert run.metadata["max_simultaneous_batches"] == 1
      assert run.metadata["max_batch_retries"] == 1
      assert run.metadata["http_timeout_ms"] == 30_000
      assert run.metadata["http_recv_timeout_ms"] == 300_000

      rendered = render(view)
      assert rendered =~ "Dry run: Yes"
      assert rendered =~ "Inventory batch run has been enqueued"

      assert_audited(:clickhouse_backfill_scheduled,
        actor: admin,
        source: :ui,
        entity_id: "inventory_run:#{run.id}",
        event_key: "clickhouse_backfill:inventory:scheduled"
      )
    end

    test "inventory scheduling uses config-driven defaults", %{conn: conn} do
      Repo.delete_all(InventoryRun)
      clear_oban_jobs()

      {:ok, view, _html} = live(conn, @route)

      params = %{
        "inventory_date" => "2024-07-02"
      }

      view
      |> form("form[phx-submit=\"inventory_schedule\"]", %{"inventory" => params})
      |> render_submit()

      assert [%InventoryRun{} = run] = Repo.all(InventoryRun)
      assert run.target_table == "analytics.raw_events"
      assert run.metadata["max_simultaneous_batches"] == 1
      assert run.metadata["max_batch_retries"] == 1
      assert run.metadata["http_timeout_ms"] == 30_000
      assert run.metadata["http_recv_timeout_ms"] == 300_000
      assert run.metadata["optimize_after_backfill"]
      refute run.dry_run

      rendered = render(view)
      assert rendered =~ "Inventory batch run has been enqueued"
    end

    test "inventory scheduling can disable post-backfill optimize", %{conn: conn} do
      Repo.delete_all(InventoryRun)
      clear_oban_jobs()

      {:ok, view, _html} = live(conn, @route)

      params = %{
        "inventory_date" => "2024-07-04",
        "optimize_after_backfill_preference" => "false"
      }

      view
      |> form("form[phx-submit=\"inventory_schedule\"]", %{"inventory" => params})
      |> render_submit()

      assert [%InventoryRun{} = run] = Repo.all(InventoryRun)
      assert run.metadata["optimize_after_backfill"] == false

      rendered = render(view)
      assert rendered =~ "Post-backfill optimize: No"
    end

    test "inventory scheduling records date range filters", %{conn: conn} do
      Repo.delete_all(InventoryRun)
      clear_oban_jobs()

      {:ok, view, _html} = live(conn, @route)

      params = %{
        "inventory_date" => "2024-07-03",
        "date_range_start" => "2024-07-03T00:00",
        "date_range_end" => "2024-07-03T23:59"
      }

      view
      |> form("form[phx-submit=\"inventory_schedule\"]", %{"inventory" => params})
      |> render_submit()

      assert [%InventoryRun{} = run] = Repo.all(InventoryRun)

      assert %{"filters" => %{"date_range" => range}} = run.metadata
      assert range["start"] == "2024-07-03T00:00:00Z"
      assert range["end"] == "2024-07-03T23:59:00Z"
    end

    test "shows skipped object counts", %{conn: conn} do
      Repo.delete_all(InventoryRun)

      %InventoryRun{
        inventory_date: ~D[2024-09-01],
        inventory_prefix: "inventory/prefix",
        manifest_url: "https://example.com/manifest.json",
        manifest_bucket: "bucket",
        target_table: "analytics.raw_events",
        format: "JSONAsString",
        status: :running,
        metadata: %{"skipped_objects" => 7}
      }
      |> Repo.insert!()

      {:ok, _view, html} = live(conn, @route)

      assert html =~ "Skipped objects: 7"
    end

    test "allows deleting completed backfill run", %{conn: conn, admin: admin} do
      Repo.delete_all(BackfillRun)

      run =
        %BackfillRun{
          target_table: "analytics.raw_events",
          s3_pattern: "s3://bucket/path/**/*.jsonl",
          format: "JSONAsString",
          status: :completed
        }
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, @route)
      view |> open_manual_tab()

      view
      |> element("button[phx-click=\"delete_backfill_run\"][phx-value-id=\"#{run.id}\"]")
      |> render_click()

      refute Repo.get(BackfillRun, run.id)
      assert render(view) =~ "Run #{run.id} deleted"

      assert_audited(:clickhouse_backfill_deleted,
        actor: admin,
        source: :ui,
        entity_id: "backfill_run:#{run.id}"
      )
    end

    test "allows deleting completed inventory run", %{conn: conn, admin: admin} do
      Repo.delete_all(InventoryRun)

      run =
        %InventoryRun{
          inventory_date: ~D[2024-08-01],
          inventory_prefix: "inventory/prefix",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "test-inventory-bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :completed
        }
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, @route)

      view
      |> element("button[phx-click=\"delete_inventory_run\"][phx-value-id=\"#{run.id}\"]")
      |> render_click()

      refute Repo.get(InventoryRun, run.id)
      assert render(view) =~ "Inventory run #{run.id} deleted"

      assert_audited(:clickhouse_backfill_deleted,
        actor: admin,
        source: :ui,
        entity_id: "inventory_run:#{run.id}"
      )
    end

    test "shows validation error for invalid JSON settings", %{conn: conn} do
      {:ok, view, _html} = live(conn, @route)
      view |> open_manual_tab()

      params = %{
        "s3_pattern" => "s3://bucket/**/*.jsonl",
        "format" => "JSONAsString",
        "clickhouse_settings" => "{not-json}"
      }

      html = render_change(view, "validate", %{"backfill" => params})

      assert html =~ "invalid JSON"
      refute html =~ "Backfill job has been enqueued"
    end

    test "enqueues backfill job on submit", %{conn: conn, admin: admin} do
      Repo.delete_all(BackfillRun)

      {:ok, view, _html} = live(conn, @route)

      params = %{
        "s3_pattern" => "s3://bucket/**/*.jsonl",
        "format" => "JSONAsString",
        "dry_run" => "true"
      }

      view |> open_manual_tab()

      html =
        view
        |> form("form[phx-submit=\"schedule\"]", %{"backfill" => params})
        |> render_submit()

      assert html =~ "Backfill job has been enqueued"

      assert [%BackfillRun{} = run] = Repo.all(BackfillRun)
      assert run.s3_pattern == "s3://bucket/**/*.jsonl"
      assert run.target_table == "analytics.raw_events"
      assert run.dry_run
      assert run.metadata["optimize_after_backfill"] == false

      assert_enqueued(worker: Oli.Analytics.Backfill.Worker, args: %{"run_id" => run.id})

      assert_audited(:clickhouse_backfill_scheduled,
        actor: admin,
        source: :ui,
        entity_id: "backfill_run:#{run.id}",
        event_key: "clickhouse_backfill:backfill:scheduled"
      )
    end

    test "can disable post-backfill optimize when scheduling a backfill", %{conn: conn} do
      Repo.delete_all(BackfillRun)

      {:ok, view, _html} = live(conn, @route)

      params = %{
        "s3_pattern" => "s3://bucket/**/*.jsonl",
        "format" => "JSONAsString",
        "optimize_after_backfill_preference" => "false"
      }

      view |> open_manual_tab()

      render_change(view, "validate", %{"backfill" => params})

      view
      |> form("form[phx-submit=\"schedule\"]", %{"backfill" => params})
      |> render_submit()

      assert [%BackfillRun{} = run] = Repo.all(BackfillRun)
      assert run.metadata["optimize_after_backfill"] == false

      html = render(view)
      assert html =~ "Post-backfill optimize: No"
    end

    test "manual form restores optimize preference after dry run is turned off", %{conn: conn} do
      {:ok, view, _html} = live(conn, @route)
      view |> open_manual_tab()

      params = %{
        "s3_pattern" => "s3://bucket/**/*.jsonl",
        "format" => "JSONAsString",
        "dry_run" => "true"
      }

      render_change(view, "validate", %{"backfill" => params})

      refute has_element?(
               view,
               "#backfill-optimize-after-backfill-disabled[checked]"
             )

      params =
        params
        |> Map.delete("dry_run")
        |> Map.put("optimize_after_backfill_preference", "true")

      render_change(view, "validate", %{"backfill" => params})

      assert has_element?(
               view,
               "#backfill-optimize-after-backfill-enabled[checked]"
             )

      refute has_element?(
               view,
               "#backfill-optimize-after-backfill-enabled[disabled]"
             )
    end

    test "shows an error when admin credentials are not configured for manual backfill", %{
      conn: conn
    } do
      Application.put_env(:oli, :clickhouse, %{
        host: "http://localhost",
        http_port: 8123,
        native_port: 9000,
        query_user: "test",
        query_password: "secret",
        admin_user: nil,
        admin_password: nil,
        database: "analytics"
      })

      Repo.delete_all(BackfillRun)

      {:ok, view, _html} = live(conn, @route)

      params = %{
        "s3_pattern" => "s3://bucket/**/*.jsonl",
        "format" => "JSONAsString",
        "dry_run" => "true"
      }

      view |> open_manual_tab()

      html =
        view
        |> form("form[phx-submit=\"schedule\"]", %{"backfill" => params})
        |> render_submit()

      assert html =~ "ClickHouse admin credentials are not configured"
      assert Repo.all(BackfillRun) == []
    end

    test "shows an error when admin credentials are not configured for inventory backfill", %{
      conn: conn
    } do
      Application.put_env(:oli, :clickhouse, %{
        host: "http://localhost",
        http_port: 8123,
        native_port: 9000,
        query_user: "test",
        query_password: "secret",
        admin_user: nil,
        admin_password: nil,
        database: "analytics"
      })

      Repo.delete_all(InventoryRun)
      clear_oban_jobs()

      {:ok, view, _html} = live(conn, @route)

      params = %{
        "inventory_date" => "2024-07-01",
        "dry_run" => "true"
      }

      html =
        view
        |> form("form[phx-submit=\"inventory_schedule\"]", %{"inventory" => params})
        |> render_submit()

      assert html =~ "ClickHouse admin credentials are not configured"
      assert Repo.all(InventoryRun) == []
    end

    test "normalizes https S3 URLs to s3:// notation", %{conn: conn} do
      Repo.delete_all(BackfillRun)

      {:ok, view, _html} = live(conn, @route)

      params = %{
        "s3_pattern" => "https://torus-xapi-dev.s3.amazonaws.com/section/test/**/*.jsonl",
        "format" => "JSONAsString"
      }

      view |> open_manual_tab()

      view
      |> form("form[phx-submit=\"schedule\"]", %{"backfill" => params})
      |> render_submit()

      assert [%BackfillRun{} = run] = Repo.all(BackfillRun)
      assert run.s3_pattern == "s3://torus-xapi-dev/section/test/**/*.jsonl"
    end

    test "normalizes s3 URL containing regional host", %{conn: conn} do
      Repo.delete_all(BackfillRun)

      {:ok, view, _html} = live(conn, @route)

      params = %{
        "s3_pattern" => "s3://torus-xapi-dev.s3.amazonaws.com/section/test/**/*.jsonl",
        "format" => "JSONAsString"
      }

      view |> open_manual_tab()

      view
      |> form("form[phx-submit=\"schedule\"]", %{"backfill" => params})
      |> render_submit()

      assert [%BackfillRun{} = run] = Repo.all(BackfillRun)
      assert run.s3_pattern == "s3://torus-xapi-dev/section/test/**/*.jsonl"
    end

    test "renders progress bar for running run", %{conn: conn} do
      Repo.delete_all(BackfillRun)

      Repo.insert!(%BackfillRun{
        target_table: "analytics.raw_events",
        s3_pattern: "s3://bucket/path/**/*.jsonl",
        format: "JSONAsString",
        status: :running,
        dry_run: true,
        query_id: "progress-query",
        metadata: %{
          "progress" => %{
            "percent" => 42.5,
            "read_rows" => 425,
            "total_rows" => 1_000
          }
        }
      })

      {:ok, view, _html} = live(conn, @route)
      view |> open_manual_tab()

      html = render(view)

      assert html =~ "width: 42.5%"
      assert html =~ "Rows: 425 / 1000 (42.5%)"
    end

    test "shows optimization as the final in-progress step", %{conn: conn} do
      Repo.delete_all(BackfillRun)

      Repo.insert!(%BackfillRun{
        target_table: "analytics.raw_events",
        s3_pattern: "s3://bucket/path/**/*.jsonl",
        format: "JSONAsString",
        status: :optimizing,
        dry_run: false,
        query_id: "insert-query",
        metadata: %{
          "optimization" => %{
            "status" => "running",
            "query_id" => "optimize-query"
          }
        }
      })

      {:ok, view, _html} = live(conn, @route)
      view |> open_manual_tab()

      html = render(view)

      assert html =~ "Optimizing"
      assert html =~ "Final step: running OPTIMIZE TABLE ... FINAL"
      assert html =~ "Optimize Query ID: optimize-query"
      refute html =~ ">Completed<"
    end

    test "surfaces optimization failure explicitly", %{conn: conn} do
      Repo.delete_all(BackfillRun)

      Repo.insert!(%BackfillRun{
        target_table: "analytics.raw_events",
        s3_pattern: "s3://bucket/path/**/*.jsonl",
        format: "JSONAsString",
        status: :failed,
        dry_run: false,
        query_id: "insert-query",
        error: "optimize failed",
        metadata: %{
          "optimization" => %{
            "status" => "failed",
            "query_id" => "optimize-query",
            "error" => "optimize failed"
          }
        }
      })

      {:ok, view, _html} = live(conn, @route)
      view |> open_manual_tab()

      html = render(view)

      assert html =~ "Optimization failed"
      assert html =~ "optimize failed"
    end

    test "retry inventory batch enqueues job", %{conn: conn} do
      clear_oban_jobs()

      run =
        %InventoryRun{
          inventory_date: ~D[2024-07-01],
          inventory_prefix: "torus/inventory/2024-07-01",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "test-inventory-bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :failed,
          dry_run: false,
          total_batches: 1,
          failed_batches: 1,
          completed_batches: 0,
          running_batches: 0,
          pending_batches: 0
        }
        |> Repo.insert!()

      batch =
        %InventoryBatch{
          run_id: run.id,
          sequence: 1,
          parquet_key: "torus/path/file.parquet",
          status: :failed,
          object_count: 10,
          processed_objects: 4,
          attempts: 1,
          metadata: %{}
        }
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, @route)

      view
      |> element("button[phx-value-tab=\"batch\"]")
      |> render_click()

      view
      |> element("button[phx-click=\"retry_inventory_batch\"][phx-value-id=\"#{batch.id}\"]")
      |> render_click()

      assert_enqueued(
        worker: Oli.Analytics.Backfill.Inventory.BatchWorker,
        args: %{"batch_id" => batch.id}
      )

      assert [%{max_attempts: 1}] =
               all_enqueued(worker: Oli.Analytics.Backfill.Inventory.BatchWorker)

      assert render(view) =~ "retry queued"
    end

    test "can edit execution settings for a paused inventory run", %{conn: conn} do
      run =
        %InventoryRun{
          inventory_date: ~D[2024-07-01],
          inventory_prefix: "torus/inventory/2024-07-01",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "test-inventory-bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :paused,
          dry_run: false,
          metadata: %{
            "batch_chunk_size" => 1000,
            "manifest_page_size" => 20_000,
            "max_simultaneous_batches" => 1,
            "max_batch_retries" => 1,
            "http_timeout_ms" => 30_000,
            "http_recv_timeout_ms" => 300_000
          }
        }
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, @route)

      collapsed =
        render(view)

      assert collapsed =~
               ~s(aria-controls="inventory-run-settings-#{run.id}")

      assert collapsed =~ ~s(aria-expanded="false")

      view
      |> element("button[phx-click=\"edit_inventory_run_settings\"][phx-value-id=\"#{run.id}\"]")
      |> render_click()

      expanded = render(view)
      assert expanded =~ "Edit Execution Settings"
      assert expanded =~ ~s(id="inventory-run-settings-#{run.id}")
      assert expanded =~ ~s(aria-expanded="true")

      params = %{
        "batch_chunk_size" => "100",
        "manifest_page_size" => "2000",
        "max_simultaneous_batches" => "2",
        "max_batch_retries" => "3",
        "http_timeout_ms" => "45000",
        "http_recv_timeout_ms" => "420000"
      }

      view
      |> form(
        "form[phx-submit=\"save_inventory_run_settings\"][phx-value-id=\"#{run.id}\"]",
        %{"inventory_run_settings" => params}
      )
      |> render_submit()

      run = Repo.get!(InventoryRun, run.id)

      assert run.metadata["batch_chunk_size"] == 100
      assert run.metadata["manifest_page_size"] == 2000
      assert run.metadata["max_simultaneous_batches"] == 2
      assert run.metadata["max_batch_retries"] == 3
      assert run.metadata["http_timeout_ms"] == 45_000
      assert run.metadata["http_recv_timeout_ms"] == 420_000

      rendered = render(view)
      assert rendered =~ "Run #{run.id} settings updated."
      refute rendered =~ "Edit Execution Settings"
    end

    test "inventory scheduling accepts timeout overrides", %{conn: conn} do
      Repo.delete_all(InventoryRun)
      clear_oban_jobs()

      {:ok, view, _html} = live(conn, @route)

      params = %{
        "inventory_date" => "2024-07-06",
        "http_timeout_ms" => "45000",
        "http_recv_timeout_ms" => "420000"
      }

      view
      |> form("form[phx-submit=\"inventory_schedule\"]", %{"inventory" => params})
      |> render_submit()

      assert [%InventoryRun{} = run] = Repo.all(InventoryRun)
      assert run.metadata["http_timeout_ms"] == 45_000
      assert run.metadata["http_recv_timeout_ms"] == 420_000

      rendered = render(view)
      assert rendered =~ "HTTP timeout: 45000 ms"
      assert rendered =~ "HTTP receive timeout: 420000 ms"
    end

    test "cancel inventory run transitions status to cancelled", %{conn: conn, admin: admin} do
      run =
        %InventoryRun{
          inventory_date: ~D[2024-07-01],
          inventory_prefix: "torus/inventory/2024-07-01",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "test-inventory-bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :running,
          dry_run: false,
          total_batches: 2,
          running_batches: 1,
          pending_batches: 1
        }
        |> Repo.insert!()

      running_batch =
        %InventoryBatch{
          run_id: run.id,
          sequence: 1,
          parquet_key: "torus/path/running.parquet",
          status: :running,
          object_count: 10,
          processed_objects: 4
        }
        |> Repo.insert!()

      pending_batch =
        %InventoryBatch{
          run_id: run.id,
          sequence: 2,
          parquet_key: "torus/path/failed.parquet",
          status: :pending,
          object_count: 8,
          processed_objects: 0
        }
        |> Repo.insert!()

      _ = Inventory.recompute_run_aggregates(run)

      {:ok, view, _html} = live(conn, @route)

      view
      |> element("button[phx-value-tab=\"batch\"]")
      |> render_click()

      view
      |> element("button[phx-click=\"cancel_inventory_run\"][phx-value-id=\"#{run.id}\"]")
      |> render_click()

      run = Repo.get!(InventoryRun, run.id)
      running_batch = Repo.get!(InventoryBatch, running_batch.id)
      pending_batch = Repo.get!(InventoryBatch, pending_batch.id)

      assert run.status == :cancelled
      refute is_nil(run.finished_at)
      assert running_batch.status == :cancelled
      assert pending_batch.status == :cancelled

      rendered = render(view)
      assert rendered =~ "Run #{run.id} cancellation requested"
      assert rendered =~ "Cancelled"

      assert_audited(:clickhouse_backfill_canceled,
        actor: admin,
        source: :ui,
        entity_id: "inventory_run:#{run.id}"
      )
    end

    test "pause inventory run transitions status to paused", %{conn: conn} do
      run =
        %InventoryRun{
          inventory_date: ~D[2024-07-01],
          inventory_prefix: "torus/inventory/2024-07-01",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "test-inventory-bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :running,
          dry_run: false,
          total_batches: 1,
          running_batches: 1
        }
        |> Repo.insert!()

      batch =
        %InventoryBatch{
          run_id: run.id,
          sequence: 1,
          parquet_key: "torus/path/running.parquet",
          status: :pending,
          object_count: 12,
          processed_objects: 6
        }
        |> Repo.insert!()

      _ = Inventory.recompute_run_aggregates(run)

      {:ok, view, _html} = live(conn, @route)

      view
      |> element("button[phx-value-tab=\"batch\"]")
      |> render_click()

      view
      |> element("button[phx-click=\"pause_inventory_run\"][phx-value-id=\"#{run.id}\"]")
      |> render_click()

      batch = Repo.get!(InventoryBatch, batch.id)
      run = Repo.get!(InventoryRun, run.id)

      assert batch.status == :paused
      assert run.status == :paused

      rendered = render(view)
      assert rendered =~ "Run #{run.id} paused"
    end

    test "resume inventory run transitions status to pending", %{conn: conn} do
      run =
        %InventoryRun{
          inventory_date: ~D[2024-07-01],
          inventory_prefix: "torus/inventory/2024-07-01",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "test-inventory-bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :paused,
          dry_run: false,
          total_batches: 1,
          running_batches: 0,
          pending_batches: 1,
          metadata: %{"pause_requested" => true}
        }
        |> Repo.insert!()

      batch =
        %InventoryBatch{
          run_id: run.id,
          sequence: 1,
          parquet_key: "torus/path/paused.parquet",
          status: :paused,
          object_count: 20,
          processed_objects: 10,
          metadata: %{"pause_requested" => false}
        }
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, @route)

      view
      |> element("button[phx-value-tab=\"batch\"]")
      |> render_click()

      view
      |> element("button[phx-click=\"resume_inventory_run\"][phx-value-id=\"#{run.id}\"]")
      |> render_click()

      batch = Repo.get!(InventoryBatch, batch.id)
      run = Repo.get!(InventoryRun, run.id)

      assert batch.status in [:pending, :queued]
      assert run.status in [:running, :pending]
      refute run.metadata["pause_requested"]

      rendered = render(view)
      assert rendered =~ "Run #{run.id} resumed"
    end

    test "cancelled inventory runs only show delete run", %{conn: conn} do
      run =
        %InventoryRun{
          inventory_date: ~D[2024-07-02],
          inventory_prefix: "torus/inventory/2024-07-02",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "test-inventory-bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :cancelled,
          metadata: %{"pause_requested" => true}
        }
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, @route)

      view
      |> element("button[phx-value-tab=\"batch\"]")
      |> render_click()

      refute has_element?(
               view,
               "button[phx-click=\"resume_inventory_run\"][phx-value-id=\"#{run.id}\"]"
             )

      refute has_element?(
               view,
               "button[phx-click=\"pause_inventory_run\"][phx-value-id=\"#{run.id}\"]"
             )

      refute has_element?(
               view,
               "button[phx-click=\"cancel_inventory_run\"][phx-value-id=\"#{run.id}\"]"
             )

      assert has_element?(
               view,
               "button[phx-click=\"delete_inventory_run\"][phx-value-id=\"#{run.id}\"]",
               "Delete Run"
             )
    end

    test "active inventory runs show pause and cancel but not resume", %{
      conn: conn
    } do
      run =
        %InventoryRun{
          inventory_date: ~D[2024-07-03],
          inventory_prefix: "torus/inventory/2024-07-03",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "test-inventory-bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :running,
          metadata: %{"pause_requested" => true}
        }
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, @route)

      view
      |> element("button[phx-value-tab=\"batch\"]")
      |> render_click()

      assert has_element?(
               view,
               "button.btn-secondary[phx-click=\"pause_inventory_run\"][phx-value-id=\"#{run.id}\"]",
               "Pause"
             )

      refute has_element?(
               view,
               "button[phx-click=\"resume_inventory_run\"][phx-value-id=\"#{run.id}\"]"
             )

      assert has_element?(
               view,
               "button.btn-warning[phx-click=\"cancel_inventory_run\"][phx-value-id=\"#{run.id}\"]",
               "Cancel"
             )
    end

    test "renders pause as neutral and cancel as warning when both controls are available", %{
      conn: conn
    } do
      run =
        %InventoryRun{
          inventory_date: ~D[2024-07-04],
          inventory_prefix: "torus/inventory/2024-07-04",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "test-inventory-bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :running
        }
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, @route)

      view
      |> element("button[phx-value-tab=\"batch\"]")
      |> render_click()

      assert has_element?(
               view,
               "button.btn-secondary[phx-click=\"pause_inventory_run\"][phx-value-id=\"#{run.id}\"]",
               "Pause"
             )

      assert has_element?(
               view,
               "button.btn-warning[phx-click=\"cancel_inventory_run\"][phx-value-id=\"#{run.id}\"]",
               "Cancel"
             )
    end

    test "shows delete run immediately for cancelled inventory runs", %{conn: conn} do
      run =
        %InventoryRun{
          inventory_date: ~D[2024-07-05],
          inventory_prefix: "torus/inventory/2024-07-05",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "test-inventory-bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :cancelled
        }
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, @route)

      view
      |> element("button[phx-value-tab=\"batch\"]")
      |> render_click()

      assert has_element?(
               view,
               "button[phx-click=\"delete_inventory_run\"][phx-value-id=\"#{run.id}\"]",
               "Delete Run"
             )
    end

    test "paused inventory runs show resume and cancel but not pause", %{conn: conn} do
      run =
        %InventoryRun{
          inventory_date: ~D[2024-07-06],
          inventory_prefix: "torus/inventory/2024-07-06",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "test-inventory-bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :paused
        }
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, @route)

      view
      |> element("button[phx-value-tab=\"batch\"]")
      |> render_click()

      refute has_element?(
               view,
               "button[phx-click=\"pause_inventory_run\"][phx-value-id=\"#{run.id}\"]"
             )

      assert has_element?(
               view,
               "button[phx-click=\"resume_inventory_run\"][phx-value-id=\"#{run.id}\"]",
               "Resume"
             )

      assert has_element?(
               view,
               "button[phx-click=\"cancel_inventory_run\"][phx-value-id=\"#{run.id}\"]",
               "Cancel"
             )
    end

    test "completed inventory runs only show delete run", %{conn: conn} do
      run =
        %InventoryRun{
          inventory_date: ~D[2024-07-07],
          inventory_prefix: "torus/inventory/2024-07-07",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "test-inventory-bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :completed
        }
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, @route)

      view
      |> element("button[phx-value-tab=\"batch\"]")
      |> render_click()

      refute has_element?(
               view,
               "button[phx-click=\"pause_inventory_run\"][phx-value-id=\"#{run.id}\"]"
             )

      refute has_element?(
               view,
               "button[phx-click=\"resume_inventory_run\"][phx-value-id=\"#{run.id}\"]"
             )

      refute has_element?(
               view,
               "button[phx-click=\"cancel_inventory_run\"][phx-value-id=\"#{run.id}\"]"
             )

      assert has_element?(
               view,
               "button[phx-click=\"delete_inventory_run\"][phx-value-id=\"#{run.id}\"]",
               "Delete Run"
             )
    end

    test "notifier updates refresh batch status and run metrics without full page reload", %{
      conn: conn
    } do
      run =
        %InventoryRun{
          inventory_date: ~D[2024-07-08],
          inventory_prefix: "torus/inventory/2024-07-08",
          manifest_url: "https://example.com/manifest.json",
          manifest_bucket: "test-inventory-bucket",
          target_table: "analytics.raw_events",
          format: "JSONAsString",
          status: :running,
          total_batches: 1,
          completed_batches: 0,
          running_batches: 0,
          pending_batches: 1,
          rows_ingested: 0,
          bytes_ingested: 0
        }
        |> Repo.insert!()

      batch =
        %InventoryBatch{
          run_id: run.id,
          sequence: 1,
          parquet_key: "torus/path/queued.parquet",
          status: :queued,
          object_count: 10,
          processed_objects: 0
        }
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, @route)

      html = render(view)
      assert html =~ "Rows written: 0"
      assert html =~ "Queued"

      batch
      |> InventoryBatch.changeset(%{
        status: :queued,
        processed_objects: 4,
        rows_ingested: 40,
        bytes_ingested: 400
      })
      |> Repo.update!()

      run
      |> InventoryRun.changeset(%{
        rows_ingested: 40,
        bytes_ingested: 400,
        running_batches: 1,
        pending_batches: 0
      })
      |> Repo.update!()

      :ok = Notifier.broadcast(:inventory_batch, %{run_id: run.id, batch_id: batch.id})

      html = render(view)
      assert html =~ "Rows written: 40"
      assert html =~ "Bytes written: 400"
      assert html =~ "Processed: 4"
      refute html =~ ">Queued<"
      assert has_element?(view, "tbody span", "Running")
    end
  end
end
