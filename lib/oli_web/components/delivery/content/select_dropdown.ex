defmodule OliWeb.Delivery.Content.SelectDropdown do
  use OliWeb, :html

  import OliWeb.Components.Delivery.Buttons, only: [toggle_chevron: 1]

  alias OliWeb.Icons
  alias Phoenix.LiveView.JS

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :phx_change, :string, required: true
  attr :disabled, :boolean, default: false
  attr :target, :any, default: nil
  attr :selected_value, :string, default: nil
  attr :options, :list, required: true
  # When false, clicking an option closes the dropdown but does NOT push
  # @phx_change to the server. Useful for read-only displays (e.g. debug panes)
  # where the dropdown exists to show the selected value + the allowed set.
  attr :push_on_select, :boolean, default: true
  # When true, the dropdown renders with `aria-readonly="true"` (per WAI-ARIA
  # 1.2: "not editable, but otherwise operable") plus dimmed styling so both
  # assistive tech and sighted users perceive it as non-editable. Dropdown
  # still opens on click so users can see the allowed values. Typically
  # paired with push_on_select: false.
  attr :readonly, :boolean, default: false
  # When true, the trigger renders at a reduced height (h-7) to fit alongside
  # plain text rows in dense displays (e.g. debug panes). Default keeps h-9.
  attr :compact, :boolean, default: false
  attr :label, :string, default: nil

  def render(assigns) do
    effective_value =
      assigns.selected_value ||
        (List.first(assigns.options) && List.first(assigns.options).value)

    assigns =
      assign(assigns,
        effective_value: effective_value,
        height_class: if(assigns.compact, do: "h-6", else: "h-9"),
        label_size_class: if(assigns.compact, do: "text-sm", else: "text-base"),
        # Compact uses `border` (inside box-sizing) instead of `outline` so the
        # outer chrome doesn't extend visual height beyond the box.
        border_class:
          if(assigns.compact,
            do: "border border-Border-border-subtle",
            else: "outline outline-1 #{outline_class(effective_value, assigns.readonly)}"
          )
      )

    ~H"""
    <div
      id={"#{@id}-filter-dropdown"}
      phx-hook="AccessibleFilterDropdown"
      class={"flex flex-col relative rounded #{@border_class} #{@height_class}"}
    >
      <button
        type="button"
        data-filter-trigger
        disabled={@disabled}
        aria-label={accessible_label(@label, @effective_value, @options)}
        aria-expanded="false"
        aria-controls={"#{@id}-options-container"}
        phx-click={
          if(!@disabled,
            do:
              JS.toggle(to: "##{@id}-options-container")
              |> JS.toggle(to: "##{@id}-down-icon")
              |> JS.toggle(to: "##{@id}-up-icon")
          )
        }
        class={[
          "flex gap-x-2 px-2 justify-between items-center w-auto rounded",
          @height_class,
          cond do
            @disabled -> "bg-gray-300 hover:cursor-not-allowed"
            @readonly -> "cursor-default"
            true -> "hover:cursor-pointer"
          end
        ]}
        aria-readonly={if @readonly, do: "true"}
        aria-disabled={if @disabled, do: "true"}
        id={"#{@id}-selected-options-container"}
      >
        <div class="flex gap-1 flex-wrap">
          <span class={"#{@label_size_class} font-semibold leading-none #{label_color(@readonly)}"}>
            {selected_option_label(@effective_value, @options)}
          </span>
        </div>
        <.toggle_chevron id={@id} map_values={%{@effective_value => ""}} />
      </button>

      <div class="relative">
        <div
          data-filter-panel
          class="py-2 px-2 hidden z-50 absolute dark:bg-gray-800 bg-white w-48 border overflow-y-auto top-1 rounded"
          id={"#{@id}-options-container"}
          phx-click-away={
            JS.hide() |> JS.hide(to: "##{@id}-up-icon") |> JS.show(to: "##{@id}-down-icon")
          }
        >
          <.form for={%{}} phx-change={@phx_change} phx-target={@target}>
            <div class="flex flex-col gap-2">
              <select name={@name} class="hidden" />
              <button
                :for={opt <- @options}
                type="button"
                name={@name}
                value={opt.value}
                class="flex flex-row justify-between text-left text-sm text-Text-text-high bg-Specially-Tokens-Fill-fill-input hover:bg-Fill-fill-hover px-2 py-1 rounded"
                phx-click={option_click_js(@id, @phx_change, @push_on_select)}
                phx-target={@target}
                phx-value-filter={opt.value}
              >
                <span class={" #{if opt.value == @selected_value, do: "text-Text-text-high", else: "text-Text-text-low"}"}>
                  {opt.label}
                </span>
                <%= if opt.value == @selected_value do %>
                  <Icons.check stroke_class="stroke-Icon-icon-active" />
                <% end %>
              </button>
            </div>
          </.form>
        </div>
      </div>
    </div>
    """
  end

  defp option_click_js(id, phx_change, push_on_select) do
    close_js =
      JS.hide(to: "##{id}-options-container")
      |> JS.hide(to: "##{id}-up-icon")
      |> JS.show(to: "##{id}-down-icon")
      |> JS.focus(to: "##{id}-selected-options-container")

    if push_on_select, do: JS.push(close_js, phx_change), else: close_js
  end

  defp outline_class(_selected, true), do: "outline-Border-border-subtle"
  defp outline_class(nil, _), do: "outline-Border-border-default"
  defp outline_class(_selected, _), do: "outline-Text-text-button"

  defp label_color(true), do: "text-Text-text-low"
  defp label_color(_), do: "text-Text-text-button"

  defp selected_option_label(selected, options) do
    selected_str = to_string(selected)

    options
    |> Enum.find(fn o -> to_string(o.value) == selected_str end)
    |> case do
      %{label: label} -> label
      _ -> selected_str
    end
  end

  defp accessible_label(nil, selected, options), do: selected_option_label(selected, options)

  defp accessible_label(label, selected, options) do
    "#{label}: #{selected_option_label(selected, options)}"
  end
end
