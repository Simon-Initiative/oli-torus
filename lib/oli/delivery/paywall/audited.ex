defmodule Oli.Delivery.Paywall.Audited do
  @moduledoc """
  Application boundary for audited administrative changes to paid access: the discounts of a
  product or an institution, the payment codes of a product, and the payment status an
  instructor or admin sets for a student.

  Each command checks that the record it changes belongs to the product, institution, or
  section it receives (otherwise `:not_found`), writes the change, and records its event in one
  transaction, so a change is never committed without its event:

    * a discount saved or removed records `discount_changed` with its type, percentage, amount,
      and paywall bypass before and after; a save that changes nothing records nothing;
    * a batch of codes records `payment_codes_generated` with the batch and its number of
      codes, and a transfer records `payment_codes_transferred` with the number of payments and
      batches moved and the target product; codes are never recorded;
    * a bypass or invalidation records `payment_status_changed` with the payment type before
      and after, and the student as affected person.

  A student's own payment and code redemption are not administrative changes and record
  nothing.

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

  alias Oli.Accounts.Author
  alias Oli.Auditing.Context
  alias Oli.Delivery.Paywall.Audited.{Discounts, Payments}
  alias Oli.Delivery.Paywall.{Discount, Payment, PaymentCodeBatch}
  alias Oli.Interop.ApiKey
  alias Oli.Delivery.Sections.Section
  alias Oli.Institutions.Institution

  @type owner :: {:product, %Section{}} | {:institution, %Institution{}}

  @type command_error ::
          :invalid_request
          | :not_found
          | {:invalid_batch_size}
          | {:invalid_product}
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

  @doc """
  Generates `count` payment codes (deferred payments) for the active product `product_slug`,
  from 1 to 500, in a new `PaymentCodeBatch` (`Oli.Delivery.Paywall.create_payment_code_batch/3`)
  and records `payment_codes_generated` in the same transaction. The batch source is `:api` for
  an API context and `:admin` otherwise, and its creator is the context's author, if any. The
  codes are returned to the caller and never recorded.

  Options:
    * `:api_key` - the `%ApiKey{}` a payments API request was authenticated with, recorded as a
      reference of the `api_client` actor (its ID and hint, never the key)

  Returns `{:error, {:invalid_batch_size}}` for a count out of range and
  `{:error, {:invalid_product}}` when the slug names no active product.
  """
  @spec generate_payment_codes(Context.t(), String.t(), integer(), keyword()) ::
          {:ok, [%Payment{}]} | {:error, command_error()}
  def generate_payment_codes(context, product_slug, count, opts \\ [])

  def generate_payment_codes(%Context{} = context, product_slug, count, opts)
      when is_binary(product_slug) and is_integer(count) and is_list(opts) do
    case Keyword.get(opts, :api_key) do
      key when is_nil(key) or is_struct(key, ApiKey) ->
        Payments.generate_codes(context, product_slug, count, opts)

      _key ->
        {:error, :invalid_request}
    end
  end

  def generate_payment_codes(%Context{}, product_slug, _count, opts)
      when is_binary(product_slug) and is_list(opts),
      do: {:error, {:invalid_batch_size}}

  def generate_payment_codes(_context, _product_slug, _count, _opts),
    do: {:error, :invalid_request}

  @doc """
  Creates a named batch of payment codes for the template in `scope` with
  `Oli.Delivery.Paywall.create_named_payment_code_batch/5`, recording `creator` as the admin who
  created it, and records `payment_codes_generated` in the same transaction. A batch replayed
  for an earlier submission of `request_id` was already recorded and records nothing.

  Returns what `Oli.Delivery.Paywall.create_named_payment_code_batch/5` returns.
  """
  @spec create_named_payment_code_batch(
          Context.t(),
          {:template, integer()},
          map(),
          %Author{},
          term()
        ) ::
          {:ok, %{batch: %PaymentCodeBatch{}, code_count: pos_integer()}}
          | {:error, command_error()}
  def create_named_payment_code_batch(
        %Context{} = context,
        {:template, template_id} = scope,
        attrs,
        %Author{} = creator,
        request_id
      )
      when is_integer(template_id) and is_map(attrs),
      do: Payments.generate_named_batch(context, scope, attrs, creator, request_id)

  def create_named_payment_code_batch(_context, _scope, _attrs, _creator, _request_id),
    do: {:error, :invalid_request}

  @doc """
  Moves the payment code batches and payments of `product` to the template `target_id` with
  `Oli.Delivery.Paywall.transfer_payment_codes/4`, and records `payment_codes_transferred` in
  the same transaction with the number of payments and batches moved. `project_id` is the
  product's project as the caller saw it when it checked the actor's access. Moving nothing
  records nothing.

  Returns `{:ok, n}`, where `n` is the number of batches plus the number of payments moved, or
  the errors of `Oli.Delivery.Paywall.transfer_payment_codes/4`.
  """
  @spec transfer_payment_codes(Context.t(), %Section{}, pos_integer(), integer()) ::
          {:ok, non_neg_integer()} | {:error, command_error()}
  def transfer_payment_codes(
        %Context{} = context,
        %Section{type: :blueprint} = product,
        target_id,
        project_id
      )
      when is_integer(target_id) and is_integer(project_id),
      do: Payments.transfer_codes(context, product, target_id, project_id)

  def transfer_payment_codes(_context, _product, _target_id, _project_id),
    do: {:error, :invalid_request}

  @doc """
  Grants the student of enrollment `enrollment_id` in `section` paid access without a payment
  (a `bypass` payment) and records `payment_status_changed`. `bypassed_by_user_id` is stored
  on the payment as before; the event names the actor of `context`.
  """
  @spec bypass_payment(Context.t(), %Section{}, pos_integer(), integer() | nil) ::
          {:ok, %Payment{}} | {:error, command_error()}
  def bypass_payment(
        %Context{} = context,
        %Section{} = section,
        enrollment_id,
        bypassed_by_user_id
      )
      when is_integer(enrollment_id),
      do: Payments.bypass(context, section, enrollment_id, bypassed_by_user_id)

  def bypass_payment(_context, _section, _enrollment_id, _bypassed_by_user_id),
    do: {:error, :invalid_request}

  @doc """
  Marks the active payment of enrollment `enrollment_id` in `section` as `invalidated`, so the
  student has not paid, and records `payment_status_changed`. `invalidated_by_user_id` is
  stored on the payment as before. Without an active payment the result is `:not_found`.
  """
  @spec invalidate_payment(Context.t(), %Section{}, pos_integer(), integer() | nil) ::
          {:ok, %Payment{}} | {:error, command_error()}
  def invalidate_payment(
        %Context{} = context,
        %Section{} = section,
        enrollment_id,
        invalidated_by_user_id
      )
      when is_integer(enrollment_id),
      do: Payments.invalidate(context, section, enrollment_id, invalidated_by_user_id)

  def invalidate_payment(_context, _section, _enrollment_id, _invalidated_by_user_id),
    do: {:error, :invalid_request}

  defp valid_owner?({:product, %Section{type: :blueprint}}), do: true
  defp valid_owner?({:institution, %Institution{}}), do: true
  defp valid_owner?(_owner), do: false
end
