defmodule OliWeb.Components.PaymentCodes.BatchTableModel do
  @moduledoc """
  Table model for a page of payment code batches, as returned by
  `Oli.Delivery.Paywall.PaymentCodeBatches.browse_batches/4`.

  The model knows nothing about routes or scopes beyond what its caller passes:

    * `:scope` - `{:template, id}` omits the Template column, `:global` shows it
    * `:ctx` - the session context, for dates
    * `:batch_path` - a function from a batch row to the path of its detail
    * `:download_path` - a function from a batch row to the path of its whole-batch download
    * `:template_path` - for `:global`, a function from a batch row to the template's Manage
      Payments path, or nil when the template was deleted
    * `:focus_batch_id` - the id of the batch whose link gets focus when rendered, used when
      returning from a batch
    * `:sort_by` and `:sort_order` - the initial sort, `:created_at` descending by default

  A row with a positive `:matching_codes` (a batch found by a code search) says under its name how
  many of its codes match.
  """

  use Phoenix.Component

  alias Oli.Delivery.Paywall.PaymentCodeBatches
  alias OliWeb.Common.Table.{ColumnSpec, SortableTableModel}
  alias OliWeb.Components.PaymentCodes
  alias Phoenix.LiveView.JS

  @doc """
  Builds the table model with `rows` as given (they are already sorted by the query).
  """
  @spec new([map()], keyword()) :: {:ok, %SortableTableModel{}}
  def new(rows, opts) do
    scope = Keyword.fetch!(opts, :scope)

    column_specs =
      [
        %ColumnSpec{
          name: :name,
          label: "Batch Name",
          render_fn: &__MODULE__.render_name/3,
          th_class: "min-w-[12rem] whitespace-nowrap",
          td_class: "py-[17px]"
        },
        scope == :global &&
          column(:template, "Template", &__MODULE__.render_template/3, sortable: false),
        column(:cost, "Cost", &__MODULE__.render_cost/3, sortable: false),
        column(:total_codes, "# Codes", &__MODULE__.render_count/3),
        column(:redeemed_count, "# Redeemed", &__MODULE__.render_count/3),
        column(:unused_count, "# Unused", &__MODULE__.render_count/3),
        column(:created_at, "Created", &__MODULE__.render_created/3),
        column(:created_by, "Created by", &__MODULE__.render_created_by/3),
        column(:download, download_header(), &__MODULE__.render_download/3, sortable: false)
      ]
      |> Enum.filter(& &1)

    sort_by = Keyword.get(opts, :sort_by, :created_at)

    {:ok, model} =
      SortableTableModel.new(
        rows: [],
        column_specs: column_specs,
        event_suffix: "",
        id_field: ["batch", :id],
        sort_by_spec: Enum.find(column_specs, &(&1.name == sort_by)),
        sort_order: Keyword.get(opts, :sort_order, :desc),
        data: %{
          ctx: Keyword.get(opts, :ctx),
          batch_path: Keyword.fetch!(opts, :batch_path),
          download_path: Keyword.fetch!(opts, :download_path),
          template_path: Keyword.get(opts, :template_path),
          focus_batch_id: Keyword.get(opts, :focus_batch_id)
        }
      )

    {:ok, Map.put(model, :rows, rows)}
  end

  # A column whose header and cells do not wrap.
  defp column(name, label, render_fn, opts \\ []) do
    %ColumnSpec{
      name: name,
      label: label,
      render_fn: render_fn,
      th_class: "whitespace-nowrap",
      td_class: "whitespace-nowrap",
      sortable: Keyword.get(opts, :sortable, true)
    }
  end

  defp download_header do
    assigns = %{}

    ~H|<span class="sr-only">Download</span>|
  end

  @doc false
  def render_name(assigns, batch, _spec) do
    assigns =
      Map.merge(assigns, %{
        batch: batch,
        path: assigns.batch_path.(batch),
        focus?: assigns[:focus_batch_id] == batch.id,
        matching: matching_label(batch.matching_codes)
      })

    ~H"""
    <.link
      id={"batch-link-#{@batch.id}"}
      patch={@path}
      phx-mounted={@focus? && JS.focus()}
      class="font-bold text-Text-text-link underline [overflow-wrap:anywhere] hover:no-underline focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2"
    >
      {@batch.name}
    </.link>
    <p :if={@matching} class="mt-1 text-sm leading-4 text-Text-text-low">{@matching}</p>
    """
  end

  defp matching_label(0), do: nil
  defp matching_label(1), do: "1 matching code"
  defp matching_label(count), do: "#{PaymentCodes.format_count(count)} matching codes"

  @doc false
  def render_template(assigns, batch, _spec) do
    path =
      case {batch.template, assigns[:template_path]} do
        {nil, _} -> nil
        {_template, nil} -> nil
        {_template, template_path} -> template_path.(batch)
      end

    assigns =
      Map.merge(assigns, %{path: path, label: PaymentCodeBatches.template_label(batch)})

    ~H"""
    <.link :if={@path} navigate={@path} class="text-Text-text-link underline hover:no-underline">
      {@label}
    </.link>
    <span :if={!@path}>{@label}</span>
    """
  end

  @doc false
  def render_cost(assigns, batch, _spec) do
    assigns = Map.merge(assigns, %{cost: PaymentCodes.template_cost(batch)})

    ~H"""
    <span>{@cost}</span>
    """
  end

  @doc false
  def render_count(assigns, batch, %ColumnSpec{name: name}) do
    assigns = Map.merge(assigns, %{count: PaymentCodes.format_count(Map.fetch!(batch, name))})

    ~H"""
    <span>{@count}</span>
    """
  end

  @doc false
  def render_created(assigns, batch, _spec) do
    label =
      case batch.created_at do
        nil -> PaymentCodeBatches.not_available()
        created_at -> PaymentCodes.format_date(created_at, assigns.ctx)
      end

    assigns = Map.merge(assigns, %{label: label})

    ~H"""
    <span>{@label}</span>
    """
  end

  @doc false
  def render_created_by(assigns, batch, _spec) do
    assigns = Map.merge(assigns, %{label: PaymentCodeBatches.creator_label(batch)})

    ~H"""
    <span>{@label}</span>
    """
  end

  @doc false
  def render_download(assigns, batch, _spec) do
    assigns = Map.merge(assigns, %{batch: batch, path: assigns.download_path.(batch)})

    ~H"""
    <PaymentCodes.download_button
      id={"download-batch-#{@batch.id}"}
      href={@path}
      batch_name={@batch.name}
    />
    """
  end
end
