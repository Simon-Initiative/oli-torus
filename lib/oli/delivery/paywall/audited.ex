defmodule Oli.Delivery.Paywall.Audited do
  @moduledoc """
  Application boundary for audited administrative changes to paid access: the discounts of a
  product or an institution.

  Each command locks the record it changes, which must belong to the product or institution it
  receives (otherwise `:not_found`), writes the change, and records its event in one
  transaction, so a change is never committed without its event. A discount saved or removed
  records `discount_changed` with its type, percentage, amount, and paywall bypass before and
  after; a save that changes nothing records nothing.

  Commands do not authorize the actor: callers keep their existing authorization. The writes
  moved into private modules under this namespace; the Boundary compiler rejects references to
  those modules from outside the facade. It does not detect writes through other public
  functions or the Repo; the caller inventory covers those.
  """

  # This configuration is what makes CI fail when code outside this facade references its
  # private modules.
  # Keep the boundary top-level and never export internal modules. Outgoing checks are off
  # because this boundary calls into Oli, which depends on it; incoming checks stay on.
  use Boundary, top_level?: true, exports: [], check: [out: false]

  alias Oli.Auditing.Context
  alias Oli.Delivery.Paywall.Audited.Discounts
  alias Oli.Delivery.Paywall.Discount
  alias Oli.Delivery.Sections.Section
  alias Oli.Institutions.Institution

  @type owner :: {:product, %Section{}} | {:institution, %Institution{}}

  @type command_error ::
          :invalid_request
          | :not_found
          | :nested_transaction
          | Ecto.Changeset.t()
          | Oli.Auditing.Error.t()
          | term()

  @doc """
  Creates or updates the discount of `owner` from `attrs` (`type`, `percentage`, `amount`,
  `bypass_paywall`, and, for a product, the `institution_id` it applies to; other keys are
  ignored) and records `discount_changed`. A product has at most one discount per institution;
  an institution has one discount for all its products.
  """
  @spec save_discount(Context.t(), owner(), map()) ::
          {:ok, %Discount{}} | {:error, command_error()}
  def save_discount(%Context{} = context, owner, attrs) when is_map(attrs) do
    case valid_owner?(owner) do
      true -> Discounts.save(context, owner, attrs)
      false -> {:error, :invalid_request}
    end
  end

  def save_discount(_context, _owner, _attrs), do: {:error, :invalid_request}

  @doc """
  Deletes the discount `discount_id` of `owner` and records `discount_changed`. A discount of
  another product or institution is `:not_found`.
  """
  @spec delete_discount(Context.t(), owner(), pos_integer()) ::
          {:ok, %Discount{}} | {:error, command_error()}
  def delete_discount(%Context{} = context, owner, discount_id) when is_integer(discount_id) do
    case valid_owner?(owner) do
      true -> Discounts.delete(context, owner, discount_id)
      false -> {:error, :invalid_request}
    end
  end

  def delete_discount(_context, _owner, _discount_id), do: {:error, :invalid_request}

  defp valid_owner?({:product, %Section{type: :blueprint}}), do: true
  defp valid_owner?({:institution, %Institution{}}), do: true
  defp valid_owner?(_owner), do: false
end
