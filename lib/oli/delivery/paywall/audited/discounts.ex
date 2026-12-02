defmodule Oli.Delivery.Paywall.Audited.Discounts do
  @moduledoc false
  # Discounts of products and institutions for `Oli.Delivery.Paywall.Audited`. Moved here from
  # `Oli.Delivery.Paywall`: `create_or_update_discount/1` and `delete_discount/1`, with the
  # writers only tests used (`create_discount/1` and `update_discount/2`). The discount to
  # change is now looked up within the product or institution received, so a discount ID of
  # another product is `:not_found`.

  import Ecto.Query, only: [from: 2]

  alias Oli.Auditing
  alias Oli.Auditing.{Changes, Context}
  alias Oli.Delivery.Paywall.Discount
  alias Oli.Repo

  @fields ~w(type percentage amount bypass_paywall)

  def save(%Context{} = context, owner, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
    {section_id, institution_id} = keys(owner, attrs)

    transaction(fn ->
      before = lock(owner_query(section_id, institution_id))

      changeset =
        (before || %Discount{})
        |> Discount.changeset(
          attrs
          |> Map.take(@fields)
          |> Map.merge(%{"section_id" => section_id, "institution_id" => institution_id})
        )

      with {:ok, discount} <- Repo.insert_or_update(changeset),
           :ok <- record(context, owner, discount.id, before, discount) do
        {:ok, discount}
      end
    end)
  end

  def delete(%Context{} = context, owner, discount_id) do
    transaction(fn ->
      with %Discount{} = discount <-
             lock(discount_query(owner, discount_id)) || {:error, :not_found},
           {:ok, deleted} <- Repo.delete(discount),
           :ok <- record(context, owner, discount.id, discount, nil) do
        {:ok, deleted}
      end
    end)
  end

  # The product's discount for an institution, or the institution's discount for all products
  defp keys({:product, product}, attrs), do: {product.id, to_id(attrs["institution_id"])}
  defp keys({:institution, institution}, _attrs), do: {nil, institution.id}

  defp to_id(id) when is_integer(id), do: id

  defp to_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {id, ""} -> id
      _ -> nil
    end
  end

  defp to_id(_id), do: nil

  defp owner_query(_section_id, nil), do: nil

  defp owner_query(nil, institution_id),
    do: from(d in Discount, where: d.institution_id == ^institution_id and is_nil(d.section_id))

  defp owner_query(section_id, institution_id),
    do:
      from(d in Discount,
        where: d.section_id == ^section_id and d.institution_id == ^institution_id
      )

  defp discount_query({:product, product}, id),
    do: from(d in Discount, where: d.id == ^id and d.section_id == ^product.id)

  defp discount_query({:institution, institution}, id),
    do:
      from(d in Discount,
        where: d.id == ^id and d.institution_id == ^institution.id and is_nil(d.section_id)
      )

  defp lock(nil), do: nil
  defp lock(query), do: query |> Ecto.Query.lock("FOR UPDATE") |> Repo.one()

  defp record(context, owner, discount_id, before, after_state) do
    proposal = %{
      event_type: :discount_changed,
      entity: {:discount, discount_id, %{}},
      scope: scope(owner, before || after_state),
      event_key: "discount:#{discount_id}:changed",
      changes: changes(before, after_state)
    }

    with {:ok, changeset} <- Auditing.build(context, proposal),
         {:ok, _event} <- Auditing.insert(changeset) do
      :ok
    else
      {:error, :no_changes} -> :ok
      error -> error
    end
  end

  # A created discount records only the fields it sets, a deleted one only those it had
  defp changes(before, after_state) do
    policy = %{type: :value, percentage: :value, bypass_paywall: :value}

    before
    |> Changes.diff(after_state, policy)
    |> Map.merge(Changes.diff_money(before, after_state, :amount))
    |> Map.reject(fn {_field, record} ->
      (is_nil(before) and record["after"] == nil) or
        (is_nil(after_state) and record["before"] == nil)
    end)
  end

  defp scope({:product, product}, discount) do
    %{
      section_id: product.id,
      project_id: product.base_project_id,
      institution_id: discount.institution_id
    }
    |> Map.reject(fn {_column, value} -> not is_integer(value) end)
  end

  defp scope({:institution, institution}, _discount), do: %{institution_id: institution.id}

  defp transaction(fun) do
    case Repo.in_transaction?() do
      true ->
        {:error, :nested_transaction}

      false ->
        Repo.transaction(fn ->
          case fun.() do
            {:ok, result} -> result
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
    end
  end
end
