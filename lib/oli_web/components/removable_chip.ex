defmodule OliWeb.Components.RemovableChip do
  @moduledoc """
  A pill-shaped chip with a remove button, for values the user can take back one at a time,
  such as message recipients or applied filters.

  The remove button sends `on_remove` with `values` as `phx-value-*` attributes, to `target`
  when given. Extra attributes, such as `data-overflow-chip` for the `OverflowChipList` hook,
  go on the chip.
  """

  use Phoenix.Component

  alias OliWeb.Icons

  attr :label, :string, required: true, doc: "the visible text"
  attr :remove_label, :string, required: true, doc: "the remove button's accessible name"
  attr :on_remove, :string, required: true, doc: "the event the remove button sends"
  attr :target, :any, default: nil, doc: "the `phx-target` of the remove button"
  attr :values, :map, default: %{}, doc: "sent with the event, as `phx-value-<key>`"
  attr :rest, :global

  @doc """
  Renders a removable chip.

      <.removable_chip
        label="student@example.edu"
        remove_label="Recipient: student@example.edu, remove"
        on_remove="remove_recipient"
        values={%{student_id: 12}}
      />
  """
  def removable_chip(assigns) do
    assigns =
      assign(
        assigns,
        :value_attrs,
        Enum.map(assigns.values, fn {k, v} -> {"phx-value-#{k}", v} end)
      )

    ~H"""
    <div
      class="inline-flex shrink-0 items-center gap-1 rounded-[12px] border border-Border-border-default bg-Specially-Tokens-Fill-fill-detail-pill px-2 py-1"
      {@rest}
    >
      <button
        type="button"
        phx-click={@on_remove}
        phx-target={@target}
        class="inline-flex h-4 w-4 items-center justify-center text-Text-text-high"
        aria-label={@remove_label}
        {@value_attrs}
      >
        <Icons.close_sm class="h-4 w-4 stroke-current" />
      </button>
      <span
        class="max-w-[220px] truncate text-sm font-semibold leading-4 text-Text-text-high"
        title={@label}
      >
        {@label}
      </span>
    </div>
    """
  end
end
