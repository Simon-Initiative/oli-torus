defmodule Oli.Delivery.Paywall.AuditedTest do
  use Oli.DataCase

  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Auditing.Context
  alias Oli.Delivery.Paywall.{Audited, Discount, Payment}
  alias Oli.Delivery.Sections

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

  describe "generate_payment_codes/4" do
    setup %{product: product} do
      stub_real_current_time()

      product =
        Repo.update!(change(product, status: :active, amount: Money.new(:USD, "20")))

      %{product: product}
    end

    test "creates the codes and records only how many", %{product: product} do
      assert {:ok, payments} = Audited.generate_payment_codes(audit_context(), product.slug, 3)
      assert length(payments) == 3
      assert Enum.all?(payments, &(&1.type == :deferred and &1.section_id == product.id))

      event = assert_audited(:payment_codes_generated, entity_type: :payment_code_batch)
      assert {event.section_id, event.project_id} == {product.id, product.base_project_id}
      assert event.details == %{"code_count" => 3}
      assert event.refs == []

      stored = inspect(stored_audit_fields(event))

      for payment <- payments do
        refute stored =~ to_string(payment.code)
        refute stored =~ Payment.to_human_readable(payment.code)
      end
    end

    test "an API client records the key it used, without the key", %{product: product} do
      {:ok, key} = Oli.Interop.Audited.create_key(audit_context(), "the-secret-key", "Bookstore")
      context = Context.for_system(:api_client, source: :api)

      assert {:ok, _payments} =
               Audited.generate_payment_codes(context, product.slug, 2, api_key: key)

      event = assert_audited(:payment_codes_generated, actor: {:system, :api_client})

      assert event.refs == [
               %{
                 "role" => "credential",
                 "type" => "api_key",
                 "id" => key.id,
                 "label" => "Bookstore"
               }
             ]

      refute inspect(stored_audit_fields(event)) =~ "the-secret-key"
    end

    test "an invalid batch or product creates nothing", %{product: product} do
      assert {:error, {:invalid_batch_size}} =
               Audited.generate_payment_codes(audit_context(), product.slug, 0)

      assert {:error, {:invalid_batch_size}} =
               Audited.generate_payment_codes(audit_context(), product.slug, 501)

      assert {:error, {:invalid_batch_size}} =
               Audited.generate_payment_codes(audit_context(), product.slug, "10")

      assert {:error, {:invalid_product}} =
               Audited.generate_payment_codes(audit_context(), "no-such-product", 10)

      assert Repo.all(Payment) == []
      assert audit_events(:payment_codes_generated) == []
    end

    test "nothing is created with an invalid context", %{product: product} do
      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.generate_payment_codes(
                 invalid_audit_context(audit_context()),
                 product.slug,
                 2
               )

      assert Repo.all(Payment) == []
    end
  end

  describe "transfer_payment_codes/3" do
    setup %{product: product} do
      target =
        insert(:section,
          type: :blueprint,
          base_project: product.base_project,
          base_project_id: product.base_project_id
        )

      codes = [
        insert(:payment, type: :deferred, section: product, enrollment: nil, code: 123_456_789),
        insert(:payment, type: :deferred, section: product, enrollment: nil, code: 987_654_321)
      ]

      %{target: target, codes: codes}
    end

    test "moves the product's payments and records how many and where", ctx do
      invalidated = insert(:payment, type: :invalidated, section: ctx.product)

      assert {:ok, 3} =
               Audited.transfer_payment_codes(audit_context(), ctx.product, "#{ctx.target.id}")

      assert Enum.all?(
               [invalidated | ctx.codes],
               &(Repo.get!(Payment, &1.id).section_id == ctx.target.id)
             )

      event = assert_audited(:payment_codes_transferred, entity_id: "#{ctx.product.id}")
      assert event.entity_type == :product
      assert event.details == %{"transferred_count" => 3}

      assert event.refs == [
               %{
                 "role" => "destination",
                 "type" => "product",
                 "id" => ctx.target.id,
                 "label" => ctx.target.title
               }
             ]
    end

    test "a product of another project, the product itself, or a section is not found", ctx do
      other_project = insert(:section, type: :blueprint)

      section =
        insert(:section,
          type: :enrollable,
          base_project: ctx.product.base_project,
          base_project_id: ctx.product.base_project_id
        )

      for target_id <- [other_project.id, ctx.product.id, section.id, "x", -1] do
        assert {:error, :not_found} =
                 Audited.transfer_payment_codes(audit_context(), ctx.product, target_id)
      end

      assert Enum.all?(ctx.codes, &(Repo.get!(Payment, &1.id).section_id == ctx.product.id))
      assert audit_events(:payment_codes_transferred) == []
    end

    test "moving no codes records nothing", ctx do
      Repo.delete_all(Payment)

      assert {:ok, 0} =
               Audited.transfer_payment_codes(audit_context(), ctx.product, ctx.target.id)

      assert audit_events(:payment_codes_transferred) == []
    end

    test "nothing moves with an invalid context", ctx do
      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.transfer_payment_codes(
                 invalid_audit_context(audit_context()),
                 ctx.product,
                 ctx.target.id
               )

      assert Enum.all?(ctx.codes, &(Repo.get!(Payment, &1.id).section_id == ctx.product.id))
    end
  end

  describe "bypass_payment/4 and invalidate_payment/4" do
    setup do
      section = insert(:section, requires_payment: true, amount: Money.new(1000, "USD"))
      student = insert(:user)

      {:ok, enrollment} =
        Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      %{section: section, student: student, enrollment: enrollment}
    end

    test "a bypass records the payment type with the student as affected", ctx do
      assert {:ok, payment} =
               Audited.bypass_payment(audit_context(), ctx.section, ctx.enrollment.id, 41)

      assert {payment.type, payment.enrollment_id, payment.bypassed_by_user_id} ==
               {:bypass, ctx.enrollment.id, 41}

      event = assert_audited(:payment_status_changed, entity_id: "#{ctx.enrollment.id}")
      assert {event.section_id, event.affected_user_id} == {ctx.section.id, ctx.student.id}

      assert event.changes == %{
               "type" => %{"operation" => "set", "before" => nil, "after" => "bypass"}
             }
    end

    test "an invalidation records the type of the payment it invalidates", ctx do
      paid = insert(:payment, section: ctx.section, enrollment: ctx.enrollment)

      assert {:ok, payment} =
               Audited.invalidate_payment(audit_context(), ctx.section, ctx.enrollment.id, 41)

      assert {payment.id, payment.type, payment.invalidated_by_user_id} ==
               {paid.id, :invalidated, 41}

      assert assert_audited(:payment_status_changed, affected_user_id: ctx.student.id).changes ==
               %{
                 "type" => %{"operation" => "set", "before" => "direct", "after" => "invalidated"}
               }
    end

    test "an enrollment of another section is not found", ctx do
      other = insert(:section)

      {:ok, foreign} =
        Sections.enroll(insert(:user).id, other.id, [ContextRoles.get_role(:context_learner)])

      insert(:payment, section: other, enrollment: foreign)

      assert {:error, :not_found} =
               Audited.bypass_payment(audit_context(), ctx.section, foreign.id, 41)

      assert {:error, :not_found} =
               Audited.invalidate_payment(audit_context(), ctx.section, foreign.id, 41)

      assert Repo.all(from(p in Payment, where: p.type in [:bypass, :invalidated])) == []
      assert audit_events(:payment_status_changed) == []
    end

    test "invalidating without an active payment is not found", ctx do
      assert {:error, :not_found} =
               Audited.invalidate_payment(audit_context(), ctx.section, ctx.enrollment.id, 41)

      assert audit_events(:payment_status_changed) == []
    end

    test "nothing changes with an invalid context", ctx do
      paid = insert(:payment, section: ctx.section, enrollment: ctx.enrollment)
      context = invalid_audit_context(audit_context())

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.bypass_payment(context, ctx.section, ctx.enrollment.id, 41)

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.invalidate_payment(context, ctx.section, ctx.enrollment.id, 41)

      assert [%Payment{id: id, type: :direct}] = Repo.all(Payment)
      assert id == paid.id
    end
  end
end
