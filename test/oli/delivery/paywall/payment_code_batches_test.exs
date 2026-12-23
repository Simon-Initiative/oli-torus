defmodule Oli.Delivery.Paywall.PaymentCodeBatchesTest do
  use Oli.DataCase

  import Ecto.Query
  import Oli.Factory

  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.{Payment, PaymentCodeBatch, PaymentCodeBatches}
  alias Oli.Repo.{Paging, Sorting}

  @paging %Paging{offset: 0, limit: 20}
  @newest %Sorting{field: :created_at, direction: :desc}
  @by_code %Sorting{field: :code, direction: :asc}

  setup [:setup_tags]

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

  defp insert_code_values(batch, section_id, encoded_codes) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    entries =
      for encoded <- encoded_codes do
        %{
          type: :deferred,
          code: Base32Crockford.decode!(encoded),
          generation_date: now,
          amount: Money.new(100, "USD"),
          section_id: section_id,
          payment_code_batch_id: batch.id,
          inserted_at: now,
          updated_at: now
        }
      end

    {_, codes} = Repo.insert_all(Payment, entries, returning: true)
    codes
  end

  # `count` known codes: `prefix` followed by a number, such as AB000001. Search fixtures use them
  # instead of random codes, which could hold the searched text and change the expected matches.
  defp fixed_codes(prefix, count) do
    for n <- 1..count,
        do: prefix <> String.pad_leading(Integer.to_string(n), 8 - byte_size(prefix), "0")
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

  describe "browse_batches/4" do
    test "lists only the template's batches, newest first, with counts and metadata", c do
      assert %{rows: [named, legacy], total_count: 2} =
               PaymentCodeBatches.browse_batches(c.scope, %{}, @paging, @newest)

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

      assert %{rows: rows} = PaymentCodeBatches.browse_batches(c.scope, %{}, @paging, by_name)
      assert Enum.map(rows, & &1.name) == ["Duquesne Bookstore", "Legacy Codes"]

      for field <- PaymentCodeBatches.batch_sort_fields(), direction <- [:asc, :desc] do
        assert %{rows: rows, total_count: 2} =
                 PaymentCodeBatches.browse_batches(c.scope, %{}, @paging, %Sorting{
                   field: field,
                   direction: direction
                 })

        assert length(rows) == 2
      end

      # Unknown creation times sort last in both directions.
      oldest_first = %Sorting{field: :created_at, direction: :asc}

      assert %{rows: [%{id: named_id}, %{id: legacy_id}]} =
               PaymentCodeBatches.browse_batches(c.scope, %{}, @paging, oldest_first)

      assert {named_id, legacy_id} == {c.named.id, c.legacy.id}

      assert %{rows: [second], total_count: 2} =
               PaymentCodeBatches.browse_batches(
                 c.scope,
                 %{},
                 %Paging{offset: 1, limit: 1},
                 @newest
               )

      assert second.id == c.legacy.id
    end

    test "the global scope lists the batches of every template", c do
      assert %{rows: rows} =
               PaymentCodeBatches.browse_batches(
                 :global,
                 %{},
                 %Paging{offset: 0, limit: 1_000},
                 @newest
               )

      ids = MapSet.new(rows, & &1.id)

      assert MapSet.subset?(MapSet.new([c.named.id, c.legacy.id, c.other_batch.id]), ids)
    end

    test "a template with no batches has none", c do
      empty = insert(:section, type: :blueprint)

      assert %{rows: [], total_count: 0} =
               PaymentCodeBatches.browse_batches({:template, empty.id}, %{}, @paging, @newest)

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
               PaymentCodeBatches.browse_batches({:template, template.id}, %{}, @paging, %Sorting{
                 field: :created_by,
                 direction: :asc
               })

      assert Enum.map(rows, & &1.created_by_name) == ["Amy Adams", "Bob Brown"]
      refute c.admin.id in [amy.id, bob.id]
    end
  end

  describe "stream_export/4" do
    @describetag isolation: "repeatable read"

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

    test "the scoped cursor excludes a batch moved by the export transaction itself" do
      project = insert(:project, allow_transfer_payment_codes: true)

      [source, target] =
        insert_list(2, :section, type: :blueprint, base_project: project, requires_payment: true)

      batch = legacy_batch(source)
      [match, _other] = insert_code_values(batch, source.id, ["QP92QTAA", "ZA11MKTR"])

      assert {:ok, exported} =
               PaymentCodeBatches.stream_export(
                 {:template, source.id},
                 batch.id,
                 %{text_search: "qp92qt"},
                 fn _batch, codes ->
                   assert {:ok, _moved} =
                            Paywall.transfer_payment_codes(source.id, target.id, project.id)

                   Enum.map(codes, & &1.id)
                 end
               )

      assert Repo.get!(PaymentCodeBatch, batch.id).section_id == target.id
      assert exported == []

      assert {:ok, [id]} =
               PaymentCodeBatches.stream_export(
                 {:template, target.id},
                 batch.id,
                 %{text_search: "qp92qt"},
                 fn _, codes ->
                   Enum.map(codes, & &1.id)
                 end
               )

      assert id == match.id
    end

    test "does not export a batch of another template", c do
      assert {:error, :not_found} =
               PaymentCodeBatches.stream_export(c.scope, c.other_batch.id, %{}, fn _, _ ->
                 flunk("must not export")
               end)
    end
  end

  describe "search_criteria/1" do
    test "keeps the trimmed text, at most 255 characters, and nothing when blank" do
      assert PaymentCodeBatches.search_criteria("  quokka  ") == %{text_search: "quokka"}

      assert PaymentCodeBatches.search_criteria(String.duplicate("a", 300)) ==
               %{text_search: String.duplicate("a", 255)}

      for blank <- ["", "   ", nil, 42, %{"x" => "y"}] do
        assert PaymentCodeBatches.search_criteria(blank) == %{}
      end
    end

    test "trims a text cut at a space, so its own text gives the same criteria" do
      kept = String.duplicate("a", 254)

      for typed <- [kept <> " more words", kept <> "  \t more", " " <> kept <> " more"] do
        assert %{text_search: text} = criteria = PaymentCodeBatches.search_criteria(typed)
        assert text == kept
        assert PaymentCodeBatches.search_criteria(text) == criteria
      end
    end
  end

  describe "code_query/1" do
    test "normalizes like code redemption and gives nil when no code can match" do
      assert PaymentCodeBatches.code_query("h7k4-92qt") == "H7K492QT"
      assert PaymentCodeBatches.code_query("92QT") == "92QT"
      assert PaymentCodeBatches.code_query("aolb") == "A01B"
      assert PaymentCodeBatches.code_query("AOIB") == "A01B"

      for no_code <- ["fall 2026", "%", "_", "\\", "U", "", "-", "92 QT"] do
        assert PaymentCodeBatches.code_query(no_code) == nil
      end
    end
  end

  describe "browse_batches/4 with a text search" do
    # A template of its own: the common setup's codes are random and could hold the search text.
    setup c do
      template = insert(:section, type: :blueprint, requires_payment: true)

      zephyr = insert(:payment_code_batch, section: template, name: "Zephyr Bookstore 2026")

      [matching_redeemed, _, _] =
        insert_code_values(zephyr, template.id, ["H7K492QT", "AB92QTCD", "XY92QTZW"])

      [other_redeemed, _] = insert_code_values(zephyr, template.id, fixed_codes("KM", 2))

      for code <- [matching_redeemed, other_redeemed] do
        redeem!(code, insert(:enrollment, section: c.course, user: insert(:user)), c.redeemed_on)
      end

      quokka = insert(:payment_code_batch, section: template, name: "Quokka Pilot")
      insert_code_values(quokka, template.id, fixed_codes("PN", 2))

      name_only = insert(:payment_code_batch, section: template, name: "Spring 92QT trial")
      insert_code_values(name_only, template.id, fixed_codes("RT", 1))

      # An enrollment transfer moved this code's payment to a course section; the batch still
      # belongs to the template.
      moved = insert(:payment_code_batch, section: template, name: "Moved payment")
      insert_code_values(moved, c.course.id, ["RS92QTVW"])

      foreign = insert(:payment_code_batch, section: c.other_template, name: "Foreign 92QT")
      insert_code_values(foreign, c.other_template.id, ["MN92QTPQ"])

      %{
        search_template: template,
        search_scope: {:template, template.id},
        zephyr: zephyr,
        quokka: quokka,
        name_only: name_only,
        moved: moved,
        foreign: foreign
      }
    end

    defp search(c, text),
      do:
        PaymentCodeBatches.browse_batches(
          c.search_scope,
          PaymentCodeBatches.search_criteria(text),
          @paging,
          %Sorting{field: :name, direction: :asc}
        )

    test "finds batches by name only, without a code count", c do
      assert %{rows: [row], total_count: 1} = search(c, "quokka")
      assert row.id == c.quokka.id
      assert row.matching_codes == 0
    end

    test "finds batches by code once each, within the template, with their matching count", c do
      assert %{rows: rows, total_count: 3} = search(c, "92qt")

      assert Enum.map(rows, &{&1.id, &1.matching_codes}) == [
               {c.moved.id, 1},
               {c.name_only.id, 0},
               {c.zephyr.id, 3}
             ]

      refute c.foreign.id in Enum.map(rows, & &1.id)
    end

    test "keeps the counts of the whole batch", c do
      assert %{rows: all} =
               PaymentCodeBatches.browse_batches(c.search_scope, %{}, @paging, @newest)

      unfiltered = Enum.find(all, &(&1.id == c.zephyr.id))

      assert {unfiltered.total_codes, unfiltered.redeemed_count, unfiltered.unused_count} ==
               {5, 2, 3}

      assert %{rows: rows} = search(c, "92qt")
      matched = Enum.find(rows, &(&1.id == c.zephyr.id))

      assert {matched.total_codes, matched.redeemed_count, matched.unused_count} == {5, 2, 3}
    end

    test "matches codes regardless of case and separators", c do
      for text <- ["h7k4-92qt", "H7K492QT", "  h7k4-92QT "] do
        assert %{rows: [row], total_count: 1} = search(c, text)
        assert {row.id, row.matching_codes} == {c.zephyr.id, 1}
      end

      assert %{rows: [], total_count: 0} = search(c, "h7k4 92qt")
    end

    test "finds codes by one or two characters as by longer text, with their counts" do
      template = insert(:section, type: :blueprint, requires_payment: true)
      batch = insert(:payment_code_batch, section: template, name: "Short")
      insert_code_values(batch, template.id, ["H7K592QT", "AB92QTCE", "XYZWXYZW"])
      scope = {:template, template.id}

      # One and two characters take the query form that the trigram index does not serve.
      for {text, matching} <- [
            {"q", 2},
            {"9", 2},
            {"92", 2},
            {"92q", 2},
            {"zw", 1},
            {"h", 1},
            {"zwx", 1},
            {"1", 0}
          ] do
        criteria = PaymentCodeBatches.search_criteria(text)

        case matching do
          0 ->
            assert %{rows: [], total_count: 0} =
                     PaymentCodeBatches.browse_batches(scope, criteria, @paging, @newest)

          _ ->
            assert %{rows: [row], total_count: 1} =
                     PaymentCodeBatches.browse_batches(scope, criteria, @paging, @newest)

            assert {row.id, row.matching_codes} == {batch.id, matching}
        end

        assert {:ok, %{rows: rows, total_count: ^matching}} =
                 PaymentCodeBatches.browse_codes(scope, batch.id, criteria, @paging, @by_code)

        assert length(rows) == matching
      end
    end

    test "gives the matching counts of the batches on a later page", c do
      many =
        for n <- 1..3 do
          batch = insert(:payment_code_batch, section: c.search_template, name: "Page #{n}")
          insert_code_values(batch, c.search_template.id, ["QQ#{n}Q92QT"])
          batch
        end

      criteria = PaymentCodeBatches.search_criteria("92qt")
      sorting = %Sorting{field: :name, direction: :asc}
      second = %Paging{offset: 2, limit: 2}

      assert %{rows: rows, total_count: 6} =
               PaymentCodeBatches.browse_batches(c.search_scope, criteria, second, sorting)

      # Sorted by name: Moved payment, Page 1, Page 2, Page 3, Spring 92QT trial, Zephyr...
      assert Enum.map(rows, &{&1.id, &1.matching_codes}) == [
               {Enum.at(many, 1).id, 1},
               {Enum.at(many, 2).id, 1}
             ]
    end

    test "reads O as zero and I or L as one in a code", c do
      aliased = insert(:payment_code_batch, section: c.search_template, name: "Aliases")
      insert_code_values(aliased, c.search_template.id, ["A01BCDEF"])

      for text <- ["aolb", "AOIB", "a01b"] do
        assert %{rows: [row]} = search(c, text)
        assert row.id == aliased.id
      end
    end

    test "treats %, _ and backslash as text", c do
      underscore = insert(:payment_code_batch, section: c.search_template, name: "50%_off")
      any_char = insert(:payment_code_batch, section: c.search_template, name: "50%Xoff")
      backslash = insert(:payment_code_batch, section: c.search_template, name: "back\\slash")
      ids = fn %{rows: rows} -> MapSet.new(rows, & &1.id) end

      assert ids.(search(c, "%_")) == MapSet.new([underscore.id])
      assert ids.(search(c, "%")) == MapSet.new([underscore.id, any_char.id])
      assert ids.(search(c, "\\")) == MapSet.new([backslash.id])
    end
  end

  describe "browse_codes/5 with a text search" do
    setup c do
      batch = insert(:payment_code_batch, section: c.template, name: "Twenty five")
      insert_code_values(batch, c.template.id, fixed_codes("AB", 24))
      # Sorts after the other 24 codes, on the second page of 20.
      [match] = insert_code_values(batch, c.template.id, ["ZZ92QTZZ"])
      %{batch: batch, match: match}
    end

    test "returns the matching codes of the whole batch and their count", c do
      assert {:ok, %{rows: page_one}} =
               PaymentCodeBatches.browse_codes(c.scope, c.batch.id, %{}, @paging, %Sorting{
                 field: :code,
                 direction: :asc
               })

      refute c.match.id in Enum.map(page_one, & &1.id)

      assert {:ok, %{batch: batch, rows: [row], total_count: 1}} =
               PaymentCodeBatches.browse_codes(
                 c.scope,
                 c.batch.id,
                 PaymentCodeBatches.search_criteria("92-qt"),
                 @paging,
                 %Sorting{field: :code, direction: :asc}
               )

      assert row.id == c.match.id
      assert batch.total_codes == 25
    end

    test "matches nothing for text that cannot be a code", c do
      assert {:ok, %{rows: [], total_count: 0}} =
               PaymentCodeBatches.browse_codes(
                 c.scope,
                 c.batch.id,
                 PaymentCodeBatches.search_criteria("Twenty five"),
                 @paging,
                 %Sorting{field: :code, direction: :asc}
               )
    end

    test "a batch's matching count is the number of codes its detail shows" do
      template = insert(:section, type: :blueprint, requires_payment: true)
      scope = {:template, template.id}
      batch = insert(:payment_code_batch, section: template, name: "Counted")
      insert_code_values(batch, template.id, fixed_codes("HJ", 4))
      insert_code_values(batch, template.id, ["KM92QTAA", "KM92QTBB"])
      criteria = PaymentCodeBatches.search_criteria("92QT")

      assert %{rows: [summary]} =
               PaymentCodeBatches.browse_batches(scope, criteria, @paging, @newest)

      assert {:ok, %{total_count: total_count}} =
               PaymentCodeBatches.browse_codes(scope, batch.id, criteria, @paging, @newest)

      assert {summary.id, summary.matching_codes, total_count} == {batch.id, 2, 2}
    end
  end

  describe "stream_export/4 with a text search" do
    @describetag isolation: "repeatable read"

    test "exports exactly the codes the detail shows, on every page", c do
      batch = insert(:payment_code_batch, section: c.template, name: "Export")
      insert_code_values(batch, c.template.id, fixed_codes("CE", 30))
      matches = insert_code_values(batch, c.template.id, ["CD92QTAA", "CD92QTBB", "CD92QTCC"])
      criteria = PaymentCodeBatches.search_criteria("cd92qt")

      assert {:ok, %{rows: shown}} =
               PaymentCodeBatches.browse_codes(
                 c.scope,
                 batch.id,
                 criteria,
                 %Paging{
                   offset: 0,
                   limit: 1
                 },
                 %Sorting{field: :code, direction: :asc}
               )

      assert length(shown) == 1

      assert {:ok, exported} =
               PaymentCodeBatches.stream_export(c.scope, batch.id, criteria, fn _batch, codes ->
                 Enum.map(codes, & &1.id)
               end)

      assert Enum.sort(exported) == matches |> Enum.map(& &1.id) |> Enum.sort()
    end

    test "searching and exporting change no payment", c do
      snapshot = fn ->
        from(p in Payment,
          where: p.payment_code_batch_id == ^c.legacy.id,
          order_by: p.id,
          select:
            {p.id, p.type, p.code_enabled, p.enrollment_id, p.application_date, p.section_id}
        )
        |> Repo.all()
      end

      matches = insert_code_values(c.legacy, c.template.id, ["QA77KMAA", "QA77KMBB"])
      match_ids = matches |> Enum.map(& &1.id) |> Enum.sort()
      before = snapshot.()
      criteria = PaymentCodeBatches.search_criteria("qa77km")

      assert %{rows: [%{matching_codes: 2}]} =
               PaymentCodeBatches.browse_batches(c.scope, criteria, @paging, @newest)

      assert {:ok, %{rows: rows}} =
               PaymentCodeBatches.browse_codes(c.scope, c.legacy.id, criteria, @paging, @newest)

      assert rows |> Enum.map(& &1.id) |> Enum.sort() == match_ids

      assert {:ok, exported} =
               PaymentCodeBatches.stream_export(c.scope, c.legacy.id, criteria, fn _, codes ->
                 codes |> Enum.map(& &1.id) |> Enum.sort()
               end)

      assert exported == match_ids
      assert snapshot.() == before
      assert length(before) == 8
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
    @tag isolation: "repeatable read"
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
