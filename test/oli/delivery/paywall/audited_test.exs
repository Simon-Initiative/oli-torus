defmodule Oli.Delivery.Paywall.AuditedTest do
  use Oli.DataCase

  import Oli.Factory

  alias Oli.Delivery.Paywall.{Audited, Discount}

  setup do
    institution = insert(:institution)
    project = insert(:project)
    product = insert(:section, type: :blueprint, base_project: project)

    %{institution: institution, product: product}
  end

  describe "save_discount/3" do
    test "creates a product discount and records only the fields it sets", ctx do
      assert {:ok, %Discount{} = discount} =
               Audited.save_discount(audit_context(), {:product, ctx.product}, %{
                 "institution_id" => "#{ctx.institution.id}",
                 "type" => "percentage",
                 "percentage" => "15",
                 "bypass_paywall" => false
               })

      assert {discount.section_id, discount.institution_id} ==
               {ctx.product.id, ctx.institution.id}

      event =
        assert_audited(:discount_changed, entity_type: :discount, entity_id: "#{discount.id}")

      assert {event.section_id, event.institution_id, event.project_id} ==
               {ctx.product.id, ctx.institution.id, ctx.product.base_project_id}

      assert event.event_key == "discount:#{discount.id}:changed"

      assert event.changes == %{
               "type" => %{"operation" => "set", "after" => "percentage"},
               "percentage" => %{"operation" => "set", "after" => 15.0},
               "bypass_paywall" => %{"operation" => "set", "after" => false}
             }
    end

    test "updates the product's discount for that institution with the amount and currency",
         ctx do
      discount = insert(:discount, section: ctx.product, institution: ctx.institution)

      assert {:ok, updated} =
               Audited.save_discount(audit_context(), {:product, ctx.product}, %{
                 institution_id: ctx.institution.id,
                 type: :fixed_amount,
                 amount: Money.new(:USD, "25"),
                 percentage: nil
               })

      assert updated.id == discount.id

      assert assert_audited(:discount_changed).changes == %{
               "type" => %{
                 "operation" => "set",
                 "before" => "percentage",
                 "after" => "fixed_amount"
               },
               "percentage" => %{"operation" => "set", "before" => 10.0, "after" => nil},
               "amount" => %{
                 "operation" => "set",
                 "before" => nil,
                 "after" => "25",
                 "currency" => "USD"
               }
             }
    end

    test "a save that changes nothing records nothing", ctx do
      insert(:discount, section: ctx.product, institution: ctx.institution)

      assert {:ok, _} =
               Audited.save_discount(audit_context(), {:product, ctx.product}, %{
                 institution_id: ctx.institution.id,
                 type: :percentage,
                 percentage: 10
               })

      assert audit_events(:discount_changed) == []
    end

    test "saves the institution's discount for all its products", ctx do
      assert {:ok, %Discount{section_id: nil} = discount} =
               Audited.save_discount(audit_context(), {:institution, ctx.institution}, %{
                 type: :percentage,
                 percentage: 20,
                 institution_id: insert(:institution).id
               })

      assert discount.institution_id == ctx.institution.id

      event = assert_audited(:discount_changed, entity_id: "#{discount.id}")
      assert {event.institution_id, event.section_id} == {ctx.institution.id, nil}
    end

    test "invalid data and a section that is not a product change nothing", ctx do
      assert {:error, %Ecto.Changeset{}} =
               Audited.save_discount(audit_context(), {:product, ctx.product}, %{
                 institution_id: ctx.institution.id,
                 type: :fixed_amount
               })

      assert {:error, :invalid_request} =
               Audited.save_discount(
                 audit_context(),
                 {:product, insert(:section, type: :enrollable)},
                 %{
                   institution_id: ctx.institution.id,
                   type: :percentage,
                   percentage: 10
                 }
               )

      assert Repo.all(Discount) == []
      assert audit_events(:discount_changed) == []
    end

    test "nothing is saved with an invalid context", ctx do
      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.save_discount(
                 invalid_audit_context(audit_context()),
                 {:product, ctx.product},
                 %{institution_id: ctx.institution.id, type: :percentage, percentage: 10}
               )

      assert Repo.all(Discount) == []
    end
  end

  describe "delete_discount/3" do
    test "deletes the product's discount and records the fields it had", ctx do
      discount = insert(:discount, section: ctx.product, institution: ctx.institution)

      assert {:ok, _} =
               Audited.delete_discount(audit_context(), {:product, ctx.product}, discount.id)

      refute Repo.get(Discount, discount.id)

      assert assert_audited(:discount_changed, entity_id: "#{discount.id}").changes == %{
               "type" => %{"operation" => "set", "before" => "percentage"},
               "percentage" => %{"operation" => "set", "before" => 10.0},
               "bypass_paywall" => %{"operation" => "set", "before" => false}
             }
    end

    test "a discount of another product or of the institution is not found", ctx do
      other = insert(:discount, section: insert(:section, type: :blueprint))
      wide = insert(:discount, section: nil, institution: ctx.institution)

      assert {:error, :not_found} =
               Audited.delete_discount(audit_context(), {:product, ctx.product}, other.id)

      assert {:error, :not_found} =
               Audited.delete_discount(audit_context(), {:product, ctx.product}, wide.id)

      assert {:error, :not_found} =
               Audited.delete_discount(
                 audit_context(),
                 {:institution, insert(:institution)},
                 wide.id
               )

      assert Repo.get(Discount, other.id) && Repo.get(Discount, wide.id)
      assert audit_events(:discount_changed) == []
    end

    test "deletes the institution's discount", ctx do
      wide = insert(:discount, section: nil, institution: ctx.institution)

      assert {:ok, _} =
               Audited.delete_discount(audit_context(), {:institution, ctx.institution}, wide.id)

      refute Repo.get(Discount, wide.id)

      assert_audited(:discount_changed,
        entity_id: "#{wide.id}",
        institution_id: ctx.institution.id
      )
    end

    test "nothing is deleted with an invalid context", ctx do
      discount = insert(:discount, section: ctx.product, institution: ctx.institution)

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.delete_discount(
                 invalid_audit_context(audit_context()),
                 {:product, ctx.product},
                 discount.id
               )

      assert Repo.get(Discount, discount.id)
    end
  end
end
