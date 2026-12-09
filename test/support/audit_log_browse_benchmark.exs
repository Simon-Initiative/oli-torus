# Benchmarks the Audit Log list, search, and count (`Oli.Auditing.browse_events/2` and
# `count_events/2`) end to end on a newly created disposable database, at growth-scenario
# volumes over five years. Each case runs the real code: identity resolution, the text probe,
# the rows query, and the capped count, with `Oli.Repo` pointed at the disposable database.
# The database is dropped (forcing out leftover connections) after each volume, and the run
# stops when the database volume has less free space than required.
#
#   MIX_ENV=test mix run --no-start test/support/audit_log_browse_benchmark.exs
#
# AUDIT_BENCHMARK_ROWS lists the volumes (default "1000000,10000000"). The data follows the
# partition benchmark's event mix (`test/support/audit_log_partition_benchmark.exs`), with a
# fifth of the section events in one section, and lookup tables sized for identity search:
# 200,000 users, 2,000 authors, 3,000 projects, and 10,000 sections, with the indexes the
# search uses. Run it with the machine otherwise idle; results are recorded in
# `docs/exec-plans/current/features/audit-log-expansion/evidence/pr-07-audit-log-queries.md`.
defmodule AuditLogBrowseBenchmark do
  alias Oli.Auditing
  alias Oli.Auditing.BrowseOptions
  alias Oli.Repo.Paging

  @database "oli_audit_log_browse_benchmark"
  @version 20_261_030_155_349
  @migration Oli.Repo.Migrations.MigrateAuditLogEventsToPartitioned
  @users 200_000
  @runs 5
  @min_free_gib 15
  @rows_budget_ms %{1_000_000 => 100, 10_000_000 => 300}
  @count_budget_ms 500

  @doc false
  def run(config, volumes) do
    Process.flag(:trap_exit, true)

    for rows <- volumes do
      with_database(config, rows, fn ->
        {seconds, :ok} = :timer.tc(fn -> setup(rows) end, :second)
        IO.puts("\n## #{format(rows)} rows (loaded in #{seconds} s)\n")
        IO.puts("| Case | Rows query median (min-max) | Count median | Count |")
        IO.puts("| --- | --- | --- | --- |")

        for {label, options, paging} <- cases() do
          rows_ms = time(fn -> Auditing.browse_events(options, paging) end)
          {count_ms, count} = time_count(options)

          flag =
            case {rows_ms.median > @rows_budget_ms[rows], count_ms > @count_budget_ms} do
              {false, false} -> ""
              _ -> " **over budget**"
            end

          IO.puts(
            "| #{label} | #{rows_ms.median} ms (#{rows_ms.min}-#{rows_ms.max}) | #{count_ms} ms | #{inspect(count)}#{flag} |"
          )
        end
      end)
    end
  end

  defp cases do
    page = %Paging{offset: 0, limit: 20}
    last_page = %Paging{offset: 9_980, limit: 20}
    today = Date.utc_today()

    [
      {"All history, first page", %BrowseOptions{}, page},
      {"All history, last page under the cap", %BrowseOptions{}, last_page},
      {"Oldest first", %BrowseOptions{direction: :asc}, page},
      {"Last 30 days", %BrowseOptions{date_from: Date.add(today, -30)}, page},
      {"One day two years ago",
       %BrowseOptions{date_from: Date.add(today, -730), date_to: Date.add(today, -730)}, page},
      {"Family with 40% of events (student exceptions)",
       %BrowseOptions{families: [:student_exceptions]}, page},
      {"Family with 10% of events (learner intervention)",
       %BrowseOptions{families: [:learner_intervention]}, page},
      {"Family with no events (payments)", %BrowseOptions{families: [:payments]}, page},
      {"One event type", %BrowseOptions{event_type: :project_published}, page},
      {"System actors", %BrowseOptions{actor_type: :system}, page},
      {"The largest section", %BrowseOptions{section_id: 1}, page},
      {"A small section", %BrowseOptions{section_id: 4242}, page},
      {"One instructor", %BrowseOptions{actor: {:user, 4242}}, page},
      {"One affected learner", %BrowseOptions{affected: {:user, 4242}}, page},
      {"Largest section, last 30 days",
       %BrowseOptions{section_id: 1, date_from: Date.add(today, -30)}, page},
      {"Search: broad section title (chemistry)", %BrowseOptions{text_search: "chemistry"}, page},
      {"Search: person (jane lastname4242)", %BrowseOptions{text_search: "jane lastname4242"},
       page},
      {"Search: email (user4242@school42.edu)",
       %BrowseOptions{text_search: "user4242@school42.edu"}, page},
      {"Search: dense text (jane)", %BrowseOptions{text_search: "jane"}, page},
      {"Search: no match", %BrowseOptions{text_search: "zzqxw"}, page},
      {"Search: section slug (sections-4242)", %BrowseOptions{text_search: "sections-4242"},
       page},
      {"Search with a family (jane, account)",
       %BrowseOptions{text_search: "jane", families: [:account]}, page},
      {"Search: chemistry, last page under the cap", %BrowseOptions{text_search: "chemistry"},
       last_page},
      {"Search: jane, last page under the cap", %BrowseOptions{text_search: "jane"}, last_page}
    ]
  end

  defp time(fun) do
    fun.()

    samples =
      for _ <- 1..@runs do
        {microseconds, _result} = :timer.tc(fun)
        microseconds / 1000
      end
      |> Enum.sort()

    %{
      median: Float.round(Enum.at(samples, div(@runs, 2)), 1),
      min: Float.round(hd(samples), 1),
      max: Float.round(List.last(samples), 1)
    }
  end

  defp time_count(options) do
    count = Auditing.count_events(options, 10_000)
    {time(fn -> Auditing.count_events(options, 10_000) end).median, count}
  end

  defp with_database(config, rows, fun) do
    refuse_without_space!(rows)
    config = Keyword.put(config, :database, @database)

    case Ecto.Adapters.Postgres.storage_up(config) do
      :ok -> :ok
      other -> raise("Refusing to reuse or delete benchmark database: #{inspect(other)}")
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

  # About 1.5 GiB per million rows with indexes, plus room for the load.
  defp refuse_without_space!(rows) do
    {output, 0} = System.cmd("df", ["-k", System.tmp_dir!()])
    [_header, line | _] = String.split(output, "\n")
    free_gib = line |> String.split() |> Enum.at(3) |> String.to_integer() |> div(1024 * 1024)
    needed = max(@min_free_gib, div(rows, 1_000_000) * 2)

    case free_gib >= needed do
      true -> :ok
      false -> raise("Need #{needed} GiB free for #{rows} rows, have #{free_gib} GiB")
    end
  end

  defp setup(rows) do
    start = DateTime.utc_now() |> DateTime.shift(year: -5) |> DateTime.truncate(:second)

    # The partition migration converts an existing table; give it the legacy shape to convert.
    sql("""
    CREATE TABLE audit_log_events (
      id bigserial PRIMARY KEY, user_id integer, author_id integer,
      event_type varchar(255) NOT NULL, section_id integer, project_id integer,
      resource_id integer, details jsonb DEFAULT '{}'::jsonb, inserted_at timestamptz NOT NULL)
    """)

    sql("CREATE TABLE settings_changes (id bigserial PRIMARY KEY, inserted_at timestamptz)")
    sql("INSERT INTO settings_changes (inserted_at) VALUES ($1)", [start])
    :ok = Ecto.Migrator.up(Oli.Repo, @version, @migration, log: false)

    sql("""
    CREATE TABLE users AS
    SELECT g AS id,
           (ARRAY['Jane','John','Maria','Wei','Ana','Omar','Lucia','Ivan','Sara','Tom'])[g % 10 + 1]
             || ' ' || 'Lastname' || (g / 10) AS name,
           'user' || g || '@school' || (g % 50) || '.edu' AS email
    FROM generate_series(1, #{@users}) g
    """)

    sql("ALTER TABLE users ADD PRIMARY KEY (id)")
    sql("CREATE INDEX users_name_trgm_idx ON users USING gin (to_tsvector('english', name))")

    sql("""
    CREATE TABLE authors AS
    SELECT g AS id, 'Author ' || g AS name, 'author' || g || '@example.edu' AS email
    FROM generate_series(1, 2000) g
    """)

    sql("ALTER TABLE authors ADD PRIMARY KEY (id)")
    sql("CREATE UNIQUE INDEX authors_email_index ON authors (email)")

    for {table, count} <- [{"projects", 3000}, {"sections", 10_000}] do
      sql("""
      CREATE TABLE #{table} AS
      SELECT g AS id, '#{table}-' || g AS slug,
             (ARRAY['Chemistry','Biology','Physics','Algebra','History','Statistics','Economics',
                    'Psychology','Spanish','Calculus'])[(g / 10) % 10 + 1] || ' ' || g AS title
      FROM generate_series(1, #{count}) g
      """)

      sql("ALTER TABLE #{table} ADD PRIMARY KEY (id)")
      sql("CREATE UNIQUE INDEX index_slug_#{table} ON #{table} (slug)")

      sql(
        "CREATE INDEX #{table}_title_trgm_idx ON #{table} USING gin (to_tsvector('english', title))"
      )
    end

    sql(
      """
      INSERT INTO audit_log_events
        (inserted_at, occurred_at, schema_version, event_type, outcome, actor_type, actor_key,
         user_id, author_id, entity_type, entity_id, affected_user_id, project_id, section_id,
         resource_id, changes, source, operation_id, event_key, search_text)
      SELECT ts, ts, 2, kind.event_type, 'succeeded', kind.actor_type, kind.actor_key,
             kind.user_id, kind.author_id, kind.entity_type, kind.entity_id,
             kind.affected_user_id, kind.project_id, kind.section_id, kind.resource_id,
             '{}'::jsonb, 'ui', gen_random_uuid(), kind.event_key, kind.search_text
      FROM generate_series(1::bigint, $1::bigint) g
      CROSS JOIN LATERAL (
        SELECT $2::timestamptz + (now() - $2::timestamptz) * (g::double precision / $1::bigint) AS ts,
               CASE WHEN g % 5 = 0 THEN 1 ELSE g % 10000 + 1 END AS section,
               g % 5000 + 1 AS resource, (g * 7) % #{@users} + 1 AS learner,
               g % #{@users} + 1 AS instructor, g % 2000 + 1 AS author, g % 3000 + 1 AS project
      ) v
      CROSS JOIN LATERAL (
        SELECT * FROM (VALUES
          (0, 'student_exception_updated', 'user', NULL, v.instructor, NULL, 'student_exception',
           'x', v.learner, NULL, v.section, v.resource, 'k',
           'Jane Lastname' || v.instructor || ' user' || v.instructor || '@school.edu Quiz ' || v.resource),
          (1, 'manual_scoring_applied', 'user', NULL, v.instructor, NULL, 'part_attempt',
           'x', v.learner, NULL, v.section, v.resource, 'k', 'Part ' || v.resource),
          (2, 'section_created', 'author', NULL, NULL, v.author, 'section', v.section::text,
           NULL, v.project, v.section, NULL, 'k', 'Author ' || v.author),
          (3, 'project_published', 'author', NULL, NULL, v.author, 'project', v.project::text,
           NULL, v.project, NULL, NULL, 'k', 'Author ' || v.author),
          (4, 'account_created', 'system', 'provider_provisioning', NULL, NULL, 'user',
           v.learner::text, v.learner, NULL, NULL, NULL, 'k', 'Student ' || v.learner)
        ) AS k(idx, event_type, actor_type, actor_key, user_id, author_id, entity_type, entity_id,
               affected_user_id, project_id, section_id, resource_id, event_key, search_text)
        WHERE k.idx = (ARRAY[0, 0, 0, 0, 1, 2, 2, 3, 3, 4])[g % 10 + 1]
      ) kind
      """,
      [rows, start]
    )

    sql("VACUUM (ANALYZE)")
    :ok
  end

  defp sql(statement, params \\ []),
    do: Ecto.Adapters.SQL.query!(Oli.Repo, statement, params, timeout: :infinity)

  defp format(n), do: n |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+$)/, ",")
end

case Mix.env() do
  :test -> :ok
  _ -> raise("Run with MIX_ENV=test")
end

{:ok, _} = Application.ensure_all_started(:ecto_sql)
{:ok, _} = Application.ensure_all_started(:postgrex)

Code.require_file(
  "priv/repo/migrations/20261030155349_migrate_audit_log_events_to_partitioned.exs"
)

config =
  Oli.Repo.config()
  |> Keyword.put(:pool, DBConnection.ConnectionPool)
  |> Keyword.put(:pool_size, 2)
  |> Keyword.put(:log, false)
  |> Keyword.delete(:url)

volumes =
  "AUDIT_BENCHMARK_ROWS"
  |> System.get_env("1000000,10000000")
  |> String.split(",", trim: true)
  |> Enum.map(&String.to_integer/1)

AuditLogBrowseBenchmark.run(config, volumes)
