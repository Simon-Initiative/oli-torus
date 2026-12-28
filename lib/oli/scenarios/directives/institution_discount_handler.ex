defmodule Oli.Scenarios.Directives.InstitutionDiscountHandler do
  @moduledoc """
  Handles institution discount directives for products.
  """

  alias Oli.Accounts.Author
  alias Oli.Auditing.Context
  alias Oli.Delivery.Paywall.Audited
  alias Oli.Scenarios.Directives.DirectiveAttrs
  alias Oli.Scenarios.DirectiveTypes.InstitutionDiscountDirective
  alias Oli.Scenarios.Engine

  def handle(
        %InstitutionDiscountDirective{
          institution: institution_name,
          product: product_name,
          type: type,
          percentage: percentage,
          amount: amount,
          bypass_paywall: bypass_paywall
        },
        state
      ) do
    case {Engine.get_institution(state, institution_name),
          Engine.get_product(state, product_name)} do
      {nil, _} ->
        {:error, "Institution '#{institution_name}' not found"}

      {_, nil} ->
        {:error, "Product '#{product_name}' not found"}

      {institution, product} ->
        attrs =
          %{type: type, percentage: percentage, amount: amount, bypass_paywall: bypass_paywall}
          |> DirectiveAttrs.discount_attrs()
          |> Map.put(:institution_id, institution.id)

        case Audited.save_discount(audit_context(state), {:product, product}, attrs) do
          {:ok, _discount} ->
            {:ok, state}

          {:error, reason} ->
            {:error, "Failed to create institution discount: #{inspect(reason)}"}
        end
    end
  end

  defp audit_context(%{current_author: %Author{} = author}),
    do: Context.for_actor(author, source: :scenario)

  defp audit_context(_state), do: Context.for_system(:playwright_setup, source: :scenario)
end
