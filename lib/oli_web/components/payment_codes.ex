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
  alias OliWeb.Common.StripedPagedTable
  alias OliWeb.Components.DesignTokens.Primitives.Button
  alias OliWeb.Components.Modal
  alias OliWeb.Icons
  alias Phoenix.LiveView.AsyncResult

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
    <span class={["font-semibold", @class]} data-status={@status}>{@label}</span>
    """
  end

  defp status_class(:unused), do: "text-Text-text-accent-purple"
  defp status_class(:redeemed), do: "text-Text-text-accent-green"
  defp status_class(:deactivated), do: "text-Text-text-low"
  defp status_class(:invalidated), do: "text-Text-text-danger"
  defp status_class(_), do: "text-Text-text-accent-orange"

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
      class="whitespace-nowrap"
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
  While a page loads, the previous page stays visible.
  """
  attr :id, :string, default: "payment-code-batches"
  attr :batches, AsyncResult, required: true
  attr :offset, :integer, required: true
  attr :limit, :integer, required: true
  attr :retry, :string, required: true, doc: "the event that loads the batches again"

  attr :empty_message, :string, default: "No batches have been created for this template yet."

  def batch_table(assigns) do
    ~H"""
    <section
      id={@id}
      aria-labelledby={"#{@id}-heading"}
      aria-busy={to_string(@batches.loading != nil)}
    >
      <h2 id={"#{@id}-heading"} class="sr-only">Payment code batches</h2>
      <.load_state
        id={"#{@id}-state"}
        result={@batches}
        retry={@retry}
        loading_message="Loading batches…"
        failed_message="The batches could not be loaded."
      />
      <%= case @batches do %>
        <% %AsyncResult{ok?: true, result: %{total_count: 0}} -> %>
          <div
            id={"#{@id}-empty"}
            class="px-4 py-8 border border-Border-border-default bg-Background-bg-secondary"
          >
            <p class="text-Text-text-medium">{@empty_message}</p>
          </div>
        <% %AsyncResult{ok?: true, result: %{model: model, total_count: total_count}} -> %>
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
            additional_table_class="w-full !table-auto"
            overflow_class="block"
          />
        <% _ -> %>
      <% end %>
    </section>
    """
  end

  @doc """
  The table of the codes of one batch, with its loading and failed states.

  `codes` is an `AsyncResult` whose result is `%{model: table_model, total_count: count}`.
  """
  attr :id, :string, default: "payment-codes"
  attr :codes, AsyncResult, required: true
  attr :offset, :integer, required: true
  attr :limit, :integer, required: true
  attr :retry, :string, required: true, doc: "the event that loads the codes again"
  attr :empty_message, :string, default: "This batch has no codes."

  def code_table(assigns) do
    ~H"""
    <section id={@id} aria-labelledby={"#{@id}-heading"} aria-busy={to_string(@codes.loading != nil)}>
      <h2 id={"#{@id}-heading"} class="sr-only">Payment codes</h2>
      <.load_state
        id={"#{@id}-state"}
        result={@codes}
        retry={@retry}
        loading_message="Loading codes…"
        failed_message="The codes could not be loaded."
      />
      <%= case @codes do %>
        <% %AsyncResult{ok?: true, result: %{total_count: 0}} -> %>
          <div
            id={"#{@id}-empty"}
            class="px-4 py-8 border border-Border-border-default bg-Background-bg-secondary"
          >
            <p class="text-Text-text-medium">{@empty_message}</p>
          </div>
        <% %AsyncResult{ok?: true, result: %{model: model, total_count: total_count}} -> %>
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
            additional_table_class="w-full !table-auto"
            overflow_class="block"
          />
        <% _ -> %>
      <% end %>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :result, AsyncResult, required: true
  attr :retry, :string, required: true
  attr :loading_message, :string, required: true
  attr :failed_message, :string, required: true

  defp load_state(assigns) do
    ~H"""
    <div id={@id}>
      <p
        :if={@result.loading}
        role="status"
        class="flex items-center gap-2 py-3 text-Text-text-medium"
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
