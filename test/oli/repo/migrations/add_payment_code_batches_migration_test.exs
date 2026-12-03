defmodule Oli.Repo.Migrations.AddPaymentCodeBatchesTest.Repo do
  use Ecto.Repo, otp_app: :oli, adapter: Ecto.Adapters.Postgres
end

defmodule Oli.Repo.Migrations.AddPaymentCodeBatchesTest do
  use ExUnit.Case, async: false

  alias Oli.Repo.Migrations.AddPaymentCodeBatchesTest.Repo, as: MigrationRepo
  alias Oli.Repo.Migrations.AddPaymentCodeBatches, as: Migration

  @version 20_261_201_193_540

  @mappings_env "PAYMENT_CODE_TEMPLATE_MAPPINGS"

  @original_payment_columns ~w(id code type generation_date application_date amount section_id
    enrollment_id inserted_at updated_at provider_type provider_id provider_payload pending_user_id
    pending_section_id bypassed_by_user_id invalidated_by_user_id)

  setup do
    unless Code.ensure_loaded?(Migration) do
      Code.require_file("priv/repo/migrations/20261201193540_add_payment_code_batches.exs")
    end

    config =
      Oli.Repo.config()
      |> Keyword.put(:pool, DBConnection.ConnectionPool)
      |> Keyword.put(:pool_size, 2)

    System.delete_env(@mappings_env)
    on_exit(fn -> System.delete_env(@mappings_env) end)

    start_supervised!({MigrationRepo, config})
    schema = "payment_code_batches_migration_#{System.unique_integer([:positive])}"
    MigrationRepo.query!("CREATE SCHEMA #{schema}")

    on_exit(fn ->
      ExUnit.CaptureLog.capture_log(fn ->
        Ecto.Adapters.SQL.Sandbox.unboxed_run(Oli.Repo, fn ->
          Oli.Repo.query!("DROP SCHEMA #{schema} CASCADE", [], log: false)
        end)
      end)
    end)

    MigrationRepo.query!("""
    CREATE TABLE #{schema}.sections (
      id bigserial PRIMARY KEY,
      type varchar NOT NULL DEFAULT 'enrollable',
      status varchar DEFAULT 'active',
      blueprint_id bigint,
      amount jsonb
    )
    """)

    MigrationRepo.query!("CREATE TABLE #{schema}.authors (id bigserial PRIMARY KEY)")

    MigrationRepo.query!("""
    CREATE TABLE #{schema}.payments (
      id bigserial PRIMARY KEY,
      code bigint,
      type varchar(255) NOT NULL DEFAULT 'direct',
      generation_date timestamp(0),
      application_date timestamp(0),
      amount jsonb,
      section_id bigint REFERENCES #{schema}.sections(id) ON DELETE CASCADE,
      enrollment_id bigint,
      inserted_at timestamptz NOT NULL,
      updated_at timestamptz NOT NULL,
      provider_type varchar(255) DEFAULT 'stripe',
      provider_id varchar(255),
      provider_payload jsonb DEFAULT '{}'::jsonb,
      pending_user_id integer,
      pending_section_id integer,
      bypassed_by_user_id integer,
      invalidated_by_user_id integer
    )
    """)

    MigrationRepo.query!("CREATE UNIQUE INDEX index_payments_code ON #{schema}.payments (code)")

    %{schema: schema}
  end

  describe "backfill" do
    test "puts every historical code in one Legacy Codes batch per template and leaves other payments untouched",
         %{schema: schema} do
      active = insert_section(schema, type: "blueprint")
      archived = insert_section(schema, type: "blueprint", status: "archived")
      without_codes = insert_section(schema, type: "blueprint")
      course = insert_section(schema, blueprint_id: active)

      unused = insert_payment(schema, section_id: active, code: 100_000_001)

      redeemed =
        insert_payment(schema,
          section_id: active,
          code: 100_000_002,
          application_date: ~N[2026-09-01 10:00:00],
          enrollment_id: 77
        )

      invalidated =
        insert_payment(schema,
          section_id: active,
          code: 100_000_003,
          type: "invalidated",
          invalidated_by_user_id: 5
        )

      on_archived = insert_payment(schema, section_id: archived, code: 100_000_004)
      direct = insert_payment(schema, section_id: course, type: "direct", enrollment_id: 78)
      bypass = insert_payment(schema, section_id: course, type: "bypass", enrollment_id: 79)

      before = payments_snapshot(schema)

      assert :ok = migrate(schema, :up)

      assert [
               [^active, "Legacy Codes", "legacy", nil, nil, nil],
               [^archived, "Legacy Codes", "legacy", nil, nil, nil]
             ] =
               query!(
                 schema,
                 "SELECT section_id, name, source, created_by_author_id, created_at, request_id FROM :s.payment_code_batches ORDER BY section_id"
               )

      refute without_codes in batch_owners(schema)

      assert %{
               ^unused => ^active,
               ^redeemed => ^active,
               ^invalidated => ^active,
               ^on_archived => ^archived,
               ^direct => nil,
               ^bypass => nil
             } = batch_owner_by_payment(schema)

      assert [[6, 6]] =
               query!(
                 schema,
                 "SELECT count(*), count(*) FILTER (WHERE code_enabled) FROM :s.payments"
               )

      assert payments_snapshot(schema) == before
    end

    test "a course-section code mapped in the environment joins its mapped template's batch, never its course's blueprint",
         %{schema: schema} do
      decoy = insert_section(schema, type: "blueprint")
      template_a = insert_section(schema, type: "blueprint")
      course_a = insert_section(schema, blueprint_id: decoy)
      template_b = insert_section(schema, type: "blueprint")
      course_b = insert_section(schema, blueprint_id: template_b)
      template_c = insert_section(schema, type: "blueprint")
      busy_decoy = insert_section(schema, type: "blueprint")
      course_c = insert_section(schema, blueprint_id: busy_decoy)
      course_d = insert_section(schema, blueprint_id: busy_decoy)

      own_a = insert_payment(schema, section_id: template_a, code: 200_000_001)
      own_c = insert_payment(schema, section_id: template_c, code: 200_000_002)
      own_busy = insert_payment(schema, section_id: busy_decoy, code: 200_000_003)

      mappings = [
        {801, course_a, ~N[2023-11-29 21:44:10], template_a},
        {802, course_b, ~N[2026-09-02 21:10:14], template_b},
        {803, course_c, ~N[2025-01-24 15:29:18], template_c},
        {804, course_c, ~N[2025-01-24 15:29:18], template_c},
        {805, course_d, ~N[2025-01-24 15:29:39], template_c},
        {806, course_c, ~N[2025-01-24 15:29:39], template_c}
      ]

      for {id, section_id, generation_date, _template} <- mappings do
        insert_payment(schema,
          id: id,
          section_id: section_id,
          generation_date: generation_date,
          code: 300_000_000 + id,
          application_date: ~N[2026-09-25 22:37:55],
          enrollment_id: id
        )
      end

      put_mappings(mappings)
      before = payments_snapshot(schema)

      assert :ok = migrate(schema, :up)

      owners = batch_owner_by_payment(schema)

      for {id, _section_id, _generation_date, template} <- mappings do
        assert {id, owners[id]} == {id, template}
      end

      assert %{^own_a => ^template_a, ^own_c => ^template_c, ^own_busy => ^busy_decoy} = owners
      refute decoy in batch_owners(schema)

      assert Enum.sort([template_a, template_b, template_c, busy_decoy]) == batch_owners(schema)
      assert payments_snapshot(schema) == before
    end

    test "a code on a template keeps its template when a mapping names its id, and rows for payments without a code are ignored",
         %{schema: schema} do
      template = insert_section(schema, type: "blueprint")
      other_template = insert_section(schema, type: "blueprint")
      course = insert_section(schema, blueprint_id: template)

      on_template =
        insert_payment(schema,
          id: 801,
          section_id: template,
          code: 400_000_001,
          generation_date: ~N[2023-11-29 21:44:10]
        )

      without_code =
        insert_payment(schema,
          id: 802,
          section_id: course,
          type: "direct",
          generation_date: ~N[2026-09-02 21:10:14]
        )

      put_mappings([
        {801, template, ~N[2023-11-29 21:44:10], other_template},
        {802, course, ~N[2026-09-02 21:10:14], other_template}
      ])

      assert :ok = migrate(schema, :up)

      assert %{^on_template => ^template, ^without_code => nil} = batch_owner_by_payment(schema)
      assert [template] == batch_owners(schema)
    end

    test "rows written for another database, naming sections and templates absent here, are ignored and the migration applies",
         %{schema: schema} do
      template = insert_section(schema, type: "blueprint")
      course = insert_section(schema, blueprint_id: template)

      on_template =
        insert_payment(schema,
          id: 801,
          section_id: template,
          code: 400_000_002,
          generation_date: ~N[2023-11-29 21:44:10]
        )

      without_code =
        insert_payment(schema,
          id: 802,
          section_id: course,
          type: "direct",
          generation_date: ~N[2026-09-02 21:10:14]
        )

      put_mappings([
        {801, 990_001, ~N[2023-11-29 21:44:10], 990_002},
        {802, 990_003, ~N[2026-09-02 21:10:14], 990_004},
        {803, 990_005, ~N[2025-01-24 15:29:18], 990_006}
      ])

      assert :ok = migrate(schema, :up)

      assert %{^on_template => ^template, ^without_code => nil} = batch_owner_by_payment(schema)
      assert [template] == batch_owners(schema)
    end
  end

  describe "fail closed" do
    test "a course-section code with no mapping aborts the migration naming it, even when a template has codes from the same second",
         %{schema: schema} do
      template = insert_section(schema, type: "blueprint")
      course = insert_section(schema, blueprint_id: template)
      second = ~N[2025-01-24 15:29:18]

      insert_payment(schema,
        section_id: template,
        code: 500_000_001,
        generation_date: second
      )

      insert_payment(schema,
        id: 501,
        section_id: course,
        code: 500_000_002,
        generation_date: second
      )

      for value <- [nil, "", "  ", "[]"] do
        case value do
          nil -> System.delete_env(@mappings_env)
          value -> System.put_env(@mappings_env, value)
        end

        assert_aborts_naming(schema, [501])
      end
    end

    test "a mapping whose payment id differs from the code's does not resolve it",
         %{schema: schema} do
      template = insert_section(schema, type: "blueprint")
      course = insert_section(schema)

      insert_payment(schema,
        id: 801,
        section_id: course,
        code: 700_000_004,
        generation_date: ~N[2023-11-29 21:44:10]
      )

      put_mappings([{802, course, ~N[2023-11-29 21:44:10], template}])

      assert_aborts_naming(schema, [801])
    end

    test "a mapping whose generation date differs from its payment's does not resolve it",
         %{schema: schema} do
      template = insert_section(schema, type: "blueprint")
      course = insert_section(schema)

      insert_payment(schema,
        id: 801,
        section_id: course,
        code: 700_000_001,
        generation_date: ~N[2023-11-29 21:44:11]
      )

      put_mappings([{801, course, ~N[2023-11-29 21:44:10], template}])

      assert_aborts_naming(schema, [801])
    end

    test "a mapping whose section differs from its payment's does not resolve it",
         %{schema: schema} do
      template = insert_section(schema, type: "blueprint")
      course = insert_section(schema)
      other_course = insert_section(schema)

      insert_payment(schema,
        id: 801,
        section_id: course,
        code: 700_000_002,
        generation_date: ~N[2023-11-29 21:44:10]
      )

      put_mappings([{801, other_course, ~N[2023-11-29 21:44:10], template}])

      assert_aborts_naming(schema, [801])
    end

    test "a mapping whose target is not a template does not resolve its payment",
         %{schema: schema} do
      not_a_template = insert_section(schema)
      course = insert_section(schema)

      insert_payment(schema,
        id: 801,
        section_id: course,
        code: 700_000_003,
        generation_date: ~N[2023-11-29 21:44:10]
      )

      put_mappings([{801, course, ~N[2023-11-29 21:44:10], not_a_template}])

      assert_aborts_naming(schema, [801])
    end

    test "a malformed mapping variable aborts the migration before any change, naming the problem",
         %{schema: schema} do
      template = insert_section(schema, type: "blueprint")
      insert_payment(schema, section_id: template, code: 800_000_001)
      before = payments_snapshot(schema)

      row = %{
        "payment_id" => 801,
        "section_id" => 5,
        "generation_date" => "2025-01-24 15:29:18",
        "template_id" => 6
      }

      for {value, reason} <- [
            {"not json", "is not valid JSON"},
            {Jason.encode!(row), "must be a JSON array"},
            {Jason.encode!([Map.delete(row, "template_id")]), "row 1"},
            {Jason.encode!([Map.put(row, "note", "x")]), "row 1"},
            {~s([{"payment_id":801,"section_id":5,"generation_date":"2025-01-24 15:29:18","template_id":6,"template_id":7}]),
             "row 1"},
            {Jason.encode!([%{row | "payment_id" => "801"}]), "row 1"},
            {Jason.encode!([%{row | "section_id" => 0}]), "row 1"},
            {Jason.encode!([%{row | "generation_date" => "2025-13-24 15:29:18"}]), "row 1"},
            {Jason.encode!([%{row | "generation_date" => "2025-01-24T15:29:18Z"}]), "row 1"},
            {Jason.encode!([row, %{row | "payment_id" => 802, "template_id" => nil}]), "row 2"},
            {Jason.encode!([row, %{row | "template_id" => 7}]), "maps payment 801 more than once"}
          ] do
        System.put_env(@mappings_env, value)

        error = assert_raise ArgumentError, fn -> migrate(schema, :up) end
        message = Exception.message(error)

        assert {value, message =~ @mappings_env, message =~ reason} == {value, true, true}
        assert [[nil]] = query!(schema, "SELECT to_regclass(':s.payment_code_batches')")
        assert [] = query!(schema, "SELECT version FROM :s.schema_migrations")
        assert payments_snapshot(schema) == before
      end
    end
  end

  describe "after the migration" do
    test "the schema enforces batch membership, deletion rules and column constraints",
         %{schema: schema} do
      template = insert_section(schema, type: "blueprint")
      other_template = insert_section(schema, type: "blueprint")
      course = insert_section(schema, blueprint_id: template)
      [[author]] = query!(schema, "INSERT INTO :s.authors DEFAULT VALUES RETURNING id")
      insert_payment(schema, section_id: template, code: 800_000_001)

      assert :ok = migrate(schema, :up)

      [[legacy]] = query!(schema, "SELECT id FROM :s.payment_code_batches")

      # a code needs a batch; a payment without code does not
      assert {:error,
              %Postgrex.Error{
                postgres: %{code: :check_violation, constraint: "payments_code_requires_batch"}
              }} = insert_payment_result(schema, section_id: template, code: 800_000_002)

      assert {:ok, _} = insert_payment_result(schema, section_id: course, type: "direct")

      assert {:ok, _} =
               insert_payment_result(schema,
                 section_id: template,
                 code: 800_000_003,
                 payment_code_batch_id: legacy
               )

      # code_enabled defaults to true and is never NULL
      assert [[true]] =
               query!(schema, "SELECT code_enabled FROM :s.payments WHERE code = 800000003")

      assert {:error, %Postgrex.Error{postgres: %{code: :not_null_violation}}} =
               insert_payment_result(schema,
                 section_id: template,
                 code: 800_000_004,
                 payment_code_batch_id: legacy,
                 code_enabled: nil
               )

      # a batch with payments cannot be deleted; PostgreSQL 18 reports restrict_violation, 17
      # foreign_key_violation
      assert {:error,
              %Postgrex.Error{
                postgres: %{code: code, constraint: "payments_payment_code_batch_id_fkey"}
              }} = query(schema, "DELETE FROM :s.payment_code_batches WHERE id = $1", [legacy])

      assert code in [:foreign_key_violation, :restrict_violation]

      # source is one of four values; name is required, at most 255 characters, not unique
      assert {:ok, _} = insert_batch(schema, other_template, "admin", "Spring", author: author)
      assert {:ok, _} = insert_batch(schema, other_template, "api", "Spring")
      assert {:ok, _} = insert_batch(schema, other_template, "system", String.duplicate("a", 255))

      assert {:error,
              %Postgrex.Error{
                postgres: %{
                  code: :check_violation,
                  constraint: "payment_code_batches_source_check"
                }
              }} = insert_batch(schema, other_template, "imported", "Spring")

      assert {:error, %Postgrex.Error{postgres: %{code: :string_data_right_truncation}}} =
               insert_batch(schema, other_template, "admin", String.duplicate("a", 256))

      assert {:error, %Postgrex.Error{postgres: %{code: :not_null_violation}}} =
               insert_batch(schema, other_template, "admin", nil)

      # request_id: NULLs repeat, a value does not
      request_id = Ecto.UUID.bingenerate()

      assert {:ok, _} =
               insert_batch(schema, other_template, "admin", "R1", request_id: request_id)

      assert {:error,
              %Postgrex.Error{
                postgres: %{
                  code: :unique_violation,
                  constraint: "payment_code_batches_request_id_index"
                }
              }} = insert_batch(schema, other_template, "admin", "R2", request_id: request_id)

      assert [[4]] =
               query!(
                 schema,
                 "SELECT count(*) FROM :s.payment_code_batches WHERE request_id IS NULL"
               )

      # deleting the author keeps the batch without a creator
      query!(schema, "DELETE FROM :s.authors WHERE id = $1", [author])

      assert [[nil]] =
               query!(
                 schema,
                 "SELECT created_by_author_id FROM :s.payment_code_batches WHERE name = 'Spring' AND source = 'admin'"
               )

      # deleting the template keeps its batch without an owner
      query!(schema, "DELETE FROM :s.sections WHERE id = $1", [template])

      assert [[nil]] =
               query!(schema, "SELECT section_id FROM :s.payment_code_batches WHERE id = $1", [
                 legacy
               ])
    end

    test "down removes the batch schema without touching payments, and up applies again",
         %{schema: schema} do
      template = insert_section(schema, type: "blueprint")
      archived = insert_section(schema, type: "blueprint", status: "archived")
      course = insert_section(schema, blueprint_id: template)
      first = insert_payment(schema, section_id: template, code: 900_000_001)
      second = insert_payment(schema, section_id: archived, code: 900_000_002)
      plain = insert_payment(schema, section_id: course, type: "direct", enrollment_id: 3)
      before = payments_snapshot(schema)

      assert :ok = migrate(schema, :up)
      assert :ok = migrate(schema, :down)

      assert payments_snapshot(schema) == before
      assert [[nil]] = query!(schema, "SELECT to_regclass(':s.payment_code_batches')")

      assert [] =
               query!(
                 schema,
                 "SELECT column_name FROM information_schema.columns WHERE table_schema = $1 AND table_name = 'payments' AND column_name IN ('payment_code_batch_id', 'code_enabled')",
                 [schema]
               )

      assert [] =
               query!(
                 schema,
                 "SELECT conname FROM pg_constraint WHERE conname = 'payments_code_requires_batch' AND connamespace = (SELECT oid FROM pg_namespace WHERE nspname = $1)",
                 [schema]
               )

      assert :ok = migrate(schema, :up)

      assert %{^first => ^template, ^second => ^archived, ^plain => nil} =
               batch_owner_by_payment(schema)

      assert payments_snapshot(schema) == before
    end
  end

  defp assert_aborts_naming(schema, ids) do
    before = payments_snapshot(schema)

    error = assert_raise Postgrex.Error, fn -> migrate(schema, :up) end
    message = Exception.message(error)
    assert message =~ "without a resolvable template"

    for id <- ids do
      assert message =~ ~r/\b#{id}\b/
    end

    assert [[nil]] = query!(schema, "SELECT to_regclass(':s.payment_code_batches')")

    assert [] =
             query!(
               schema,
               "SELECT column_name FROM information_schema.columns WHERE table_schema = $1 AND table_name = 'payments' AND column_name IN ('payment_code_batch_id', 'code_enabled')",
               [schema]
             )

    assert [] = query!(schema, "SELECT version FROM :s.schema_migrations")
    assert payments_snapshot(schema) == before
  end

  defp put_mappings(mappings) do
    value =
      Jason.encode!(
        for {payment_id, section_id, generation_date, template_id} <- mappings do
          %{
            "payment_id" => payment_id,
            "section_id" => section_id,
            "generation_date" => NaiveDateTime.to_string(generation_date),
            "template_id" => template_id
          }
        end
      )

    System.put_env(@mappings_env, value)
  end

  defp insert_section(schema, attrs \\ []) do
    attrs = Keyword.merge([type: "enrollable", status: "active"], attrs)
    {columns, values} = Enum.unzip(attrs)

    [[id]] =
      query!(
        schema,
        "INSERT INTO :s.sections (#{Enum.join(columns, ", ")}) VALUES (#{placeholders(values)}) RETURNING id",
        values
      )

    id
  end

  defp insert_payment(schema, attrs) do
    {:ok, [[id]]} = insert_payment_result(schema, attrs)
    id
  end

  defp insert_payment_result(schema, attrs) do
    attrs =
      Keyword.merge(
        [
          type: "deferred",
          generation_date: ~N[2025-01-24 15:29:18],
          amount: %{"amount" => "50.00", "currency" => "USD"}
        ],
        attrs
      )

    {columns, values} = Enum.unzip(attrs)

    query(
      schema,
      "INSERT INTO :s.payments (#{Enum.join(columns, ", ")}, inserted_at, updated_at) VALUES (#{placeholders(values)}, now(), now()) RETURNING id",
      values
    )
    |> case do
      {:ok, %{rows: rows}} -> {:ok, rows}
      error -> error
    end
  end

  defp insert_batch(schema, section_id, source, name, opts \\ []) do
    query(
      schema,
      "INSERT INTO :s.payment_code_batches (section_id, source, name, created_by_author_id, request_id, inserted_at, updated_at) VALUES ($1, $2, $3, $4, $5, now(), now())",
      [section_id, source, name, opts[:author], opts[:request_id]]
    )
  end

  defp batch_owner_by_payment(schema) do
    query!(
      schema,
      "SELECT p.id, b.section_id FROM :s.payments p LEFT JOIN :s.payment_code_batches b ON b.id = p.payment_code_batch_id"
    )
    |> Map.new(fn [id, owner] -> {id, owner} end)
  end

  defp batch_owners(schema) do
    schema
    |> query!("SELECT section_id FROM :s.payment_code_batches ORDER BY section_id")
    |> List.flatten()
  end

  defp payments_snapshot(schema) do
    query!(
      schema,
      "SELECT #{Enum.join(@original_payment_columns, ", ")} FROM :s.payments ORDER BY id"
    )
  end

  defp placeholders(values), do: Enum.map_join(1..length(values), ", ", &"$#{&1}")

  defp query!(schema, sql, params \\ []) do
    MigrationRepo.query!(String.replace(sql, ":s.", "#{schema}."), params, log: false).rows
  end

  defp query(schema, sql, params) do
    MigrationRepo.query(String.replace(sql, ":s.", "#{schema}."), params, log: false)
  end

  defp migrate(schema, direction) do
    apply(Ecto.Migrator, direction, [
      MigrationRepo,
      @version,
      Migration,
      [prefix: schema, log: false, log_migrations_sql: false]
    ])
  end
end
