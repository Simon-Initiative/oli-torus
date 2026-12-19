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
  alias OliWeb.Common.{FormatDateTime, SessionContext, StripedPagedTable}
  alias OliWeb.Components.DesignTokens.Primitives.{Button, SearchBar}
  alias OliWeb.Components.{Modal, RemovableChip}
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
  The day of `datetime` in the time zone of the session `ctx`, with a short month: `Dec 14, 2026`.
  """
  @spec format_date(DateTime.t(), SessionContext.t()) :: String.t()
  def format_date(datetime, ctx),
    do: FormatDateTime.to_formatted_datetime(datetime, ctx, "{Mshort} {D}, {YYYY}")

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
  The parts of the shown payment code `code` (as `Oli.Delivery.Paywall.Payment.to_human_readable/1`
  writes it) with every match of the search `text` marked: a list of `{part, matched?}` in order.
  The text is compared as `Oli.Delivery.Paywall.PaymentCodeBatches.code_query/1` normalizes it,
  ignoring the code's separators, so a match that spans a separator marks the separator too. A
  text that cannot match a code marks nothing.
  """
  @spec highlight_segments(String.t(), String.t() | nil) :: [{String.t(), boolean()}]
  def highlight_segments(code, text) when is_binary(text) do
    case PaymentCodeBatches.code_query(text) do
      nil -> [{code, false}]
      query -> mark_matches(code, query)
    end
  end

  def highlight_segments(code, _text), do: [{code, false}]

  # "-?" lets a match span the code's separator.
  defp mark_matches(code, query) do
    pattern = query |> String.graphemes() |> Enum.join("-?") |> Regex.compile!()

    pattern
    |> Regex.split(code, include_captures: true, trim: true)
    |> Enum.map(&{&1, &1 =~ pattern})
  end

  @doc """
  A search field for batches or codes, in a form that sends `change` with its `text_search`
  value on every change (debounced) and on submission, and `clear` from its clear control. `label`
  is both the visible placeholder and the field's accessible name. It renders only what it is
  given, so the template and global payment code pages can share it. The field's `data-focus`
  holds the command that focuses it, for the page to run once a clear has been applied.
  """
  attr :id, :string, required: true
  attr :value, :string, default: ""
  attr :label, :string, required: true
  attr :change, :string, required: true
  attr :clear, :string, required: true

  def search_form(assigns) do
    ~H"""
    <.form for={%{}} id={@id} phx-change={@change} phx-submit={@change} class="flex w-full sm:w-auto">
      <SearchBar.search_bar
        id={"#{@id}-input"}
        name="text_search"
        value={@value}
        placeholder={@label}
        aria_label={@label}
        autocomplete="off"
        on_clear={@clear}
        class="min-w-0 flex-1 sm:w-[296px] sm:flex-none focus-within:outline focus-within:outline-2 focus-within:outline-Text-text-link"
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
  The status filter of a batch's codes: a button showing its visible "Status" label and the
  chosen status ("Status: All" when none), which opens the list of statuses a code can be filtered
  by. Choosing one shows it on the button, sends `change` with `status` (`""` for All), closes the
  list and returns focus to the button. A chosen status shows in the active style once `value`
  holds it. The button's `data-focus` holds the command that focuses it, for the page to run once
  the filters clear.

  `key` must differ on every mount of the page: with `value`, it names the elements that show the
  status, so a status shown before the page applied it never outlives a new `value` or a remount.

  The button hugs its text and never grows past its container: in a narrower one it clips the
  status.
  """
  attr :id, :string, required: true
  attr :key, :string, required: true
  attr :value, :string, default: ""
  attr :change, :string, required: true

  def status_filter(assigns) do
    options = [
      {"", "All"}
      | for(
          status <- [:unused, :redeemed, :deactivated, :invalidated],
          do: {Atom.to_string(status), PaymentCodeBatches.status_label(status)}
        )
    ]

    assigns =
      assign(assigns,
        options: options,
        list_id: "#{assigns.id}-options",
        trigger_id: "#{assigns.id}-trigger",
        text_id: option_id("#{assigns.id}-text-#{assigns.key}", assigns.value)
      )

    assigns =
      assign(assigns,
        select: fn value ->
          JS.set_attribute({"hidden", "hidden"}, to: "##{assigns.text_id} > span")
          |> JS.remove_attribute("hidden", to: "##{option_id(assigns.text_id, value)}")
          |> JS.push(assigns.change, value: %{status: value})
          |> JS.hide(to: "##{assigns.list_id}")
          |> JS.focus(to: "##{assigns.trigger_id}")
        end
      )

    ~H"""
    <div
      id={@id}
      phx-hook="AccessibleFilterDropdown"
      phx-click-away={JS.hide(to: "##{@list_id}")}
      class="relative flex min-w-0 max-w-full"
    >
      <button
        id={@trigger_id}
        type="button"
        data-filter-trigger
        data-focus={JS.focus()}
        aria-expanded="false"
        aria-controls={@list_id}
        phx-click={JS.toggle(to: "##{@list_id}")}
        class={[
          "relative flex h-[35px] min-w-0 max-w-full cursor-pointer items-center rounded-[3px] border bg-Background-bg-secondary pl-[9px] pr-[35px] text-base font-semibold leading-6",
          "focus-visible:outline focus-visible:outline-2 focus-visible:outline-Text-text-link",
          if(@value == "",
            do:
              "border-Border-border-default text-Text-text-high hover:border-Text-text-button hover:text-Text-text-button",
            else: "border-Text-text-button text-Text-text-button"
          )
        ]}
      >
        <span class="truncate" phx-no-format>Status: <span id={@text_id}><span
              :for={{value, label} <- @options}
              id={option_id(@text_id, value)}
              hidden={value != @value}
            >{label}</span></span></span>
        <Icons.chevron_down
          variant="stroke"
          view_box="0 0 16 16"
          path="M4 7L8 11L12 7"
          width="16"
          height="16"
          class="pointer-events-none absolute right-[9px] top-1/2 -translate-y-1/2"
        />
      </button>
      <.option_list
        id={@list_id}
        options={@options}
        selected={@value}
        select={@select}
        class="left-[-2px] top-[37px] min-w-[113px] w-max"
      />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :options, :list, required: true, doc: "`{value, label}` pairs, in the order shown"
  attr :selected, :string, required: true

  attr :select, :any,
    required: true,
    doc: "a function from an option's value to its click's command"

  attr :class, :any, default: nil

  defp option_list(assigns) do
    ~H"""
    <div
      id={@id}
      data-filter-panel
      phx-hook="DropdownListFocus"
      class={[
        "absolute z-50 hidden overflow-y-auto rounded-md border border-Specially-Tokens-Border-border-input bg-Specially-Tokens-Fill-fill-input px-2 py-1",
        @class
      ]}
    >
      <button
        :for={{value, label} <- @options}
        id={option_id(@id, value)}
        type="button"
        aria-current={value == @selected && "true"}
        phx-click={@select.(value)}
        class="group flex min-h-[24px] w-full cursor-pointer items-center justify-between gap-2 py-1 text-left text-sm font-normal leading-4 [overflow-wrap:anywhere] text-Text-text-low aria-[current=true]:text-Text-text-high focus-visible:outline focus-visible:outline-2 focus-visible:outline-Text-text-link"
      >
        {label}
        <Icons.check_16 class="invisible shrink-0 stroke-current group-aria-[current=true]:visible" />
      </button>
    </div>
    """
  end

  defp option_id(list_id, ""), do: "#{list_id}-none"
  defp option_id(list_id, value), do: "#{list_id}-#{value}"

  attr :id, :string, required: true
  attr :value, :string, required: true
  attr :options, :list, required: true, doc: "`{value, label}` pairs, \"Select option\" first"

  # The choice stays on the client until Apply, so a date typed in the same form is kept; its id
  # changes with the form key, so closing the panel renders the applied value afresh.
  defp creator_select(assigns) do
    assigns =
      assign(assigns,
        list_id: "#{assigns.id}-options",
        trigger_id: "#{assigns.id}-trigger",
        text_id: "#{assigns.id}-text",
        input_id: "#{assigns.id}-value"
      )

    assigns =
      assign(assigns,
        select: fn value ->
          JS.set_attribute({"value", value}, to: "##{assigns.input_id}")
          |> JS.set_attribute({"hidden", "hidden"}, to: "##{assigns.text_id} > span")
          |> JS.remove_attribute("hidden", to: "##{option_id(assigns.text_id, value)}")
          |> JS.remove_attribute("aria-current", to: "##{assigns.list_id} [aria-current]")
          |> JS.set_attribute({"aria-current", "true"},
            to: "##{option_id(assigns.list_id, value)}"
          )
          |> JS.hide(to: "##{assigns.list_id}")
          |> JS.focus(to: "##{assigns.trigger_id}")
        end
      )

    ~H"""
    <div
      id={@id}
      phx-hook="AccessibleFilterDropdown"
      phx-click-away={JS.hide(to: "##{@list_id}")}
      class="relative"
    >
      <input type="hidden" id={@input_id} name="created_by" value={@value} />
      <button
        id={@trigger_id}
        type="button"
        data-filter-trigger
        aria-expanded="false"
        aria-controls={@list_id}
        aria-labelledby={"#{@id}-label #{@text_id}"}
        phx-click={JS.toggle(to: "##{@list_id}")}
        class="flex h-[34px] w-full cursor-pointer items-center rounded-md border border-Specially-Tokens-Border-border-input bg-Specially-Tokens-Fill-fill-input py-[3px] pl-[6px] pr-12 text-left text-base font-medium focus-visible:outline focus-visible:outline-2 focus-visible:outline-Text-text-link"
      >
        <span id={@text_id} class="min-w-0 truncate">
          <span
            :for={{value, label} <- @options}
            id={option_id(@text_id, value)}
            hidden={value != @value}
            class={if(value == "", do: "text-Text-text-low", else: "text-Text-text-high")}
            phx-no-format
          >{label}</span>
        </span>
        <Icons.chevron_down
          variant="stroke"
          view_box="0 0 24 24"
          path="M6 9L12 15L18 9"
          width="24"
          height="24"
          stroke_width="2"
          class="pointer-events-none absolute right-[18px] top-[17px] -translate-y-1/2 text-Icon-icon-default"
        />
      </button>
      <.option_list
        id={@list_id}
        options={@options}
        selected={@value}
        select={@select}
        class="left-0 top-9 max-h-60 w-full"
      />
    </div>
    """
  end

  @doc """
  The batch list's filters: a **Filter** button, the Clear All Filters button, and the dialog the
  Filter button controls, with the creation date range and the creator. The page owns whether the
  dialog is `open`: the Filter button sends `toggle`; Cancel and Escape send `cancel` with
  `focus: "true"`, for the Filter button to take focus back, and a click outside sends it without,
  leaving focus where the admin clicked. The form sends `apply` with `created_after`,
  `created_before` and `created_by`. Each date field's `data-focus` holds the command that
  focuses it.

  `values` are the values the form shows; `errors` maps `:created_after` / `:created_before` to
  the message shown under that field. A new `form_key` renders a new form with new fields, so
  neither a rejected draft nor a value typed and then cancelled comes back; the page makes it
  unique to each mount, so a reconnect does not restore one either. `active_count` is the number of filters applied: the Filter button shows a dot
  and says the count inside its accessible name.
  """
  attr :id, :string, required: true
  attr :open, :boolean, required: true
  attr :form_key, :string, required: true
  attr :values, :map, required: true
  attr :errors, :map, default: %{}
  attr :creator_options, :list, required: true
  attr :active_count, :integer, required: true
  attr :toggle, :string, required: true
  attr :cancel, :string, required: true
  attr :apply, :string, required: true
  attr :clear, :string, required: true

  def filter_panel(assigns) do
    ~H"""
    <div
      id={@id}
      class="relative flex flex-wrap items-center gap-2"
      phx-click-away={@open && JS.push(@cancel)}
    >
      <button
        id={"#{@id}-button"}
        type="button"
        aria-expanded={to_string(@open)}
        aria-controls={"#{@id}-panel"}
        phx-click={@toggle}
        data-focus={JS.focus()}
        class="flex h-[34px] min-w-[88px] items-center gap-1.5 whitespace-nowrap rounded-[3px] px-1.5 text-base font-medium leading-6 text-Text-text-high hover:text-Text-text-button"
      >
        <span aria-hidden="true"><Icons.filter class="stroke-current" /></span>
        Filter
        <span
          :if={@active_count > 0}
          data-filters-applied
          aria-hidden="true"
          class="h-2 w-2 shrink-0 rounded-full bg-Text-text-button"
        >
        </span>
        <span :if={@active_count > 0} class="sr-only">{filters_applied(@active_count)}</span>
      </button>
      <.clear_filters_button id={"#{@id}-clear"} active={@active_count > 0} clear={@clear} />
      <div
        id={"#{@id}-panel"}
        role={@open && "dialog"}
        aria-label={@open && "Filters"}
        phx-window-keydown={@open && JS.push(@cancel, value: %{focus: "true"})}
        phx-key="Escape"
        phx-hook="KeepInViewport"
        class={[
          "absolute left-0 top-full z-50 mt-2 w-[660px] rounded-md bg-Background-bg-secondary pb-9 pl-[23px] pr-[27px] pt-5 shadow-[0px_2px_6.1px_0px_rgba(0,0,0,0.25)]",
          !@open && "hidden"
        ]}
      >
        <.form
          id={"#{@id}-form-#{@form_key}"}
          for={%{}}
          phx-submit={@apply}
          class="flex flex-col gap-[21px]"
        >
          <fieldset class="flex flex-col gap-2.5">
            <legend class="mb-2.5 text-base font-medium leading-[11px] text-Text-text-high">
              Creation Date
            </legend>
            <div class="flex flex-col gap-1">
              <p id={"#{@id}-hint"} class="text-sm leading-4 text-Text-text-high">
                If both dates are specified, they will be interpreted as a range.
              </p>
              <div class="flex flex-wrap items-start gap-x-1.5 gap-y-2">
                <.date_bound
                  id={@id}
                  form_key={@form_key}
                  field="created_after"
                  error_key={:created_after}
                  label="After"
                  gap="gap-[7px]"
                  values={@values}
                  errors={@errors}
                />
                <.date_bound
                  id={@id}
                  form_key={@form_key}
                  field="created_before"
                  error_key={:created_before}
                  label="and/or before"
                  gap="gap-2"
                  values={@values}
                  errors={@errors}
                />
              </div>
            </div>
          </fieldset>
          <div class="flex flex-col gap-2">
            <label
              id={"#{@id}-created_by-#{@form_key}-label"}
              for={"#{@id}-created_by-#{@form_key}-trigger"}
              class="text-base font-medium leading-[11px] text-Text-text-high"
            >
              Created by
            </label>
            <.creator_select
              id={"#{@id}-created_by-#{@form_key}"}
              value={@values["created_by"] || ""}
              options={[{"", "Select option"} | Enum.map(@creator_options, fn {l, v} -> {v, l} end)]}
            />
          </div>
          <div class="flex justify-end gap-[21px]">
            <Button.button
              type="button"
              variant={:secondary}
              size={:sm}
              phx-click={JS.push(@cancel, value: %{focus: "true"})}
            >
              Cancel
            </Button.button>
            <Button.button type="submit" variant={:primary} size={:sm}>Apply</Button.button>
          </div>
        </.form>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :form_key, :string, required: true
  attr :field, :string, required: true
  attr :error_key, :atom, required: true
  attr :label, :string, required: true
  attr :gap, :string, required: true
  attr :values, :map, required: true
  attr :errors, :map, required: true

  defp date_bound(assigns) do
    assigns =
      assign(assigns,
        input_id: "#{assigns.id}-#{assigns.field}-#{assigns.form_key}",
        error: Map.get(assigns.errors, assigns.error_key)
      )

    ~H"""
    <div class="flex flex-col gap-1">
      <div class={["flex items-center", @gap]}>
        <label for={@input_id} class="text-sm text-Text-text-high">{@label}</label>
        <div class="relative">
          <input
            id={@input_id}
            type="datetime-local"
            name={@field}
            value={@values[@field]}
            aria-invalid={@error && "true"}
            data-focus={JS.focus()}
            aria-describedby={
              Enum.join(["#{@id}-hint" | List.wrap(@error && "#{@input_id}-error")], " ")
            }
            class="h-8 w-[188px] rounded-lg border border-Specially-Tokens-Border-border-input !bg-Specially-Tokens-Fill-fill-input py-[7px] pl-[7px] pr-[5px] text-sm leading-4 text-Text-text-high [&::-webkit-calendar-picker-indicator]:m-0 [&::-webkit-calendar-picker-indicator]:h-4 [&::-webkit-calendar-picker-indicator]:w-4 [&::-webkit-calendar-picker-indicator]:cursor-pointer [&::-webkit-calendar-picker-indicator]:p-0 [&::-webkit-calendar-picker-indicator]:opacity-0"
          />
          <Icons.calendar class="pointer-events-none absolute right-1.5 top-2 hidden stroke-Icon-icon-default supports-[selector(::-webkit-calendar-picker-indicator)]:block" />
        </div>
      </div>
      <p :if={@error} id={"#{@input_id}-error"} role="alert" class="text-sm text-Text-text-danger">
        {@error}
      </p>
    </div>
    """
  end

  defp filters_applied(1), do: "1 filter applied"
  defp filters_applied(count), do: "#{count} filters applied"

  @doc """
  The applied filters as removable chips, in the order given. Each chip's remove button is named
  "Remove filter <label>" and sends `remove` with `filter` set to the chip's `key`. A chip's id is
  `<id>-<key>` and its `data-focus` holds the command that focuses its remove button. Renders
  nothing without chips.
  """
  attr :id, :string, required: true
  attr :chips, :list, required: true, doc: "maps with a `key` and a `label`"
  attr :remove, :string, required: true

  def filter_chips(assigns) do
    ~H"""
    <div
      :if={@chips != []}
      id={@id}
      class="flex flex-wrap items-center gap-x-1 gap-y-2 [&>*]:max-w-full [&_span]:whitespace-normal [&_span]:break-words sm:[&_span]:whitespace-nowrap"
    >
      <RemovableChip.removable_chip
        :for={chip <- @chips}
        id={"#{@id}-#{chip.key}"}
        data-focus={JS.focus(to: "##{@id}-#{chip.key} button")}
        label={chip.label}
        remove_label={"Remove filter #{chip.label}"}
        on_remove={@remove}
        values={%{filter: chip.key}}
      />
    </div>
    """
  end

  @doc """
  The Clear All Filters button. It sends `clear`, and is disabled while no filter is `active`
  (a search alone is not a filter).
  """
  attr :id, :string, required: true
  attr :active, :boolean, required: true
  attr :clear, :string, required: true

  def clear_filters_button(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      phx-click={@clear}
      disabled={!@active}
      class="flex items-center gap-1.5 whitespace-nowrap text-base font-medium leading-6 text-Text-text-high enabled:hover:text-Text-text-button disabled:cursor-not-allowed disabled:text-Text-text-low"
    >
      <span aria-hidden="true">
        <Icons.trash stroke_width="1.5" class="h-6 w-6" />
      </span>
      Clear All Filters
    </button>
    """
  end

  @doc """
  The table of batches, with its loading, failed and empty states.

  `batches` is an `AsyncResult` whose result is `%{model: table_model, total_count: count}`.
  While a page loads, the previous page stays visible. With a `search`, an empty result names it
  and offers `clear`; while `filtered`, it says that the search or filters match no batch
  instead, and also offers `clear_filters`. `announcement` is the text of the table's polite live
  region.
  """
  attr :id, :string, default: "payment-code-batches"
  attr :batches, AsyncResult, required: true
  attr :offset, :integer, required: true
  attr :limit, :integer, required: true
  attr :retry, :string, required: true, doc: "the event that loads the batches again"
  attr :empty_message, :string, default: "No batches have been created for this template yet."
  attr :search, :string, default: nil, doc: "the active search text, if any"
  attr :clear, :string, default: nil, doc: "the event that clears the search"
  attr :filtered, :boolean, default: false, doc: "whether a filter is active"
  attr :clear_filters, :string, default: nil, doc: "the event that clears the filters"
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
      filtered_no_match_message="No batches match the current search or filters."
      clear={@clear}
      filtered={@filtered}
      clear_filters={@clear_filters}
      announcement={@announcement}
    />
    """
  end

  @doc """
  The table of the codes of one batch, with its loading, failed and empty states.

  `codes` is an `AsyncResult` whose result is `%{model: table_model, total_count: count}`. With a
  `search`, an empty result names it and offers `clear`; while `filtered`, it says that the search
  or filters match no code instead, and also offers `clear_filters`. `announcement` is the text of
  the table's polite live region.
  """
  attr :id, :string, default: "payment-codes"
  attr :codes, AsyncResult, required: true
  attr :offset, :integer, required: true
  attr :limit, :integer, required: true
  attr :retry, :string, required: true, doc: "the event that loads the codes again"
  attr :empty_message, :string, default: "This batch has no codes."
  attr :search, :string, default: nil, doc: "the active search text, if any"
  attr :clear, :string, default: nil, doc: "the event that clears the search"
  attr :filtered, :boolean, default: false, doc: "whether a filter is active"
  attr :clear_filters, :string, default: nil, doc: "the event that clears the filters"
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
      filtered_no_match_message="No codes match the current search or filters."
      clear={@clear}
      filtered={@filtered}
      clear_filters={@clear_filters}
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
  attr :filtered_no_match_message, :string, default: nil
  attr :clear, :string, required: true
  attr :filtered, :boolean, default: false
  attr :clear_filters, :string, default: nil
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

    assigns = assign(assigns, criteria?: assigns.searching? or assigns.filtered)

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
            :if={@settled? and @criteria?}
            id={"#{@id}-no-match"}
            class="flex flex-wrap items-center gap-3 px-4 py-8 border border-Border-border-default bg-Background-bg-secondary"
          >
            <p class="min-w-0 text-Text-text-medium [overflow-wrap:anywhere]">
              {if @filtered, do: @filtered_no_match_message, else: @no_match_message}
            </p>
            <Button.button
              :if={@filtered}
              variant={:secondary}
              size={:sm}
              phx-click={@clear_filters}
            >
              Clear All Filters
            </Button.button>
            <Button.button :if={@searching?} variant={:secondary} size={:sm} phx-click={@clear}>
              Clear Search
            </Button.button>
          </div>
          <div
            :if={@settled? and not @criteria?}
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
