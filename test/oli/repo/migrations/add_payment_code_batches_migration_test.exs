defmodule Oli.Repo.Migrations.AddPaymentCodeBatchesTest.Repo do
  use Ecto.Repo, otp_app: :oli, adapter: Ecto.Adapters.Postgres
end

defmodule Oli.Repo.Migrations.AddPaymentCodeBatchesTest do
  use ExUnit.Case, async: false

  alias Oli.Repo.Migrations.AddPaymentCodeBatchesTest.Repo, as: MigrationRepo
  alias Oli.Repo.Migrations.AddPaymentCodeBatches, as: Migration

  @version 20_261_201_193_540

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
      # A non-UTC session, so a timestamp written in the wrong zone shows on any server.
      |> Keyword.put(:parameters, timezone: "America/Mexico_City")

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

    # The audit log as migration 20261030155349 leaves it, which always runs before this one:
    # its columns, defaults, checks and append-only trigger, without the partitions.
    MigrationRepo.query!("""
    CREATE TABLE #{schema}.audit_log_events
      (LIKE public.audit_log_events INCLUDING DEFAULTS INCLUDING CONSTRAINTS INCLUDING GENERATED)
    """)

    MigrationRepo.query!("""
    CREATE TRIGGER audit_log_events_append_only
      BEFORE UPDATE OR DELETE ON #{schema}.audit_log_events
      FOR EACH ROW EXECUTE FUNCTION public.audit_log_events_append_only()
    """)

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

      assert {:ok, ""} = migrate_with_output(schema, :up)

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

      assert audit_records(schema) == []
      assert payments_snapshot(schema) == before
    end

    test "a code on a template keeps that template whatever its same second or blueprint point to, and payments without a code get no batch",
         %{schema: schema} do
      other_template = insert_section(schema, type: "blueprint")
      template = insert_section(schema, type: "blueprint", blueprint_id: other_template)
      course = insert_section(schema, blueprint_id: other_template)
      second = ~N[2023-11-29 21:44:10]

      on_template =
        insert_payment(schema, section_id: template, code: 400_000_001, generation_date: second)

      insert_payment(schema,
        section_id: other_template,
        code: 400_000_002,
        generation_date: second
      )

      insert_payment(schema,
        section_id: other_template,
        code: 400_000_003,
        generation_date: second
      )

      without_code =
        insert_payment(schema, section_id: course, type: "direct", generation_date: second)

      assert {:ok, ""} = migrate_with_output(schema, :up)

      assert %{^on_template => {_, ^template}, ^without_code => {nil, nil}} =
               batch_by_payment(schema)

      assert audit_records(schema) == []
    end
  end

  describe "owner inference" do
    test "a code on a course section goes to the single template holding codes from its same second, ahead of its course's blueprint",
         %{schema: schema} do
      blueprint = insert_section(schema, type: "blueprint")
      peer_template = insert_section(schema, type: "blueprint")
      archived_peer = insert_section(schema, type: "blueprint", status: "archived")
      course = insert_section(schema, blueprint_id: blueprint)
      first_second = ~N[2025-01-24 15:29:18]
      second_second = ~N[2025-01-24 15:29:39]

      insert_payment(schema,
        section_id: blueprint,
        code: 600_000_001,
        generation_date: ~N[2026-09-02 21:10:14]
      )

      insert_payment(schema,
        section_id: peer_template,
        code: 600_000_002,
        generation_date: first_second
      )

      insert_payment(schema,
        section_id: peer_template,
        code: 600_000_003,
        generation_date: first_second
      )

      insert_payment(schema,
        section_id: archived_peer,
        code: 600_000_004,
        generation_date: second_second
      )

      on_course =
        insert_payment(schema,
          section_id: course,
          code: 600_000_005,
          generation_date: first_second,
          application_date: ~N[2026-09-25 22:37:55],
          enrollment_id: 31
        )

      without_section =
        insert_payment(schema, section_id: nil, code: 600_000_006, generation_date: second_second)

      before = payments_snapshot(schema)

      assert {:ok, output} = migrate_with_output(schema, :up)

      expected =
        Enum.sort([
          inferred(on_course, course, first_second, peer_template, "same_second"),
          inferred(without_section, nil, second_second, archived_peer, "same_second")
        ])

      assert %{^on_course => {_, ^peer_template}, ^without_section => {_, ^archived_peer}} =
               batch_by_payment(schema)

      assert Enum.sort([blueprint, peer_template, archived_peer]) == batch_owners(schema)
      assert audit_records(schema) == expected
      assert output_lines(output) == expected_lines(expected)
      assert payments_snapshot(schema) == before
    end

    test "without a single same-second template, a course-section code goes to its course's blueprint",
         %{schema: schema} do
      blueprint = insert_section(schema, type: "blueprint")
      template_a = insert_section(schema, type: "blueprint")
      template_b = insert_section(schema, type: "blueprint")
      course = insert_section(schema, blueprint_id: blueprint)
      tie = ~N[2025-01-24 15:29:18]
      alone = ~N[2026-09-02 21:10:14]
      uncoded_peer_second = ~N[2023-11-29 21:44:10]

      insert_payment(schema, section_id: template_a, code: 700_000_001, generation_date: tie)
      insert_payment(schema, section_id: template_b, code: 700_000_002, generation_date: tie)
      insert_payment(schema, section_id: template_a, code: 700_000_003, generation_date: nil)

      insert_payment(schema,
        section_id: template_b,
        type: "direct",
        generation_date: uncoded_peer_second
      )

      tied = insert_payment(schema, section_id: course, code: 700_000_004, generation_date: tie)

      no_peer =
        insert_payment(schema, section_id: course, code: 700_000_005, generation_date: alone)

      no_date =
        insert_payment(schema, section_id: course, code: 700_000_006, generation_date: nil)

      uncoded_peer =
        insert_payment(schema,
          section_id: course,
          code: 700_000_007,
          generation_date: uncoded_peer_second
        )

      assert {:ok, output} = migrate_with_output(schema, :up)

      expected =
        Enum.sort([
          inferred(tied, course, tie, blueprint, "course_blueprint"),
          inferred(no_peer, course, alone, blueprint, "course_blueprint"),
          inferred(no_date, course, nil, blueprint, "course_blueprint"),
          inferred(uncoded_peer, course, uncoded_peer_second, blueprint, "course_blueprint")
        ])

      owners = batch_by_payment(schema)

      for id <- [tied, no_peer, no_date, uncoded_peer] do
        assert {id, elem(owners[id], 1)} == {id, blueprint}
      end

      assert Enum.sort([blueprint, template_a, template_b]) == batch_owners(schema)
      assert audit_records(schema) == expected
      assert output_lines(output) == expected_lines(expected)
    end

    test "a code with neither goes to one shared Legacy Codes batch with no template",
         %{schema: schema} do
      template_a = insert_section(schema, type: "blueprint")
      template_b = insert_section(schema, type: "blueprint")
      not_a_template = insert_section(schema)
      plain_course = insert_section(schema)
      course_of_a_course = insert_section(schema, blueprint_id: not_a_template)
      tie = ~N[2025-01-24 15:29:18]
      alone = ~N[2026-09-02 21:10:14]
      other = ~N[2023-11-29 21:44:10]

      insert_payment(schema, section_id: template_a, code: 800_000_001, generation_date: tie)
      insert_payment(schema, section_id: template_b, code: 800_000_002, generation_date: tie)

      no_blueprint =
        insert_payment(schema,
          section_id: plain_course,
          code: 800_000_003,
          generation_date: alone
        )

      blueprint_not_a_template =
        insert_payment(schema,
          section_id: course_of_a_course,
          code: 800_000_004,
          generation_date: other
        )

      tied_without_blueprint =
        insert_payment(schema, section_id: plain_course, code: 800_000_005, generation_date: tie)

      nothing = insert_payment(schema, section_id: nil, code: 800_000_006, generation_date: nil)

      assert {:ok, output} = migrate_with_output(schema, :up)

      assert [[fallback, "Legacy Codes", "legacy", nil, nil, nil]] =
               query!(
                 schema,
                 "SELECT id, name, source, created_by_author_id, created_at, request_id FROM :s.payment_code_batches WHERE section_id IS NULL"
               )

      owners = batch_by_payment(schema)

      for id <- [no_blueprint, blueprint_not_a_template, tied_without_blueprint, nothing] do
        assert {id, owners[id]} == {id, {fallback, nil}}
      end

      expected =
        Enum.sort([
          inferred(no_blueprint, plain_course, alone, nil, "no_candidate"),
          inferred(blueprint_not_a_template, course_of_a_course, other, nil, "no_candidate"),
          inferred(tied_without_blueprint, plain_course, tie, nil, "no_candidate"),
          inferred(nothing, nil, nil, nil, "no_candidate")
        ])

      assert audit_records(schema) == expected
      assert output_lines(output) == expected_lines(expected)
    end
  end

  describe "audit events" do
    test "each inference is a version 2 system event about its payment, all of one operation, that the application loads",
         %{schema: schema} do
      template = insert_section(schema, type: "blueprint")
      course = insert_section(schema, blueprint_id: template)
      insert_payment(schema, section_id: template, code: 960_000_001)

      [first, second] =
        for code <- [960_000_002, 960_000_003] do
          insert_payment(schema,
            section_id: course,
            code: code,
            generation_date: ~N[2026-09-02 21:10:14]
          )
        end

      assert :ok = migrate(schema, :up)

      rows =
        query!(
          schema,
          "SELECT schema_version, outcome, source, actor_type, actor_key, actor_snapshot, user_id, author_id, entity_type, entity_id, section_id, event_key, occurred_at IS NOT NULL, legacy_source, legacy_id, operation_id FROM :s.audit_log_events WHERE event_type = 'payment_code_owner_inferred' ORDER BY entity_id::bigint"
        )

      actor = %{"key" => "payment_code_backfill", "label" => "Payment code backfill"}

      expected =
        for payment <- [first, second] do
          [
            2,
            "succeeded",
            "system",
            "system",
            "payment_code_backfill",
            actor,
            nil,
            nil,
            "payment",
            "#{payment}",
            course,
            "payment:#{payment}:owner_inferred",
            true,
            nil,
            nil
          ]
        end

      assert Enum.map(rows, &Enum.drop(&1, -1)) == expected
      assert [[_operation]] = rows |> Enum.map(&List.last/1) |> Enum.uniq() |> Enum.map(&[&1])

      events = MigrationRepo.all(Oli.Auditing.LogEvent, prefix: schema)

      assert [{:payment_code_owner_inferred, :payment, :system}] =
               events |> Enum.map(&{&1.event_type, &1.entity_type, &1.actor_type}) |> Enum.uniq()

      assert {:error, _} = query(schema, "DELETE FROM :s.audit_log_events", [])
    end

    test "refuses to run against the earlier, unpartitioned audit log and changes nothing",
         %{schema: schema} do
      query!(schema, "DROP TABLE :s.audit_log_events")

      query!(
        schema,
        "CREATE TABLE :s.audit_log_events (id bigserial PRIMARY KEY, user_id integer, author_id integer, event_type varchar NOT NULL, section_id integer, project_id integer, resource_id integer, details jsonb DEFAULT '{}'::jsonb, inserted_at timestamptz NOT NULL)"
      )

      template = insert_section(schema, type: "blueprint")
      insert_payment(schema, section_id: template, code: 970_000_001)

      assert_raise Postgrex.Error, ~r/not the partitioned audit log/, fn ->
        migrate(schema, :up)
      end

      assert [[nil]] = query!(schema, "SELECT to_regclass(':s.payment_code_batches')")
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

    test "down removes the batch schema and this migration's audit records, keeping payments and other audit records, and up applies again",
         %{schema: schema} do
      template = insert_section(schema, type: "blueprint")
      archived = insert_section(schema, type: "blueprint", status: "archived")
      course = insert_section(schema, blueprint_id: template)
      first = insert_payment(schema, section_id: template, code: 900_000_001)
      second = insert_payment(schema, section_id: archived, code: 900_000_002)
      plain = insert_payment(schema, section_id: course, type: "direct", enrollment_id: 3)

      transferred =
        insert_payment(schema,
          section_id: course,
          code: 900_000_003,
          generation_date: ~N[2026-09-02 21:10:14]
        )

      query!(
        schema,
        "INSERT INTO :s.audit_log_events (schema_version, legacy_source, legacy_id, user_id, event_type, details, inserted_at) VALUES (1, 'audit_log_events', 1, 7, 'user_deleted', '{}', now()), (1, 'audit_log_events', 2, NULL, 'payment_code_owner_inferred', '{\"migration\": \"20990101000000\"}', now()), (1, 'audit_log_events', 3, 8, 'user_deleted', '{\"migration\": \"20261201193540\"}', now())"
      )

      others = [
        ["user_deleted", nil],
        ["payment_code_owner_inferred", "20990101000000"],
        ["user_deleted", "20261201193540"]
      ]

      before = payments_snapshot(schema)

      recorded = [
        inferred(transferred, course, ~N[2026-09-02 21:10:14], template, "course_blueprint")
      ]

      assert :ok = migrate(schema, :up)
      assert audit_records(schema) == recorded
      assert :ok = migrate(schema, :down)

      assert payments_snapshot(schema) == before
      assert audit_records(schema) == []

      assert others ==
               query!(
                 schema,
                 "SELECT event_type, details->>'migration' FROM :s.audit_log_events ORDER BY id"
               )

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

      assert %{
               ^first => {_, ^template},
               ^second => {_, ^archived},
               ^plain => {nil, nil},
               ^transferred => {_, ^template}
             } = batch_by_payment(schema)

      assert audit_records(schema) == recorded
      assert payments_snapshot(schema) == before
    end

    test "a failure at commit leaves no batch schema, assignment, audit record or applied version, and the migration applies afterwards",
         %{schema: schema} do
      template = insert_section(schema, type: "blueprint")
      course = insert_section(schema, blueprint_id: template)
      insert_payment(schema, section_id: template, code: 950_000_001)

      transferred =
        insert_payment(schema,
          section_id: course,
          code: 950_000_002,
          generation_date: ~N[2026-09-02 21:10:14]
        )

      query!(
        schema,
        "INSERT INTO :s.audit_log_events (schema_version, legacy_source, legacy_id, user_id, event_type, details, inserted_at) VALUES (1, 'audit_log_events', 1, 7, 'user_deleted', '{}', now())"
      )

      query!(
        schema,
        "CREATE FUNCTION :s.fail_at_commit() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'failure injected at commit'; END $$"
      )

      query!(
        schema,
        "CREATE CONSTRAINT TRIGGER fail_at_commit AFTER INSERT ON :s.audit_log_events DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION :s.fail_at_commit()"
      )

      before = payments_snapshot(schema)

      error = assert_raise Postgrex.Error, fn -> migrate(schema, :up) end
      assert Exception.message(error) =~ "failure injected at commit"

      assert [[nil]] = query!(schema, "SELECT to_regclass(':s.payment_code_batches')")

      assert [] =
               query!(
                 schema,
                 "SELECT column_name FROM information_schema.columns WHERE table_schema = $1 AND table_name = 'payments' AND column_name IN ('payment_code_batch_id', 'code_enabled')",
                 [schema]
               )

      assert [] = query!(schema, "SELECT version FROM :s.schema_migrations")
      assert payments_snapshot(schema) == before
      assert [["user_deleted"]] = query!(schema, "SELECT event_type FROM :s.audit_log_events")

      query!(schema, "DROP TRIGGER fail_at_commit ON :s.audit_log_events")

      assert :ok = migrate(schema, :up)

      assert audit_records(schema) == [
               inferred(
                 transferred,
                 course,
                 ~N[2026-09-02 21:10:14],
                 template,
                 "course_blueprint"
               )
             ]
    end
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

  defp batch_by_payment(schema) do
    query!(
      schema,
      "SELECT p.id, b.id, b.section_id FROM :s.payments p LEFT JOIN :s.payment_code_batches b ON b.id = p.payment_code_batch_id"
    )
    |> Map.new(fn [id, batch, owner] -> {id, {batch, owner}} end)
  end

  defp audit_records(schema) do
    schema
    |> query!(
      "SELECT user_id, author_id, inserted_at BETWEEN clock_timestamp() - interval '1 minute' AND clock_timestamp(), details FROM :s.audit_log_events WHERE event_type = 'payment_code_owner_inferred' AND details->>'migration' = '20261201193540' ORDER BY (details->>'payment_id')::bigint, id"
    )
    |> Enum.map(fn [user_id, author_id, stamped, details] ->
      {details["payment_id"], {user_id, author_id, stamped, details}}
    end)
  end

  defp inferred(payment_id, section_id, generation_date, template_id, rule) do
    {payment_id,
     {nil, nil, true,
      %{
        "migration" => "20261201193540",
        "payment_id" => payment_id,
        "section_id" => section_id,
        "generation_date" => generation_date && NaiveDateTime.to_iso8601(generation_date),
        "template_id" => template_id,
        "rule" => rule
      }}}
  end

  defp expected_lines(expected) do
    expected
    |> Enum.sort()
    |> Enum.map(fn {_payment_id, {_user_id, _author_id, _stamped, details}} ->
      "payment_code_owner_inferred " <>
        Enum.map_join(~w(payment_id section_id generation_date template_id rule), " ", fn key ->
          "#{key}=#{details[key] || "none"}"
        end)
    end)
  end

  defp output_lines(output), do: String.split(output, "\n", trim: true)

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
    {result, _output} = migrate_with_output(schema, direction)
    result
  end

  defp migrate_with_output(schema, direction) do
    ExUnit.CaptureIO.with_io(fn ->
      apply(Ecto.Migrator, direction, [
        MigrationRepo,
        @version,
        Migration,
        [prefix: schema, log: false, log_migrations_sql: false]
      ])
    end)
  end
end
