defmodule Oli.Delivery.Paywall.Audited.Payments do
  @moduledoc false
  # Payment codes and manual payment status for `Oli.Delivery.Paywall.Audited`. Code generation
  # and transfer moved here from `Oli.Delivery.Paywall` (`create_payment_codes/2` and
  # `transfer_payment_codes/2`); the bypass and invalidation writes moved from
  # `OliWeb.Components.Delivery.Actions`. A transfer now moves the product's payments only to
  # another product of the same base project, as the product page lists. The bypass
  # and invalidation change only an enrollment of the section received.

  import Ecto.Query, only: [from: 2]
  import Oli.Delivery.Paywall.Audited.Support, only: [record: 2, transaction: 1]

  require Logger

  alias Oli.Auditing.{Changes, Context}
  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.Payment
  alias Oli.Delivery.Sections.{Blueprint, Enrollment, Section}
  alias Oli.Interop.ApiKey
  alias Oli.Repo

  @maximum_batch_size 500

  def generate_codes(_context, _product_slug, number_of_codes, _opts)
      when number_of_codes <= 0,
      do: {:error, {:invalid_batch_size}}

  def generate_codes(_context, _product_slug, number_of_codes, _opts)
      when number_of_codes > @maximum_batch_size,
      do: {:error, {:invalid_batch_size}}

  def generate_codes(%Context{} = context, product_slug, number_of_codes, opts) do
    case Blueprint.get_active_blueprint(product_slug) do
      nil ->
        {:error, {:invalid_product}}

      %Section{} = section ->
        create_codes_for_section(context, section, number_of_codes, opts)
    end
  end

  def transfer_codes(%Context{} = context, %Section{} = product, target_id) do
    transaction(fn ->
      with %Section{} = target <- target_product(product, target_id) || {:error, :not_found},
           {count, _} <-
             Repo.update_all(
               from(p in Payment, where: p.section_id == ^product.id),
               set: [section_id: target.id]
             ),
           :ok <- record_transfer(context, product, target, count) do
        {:ok, count}
      end
    end)
  end

  def bypass(%Context{} = context, %Section{} = section, enrollment_id, bypassed_by_user_id) do
    transaction(fn ->
      with %Enrollment{} = enrollment <- lock_enrollment(section, enrollment_id),
           before = active_payment(enrollment.id),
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

  defp create_codes_for_section(
         context,
         %Section{id: id, amount: amount} = section,
         number_of_codes,
         opts
       ) do
    now = Oli.DateTime.utc_now()

    transaction(fn ->
      case unique_codes(number_of_codes) do
        {:ok, codes} ->
          result =
            Enum.reverse(codes)
            |> Enum.reduce_while([], fn code, all ->
              case Paywall.create_payment(%{
                     type: :deferred,
                     code: code,
                     generation_date: now,
                     application_date: nil,
                     amount: amount,
                     section_id: id,
                     enrollment_id: nil
                   }) do
                {:ok, payment} -> {:cont, [payment | all]}
                {:error, e} -> {:halt, {:error, e}}
              end
            end)

          with all when is_list(all) <- result,
               :ok <- record_generation(context, section, length(all), opts) do
            {:ok, all}
          end

        {:error, e} ->
          {:error, e}
      end
    end)
  end

  defp unique_codes(count) do
    # Generate a batch of unique integer codes, in one query
    query =
      Ecto.Adapters.SQL.query(
        Oli.Repo,
        "SELECT * FROM (SELECT trunc(random() * (10000000000 - 100000000) + 100000000) AS new_id
        FROM generate_series(1, #{count})) AS x
        WHERE x.new_id NOT IN (SELECT code FROM payments WHERE type = \'deferred\')",
        []
      )

    case query do
      {:ok, %{num_rows: ^count, rows: rows}} ->
        {:ok, List.flatten(rows) |> Enum.map(fn c -> trunc(c) end)}

      {:error, e} ->
        Logger.error("could not generate random codes: #{inspect(e)}")

        {:error, "could not generate random codes"}
    end
  end

  # Another product of the same base project, as the product page lists them
  defp target_product(product, target_id) do
    case to_id(target_id) do
      nil ->
        nil

      id ->
        Repo.one(
          from(s in Section,
            where:
              s.id == ^id and s.id != ^product.id and s.type == :blueprint and
                s.base_project_id == ^product.base_project_id
          )
        )
    end
  end

  defp to_id(id) when is_integer(id), do: id

  defp to_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {id, ""} -> id
      _ -> nil
    end
  end

  defp to_id(_id), do: nil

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

  defp record_generation(context, section, count, opts) do
    record(context, %{
      event_type: :payment_codes_generated,
      entity: {:payment_code_batch, context.operation_id, %{}},
      scope: scope(section),
      event_key: "product:#{section.id}:payment_codes_generated",
      refs: credential_refs(Keyword.get(opts, :api_key)),
      details: %{"code_count" => count}
    })
  end

  defp credential_refs(%ApiKey{id: id, hint: hint}),
    do: [%{role: :credential, type: :api_key, id: id, label: hint}]

  defp credential_refs(nil), do: []

  defp record_transfer(_context, _product, _target, 0), do: :ok

  defp record_transfer(context, product, target, count) do
    record(context, %{
      event_type: :payment_codes_transferred,
      entity: {:product, product.id, %{title: product.title, slug: product.slug}},
      scope: scope(product),
      event_key: "product:#{product.id}:payment_codes_transferred:#{target.id}",
      refs: [%{role: :destination, type: :product, id: target.id, label: target.title}],
      details: %{"transferred_count" => count}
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
