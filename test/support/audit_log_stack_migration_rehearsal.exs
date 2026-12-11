# Rehearses the four Audit Log migrations together, as a release runs them, on a newly created
# disposable database with the real schema:
#
#   * 20261030155349 partitions audit_log_events and converts its legacy rows to version 1;
#   * 20261119193918 converts the settings_changes history to audit events and drops the table;
#   * 20261201204757 renames the learner intervention events in two checks;
#   * 20261203182252 renames the ClickHouse admin operation event on every row.
#
# The database is built by every earlier migration of the repository, then loaded with legacy
# audit events (some with the old ClickHouse name) and a settings_changes history whose foreign
# keys point at real sections and resources. The four migrations run up one at a time, down
# one at a time in reverse order, and up again. Each step reports its duration, WAL bytes, and
# how long a concurrent read of audit_log_events waited, and the data is checked after each
# direction: row counts, renamed events, validated checks, and, after the rollback, checksums
# equal to the original tables (password values come back as the documented "[redacted]").
#
#   MIX_ENV=test mix run --no-start test/support/audit_log_stack_migration_rehearsal.exs
#
# AUDIT_STACK_REHEARSAL lists the volumes as legacy_events:settings_changes pairs (default:
# production on 2026-10-29, 6,269 events and about 440,000 settings changes, and ten times it).
# Never reuses an existing database; the database is dropped after each volume.
defmodule AuditLogStackMigrationRehearsal do
  @database "oli_audit_log_stack_migration_rehearsal"
  @path "priv/repo/migrations"
  @stack [20_261_030_155_349, 20_261_119_193_918, 20_261_201_204_757, 20_261_203_182_252]
  @base 20_261_028_171_543
  @sections 500
  @resources 20_000
  @clickhouse_share 20

  @doc false
  def run(config, volumes) do
    Process.flag(:trap_exit, true)

    for {events, settings} <- volumes do
      with_database(config, fn ->
        IO.puts("\n## #{format(events)} legacy events, #{format(settings)} settings changes\n")

        {base_seconds, _} =
          :timer.tc(
            fn -> Ecto.Migrator.run(Oli.Repo, @path, :up, to: @base, log: false) end,
            :second
          )

        {load_seconds, :ok} = :timer.tc(fn -> load(events, settings) end, :second)
        IO.puts("Schema built in #{base_seconds} s, data loaded in #{load_seconds} s.\n")

        original = snapshot()

        conn_config =
          config |> Keyword.put(:database, @database) |> Keyword.drop([:pool, :pool_size])

        up = Enum.map(@stack, &step(conn_config, :up, &1))
        verify_up(events, settings)

        down = @stack |> Enum.reverse() |> Enum.map(&step(conn_config, :down, &1))
        verify_down(original)

        again = Enum.map(@stack, &step(conn_config, :up, &1))
        verify_up(events, settings)

        report(up ++ down ++ again)
      end)
    end
  end

  # -- Data ------------------------------------------------------------------------------------

  defp load(events, settings) do
    sql("""
    INSERT INTO resources (inserted_at, updated_at)
    SELECT now(), now() FROM generate_series(1, #{@resources})
    """)

    sql("""
    INSERT INTO sections (title, slug, inserted_at, updated_at)
    SELECT 'Section ' || g, 'section-' || g, now(), now() FROM generate_series(1, #{@sections}) g
    """)

    # Spread over the production range, with gaps between IDs; one in 20 is a ClickHouse admin
    # operation under its old name. Details carry about 400 bytes, near the production average.
    sql("""
    INSERT INTO audit_log_events
      (id, user_id, author_id, event_type, section_id, project_id, details, inserted_at)
    SELECT g * 2 + 100,
           CASE WHEN g % 2 = 0 THEN g END,
           CASE WHEN g % 2 = 1 THEN g END,
           CASE WHEN g % #{@clickhouse_share} = 0 THEN 'clickhouse_admin_operation_initiated'
                ELSE (ARRAY['project_published', 'section_created', 'google_doc_imported'])[g % 3 + 1]
           END,
           CASE WHEN g % 3 = 1 THEN g END,
           CASE WHEN g % 3 <> 1 THEN g END,
           jsonb_build_object('project_title', 'Project ' || g, 'version', '1.' || g,
                              'description', repeat('Course revision notes. ', 16)),
           timestamptz '2025-12-10 00:00:00+00'
             + (timestamptz '2026-10-29 00:00:00+00' - timestamptz '2025-12-10 00:00:00+00')
               * (g::double precision / #{events})
    FROM generate_series(1, #{events}) g
    """)

    sql("SELECT setval('audit_log_events_id_seq', $1)", [events * 2 + 200])

    # Shaped as the application wrote them: always an account and a key. Mostly instructors,
    # some authors, a few other account types (kept in details for the rollback), some
    # password changes, and some rows without a resource. The application never wrote a row
    # without an account or a key, and the rollback does not restore those two shapes (see the
    # migration's moduledoc).
    sql("""
    INSERT INTO settings_changes
      (resource_id, section_id, user_id, user_type, key, new_value, old_value, inserted_at,
       updated_at)
    SELECT CASE WHEN g % 100 = 0 THEN NULL ELSE g % #{@resources} + 1 END,
           g % #{@sections} + 1,
           g % 50000 + 1,
           CASE WHEN g % 50 = 0 THEN 'admin' WHEN g % 10 = 0 THEN 'author' ELSE 'instructor' END,
           (ARRAY['max_attempts', 'late_submit', 'password', 'scoring_strategy_id', 'end_date',
                  'time_limit', 'retake_mode', 'feedback_mode'])[g % 8 + 1],
           'new ' || g, 'old ' || g, t, t
    FROM generate_series(1, #{settings}) g
    CROSS JOIN LATERAL (
      SELECT timestamptz '2024-06-20 00:00:00+00'
               + (timestamptz '2026-10-29 00:00:00+00' - timestamptz '2024-06-20 00:00:00+00')
                 * (g::double precision / #{settings}) AS t
    ) v
    """)

    # A copy outside the migrations' tables, to name the rows a rollback does not restore.
    sql("CREATE TABLE rehearsal_settings_original AS SELECT * FROM settings_changes")
    sql("VACUUM (ANALYZE)")
    :ok
  end

  # Checksums of both legacy tables. The rollback restores settings changes with
  # updated_at = inserted_at and password values as "[redacted]", so the checksum reads them
  # that way.
  defp snapshot do
    [[audit]] =
      rows("""
      SELECT md5(string_agg(concat_ws('|', id, user_id, author_id, event_type, section_id,
                                      project_id, resource_id, COALESCE(details, '{}'),
                                      inserted_at), E'\\n' ORDER BY id))
      FROM audit_log_events
      """)

    [[settings, count]] = rows(settings_checksum())
    %{audit: audit, settings: settings, settings_count: count}
  end

  defp settings_checksum do
    """
    SELECT md5(string_agg(concat_ws('|', id, resource_id, section_id, user_id, user_type, key,
                                    CASE WHEN key = 'password' THEN '[redacted]' ELSE new_value END,
                                    CASE WHEN key = 'password' THEN '[redacted]' ELSE old_value END,
                                    inserted_at), E'\\n' ORDER BY id)),
           count(*)
    FROM settings_changes
    """
  end

  # -- Steps -----------------------------------------------------------------------------------

  defp step(conn_config, direction, version) do
    [[lsn]] = rows("SELECT pg_current_wal_lsn()::text")
    reader = start_reader(conn_config)

    opts =
      case direction do
        :up -> [to: version, log: false]
        :down -> [step: 1, log: false]
      end

    {micros, [^version]} =
      :timer.tc(fn -> Ecto.Migrator.run(Oli.Repo, @path, direction, opts) end)

    send(reader, {:stop, self()})

    max_wait =
      receive do
        {:max_wait, wait} -> wait
      end

    [[wal]] =
      rows("SELECT pg_wal_lsn_diff(pg_current_wal_lsn(), $1::text::pg_lsn)::bigint", [lsn])

    %{
      direction: direction,
      version: version,
      seconds: micros / 1_000_000,
      wal: wal,
      read_wait_ms: div(max_wait, 1000)
    }
  end

  # Reads audit_log_events in a loop on its own connection and keeps the longest wait. Returns
  # once the reader is connected, so the migration starts with it already reading.
  defp start_reader(conn_config) do
    parent = self()

    reader =
      spawn_link(fn ->
        {:ok, conn} = Postgrex.start_link(conn_config)
        send(parent, {:reader_ready, self()})
        read(conn, parent, 0)
      end)

    receive do
      {:reader_ready, ^reader} -> reader
    end
  end

  defp read(conn, parent, max_wait) do
    receive do
      {:stop, from} ->
        GenServer.stop(conn)
        send(from, {:max_wait, max_wait})
    after
      10 ->
        {micros, result} =
          :timer.tc(fn ->
            Postgrex.query(conn, "SELECT id FROM audit_log_events LIMIT 1", [],
              timeout: :infinity
            )
          end)

        case result do
          {:ok, _} -> :ok
          {:error, error} -> IO.puts("reader error: #{Exception.message(error)}")
        end

        read(conn, parent, max(max_wait, micros))
    end
  end

  # -- Checks ----------------------------------------------------------------------------------

  defp verify_up(events, settings) do
    check("audit_log_events is partitioned", relkind("audit_log_events") == "p")
    check("settings_changes is dropped", not exists?("settings_changes"))

    check(
      "every legacy event and settings change is one version 1 row",
      rows("""
      SELECT count(*) FILTER (WHERE legacy_source = 'audit_log_events'),
             count(*) FILTER (WHERE legacy_source = 'settings_changes'),
             count(*) FILTER (WHERE schema_version <> 1)
      FROM audit_log_events
      """) == [[events, settings, 0]]
    )

    check(
      "every ClickHouse admin operation has the new name",
      rows("""
      SELECT count(*) FILTER (WHERE event_type = 'clickhouse_admin_operation_initiated'),
             count(*) FILTER (WHERE event_type = 'clickhouse_schema_change_requested')
      FROM audit_log_events
      """) == [[0, div(events, @clickhouse_share)]]
    )

    check(
      "no password value is stored",
      rows("""
      SELECT count(*) FROM audit_log_events
      WHERE legacy_source = 'settings_changes' AND changes ? 'password'
        AND (changes->'password' ? 'before' OR changes->'password' ? 'after')
      """) == [[0]]
    )

    check(
      "the learner checks name the new events and are validated",
      rows("""
      SELECT bool_and(convalidated),
             bool_and(pg_get_constraintdef(oid) LIKE '%learner_progress_merged%'
                      OR pg_get_constraintdef(oid) LIKE '%learner_score_overridden%')
      FROM pg_constraint
      WHERE conrelid = 'audit_log_events'::regclass
        AND conname IN ('audit_events_v2_learner_check', 'audit_events_v2_progress_restore_check')
      """) == [[true, true]]
    )
  end

  defp verify_down(original) do
    check("audit_log_events is a plain table again", relkind("audit_log_events") == "r")
    check("settings_changes is back", exists?("settings_changes"))
    restored = snapshot()

    check(
      "legacy events are identical, with the old ClickHouse name",
      restored.audit == original.audit
    )

    case {restored.settings, restored.settings_count} ==
           {original.settings, original.settings_count} do
      true -> check("settings changes are identical, passwords as [redacted]", true)
      false -> settings_differences()
    end
  end

  # Groups the history rows the rollback did not restore by what differs.
  defp settings_differences do
    rows("""
    SELECT o.user_id IS NULL AS no_account, o.user_type AS original_type,
           r.user_type AS restored_type, o.key IS NULL AS no_key,
           o.user_id IS DISTINCT FROM r.user_id AS account_differs, count(*)
    FROM rehearsal_settings_original o
    JOIN settings_changes r ON r.id = o.id
    WHERE (o.resource_id, o.section_id, o.user_id, o.user_type, o.key,
           CASE WHEN o.key = 'password' THEN '[redacted]' ELSE o.new_value END,
           CASE WHEN o.key = 'password' THEN '[redacted]' ELSE o.old_value END,
           o.inserted_at)
          IS DISTINCT FROM
          (r.resource_id, r.section_id, r.user_id, r.user_type, r.key, r.new_value,
           r.old_value, r.inserted_at)
    GROUP BY 1, 2, 3, 4, 5 ORDER BY 6 DESC
    """)
    |> Enum.each(&IO.puts("differs: #{inspect(&1)}"))

    [[missing]] =
      rows(
        "SELECT count(*) FROM rehearsal_settings_original o WHERE NOT EXISTS (SELECT 1 FROM settings_changes r WHERE r.id = o.id)"
      )

    IO.puts("missing after rollback: #{missing}")
    raise("Rehearsal check failed: settings changes are identical, passwords as [redacted]")
  end

  defp check(description, true), do: IO.puts("ok - #{description}")
  defp check(description, _), do: raise("Rehearsal check failed: #{description}")

  # -- Report ----------------------------------------------------------------------------------

  defp report(steps) do
    IO.puts("\n| Step | Migration | Duration | WAL | Longest concurrent read |")
    IO.puts("| --- | --- | --- | --- | --- |")

    for step <- steps do
      IO.puts(
        "| #{step.direction} | #{step.version} | #{Float.round(step.seconds, 2)} s | " <>
          "#{div(step.wal, 1024 * 1024)} MB | #{step.read_wait_ms} ms |"
      )
    end

    [[size]] =
      rows("""
      SELECT pg_size_pretty(sum(pg_total_relation_size(relid)))
      FROM pg_partition_tree('audit_log_events')
      """)

    IO.puts("\naudit_log_events after the last step, with indexes: #{size}")
  end

  # -- Database --------------------------------------------------------------------------------

  defp with_database(config, fun) do
    config = Keyword.put(config, :database, @database)

    case Ecto.Adapters.Postgres.storage_up(config) do
      :ok -> :ok
      other -> raise("Refusing to reuse or delete rehearsal database: #{inspect(other)}")
    end

    try do
      {:ok, _pid} = Oli.Repo.start_link(config)
      fun.()
    after
      case Process.whereis(Oli.Repo) do
        nil -> :ok
        pid -> Supervisor.stop(pid)
      end

      :ok = Ecto.Adapters.Postgres.storage_down(Keyword.put(config, :force_drop, true))
    end
  end

  defp relkind(name) do
    [[kind]] = rows("SELECT relkind::text FROM pg_class WHERE oid = to_regclass($1)", [name])
    kind
  end

  defp exists?(name), do: rows("SELECT to_regclass($1) IS NOT NULL", [name]) == [[true]]

  defp sql(statement, params \\ []),
    do: Ecto.Adapters.SQL.query!(Oli.Repo, statement, params, timeout: :infinity)

  defp rows(statement, params \\ []), do: sql(statement, params).rows

  defp format(n), do: n |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+$)/, ",")
end

case Mix.env() do
  :test -> :ok
  _ -> raise("Run with MIX_ENV=test")
end

{:ok, _} = Application.ensure_all_started(:ecto_sql)
{:ok, _} = Application.ensure_all_started(:postgrex)

# Each direction loads the migration files again; the redefinitions are expected.
Code.compiler_options(ignore_module_conflict: true)

config =
  Oli.Repo.config()
  |> Keyword.put(:pool, DBConnection.ConnectionPool)
  |> Keyword.put(:pool_size, 2)
  |> Keyword.put(:log, false)
  |> Keyword.put(:timeout, :infinity)
  |> Keyword.delete(:url)

volumes =
  "AUDIT_STACK_REHEARSAL"
  |> System.get_env("6269:440000,62690:4400000")
  |> String.split(",", trim: true)
  |> Enum.map(fn pair ->
    [events, settings] = String.split(pair, ":")
    {String.to_integer(events), String.to_integer(settings)}
  end)

AuditLogStackMigrationRehearsal.run(config, volumes)
