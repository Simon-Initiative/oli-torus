defmodule Oli.Delivery.Paywall do
  import Ecto.Query, warn: false

  require Logger

  alias Oli.Repo
  alias Oli.Repo.{Paging, Sorting}
  alias Oli.Accounts.{Author, User}
  alias Oli.Delivery.Paywall.Payment
  alias Oli.Delivery.Paywall.PaymentCodeBatch
  alias Oli.Delivery.Paywall.Discount
  alias Oli.Delivery.Sections.Section
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Enrollment
  alias Oli.Institutions.Institution
  alias Oli.Delivery.Paywall.AccessSummary

  @maximum_batch_size 500
  @maximum_named_batch_size 2_500
  @maximum_code_generation_attempts 3
  @maximum_bigint 9_223_372_036_854_775_807

  @doc """
  Summarizes a users ability to access a course section, taking into account the paywall configuration
  for that course section.

  Platform roles are loaded when needed, so callers may pass a user without
  preloaded associations.

  Returns an `%AccessSummary` struct which details the following:
  1. Whether or not the user can access the course material
  2. A reason for why the user can or cannot access
  3. The number of days remaining (in whole numbers) if the user is accessing the material
     during a grace period window
  """
  def summarize_access(_, %Section{requires_payment: false}), do: AccessSummary.build_no_paywall()

  def summarize_access(
        %User{id: id} = user,
        %Section{slug: slug, requires_payment: true, amount: amount} = section
      ) do
    user = Repo.preload(user, :platform_roles)

    if Oli.Delivery.AuthorizationPolicy.access(user, :bypass_paywall, section) do
      AccessSummary.instructor()
    else
      enrollment = Sections.get_enrollment(slug, id)

      if is_nil(enrollment) and section.requires_enrollment do
        AccessSummary.not_enrolled()
      else
        if section.pay_by_institution do
          AccessSummary.pay_by_institution()
        else
          if has_zero_cost?(amount) do
            AccessSummary.has_zero_cost()
          else
            if has_paid?(enrollment) do
              AccessSummary.paid()
            else
              if within_grace_period?(enrollment, section) do
                grace_period_seconds_remaining(enrollment, section)
                |> AccessSummary.within_grace()
              else
                AccessSummary.not_paid()
              end
            end
          end
        end
      end
    end
  end

  @doc """
  Summarizes course access using an already fetched role, enrollment and payment.
  Platform roles are loaded when needed for the administrator check, just as in
  `summarize_access/2`.
  """
  @spec summarize_access(
          %User{} | nil,
          %Section{},
          integer() | nil,
          %Enrollment{} | nil,
          %Payment{} | nil
        ) :: %AccessSummary{}
  def summarize_access(_, %Section{requires_payment: false}, _, _, _),
    do: AccessSummary.build_no_paywall()

  def summarize_access(
        %User{} = user,
        %Section{requires_payment: true, amount: amount} = section,
        _user_role_id,
        enrollment,
        payment
      ) do
    actor =
      case enrollment do
        %Enrollment{context_roles: roles, user: %User{platform_roles: platform}}
        when is_list(roles) and is_list(platform) ->
          enrollment

        _ ->
          user
      end

    if Oli.Delivery.AuthorizationPolicy.access(actor, :bypass_paywall, section) do
      AccessSummary.instructor()
    else
      if is_nil(enrollment) and section.requires_enrollment do
        AccessSummary.not_enrolled()
      else
        if section.pay_by_institution do
          AccessSummary.pay_by_institution()
        else
          case payment do
            %Payment{} ->
              AccessSummary.paid()

            _ ->
              if has_zero_cost?(amount) do
                AccessSummary.has_zero_cost()
              else
                if within_grace_period?(enrollment, section) do
                  grace_period_seconds_remaining(enrollment, section)
                  |> AccessSummary.within_grace()
                else
                  AccessSummary.not_paid()
                end
              end
          end
        end
      end
    end
  end

  def has_paid?(nil), do: false

  def has_paid?(%Enrollment{id: id}) do
    query =
      from(
        p in Payment,
        where: p.enrollment_id == ^id and p.type != :invalidated,
        limit: 1
      )

    case Repo.all(query) do
      [] -> false
      _ -> true
    end
  end

  defp has_zero_cost?(nil), do: true

  defp has_zero_cost?(amount), do: Money.zero?(amount)

  defp within_grace_period?(nil, _), do: false

  defp within_grace_period?(_, %Section{has_grace_period: false}), do: false

  defp within_grace_period?(%Enrollment{inserted_at: inserted_at}, %Section{
         grace_period_days: days,
         grace_period_strategy: strategy,
         start_date: start_date
       }) do
    case strategy do
      :relative_to_section ->
        case start_date do
          nil ->
            false

          _ ->
            case Date.compare(Oli.Date.utc_today(), Date.add(start_date, days)) do
              :lt -> true
              :eq -> true
              _ -> false
            end
        end

      :relative_to_student ->
        Date.compare(Oli.Date.utc_today(), Date.add(inserted_at, days)) == :lt
    end
  end

  defp grace_period_seconds_remaining(%Enrollment{inserted_at: inserted_at}, %Section{
         grace_period_days: days,
         grace_period_strategy: strategy,
         start_date: start_date
       }) do
    case strategy do
      :relative_to_section ->
        case start_date do
          nil ->
            0

          _ ->
            -DateTime.diff(Oli.DateTime.utc_now(), DateTime.add(start_date, days * 24 * 60 * 60))
        end

      :relative_to_student ->
        -DateTime.diff(Oli.DateTime.utc_now(), DateTime.add(inserted_at, days * 24 * 60 * 60))
    end
  end

  @doc """
  Generates a batch of payment codes (aka deferred payments) for an active product.

  Kept for existing callers: it creates one `PaymentCodeBatch` through
  `create_payment_code_batch/3` and returns only its codes.

  Returns {:ok, [%Payment{}]} on successful creation.

  Can return one of the following specific error conditions:

  {:error, {:invalid_batch_size}} - when the batch size is not valid
  {:error, {:invalid_product}} - when the product slug does not reference a valid product
  {:error, e} - on a database error encountered during creatinon of the payment

  """
  def create_payment_codes(product_slug, number_of_codes) do
    case create_payment_code_batch(product_slug, number_of_codes) do
      {:ok, %{payments: payments}} -> {:ok, payments}
      {:error, _} = error -> error
    end
  end

  @doc """
  Creates `number_of_codes` payment codes for the active product `product_slug` together with the
  `PaymentCodeBatch` that holds them, in one transaction: either the batch and all its codes are
  stored, or nothing is.

  Options:

    * `:source` - `:admin` (default) or `:api`
    * `:created_by_author_id` - the author who creates the codes, or nil
    * `:name` - the batch name; when nil, a name is generated from the source and the creation
      time, e.g. "Codes created 2026-12-01 14:05 UTC" or "API codes created 2026-12-01 14:05 UTC"
    * `:after_insert` - a function called with the locked product and
      `%{batch: batch, payments: payments}` inside the attempt's transaction, after the codes are
      stored; it returns `:ok`, or `{:error, reason}` to roll the attempt back and return the
      error. `Oli.Delivery.Paywall.Audited` uses it to record the creation with the codes.

  Each attempt runs in its own transaction. When another creator stores one of the drawn codes
  first (`unique_violation`) or the two creators deadlock (`deadlock_detected`), the attempt is
  rolled back entirely and a new one draws new codes, up to #{@maximum_code_generation_attempts}
  attempts.

  Returns `{:ok, %{batch: %PaymentCodeBatch{}, payments: [%Payment{}]}}`, or:

    * `{:error, {:invalid_batch_size}}` - the number of codes is not an integer between 1 and 500
    * `{:error, {:invalid_product}}` - the slug is not an active product
    * `{:error, {:code_generation_failed}}` - no attempt could store a full set of new codes
    * `{:error, %Ecto.Changeset{}}` - the codes or the batch are invalid (e.g. a product without
      a price)
    * `{:error, e}` - a database error while generating the codes
  """
  def create_payment_code_batch(product_slug, number_of_codes, opts \\ [])

  def create_payment_code_batch(_, number_of_codes, _)
      when not is_integer(number_of_codes) or number_of_codes <= 0 or
             number_of_codes > @maximum_batch_size,
      do: {:error, {:invalid_batch_size}}

  def create_payment_code_batch(product_slug, number_of_codes, opts),
    do: attempt_code_batch({:slug, product_slug}, number_of_codes, opts, 1)

  @doc """
  Returns a changeset for the named batch creation form, validating `"quantity"` (or `:quantity`)
  and `"name"` (or `:name`) the same way `create_named_payment_code_batch/4` does.

  The quantity must be a whole number from 1 to #{@maximum_named_batch_size}; the name is trimmed
  and must be present and at most 255 characters. Error messages are the ones shown to admins.
  Valid changes hold `:quantity` as an integer and `:name` as the trimmed string.
  """
  @spec change_named_code_batch(map()) :: Ecto.Changeset.t()
  def change_named_code_batch(attrs \\ %{}) do
    quantity = named_batch_input(attrs, :quantity)

    # Both inputs are kept in the changeset's params, as entered, so a form can show them again.
    {%{}, %{quantity: :integer, name: :string}}
    |> Ecto.Changeset.cast(
      %{"name" => named_batch_input(attrs, :name), "quantity" => quantity},
      [:name]
    )
    |> Ecto.Changeset.update_change(:name, &String.trim/1)
    |> Ecto.Changeset.validate_required(:name, message: "Enter a batch name.")
    |> Ecto.Changeset.validate_length(:name,
      max: 255,
      count: :codepoints,
      message: "Enter a batch name of 255 characters or fewer."
    )
    |> put_named_batch_quantity(quantity)
  end

  defp named_batch_input(attrs, key) when is_map(attrs),
    do: Map.get(attrs, Atom.to_string(key), Map.get(attrs, key))

  defp named_batch_input(_attrs, _key), do: nil

  defp put_named_batch_quantity(changeset, quantity) do
    case parse_named_batch_quantity(quantity) do
      {:ok, quantity} when quantity in 1..@maximum_named_batch_size ->
        Ecto.Changeset.put_change(changeset, :quantity, quantity)

      :missing ->
        Ecto.Changeset.add_error(
          changeset,
          :quantity,
          "Enter the number of codes to generate.",
          validation: :required
        )

      _ ->
        Ecto.Changeset.add_error(
          changeset,
          :quantity,
          "Enter a whole number between 1 and 2,500.",
          validation: :number
        )
    end
  end

  defp parse_named_batch_quantity(quantity) when is_integer(quantity), do: {:ok, quantity}

  defp parse_named_batch_quantity(quantity) when is_binary(quantity) do
    case String.trim(quantity) do
      "" ->
        :missing

      trimmed ->
        case Integer.parse(trimmed) do
          {quantity, ""} -> {:ok, quantity}
          _ -> :invalid
        end
    end
  end

  defp parse_named_batch_quantity(nil), do: :missing
  defp parse_named_batch_quantity(_), do: :invalid

  @doc """
  Creates a named batch of payment codes for the template in `scope`, recording `creator` as the
  admin who created it.

  `attrs` holds `"quantity"` (1 to #{@maximum_named_batch_size}) and `"name"`, validated by
  `change_named_code_batch/1`; duplicate names are allowed. `request_id` is a UUID the caller keeps
  for one submission, including its retries. The batch and all of its codes are stored in one
  transaction, exactly as `create_payment_code_batch/3` does, and the request id is stored on the
  batch, where the database keeps it unique.

  When a batch with `request_id` already exists (the earlier attempt committed, even if its
  response was lost), it is returned instead of creating another, but only when it was created
  by the same admin, for the same template, with the same name and number of codes.

  The scope is assigned by the server, never taken from request parameters. Callers must have
  already checked that `creator` is an admin.

  `opts` takes `:after_insert`, as `create_payment_code_batch/3` does. A replayed batch was
  already stored, so the function is not called for it.

  Returns `{:ok, %{batch: %PaymentCodeBatch{}, code_count: count}}`, or:

    * `{:error, %Ecto.Changeset{}}` - invalid quantity or name (see `change_named_code_batch/1`),
      or codes that cannot be stored (e.g. a template without a price)
    * `{:error, :invalid_request}` - `request_id` is not a UUID
    * `{:error, :request_conflict}` - `request_id` belongs to a different submission
    * `{:error, {:invalid_product}}` - the template does not exist or is not active
    * `{:error, {:code_generation_failed}}` - no attempt could store a full set of new codes
  """
  @spec create_named_payment_code_batch(
          {:template, integer()},
          map(),
          %Author{},
          term(),
          keyword()
        ) ::
          {:ok, %{batch: %PaymentCodeBatch{}, code_count: pos_integer()}}
          | {:error, Ecto.Changeset.t() | atom() | tuple()}
  def create_named_payment_code_batch(
        {:template, template_id},
        attrs,
        %Author{id: author_id},
        request_id,
        opts \\ []
      )
      when is_integer(template_id) and is_integer(author_id) do
    with {:ok, request_id} <- cast_request_id(request_id),
         {:ok, %{quantity: quantity, name: name}} <-
           Ecto.Changeset.apply_action(change_named_code_batch(attrs), :insert) do
      request = %{
        template_id: template_id,
        author_id: author_id,
        quantity: quantity,
        name: name,
        request_id: request_id,
        after_insert: Keyword.get(opts, :after_insert)
      }

      create_named_batch(request, 1)
    end
  end

  defp cast_request_id(request_id) do
    case Ecto.UUID.cast(request_id) do
      {:ok, request_id} -> {:ok, request_id}
      :error -> {:error, :invalid_request}
    end
  end

  # A concurrent submission with the same request id makes the insert fail on the unique index
  # once the other transaction commits; the next attempt then finds and replays that batch.
  defp create_named_batch(_request, attempt) when attempt > @maximum_code_generation_attempts,
    do: {:error, {:code_generation_failed}}

  defp create_named_batch(request, attempt) do
    case Repo.get_by(PaymentCodeBatch, request_id: request.request_id) do
      nil ->
        opts = [
          source: :admin,
          created_by_author_id: request.author_id,
          name: request.name,
          request_id: request.request_id,
          after_insert: request.after_insert
        ]

        case attempt_code_batch({:id, request.template_id}, request.quantity, opts, 1) do
          {:ok, %{batch: batch, payments: payments}} ->
            {:ok, %{batch: batch, code_count: length(payments)}}

          {:error, %Ecto.Changeset{errors: errors} = changeset} ->
            if Keyword.has_key?(errors, :request_id),
              do: create_named_batch(request, attempt + 1),
              else: {:error, changeset}

          error ->
            error
        end

      %PaymentCodeBatch{} = batch ->
        replay_named_batch(batch, request)
    end
  end

  defp replay_named_batch(batch, request) do
    code_count =
      Repo.aggregate(from(p in Payment, where: p.payment_code_batch_id == ^batch.id), :count)

    if batch.source == :admin and batch.section_id == request.template_id and
         batch.created_by_author_id == request.author_id and batch.name == request.name and
         code_count == request.quantity do
      {:ok, %{batch: batch, code_count: code_count}}
    else
      {:error, :request_conflict}
    end
  end

  defp attempt_code_batch(_, _, _, attempt) when attempt > @maximum_code_generation_attempts,
    do: {:error, {:code_generation_failed}}

  defp attempt_code_batch(product_ref, number_of_codes, opts, attempt) do
    Repo.transaction(fn -> insert_code_batch(product_ref, number_of_codes, opts) end)
  rescue
    error in Postgrex.Error ->
      case error.postgres do
        %{code: code} when code in [:unique_violation, :deadlock_detected] ->
          attempt_code_batch(product_ref, number_of_codes, opts, attempt + 1)

        _ ->
          reraise error, __STACKTRACE__
      end
  end

  defp insert_code_batch(product_ref, number_of_codes, opts) do
    now = Oli.DateTime.utc_now() |> DateTime.truncate(:second)

    with %Section{type: :blueprint, status: :active} = product <- lock_product(product_ref),
         code_attrs = %{
           type: :deferred,
           generation_date: now,
           amount: product.amount,
           section_id: product.id
         },
         %Ecto.Changeset{valid?: true} <- Payment.changeset(%Payment{}, code_attrs),
         {:ok, batch} <- Repo.insert(batch_changeset(product, now, opts)),
         {:ok, codes} <- unique_codes(number_of_codes) do
      entries =
        Enum.map(
          codes,
          &Map.merge(code_attrs, %{
            code: &1,
            payment_code_batch_id: batch.id,
            inserted_at: now,
            updated_at: now
          })
        )

      {_count, payments} = Repo.insert_all(Payment, entries, returning: true)
      created = %{batch: batch, payments: payments}

      case after_insert(opts, product, created) do
        :ok -> created
        {:error, reason} -> Repo.rollback(reason)
      end
    else
      nil -> Repo.rollback({:invalid_product})
      %Section{} -> Repo.rollback({:invalid_product})
      %Ecto.Changeset{} = invalid -> Repo.rollback(invalid)
      {:error, e} -> Repo.rollback(e)
    end
  end

  defp after_insert(opts, product, created) do
    case Keyword.get(opts, :after_insert) do
      nil -> :ok
      fun when is_function(fun, 2) -> fun.(product, created)
    end
  end

  defp lock_product({:slug, product_slug}) do
    from(s in Section, where: s.slug == ^product_slug, lock: "FOR KEY SHARE")
    |> Repo.one()
  end

  defp lock_product({:id, product_id}) do
    from(s in Section, where: s.id == ^product_id, lock: "FOR KEY SHARE")
    |> Repo.one()
  end

  defp batch_changeset(product, now, opts) do
    source = Keyword.get(opts, :source, :admin)

    PaymentCodeBatch.changeset(%PaymentCodeBatch{}, %{
      name: Keyword.get(opts, :name) || generated_batch_name(source, now),
      source: source,
      created_by_author_id: Keyword.get(opts, :created_by_author_id),
      created_at: now,
      section_id: product.id,
      request_id: Keyword.get(opts, :request_id)
    })
  end

  defp generated_batch_name(:api, now), do: "API codes created #{batch_name_time(now)} UTC"
  defp generated_batch_name(_source, now), do: "Codes created #{batch_name_time(now)} UTC"

  defp batch_name_time(now), do: Calendar.strftime(now, "%Y-%m-%d %H:%M")

  # Draws twice as many candidates as needed, so that a candidate already held by any payment, or
  # drawn twice, can be dropped without another query.
  defp unique_codes(count) do
    query =
      Repo.query(
        """
        SELECT candidate.code
        FROM (
          SELECT n, trunc(random() * (10000000000 - 100000000) + 100000000)::bigint AS code
          FROM generate_series(1, $1) AS n
        ) AS candidate
        WHERE NOT EXISTS (SELECT 1 FROM payments WHERE payments.code = candidate.code)
        ORDER BY candidate.n
        """,
        [2 * count]
      )

    case query do
      {:ok, %{rows: rows}} ->
        case rows |> List.flatten() |> Enum.uniq() |> Enum.take(count) do
          codes when length(codes) == count -> {:ok, codes}
          _ -> {:error, {:code_generation_failed}}
        end

      {:error, e} ->
        Logger.error("could not generate random codes: #{inspect(e)}")

        {:error, "could not generate random codes"}
    end
  end

  @doc """
    Given a section (blueprint) calculate the cost to use it for
    a specific institution, taking into account any product-wide and product-specific discounts
    this institution has.

      Returns {:ok, %Money{}} or {:error, reason}
  """
  @spec section_cost_from_product(%Section{}, %Institution{}) :: {:ok, %Money{}} | {:error, any}
  def section_cost_from_product(
        %Section{requires_payment: true, id: id, amount: amount},
        %Institution{id: institution_id}
      ) do
    discounts =
      from(d in Discount,
        # Institution-wide discounts
        # Section-specific discounts for the given institution
        where:
          d.institution_id == ^institution_id and
            (is_nil(d.section_id) or
               d.section_id == ^id),
        select: d
      )
      |> Repo.all()

    # Remove any institution-wide discounts if an institution and section specific discount exists
    discounts =
      case Enum.filter(discounts, fn d -> !is_nil(d.section_id) end) do
        [] -> discounts
        filtered_discounts -> filtered_discounts
      end

    # Now calculate the product cost, taking into account a discount
    case discounts do
      [] ->
        {:ok, amount}

      [%Discount{bypass_paywall: true}] ->
        {:ok, nil}

      [%Discount{type: :percentage, percentage: percentage}] ->
        {:ok, discount_amount} =
          amount
          |> Money.mult(round(percentage))
          |> elem(1)
          |> Money.div(100)

        Money.sub(amount, discount_amount)

      [%Discount{amount: amount}] ->
        {:ok, amount}
    end
  end

  def section_cost_from_product(%Section{requires_payment: true, amount: amount}, nil),
    do: {:ok, amount}

  def section_cost_from_product(%Section{requires_payment: false}, _),
    do: {:ok, Money.new(0, "USD")}

  @doc """
  Redeems a payment code for a given course section.

  Returns {:ok, %Payment{}} on success, otherwise:
  {:error, {:already_paid}} if the student has already paid for this section
  {:error, {:not_enrolled}} if the student is not enrolled in the section
  {:error, {:unknown_section}} when the section slug does not pertain to a valid section
  {:error, {:unknown_code}} when no deferred payment record is found for `code`
  {:error, {:invalid_code}} when the code is invalid, disabled or has already been redeemed
  {:error, {:insufficient_value}} when the code amount does not cover the section cost

  The student's enrollment and then the code are locked for the whole redemption, so
  concurrent redemptions and enrollment transfers are checked against each other's result.
  """
  def redeem_code(human_readable_code, %User{} = user, section_slug) do
    case Payment.from_human_readable(human_readable_code) do
      {:ok, code} ->
        case Sections.get_section_by_slug(section_slug) do
          nil ->
            {:error, {:unknown_section}}

          %Section{} = section ->
            Repo.transaction(fn -> redeem_locked_code(code, user, section) end)
        end

      _ ->
        {:error, {:invalid_code}}
    end
  end

  # Enrollments are locked before payments here and in Oli.Delivery.Transfer, so the two
  # cannot wait on each other in opposite orders.
  defp redeem_locked_code(code, user, section) do
    enrollment = lock_enrollment(section, user)

    case lock_code(code) do
      nil ->
        Repo.rollback({:unknown_code})

      %Payment{} = payment ->
        cond do
          not redeemable_code?(payment) ->
            Repo.rollback({:invalid_code})

          not payment_covers_section_cost?(payment, section) ->
            Repo.rollback({:insufficient_value})

          is_nil(enrollment) ->
            Repo.rollback({:not_enrolled})

          enrollment_has_payment?(enrollment) ->
            Repo.rollback({:already_paid})

          true ->
            apply_payment(payment, user, section, enrollment)
        end
    end
  end

  defp lock_enrollment(section, user) do
    case Sections.get_enrollment(section.slug, user.id) do
      nil ->
        nil

      %Enrollment{id: id} ->
        from(e in Enrollment,
          where: e.id == ^id and e.status == :enrolled,
          lock: "FOR NO KEY UPDATE"
        )
        |> Repo.one()
    end
  end

  defp lock_code(code) do
    from(p in Payment, where: p.code == ^code, lock: "FOR NO KEY UPDATE")
    |> Repo.one()
  end

  defp redeemable_code?(%Payment{
         type: :deferred,
         application_date: nil,
         enrollment_id: nil,
         code_enabled: true
       }),
       do: true

  defp redeemable_code?(_), do: false

  defp enrollment_has_payment?(%Enrollment{id: id}),
    do: Repo.exists?(from(p in Payment, where: p.enrollment_id == ^id))

  defp payment_covers_section_cost?(
         %Payment{amount: %Money{currency: currency} = payment_amount},
         %Section{
           requires_payment: true,
           amount: %Money{currency: currency} = section_amount
         }
       ) do
    try do
      section_has_positive_cost?(section_amount) and
        Money.compare(payment_amount, section_amount) in [:eq, :gt]
    rescue
      _ -> false
    end
  end

  defp payment_covers_section_cost?(_, _), do: false

  defp section_has_positive_cost?(%Money{currency: currency} = amount) do
    Money.compare(amount, Money.new(0, currency)) == :gt
  end

  defp apply_payment(payment, user, section, %Enrollment{id: id}) do
    case update_payment(payment, %{
           enrollment_id: id,
           pending_user_id: user.id,
           pending_section_id: section.id,
           application_date: Oli.DateTime.utc_now()
         }) do
      {:ok, payment} -> payment
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  @doc """
  List all payments for a product, joined with the enrollment (user and section) if
  the payment has been applied.
  """
  def list_payments(product_slug) do
    case Oli.Delivery.Sections.get_section_by_slug(product_slug) do
      nil ->
        []

      %Section{id: id} ->
        query =
          from(
            p in Payment,
            left_join: e in Enrollment,
            on: e.id == p.enrollment_id,
            left_join: u in User,
            on: e.user_id == u.id,
            left_join: s2 in Section,
            on: e.section_id == s2.id,
            where: p.section_id == ^id,
            select: %{payment: p, section: s2, user: u}
          )

        Repo.all(query)
    end
  end

  @spec has_payment_codes?(integer()) :: boolean()
  @doc """
  Returns whether a product has payments that a transfer of its payment codes would move: a
  payment whose section is the product, or a code in a batch the product owns, wherever an
  enrollment transfer has moved that code's payment.
  """
  def has_payment_codes?(product_id) do
    Repo.exists?(from(p in Payment, where: p.section_id == ^product_id)) or
      Repo.exists?(
        from(p in Payment,
          join: b in PaymentCodeBatch,
          on: b.id == p.payment_code_batch_id,
          where: b.section_id == ^product_id
        )
      )
  end

  @doc """
  Get the last X(quantity) payment codes for the given product.
  """
  def list_payments_by_count(product_slug, count) do
    query =
      from(
        p in Payment,
        left_join: s in Section,
        on: p.section_id == s.id,
        where: s.slug == ^product_slug,
        limit: ^count,
        select: p,
        order_by: [desc: :inserted_at, desc: :id]
      )

    Repo.all(query)
  end

  @doc """
  Returns the codes of the payment code batch `batch_id` when that batch belongs to the product
  `product_slug`, in the order they were created.

  The codes are every member of the batch, including codes whose payment an enrollment transfer
  moved to a course section.

  Returns `{:ok, [%Payment{}]}`, or `{:error, :not_found}` when no batch with that id belongs to
  the product.
  """
  def list_code_batch_payments(product_slug, batch_id)
      when is_integer(batch_id) and batch_id > 0 and batch_id <= @maximum_bigint do
    members = from(p in Payment, order_by: p.id)

    from(b in PaymentCodeBatch,
      join: s in assoc(b, :section),
      where: b.id == ^batch_id and s.slug == ^product_slug,
      preload: [payments: ^members]
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      batch -> {:ok, batch.payments}
    end
  end

  def list_code_batch_payments(_, _), do: {:error, :not_found}

  @doc """
  Retrieve a payment for a specific provider and id.
  """
  def get_provider_payment(provider_type, provider_id) do
    query =
      from(
        p in Payment,
        where: p.provider_type == ^provider_type and p.provider_id == ^provider_id,
        select: p
      )

    Repo.one(query)
  end

  @doc """
  Retrieve the current pending payment for a provider, user, and section.
  """
  def get_pending_provider_payment(provider_type, user_id, section_id) do
    query =
      from(
        p in Payment,
        where:
          p.provider_type == ^provider_type and
            p.pending_user_id == ^user_id and
            p.pending_section_id == ^section_id and
            p.type != :invalidated and
            is_nil(p.enrollment_id) and
            is_nil(p.application_date),
        select: p
      )

    Repo.one(query)
  end

  @doc """
  Creates a new pending payment, ensuring that no other payments exists for this user
  and section.
  """
  def create_pending_payment(%User{id: user_id}, %Section{id: section_id}, attrs) do
    Oli.Repo.transaction(fn _ ->
      query =
        from(
          p in Payment,
          where:
            p.pending_section_id == ^section_id and p.pending_user_id == ^user_id and
              p.type != :invalidated
        )

      case Oli.Repo.one(query) do
        # No payment record found for this user in this section
        nil ->
          case create_payment(
                 Map.merge(attrs, %{pending_user_id: user_id, pending_section_id: section_id})
               ) do
            {:ok, r} -> r
            {:error, e} -> Oli.Repo.rollback(e)
          end

        # A payment found, but this payment was never finalized. We will reuse this
        # payment record.
        %Payment{enrollment_id: nil, application_date: nil} = p ->
          case update_payment(p, attrs) do
            {:ok, r} -> r
            {:error, e} -> Oli.Repo.rollback(e)
          end

        _ ->
          Oli.Repo.rollback({:payment_already_exists})
      end
    end)
  end

  @doc """
  Creates a payment.
  ## Examples
      iex> create_payment(%{field: value})
      {:ok, %Payment{}}
      iex> create_payment(%{field: bad_value})
      {:error, %Ecto.Changeset{}}
  """
  def create_payment(attrs \\ %{}) do
    %Payment{}
    |> Payment.changeset(attrs)
    |> Repo.insert()
  end

  def update_payment(%Payment{} = p, attrs) do
    p
    |> Payment.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Transfers payment codes from one product to another, in one transaction. Every batch of the
  current product moves to the target with all its codes, including codes that an enrollment
  transfer already moved into a course section; then every payment still on the current product
  moves too. Batch names, creators, dates and codes are kept, and batches are not merged.

  Both products are locked first, in id order, in a mode that conflicts with the lock code
  creation takes on its product, so a batch created on either product while the transfer runs
  ends whole on one product.

  `project_id` is the source's project as the caller saw it when it checked the actor's access.
  The locked rows are checked before anything moves: the source must still be a template of that
  project, the target a template of the same project, and the project must allow payment code
  transfers. Returns `{:ok, n}`, where `n` is the number
  of batches plus the number of payments moved, or `{:error, reason}` with nothing moved, where
  `reason` is `:same_template`, `:invalid_source`, `:invalid_destination` or
  `:transfer_disabled`.

  Options:

    * `:after_transfer` - a function called inside the transaction, after the rows move, with the
      locked source and target products and `%{batches: count, payments: count}`; it returns
      `:ok`, or `{:error, reason}` to roll the transfer back and return the error.
      `Oli.Delivery.Paywall.Audited` uses it to record the transfer with the move.
  """
  def transfer_payment_codes(current_section_id, target_section_id, project_id, opts \\ [])

  def transfer_payment_codes(same_id, same_id, _project_id, _opts), do: {:error, :same_template}

  def transfer_payment_codes(current_section_id, target_section_id, project_id, opts) do
    Repo.transaction(fn ->
      locked = lock_products([current_section_id, target_section_id])

      case check_transfer(locked[current_section_id], locked[target_section_id], project_id) do
        :ok ->
          {batches, nil} =
            from(b in PaymentCodeBatch, where: b.section_id == ^current_section_id)
            |> Repo.update_all(set: [section_id: target_section_id])

          {payments, nil} =
            from(p in Payment, where: p.section_id == ^current_section_id)
            |> Repo.update_all(set: [section_id: target_section_id])

          source = locked[current_section_id]
          target = locked[target_section_id]

          case after_transfer(opts, source, target, %{batches: batches, payments: payments}) do
            :ok -> batches + payments
            {:error, reason} -> Repo.rollback(reason)
          end

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
  end

  defp after_transfer(opts, source, target, moved) do
    case Keyword.get(opts, :after_transfer) do
      nil -> :ok
      fun when is_function(fun, 3) -> fun.(source, target, moved)
    end
  end

  defp lock_products(ids) do
    from(s in Section, where: s.id in ^ids, order_by: s.id, lock: "FOR UPDATE")
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  defp check_transfer(%Section{type: :blueprint, base_project_id: project_id}, target, project_id)
       when is_integer(project_id) do
    case target do
      %Section{type: :blueprint, base_project_id: ^project_id} ->
        case Repo.get(Oli.Authoring.Course.Project, project_id) do
          %{allow_transfer_payment_codes: true} -> :ok
          _ -> {:error, :transfer_disabled}
        end

      _ ->
        {:error, :invalid_destination}
    end
  end

  defp check_transfer(_source, _target, _project_id), do: {:error, :invalid_source}

  # ------------------------------------------
  # Discounts

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking discount changes.
  ## Examples
      iex> change_discount(discount)
      %Ecto.Changeset{data: %Discount{}}
  """
  def change_discount(%Discount{} = discount, attrs \\ %{}),
    do: Discount.changeset(discount, attrs)

  @doc """
  Gets a discount by clauses. Will raise an error if
  more than one matches the criteria.
  ## Examples
      iex> get_discount_by!(%{section_id: 1})
      %Discount{}
      iex> get_discount_by!(%{section_id: 123})
      nil
      iex> get_discount_by!(%{section_id: 2, u})
      Ecto.MultipleResultsError
  """
  def get_discount_by!(clauses),
    do: Repo.get_by(Discount, clauses) |> Repo.preload([:institution])

  @doc """
  Gets the discounts of a product
  ## Examples
      iex> get_product_discounts!(1)
      [%Discount{}, %Discount{}, ...]
      iex> get_product_discounts!(123)
      []
  """
  def get_product_discounts(product_id) do
    Repo.all(
      from(
        d in Discount,
        where: d.section_id == ^product_id,
        select: d,
        preload: [:institution, :section]
      )
    )
  end

  @doc """
  Gets a discount by institution id and section_id == nil
  ## Examples
      iex> get_institution_wide_discount!(1)
      %Discount{}
      iex> get_institution_wide_discount!(123)
      nil
      iex> get_institution_wide_discount!(2)
      Ecto.MultipleResultsError
  """
  def get_institution_wide_discount!(institution_id) do
    Repo.one(
      from(
        d in Discount,
        where: d.institution_id == ^institution_id and is_nil(d.section_id),
        select: d
      )
    )
  end

  @doc """
  Gets a single payment by a list of clauses
  ## Examples
      iex> get_payment_by(code: "123")
      %Payment{}
      iex> get_section_by(code: "111")
      nil
  """
  def get_payment_by(clauses) do
    Repo.get_by(Payment, clauses)
  end

  @doc "Changes payment for the current section enrollment using the authenticated administrator."
  def manage_payment(actor, %Section{} = section, student_id, action)
      when action in [:bypass, :invalidate] do
    with :ok <-
           Oli.Delivery.AuthorizationPolicy.authorize_current(actor, :manage_payment, section),
         %Section{requires_payment: true} <- Sections.get_section_by(id: section.id),
         %Enrollment{} = enrollment <- Sections.get_enrollment(section.slug, student_id) do
      context = Oli.Auditing.Context.for_actor(actor, source: :ui)

      case action do
        :invalidate ->
          Oli.Delivery.Paywall.Audited.invalidate_payment(
            context,
            section,
            enrollment.id,
            actor.id
          )

        :bypass ->
          Oli.Delivery.Paywall.Audited.bypass_payment(context, section, enrollment.id, actor.id)
      end
    else
      _ -> {:error, :forbidden}
    end
  end

  @doc """
  Gets the active payment for a given enrollment.
  By active we mean a payment that has not been invalidated by an admin.

  Example:
  iex> get_active_payment_for(1, %Section{id: 2})
  {:ok, %Payment{}}
  iex> get_active_payment_for(1, %Section{id: 3})
  {:error, :no_active_payment_found}
  """
  def get_active_payment_for(enrollment_id, _section) do
    enrollment_id
    |> active_payment_query()
    |> Repo.one()
    |> case do
      nil -> {:error, :no_active_payment_found}
      payment -> {:ok, payment}
    end
  end

  @doc """
  Returns the method and displayable reference for the active payment on a section enrollment.

  A successful lookup without a payment returns `{:ok, nil}`. A deferred payment can
  belong to its issuing template, so the enrollment identifies the payment's course section.
  For CASHNet, prefer the transaction number from the success callback (`tx`).
  Fall back to the Torus checkout reference stored as the provider ID.
  """
  @spec get_enrollment_payment_details(%Enrollment{}, %Section{}) ::
          {:ok, %{method: atom(), reference: String.t() | nil} | nil}
          | {:error, :unavailable}
  def get_enrollment_payment_details(
        %Enrollment{id: enrollment_id, section_id: section_id},
        %Section{id: section_id}
      )
      when is_integer(enrollment_id) do
    payment =
      enrollment_id
      |> active_payment_query()
      |> select([p], %{
        type: p.type,
        code: p.code,
        provider_type: p.provider_type,
        provider_id: p.provider_id,
        cashnet_transaction_number:
          fragment(
            """
            CASE WHEN ? = 'cashnet' AND jsonb_typeof(? -> 'tx') = 'string'
            THEN ? ->> 'tx' END
            """,
            p.provider_type,
            p.provider_payload,
            p.provider_payload
          )
      })
      |> Repo.one()

    case payment do
      %{type: :deferred, code: code} ->
        reference = if is_integer(code), do: Payment.to_human_readable(code)
        {:ok, %{method: :code, reference: reference}}

      %{type: :direct, provider_type: provider, provider_id: provider_id} ->
        method = if provider in [:cashnet, :stripe], do: provider, else: :card

        reference =
          normalize_payment_reference(payment.cashnet_transaction_number) ||
            normalize_payment_reference(provider_id)

        {:ok, %{method: method, reference: reference}}

      %{type: :bypass} ->
        {:ok, %{method: :bypassed, reference: nil}}

      nil ->
        {:ok, nil}
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      Logger.error("Could not read enrollment payment details",
        enrollment_id: enrollment_id,
        section_id: section_id,
        error_type: error.__struct__,
        postgresql_code: payment_lookup_sqlstate(error)
      )

      {:error, :unavailable}
  end

  def get_enrollment_payment_details(%Enrollment{}, %Section{}), do: {:error, :unavailable}

  defp payment_lookup_sqlstate(%Postgrex.Error{postgres: %{pg_code: code}}), do: code
  defp payment_lookup_sqlstate(_error), do: nil

  defp active_payment_query(enrollment_id) do
    from(p in Payment,
      where: p.enrollment_id == ^enrollment_id and p.type != :invalidated,
      order_by: [desc: p.id],
      limit: 1
    )
  end

  defp normalize_payment_reference(nil), do: nil

  defp normalize_payment_reference(reference) do
    case String.trim(reference) do
      "" -> nil
      reference -> reference
    end
  end

  @doc """
  Fetches and filters payment records based on various parameters.

  This function retrieves payment records, optionally filtering them based on product, paging, sorting, and text search criteria.

  ## Parameters

  - `product_slug` (String): The slug of the product to filter payments for.
  - `%Paging{limit: limit, offset: offset}` (Paging struct): Specifies the limit and offset for paging the results.
  - `%Sorting{direction: direction, field: field}` (Sorting struct): Specifies the sorting direction and field for ordering the results.
  - `opts` (Keyword list, optional): Additional options, including `:text_search` for text-based filtering.

  ## Returns

  A list of payment records matching the specified criteria.

  ## Examples

  iex> browse_payments("example-product", %Paging{limit: 10, offset: 0}, %Sorting{direction: :asc, field: :type})
    [%Payment{}, %Payment{}, ...]
  """
  def browse_payments(
        product_slug,
        %Paging{limit: limit, offset: offset},
        %Sorting{direction: direction, field: field},
        opts \\ []
      ) do
    text_search =
      opts
      |> Keyword.get(:text_search, "")
      |> String.trim()
      |> String.replace("-", "")

    filter_by_text =
      if text_search == "" do
        true
      else
        dynamic(
          [p, _, _, s],
          fragment(
            "((crockford_base32_encode(?) ILIKE ?) OR (NOT (? IS NULL) AND (? ILIKE ?)))",
            p.code,
            ^"%#{text_search}%",
            s,
            s.title,
            ^"%#{text_search}%"
          )
        )
      end

    query =
      Payment
      |> join(:left, [p], e in Enrollment, on: e.id == p.enrollment_id)
      |> join(:left, [_p, e], u in User, on: e.user_id == u.id)
      |> join(:inner, [p, _e, _u], s in Section,
        on: p.section_id == s.id and s.slug == ^product_slug
      )
      |> where(^filter_by_text)
      |> limit(^limit)
      |> offset(^offset)
      |> select([p, _, u, s], %{
        payment: p,
        user: u,
        section: s,
        total_count: fragment("count(*) OVER()")
      })

    query =
      case field do
        :type ->
          order_by(
            query,
            [p, _, _, _],
            [
              {^direction,
               fragment(
                 """
                   CASE
                     WHEN ? = 'bypass' THEN 1
                     WHEN ? = 'deferred' THEN 2
                     WHEN ? = 'direct' THEN 3
                     WHEN ? = 'invalidated' THEN 4
                     ELSE 5
                   END
                 """,
                 p.type,
                 p.type,
                 p.type,
                 p.type
               )},
              {:desc, p.generation_date}
            ]
          )

        :section ->
          order_by(query, [_, _, _, s], {^direction, s.title})

        :user ->
          order_by(
            query,
            [_, _, u, _],
            {^direction,
             fragment(
               "CONCAT(COALESCE(?, ''), ' ', COALESCE(?, ''))",
               u.family_name,
               u.given_name
             )}
          )

        :details ->
          order_by(
            query,
            [p, _, _, _],
            {^direction,
             fragment(
               """
                 CASE
                   WHEN ? = 'direct' AND ? = 'stripe' THEN COALESCE(? ->> 'id', '')
                   ELSE ''
                 END
               """,
               p.type,
               p.provider_type,
               p.provider_payload
             )}
          )

        _ ->
          order_by(query, [p, _, _, _], {^direction, field(p, ^field)})
      end

    Repo.all(query)
  end
end
