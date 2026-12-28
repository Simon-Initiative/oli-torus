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
#
# A second phase then measures the page as the Audit Log LiveView loads it, on the same
# database. It adds varied events first: a tenth of the volume copied from the catalog's
# examples (`Oli.Auditing.EventExamples`, one per event, with snapshots, changes, and
# references) over the last 90 days, pointing at the generated accounts, projects, sections,
# and section resources, plus one operation of 50,000 events in the last hour. Each case then
# runs what the LiveView runs, in its order: a new search resolves its names, the rows load
# with their display records and render to HTML while the capped count runs alongside, and the
# operation sizes of the rows are counted last. It reports, from the start, when the rows,
# the total, and the operations would show. The browser and the socket are not measured.
defmodule AuditLogBrowseBenchmark do
  require Phoenix.LiveViewTest

  alias Oli.Auditing
  alias Oli.Auditing.{BrowseOptions, EventExamples, LogEvent}
  alias Oli.Auditing.Browse.Display
  alias Oli.Repo.Paging
  alias OliWeb.Admin.AuditLog.TableModel
  alias OliWeb.Common.StripedPagedTable

  # Function components render through the endpoint started at the end of this file.
  @endpoint OliWeb.Endpoint
  @big_operation "5a0c3c1e-7d2b-4f3a-9c41-0b6e2d8f1a77"
  @big_operation_events 50_000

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

        live_phase(rows)
      end)
    end
  end

  # -- LiveView phase ------------------------------------------------------------------------

  defp live_phase(rows) do
    {seconds, :ok} = :timer.tc(fn -> add_varied_events(rows) end, :second)

    IO.puts(
      "\n### LiveView page, #{format(rows)} rows plus varied events (added in #{seconds} s)\n"
    )

    IO.puts("| Case | Rows shown | Total shown | Operations shown | Page HTML |")
    IO.puts("| --- | --- | --- | --- | --- |")

    for {label, options, paging, reuse?} <- live_cases() do
      identities =
        case reuse? do
          true -> Auditing.search_identities(options.text_search)
          false -> :resolve
        end

      load_page(options, paging, identities)

      samples = for _ <- 1..@runs, do: load_page(options, paging, identities)

      median = fn key ->
        samples |> Enum.map(&Map.fetch!(&1, key)) |> Enum.sort() |> Enum.at(div(@runs, 2))
      end

      IO.puts(
        "| #{label} | #{median.(:rows)} ms | #{median.(:total)} ms | #{median.(:operations)} ms | #{median.(:kib)} KiB |"
      )
    end
  end

  defp live_cases do
    page = %Paging{offset: 0, limit: 20}
    second_page = %Paging{offset: 20, limit: 20}
    last_page = %Paging{offset: 9_980, limit: 20}

    [
      {"All history, first page (the 50,000-event operation)", %BrowseOptions{}, page, false},
      {"The 50,000-event operation", %BrowseOptions{operation_id: @big_operation}, page, false},
      {"Family: student exceptions", %BrowseOptions{families: [:student_exceptions]}, page,
       false},
      {"The largest section", %BrowseOptions{section_id: 1}, page, false},
      {"One affected learner", %BrowseOptions{affected: {:user, 4242}}, page, false},
      {"New search: jane", %BrowseOptions{text_search: "jane"}, page, false},
      {"Same search, next page (names reused)", %BrowseOptions{text_search: "jane"}, second_page,
       true},
      {"New search: chemistry", %BrowseOptions{text_search: "chemistry"}, page, false},
      {"New search: email (user4242@school42.edu)",
       %BrowseOptions{text_search: "user4242@school42.edu"}, page, false},
      {"New search: no match", %BrowseOptions{text_search: "zzqxw"}, page, false},
      {"Search jane, last page under the cap (names reused)", %BrowseOptions{text_search: "jane"},
       last_page, true}
    ]
  end

  # What `OliWeb.Admin.AuditLogLive` runs for one URL, in its order, timed from the start.
  defp load_page(options, paging, identities) do
    started = System.monotonic_time()

    since = fn ->
      System.convert_time_unit(System.monotonic_time() - started, :native, :microsecond) / 1000
    end

    identities =
      case identities do
        :resolve -> Auditing.search_identities(options.text_search)
        resolved -> resolved
      end

    count_task =
      Task.async(fn ->
        Auditing.count_events(options, 10_000, identities)
        since.()
      end)

    events = Auditing.browse_events(options, paging, identities)
    display = Display.load(events)
    {:ok, model} = TableModel.new(events, display, options.direction, options.text_search)
    html = render_table(model, paging)
    rows_ms = since.()

    operation_ids = for %{operation_id: id} when is_binary(id) <- events, do: id
    sizes = Auditing.operation_sizes(operation_ids)
    render_table(TableModel.with_operation_sizes(model, sizes), paging)
    operations_ms = since.()

    %{
      rows: Float.round(rows_ms, 1),
      total: Float.round(Task.await(count_task, :infinity), 1),
      operations: Float.round(operations_ms, 1),
      kib: div(byte_size(html), 1024)
    }
  end

  # The examples hold enums as stored strings; `insert_all/3` takes the schema's atoms.
  defp enum_atom(field, value) when is_binary(value) do
    case LogEvent.__schema__(:type, field) do
      {:parameterized, {Ecto.Enum, _params}} -> String.to_existing_atom(value)
      _type -> value
    end
  end

  defp enum_atom(_field, value), do: value

  defp render_table(model, paging) do
    Phoenix.LiveViewTest.render_component(&StripedPagedTable.render/1,
      total_count: 10_000,
      limit: paging.limit,
      offset: paging.offset,
      table_model: model,
      show_paging_label: false,
      sort_button: true
    )
  end

  @copied_columns ~w(occurred_at schema_version event_type outcome actor_type actor_key
    actor_snapshot entity_type entity_id entity_snapshot refs changes details source
    parent_operation_id event_key legacy_source legacy_id search_text)

  # Copies the catalog's examples over the last 90 days, with their IDs pointing at the
  # generated records, and adds one large operation in the last hour.
  defp add_varied_events(rows) do
    for table <- ["projects", "sections"],
        do: sql("ALTER TABLE #{table} ADD COLUMN status varchar(255) NOT NULL DEFAULT 'active'")

    # One section resource per generated section, plus every resource of the largest one.
    sql("""
    CREATE TABLE section_resources AS
    SELECT s AS section_id, (s - 1) % 5000 + 1 AS resource_id, 'Page ' || ((s - 1) % 5000 + 1) AS title
    FROM generate_series(2, 10000) s
    UNION ALL
    SELECT 1, r, 'Page ' || r FROM generate_series(1, 5000) r
    """)

    sql("ALTER TABLE section_resources ADD COLUMN id bigserial PRIMARY KEY")
    sql("CREATE INDEX ON section_resources (section_id, resource_id)")

    now = DateTime.utc_now()

    templates =
      Enum.map(EventExamples.names(), fn name ->
        name
        |> EventExamples.example()
        |> Map.new(fn {field, value} -> {field, enum_atom(field, value)} end)
        |> Map.merge(%{inserted_at: now, occurred_at: now})
      end)

    {_n, inserted} = Oli.Repo.insert_all(LogEvent, templates, returning: [:id])

    sql(
      "CREATE TABLE audit_templates AS SELECT row_number() OVER (ORDER BY id) - 1 AS idx, * FROM audit_log_events WHERE id = ANY($1)",
      [Enum.map(inserted, & &1.id)]
    )

    copied = Enum.join(@copied_columns, ", ")
    from_template = Enum.map_join(@copied_columns, ", ", &"t.#{&1}")

    sql(
      """
      INSERT INTO audit_log_events
        (inserted_at, user_id, author_id, affected_user_id, affected_author_id, project_id,
         section_id, resource_id, institution_id, operation_id, #{copied})
      SELECT now() - interval '90 days' * (g::double precision / $1::bigint),
             CASE WHEN t.user_id IS NULL THEN NULL ELSE g % #{@users} + 1 END,
             CASE WHEN t.author_id IS NULL THEN NULL ELSE g % 2000 + 1 END,
             CASE WHEN t.affected_user_id IS NULL THEN NULL ELSE (g * 7) % #{@users} + 1 END,
             CASE WHEN t.affected_author_id IS NULL THEN NULL ELSE (g * 3) % 2000 + 1 END,
             CASE WHEN t.project_id IS NULL THEN NULL ELSE g % 3000 + 1 END,
             CASE WHEN t.section_id IS NULL THEN NULL ELSE v.section END,
             CASE WHEN t.resource_id IS NULL THEN NULL ELSE (v.section - 1) % 5000 + 1 END,
             t.institution_id, gen_random_uuid(), #{from_template}
      FROM generate_series(1::bigint, $1::bigint) g
      CROSS JOIN LATERAL (
        SELECT CASE WHEN g % 5 = 0 THEN 1 ELSE g % 10000 + 1 END AS section
      ) v
      JOIN audit_templates t ON t.idx = g % $2
      """,
      [div(rows, 10), length(templates)]
    )

    sql(
      """
      INSERT INTO audit_log_events
        (inserted_at, user_id, author_id, affected_user_id, affected_author_id, project_id,
         section_id, resource_id, institution_id, operation_id, #{copied})
      SELECT now() - interval '1 hour' * (g::double precision / $1::bigint),
             t.user_id, t.author_id, (g * 7) % #{@users} + 1, t.affected_author_id, 1, 1,
             (g % 5000) + 1, t.institution_id, $2::uuid, #{from_template}
      FROM generate_series(1::bigint, $1::bigint) g
      JOIN audit_templates t ON t.event_type = 'student_exception_updated'
      """,
      [@big_operation_events, Ecto.UUID.dump!(@big_operation)]
    )

    sql("VACUUM (ANALYZE)")
    :ok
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

# The rendered links build their paths through the endpoint, which runs without a server.
{:ok, _} = Application.ensure_all_started(:phoenix)
{:ok, _} = OliWeb.Endpoint.start_link()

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
