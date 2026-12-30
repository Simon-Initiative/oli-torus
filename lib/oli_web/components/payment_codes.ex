defmodule OliWeb.Components.PaymentCodes do
  @moduledoc """
  Shared components for payment code batch management.

  The components render what they are given: rows, an `Phoenix.LiveView.AsyncResult` for a table
  that loads asynchronously, the names of the events they send, and path functions. They never
  query the database and never build template routes, so the template Manage Payments page and a
  global payment code page can render the same tables and creation modal.

  Table models live in `OliWeb.Components.PaymentCodes.BatchTableModel` and
  `OliWeb.Components.PaymentCodes.CodeTableModel`. Their tables send `StripedPagedTable` events
  (`paged_table_sort` and `paged_table_page_change`).
  """

  use OliWeb, :html

  alias Oli.Delivery.Paywall.PaymentCodeBatches
  alias OliWeb.Common.{SessionContext, StripedPagedTable}
  alias OliWeb.Components.DesignTokens.Primitives.{Button, SearchBar}
  alias OliWeb.Components.Modal
  alias OliWeb.Icons
  alias Phoenix.LiveView.AsyncResult

  @search_param "payment_code_search"

  @doc """
  The name of the request parameter that carries a payment code search: the search form's field,
  and the URL and download parameters of the payment code pages (the batch list's copy in a
  batch URL adds a `batches_` prefix). URLs hold an `OliWeb.Components.PaymentCodes.SearchToken`
  under this name, never the text. The form sends the text itself, and a search can hold a
  complete redeemable code, so `:phoenix, :filter_parameters` lists this name: request and
  LiveView logs redact it. Other pages' `text_search` parameters stay logged.
  """
  @spec search_param() :: String.t()
  def search_param, do: @search_param

  @doc """
  The text of a code count, with thousands separators: `1,000`.
  """
  @spec format_count(integer()) :: String.t()
  def format_count(count) when is_integer(count) do
    count
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  @doc """
  Formats a UTC timestamp as `Dec 14, 2026` in the session's time zone.
  Uses UTC when the session or its time zone is missing or unrecognized.
  """
  @spec format_date(DateTime.t(), SessionContext.t() | nil) :: String.t()
  def format_date(datetime, %SessionContext{local_tz: zone}) when is_binary(zone) do
    case DateTime.shift_zone(datetime, zone) do
      {:ok, local} -> Calendar.strftime(local, "%b %-d, %Y")
      {:error, _reason} -> format_date(datetime, nil)
    end
  end

  def format_date(datetime, _ctx), do: Calendar.strftime(datetime, "%b %-d, %Y")

  @doc """
  The current cost of the template that owns `batch`, or "Not available" when the template or
  its price is unknown. This is the template's price today, not the value the codes were issued
  with; each code keeps its own value.
  """
  @spec template_cost(map()) :: String.t()
  def template_cost(%{template: %{amount: %Money{} = amount}}) do
    case Money.to_string(amount) do
      {:ok, cost} -> cost
      _ -> PaymentCodeBatches.not_available()
    end
  end

  def template_cost(_batch), do: PaymentCodeBatches.not_available()

  @doc """
  The path of the profile of the student who redeemed `code`, in the course section where it was
  redeemed, or nil when there is no such student or section.
  """
  @spec student_profile_path(map()) :: String.t() | nil
  def student_profile_path(%{student: %{id: student_id}, section: %{slug: slug} = section})
      when is_binary(slug) do
    if section_available?(section),
      do: ~p"/sections/#{slug}/student_dashboard/#{student_id}/content"
  end

  def student_profile_path(_code), do: nil

  @doc """
  The path of the Manage page of the course section where `code` was redeemed, or nil when there
  is no such section.
  """
  @spec section_manage_path(map()) :: String.t() | nil
  def section_manage_path(%{section: %{slug: slug} = section}) when is_binary(slug) do
    if section_available?(section), do: ~p"/sections/#{slug}/manage"
  end

  def section_manage_path(_code), do: nil

  defp section_available?(%{status: :deleted}), do: false
  defp section_available?(_section), do: true

  @doc """
  A code status as text, with a color that only supplements the text.
  """
  attr :status, :atom, required: true

  def code_status(assigns) do
    assigns =
      assign(assigns,
        label: PaymentCodeBatches.status_label(assigns.status),
        class: status_class(assigns.status)
      )

    ~H"""
    <span class={["font-bold", @class]} data-status={@status}>{@label}</span>
    """
  end

  defp status_class(:unused), do: "text-Text-text-accent-purple"
  defp status_class(:redeemed), do: "text-Text-text-accent-green"
  defp status_class(:deactivated), do: "text-Text-text-low"
  defp status_class(:invalidated), do: "text-Text-text-danger"
  defp status_class(_), do: "text-Text-text-accent-orange"

  @doc """
  The pattern that `highlight_segments/2` marks in shown payment codes for the search `text`, or
  nil when the text cannot match a code (or is nil). The text is compared as
  `Oli.Delivery.Paywall.PaymentCodeBatches.code_query/1` normalizes it, ignoring the code's
  separators. Build it once for a page of codes rather than once per code.
  """
  @spec highlight_pattern(String.t() | nil) :: Regex.t() | nil
  def highlight_pattern(text) when is_binary(text) do
    case PaymentCodeBatches.code_query(text) do
      nil -> nil
      # "-?" lets a match span the code's separator.
      query -> query |> String.graphemes() |> Enum.join("-?") |> Regex.compile!()
    end
  end

  def highlight_pattern(_text), do: nil

  @doc """
  The parts of the shown payment code `code` (as `Oli.Delivery.Paywall.Payment.to_human_readable/1`
  writes it) with every match of the search marked: a list of `{part, matched?}` in order.
  `search` is a pattern from `highlight_pattern/1`, or the search text itself, from which that
  pattern is built. A match that spans a separator marks the separator too. A search that cannot
  match a code marks nothing.
  """
  @spec highlight_segments(String.t(), Regex.t() | String.t() | nil) ::
          [{String.t(), boolean()}]
  def highlight_segments(code, %Regex{} = pattern) do
    pattern
    |> Regex.split(code, include_captures: true, trim: true)
    |> Enum.map(&{&1, &1 =~ pattern})
  end

  def highlight_segments(code, text) when is_binary(text) do
    case highlight_pattern(text) do
      nil -> [{code, false}]
      pattern -> highlight_segments(code, pattern)
    end
  end

  def highlight_segments(code, _search), do: [{code, false}]

  @doc """
  A search field for batches or codes, in a form that sends `change` with its `search_param/0`
  value on every change (debounced) and on submission, and `clear` from its clear control. `label`
  stays visible when the field contains a value. It renders only what it is
  given, so the template and global payment code pages can share it. The field's `data-focus`
  holds the command that focuses it, for the page to run once a clear has been applied.
  """
  attr :id, :string, required: true
  attr :value, :string, default: ""
  attr :label, :string, required: true
  attr :change, :string, required: true
  attr :clear, :string, required: true

  def search_form(assigns) do
    assigns = assign(assigns, :search_param, @search_param)

    ~H"""
    <.form
      for={%{}}
      id={@id}
      phx-change={@change}
      phx-submit={@change}
      class="flex w-full flex-col gap-1 sm:w-auto"
    >
      <label for={"#{@id}-input"} class="text-sm font-semibold text-Text-text-high">{@label}</label>
      <SearchBar.search_bar
        id={"#{@id}-input"}
        name={@search_param}
        value={@value}
        aria_label={@label}
        autocomplete="off"
        on_clear={@clear}
        class="!w-full min-w-0 sm:!w-[296px] focus-within:outline focus-within:outline-2 focus-within:outline-Text-text-link"
        phx-debounce="300"
        data-focus={JS.focus()}
      />
    </.form>
    """
  end

  @doc """
  A link that downloads a batch, named after the batch for assistive technology.
  """
  attr :id, :string, required: true
  attr :href, :string, required: true
  attr :batch_name, :string, required: true
  attr :label, :string, default: "Download Batch"

  def download_button(assigns) do
    ~H"""
    <Button.button
      id={@id}
      variant={:secondary}
      size={:sm}
      href={@href}
      class="whitespace-nowrap !px-2 [&_svg]:h-4 [&_svg]:w-4"
      aria-label={"#{@label}: #{@batch_name}"}
    >
      <:icon_left>
        <Icons.download stroke_class="stroke-current" />
      </:icon_left>
      {@label}
    </Button.button>
    """
  end

  @doc """
  The table of batches, with its loading, failed and empty states.

  `batches` is an `AsyncResult` whose result is `%{model: table_model, total_count: count}`.
  While a page loads, the previous page stays visible. With a `search`, an empty result names it
  and offers `clear`. `announcement` is the text of the table's polite live region.
  """
  attr :id, :string, default: "payment-code-batches"
  attr :batches, AsyncResult, required: true
  attr :offset, :integer, required: true
  attr :limit, :integer, required: true
  attr :retry, :string, required: true, doc: "the event that loads the batches again"
  attr :empty_message, :string, default: "No batches have been created for this template yet."
  attr :search, :string, default: nil, doc: "the active search text, if any"
  attr :clear, :string, default: nil, doc: "the event that clears the search"
  attr :announcement, :string, default: nil

  def batch_table(assigns) do
    ~H"""
    <.async_table
      id={@id}
      result={@batches}
      offset={@offset}
      limit={@limit}
      retry={@retry}
      heading="Payment code batches"
      loading_message="Loading batches…"
      failed_message="The batches could not be loaded."
      empty_message={@empty_message}
      search={@search}
      no_match_message={"No batches match “#{@search}”."}
      clear={@clear}
      announcement={@announcement}
    />
    """
  end

  @doc """
  The table of the codes of one batch, with its loading, failed and empty states.

  `codes` is an `AsyncResult` whose result is `%{model: table_model, total_count: count}`. With a
  `search`, an empty result names it and offers `clear`. `announcement` is the text of the table's
  polite live region.
  """
  attr :id, :string, default: "payment-codes"
  attr :codes, AsyncResult, required: true
  attr :offset, :integer, required: true
  attr :limit, :integer, required: true
  attr :retry, :string, required: true, doc: "the event that loads the codes again"
  attr :empty_message, :string, default: "This batch has no codes."
  attr :search, :string, default: nil, doc: "the active search text, if any"
  attr :clear, :string, default: nil, doc: "the event that clears the search"
  attr :announcement, :string, default: nil

  def code_table(assigns) do
    ~H"""
    <.async_table
      id={@id}
      result={@codes}
      offset={@offset}
      limit={@limit}
      retry={@retry}
      heading="Payment codes"
      loading_message="Loading codes…"
      failed_message="The codes could not be loaded."
      empty_message={@empty_message}
      search={@search}
      no_match_message={"No codes in this batch match “#{@search}”."}
      clear={@clear}
      announcement={@announcement}
    />
    """
  end

  attr :id, :string, required: true
  attr :result, AsyncResult, required: true
  attr :offset, :integer, required: true
  attr :limit, :integer, required: true
  attr :retry, :string, required: true
  attr :heading, :string, required: true
  attr :loading_message, :string, required: true
  attr :failed_message, :string, required: true
  attr :empty_message, :string, required: true
  attr :search, :string, required: true
  attr :no_match_message, :string, required: true
  attr :clear, :string, required: true
  attr :announcement, :string, required: true

  @table_class "w-full !table-auto border-0 font-medium text-Text-text-high " <>
                 "[&_th]:h-[50px] [&_th]:border-r-0 [&_th]:border-Table-table-border [&_th]:px-2.5 " <>
                 "[&_td]:h-[63px] [&_td]:border-r-0 [&_td]:px-2.5 " <>
                 "[&_tr]:border-Table-table-border [&_tbody_tr:last-child]:border-b-0"

  # An empty result is described only once it is settled: AsyncResult.loading/1 and failed/2
  # keep the previous result, which may be the empty result of another search.
  defp async_table(assigns) do
    assigns =
      assign(assigns,
        table_class: @table_class,
        settled?: is_nil(assigns.result.loading) and is_nil(assigns.result.failed),
        searching?: assigns.search not in [nil, ""]
      )

    ~H"""
    <section
      id={@id}
      aria-labelledby={"#{@id}-heading"}
      aria-busy={to_string(@result.loading != nil)}
    >
      <h2 id={"#{@id}-heading"} class="sr-only">{@heading}</h2>
      <p
        id={"#{@id}-announcement"}
        class="sr-only"
        aria-live="polite"
        aria-atomic="true"
        phx-no-format
      >{@announcement}</p>
      <div id={"#{@id}-state"}>
        <p
          :if={@result.loading}
          role="status"
          class="flex items-center gap-2 py-3 text-Text-text-high"
        >
          <i class="fa-solid fa-spinner fa-spin" aria-hidden="true"></i>
          {@loading_message}
        </p>
        <div
          :if={@result.failed && !@result.loading}
          role="alert"
          class="flex flex-wrap items-center gap-3 my-3 px-4 py-3 border border-Border-border-danger text-Text-text-danger"
        >
          <span>{@failed_message}</span>
          <Button.button variant={:secondary} size={:sm} phx-click={@retry}>Retry</Button.button>
        </div>
      </div>
      <%= case @result do %>
        <% %AsyncResult{ok?: true, result: %{total_count: 0}} -> %>
          <div
            :if={@settled? and @searching?}
            id={"#{@id}-no-match"}
            class="flex flex-wrap items-center gap-3 px-4 py-8 border border-Border-border-default bg-Background-bg-secondary"
          >
            <p class="min-w-0 text-Text-text-medium [overflow-wrap:anywhere]">
              {@no_match_message}
            </p>
            <Button.button variant={:secondary} size={:sm} phx-click={@clear}>
              Clear Search
            </Button.button>
          </div>
          <div
            :if={@settled? and not @searching?}
            id={"#{@id}-empty"}
            class="px-4 py-8 border border-Border-border-default bg-Background-bg-secondary"
          >
            <p class="text-Text-text-medium">{@empty_message}</p>
          </div>
        <% %AsyncResult{ok?: true, failed: nil, result: %{model: model, total_count: total_count}} -> %>
          <StripedPagedTable.render
            table_model={model}
            total_count={total_count}
            offset={@offset}
            limit={@limit}
            sort_button={true}
            show_limit_change={false}
            render_top_info={false}
            table_id={"#{@id}-table"}
            table_container_class="relative"
            paging_container_class=""
            additional_table_class={@table_class}
            header_bg_class="!bg-Table-table-top-row"
            overflow_class="block"
          />
        <% _ -> %>
      <% end %>
    </section>
    """
  end

  @doc """
  The modal that creates a named batch.

  `form` is built from `Oli.Delivery.Paywall.change_named_code_batch/1`. The modal sends
  `validate` on every change and `submit` on submission, with the form's `quantity`, `name` and
  `request_id` fields; it sends `cancel` when it is dismissed. Opening it moves focus to the first
  field; `focus_field` names the field to focus after an invalid submission, and a new
  `focus_nonce` moves focus there again.

  `id` prefixes the ids of the form and its fields, which stay the same so LiveView can recover
  the form after a reconnect. The dialog itself is `"<id>-<instance>"`: give each opening a new
  `instance`, so a dialog recovered after a reconnect is a new element and not the previous one,
  which LiveView removes once its closing transition ends.
  """
  attr :id, :string, default: "create-batch-modal"
  attr :instance, :any, required: true
  attr :form, Phoenix.HTML.Form, required: true
  attr :request_id, :string, required: true
  attr :show_errors, :boolean, default: false
  attr :pending, :boolean, default: false
  attr :error, :string, default: nil
  attr :focus_field, :string, default: nil
  attr :focus_nonce, :integer, default: 0
  attr :validate, :string, required: true
  attr :submit, :string, required: true
  attr :cancel, :string, required: true

  def create_batch_modal(assigns) do
    quantity = Ecto.Changeset.get_change(assigns.form.source, :quantity)

    assigns =
      assign(assigns,
        dialog_id: "#{assigns.id}-#{assigns.instance}",
        quantity: quantity,
        quantity_errors: field_errors(assigns, :quantity),
        name_errors: field_errors(assigns, :name)
      )

    ~H"""
    <Modal.modal
      id={@dialog_id}
      show={true}
      on_cancel={JS.push(@cancel)}
      disable_click_away={true}
      header_level={2}
      class="max-w-2xl"
      container_class="rounded-lg"
      header_class="flex items-start justify-between px-8 pt-8"
      body_class="px-8 pt-4 pb-8"
      title_class="text-2xl font-bold text-Text-text-high"
      subtitle_class="mt-1 text-base text-Text-text-medium"
    >
      <:title>Create New Batch of Payment Codes</:title>
      <:subtitle>Create up to 2,500 codes in one batch.</:subtitle>
      <.form
        for={@form}
        id={"#{@id}-form"}
        phx-change={@validate}
        phx-submit={@submit}
        novalidate
        class="flex flex-col gap-6"
      >
        <input type="hidden" name={@form[:request_id].name} value={@request_id} />
        <div class="flex flex-col gap-2">
          <label for={"#{@id}-quantity"} class="font-semibold text-Text-text-medium">
            Number of codes
          </label>
          <input
            id={"#{@id}-quantity"}
            type="number"
            name={@form[:quantity].name}
            value={@form.params["quantity"]}
            min="1"
            max="2500"
            step="1"
            inputmode="numeric"
            required
            readonly={@pending}
            aria-invalid={to_string(@quantity_errors != [])}
            aria-describedby={
              Enum.join(
                [
                  "#{@dialog_id}-description"
                  | if(@quantity_errors != [], do: ["#{@id}-quantity-error"], else: [])
                ],
                " "
              )
            }
            class={[
              "h-12 px-4 rounded border bg-Background-bg-primary text-Text-text-high",
              "focus:outline-none focus:ring-2 focus:ring-Border-border-input-focused",
              if(@quantity_errors != [],
                do: "border-Border-border-danger",
                else: "border-Border-border-input"
              )
            ]}
          />
          <p
            :if={@quantity_errors != []}
            id={"#{@id}-quantity-error"}
            class="text-sm text-Text-text-danger"
          >
            <i class="fa-solid fa-circle-exclamation mr-1" aria-hidden="true"></i>{hd(
              @quantity_errors
            )}
          </p>
        </div>
        <div class="flex flex-col gap-2">
          <label for={"#{@id}-name"} class="font-semibold text-Text-text-medium">Batch name</label>
          <input
            id={"#{@id}-name"}
            type="text"
            name={@form[:name].name}
            value={@form.params["name"]}
            required
            autocomplete="off"
            readonly={@pending}
            aria-invalid={to_string(@name_errors != [])}
            aria-describedby={if @name_errors != [], do: "#{@id}-name-error"}
            class={[
              "h-12 px-4 rounded border bg-Background-bg-primary text-Text-text-high",
              "focus:outline-none focus:ring-2 focus:ring-Border-border-input-focused",
              if(@name_errors != [],
                do: "border-Border-border-danger",
                else: "border-Border-border-input"
              )
            ]}
          />
          <p :if={@name_errors != []} id={"#{@id}-name-error"} class="text-sm text-Text-text-danger">
            <i class="fa-solid fa-circle-exclamation mr-1" aria-hidden="true"></i>{hd(@name_errors)}
          </p>
        </div>
        <p :if={@quantity_errors != [] or @name_errors != []} role="alert" class="sr-only">
          {Enum.join(@quantity_errors ++ @name_errors, " ")}
        </p>
        <div
          :if={@error}
          id={"#{@id}-error"}
          role="alert"
          class="px-4 py-3 border border-Border-border-danger text-Text-text-danger"
        >
          {@error}
        </div>
        <p
          :if={@pending}
          id={"#{@id}-pending"}
          role="status"
          class="flex items-center gap-2 text-Text-text-medium"
        >
          <i class="fa-solid fa-spinner fa-spin" aria-hidden="true"></i>
          Generating {codes_label(@quantity)}. Keep this page open until they are ready.
        </p>
        <div class="flex justify-end gap-3">
          <Button.button
            variant={:secondary}
            size={:md}
            phx-click={Modal.hide_modal(JS.push(@cancel), @dialog_id)}
          >
            Cancel
          </Button.button>
          <Button.button
            id={"#{@id}-submit"}
            type="submit"
            variant={:primary}
            size={:md}
            disabled={@pending}
          >
            {generate_label(@quantity, @pending)}
          </Button.button>
        </div>
        <span
          :if={@focus_field}
          id={"#{@id}-focus-#{@focus_nonce}"}
          class="hidden"
          phx-mounted={JS.focus(to: "##{@id}-#{@focus_field}")}
        />
      </.form>
    </Modal.modal>
    """
  end

  defp field_errors(%{show_errors: false}, _field), do: []

  # Read from the changeset: the form only exposes errors once the changeset has an action.
  defp field_errors(%{form: form}, field),
    do: for({^field, {message, _opts}} <- form.source.errors, do: message)

  defp generate_label(quantity, true) when is_integer(quantity),
    do: "Generating #{codes_label(quantity, :title)}"

  defp generate_label(_quantity, true), do: "Generating Codes"

  defp generate_label(quantity, false) when is_integer(quantity),
    do: "Generate #{codes_label(quantity, :title)}"

  defp generate_label(_quantity, false), do: "Generate Codes"

  @doc """
  "1 code", "2,500 codes"; with `:title`, "1 Code", "2,500 Codes".
  """
  @spec codes_label(integer() | nil, :sentence | :title) :: String.t()
  def codes_label(quantity, casing \\ :sentence)

  def codes_label(1, :sentence), do: "1 code"
  def codes_label(1, :title), do: "1 Code"

  def codes_label(quantity, :sentence) when is_integer(quantity),
    do: "#{format_count(quantity)} codes"

  def codes_label(quantity, :title) when is_integer(quantity),
    do: "#{format_count(quantity)} Codes"

  def codes_label(_quantity, :sentence), do: "codes"
  def codes_label(_quantity, :title), do: "Codes"
end
