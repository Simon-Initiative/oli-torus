defmodule Oli.Repo.Migrations.AddPaymentCodeBatches do
  use Ecto.Migration

  # Inferred owners are predictions reviewed after the migration: docs/OPERATIONS.md.
  #
  # The inferences are recorded as version 2 system events of the partitioned audit_log_events
  # that 20261030155349 creates, which always runs first (Ecto applies versions in order). This
  # migration first shipped writing the earlier, unpartitioned table; databases that applied it
  # then keep those rows, converted to version 1 history by 20261030155349.
  @migration "20261201193540"
  @inferred_event "payment_code_owner_inferred"
  @actor_key "payment_code_backfill"
  @actor_label "Payment code backfill"
  @printed_fields ~w(payment_id section_id generation_date template_id rule)

  def up do
    set_timeouts()

    create table(:payment_code_batches) do
      add :section_id, references(:sections, on_delete: :nilify_all)
      add :name, :string, null: false
      add :created_by_author_id, references(:authors, on_delete: :nilify_all)
      add :source, :string, null: false
      add :created_at, :utc_datetime
      add :request_id, :uuid

      timestamps()
    end

    create constraint(:payment_code_batches, :payment_code_batches_source_check,
             check: "source IN ('admin', 'api', 'legacy', 'system')"
           )

    create unique_index(:payment_code_batches, [:request_id])
    create index(:payment_code_batches, [:section_id, :created_at, :id])

    alter table(:payments) do
      add :payment_code_batch_id, references(:payment_code_batches, on_delete: :restrict)
      add :code_enabled, :boolean, null: false, default: true
    end

    create index(:payments, [:payment_code_batch_id])

    execute backfill_sql()

    create constraint(:payments, :payments_code_requires_batch,
             check: "code IS NULL OR payment_code_batch_id IS NOT NULL"
           )

    flush()
    print_inferred_owners()
  end

  def down do
    set_timeouts()

    # The audit log is append-only; this migration removes only the events it recorded.
    execute "SET LOCAL oli.audit_log_allow_mutation = 'on'"

    execute """
    DELETE FROM #{qualified_table("audit_log_events")}
     WHERE event_type = '#{@inferred_event}' AND details->>'migration' = '#{@migration}'
    """

    drop constraint(:payments, :payments_code_requires_batch)
    drop index(:payments, [:payment_code_batch_id])

    alter table(:payments) do
      remove :payment_code_batch_id
      remove :code_enabled
    end

    drop index(:payment_code_batches, [:section_id, :created_at, :id])
    drop index(:payment_code_batches, [:request_id])
    drop table(:payment_code_batches)
  end

  defp set_timeouts do
    execute "SET LOCAL lock_timeout = '5s'"
    execute "SET LOCAL statement_timeout = '60s'"
  end

  defp backfill_sql do
    payments = qualified_table("payments")
    sections = qualified_table("sections")
    batches = qualified_table("payment_code_batches")
    audit = qualified_table("audit_log_events")
    audit_schema = String.replace(prefix() || "public", "'", "''")

    """
    DO $backfill$
    DECLARE
      payments_before bigint;
      fingerprint_before text;
      payments_after bigint;
      fingerprint_after text;
      unresolved_count bigint;
      unresolved_ids text;
      bad_batches bigint;
      -- One operation groups every inference of this run in the audit log
      operation uuid := gen_random_uuid();
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                      WHERE table_schema = '#{audit_schema}'
                        AND table_name = 'audit_log_events'
                        AND column_name = 'schema_version') THEN
        RAISE EXCEPTION 'payment code backfill: audit_log_events is not the partitioned audit log of migration 20261030155349';
      END IF;

      SELECT count(*), #{fingerprint_sql("p")}
        INTO payments_before, fingerprint_before
        FROM #{payments} p;

      CREATE TEMP TABLE payment_code_owners ON COMMIT DROP AS
      WITH template_seconds AS (
        SELECT p.generation_date, p.section_id AS template_id
          FROM #{payments} p
          JOIN #{sections} t ON t.id = p.section_id AND t.type = 'blueprint'
         WHERE p.code IS NOT NULL AND p.generation_date IS NOT NULL
         GROUP BY p.generation_date, p.section_id
      ), single_template_seconds AS (
        SELECT generation_date, min(template_id) AS template_id
          FROM template_seconds
         GROUP BY generation_date
        HAVING count(*) = 1
      )
      SELECT p.id AS payment_id,
             p.section_id,
             p.generation_date,
             coalesce(direct.id, same_second.template_id, blueprint.id) AS template_id,
             CASE
               WHEN direct.id IS NOT NULL THEN NULL
               WHEN same_second.template_id IS NOT NULL THEN 'same_second'
               WHEN blueprint.id IS NOT NULL THEN 'course_blueprint'
               ELSE 'no_candidate'
             END AS rule
        FROM #{payments} p
        LEFT JOIN #{sections} direct ON direct.id = p.section_id AND direct.type = 'blueprint'
        LEFT JOIN single_template_seconds same_second ON same_second.generation_date = p.generation_date
        LEFT JOIN #{sections} course ON course.id = p.section_id
        LEFT JOIN #{sections} blueprint
          ON blueprint.id = course.blueprint_id AND blueprint.type = 'blueprint'
       WHERE p.code IS NOT NULL;

      INSERT INTO #{batches} (section_id, name, source, inserted_at, updated_at)
      SELECT DISTINCT template_id, 'Legacy Codes', 'legacy', now(), now()
        FROM payment_code_owners;

      UPDATE #{payments} p
         SET payment_code_batch_id = b.id
        FROM payment_code_owners o
        JOIN #{batches} b ON b.section_id IS NOT DISTINCT FROM o.template_id
       WHERE p.id = o.payment_id;

      INSERT INTO #{audit}
        (event_type, details, inserted_at, schema_version, occurred_at, outcome, source,
         actor_type, actor_key, actor_snapshot, entity_type, entity_id, section_id,
         operation_id, event_key, search_text)
      SELECT '#{@inferred_event}',
             jsonb_build_object('migration', '#{@migration}',
                                'payment_id', payment_id,
                                'section_id', section_id,
                                'generation_date', generation_date,
                                'template_id', template_id,
                                'rule', rule),
             now(), 2, now(), 'succeeded', 'system',
             'system', '#{@actor_key}',
             jsonb_build_object('key', '#{@actor_key}', 'label', '#{@actor_label}'),
             'payment', payment_id::text, section_id,
             operation, 'payment:' || payment_id || ':owner_inferred',
             '#{@actor_label} #{@actor_key}'
        FROM payment_code_owners
       WHERE rule IS NOT NULL;

      SELECT count(*) INTO unresolved_count
        FROM #{payments}
       WHERE code IS NOT NULL AND payment_code_batch_id IS NULL;

      IF unresolved_count > 0 THEN
        SELECT string_agg(id::text, ', ' ORDER BY id) INTO unresolved_ids
          FROM (SELECT id FROM #{payments}
                 WHERE code IS NOT NULL AND payment_code_batch_id IS NULL
                 ORDER BY id LIMIT 20) unresolved;

        RAISE EXCEPTION 'payment code backfill: % code payment(s) without a batch (first ids: %)',
          unresolved_count, unresolved_ids;
      END IF;

      SELECT count(*), #{fingerprint_sql("p")}
        INTO payments_after, fingerprint_after
        FROM #{payments} p;

      IF payments_after <> payments_before OR fingerprint_after <> fingerprint_before THEN
        RAISE EXCEPTION 'payment code backfill changed payment data (% payments before, % after)',
          payments_before, payments_after;
      END IF;

      SELECT count(*) INTO bad_batches
        FROM #{batches} b
       WHERE NOT EXISTS (SELECT 1 FROM #{payments} p WHERE p.payment_code_batch_id = b.id)
          OR EXISTS (SELECT 1 FROM #{batches} other
                      WHERE other.section_id IS NOT DISTINCT FROM b.section_id
                        AND other.id <> b.id);

      IF bad_batches > 0 THEN
        RAISE EXCEPTION 'payment code backfill: % legacy batch(es) empty or sharing an owner',
          bad_batches;
      END IF;
    END
    $backfill$;
    """
  end

  defp print_inferred_owners do
    %{rows: rows} =
      repo().query!(
        """
        SELECT details FROM #{qualified_table("audit_log_events")}
         WHERE event_type = $1 AND details->>'migration' = $2
         ORDER BY (details->>'payment_id')::bigint
        """,
        [@inferred_event, @migration],
        log: false
      )

    Enum.each(rows, fn [details] ->
      fields = Enum.map_join(@printed_fields, " ", &"#{&1}=#{details[&1] || "none"}")
      IO.puts("#{@inferred_event} #{fields}")
    end)
  end

  defp fingerprint_sql(alias) do
    "md5(coalesce(string_agg(md5((to_jsonb(#{alias}) - 'payment_code_batch_id' - 'code_enabled')::text), '' ORDER BY #{alias}.id), ''))"
  end

  defp qualified_table(table) do
    schema = String.replace(prefix() || "public", "\"", "\"\"")
    "\"#{schema}\".\"#{table}\""
  end
end
