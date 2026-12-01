defmodule Oli.Repo.Migrations.AddPaymentCodeBatches do
  use Ecto.Migration

  # Approved owners for codes whose payment section is not a template. A row applies only while its
  # payment still has that section and generation date, so rows written for another database are ignored.
  #
  # Filling PAYMENT_CODE_TEMPLATE_MAPPINGS (all steps and the preflight query: docs/OPERATIONS.md,
  # "Payment code batches"):
  #
  # 1. Before deploying, run this read-only query. No rows: leave the variable unset and the migration
  #    applies. Each row is a code the migration cannot assign by itself. same_second_templates lists the
  #    templates with codes generated in that same second; suggested_mapping is filled only when exactly
  #    one template has them. It is evidence for the people who approve the owner, not an approval.
  #
  #      SELECT p.id AS payment_id,
  #             p.section_id,
  #             p.generation_date,
  #             course.blueprint_id AS course_blueprint_id,
  #             coalesce(c.templates, '[]') AS same_second_templates,
  #             CASE WHEN c.template_count = 1 THEN
  #               json_build_object('payment_id', p.id,
  #                                 'section_id', p.section_id,
  #                                 'generation_date', p.generation_date,
  #                                 'template_id', c.only_template_id)
  #             END AS suggested_mapping
  #        FROM payments p
  #        LEFT JOIN sections course ON course.id = p.section_id
  #        CROSS JOIN LATERAL (
  #              SELECT count(*) AS template_count,
  #                     min(s.template_id) AS only_template_id,
  #                     json_agg(json_build_object('template_id', s.template_id, 'codes', s.codes)
  #                              ORDER BY s.template_id) AS templates
  #                FROM (SELECT sibling.section_id AS template_id, count(*) AS codes
  #                        FROM payments sibling
  #                        JOIN sections t ON t.id = sibling.section_id AND t.type = 'blueprint'
  #                       WHERE sibling.code IS NOT NULL
  #                         AND sibling.generation_date = p.generation_date
  #                       GROUP BY sibling.section_id) s
  #             ) c
  #       WHERE p.code IS NOT NULL
  #         AND NOT EXISTS (SELECT 1 FROM sections s WHERE s.id = p.section_id AND s.type = 'blueprint')
  #       ORDER BY p.id;
  #
  # 2. Put the approved owners in a JSON array, one object per code: the row's suggested_mapping, or the
  #    same object with the template the approvers chose. Exactly these four keys, positive integer ids,
  #    and a date with a space or a T between date and time:
  #
  #      [{"payment_id": 101, "section_id": 20, "generation_date": "2025-01-24T15:29:18", "template_id": 7}]
  #
  # 3. Run the preflight with that array: it must return no rows.
  # 4. Set the variable to the array for the process that runs bin/migrate. A code left without an
  #    approved mapping aborts the migration naming it; a malformed value aborts it, and nothing applies.
  @mappings_env "PAYMENT_CODE_TEMPLATE_MAPPINGS"
  @generation_date_format ~r/\A\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}\z/

  def up do
    mappings = template_mappings!()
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

    execute backfill_sql(mappings)

    create constraint(:payments, :payments_code_requires_batch,
             check: "code IS NULL OR payment_code_batch_id IS NOT NULL"
           )
  end

  def down do
    set_timeouts()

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

  defp template_mappings! do
    case String.trim(System.get_env(@mappings_env) || "") do
      "" -> []
      value -> value |> decode_mappings!() |> validate_mappings!()
    end
  end

  defp decode_mappings!(value) do
    case Jason.decode(value, objects: :ordered_objects) do
      {:ok, rows} when is_list(rows) -> rows
      {:ok, _other} -> invalid_mappings!("must be a JSON array of mappings")
      {:error, _reason} -> invalid_mappings!("is not valid JSON")
    end
  end

  defp validate_mappings!(rows) do
    mappings =
      rows
      |> Enum.with_index(1)
      |> Enum.map(fn {row, index} -> mapping!(row, index) end)

    mappings
    |> Enum.frequencies_by(fn {payment_id, _section_id, _date, _template_id} -> payment_id end)
    |> Enum.find(fn {_payment_id, count} -> count > 1 end)
    |> case do
      nil -> mappings
      {payment_id, _count} -> invalid_mappings!("maps payment #{payment_id} more than once")
    end
  end

  defp mapping!(row, index) do
    with %Jason.OrderedObject{values: pairs} <- row,
         %{
           "payment_id" => payment_id,
           "section_id" => section_id,
           "generation_date" => date,
           "template_id" => template_id
         } = map
         when map_size(map) == 4 and length(pairs) == 4 <- Map.new(pairs),
         true <- Enum.all?([payment_id, section_id, template_id], &(is_integer(&1) and &1 > 0)),
         true <- is_binary(date) and date =~ @generation_date_format,
         {:ok, generation_date} <- NaiveDateTime.from_iso8601(date) do
      {payment_id, section_id, generation_date, template_id}
    else
      _invalid ->
        invalid_mappings!(
          "row #{index} must have exactly payment_id, section_id, generation_date and template_id, " <>
            "with positive integer ids and a generation_date such as \"2025-01-24 15:29:18\""
        )
    end
  end

  defp invalid_mappings!(reason), do: raise(ArgumentError, "#{@mappings_env} #{reason}")

  defp backfill_sql(mappings) do
    payments = qualified_table("payments")
    batches = qualified_table("payment_code_batches")
    templates = templates_sql(mappings)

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
    BEGIN
      SELECT count(*), #{fingerprint_sql("p")}
        INTO payments_before, fingerprint_before
        FROM #{payments} p;

      INSERT INTO #{batches} (section_id, name, source, inserted_at, updated_at)
      SELECT DISTINCT t.template_id, 'Legacy Codes', 'legacy', now(), now()
        FROM (#{templates}) t;

      UPDATE #{payments} p
         SET payment_code_batch_id = b.id
        FROM (#{templates}) t
        JOIN #{batches} b ON b.section_id = t.template_id
       WHERE p.id = t.payment_id;

      SELECT count(*) INTO unresolved_count
        FROM #{payments}
       WHERE code IS NOT NULL AND payment_code_batch_id IS NULL;

      IF unresolved_count > 0 THEN
        SELECT string_agg(id::text, ', ' ORDER BY id) INTO unresolved_ids
          FROM (SELECT id FROM #{payments}
                 WHERE code IS NOT NULL AND payment_code_batch_id IS NULL
                 ORDER BY id LIMIT 20) unresolved;

        RAISE EXCEPTION 'payment code backfill: % code payment(s) without a resolvable template (first ids: %)',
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
                      WHERE other.section_id = b.section_id AND other.id <> b.id);

      IF bad_batches > 0 THEN
        RAISE EXCEPTION 'payment code backfill: % legacy batch(es) empty or sharing a template',
          bad_batches;
      END IF;
    END
    $backfill$;
    """
  end

  defp templates_sql(mappings) do
    payments = qualified_table("payments")
    sections = qualified_table("sections")

    """
    SELECT p.id AS payment_id, coalesce(direct.id, mapped.id) AS template_id
      FROM #{payments} p
      LEFT JOIN #{sections} direct ON direct.id = p.section_id AND direct.type = 'blueprint'
      LEFT JOIN (#{mappings_sql(mappings)}) AS m(payment_id, section_id, generation_date, template_id)
        ON m.payment_id = p.id
       AND m.section_id = p.section_id
       AND m.generation_date = p.generation_date
      LEFT JOIN #{sections} mapped ON mapped.id = m.template_id AND mapped.type = 'blueprint'
     WHERE p.code IS NOT NULL
       AND coalesce(direct.id, mapped.id) IS NOT NULL
    """
  end

  defp mappings_sql([]),
    do: "SELECT NULL::bigint, NULL::bigint, NULL::timestamp, NULL::bigint WHERE false"

  defp mappings_sql(mappings) do
    rows =
      Enum.map_join(mappings, ", ", fn {payment_id, section_id, generation_date, template_id} ->
        "(#{payment_id}::bigint, #{section_id}::bigint, " <>
          "'#{NaiveDateTime.to_string(generation_date)}'::timestamp, #{template_id}::bigint)"
      end)

    "VALUES #{rows}"
  end

  defp fingerprint_sql(alias) do
    "md5(coalesce(string_agg(md5((to_jsonb(#{alias}) - 'payment_code_batch_id' - 'code_enabled')::text), '' ORDER BY #{alias}.id), ''))"
  end

  defp qualified_table(table) do
    schema = String.replace(prefix() || "public", "\"", "\"\"")
    "\"#{schema}\".\"#{table}\""
  end
end
