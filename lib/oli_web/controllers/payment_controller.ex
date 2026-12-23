defmodule OliWeb.PaymentController do
  use OliWeb, :controller
  require Logger
  alias Oli.Auditing.Context
  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.Audited, as: PaywallAudited
  alias Oli.Delivery.Paywall.{AccessSummary, PaymentCodeBatches}
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Section
  alias OliWeb.Common.SessionContext
  alias OliWeb.Common.FormatDateTime
  alias OliWeb.Components.PaymentCodes
  alias OliWeb.Components.PaymentCodes.SearchToken

  @doc """
  Render the page to show a student that they do not have access because
  of the paywall state.  This is the route that the enforce paywall plug
  redirects to.
  """
  def guard(conn, %{"section_slug" => section_slug}) do
    user = conn.assigns.current_user
    section = conn.assigns.section

    if Sections.is_enrolled?(user.id, section_slug) do
      if user.guest do
        render(conn, "require_account.html", section_slug: section_slug)
      else
        context = SessionContext.init(conn)

        section =
          section
          |> Sections.localize_section_start_end_datetimes(context)

        summary = Paywall.summarize_access(user, section)

        grace_period_seconds =
          if summary.grace_period_remaining == nil, do: 0, else: summary.grace_period_remaining

        now_date = FormatDateTime.convert_datetime(DateTime.utc_now(), context)
        payment_due_date = DateTime.add(now_date, grace_period_seconds, :second)

        {:ok, amount} = Money.to_string(section.amount)

        instructors =
          Sections.fetch_instructors(section.slug)
          |> Enum.reduce([], fn a, m ->
            m ++ [a.name]
          end)

        render(conn, "guard.html",
          context: context,
          pay_by_card?:
            direct_payments_enabled?() and
              (section.payment_options == :direct or
                 section.payment_options == :direct_and_deferred),
          pay_by_code?:
            section.payment_options == :deferred or
              section.payment_options == :direct_and_deferred,
          section_slug: section_slug,
          section_title: section.title,
          section: section,
          instructors: Enum.join(instructors, ", "),
          amount: amount,
          payment_due_date: %{payment_due_date: payment_due_date},
          grace_period_days: not is_nil(summary.grace_period_remaining)
        )
      end
    else
      render(conn, "not_enrolled.html", section_slug: section_slug)
    end
  end

  # Returns the module for the configured payment provider
  defp get_provider_module() do
    validate = fn a ->
      case a do
        :stripe ->
          OliWeb.PaymentProviders.StripeController

        :cashnet ->
          OliWeb.PaymentProviders.CashnetController

        :none ->
          OliWeb.PaymentProviders.NoProviderController

        e ->
          Logger.warning("Payment provider is not valid. ", e)
          OliWeb.PaymentProviders.NoProviderController
      end
    end

    case Application.fetch_env!(:oli, :payment_provider) do
      a when is_atom(a) -> validate.(a)
      s when is_binary(s) -> String.to_existing_atom(s) |> validate.()
    end
  end

  defp direct_payments_enabled?() do
    get_provider_module() != OliWeb.PaymentProviders.NoProviderController
  end

  @doc """
  Renders the page to start the direct payment processing flow.
  """
  def make_payment(conn, %{"section_slug" => section_slug}) do
    # Dynamically dispatch to the "index" method of the registered
    # payment provider implementation
    section = conn.assigns.section
    user = conn.assigns.current_user

    if user.guest do
      render(conn, "require_account.html", section_slug: section_slug)
    else
      # Check the paywall access summary, as this route isn't protected by the
      # plug that inserts the access summary into the assigns.  We allow users
      # view the "make a payment" page only if they are within the grace period
      # or if the course material is now unavailable because they haven't paid
      allow_payment =
        case Oli.Delivery.Paywall.summarize_access(user, section) do
          %AccessSummary{available: false, reason: :not_paid} -> true
          %AccessSummary{available: true, reason: :within_grace_period} -> true
          _ -> false
        end

      if allow_payment do
        case section.amount do
          nil ->
            conn
            |> redirect(to: ~p"/sections/#{section.slug}")

          amount ->
            get_provider_module()
            |> apply(:show, [conn, section, user, amount])
        end
      else
        conn
        |> redirect(to: ~p"/sections/#{section.slug}")
      end
    end

    # perform this check in the case that a user refreshes the payment page
    # after already paying.  This will simply redirect them to their course.
  end

  @doc """
  Renders the page to allow payment code redemption.
  """
  def use_code(conn, %{"section_slug" => section_slug}) do
    user = conn.assigns.current_user

    if user.guest do
      render(conn, "require_account.html", section_slug: section_slug)
    else
      render(conn, "code.html", section_slug: section_slug)
    end
  end

  defp create_payment_codes_file(conn, data, product_slug) do
    contents =
      Enum.map(data, fn p ->
        Oli.Delivery.Paywall.Payment.to_human_readable(p.code)
      end)
      |> Enum.join("\n")

    conn
    |> send_download({:binary, contents},
      filename: "codes_#{product_slug}.txt"
    )
  end

  @doc """
  Endpoint that downloads payment codes of a product. With a `batch` parameter it downloads the
  codes of that batch when the batch belongs to the product, and an error file otherwise. Without
  it, it downloads the product's newest `count` codes (50 when `count` is missing).
  """
  def download_payment_codes(conn, %{"product_id" => product_slug, "batch" => batch}) do
    with batch when is_binary(batch) <- batch,
         {batch_id, ""} <- Integer.parse(batch),
         {:ok, codes} <- Oli.Delivery.Paywall.list_code_batch_payments(product_slug, batch_id) do
      create_payment_codes_file(conn, codes, product_slug)
    else
      _ -> send_codes_error_file(conn, product_slug)
    end
  end

  def download_payment_codes(conn, %{"product_id" => product_slug}) do
    codes = Oli.Delivery.Paywall.list_payments_by_count(product_slug, conn.params["count"] || 50)
    create_payment_codes_file(conn, codes, product_slug)
  end

  @doc """
  Downloads the codes of payment code batch `batch_id` of the template `product_id` as a CSV
  attachment named after the template and the batch, whatever the batch's size: every code, or,
  with a `payment_code_search` parameter (`OliWeb.Components.PaymentCodes.search_param/0`), every
  code that matches its search (see `Oli.Delivery.Paywall.PaymentCodeBatches.search_criteria/1`),
  on every page of the batch. That parameter is an `OliWeb.Components.PaymentCodes.SearchToken`
  made for the admin and template, never the search text; when it no longer reads back (it
  expired), nothing is exported and the admin is sent back to `return` with an explanation.

  Admins only (the route's pipeline). The batch is looked up within the template's scope, so an
  id from another template finds nothing. The CSV is written in full to a temporary file and is
  sent only when it is complete — for an unfiltered download, when it holds every code of the
  batch — so a download never succeeds with part of what it exports. When the template or batch is
  not found, the file cannot be created or written, or the export fails or is incomplete, nothing
  is sent: the admin is sent back to `return` with an error and can retry. `return` must be a local path within the template's Manage Payments
  pages; any other value is replaced by the template's batch list.
  """
  def download_code_batch(conn, %{"product_id" => product_slug, "batch_id" => batch_id} = params) do
    return_path = download_return_path(product_slug, params["return"])

    case Plug.Upload.random_file("payment_codes") do
      {:ok, path} ->
        try do
          search = {params[PaymentCodes.search_param()], conn.assigns.current_author}

          case export_code_batch_file(product_slug, batch_id, search, path) do
            {:ok, filename} -> send_code_batch_file(conn, path, filename)
            :expired_search -> code_batch_search_expired(conn, return_path)
            :error -> code_batch_download_failed(conn, return_path)
          end
        after
          File.rm(path)
        end

      error ->
        Logger.error("Could not create a file for a payment code batch: #{inspect(error)}")
        code_batch_download_failed(conn, return_path)
    end
  end

  # Writes the CSV of the batch's codes that match the search (every code without one) to `path`
  # and returns `{:ok, filename}` only when the file is complete; an expired search returns
  # `:expired_search` and any other failure `:error`, before anything is sent.
  defp export_code_batch_file(product_slug, batch_id, {search_token, author}, path) do
    with %Section{type: :blueprint} = product <- Sections.get_section_by(slug: product_slug),
         {:ok, criteria} <- download_criteria(search_token, author, product),
         {batch_id, ""} <- Integer.parse(batch_id),
         {:ok, {batch, {:ok, rows}}} <-
           PaymentCodeBatches.stream_export({:template, product.id}, batch_id, criteria, fn batch,
                                                                                            codes ->
             {batch, PaymentCodeBatches.write_csv(path, batch, codes)}
           end),
         :ok <- check_complete(criteria, batch, rows) do
      {:ok, code_batch_filename(product, batch)}
    else
      :expired_search ->
        :expired_search

      {:ok, {_batch, {:error, reason}}} ->
        Logger.error("Could not write a payment code batch file: #{inspect(reason)}")
        :error

      {:incomplete, _, _} = incomplete ->
        Logger.error("Payment code batch export was incomplete: #{inspect(incomplete)}")
        :error

      _ ->
        :error
    end
  rescue
    exception ->
      Logger.error(
        "Payment code batch export failed: " <>
          Exception.format(:error, exception, __STACKTRACE__)
      )

      :error
  end

  # Without a search, the whole batch. A search token that no longer reads back fails the download
  # instead: exporting the whole batch would give far more codes than the admin asked for.
  defp download_criteria(search_token, _author, _product) when search_token in [nil, ""],
    do: {:ok, %{}}

  defp download_criteria(search_token, author, product) do
    case SearchToken.decode(search_token, {author.id, product.id}) do
      {:ok, text} -> {:ok, PaymentCodeBatches.search_criteria(text)}
      :error -> :expired_search
    end
  end

  # For a whole-batch download, the snapshot's total is also the expected number of CSV rows.
  defp check_complete(criteria, %{total_codes: total}, rows)
       when criteria == %{} and rows != total,
       do: {:incomplete, rows, total}

  defp check_complete(_criteria, _batch, _rows), do: :ok

  # The file is complete: send it in chunks from this process, so it can be removed afterwards.
  defp send_code_batch_file(conn, path, filename) do
    conn =
      conn
      |> put_resp_content_type("text/csv")
      |> put_resp_header("content-disposition", ~s(attachment; filename="#{filename}"))
      |> send_chunked(200)

    path
    |> File.stream!(65_536)
    |> Enum.reduce_while(conn, fn data, conn ->
      case chunk(conn, data) do
        {:ok, conn} -> {:cont, conn}
        {:error, _closed} -> {:halt, conn}
      end
    end)
  end

  defp code_batch_search_expired(conn, return_path) do
    conn
    |> put_flash(:error, "That download link has expired. Search again to download its codes.")
    |> redirect(to: return_path)
  end

  defp code_batch_download_failed(conn, return_path) do
    conn
    |> put_flash(:error, "The batch could not be downloaded. Try again.")
    |> redirect(to: return_path)
  end

  # Only the template's batch list and its batch pages are allowed, matched exactly, so no
  # encoded or dot segment can lead elsewhere; the query is kept as given.
  defp download_return_path(product_slug, return) do
    base = "/authoring/products/#{product_slug}/payments"

    with return when is_binary(return) <- return,
         %URI{scheme: nil, host: nil, path: path, query: query} when is_binary(path) <-
           URI.parse(return),
         true <- return_page?(path, base) do
      if query, do: path <> "?" <> query, else: path
    else
      _ -> base
    end
  end

  defp return_page?(base, base), do: true

  defp return_page?(path, base) do
    size = byte_size(base)

    case path do
      <<^base::binary-size(size), "/batches/", batch_id::binary>> -> batch_id =~ ~r/\A[0-9]+\z/
      _ -> false
    end
  end

  defp code_batch_filename(product, batch) do
    name =
      batch.name
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")
      |> String.slice(0, 60)
      |> String.trim("-")

    ["payment-codes", product.slug, "batch-#{batch.id}", name]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("-")
    |> Kernel.<>(".csv")
  end

  @doc """
  Endpoint that triggers creation and download of a batch of payemnt codes.
  """
  def download_codes(conn, %{"count" => count, "product_id" => product_slug}) do
    context = Context.for_actor(conn.assigns.current_author, source: :ui)

    with {count, ""} <- Integer.parse(count),
         {:ok, payments} <- PaywallAudited.generate_payment_codes(context, product_slug, count) do
      create_payment_codes_file(conn, payments, product_slug)
    else
      _ -> send_codes_error_file(conn, product_slug)
    end
  end

  defp send_codes_error_file(conn, product_slug) do
    send_download(conn, {:binary, "Error in generating codes"},
      filename: "ERROR_codes_#{product_slug}.txt"
    )
  end

  @doc """
  Handles applying a user supplied code as a payment code.
  """
  def apply_code(
        conn,
        %{
          "section_slug" => section_slug,
          "code" => %{"value" => code}
        } = params
      ) do
    if Map.get(params, "g-recaptcha-response", "") |> recaptcha_verified?() do
      user = conn.assigns.current_user

      case Oli.Delivery.Paywall.redeem_code(code, user, section_slug) do
        {:ok, _} ->
          render(conn, "code_success.html", section_slug: section_slug)

        {:error, _} ->
          render(conn, "code.html", error: "This is an invalid code", section_slug: section_slug)
      end
    else
      render(conn, "code.html",
        recaptcha_error: "ReCaptcha failed, please try again",
        section_slug: section_slug
      )
    end
  end

  defp recaptcha_verified?(g_recaptcha_response) do
    Oli.Recaptcha.verify(g_recaptcha_response) == {:success, true}
  end
end
