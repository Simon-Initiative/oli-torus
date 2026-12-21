defmodule OliWeb.Components.PaymentCodes.CodeTableModel do
  @moduledoc """
  Table model for a page of the codes of one batch, as returned by
  `Oli.Delivery.Paywall.PaymentCodeBatches.browse_codes/5`.

  Options:

    * `:ctx` - the session context, for dates
    * `:student_path` - a function from a code row to the path of the redeeming student's profile
      in the course section where the code was redeemed, or nil
    * `:section_path` - a function from a code row to the path of that course section's Manage
      page, or nil
    * `:sort_by` and `:sort_order` - the initial sort, by payment code ascending by default
    * `:highlight` - the search text whose matches the Payment code column marks, or nil

  Codes that were not redeemed leave both redemption cells empty. A student or course section
  that is no longer available is shown as text, without a link.
  """

  use Phoenix.Component

  alias OliWeb.Common.Table.{ColumnSpec, SortableTableModel}
  alias OliWeb.Components.PaymentCodes

  @doc """
  Builds the table model with `rows` as given (they are already sorted by the query).
  """
  @spec new([map()], keyword()) :: {:ok, %SortableTableModel{}}
  def new(rows, opts) do
    column_specs = [
      %ColumnSpec{
        name: :code,
        label: "Payment code",
        render_fn: &__MODULE__.render_code/3,
        th_class: "whitespace-nowrap"
      },
      %ColumnSpec{
        name: :status,
        label: "Status",
        render_fn: &__MODULE__.render_status/3,
        th_class: "whitespace-nowrap"
      },
      %ColumnSpec{
        name: :redeemed_by,
        label: "Redeemed by",
        render_fn: &__MODULE__.render_redeemed_by/3,
        th_class: "whitespace-nowrap",
        td_class: "py-[17px]"
      },
      %ColumnSpec{
        name: :redeemed_for,
        label: "Redeemed for",
        render_fn: &__MODULE__.render_redeemed_for/3,
        th_class: "whitespace-nowrap"
      }
    ]

    sort_by = Keyword.get(opts, :sort_by, :code)

    {:ok, model} =
      SortableTableModel.new(
        rows: [],
        column_specs: column_specs,
        event_suffix: "",
        id_field: ["code", :id],
        sort_by_spec: Enum.find(column_specs, &(&1.name == sort_by)),
        sort_order: Keyword.get(opts, :sort_order, :asc),
        data: %{
          ctx: Keyword.get(opts, :ctx),
          student_path: Keyword.fetch!(opts, :student_path),
          section_path: Keyword.fetch!(opts, :section_path),
          # Built once here; every row of the page shares it.
          highlight: opts |> Keyword.get(:highlight) |> PaymentCodes.highlight_pattern()
        }
      )

    {:ok, Map.put(model, :rows, rows)}
  end

  @doc false
  def render_code(assigns, code, _spec) do
    assigns =
      Map.merge(assigns, %{
        segments: PaymentCodes.highlight_segments(code.code, assigns[:highlight])
      })

    ~H"""
    <span class="font-bold whitespace-nowrap" phx-no-format><.code_part :for={{part, matched?} <- @segments} part={part} matched={matched?} /></span>
    """
  end

  attr :part, :string, required: true
  attr :matched, :boolean, required: true

  defp code_part(%{matched: true} = assigns),
    do: ~H|<mark class="underline decoration-2 underline-offset-2">{@part}</mark>|

  defp code_part(assigns), do: ~H|{@part}|

  @doc false
  def render_status(assigns, code, _spec) do
    assigns = Map.merge(assigns, %{code: code})

    ~H"""
    <PaymentCodes.code_status status={@code.status} />
    """
  end

  @doc false
  def render_redeemed_by(assigns, %{student: nil}, _spec), do: ~H""

  def render_redeemed_by(assigns, code, _spec) do
    redeemed_on =
      case code.redeemed_on do
        nil -> nil
        date -> PaymentCodes.format_date(date, assigns.ctx)
      end

    assigns =
      Map.merge(assigns, %{
        code: code,
        path: assigns.student_path.(code),
        redeemed_on: redeemed_on
      })

    ~H"""
    <div class="flex flex-col gap-1">
      <.link
        :if={@path}
        href={@path}
        class="font-bold text-Text-text-link underline [overflow-wrap:anywhere] hover:no-underline"
      >
        {@code.student.name}
      </.link>
      <span :if={!@path} class="font-bold [overflow-wrap:anywhere]">{@code.student.name}</span>
      <span :if={@redeemed_on} class="text-sm leading-4 text-Text-text-low">{@redeemed_on}</span>
    </div>
    """
  end

  @doc false
  def render_redeemed_for(assigns, %{section: nil}, _spec), do: ~H""

  def render_redeemed_for(assigns, code, _spec) do
    assigns = Map.merge(assigns, %{code: code, path: assigns.section_path.(code)})

    ~H"""
    <.link
      :if={@path}
      href={@path}
      class="font-bold text-Text-text-link underline [overflow-wrap:anywhere] hover:no-underline"
    >
      {@code.section.title}
    </.link>
    <span :if={!@path} class="font-bold [overflow-wrap:anywhere]">{@code.section.title}</span>
    """
  end
end
