defmodule OliWeb.Products.Payments.ExistingPaymentsView do
  @moduledoc """
  Audit view of the payment records whose section is a template: payment codes and direct,
  bypass and invalidated payments, searchable by code and section title.

  This is the payments table the template's Manage Payments page showed before it listed code
  batches; it stays available from that page. Admins only, checked again on every navigation.
  """

  use OliWeb, :live_view

  import OliWeb.DelegatedEvents

  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Section
  alias Oli.Repo.{Paging, Sorting}
  alias OliWeb.AuthorAuth
  alias OliWeb.Common.{Params, PagedTable, TextSearch}
  alias OliWeb.Common.Table.SortableTableModel
  alias OliWeb.Products.Payments.TableModel
  alias OliWeb.Sections.Mount

  @limit 20
  @text_search_tooltip """
  Search by payment code and section title.
  """

  on_mount {OliWeb.AuthorAuth, :ensure_admin}
  on_mount OliWeb.LiveSessionPlugs.SetCtx

  def mount(%{"product_id" => product_slug}, session, socket) do
    case Sections.get_section_by(slug: product_slug) do
      %Section{type: :blueprint} = product ->
        {:ok, table_model} = TableModel.new([], socket.assigns.ctx)

        {:ok,
         assign(socket,
           product: product,
           product_slug: product_slug,
           total_count: 0,
           table_model: table_model,
           title: "#{product.title} Existing Payments",
           offset: 0,
           limit: @limit,
           text_search: "",
           text_search_tooltip: @text_search_tooltip,
           author_session: Map.take(session, ["author_token"])
         )}

      _ ->
        Mount.handle_error(socket, {:error, :not_found})
    end
  end

  def render(assigns) do
    ~H"""
    <div class="flex flex-col gap-4 px-4 py-6 md:px-8">
      <div>
        <.link
          navigate={~p"/authoring/products/#{@product_slug}/payments"}
          class="inline-flex items-center gap-2 text-Text-text-link hover:underline"
        >
          <OliWeb.Icons.back_arrow class="w-4 h-4 stroke-current" /> Return to payment code batches
        </.link>
      </div>

      <header class="flex flex-col gap-2">
        <h1 class="text-2xl font-bold text-Text-text-high">{@product.title} Existing Payments</h1>
        <p class="text-Text-text-medium">
          Audit the payment records of this template, including direct, bypass and invalidated payments.
        </p>
      </header>

      <TextSearch.render
        id="text-search"
        aria_label="Search payments"
        reset="text_search_reset"
        change="text_search_change"
        text={@text_search}
        event_target={nil}
        tooltip={@text_search_tooltip}
      />

      <PagedTable.render
        page_change="paged_table_page_change"
        sort="paged_table_sort"
        total_count={@total_count}
        filter={@text_search}
        limit={@limit}
        offset={@offset}
        table_model={@table_model}
      />
    </div>
    """
  end

  def handle_params(params, _, socket) do
    case AuthorAuth.reauthorize(socket, socket.assigns.author_session, :ensure_admin) do
      {:cont, socket} -> browse(params, socket)
      {:halt, socket} -> {:noreply, socket}
    end
  end

  defp browse(params, socket) do
    table_model = SortableTableModel.update_from_params(socket.assigns.table_model, params)
    offset = Params.get_int_param(params, "offset", 0)
    text_search = Params.get_param(params, "text_search", "")

    sorting = %Sorting{direction: table_model.sort_order, field: table_model.sort_by_spec.name}

    browse =
      &browse_payments(
        socket.assigns.product_slug,
        %Paging{offset: &1, limit: @limit},
        sorting,
        text_search
      )

    # The total comes from the page's rows, so a page past the last one would read as "none
    # exist": show the first page instead.
    {offset, payments} =
      case browse.(offset) do
        [] when offset > 0 -> {0, browse.(0)}
        payments -> {offset, payments}
      end

    {:noreply,
     assign(socket,
       offset: offset,
       table_model: Map.put(table_model, :rows, payments),
       total_count: determine_total(payments),
       text_search: text_search
     )}
  end

  defp browse_payments(product_slug, paging, sorting, text_search) do
    Paywall.browse_payments(product_slug, paging, sorting, text_search: text_search)
    |> Enum.map(fn element ->
      element
      |> Map.put(:code, format_code(element.payment.code))
      |> Map.put(:unique_id, element.payment.id)
    end)
  end

  defp format_code(nil), do: ""
  defp format_code(code), do: Paywall.Payment.to_human_readable(code)

  def handle_event(event, params, socket) do
    {event, params, socket, &__MODULE__.patch_with/2}
    |> delegate_to([
      &TextSearch.handle_delegated/4,
      &PagedTable.handle_delegated/4
    ])
  end

  @doc false
  def patch_with(socket, changes) do
    params =
      Map.merge(
        %{
          sort_by: socket.assigns.table_model.sort_by_spec.name,
          sort_order: socket.assigns.table_model.sort_order,
          offset: socket.assigns.offset,
          text_search: socket.assigns.text_search
        },
        changes
      )

    {:noreply,
     push_patch(socket,
       to: ~p"/authoring/products/#{socket.assigns.product_slug}/payments/existing?#{params}",
       replace: true
     )}
  end

  defp determine_total([]), do: 0
  defp determine_total([first | _]), do: first.total_count
end
