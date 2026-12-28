defmodule Oli.Delivery.Paywall.NamedPaymentCodeBatchTest do
  use Oli.DataCase

  import Ecto.Query
  import Oli.Factory

  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.{Payment, PaymentCodeBatch}

  setup do
    template =
      insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(100, "USD"))

    %{template: template, admin: insert(:author), scope: {:template, template.id}}
  end

  defp create(scope, attrs, admin, request_id \\ Ecto.UUID.generate()),
    do: Paywall.create_named_payment_code_batch(scope, attrs, admin, request_id)

  defp batches(template),
    do: Repo.all(from b in PaymentCodeBatch, where: b.section_id == ^template.id)

  defp code_count(batch_id),
    do: Repo.aggregate(from(p in Payment, where: p.payment_code_batch_id == ^batch_id), :count)

  defp errors_on_field(changeset, field),
    do: for({^field, {message, _}} <- changeset.errors, do: message)

  describe "create_named_payment_code_batch/4" do
    test "stores one named batch with exactly the requested unique codes, made by the admin",
         %{template: template, admin: admin, scope: scope} do
      request_id = Ecto.UUID.generate()

      assert {:ok, %{batch: batch, code_count: 25}} =
               create(
                 scope,
                 %{"quantity" => "25", "name" => "  Fall 2026 Bookstore  "},
                 admin,
                 request_id
               )

      assert %PaymentCodeBatch{source: :admin, name: "Fall 2026 Bookstore"} = batch
      assert batch.section_id == template.id
      assert batch.created_by_author_id == admin.id
      assert batch.request_id == request_id
      assert %DateTime{} = batch.created_at

      codes =
        Repo.all(from p in Payment, where: p.payment_code_batch_id == ^batch.id)

      assert length(codes) == 25
      assert codes |> Enum.map(& &1.code) |> Enum.uniq() |> length() == 25

      for code <- codes do
        assert %Payment{type: :deferred, code_enabled: true} = code
        assert code.section_id == template.id
        assert code.amount == template.amount
      end
    end

    test "accepts the boundaries 1 and 2,500", %{template: template, admin: admin, scope: scope} do
      assert {:ok, %{batch: one, code_count: 1}} =
               create(scope, %{"quantity" => "1", "name" => "One"}, admin)

      {micros, result} =
        :timer.tc(fn -> create(scope, %{quantity: 2_500, name: "Largest"}, admin) end)

      assert {:ok, %{batch: largest, code_count: 2_500}} = result
      assert code_count(one.id) == 1
      assert code_count(largest.id) == 2_500
      assert length(batches(template)) == 2
      # Generating the largest batch is a single transaction and stays well under the
      # LiveView's patience; this bounds a regression rather than benchmarking.
      assert micros < 30_000_000
    end

    test "allows duplicate names as distinct batches", %{
      template: template,
      admin: admin,
      scope: scope
    } do
      assert {:ok, %{batch: first}} = create(scope, %{"quantity" => "2", "name" => "Same"}, admin)

      assert {:ok, %{batch: second}} =
               create(scope, %{"quantity" => "2", "name" => "Same"}, admin)

      assert first.id != second.id
      assert template |> batches() |> Enum.map(& &1.name) == ["Same", "Same"]
    end

    test "rejects missing, non-integer and out-of-range quantities without creating anything",
         %{template: template, admin: admin, scope: scope} do
      for quantity <- ["", "   ", nil] do
        assert {:error, %Ecto.Changeset{} = changeset} =
                 create(scope, %{"quantity" => quantity, "name" => "Name"}, admin)

        assert errors_on_field(changeset, :quantity) == ["Enter the number of codes to generate."]
      end

      for quantity <- ["0", "-1", "2501", "1.5", "abc", "1e3", 0, -5, 2_501, 1.5, [1]] do
        assert {:error, %Ecto.Changeset{} = changeset} =
                 create(scope, %{"quantity" => quantity, "name" => "Name"}, admin)

        assert errors_on_field(changeset, :quantity) == [
                 "Enter a whole number between 1 and 2,500."
               ]
      end

      assert batches(template) == []
    end

    test "rejects missing, whitespace-only and over-long names", %{
      template: template,
      admin: admin,
      scope: scope
    } do
      for name <- [nil, "", "    "] do
        assert {:error, changeset} = create(scope, %{"quantity" => "3", "name" => name}, admin)
        assert errors_on_field(changeset, :name) == ["Enter a batch name."]
      end

      assert {:error, changeset} =
               create(scope, %{"quantity" => "3", "name" => String.duplicate("é", 256)}, admin)

      assert errors_on_field(changeset, :name) ==
               ["Enter a batch name of 255 characters or fewer."]

      assert batches(template) == []

      assert {:ok, %{batch: batch}} =
               create(scope, %{"quantity" => "1", "name" => String.duplicate("é", 255)}, admin)

      assert String.length(batch.name) == 255
    end

    test "a retried request returns the batch it already created instead of creating another",
         %{template: template, admin: admin, scope: scope} do
      request_id = Ecto.UUID.generate()
      attrs = %{"quantity" => "4", "name" => "Retried"}

      assert {:ok, %{batch: batch, code_count: 4}} = create(scope, attrs, admin, request_id)
      # The response of the first request was lost; the browser sends the same request again.
      assert {:ok, %{batch: replayed, code_count: 4}} = create(scope, attrs, admin, request_id)

      assert replayed.id == batch.id
      assert [_] = batches(template)
      assert code_count(batch.id) == 4
    end

    test "a request id reused with another admin, template, name or quantity fails", %{
      template: template,
      admin: admin,
      scope: scope
    } do
      request_id = Ecto.UUID.generate()

      assert {:ok, %{batch: batch}} =
               create(scope, %{"quantity" => "2", "name" => "A"}, admin, request_id)

      other_template =
        insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(5, "USD"))

      for {scope, attrs, actor} <- [
            {scope, %{"quantity" => "2", "name" => "A"}, insert(:author)},
            {{:template, other_template.id}, %{"quantity" => "2", "name" => "A"}, admin},
            {scope, %{"quantity" => "2", "name" => "B"}, admin},
            {scope, %{"quantity" => "3", "name" => "A"}, admin}
          ] do
        assert {:error, :request_conflict} = create(scope, attrs, actor, request_id)
      end

      assert [%{id: id}] = batches(template)
      assert id == batch.id
      assert batches(other_template) == []
      assert code_count(batch.id) == 2
    end

    test "rejects a request id that is not a UUID", %{admin: admin, scope: scope} do
      assert {:error, :invalid_request} =
               create(scope, %{"quantity" => "1", "name" => "A"}, admin, "not-a-uuid")
    end

    test "a template that cannot store codes leaves neither a batch nor codes", %{
      admin: admin
    } do
      without_price = insert(:section, type: :blueprint, requires_payment: true, amount: nil)

      archived =
        insert(:section, type: :blueprint, status: :archived, amount: Money.new(1, "USD"))

      course = insert(:section, type: :enrollable, amount: Money.new(1, "USD"))

      assert {:error, %Ecto.Changeset{}} =
               create({:template, without_price.id}, %{"quantity" => "2", "name" => "A"}, admin)

      assert {:error, {:invalid_product}} =
               create({:template, archived.id}, %{"quantity" => "2", "name" => "A"}, admin)

      assert {:error, {:invalid_product}} =
               create({:template, course.id}, %{"quantity" => "2", "name" => "A"}, admin)

      assert {:error, {:invalid_product}} =
               create({:template, -1}, %{"quantity" => "2", "name" => "A"}, admin)

      for section <- [without_price, archived, course] do
        assert batches(section) == []
        assert Repo.all(from p in Payment, where: p.section_id == ^section.id) == []
      end
    end

    test "the legacy creation keeps its 500-code limit", %{template: template} do
      assert {:error, {:invalid_batch_size}} =
               Paywall.create_payment_code_batch(template.slug, 501)

      assert {:error, {:invalid_batch_size}} = Paywall.create_payment_codes(template.slug, 2_500)
      assert {:ok, codes} = Paywall.create_payment_codes(template.slug, 500)
      assert length(codes) == 500
    end
  end

  describe "change_named_code_batch/1" do
    test "keeps the entered values and casts a valid quantity" do
      changeset = Paywall.change_named_code_batch(%{"quantity" => " 12 ", "name" => " A "})

      assert changeset.valid?
      assert Ecto.Changeset.get_change(changeset, :quantity) == 12
      assert Ecto.Changeset.get_change(changeset, :name) == "A"
      assert changeset.params == %{"quantity" => " 12 ", "name" => " A "}
    end

    test "reports both fields when both are missing" do
      changeset = Paywall.change_named_code_batch(%{})

      refute changeset.valid?
      assert errors_on_field(changeset, :quantity) == ["Enter the number of codes to generate."]
      assert errors_on_field(changeset, :name) == ["Enter a batch name."]
    end
  end
end
