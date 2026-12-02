defmodule Oli.Delivery.TransferTest do
  use Oli.DataCase

  import Oli.Factory

  alias Oli.Delivery.{Paywall, Transfer}
  alias Oli.Delivery.Paywall.Payment

  describe "transfer_enrollment/4" do
    test "moves a redeemed code to the target enrollment and keeps the code in its batch" do
      product =
        insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(100, "USD"))

      [source, target] =
        for _ <- 1..2 do
          insert(:section,
            type: :enrollable,
            requires_payment: true,
            amount: Money.new(100, "USD")
          )
        end

      student = insert(:user)
      target_student = insert(:user)
      insert(:enrollment, user: student, section: source)
      target_enrollment = insert(:enrollment, user: target_student, section: target)

      {:ok, %{batch: batch, payments: [code]}} =
        Paywall.create_payment_code_batch(product.slug, 1)

      {:ok, _} = Paywall.redeem_code(Payment.to_human_readable(code.code), student, source.slug)

      assert {:ok, _} =
               Transfer.transfer_enrollment(source, student.id, target, target_student.id)

      moved = Repo.get!(Payment, code.id)

      assert {moved.enrollment_id, moved.section_id, moved.payment_code_batch_id} ==
               {target_enrollment.id, target.id, batch.id}
    end

    @tag capture_log: true
    test "locks both enrollments in id order, without blocking foreign-key checks" do
      [source, target] = for _ <- 1..2, do: insert(:section, type: :enrollable)
      student = insert(:user)
      target_student = insert(:user)
      source_enrollment = insert(:enrollment, user: student, section: source)
      target_enrollment = insert(:enrollment, user: target_student, section: target)

      handler = "transfer-locks-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler,
        [:oli, :repo, :query],
        fn _, _, %{query: query, params: params}, owner ->
          case self() == owner and query =~ " FOR " do
            true -> send(owner, {:locking_query, query, params})
            false -> :ok
          end
        end,
        self()
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      assert {:ok, _} =
               Transfer.transfer_enrollment(source, student.id, target, target_student.id)

      assert_received {:locking_query, lock, [ids]}
      refute_received {:locking_query, _, _}

      assert lock =~ ~s(FROM "enrollments")
      assert lock =~ ~r/ORDER BY \w+\."id" FOR NO KEY UPDATE$/
      assert Enum.sort(ids) == Enum.sort([source_enrollment.id, target_enrollment.id])
    end
  end
end
