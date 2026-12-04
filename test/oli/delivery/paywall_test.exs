defmodule Oli.Delivery.PaywallTest do
  use Oli.DataCase

  import Ecto.Query, warn: false
  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.{Sections, Paywall}
  alias Oli.Delivery.Paywall.{AccessSummary, Payment, PaymentCodeBatch, Discount}
  alias Oli.Delivery.Transfer
  alias Oli.Publishing
  alias Oli.Repo.{Paging, Sorting}

  def last_week() do
    {:ok, datetime} = DateTime.now("Etc/UTC")
    DateTime.add(datetime, -(60 * 60 * 24 * 7), :second)
  end

  def hours_ago(hours) do
    {:ok, datetime} = DateTime.now("Etc/UTC")
    DateTime.add(datetime, -(60 * 60 * hours), :second)
  end

  describe "summarize_access" do
    setup do
      stub_real_current_time()
      map = Seeder.base_project_with_resource2()

      {:ok, _} = Publishing.publish_project(map.project, "some changes", map.author.id)

      # Create a product using the initial publication
      {:ok, product} =
        Sections.create_section(%{
          type: :blueprint,
          requires_payment: true,
          amount: Money.new(100, "USD"),
          grace_period_days: 1,
          title: "1",
          registration_open: true,
          context_id: UUID.uuid4(),
          institution_id: map.institution.id,
          base_project_id: map.project.id,
          publisher_id: map.project.publisher_id
        })

      user1 = user_fixture() |> Repo.preload(:platform_roles)

      {:ok, section} =
        Sections.create_section(%{
          type: :enrollable,
          requires_payment: true,
          amount: Money.new(100, "USD"),
          grace_period_days: 1,
          title: "1",
          registration_open: true,
          has_grace_period: false,
          context_id: UUID.uuid4(),
          start_date: DateTime.add(DateTime.utc_now(), -5),
          end_date: DateTime.add(DateTime.utc_now(), 5),
          institution_id: map.institution.id,
          base_project_id: map.project.id,
          blueprint_id: product.id
        })

      Sections.enroll(user1.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, codes1} = Paywall.create_payment_codes(product.slug, 10)

      %{
        product: product,
        section: section,
        map: map,
        user1: user1,
        codes1: codes1
      }
    end

    test "summarize_access/2 fails then succeeds after user pays", %{
      section: section,
      user1: user,
      codes1: codes
    } do
      refute Paywall.summarize_access(user, section).available
      assert {:ok, _} = Paywall.redeem_code(hd(codes) |> to_human(), user, section.slug)
      assert Paywall.summarize_access(user, section).available
    end

    @tag :copy_configuration_regression
    test "summarize_access/5 accepts users without preloaded platform roles", %{
      section: section,
      user1: user
    } do
      user = Oli.Accounts.get_user!(user.id)
      enrollment = Sections.get_enrollment(section.slug, user.id)

      summary =
        Paywall.summarize_access(
          user,
          section,
          ContextRoles.get_role(:context_learner).id,
          enrollment,
          nil
        )

      refute summary.available
      assert summary.reason == :not_paid
    end

    test "summarize_access/2 succeeds during grace period", %{
      section: section,
      user1: user,
      codes1: codes
    } do
      {:ok, section} =
        Sections.update_section(section, %{
          has_grace_period: true,
          grace_period_days: 6
        })

      summary = Paywall.summarize_access(user, section)
      assert summary.available
      assert summary.reason == :within_grace_period

      assert {:ok, _} = Paywall.redeem_code(hd(codes) |> to_human(), user, section.slug)
      summary = Paywall.summarize_access(user, section)
      assert summary.available
      assert summary.reason == :paid
    end

    test "summarize_access/2 fails after grace period expires", %{
      section: section,
      user1: user
    } do
      {:ok, section} =
        Sections.update_section(section, %{
          has_grace_period: true,
          grace_period_days: 2
        })

      summary = Paywall.summarize_access(user, section)
      assert summary.available
      assert summary.reason == :within_grace_period

      {:ok, section} =
        Sections.update_section(section, %{
          start_date: last_week()
        })

      summary = Paywall.summarize_access(user, section)
      refute summary.available
      assert summary.reason == :not_paid
    end

    test "summarize_access/2 calculates grace period remaining correctly", %{
      section: section,
      user1: user
    } do
      {:ok, section} =
        Sections.update_section(section, %{
          has_grace_period: true,
          grace_period_days: 1,
          start_date: hours_ago(1)
        })

      summary = Paywall.summarize_access(user, section)
      assert summary.available
      assert summary.reason == :within_grace_period
      days = summary.grace_period_remaining |> AccessSummary.as_days()
      assert days > 0 and days < 1

      {:ok, section} =
        Sections.update_section(section, %{
          has_grace_period: true,
          grace_period_days: 2,
          start_date: hours_ago(1)
        })

      summary = Paywall.summarize_access(user, section)
      assert summary.available
      assert summary.reason == :within_grace_period
      days = summary.grace_period_remaining |> AccessSummary.as_days()
      assert days > 1.0 and days < 2.0
    end

    test "summarize_access/2 suceeds during grace period, strategy relative to student enrollment",
         %{
           section: section,
           user1: user
         } do
      {:ok, section} =
        Sections.update_section(section, %{
          has_grace_period: true,
          grace_period_days: 2,
          grace_period_strategy: :relative_to_student,
          start_date: last_week()
        })

      summary = Paywall.summarize_access(user, section)
      assert summary.available
      assert summary.reason == :within_grace_period
    end
  end

  describe "redeeming codes" do
    setup do
      stub_real_current_time()
      map = Seeder.base_project_with_resource2()

      {:ok, _} = Publishing.publish_project(map.project, "some changes", map.author.id)

      # Create a product using the initial publication
      {:ok, product} =
        Sections.create_section(%{
          type: :blueprint,
          requires_payment: true,
          amount: Money.new(100, "USD"),
          grace_period_days: 1,
          title: "1",
          registration_open: true,
          context_id: UUID.uuid4(),
          institution_id: map.institution.id,
          base_project_id: map.project.id,
          publisher_id: map.project.publisher_id
        })

      {:ok, product2} =
        Sections.create_section(%{
          type: :blueprint,
          requires_payment: true,
          amount: Money.new(100, "USD"),
          grace_period_days: 1,
          title: "1",
          registration_open: true,
          context_id: UUID.uuid4(),
          institution_id: map.institution.id,
          base_project_id: map.project.id,
          publisher_id: map.project.publisher_id
        })

      user1 = user_fixture()
      user2 = user_fixture()
      user3 = user_fixture()

      {:ok, section} =
        Sections.create_section(%{
          type: :enrollable,
          requires_payment: true,
          amount: Money.new(100, "USD"),
          grace_period_days: 1,
          title: "1",
          registration_open: true,
          context_id: UUID.uuid4(),
          start_date: DateTime.add(DateTime.utc_now(), -5),
          end_date: DateTime.add(DateTime.utc_now(), 5),
          institution_id: map.institution.id,
          base_project_id: map.project.id,
          blueprint_id: product.id
        })

      {:ok, section2} =
        Sections.create_section(%{
          type: :enrollable,
          requires_payment: true,
          amount: Money.new(100, "USD"),
          grace_period_days: 1,
          title: "1",
          registration_open: true,
          context_id: UUID.uuid4(),
          start_date: DateTime.add(DateTime.utc_now(), -5),
          end_date: DateTime.add(DateTime.utc_now(), 5),
          institution_id: map.institution.id,
          base_project_id: map.project.id,
          blueprint_id: product2.id
        })

      Sections.enroll(user1.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(user3.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, codes1} = Paywall.create_payment_codes(product.slug, 10)
      {:ok, codes2} = Paywall.create_payment_codes(product2.slug, 10)

      %{
        product: product,
        product2: product2,
        section: section,
        map: map,
        user1: user1,
        user2: user2,
        user3: user3,
        section2: section2,
        codes1: codes1,
        codes2: codes2
      }
    end

    test "redeem_code/3 fails when student is not enrolled", %{
      section: section,
      codes1: codes1,
      user2: user2
    } do
      assert {:error, {:not_enrolled}} ==
               Paywall.redeem_code(hd(codes1) |> to_human(), user2, section.slug)
    end

    test "redeem_code/3 succeeds when code applies to another product with the same amount", %{
      product2: product2,
      section: section,
      codes2: codes,
      user1: user
    } do
      assert {:ok, payment} = Paywall.redeem_code(hd(codes) |> to_human(), user, section.slug)
      assert payment.section_id == product2.id
      assert payment.pending_section_id == section.id
    end

    test "redeem_code/3 fails when section does not exist", %{
      codes2: codes,
      user1: user
    } do
      assert {:error, {:unknown_section}} ==
               Paywall.redeem_code(hd(codes) |> to_human(), user, "this does not exist")
    end

    test "redeem_code/3 fails when code does not exist", %{
      section: section,
      user1: user
    } do
      assert {:error, {:invalid_code}} ==
               Paywall.redeem_code("MADE_UP", user, section.slug)
    end

    test "redeem_code/3 succeeds", %{
      section: section,
      user1: user,
      codes1: codes
    } do
      assert {:ok, _} = Paywall.redeem_code(hd(codes) |> to_human(), user, section.slug)
    end

    test "redeem_code/3 succeeds when code amount is greater than section amount", %{
      section: section,
      user1: user,
      codes2: codes
    } do
      code = hd(codes)
      {:ok, code} = Paywall.update_payment(code, %{amount: Money.new(150, "USD")})

      assert {:ok, _} = Paywall.redeem_code(to_human(code), user, section.slug)
    end

    test "redeem_code/3 fails when code amount is less than section amount", %{
      section: section,
      user1: user,
      codes2: codes
    } do
      code = hd(codes)
      {:ok, code} = Paywall.update_payment(code, %{amount: Money.new(50, "USD")})

      assert {:error, {:insufficient_value}} =
               Paywall.redeem_code(to_human(code), user, section.slug)
    end

    test "redeem_code/3 fails when code currency does not match section currency", %{
      section: section,
      user1: user,
      codes2: codes
    } do
      code = hd(codes)
      {:ok, code} = Paywall.update_payment(code, %{amount: Money.new(150, "EUR")})

      assert {:error, {:insufficient_value}} =
               Paywall.redeem_code(to_human(code), user, section.slug)
    end

    test "redeem_code/3 fails after it has been redeemed once", %{
      section: section,
      user1: user,
      user3: user3,
      codes1: codes
    } do
      assert {:ok, _} = Paywall.redeem_code(hd(codes) |> to_human(), user, section.slug)

      assert {:error, {:invalid_code}} =
               Paywall.redeem_code(hd(codes) |> to_human(), user3, section.slug)
    end

    test "redeem_code/3 fails if a student has already paid", %{
      section: section,
      user1: user,
      codes1: codes
    } do
      assert {:ok, _} = Paywall.redeem_code(hd(codes) |> to_human(), user, section.slug)

      assert {:error, {:already_paid}} =
               Paywall.redeem_code(Enum.at(codes, 3) |> to_human(), user, section.slug)
    end

    test "redeem_code/3 fails when no payment holds a well-formed code", %{
      section: section,
      user1: user
    } do
      assert {:error, {:unknown_code}} ==
               Paywall.redeem_code(Payment.to_human_readable(1), user, section.slug)
    end

    test "redeem_code/3 refuses a disabled code and leaves it unused", %{
      section: section,
      user1: user,
      codes1: codes
    } do
      code = hd(codes)
      Repo.update_all(from(p in Payment, where: p.id == ^code.id), set: [code_enabled: false])
      disabled = Repo.get!(Payment, code.id)

      assert {:error, {:invalid_code}} == Paywall.redeem_code(to_human(code), user, section.slug)
      assert Repo.get!(Payment, code.id) == disabled
    end

    @tag capture_log: true
    test "redeem_code/3 locks the student's enrollment before the code, without blocking foreign-key checks",
         %{section: section, user1: user, codes1: codes} do
      handler = "redeem-locks-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler,
        [:oli, :repo, :query],
        fn _, _, %{query: query}, owner ->
          case self() == owner and query =~ " FOR " do
            true -> send(owner, {:locking_query, query})
            false -> :ok
          end
        end,
        self()
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      assert {:ok, _} = Paywall.redeem_code(hd(codes) |> to_human(), user, section.slug)

      assert_received {:locking_query, enrollment_lock}
      assert_received {:locking_query, code_lock}
      refute_received {:locking_query, _}

      assert enrollment_lock =~ ~s(FROM "enrollments")
      assert String.ends_with?(enrollment_lock, " FOR NO KEY UPDATE")
      assert code_lock =~ ~s(FROM "payments")
      assert String.ends_with?(code_lock, " FOR NO KEY UPDATE")
    end
  end

  def to_human(payment) do
    Oli.Delivery.Paywall.Payment.to_human_readable(payment.code)
  end

  describe "cost calculations" do
    setup do
      map = Seeder.base_project_with_resource2()

      {:ok, _} = Publishing.publish_project(map.project, "some changes", map.author.id)

      # Create a product using the initial publication
      {:ok, paid} =
        Sections.create_section(%{
          type: :blueprint,
          requires_payment: true,
          amount: Money.new(100, "USD"),
          grace_period_days: 1,
          title: "1",
          registration_open: true,
          context_id: UUID.uuid4(),
          institution_id: map.institution.id,
          base_project_id: map.project.id,
          publisher_id: map.project.publisher_id
        })

      {:ok, free} =
        Sections.create_section(%{
          type: :blueprint,
          requires_payment: false,
          amount: Money.new(100, "USD"),
          grace_period_days: 1,
          title: "1",
          registration_open: true,
          context_id: UUID.uuid4(),
          institution_id: map.institution.id,
          base_project_id: map.project.id,
          publisher_id: map.project.publisher_id
        })

      {:ok, section} =
        Sections.create_section(%{
          type: :enrollable,
          requires_payment: true,
          amount: Money.new(100, "USD"),
          grace_period_days: 1,
          title: "1",
          registration_open: true,
          context_id: UUID.uuid4(),
          start_date: DateTime.add(DateTime.utc_now(), -5),
          end_date: DateTime.add(DateTime.utc_now(), 5),
          institution_id: map.institution.id,
          base_project_id: map.project.id,
          blueprint_id: nil
        })

      %{institution: map.institution, free: free, paid: paid, section: section}
    end

    test "section_cost_from_product/2 correctly works when no discounts present", %{
      free: free,
      paid: paid,
      institution: institution
    } do
      assert {:ok, Money.new(0, "USD")} == Paywall.section_cost_from_product(free, institution)
      assert {:ok, Money.new(100, "USD")} == Paywall.section_cost_from_product(paid, institution)
    end

    test "section_cost_from_product/2 correctly applies fixed amount discounts",
         %{
           paid: paid,
           institution: institution
         } do
      {:ok, _} =
        Paywall.create_discount(%{
          institution_id: institution.id,
          section_id: nil,
          type: :fixed_amount,
          percentage: 0,
          amount: Money.new(90, "USD")
        })

      assert {:ok, Money.new(90, "USD")} == Paywall.section_cost_from_product(paid, institution)

      Paywall.create_discount(%{
        institution_id: institution.id,
        section_id: paid.id,
        type: :fixed_amount,
        percentage: 0,
        amount: Money.new(80, "USD")
      })

      assert {:ok, Money.new(80, "USD")} == Paywall.section_cost_from_product(paid, institution)
    end

    test "section_cost_from_product/2 returns nil amount when paywall is bypassed",
         %{
           paid: paid,
           institution: institution
         } do
      {:ok, _} =
        Paywall.create_discount(%{
          institution_id: institution.id,
          section_id: nil,
          type: :fixed_amount,
          bypass_paywall: true
        })

      assert {:ok, nil} == Paywall.section_cost_from_product(paid, institution)
    end

    percentage_discounts = [
      %{discount: 50, expected: 50},
      %{discount: 20, expected: 80},
      %{discount: 19, expected: 81},
      %{discount: 12.45, expected: 88},
      %{discount: 12.55, expected: 87},
      %{discount: 90, expected: 10},
      %{discount: 3, expected: 97}
    ]

    for %{discount: discount, expected: expected_amount} <- percentage_discounts do
      @discount discount
      @expected_amount expected_amount

      # amount from paid is #Money<:USD, 100>
      test "section_cost_from_product/2 correctly applies percentage discount for #{discount}",
           %{
             paid: paid,
             institution: institution
           } do
        {:ok, _} =
          Paywall.create_discount(%{
            institution_id: institution.id,
            section_id: nil,
            type: :percentage,
            percentage: @discount,
            amount: Money.new(@expected_amount, "USD")
          })

        assert {:ok, Money.new(@expected_amount, "USD")} ==
                 Paywall.section_cost_from_product(paid, institution)
      end
    end

    test "section_cost_from_product/2 doesn't apply institution-specific discount to other institutions",
         %{
           institution: institution_a,
           paid: paid
         } do
      Paywall.create_discount(%{
        institution_id: institution_a.id,
        section_id: nil,
        type: :fixed_amount,
        percentage: 0,
        amount: Money.new(90, "USD")
      })

      assert {:ok, Money.new(90, "USD")} == Paywall.section_cost_from_product(paid, institution_a)

      institution_b = insert(:institution)

      assert {:ok, Money.new(100, "USD")} ==
               Paywall.section_cost_from_product(paid, institution_b)
    end

    test "section_cost_from_product/2 correctly works when no institution present", %{
      free: free,
      paid: paid
    } do
      assert {:ok, Money.new(0, "USD")} == Paywall.section_cost_from_product(free, nil)
      assert {:ok, Money.new(100, "USD")} == Paywall.section_cost_from_product(paid, nil)
    end

    test "section_cost_from_product/2 correctly works when given an enrollable section", %{
      section: section
    } do
      assert {:ok, Money.new(100, "USD")} == Paywall.section_cost_from_product(section, nil)
    end
  end

  describe "discount" do
    test "create_discount/1 with valid data creates a discount" do
      params = params_with_assocs(:discount)

      assert {:ok, %Discount{} = discount} = Paywall.create_discount(params)
      assert discount.type == params.type
      assert discount.percentage == params.percentage
      refute discount.amount
    end

    test "create_discount/1 with invalid percentage returns error changeset" do
      institution = insert(:institution)

      params = %{
        institution_id: institution.id,
        section_id: nil,
        type: :percentage,
        amount: nil,
        percentage: 120.0
      }

      assert {:error, changeset} = Paywall.create_discount(params)
      {error, _} = changeset.errors[:percentage]
      refute changeset.valid?
      assert error =~ "must be less than or equal to %{number}"

      assert {:error, changeset} = Paywall.create_discount(Map.merge(params, %{percentage: -1}))
      {error, _} = changeset.errors[:percentage]
      refute changeset.valid?
      assert error =~ "must be greater than or equal to %{number}"
    end

    test "create_discount/1 for existing product/institution returns error changeset" do
      institution = insert(:institution)
      product = insert(:section, type: :blueprint)
      insert(:discount, institution: institution, section: product)

      params = %{
        institution_id: institution.id,
        section_id: product.id,
        type: :percentage,
        amount: Money.new(10, "USD"),
        percentage: 10.0
      }

      assert {:error, changeset} = Paywall.create_discount(params)
      {error, _} = changeset.errors[:section_id]

      refute changeset.valid?
      assert error =~ "has already been taken"
    end

    test "get_discount_by!/1 returns a discount when exists one for the section and the institution" do
      discount = insert(:discount)

      returned_discount =
        Paywall.get_discount_by!(%{
          section_id: discount.section_id,
          institution_id: discount.institution_id
        })

      assert discount.id == returned_discount.id
      assert discount.type == returned_discount.type
    end

    test "get_discount_by!/1 returns nil if the discount does not exist" do
      refute Paywall.get_discount_by!(%{id: 123})
    end

    test "get_discount_by!/1 raises if returns more than one result" do
      discount = insert(:discount)
      insert(:discount, section: discount.section)

      assert_raise Ecto.MultipleResultsError,
                   ~r/^expected at most one result but got 2 in query/,
                   fn -> Paywall.get_discount_by!(%{section_id: discount.section_id}) end
    end

    test "get_institution_wide_discount!/1 returns a discount when exists one for the institution" do
      discount = insert(:discount, section: nil)

      returned_discount = Paywall.get_institution_wide_discount!(discount.institution_id)

      assert discount.id == returned_discount.id
      assert discount.type == returned_discount.type
    end

    test "get_institution_wide_discount!/1 returns nil if a discount does not exist for the institution" do
      refute Paywall.get_institution_wide_discount!(123)
    end

    test "get_institution_wide_discount!/1 raises if returns more than one result" do
      discount = insert(:discount, section: nil)
      insert(:discount, institution: discount.institution, section: nil)

      assert_raise Ecto.MultipleResultsError,
                   ~r/^expected at most one result but got 2 in query/,
                   fn -> Paywall.get_institution_wide_discount!(discount.institution_id) end
    end

    test "get_product_discounts/1 returns empty if a discount does not exist for the product" do
      assert [] == Paywall.get_product_discounts(123)
    end

    test "get_product_discounts/1 returns the discounts associated with one product" do
      %Discount{id: first_discount_id} = first_discount = insert(:discount)

      %Discount{id: second_discount_id} =
        insert(:discount, section: first_discount.section, percentage: 90)

      assert [%Discount{id: ^first_discount_id}, %Discount{id: ^second_discount_id}] =
               Paywall.get_product_discounts(first_discount.section.id)
               |> Enum.sort_by(& &1.percentage)
    end

    test "update_discount/2 updates the discount successfully" do
      discount = insert(:discount)

      {:ok, updated_discount} = Paywall.update_discount(discount, %{percentage: 99.0})

      assert discount.id == updated_discount.id
      assert updated_discount.percentage == 99.0
    end

    test "update_discount/2 does not update the discount when there is an invalid field" do
      amount_discount = insert(:discount)

      {:error, changeset} =
        Paywall.update_discount(amount_discount, %{type: :fixed_amount, amount: nil})

      {error, _} = changeset.errors[:amount]

      refute changeset.valid?
      assert error =~ "can't be blank"

      percentage_discount = insert(:discount)

      {:error, changeset} =
        Paywall.update_discount(percentage_discount, %{type: :percentage, percentage: nil})

      {error, _} = changeset.errors[:percentage]

      refute changeset.valid?
      assert error =~ "can't be blank"
    end

    test "delete_discount/1 deletes the discount" do
      discount = insert(:discount)

      assert {:ok, _deleted_discount} = Paywall.delete_discount(discount)
      refute Paywall.get_discount_by!(%{id: discount.id})
    end

    test "change_discount/1 returns a discount changeset" do
      discount = insert(:discount)
      assert %Ecto.Changeset{} = Paywall.change_discount(discount)
    end

    test "create_or_update_discount/1 creates a discount" do
      params = params_with_assocs(:discount)

      assert {:ok, %Discount{} = discount} = Paywall.create_or_update_discount(params)
      assert discount.type == params.type
      assert discount.percentage == params.percentage
      refute discount.amount
    end

    test "create_or_update_discount/1 updates an existing discount" do
      discount = insert(:discount)

      params = %{
        institution_id: discount.institution_id,
        section_id: discount.section_id,
        type: :fixed_amount,
        amount: Money.new(25, "USD"),
        percentage: nil
      }

      assert {:ok, %Discount{} = updated_discount} = Paywall.create_or_update_discount(params)
      assert updated_discount.id == discount.id
      assert updated_discount.type == :fixed_amount
      assert updated_discount.amount == Money.new(25, "USD")
      refute updated_discount.percentage
    end

    test "create_or_update_discount/1 updates an existing discount (only institution)" do
      discount = insert(:discount, section: nil)

      params = %{
        institution_id: discount.institution_id,
        section_id: nil,
        type: :fixed_amount,
        amount: Money.new(25, "USD"),
        percentage: nil
      }

      assert {:ok, %Discount{} = updated_discount} = Paywall.create_or_update_discount(params)
      assert updated_discount.id == discount.id
      assert updated_discount.type == :fixed_amount
      assert updated_discount.amount == Money.new(25, "USD")
      refute updated_discount.percentage
    end

    test "create_or_update_discount/1 returns error if no institution is specified" do
      params = %{
        institution_id: nil,
        section_id: nil,
        type: :fixed_amount,
        amount: Money.new(25, "USD"),
        percentage: nil
      }

      {:error, changeset} = Paywall.create_or_update_discount(params)
      {error, _} = changeset.errors[:institution_id]

      refute changeset.valid?
      assert error =~ "can't be blank"
    end
  end

  describe "payments codes" do
    setup do
      product =
        insert(:section, %{
          type: :blueprint
        })

      %{
        product: product,
        batch: insert(:payment_code_batch, section: product)
      }
    end

    test "get an amount of payment codes for a specific product", %{
      product: product,
      batch: batch
    } do
      insert(:payment, section: product, payment_code_batch: batch, code: 123_456_789)
      insert(:payment, section: product, payment_code_batch: batch, code: 987_654_321)

      codes = Paywall.list_payments_by_count(product.slug, 2)
      assert length(codes) == 2
    end

    test "request more payment codes than the total number of existing payment codes, returns the amount of total existing payment codes",
         %{
           product: product,
           batch: batch
         } do
      insert(:payment, section: product, payment_code_batch: batch, code: 123_456_789)
      insert(:payment, section: product, payment_code_batch: batch, code: 987_654_321)

      codes = Paywall.list_payments_by_count(product.slug, 3)
      assert length(codes) == 2
    end

    test "request less payment codes than the total number of existing payment codes, returns the amount of total existing payment codes",
         %{
           product: product,
           batch: batch
         } do
      insert(:payment, section: product, payment_code_batch: batch, code: 123_456_789)
      insert(:payment, section: product, payment_code_batch: batch, code: 987_654_321)

      codes = Paywall.list_payments_by_count(product.slug, 1)
      assert length(codes) == 1
    end

    test "has_payment_codes?/1 returns true if the product has payment codes created", %{
      product: product,
      batch: batch
    } do
      insert(:payment, section: product, payment_code_batch: batch, code: 123_456_789)
      insert(:payment, section: product, payment_code_batch: batch, code: 987_654_321)
      assert Paywall.has_payment_codes?(product.id)
    end

    test "has_payment_codes?/1 returns false if the product has no payment codes created", %{
      product: product
    } do
      refute Paywall.has_payment_codes?(product.id)
    end

    test "has_payment_codes?/1 is true while a payment is on the product, whatever batch owns its code",
         %{product: product} do
      other_product = insert(:section, type: :blueprint)
      other_batch = insert(:payment_code_batch, section: other_product)

      insert(:payment, section: product, payment_code_batch: other_batch, code: 123_456_789)

      assert Paywall.has_payment_codes?(product.id)
    end

    test "transfer payment codes works correctly", %{
      product: product,
      batch: batch
    } do
      product_2 =
        insert(:section, %{
          type: :blueprint,
          requires_payment: true,
          amount: Money.new(100, "USD"),
          base_project: product.base_project,
          base_project_id: product.base_project_id
        })

      insert(:payment, section: product, payment_code_batch: batch, code: 123_456_789)
      insert(:payment, section: product, payment_code_batch: batch, code: 987_654_321)

      {:ok, _} =
        Oli.Authoring.Course.update_project(product.base_project, %{
          allow_transfer_payment_codes: true
        })

      assert Paywall.has_payment_codes?(product.id)
      refute Paywall.has_payment_codes?(product_2.id)

      {:ok, count} =
        Paywall.transfer_payment_codes(product.id, product_2.id, product.base_project_id)

      assert count == 3
      assert Paywall.has_payment_codes?(product_2.id)
      refute Paywall.has_payment_codes?(product.id)
    end
  end

  describe "create_payment_code_batch/3" do
    setup do
      product =
        insert(:section,
          type: :blueprint,
          requires_payment: true,
          amount: Money.new(100, "USD")
        )

      %{product: product, author: insert(:author)}
    end

    test "stores the batch and its codes together, each code in the batch", %{
      product: product,
      author: author
    } do
      assert {:ok, %{batch: batch, payments: payments}} =
               Paywall.create_payment_code_batch(product.slug, 3,
                 source: :admin,
                 created_by_author_id: author.id
               )

      assert %PaymentCodeBatch{source: :admin} = batch
      assert batch.section_id == product.id
      assert batch.created_by_author_id == author.id
      assert length(payments) == 3

      for payment <- payments do
        assert %Payment{type: :deferred, code_enabled: true} = payment
        assert payment.payment_code_batch_id == batch.id
        assert payment.section_id == product.id
        assert payment.amount == product.amount
        assert payment.generation_date == batch.created_at
        assert is_integer(payment.code)
      end

      stored =
        Repo.all(
          from p in Payment,
            where: p.payment_code_batch_id == ^batch.id,
            select: p.id
        )

      assert Enum.sort(stored) == payments |> Enum.map(& &1.id) |> Enum.sort()
      assert Repo.get!(PaymentCodeBatch, batch.id).name == batch.name

      assert [batch.id] ==
               Repo.all(
                 from b in PaymentCodeBatch, where: b.section_id == ^product.id, select: b.id
               )
    end

    test "generates a readable name from the source and the creation minute", %{
      product: product,
      author: author
    } do
      {:ok, %{batch: admin_batch}} =
        Paywall.create_payment_code_batch(product.slug, 1,
          source: :admin,
          created_by_author_id: author.id
        )

      {:ok, %{batch: api_batch}} =
        Paywall.create_payment_code_batch(product.slug, 1, source: :api)

      assert admin_batch.name ==
               "Codes created #{Calendar.strftime(admin_batch.created_at, "%Y-%m-%d %H:%M")} UTC"

      assert api_batch.name ==
               "API codes created #{Calendar.strftime(api_batch.created_at, "%Y-%m-%d %H:%M")} UTC"

      assert %PaymentCodeBatch{source: :api, created_by_author_id: nil} = api_batch

      {:ok, %{batch: named}} =
        Paywall.create_payment_code_batch(product.slug, 1, name: "  Spring bookstore  ")

      assert named.name == "Spring bookstore"
    end

    test "a product without a price returns the payment changeset error and stores nothing" do
      free = insert(:section, type: :blueprint, requires_payment: false, amount: nil)

      assert {:error, %Ecto.Changeset{valid?: false} = changeset} =
               Paywall.create_payment_code_batch(free.slug, 2)

      assert %{amount: ["can't be blank"]} = errors_on(changeset)
      assert {:error, %Ecto.Changeset{valid?: false}} = Paywall.create_payment_codes(free.slug, 2)

      assert [] = Repo.all(from b in PaymentCodeBatch, where: b.section_id == ^free.id)
      assert [] = Repo.all(from p in Payment, where: p.section_id == ^free.id)
    end

    test "a number of codes that is not an integer from 1 to 500 is refused and stores nothing",
         %{product: product} do
      for count <- [0, 501, 1.5, "10", nil] do
        assert {:error, {:invalid_batch_size}} =
                 Paywall.create_payment_code_batch(product.slug, count)
      end

      assert product_batch_ids(product) == []
    end

    test "a slug that is not an active product template is refused" do
      enrollable = insert(:section, type: :enrollable, amount: Money.new(100, "USD"))

      archived =
        insert(:section, type: :blueprint, status: :archived, amount: Money.new(100, "USD"))

      for slug <- ["no-such-product", enrollable.slug, archived.slug] do
        assert {:error, {:invalid_product}} = Paywall.create_payment_code_batch(slug, 1)
      end

      assert Repo.aggregate(PaymentCodeBatch, :count) == 0
    end

    test "a code held by an invalidated payment is never drawn again", %{product: product} do
      {:error, [first_candidate, second_candidate]} =
        Repo.transaction(fn ->
          Repo.query!("SELECT setseed(0.42)")
          {:ok, %{payments: drawn}} = Paywall.create_payment_code_batch(product.slug, 2)
          Repo.rollback(Enum.map(drawn, & &1.code))
        end)

      insert(:payment,
        type: :invalidated,
        code: first_candidate,
        section: product,
        payment_code_batch: insert(:payment_code_batch, section: product)
      )

      fail_payment_inserts(0, "unique_violation")
      Repo.query!("SELECT setseed(0.42)")

      assert {:ok, %{payments: [payment]}} = Paywall.create_payment_code_batch(product.slug, 1)
      assert payment.code == second_candidate
      assert payment_insert_attempts() == 1
    end

    for error_code <- ["unique_violation", "deadlock_detected"] do
      test "a #{error_code} on the first attempt is retried with new codes and leaves one batch",
           %{product: product} do
        fail_payment_inserts(1, unquote(error_code))

        assert {:ok, %{batch: batch, payments: payments}} =
                 Paywall.create_payment_code_batch(product.slug, 3)

        assert payment_insert_attempts() == 2
        assert length(payments) == 3
        assert product_batch_ids(product) == [batch.id]
        assert product_payment_ids(product) == payments |> Enum.map(& &1.id) |> Enum.sort()
      end
    end

    test "after three colliding attempts the creation fails and stores nothing", %{
      product: product
    } do
      fail_payment_inserts(1_000, "unique_violation")

      assert {:error, {:code_generation_failed}} =
               Paywall.create_payment_code_batch(product.slug, 3)

      assert payment_insert_attempts() == 3
      assert product_batch_ids(product) == []
      assert product_payment_ids(product) == []
    end

    test "a database error other than a collision is raised without another attempt", %{
      product: product
    } do
      fail_payment_inserts(1, "check_violation")

      assert_raise Postgrex.Error, ~r/forced payment insert failure/, fn ->
        Paywall.create_payment_code_batch(product.slug, 3)
      end

      assert payment_insert_attempts() == 1
      assert product_batch_ids(product) == []
    end
  end

  defp fail_payment_inserts(times, error_code) do
    Repo.query!("CREATE SEQUENCE payment_insert_attempts")

    Repo.query!("""
    CREATE FUNCTION fail_payment_inserts() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      IF nextval('payment_insert_attempts') <= #{times} THEN
        RAISE EXCEPTION 'forced payment insert failure' USING ERRCODE = '#{error_code}';
      END IF;
      RETURN NULL;
    END
    $$
    """)

    Repo.query!("""
    CREATE TRIGGER fail_payment_inserts BEFORE INSERT ON payments
    FOR EACH STATEMENT EXECUTE FUNCTION fail_payment_inserts()
    """)
  end

  defp payment_insert_attempts do
    %{rows: [[attempts]]} =
      Repo.query!(
        "SELECT CASE WHEN is_called THEN last_value ELSE 0 END FROM payment_insert_attempts"
      )

    attempts
  end

  defp product_batch_ids(product) do
    Repo.all(
      from b in PaymentCodeBatch, where: b.section_id == ^product.id, select: b.id, order_by: b.id
    )
  end

  defp product_payment_ids(product) do
    Repo.all(from p in Payment, where: p.section_id == ^product.id, select: p.id, order_by: p.id)
  end

  describe "payments" do
    setup [:sections_with_same_publications]

    test "update payments for enrollment", %{
      section_1: section_1,
      section_2: section_2,
      user_1: user_1
    } do
      # Current enrollment
      current_enrollment = insert(:enrollment, user: user_1, section: section_1)

      # Target enrollment
      new_enrollment = insert(:enrollment, user: user_1, section: section_2)

      Paywall.create_payment(%{
        generation_date: DateTime.utc_now(),
        amount: Money.new(50, "USD"),
        section_id: section_1.id,
        enrollment_id: current_enrollment.id
      })

      Paywall.create_payment(%{
        generation_date: DateTime.utc_now(),
        amount: Money.new(50, "USD"),
        section_id: section_1.id,
        enrollment_id: current_enrollment.id
      })

      assert Paywall.list_payments(section_1.slug) |> length() == 2
      assert Paywall.list_payments(section_2.slug) |> length() == 0

      assert {changes_count, _} =
               Paywall.update_payments_for_enrollment(
                 current_enrollment,
                 new_enrollment,
                 section_2.id
               )

      assert changes_count == 2

      assert Paywall.list_payments(section_1.slug) |> length() == 0
      assert Paywall.list_payments(section_2.slug) |> length() == 2
    end
  end

  describe "get_active_payment_for/2" do
    setup do
      section =
        insert(:section, %{
          type: :blueprint
        })

      user = insert(:user)
      enrollment = insert(:enrollment, user: user, section: section)

      payment =
        insert(:payment, section: section, enrollment: enrollment)

      %{section: section, enrollment: enrollment, payment: payment}
    end

    test "returns the active payment for the given enrollment and section", %{
      section: section,
      enrollment: enrollment,
      payment: active_payment
    } do
      {:ok, payment} = Paywall.get_active_payment_for(enrollment.id, section)

      assert payment.id == active_payment.id
    end

    test "returns an error if the payment was invalidated", %{
      section: section,
      enrollment: enrollment,
      payment: active_payment
    } do
      Paywall.update_payment(active_payment, %{type: :invalidated})

      assert Paywall.get_active_payment_for(enrollment.id, section) ==
               {:error, :no_active_payment_found}
    end

    test "returns payment associated with blueprint when section has blueprint_id" do
      # Create a blueprint
      blueprint = insert(:section, %{type: :blueprint})

      # Create an enrollable section that references the blueprint
      section =
        insert(:section, %{
          type: :enrollable,
          blueprint_id: blueprint.id
        })

      user = insert(:user)
      enrollment = insert(:enrollment, user: user, section: section)

      # Payment is associated with the blueprint, not the section
      payment = insert(:payment, section: blueprint, enrollment: enrollment)

      {:ok, found_payment} = Paywall.get_active_payment_for(enrollment.id, section)

      assert found_payment.id == payment.id
      assert found_payment.section_id == blueprint.id
    end

    test "returns payment associated with section when section has blueprint_id" do
      # Create a blueprint
      blueprint = insert(:section, %{type: :blueprint})

      # Create an enrollable section that references the blueprint
      section =
        insert(:section, %{
          type: :enrollable,
          blueprint_id: blueprint.id
        })

      user = insert(:user)
      enrollment = insert(:enrollment, user: user, section: section)

      # Payment is associated directly with the section
      payment = insert(:payment, section: section, enrollment: enrollment)

      {:ok, found_payment} = Paywall.get_active_payment_for(enrollment.id, section)

      assert found_payment.id == payment.id
      assert found_payment.section_id == section.id
    end

    test "returns payment associated with an unrelated section for the enrollment" do
      section = insert(:section, %{type: :enrollable})
      unrelated_product = insert(:section, %{type: :blueprint})
      user = insert(:user)
      enrollment = insert(:enrollment, user: user, section: section)

      payment = insert(:payment, section: unrelated_product, enrollment: enrollment)

      {:ok, found_payment} = Paywall.get_active_payment_for(enrollment.id, section)

      assert found_payment.id == payment.id
      assert found_payment.section_id == unrelated_product.id
    end

    test "does not return invalidated payment even if it matches section or blueprint" do
      # Create a blueprint
      blueprint = insert(:section, %{type: :blueprint})

      # Create an enrollable section that references the blueprint
      section =
        insert(:section, %{
          type: :enrollable,
          blueprint_id: blueprint.id
        })

      user = insert(:user)
      enrollment = insert(:enrollment, user: user, section: section)

      # Create an invalidated payment on the section
      insert(:payment,
        section: section,
        enrollment: enrollment,
        type: :invalidated
      )

      # Create another invalidated payment on the blueprint
      insert(:payment,
        section: blueprint,
        enrollment: enrollment,
        type: :invalidated
      )

      assert Paywall.get_active_payment_for(enrollment.id, section) ==
               {:error, :no_active_payment_found}
    end

    test "returns active payment when both active and invalidated payments exist" do
      section = insert(:section, %{type: :blueprint})
      user = insert(:user)
      enrollment = insert(:enrollment, user: user, section: section)

      # Create an invalidated payment
      insert(:payment,
        section: section,
        enrollment: enrollment,
        type: :invalidated
      )

      # Create an active payment
      active_payment =
        insert(:payment,
          section: section,
          enrollment: enrollment,
          type: :direct
        )

      {:ok, found_payment} = Paywall.get_active_payment_for(enrollment.id, section)

      assert found_payment.id == active_payment.id
      assert found_payment.type == :direct
    end

    test "works correctly when section has no blueprint_id (nil)" do
      # Section without blueprint_id
      section = insert(:section, %{type: :enrollable, blueprint_id: nil})
      user = insert(:user)
      enrollment = insert(:enrollment, user: user, section: section)

      payment = insert(:payment, section: section, enrollment: enrollment)

      {:ok, found_payment} = Paywall.get_active_payment_for(enrollment.id, section)

      assert found_payment.id == payment.id
    end

    test "returns error when no active payment exists for enrollment" do
      section = insert(:section, %{type: :blueprint})
      user = insert(:user)
      enrollment = insert(:enrollment, user: user, section: section)

      # No payment created
      assert Paywall.get_active_payment_for(enrollment.id, section) ==
               {:error, :no_active_payment_found}
    end

    test "returns the newest active payment when multiple active payments exist" do
      section = insert(:section, %{type: :enrollable})
      user = insert(:user)
      enrollment = insert(:enrollment, user: user, section: section)

      insert(:payment,
        section: section,
        enrollment: enrollment,
        type: :direct
      )

      newest_payment =
        insert(:payment,
          section: section,
          enrollment: enrollment,
          type: :bypass
        )

      {:ok, found_payment} = Paywall.get_active_payment_for(enrollment.id, section)

      assert found_payment.id == newest_payment.id
    end
  end

  describe "get_enrollment_payment_details/2" do
    test "uses a generic card method when the provider is unknown" do
      section = insert(:section)
      enrollment = insert(:enrollment, section: section)

      payment =
        insert(:payment,
          enrollment: enrollment,
          section: section,
          provider_id: "legacy-card-reference"
        )

      assert {:ok, %Payment{provider_type: nil}} =
               Paywall.update_payment(payment, %{provider_type: nil})

      assert Paywall.get_enrollment_payment_details(enrollment, section) ==
               {:ok, %{method: :card, reference: "legacy-card-reference"}}
    end

    test "only returns allowlisted payment details for the enrollment's section" do
      section = insert(:section)
      another_section = insert(:section)
      enrollment = insert(:enrollment, section: section)

      insert(:payment,
        type: :direct,
        enrollment: enrollment,
        section: section,
        provider_type: :stripe,
        provider_id: "pi_test_reference",
        provider_payload: %{"private" => "private-provider-payload"}
      )

      assert {:ok, %{method: :stripe, reference: "pi_test_reference"} = details} =
               Paywall.get_enrollment_payment_details(enrollment, section)

      assert map_size(details) == 2

      assert Paywall.get_enrollment_payment_details(enrollment, another_section) ==
               {:error, :unavailable}
    end
  end

  describe "browse payments" do
    setup do
      product =
        insert(:section, %{
          type: :blueprint
        })

      [product: product, batch: insert(:payment_code_batch, section: product)]
    end

    test "browse_payments/4 applies paging", %{product: product, batch: batch} do
      payment_1_id =
        insert(:payment,
          section: product,
          payment_code_batch: batch,
          code: 123_456_789,
          type: :bypass
        ).id

      _payment_2_id =
        insert(:payment,
          section: product,
          payment_code_batch: batch,
          code: 987_654_321,
          type: :direct
        ).id

      [%{payment: %Payment{id: ^payment_1_id}}] =
        Paywall.browse_payments(product.slug, %Paging{limit: 1, offset: 0}, %Sorting{
          direction: :asc,
          field: :type
        })
    end

    test "browse_payments/4 applies sorting by type", %{product: product} do
      payment_1_id = insert(:payment, section: product, type: :deferred).id
      _payment_2_id = insert(:payment, section: product, type: :direct).id

      [%{payment: %Payment{id: ^payment_1_id}}] =
        Paywall.browse_payments(product.slug, %Paging{limit: 1, offset: 0}, %Sorting{
          direction: :asc,
          field: :type
        })
    end

    test "browse_payments/4 applies sorting by user name", %{product: product} do
      user_1 = insert(:user, given_name: "A", family_name: "A")
      user_2 = insert(:user, given_name: "B", family_name: "B")

      enrollment_1 = insert(:enrollment, user: user_1)
      enrollment_2 = insert(:enrollment, user: user_2)

      payment_1_id = insert(:payment, section: product, enrollment: enrollment_1).id
      _payment_2_id = insert(:payment, section: product, enrollment: enrollment_2).id

      [%{payment: %Payment{id: ^payment_1_id}}] =
        Paywall.browse_payments(product.slug, %Paging{limit: 1, offset: 0}, %Sorting{
          direction: :asc,
          field: :user
        })
    end

    test "browse_payments/4 applies sorting by details", %{product: product} do
      payment_1_id =
        insert(:payment,
          section: product,
          type: :direct,
          provider_type: :stripe,
          provider_payload: %{id: 1}
        ).id

      _payment_2_id = insert(:payment, section: product, type: :deferred).id

      [%{payment: %Payment{id: ^payment_1_id}}] =
        Paywall.browse_payments(product.slug, %Paging{limit: 1, offset: 0}, %Sorting{
          direction: :desc,
          field: :details
        })
    end

    test "browse_payments/4 applies searching by code", %{product: product, batch: batch} do
      code_1 = 123_456_789
      code_2 = 987_654_321

      payment_1_id =
        insert(:payment, section: product, payment_code_batch: batch, code: code_1).id

      _payment_2_id =
        insert(:payment, section: product, payment_code_batch: batch, code: code_2).id

      human_code_1 = Paywall.Payment.to_human_readable(code_1)

      [%{payment: %Payment{id: ^payment_1_id}}] =
        Paywall.browse_payments(
          product.slug,
          %Paging{limit: 1, offset: 0},
          %Sorting{direction: :asc, field: :type},
          text_search: human_code_1
        )
    end
  end

  describe "transfer_payment_codes/3" do
    setup do
      project = insert(:project, allow_transfer_payment_codes: true)

      [source, target] =
        for _ <- 1..2 do
          insert(:section,
            type: :blueprint,
            requires_payment: true,
            amount: Money.new(100, "USD"),
            base_project: project
          )
        end

      %{project: project, source: source, target: target}
    end

    test "transfer_payment_codes/3 moves each batch whole, keeping its name, creator, date and codes, including codes redeemed into a course",
         %{source: source, target: target} do
      author = insert(:author)

      {:ok, %{batch: first_batch, payments: [redeemed, unused]}} =
        Paywall.create_payment_code_batch(source.slug, 2, created_by_author_id: author.id)

      {:ok, %{batch: second_batch, payments: [api_code]}} =
        Paywall.create_payment_code_batch(source.slug, 1, source: :api)

      course = redeem_into_transferred_enrollment(redeemed)

      batch_ids = [first_batch.id, second_batch.id]
      batches_before = batch_rows(batch_ids)
      payment_ids = [redeemed.id, unused.id, api_code.id]
      payments_before = payment_rows(payment_ids)

      assert {:ok, _moved} =
               Paywall.transfer_payment_codes(source.id, target.id, source.base_project_id)

      assert batch_rows(batch_ids) == Enum.map(batches_before, &%{&1 | section_id: target.id})

      assert Map.new(
               Repo.all(
                 from p in Payment,
                   where: p.id in ^payment_ids,
                   select: {p.id, {p.section_id, p.payment_code_batch_id}}
               )
             ) == %{
               redeemed.id => {course.id, first_batch.id},
               unused.id => {target.id, first_batch.id},
               api_code.id => {target.id, second_batch.id}
             }

      assert payment_rows(payment_ids) ==
               Enum.map(payments_before, fn
                 %{section_id: section_id} = row when section_id == source.id ->
                   %{row | section_id: target.id}

                 row ->
                   row
               end)
    end

    test "transfer_payment_codes/3 reports a move when the only thing to move is a batch whose codes are all in courses",
         %{source: source, target: target} do
      {:ok, %{batch: batch, payments: [code]}} =
        Paywall.create_payment_code_batch(source.slug, 1)

      redeem_into_transferred_enrollment(code)

      assert {:ok, moved} =
               Paywall.transfer_payment_codes(source.id, target.id, source.base_project_id)

      assert moved > 0
      assert Repo.get!(PaymentCodeBatch, batch.id).section_id == target.id
    end

    test "has_payment_codes?/1 is true while the template owns a batch whose codes are all in courses",
         %{source: source, target: target} do
      {:ok, %{payments: [code]}} = Paywall.create_payment_code_batch(source.slug, 1)

      course = redeem_into_transferred_enrollment(code)

      assert Repo.get!(Payment, code.id).section_id == course.id
      assert Paywall.has_payment_codes?(source.id)
      refute Paywall.has_payment_codes?(target.id)
    end

    test "transfer_payment_codes/3 returns {:ok, 0} when the source holds no codes",
         %{source: source, target: target} do
      {:ok, _} = Paywall.create_payment_code_batch(target.slug, 1)

      assert {:ok, 0} =
               Paywall.transfer_payment_codes(source.id, target.id, source.base_project_id)
    end

    test "transfer_payment_codes/3 refuses a destination that is not another template of the source's project, and moves nothing",
         %{source: source} do
      {:ok, %{batch: batch, payments: [code]}} = Paywall.create_payment_code_batch(source.slug, 1)
      course = insert(:section, type: :enrollable, base_project: source.base_project)
      other_project_template = insert(:section, type: :blueprint)
      missing_id = other_project_template.id + 1_000_000

      for destination_id <- [course.id, other_project_template.id, missing_id] do
        assert {:error, :invalid_destination} =
                 Paywall.transfer_payment_codes(
                   source.id,
                   destination_id,
                   source.base_project_id
                 )

        assert Repo.get!(PaymentCodeBatch, batch.id).section_id == source.id
        assert Repo.get!(Payment, code.id).section_id == source.id
      end
    end

    test "transfer_payment_codes/3 refuses a source that is not a template, and moves nothing",
         %{source: source, target: target} do
      {:ok, %{payments: [code]}} = Paywall.create_payment_code_batch(source.slug, 1)
      course = redeem_into_transferred_enrollment(code)

      Repo.update_all(from(s in Sections.Section, where: s.id == ^course.id),
        set: [base_project_id: source.base_project_id]
      )

      assert {:error, :invalid_source} =
               Paywall.transfer_payment_codes(course.id, target.id, source.base_project_id)

      assert Repo.get!(Payment, code.id).section_id == course.id
    end

    test "transfer_payment_codes/3 refuses a source that is not in the project the caller authorized, and moves nothing",
         %{source: source, target: target} do
      {:ok, %{batch: batch, payments: [code]}} = Paywall.create_payment_code_batch(source.slug, 1)
      authorized_project = insert(:project, allow_transfer_payment_codes: true)

      assert {:error, :invalid_source} =
               Paywall.transfer_payment_codes(source.id, target.id, authorized_project.id)

      assert Repo.get!(PaymentCodeBatch, batch.id).section_id == source.id
      assert Repo.get!(Payment, code.id).section_id == source.id
    end

    test "transfer_payment_codes/3 refuses a transfer to the same template", %{source: source} do
      {:ok, %{batch: batch}} = Paywall.create_payment_code_batch(source.slug, 1)

      assert {:error, :same_template} =
               Paywall.transfer_payment_codes(source.id, source.id, source.base_project_id)

      assert Repo.get!(PaymentCodeBatch, batch.id).section_id == source.id
    end

    test "transfer_payment_codes/3 refuses when the project does not allow code transfers, and moves nothing",
         %{project: project, source: source, target: target} do
      {:ok, %{batch: batch, payments: [code]}} = Paywall.create_payment_code_batch(source.slug, 1)

      {:ok, _} =
        Oli.Authoring.Course.update_project(project, %{allow_transfer_payment_codes: false})

      assert {:error, :transfer_disabled} =
               Paywall.transfer_payment_codes(source.id, target.id, source.base_project_id)

      assert Repo.get!(PaymentCodeBatch, batch.id).section_id == source.id
      assert Repo.get!(Payment, code.id).section_id == source.id
    end

    @tag capture_log: true
    test "transfer_payment_codes/3 locks both templates in id order before moving anything, in one transaction",
         %{source: source, target: target} do
      handler = "transfer-codes-queries-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler,
        [:oli, :repo, :query],
        fn _, _, %{query: query, params: params}, owner ->
          case self() == owner do
            true -> send(owner, {:query, query, params})
            false -> :ok
          end
        end,
        self()
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      assert {:ok, 0} =
               Paywall.transfer_payment_codes(target.id, source.id, target.base_project_id)

      assert [
               {"begin", _},
               {lock, [ids]},
               {project_read, _},
               {move_batches, _},
               {move_payments, _},
               {"commit", _}
             ] = captured_queries()

      assert lock =~ ~s(FROM "sections")
      assert lock =~ ~r/ORDER BY \w+\."id" FOR UPDATE$/
      assert Enum.sort(ids) == Enum.sort([source.id, target.id])
      assert project_read =~ ~s(FROM "projects")
      assert move_batches =~ ~s(UPDATE "payment_code_batches")
      assert move_payments =~ ~s(UPDATE "payments")
    end
  end

  defp captured_queries(queries \\ []) do
    receive do
      {:query, query, params} -> captured_queries([{query, params} | queries])
    after
      0 -> Enum.reverse(queries)
    end
  end

  defp batch_rows(ids) do
    Repo.all(
      from b in PaymentCodeBatch,
        where: b.id in ^ids,
        order_by: b.id,
        select: map(b, [:id, :section_id, :name, :source, :created_by_author_id, :created_at])
    )
  end

  defp payment_rows(ids) do
    Repo.all(from p in Payment, where: p.id in ^ids, order_by: p.id)
    |> Enum.map(&Map.drop(Map.from_struct(&1), [:__meta__, :updated_at]))
  end

  defp redeem_into_transferred_enrollment(code) do
    [course, next_course] =
      for _ <- 1..2 do
        insert(:section, type: :enrollable, requires_payment: true, amount: Money.new(100, "USD"))
      end

    student = insert(:user)
    next_student = insert(:user)
    insert(:enrollment, user: student, section: course)
    insert(:enrollment, user: next_student, section: next_course)

    {:ok, _} = Paywall.redeem_code(to_human(code), student, course.slug)
    {:ok, _} = Transfer.transfer_enrollment(course, student.id, next_course, next_student.id)

    next_course
  end
end
