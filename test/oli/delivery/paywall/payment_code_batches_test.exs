defmodule Oli.Delivery.Paywall.PaymentCodeBatchesTest do
  use Oli.DataCase

  import Ecto.Query
  import Oli.Factory

  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.{Payment, PaymentCodeBatch, PaymentCodeBatches}
  alias Oli.Repo.{Paging, Sorting}

  @paging %Paging{offset: 0, limit: 20}
  @newest %Sorting{field: :created_at, direction: :desc}

  defp insert_codes(batch, section_id, count, attrs \\ %{}) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    entries =
      for _ <- 1..count do
        Map.merge(
          %{
            type: :deferred,
            code: 100_000_000 + System.unique_integer([:positive]),
            generation_date: now,
            amount: Money.new(100, "USD"),
            section_id: section_id,
            payment_code_batch_id: batch.id,
            inserted_at: now,
            updated_at: now
          },
          attrs
        )
      end

    {_, codes} = Repo.insert_all(Payment, entries, returning: true)
    codes
  end

  defp redeem!(payment, enrollment, redeemed_on) do
    Repo.update_all(from(p in Payment, where: p.id == ^payment.id),
      set: [enrollment_id: enrollment.id, application_date: redeemed_on]
    )
  end

  defp legacy_batch(template) do
    insert(:payment_code_batch,
      section: template,
      name: "Legacy Codes",
      source: :legacy,
      created_at: nil,
      created_by: nil
    )
  end

  setup do
    template =
      insert(:section,
        type: :blueprint,
        title: "Intro to Gardening",
        requires_payment: true,
        amount: Money.new(100, "USD")
      )

    other_template =
      insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(50, "USD"))

    admin = insert(:author, name: "Hal Turner", given_name: "Hal", family_name: "Turner")

    {:ok, %{batch: named}} =
      Paywall.create_named_payment_code_batch(
        {:template, template.id},
        %{"quantity" => "5", "name" => "Duquesne Bookstore"},
        admin,
        Ecto.UUID.generate()
      )

    legacy = legacy_batch(template)

    [unused, deactivated, redeemed, invalidated, inconsistent, transferred] =
      insert_codes(legacy, template.id, 6)

    course = insert(:section, type: :enrollable, title: "Coffee 101_CCAC")
    other_course = insert(:section, type: :enrollable, title: "Coffee 101_PennState")
    student = insert(:user, name: "Joe Smith", given_name: "Joe", family_name: "Smith")
    other_student = insert(:user, name: "Mia Chen", given_name: "Mia", family_name: "Chen")
    enrollment = insert(:enrollment, section: course, user: student)
    other_enrollment = insert(:enrollment, section: other_course, user: other_student)
    redeemed_on = ~U[2026-08-27 15:00:00Z]

    Repo.update_all(from(p in Payment, where: p.id == ^deactivated.id),
      set: [code_enabled: false]
    )

    redeem!(redeemed, enrollment, redeemed_on)

    Repo.update_all(from(p in Payment, where: p.id == ^invalidated.id), set: [type: :invalidated])
    redeem!(invalidated, insert(:enrollment, section: course, user: insert(:user)), redeemed_on)

    Repo.update_all(from(p in Payment, where: p.id == ^inconsistent.id),
      set: [application_date: redeemed_on]
    )

    # An enrollment transfer moved this redeemed code's payment to the course section; it still
    # belongs to the template's batch.
    redeem!(transferred, other_enrollment, redeemed_on)

    Repo.update_all(from(p in Payment, where: p.id == ^transferred.id),
      set: [section_id: other_course.id]
    )

    other_batch = insert(:payment_code_batch, section: other_template, name: "Other template")
    insert_codes(other_batch, other_template.id, 2)

    %{
      template: template,
      scope: {:template, template.id},
      other_template: other_template,
      admin: admin,
      named: named,
      legacy: legacy,
      other_batch: other_batch,
      codes: %{
        unused: unused,
        deactivated: deactivated,
        redeemed: redeemed,
        invalidated: invalidated,
        inconsistent: inconsistent,
        transferred: transferred
      },
      course: course,
      other_course: other_course,
      student: student,
      other_student: other_student,
      redeemed_on: redeemed_on
    }
  end

  describe "browse_batches/3" do
    test "lists only the template's batches, newest first, with counts and metadata", c do
      assert %{rows: [named, legacy], total_count: 2} =
               PaymentCodeBatches.browse_batches(c.scope, @paging, @newest)

      assert named.id == c.named.id
      assert named.name == "Duquesne Bookstore"
      assert named.source == :admin
      assert named.created_by_name == "Hal Turner"
      assert %DateTime{} = named.created_at
      assert named.template.id == c.template.id
      assert named.template.title == "Intro to Gardening"
      assert named.template.amount == Money.new(100, "USD")
      assert {named.total_codes, named.redeemed_count, named.unused_count} == {5, 0, 5}

      # Historical metadata is unknown, and only consistent states count as redeemed or unused.
      assert legacy.id == c.legacy.id
      assert legacy.name == "Legacy Codes"
      assert legacy.source == :legacy
      assert legacy.created_at == nil
      assert legacy.created_by_name == nil
      assert {legacy.total_codes, legacy.redeemed_count, legacy.unused_count} == {6, 2, 1}
    end

    test "sorts by each column with deterministic ties and pages in SQL", c do
      by_name = %Sorting{field: :name, direction: :asc}

      assert %{rows: rows} = PaymentCodeBatches.browse_batches(c.scope, @paging, by_name)
      assert Enum.map(rows, & &1.name) == ["Duquesne Bookstore", "Legacy Codes"]

      for field <- PaymentCodeBatches.batch_sort_fields(), direction <- [:asc, :desc] do
        assert %{rows: rows, total_count: 2} =
                 PaymentCodeBatches.browse_batches(c.scope, @paging, %Sorting{
                   field: field,
                   direction: direction
                 })

        assert length(rows) == 2
      end

      # Unknown creation times sort last in both directions.
      oldest_first = %Sorting{field: :created_at, direction: :asc}

      assert %{rows: [%{id: named_id}, %{id: legacy_id}]} =
               PaymentCodeBatches.browse_batches(c.scope, @paging, oldest_first)

      assert {named_id, legacy_id} == {c.named.id, c.legacy.id}

      assert %{rows: [second], total_count: 2} =
               PaymentCodeBatches.browse_batches(c.scope, %Paging{offset: 1, limit: 1}, @newest)

      assert second.id == c.legacy.id
    end

    test "the global scope lists the batches of every template", c do
      assert %{rows: rows} =
               PaymentCodeBatches.browse_batches(
                 :global,
                 %Paging{offset: 0, limit: 1_000},
                 @newest
               )

      ids = MapSet.new(rows, & &1.id)

      assert MapSet.subset?(MapSet.new([c.named.id, c.legacy.id, c.other_batch.id]), ids)
    end

    test "a template with no batches has none", c do
      empty = insert(:section, type: :blueprint)

      assert %{rows: [], total_count: 0} =
               PaymentCodeBatches.browse_batches({:template, empty.id}, @paging, @newest)

      refute c.template.id == empty.id
    end
  end

  describe "get_batch/2" do
    test "finds a batch of the template and refuses ids of other templates or malformed ids", c do
      assert {:ok, %{id: id, total_codes: 6}} = PaymentCodeBatches.get_batch(c.scope, c.legacy.id)
      assert id == c.legacy.id

      for batch_id <- [c.other_batch.id, "#{c.legacy.id}", 0, -1, nil, 9_223_372_036_854_775_808] do
        assert {:error, :not_found} = PaymentCodeBatches.get_batch(c.scope, batch_id)
      end

      assert {:ok, _} = PaymentCodeBatches.get_batch(:global, c.other_batch.id)
    end

    test "keeps a batch readable after its template and creator are gone", c do
      Repo.update_all(from(b in PaymentCodeBatch, where: b.id == ^c.named.id),
        set: [created_by_author_id: nil]
      )

      assert {:ok, batch} = PaymentCodeBatches.get_batch(c.scope, c.named.id)
      assert PaymentCodeBatches.creator_label(batch) == "Not available"
      assert PaymentCodeBatches.template_label(batch) == "Intro to Gardening"

      assert PaymentCodeBatches.template_label(%{batch | template: nil}) == "Not available"
      assert PaymentCodeBatches.creator_label(%{source: :api, created_by_name: nil}) == "API"
    end
  end

  describe "browse_codes/5" do
    test "derives each status and takes redemptions from the enrollment", c do
      assert {:ok, %{rows: rows, total_count: 6}} =
               PaymentCodeBatches.browse_codes(
                 c.scope,
                 c.legacy.id,
                 %{},
                 @paging,
                 %Sorting{field: :code, direction: :asc}
               )

      by_id = Map.new(rows, &{&1.id, &1})

      assert by_id[c.codes.unused.id].status == :unused
      assert by_id[c.codes.deactivated.id].status == :deactivated
      assert by_id[c.codes.redeemed.id].status == :redeemed
      assert by_id[c.codes.invalidated.id].status == :invalidated
      assert by_id[c.codes.inconsistent.id].status == :inconsistent
      assert by_id[c.codes.transferred.id].status == :redeemed

      assert by_id[c.codes.unused.id].student == nil
      assert by_id[c.codes.unused.id].section == nil
      assert by_id[c.codes.unused.id].code == Payment.to_human_readable(c.codes.unused.code)

      redeemed = by_id[c.codes.redeemed.id]
      assert redeemed.student == %{id: c.student.id, name: "Joe Smith"}
      assert redeemed.section.id == c.course.id
      assert redeemed.section.title == "Coffee 101_CCAC"
      assert redeemed.redeemed_on == c.redeemed_on

      transferred = by_id[c.codes.transferred.id]
      assert transferred.student.id == c.other_student.id
      assert transferred.section.id == c.other_course.id

      codes = Enum.map(rows, & &1.code)
      assert codes == Enum.sort(codes)
    end

    test "sorts and pages the codes", c do
      for field <- PaymentCodeBatches.code_sort_fields(), direction <- [:asc, :desc] do
        assert {:ok, %{rows: rows, total_count: 6}} =
                 PaymentCodeBatches.browse_codes(c.scope, c.legacy.id, %{}, @paging, %Sorting{
                   field: field,
                   direction: direction
                 })

        assert length(rows) == 6
      end

      assert {:ok, %{rows: [first | _]}} =
               PaymentCodeBatches.browse_codes(c.scope, c.legacy.id, %{}, @paging, %Sorting{
                 field: :status,
                 direction: :asc
               })

      assert first.status == :unused

      assert {:ok, %{rows: [_, _], total_count: 6}} =
               PaymentCodeBatches.browse_codes(
                 c.scope,
                 c.legacy.id,
                 %{},
                 %Paging{offset: 4, limit: 20},
                 %Sorting{field: :code, direction: :asc}
               )
    end

    test "refuses a batch of another template", c do
      assert {:error, :not_found} =
               PaymentCodeBatches.browse_codes(c.scope, c.other_batch.id, %{}, @paging, @newest)
    end

    test "returns the batch summary with the page, and its total as the count", c do
      assert {:ok, %{batch: batch, rows: [_, _], total_count: 6}} =
               PaymentCodeBatches.browse_codes(
                 c.scope,
                 c.legacy.id,
                 %{},
                 %Paging{offset: 0, limit: 2},
                 %Sorting{field: :code, direction: :asc}
               )

      assert batch.id == c.legacy.id
      assert batch.total_codes == 6
    end

    test "sorts students by the name it shows", c do
      # Shown as the full name, because the family name is missing.
      only_given = insert(:user, name: "Aaron Full", given_name: "Zoe", family_name: nil)
      both = insert(:user, name: "Zed", given_name: "Mia", family_name: "Chen")
      batch = legacy_batch(c.template)
      [first, second] = insert_codes(batch, c.template.id, 2)

      redeem!(first, insert(:enrollment, section: c.course, user: both), c.redeemed_on)
      redeem!(second, insert(:enrollment, section: c.course, user: only_given), c.redeemed_on)

      assert {:ok, %{rows: rows}} =
               PaymentCodeBatches.browse_codes(c.scope, batch.id, %{}, @paging, %Sorting{
                 field: :redeemed_by,
                 direction: :asc
               })

      assert Enum.map(rows, & &1.student.name) == ["Aaron Full", "Mia Chen"]
    end
  end

  describe "creator names" do
    test "sort batches by the creator name they show", c do
      # Shown as "Amy Adams" although the full name sorts last.
      amy = insert(:author, name: "Zed", given_name: "Amy", family_name: "Adams")
      # Shown as the full name, because the given name is missing.
      bob = insert(:author, name: "Bob Brown", given_name: nil, family_name: "Brown")
      template = insert(:section, type: :blueprint, amount: Money.new(1, "USD"))

      for author <- [bob, amy] do
        Paywall.create_named_payment_code_batch(
          {:template, template.id},
          %{"quantity" => "1", "name" => "By #{author.id}"},
          author,
          Ecto.UUID.generate()
        )
      end

      assert %{rows: rows} =
               PaymentCodeBatches.browse_batches({:template, template.id}, @paging, %Sorting{
                 field: :created_by,
                 direction: :asc
               })

      assert Enum.map(rows, & &1.created_by_name) == ["Amy Adams", "Bob Brown"]
      refute c.admin.id in [amy.id, bob.id]
    end
  end

  describe "stream_export/4" do
    test "streams every code of a batch larger than the creation limit, page after page", c do
      big = legacy_batch(c.template)
      inserted = insert_codes(big, c.template.id, 2_600)

      {micros, {:ok, exported}} =
        :timer.tc(fn ->
          PaymentCodeBatches.stream_export(c.scope, big.id, %{}, fn batch, codes ->
            assert batch.id == big.id
            Enum.map(codes, & &1.id)
          end)
        end)

      assert exported == inserted |> Enum.map(& &1.id) |> Enum.sort()
      assert micros < 30_000_000
    end

    test "does not export a batch of another template", c do
      assert {:error, :not_found} =
               PaymentCodeBatches.stream_export(c.scope, c.other_batch.id, %{}, fn _, _ ->
                 flunk("must not export")
               end)
    end
  end

  describe "write_csv/3" do
    setup c do
      {:ok, batch} = PaymentCodeBatches.get_batch(c.scope, c.legacy.id)

      code = %{
        code: "ABC-DEF",
        status: :unused,
        amount: nil,
        redeemed_on: nil,
        student: nil,
        section: nil
      }

      %{batch: batch, code: code}
    end

    test "writes the header row and one row per code", %{batch: batch, code: code} do
      path = Path.join(System.tmp_dir!(), "codes-#{System.unique_integer([:positive])}.csv")
      on_exit(fn -> File.rm(path) end)

      assert {:ok, 2} = PaymentCodeBatches.write_csv(path, batch, [code, code])
      assert [_header, _first, _second] = path |> File.read!() |> String.split("\r\n", trim: true)
    end

    test "returns the error when the file cannot be created", %{batch: batch, code: code} do
      path = Path.join(["/nonexistent-#{System.unique_integer([:positive])}", "codes.csv"])

      assert {:error, :enoent} = PaymentCodeBatches.write_csv(path, batch, [code])
    end

    # Every write to /dev/full fails with "no space left on device"; macOS has no /dev/full.
    @tag skip: if(File.exists?("/dev/full"), do: false, else: "this system has no /dev/full")
    test "returns the error when the file cannot be written", %{batch: batch, code: code} do
      assert {:error, :enospc} = PaymentCodeBatches.write_csv("/dev/full", batch, [code])
    end
  end

  describe "csv_row/2" do
    test "writes redemption details, unavailable metadata and code values", c do
      {:ok, rows} =
        PaymentCodeBatches.stream_export(c.scope, c.legacy.id, %{}, fn batch, codes ->
          Map.new(codes, &{&1.id, PaymentCodeBatches.csv_row(batch, &1)})
        end)

      assert rows[c.codes.redeemed.id] == [
               Payment.to_human_readable(c.codes.redeemed.code),
               "Redeemed",
               "Intro to Gardening",
               Integer.to_string(c.legacy.id),
               "Legacy Codes",
               "Not available",
               "Not available",
               "100",
               "USD",
               "Joe Smith",
               "2026-08-27T15:00:00Z",
               "Coffee 101_CCAC"
             ]

      assert [_, "Unused", _, _, _, _, _, _, _, "", "", ""] = rows[c.codes.unused.id]
      assert [_, "Deactivated" | _] = rows[c.codes.deactivated.id]
      assert [_, "Invalidated" | _] = rows[c.codes.invalidated.id]
      assert [_, "Inconsistent" | _] = rows[c.codes.inconsistent.id]

      assert length(PaymentCodeBatches.csv_headers()) == 12
    end

    test "keeps spreadsheets from reading text as formulas" do
      batch = %{
        id: 1,
        name: "=HYPERLINK(\"http://x\")",
        source: :admin,
        created_at: ~U[2026-01-02 03:04:05Z],
        created_by_name: "@admin",
        template: %{title: " +template"}
      }

      code = %{
        code: "ABC-DEF",
        status: :redeemed,
        amount: Money.new(10, "USD"),
        redeemed_on: nil,
        student: %{name: "-Joe"},
        section: %{title: "\tCourse"}
      }

      assert [
               "ABC-DEF",
               "Redeemed",
               "' +template",
               "1",
               "'=HYPERLINK(\"http://x\")",
               "2026-01-02T03:04:05Z",
               "'@admin",
               "10",
               "USD",
               "'-Joe",
               "",
               "'\tCourse"
             ] = PaymentCodeBatches.csv_row(batch, code)
    end
  end
end
