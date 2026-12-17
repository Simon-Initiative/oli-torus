defmodule Oli.Delivery.Paywall.Audited.Payments do
  @moduledoc false
  # Payment codes and manual payment status for `Oli.Delivery.Paywall.Audited`. Code generation
  # and transfer run `Oli.Delivery.Paywall`'s batch-aware functions and record their events
  # inside the same transaction; the bypass and invalidation writes moved from
  # `OliWeb.Components.Delivery.Actions` and change only an enrollment of the section received.

  import Ecto.Query, only: [from: 2]
  import Oli.Delivery.Paywall.Audited.Support, only: [record: 2, transaction: 1]

  alias Oli.Accounts.Author
  alias Oli.Auditing.{Changes, Context}
  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.Payment
  alias Oli.Delivery.Sections.{Enrollment, Section}
  alias Oli.Interop.ApiKey
  alias Oli.Repo

  def generate_codes(%Context{} = context, product_slug, number_of_codes, opts) do
    outside_transaction(fn ->
      batch_opts = [
        source: batch_source(context),
        created_by_author_id: context.author_id,
        after_insert: fn product, %{batch: batch, payments: payments} ->
          record_generation(context, product, batch, length(payments), opts)
        end
      ]

      case Paywall.create_payment_code_batch(product_slug, number_of_codes, batch_opts) do
        {:ok, %{payments: payments}} -> {:ok, payments}
        {:error, _} = error -> error
      end
    end)
  end

  def generate_named_batch(%Context{} = context, scope, attrs, %Author{} = creator, request_id) do
    outside_transaction(fn ->
      Paywall.create_named_payment_code_batch(scope, attrs, creator, request_id,
        after_insert: fn product, %{batch: batch, payments: payments} ->
          record_generation(context, product, batch, length(payments), [])
        end
      )
    end)
  end

  def transfer_codes(%Context{} = context, %Section{} = product, target_id, project_id) do
    outside_transaction(fn ->
      Paywall.transfer_payment_codes(product.id, target_id, project_id,
        after_transfer: fn source, target, moved ->
          record_transfer(context, source, target, moved)
        end
      )
    end)
  end

  def bypass(%Context{} = context, %Section{} = section, enrollment_id, bypassed_by_user_id) do
    transaction(fn ->
      with %Enrollment{} = enrollment <- lock_enrollment(section, enrollment_id),
           before = active_payment(enrollment.id),
           :ok <- if(before, do: {:error, :already_paid}, else: :ok),
           {:ok, payment} <-
             Paywall.create_payment(%{
               type: :bypass,
               generation_date: DateTime.utc_now(),
               application_date: DateTime.utc_now(),
               amount: Money.new(0, "USD"),
               section_id: section.id,
               enrollment_id: enrollment.id,
               bypassed_by_user_id: bypassed_by_user_id
             }),
           :ok <- record_status(context, section, enrollment, before, payment) do
        {:ok, payment}
      end
    end)
  end

  def invalidate(
        %Context{} = context,
        %Section{} = section,
        enrollment_id,
        invalidated_by_user_id
      ) do
    transaction(fn ->
      with %Enrollment{} = enrollment <- lock_enrollment(section, enrollment_id),
           %Payment{} = active <- active_payment(enrollment.id) || {:error, :not_found},
           {:ok, payment} <-
             Paywall.update_payment(active, %{
               type: :invalidated,
               invalidated_by_user_id: invalidated_by_user_id
             }),
           :ok <- record_status(context, section, enrollment, active, payment) do
        {:ok, payment}
      end
    end)
  end

  # Code generation and transfers run their own transactions (see `Oli.Delivery.Paywall`), so
  # their events are recorded inside them; like the other commands, they never join a caller's.
  defp outside_transaction(fun) do
    case Repo.in_transaction?() do
      true -> {:error, :nested_transaction}
      false -> fun.()
    end
  end

  defp batch_source(%Context{source: :api}), do: :api
  defp batch_source(%Context{}), do: :admin

  defp lock_enrollment(section, enrollment_id) do
    from(e in Enrollment,
      where: e.id == ^enrollment_id and e.section_id == ^section.id,
      lock: "FOR UPDATE"
    )
    |> Repo.one() || {:error, :not_found}
  end

  # The payment `Oli.Delivery.Paywall.get_active_payment_for/2` reads, locked
  defp active_payment(enrollment_id) do
    from(p in Payment,
      where: p.enrollment_id == ^enrollment_id and p.type != :invalidated,
      order_by: [desc: p.id],
      limit: 1,
      lock: "FOR UPDATE"
    )
    |> Repo.one()
  end

  defp record_generation(context, product, batch, count, opts) do
    record(context, %{
      event_type: :payment_codes_generated,
      entity: {:payment_code_batch, batch.id, %{name: batch.name}},
      scope: scope(product),
      event_key: "product:#{product.id}:payment_codes_generated",
      refs: credential_refs(Keyword.get(opts, :api_key)),
      details: %{"code_count" => count}
    })
  end

  defp credential_refs(%ApiKey{id: id, hint: hint}),
    do: [%{role: :credential, type: :api_key, id: id, label: hint}]

  defp credential_refs(nil), do: []

  defp record_transfer(_context, _product, _target, %{batches: 0, payments: 0}), do: :ok

  defp record_transfer(context, product, target, %{batches: batches, payments: payments}) do
    record(context, %{
      event_type: :payment_codes_transferred,
      entity: {:product, product.id, %{title: product.title, slug: product.slug}},
      scope: scope(product),
      event_key: "product:#{product.id}:payment_codes_transferred:#{target.id}",
      refs: [%{role: :destination, type: :product, id: target.id, label: target.title}],
      details: %{"transferred_count" => payments, "transferred_batch_count" => batches}
    })
  end

  defp record_status(context, section, enrollment, before, payment) do
    record(context, %{
      event_type: :payment_status_changed,
      entity: {:enrollment, enrollment.id, %{}},
      scope: scope(section),
      affected: {:user, enrollment.user_id},
      event_key: "enrollment:#{enrollment.id}:payment_status_changed",
      changes: Changes.diff(%{type: before && before.type}, payment, %{type: :value})
    })
  end

  defp scope(section) do
    %{
      section_id: section.id,
      project_id: section.base_project_id,
      institution_id: section.institution_id
    }
    |> Map.reject(fn {_column, value} -> not is_integer(value) end)
  end
end
