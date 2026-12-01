defmodule Oli.Delivery.PaywallConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.{Payment, PaymentCodeBatch}
  alias Oli.Delivery.Sections.Section
  alias Oli.Repo

  setup do
    product =
      unboxed(fn ->
        Repo.insert!(%Section{
          title: "Concurrent payment codes",
          slug: "concurrent-payment-codes-#{System.unique_integer([:positive])}",
          type: :blueprint,
          status: :active,
          requires_payment: true,
          amount: Money.new(100, "USD")
        })
      end)

    on_exit(fn ->
      unboxed(fn ->
        Repo.delete_all(from p in Payment, where: p.section_id == ^product.id)
        Repo.delete_all(from b in PaymentCodeBatch, where: b.section_id == ^product.id)
        Repo.delete_all(from s in Section, where: s.id == ^product.id)
      end)
    end)

    %{product: product}
  end

  test "a creator that draws codes another creator has not committed yet starts again with new codes",
       %{product: product} do
    parent = self()

    first =
      Task.async(fn ->
        unboxed(fn ->
          Repo.transaction(fn ->
            Repo.query!("SELECT setseed(0.42)")
            {:ok, created} = Paywall.create_payment_code_batch(product.slug, 5)
            send(parent, :first_inserted)

            receive do
              :commit -> created
            end
          end)
        end)
      end)

    assert_receive :first_inserted, 5_000

    second =
      Task.async(fn ->
        unboxed(fn ->
          %{rows: [[backend_pid]]} = Repo.query!("SELECT pg_backend_pid()")
          send(parent, {:second_backend, backend_pid})
          Repo.query!("SELECT setseed(0.42)")
          Paywall.create_payment_code_batch(product.slug, 5)
        end)
      end)

    assert_receive {:second_backend, second_backend}, 5_000
    await_lock_wait(second_backend)
    send(first.pid, :commit)

    assert {:ok, %{batch: first_batch, payments: first_payments}} = Task.await(first, 5_000)
    assert {:ok, %{batch: second_batch, payments: second_payments}} = Task.await(second, 5_000)

    first_codes = MapSet.new(first_payments, & &1.code)
    second_codes = MapSet.new(second_payments, & &1.code)

    assert MapSet.size(first_codes) == 5
    assert MapSet.size(second_codes) == 5
    assert MapSet.disjoint?(first_codes, second_codes)

    unboxed(fn ->
      assert Repo.all(
               from b in PaymentCodeBatch,
                 where: b.section_id == ^product.id,
                 select: b.id,
                 order_by: b.id
             ) == Enum.sort([first_batch.id, second_batch.id])

      assert Repo.all(
               from p in Payment,
                 where: p.section_id == ^product.id,
                 select: {p.payment_code_batch_id, count(p.id)},
                 group_by: p.payment_code_batch_id,
                 order_by: p.payment_code_batch_id
             ) == Enum.sort([{first_batch.id, 5}, {second_batch.id, 5}])
    end)
  end

  defp await_lock_wait(backend_pid, attempts_left \\ 500)

  defp await_lock_wait(backend_pid, 0),
    do: flunk("backend #{backend_pid} never waited on a lock")

  defp await_lock_wait(backend_pid, attempts_left) do
    %{rows: rows} =
      unboxed(fn ->
        Repo.query!("SELECT wait_event_type FROM pg_stat_activity WHERE pid = $1", [backend_pid])
      end)

    case rows do
      [["Lock"]] ->
        :ok

      _ ->
        Process.sleep(10)
        await_lock_wait(backend_pid, attempts_left - 1)
    end
  end

  defp unboxed(fun), do: Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fun)
end
