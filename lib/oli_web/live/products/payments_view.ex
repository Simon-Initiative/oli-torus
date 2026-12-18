defmodule OliWeb.Products.PaymentsView do
  @moduledoc """
  A template's Manage Payments page: its payment code batches (`:index`) and the codes of one
  batch (`:batch`), with named batch creation and batch downloads.

  Admins only. The admin is checked again on every navigation and on every event that reads or
  changes data, and every query is limited to the scope `{:template, template_id}` of the
  template in the route, so a forged batch id from another template finds nothing.

  The page is a thin wrapper: queries live in `Oli.Delivery.Paywall` and
  `Oli.Delivery.Paywall.PaymentCodeBatches`, and the tables and creation modal are the shared
  `OliWeb.Components.PaymentCodes` components. Table pages load asynchronously, so the page shows
  loading and failed states, keeping the previous page visible while the next one loads.

  Each table keeps its page, sort and search text (`text_search`) in the URL. A batch's URL
  carries the list's as `batches_offset`, `batches_sort_by`, `batches_sort_order` and
  `batches_text_search`, so returning to the list restores them and moves focus back to the
  batch's link. A batch found by one of its codes opens with the list's search in its own search
  field; a batch found only by its name opens with every code. A search applies only when its
  criteria change, and its result is announced to assistive technology once it has loaded, only
  on the table that was searched. Clearing a search moves focus to its field once the cleared
  field is rendered.
  """

  use OliWeb, :live_view

  require Logger

  alias Oli.Auditing.Context
  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.Audited, as: PaywallAudited
  alias Oli.Delivery.Paywall.PaymentCodeBatches
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Section
  alias Oli.Repo.{Paging, Sorting}
  alias OliWeb.AuthorAuth
  alias OliWeb.Components.DesignTokens.Primitives.{Button, Toolbar}
  alias OliWeb.Components.PaymentCodes
  alias OliWeb.Components.PaymentCodes.{BatchTableModel, CodeTableModel}
  alias OliWeb.Icons
  alias OliWeb.Sections.Mount
  alias Phoenix.LiveView.AsyncResult

  @limit 20
  @list_defaults %{offset: 0, sort_by: :created_at, sort_order: :desc, text_search: ""}
  @code_defaults %{offset: 0, sort_by: :code, sort_order: :asc, text_search: "", status: ""}
  @return_prefix "batches_"
  @maximum_bigint 9_223_372_036_854_775_807

  on_mount {OliWeb.AuthorAuth, :ensure_admin}
  on_mount OliWeb.LiveSessionPlugs.SetCtx

  def mount(%{"product_id" => product_slug}, session, socket) do
    case Sections.get_section_by(slug: product_slug) do
      %Section{type: :blueprint} = product ->
        {:ok,
         assign(socket,
           product: product,
           scope: {:template, product.id},
           title: "#{product.title} Payment Codes",
           author_session: Map.take(session, ["author_token"]),
           limit: @limit,
           list_params: @list_defaults,
           code_params: @code_defaults,
           focus_batch_id: nil,
           batch_id: nil,
           batches: AsyncResult.loading(),
           detail: AsyncResult.loading(),
           create: nil,
           notice: nil,
           announce: nil,
           announcement: nil
         )}

      _ ->
        Mount.handle_error(socket, {:error, :not_found})
    end
  end

  def handle_params(params, _uri, socket) do
    with_admin(socket, fn socket ->
      {:noreply, apply_params(socket, socket.assigns.live_action, params)}
    end)
  end

  defp apply_params(socket, :index, params) do
    batches =
      case socket.assigns.batch_id do
        # Coming back from a batch, render the list afresh so the batch's link can take focus.
        nil -> AsyncResult.loading(socket.assigns.batches)
        _ -> AsyncResult.loading()
      end

    socket
    |> assign(
      list_params:
        table_params(params, "", PaymentCodeBatches.batch_sort_fields(), @list_defaults),
      focus_batch_id: parse_id(params["focus_batch"]),
      batch_id: nil,
      batches: batches,
      announce: pending_announcement(socket, :batches),
      title: "#{socket.assigns.product.title} Payment Codes"
    )
    |> load_batches()
  end

  defp apply_params(socket, :batch, params) do
    case parse_id(params["batch_id"]) do
      nil ->
        batch_not_found(socket)

      batch_id ->
        detail =
          case socket.assigns.batch_id do
            ^batch_id -> AsyncResult.loading(socket.assigns.detail)
            _ -> AsyncResult.loading()
          end

        socket
        |> assign(
          batch_id: batch_id,
          detail: detail,
          code_params:
            table_params(params, "", PaymentCodeBatches.code_sort_fields(), @code_defaults),
          list_params:
            table_params(
              params,
              @return_prefix,
              PaymentCodeBatches.batch_sort_fields(),
              @list_defaults
            ),
          create: nil,
          notice: nil,
          announce: pending_announcement(socket, :detail)
        )
        |> load_detail()
    end
  end

  defp table_params(params, prefix, sort_fields, defaults) do
    sort_by =
      case params[prefix <> "sort_by"] do
        sort_by when is_binary(sort_by) ->
          Enum.find(sort_fields, defaults.sort_by, &(Atom.to_string(&1) == sort_by))

        _ ->
          defaults.sort_by
      end

    sort_order =
      case params[prefix <> "sort_order"] do
        "asc" -> :asc
        "desc" -> :desc
        _ -> defaults.sort_order
      end

    offset =
      case params[prefix <> "offset"] do
        offset when is_binary(offset) ->
          case Integer.parse(offset) do
            {offset, ""} when offset >= 0 and offset <= @maximum_bigint -> offset
            _ -> defaults.offset
          end

        _ ->
          defaults.offset
      end

    table_params = %{
      offset: offset,
      sort_by: sort_by,
      sort_order: sort_order,
      text_search: search_text(params[prefix <> "text_search"])
    }

    case defaults do
      %{status: _} -> Map.put(table_params, :status, status_value(params[prefix <> "status"]))
      _ -> table_params
    end
  end

  defp search_text(value),
    do: value |> PaymentCodeBatches.search_criteria() |> Map.get(:text_search, "")

  defp status_value(value) do
    case PaymentCodeBatches.code_criteria(%{"status" => value}) do
      %{status: status} -> Atom.to_string(status)
      _ -> ""
    end
  end

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {id, ""} when id > 0 and id <= @maximum_bigint -> id
      _ -> nil
    end
  end

  defp parse_id(_id), do: nil

  # ------------------------------------------------------------------
  # Loading

  defp load_batches(socket) do
    %{scope: scope, list_params: list_params} = socket.assigns

    criteria = PaymentCodeBatches.search_criteria(list_params.text_search)

    socket
    |> assign(announcement: nil)
    |> start_async(:batches, fn ->
      PaymentCodeBatches.browse_batches(
        scope,
        criteria,
        %Paging{offset: list_params.offset, limit: @limit},
        %Sorting{field: list_params.sort_by, direction: list_params.sort_order}
      )
    end)
  end

  defp load_detail(socket) do
    %{scope: scope, batch_id: batch_id, code_params: code_params} = socket.assigns

    criteria =
      PaymentCodeBatches.code_criteria(%{
        "text_search" => code_params.text_search,
        "status" => code_params.status
      })

    socket
    |> assign(announcement: nil)
    |> start_async({:detail, batch_id}, fn ->
      PaymentCodeBatches.browse_codes(
        scope,
        batch_id,
        criteria,
        %Paging{offset: code_params.offset, limit: @limit},
        %Sorting{field: code_params.sort_by, direction: code_params.sort_order}
      )
    end)
  end

  def handle_async(:batches, {:ok, %{rows: rows, total_count: total_count}}, socket) do
    %{list_params: list_params, product: product} = socket.assigns

    {:ok, model} =
      BatchTableModel.new(rows,
        scope: socket.assigns.scope,
        ctx: socket.assigns.ctx,
        batch_path:
          &batch_path(product, &1.id, carried_code_params(&1, list_params), list_params),
        download_path: &download_path(product, &1.id, index_path(product, list_params)),
        focus_batch_id: socket.assigns.focus_batch_id,
        sort_by: list_params.sort_by,
        sort_order: list_params.sort_order
      )

    {:noreply,
     socket
     |> assign(
       batches: AsyncResult.ok(socket.assigns.batches, %{model: model, total_count: total_count})
     )
     |> announce(:batches, batches_announcement(total_count, list_params.text_search))}
  end

  def handle_async(:batches, {:exit, reason}, socket) do
    Logger.error("Could not load payment code batches: #{inspect(reason)}")
    {:noreply, assign(socket, batches: AsyncResult.failed(socket.assigns.batches, reason))}
  end

  def handle_async({:detail, batch_id}, result, %{assigns: %{batch_id: batch_id}} = socket) do
    case result do
      {:ok, {:ok, %{batch: batch, rows: rows, total_count: total_count}}} ->
        {:ok, model} =
          CodeTableModel.new(rows,
            ctx: socket.assigns.ctx,
            student_path: &PaymentCodes.student_profile_path/1,
            section_path: &PaymentCodes.section_manage_path/1,
            highlight: socket.assigns.code_params.text_search,
            sort_by: socket.assigns.code_params.sort_by,
            sort_order: socket.assigns.code_params.sort_order
          )

        detail = %{batch: batch, model: model, total_count: total_count}

        {:noreply,
         socket
         |> assign(
           detail: AsyncResult.ok(socket.assigns.detail, detail),
           title: "Batch: #{batch.name}"
         )
         |> announce(:detail, codes_announcement(total_count, socket.assigns.code_params))}

      {:ok, {:error, :not_found}} ->
        {:noreply, batch_not_found(socket)}

      {:exit, reason} ->
        Logger.error("Could not load payment code batch #{batch_id}: #{inspect(reason)}")
        {:noreply, assign(socket, detail: AsyncResult.failed(socket.assigns.detail, reason))}
    end
  end

  # The result of a batch the admin has already left.
  def handle_async({:detail, _batch_id}, _result, socket), do: {:noreply, socket}

  def handle_async({:create_batch, request_id}, result, socket) do
    case result do
      {:ok, {:ok, %{batch: batch, code_count: code_count}}} ->
        {:noreply, batch_created(socket, request_id, batch, code_count)}

      {:ok, {:error, %Ecto.Changeset{} = changeset}} ->
        if Keyword.has_key?(changeset.errors, :quantity) or
             Keyword.has_key?(changeset.errors, :name) do
          {:noreply, creation_invalid(socket, request_id, changeset)}
        else
          Logger.error("Could not create a payment code batch: #{inspect(changeset.errors)}")

          {:noreply,
           creation_failed(
             socket,
             request_id,
             "The codes could not be generated for this template. Nothing was created. Check the template's price and try again."
           )}
        end

      {:ok, {:error, :request_conflict}} ->
        {:noreply,
         creation_failed(
           socket,
           request_id,
           "This request no longer matches the batch it already created. Cancel, then create the batch again."
         )}

      {:ok, {:error, {:invalid_product}}} ->
        {:noreply,
         creation_failed(socket, request_id, "Codes can only be created for an active template.")}

      other ->
        Logger.error("Could not create a payment code batch: #{inspect(other)}")

        {:noreply,
         creation_failed(
           socket,
           request_id,
           "The codes could not be generated. Try again; a batch that was already created will not be created twice."
         )}
    end
  end

  # ------------------------------------------------------------------
  # Events

  def handle_event("open_create_batch", _params, socket) do
    with_admin(socket, fn socket ->
      if socket.assigns.product.requires_payment and socket.assigns.live_action == :index do
        {:noreply, assign(socket, create: new_create(%{}, Ecto.UUID.generate()))}
      else
        {:noreply, socket}
      end
    end)
  end

  def handle_event("validate_create_batch", params, socket) do
    params = batch_params(params)

    # Also restores the modal, with its request id, when LiveView recovers the form after a
    # reconnect.
    create =
      case socket.assigns.create do
        nil ->
          case Ecto.UUID.cast(params["request_id"]) do
            {:ok, request_id} -> new_create(params, request_id)
            :error -> nil
          end

        create ->
          %{create | form: create_form(params)}
      end

    {:noreply, assign(socket, create: create)}
  end

  def handle_event("create_batch", params, socket) do
    params = batch_params(params)

    with_admin(socket, fn socket ->
      case socket.assigns.create do
        %{pending: true} ->
          {:noreply, socket}

        nil ->
          {:noreply, socket}

        create ->
          form = create_form(params)

          if form.source.valid? do
            %{scope: scope, current_author: author} = socket.assigns
            request_id = create.request_id
            context = Context.for_actor(author, source: :ui)

            {:noreply,
             socket
             |> assign(create: %{create | form: form, pending: true, error: nil})
             |> start_async({:create_batch, request_id}, fn ->
               PaywallAudited.create_named_payment_code_batch(
                 context,
                 scope,
                 params,
                 author,
                 request_id
               )
             end)}
          else
            {:noreply, assign(socket, create: invalid_create(create, form))}
          end
      end
    end)
  end

  def handle_event("cancel_create_batch", _params, socket) do
    {:noreply, assign(socket, create: nil)}
  end

  def handle_event("retry_load", _params, socket) do
    with_admin(socket, fn socket ->
      case socket.assigns.live_action do
        :batch -> {:noreply, socket |> assign(detail: AsyncResult.loading()) |> load_detail()}
        _ -> {:noreply, socket |> assign(batches: AsyncResult.loading()) |> load_batches()}
      end
    end)
  end

  def handle_event("dismiss_notice", _params, socket) do
    {:noreply, assign(socket, notice: nil)}
  end

  # Sorting by the current column reverses it; another column starts ascending. Both go back to
  # the first page.
  def handle_event("paged_table_sort", %{"sort_by" => sort_by}, socket) when is_binary(sort_by) do
    current = current_table_params(socket)

    sort_order =
      case {Atom.to_string(current.sort_by) == sort_by, current.sort_order} do
        {true, :asc} -> "desc"
        {true, _} -> "asc"
        {false, _} -> "asc"
      end

    patch_with(socket, %{"sort_by" => sort_by, "sort_order" => sort_order, "offset" => "0"})
  end

  def handle_event("paged_table_page_change", %{"offset" => offset}, socket),
    do: patch_with(socket, %{"offset" => to_string(offset)})

  # A search applies only when its criteria change: LiveView replays a form's value after a
  # reconnect, and Enter or Clear on an unchanged field must keep the page.
  def handle_event("search", params, socket), do: search(socket, params["text_search"])

  # The cleared field is focused only after its empty value is rendered: LiveView keeps the value
  # of a focused field, so focusing it before the reply would keep the cleared text on screen.
  def handle_event("clear_search", _params, socket) do
    {:noreply, socket} = search(socket, "")

    {:noreply,
     push_event(socket, "js-exec", %{to: "##{search_input_id(socket)}", attr: "data-focus"})}
  end

  # LiveView replays a form's value after a reconnect: an unchanged status must keep the page.
  def handle_event("filter_status", params, socket) do
    with_admin(socket, fn socket ->
      status = status_value(params["status"])

      case socket.assigns do
        %{live_action: :batch, code_params: %{status: ^status}} ->
          {:noreply, socket}

        %{live_action: :batch} ->
          socket
          |> assign(announce: :detail)
          |> patch_with(%{"status" => status, "offset" => "0"})

        _ ->
          {:noreply, socket}
      end
    end)
  end

  # The clear control is disabled once nothing is filtered, so focus moves to the status filter.
  def handle_event("clear_filters", _params, socket) do
    with_admin(socket, fn socket ->
      case socket.assigns do
        %{live_action: :batch, code_params: %{status: status}} when status != "" ->
          {:noreply, socket} =
            socket
            |> assign(announce: :detail)
            |> patch_with(%{"status" => "", "offset" => "0"})

          {:noreply,
           push_event(socket, "js-exec", %{to: "#payment-codes-status-select", attr: "data-focus"})}

        _ ->
          {:noreply, socket}
      end
    end)
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp search(socket, text) do
    text = search_text(text)

    case current_table_params(socket) do
      %{text_search: ^text} ->
        {:noreply, socket}

      _ ->
        socket
        |> assign(announce: shown_table(socket))
        |> patch_with(%{"text_search" => text, "offset" => "0"})
    end
  end

  defp shown_table(%{assigns: %{live_action: :batch}}), do: :detail
  defp shown_table(_socket), do: :batches

  defp search_input_id(%{assigns: %{live_action: :batch}}), do: "payment-codes-search-input"
  defp search_input_id(_socket), do: "payment-batches-search-input"

  # A search's announcement waits for its own table's result, and is dropped when the admin
  # navigates to the other table first.
  defp pending_announcement(%{assigns: %{announce: table}}, table), do: table
  defp pending_announcement(_socket, _table), do: nil

  defp announce(%{assigns: %{announce: table}} = socket, table, message),
    do: assign(socket, announce: nil, announcement: message)

  defp announce(socket, _table, _message), do: socket

  defp batches_announcement(1, ""), do: "Showing 1 batch."

  defp batches_announcement(count, ""),
    do: "Showing all #{PaymentCodes.format_count(count)} batches."

  defp batches_announcement(0, text), do: "No batches match “#{text}”."
  defp batches_announcement(1, text), do: "1 batch matches “#{text}”."

  defp batches_announcement(count, text),
    do: "#{PaymentCodes.format_count(count)} batches match “#{text}”."

  defp codes_announcement(0, %{status: status}) when status != "",
    do: "No codes match the current search or filters."

  defp codes_announcement(1, %{status: status}) when status != "",
    do: "1 code matches the current search or filters."

  defp codes_announcement(count, %{status: status}) when status != "",
    do: "#{PaymentCodes.format_count(count)} codes match the current search or filters."

  defp codes_announcement(count, %{text_search: text}), do: codes_announcement(count, text)

  defp codes_announcement(1, ""), do: "Showing 1 code."
  defp codes_announcement(count, ""), do: "Showing all #{PaymentCodes.format_count(count)} codes."
  defp codes_announcement(0, text), do: "No codes in this batch match “#{text}”."
  defp codes_announcement(1, text), do: "1 code matches “#{text}”."

  defp codes_announcement(count, text),
    do: "#{PaymentCodes.format_count(count)} codes match “#{text}”."

  defp carried_code_params(%{matching_codes: count}, %{text_search: text}) when count > 0,
    do: %{@code_defaults | text_search: text}

  defp carried_code_params(_batch, _list_params), do: @code_defaults

  defp current_table_params(%{assigns: %{live_action: :batch, code_params: params}}), do: params
  defp current_table_params(%{assigns: %{list_params: params}}), do: params

  defp patch_with(socket, changes) do
    %{product: product, list_params: list_params} = socket.assigns

    path =
      case socket.assigns.live_action do
        :batch ->
          code_params =
            merge_table_params(
              socket.assigns.code_params,
              changes,
              PaymentCodeBatches.code_sort_fields(),
              @code_defaults
            )

          batch_path(product, socket.assigns.batch_id, code_params, list_params)

        _ ->
          list_params =
            merge_table_params(
              list_params,
              changes,
              PaymentCodeBatches.batch_sort_fields(),
              @list_defaults
            )

          index_path(product, list_params)
      end

    {:noreply, push_patch(socket, to: path, replace: true)}
  end

  # Applies the string `changes` of a table event to `params`, validated as URL params are.
  defp merge_table_params(params, changes, sort_fields, defaults) do
    params
    |> table_query("")
    |> Map.new(fn {key, value} -> {key, to_string(value)} end)
    |> Map.merge(changes)
    |> table_params("", sort_fields, defaults)
  end

  defp batch_params(%{"batch" => %{} = params}), do: params
  defp batch_params(_params), do: %{}

  defp with_admin(socket, fun) do
    case AuthorAuth.reauthorize(socket, socket.assigns.author_session, :ensure_admin) do
      {:cont, socket} -> fun.(socket)
      {:halt, socket} -> {:noreply, socket}
    end
  end

  # ------------------------------------------------------------------
  # Creation

  defp new_create(params, request_id) do
    %{
      form: create_form(params),
      request_id: request_id,
      show_errors: false,
      pending: false,
      error: nil,
      focus_field: "quantity",
      focus_nonce: System.unique_integer([:positive]),
      instance: System.unique_integer([:positive])
    }
  end

  defp create_form(params) do
    params
    |> Map.take(["quantity", "name"])
    |> Paywall.change_named_code_batch()
    |> to_form(as: :batch)
  end

  defp invalid_create(create, form) do
    focus_field =
      Enum.find_value([quantity: "quantity", name: "name"], fn {field, id} ->
        if Keyword.has_key?(form.source.errors, field), do: id
      end)

    %{
      create
      | form: form,
        show_errors: true,
        pending: false,
        focus_field: focus_field,
        focus_nonce: System.unique_integer([:positive])
    }
  end

  defp creation_invalid(socket, request_id, changeset) do
    case socket.assigns.create do
      %{request_id: ^request_id} = create ->
        form = to_form(changeset, as: :batch)
        assign(socket, create: invalid_create(create, form))

      _ ->
        socket
    end
  end

  defp creation_failed(socket, request_id, message) do
    case socket.assigns.create do
      %{request_id: ^request_id} = create ->
        assign(socket, create: %{create | pending: false, error: message})

      # The admin closed the modal while the codes were being generated.
      _ ->
        assign(socket, notice: {:error, message})
    end
  end

  defp batch_created(socket, request_id, batch, code_count) do
    create =
      case socket.assigns.create do
        %{request_id: ^request_id} -> nil
        create -> create
      end

    notice =
      {:info, "Created batch “#{batch.name}” with #{PaymentCodes.codes_label(code_count)}."}

    socket = assign(socket, create: create, notice: notice)

    case socket.assigns.live_action do
      :index ->
        if socket.assigns.list_params == @list_defaults do
          socket |> assign(focus_batch_id: nil) |> load_batches()
        else
          push_patch(socket, to: index_path(socket.assigns.product, @list_defaults))
        end

      _ ->
        socket
    end
  end

  defp batch_not_found(socket) do
    socket
    |> assign(notice: {:error, "That batch was not found for this template."})
    |> push_patch(to: index_path(socket.assigns.product, socket.assigns.list_params))
  end

  # ------------------------------------------------------------------
  # Paths

  defp index_path(product, list_params, extra \\ %{}) do
    query = Map.merge(table_query(list_params, ""), extra)
    ~p"/authoring/products/#{product.slug}/payments?#{query}"
  end

  defp batch_path(product, batch_id, code_params, list_params) do
    query = Map.merge(table_query(code_params, ""), table_query(list_params, @return_prefix))
    ~p"/authoring/products/#{product.slug}/payments/batches/#{batch_id}?#{query}"
  end

  defp return_path(product, list_params, batch_id),
    do: index_path(product, list_params, %{"focus_batch" => batch_id})

  # `return` is where a failed download sends the admin back to; the search and status of
  # `code_params` limit the download to the matching codes.
  defp download_path(product, batch_id, return, code_params \\ %{}) do
    query =
      code_params
      |> Map.take([:text_search, :status])
      |> Enum.reject(fn {_key, value} -> value == "" end)
      |> Map.new()
      |> Map.put(:return, return)

    ~p"/authoring/products/#{product.slug}/payments/batches/#{batch_id}/download?#{query}"
  end

  defp table_query(params, prefix) do
    query = %{
      (prefix <> "offset") => params.offset,
      (prefix <> "sort_by") => params.sort_by,
      (prefix <> "sort_order") => params.sort_order
    }

    query =
      case params.text_search do
        "" -> query
        text -> Map.put(query, prefix <> "text_search", text)
      end

    case Map.get(params, :status, "") do
      "" -> query
      status -> Map.put(query, prefix <> "status", status)
    end
  end

  # ------------------------------------------------------------------
  # Rendering

  def render(assigns) do
    ~H"""
    <div class="flex flex-col gap-6 px-4 py-6 md:px-8">
      <div class="absolute inset-0 -z-10 bg-Background-bg-primary"></div>
      <%= if @live_action == :batch do %>
        {render_batch(assigns)}
      <% else %>
        {render_index(assigns)}
      <% end %>
    </div>
    """
  end

  defp render_index(assigns) do
    ~H"""
    <header class="flex flex-col gap-2.5">
      <nav aria-label="Breadcrumb">
        <ol class="flex min-h-[40px] flex-wrap items-center text-sm">
          <li>
            <.link
              navigate={~p"/authoring/products/#{@product.slug}"}
              class="text-Text-text-button hover:underline"
            >
              Template Overview
            </.link>
          </li>
          <li aria-hidden="true" class="flex w-10 justify-center">
            <Icons.chevron_right
              width="16"
              height="16"
              class="-rotate-90 fill-Icon-icon-default"
            />
          </li>
          <li aria-current="page" class="text-Text-text-high">Manage Template Payments</li>
        </ol>
      </nav>
      <h1 class="text-2xl font-bold text-Text-text-high">{@product.title} Payment Codes</h1>
      <p class="leading-8 text-Text-text-high">
        Create and manage payment code batches for this template.
      </p>
    </header>

    <.notice notice={@notice} />

    <p
      :if={!@product.requires_payment}
      id="payment-codes-requires-payment"
      class="px-4 py-3 border border-Border-border-default bg-Background-bg-secondary text-Text-text-medium"
    >
      <i class="fas fa-info-circle mr-2" aria-hidden="true"></i>
      New batches cannot be created because this template does not require payment. To create codes, enable "Requires Payment" in the template settings.
    </p>

    <div class="flex flex-col gap-4">
      <div class="flex flex-wrap items-center justify-between gap-3">
        <Toolbar.toolbar id="payment-batches-toolbar" class="w-full sm:w-auto">
          <PaymentCodes.search_form
            id="payment-batches-search"
            value={@list_params.text_search}
            label="Search code or batch"
            change="search"
            clear="clear_search"
          />
        </Toolbar.toolbar>
        <Button.button
          id="create-batch-button"
          variant={:primary}
          size={:sm}
          class="!pl-4 !pr-6"
          disabled={!@product.requires_payment}
          phx-click={JS.push_focus() |> JS.push("open_create_batch")}
        >
          <:icon_left>
            <Icons.plus class="h-4 w-4" path_class="stroke-current" />
          </:icon_left>
          Create New Batch
        </Button.button>
      </div>

      <PaymentCodes.batch_table
        batches={@batches}
        offset={@list_params.offset}
        limit={@limit}
        retry="retry_load"
        search={@list_params.text_search}
        clear="clear_search"
        announcement={@announcement}
      />
    </div>

    <section
      id="existing-payments"
      aria-labelledby="existing-payments-heading"
      class="flex flex-col gap-2 pt-4 border-t border-Border-border-default"
    >
      <h2 id="existing-payments-heading" class="text-lg font-semibold text-Text-text-high">
        Existing Payments
      </h2>
      <p class="text-Text-text-high">
        Audit the payment records of this template, including direct, bypass and invalidated payments.
      </p>
      <div>
        <.link
          navigate={~p"/authoring/products/#{@product.slug}/payments/existing"}
          class="text-Text-text-link underline hover:no-underline"
        >
          View Existing Payments
        </.link>
      </div>
    </section>

    <PaymentCodes.create_batch_modal
      :if={@create}
      instance={@create.instance}
      form={@create.form}
      request_id={@create.request_id}
      show_errors={@create.show_errors}
      pending={@create.pending}
      error={@create.error}
      focus_field={@create.focus_field}
      focus_nonce={@create.focus_nonce}
      validate="validate_create_batch"
      submit="create_batch"
      cancel="cancel_create_batch"
    />
    <%!-- While the modal is closed, a form with its id lets LiveView recover an open modal's
    values, including its request id, after a reconnect (it only recovers forms that the new
    render contains). Its own recovery sends no request id, which the server ignores. --%>
    <form
      :if={!@create}
      id="create-batch-modal-form"
      phx-change="validate_create_batch"
      class="hidden"
      aria-hidden="true"
    >
    </form>
    """
  end

  defp render_batch(assigns) do
    assigns =
      assign(assigns,
        batch:
          case assigns.detail do
            %AsyncResult{ok?: true, result: %{batch: batch}} -> batch
            _ -> nil
          end
      )

    ~H"""
    <div class="py-4">
      <.link
        id="return-to-batches"
        patch={return_path(@product, @list_params, @batch_id)}
        class="flex w-fit items-center gap-2 text-lg font-semibold leading-6 text-Text-text-button hover:underline"
      >
        <Icons.back_arrow class="w-5 h-3.5 stroke-current" /> Return to all batches
      </.link>
    </div>

    <.notice notice={@notice} />

    <header class="flex min-w-0 flex-col gap-2">
      <h1
        id="batch-heading"
        tabindex="-1"
        phx-mounted={JS.focus()}
        class="min-w-0 text-2xl font-semibold text-Text-text-high [overflow-wrap:anywhere] focus:outline-none"
      >
        {if @batch, do: "Batch: #{@batch.name}", else: "Payment Code Batch"}
      </h1>
    </header>

    <div class="flex flex-col gap-4">
      <div class="flex flex-wrap items-center justify-between gap-3">
        <Toolbar.toolbar
          id="payment-codes-toolbar"
          class="w-full flex-wrap items-center gap-4 sm:w-auto"
        >
          <PaymentCodes.search_form
            id="payment-codes-search"
            value={@code_params.text_search}
            label="Search code"
            change="search"
            clear="clear_search"
          />
          <div class="flex flex-wrap items-center gap-2">
            <PaymentCodes.status_filter
              id="payment-codes-status"
              value={@code_params.status}
              change="filter_status"
            />
            <PaymentCodes.clear_filters_button
              id="payment-codes-clear-filters"
              active={@code_params.status != ""}
              clear="clear_filters"
            />
          </div>
        </Toolbar.toolbar>
        <PaymentCodes.download_button
          :if={@batch}
          id="download-batch"
          label="Download Payment Codes"
          href={
            download_path(
              @product,
              @batch.id,
              batch_path(@product, @batch.id, @code_params, @list_params),
              @code_params
            )
          }
          batch_name={@batch.name}
        />
      </div>

      <PaymentCodes.code_table
        codes={@detail}
        offset={@code_params.offset}
        limit={@limit}
        retry="retry_load"
        search={@code_params.text_search}
        clear="clear_search"
        filtered={@code_params.status != ""}
        clear_filters="clear_filters"
        announcement={@announcement}
      />
    </div>
    """
  end

  attr :notice, :any, required: true

  defp notice(assigns) do
    ~H"""
    <div
      id="payment-codes-notice"
      role="status"
      aria-live="polite"
      class={is_nil(@notice) && "-mt-6"}
    >
      <%= case @notice do %>
        <% {kind, message} -> %>
          <div class={[
            "flex items-start justify-between gap-3 px-4 py-3 border",
            if(kind == :error,
              do: "border-Border-border-danger text-Text-text-danger",
              else: "border-Border-border-default bg-Background-bg-secondary text-Text-text-high"
            )
          ]}>
            <p class="min-w-0 [overflow-wrap:anywhere]">
              <i
                class={[
                  "fa-solid mr-2",
                  if(kind == :error, do: "fa-circle-exclamation", else: "fa-circle-check")
                ]}
                aria-hidden="true"
              ></i>{message}
            </p>
            <button
              type="button"
              phx-click="dismiss_notice"
              class="-my-2.5 -mr-2 inline-flex h-11 w-11 shrink-0 items-center justify-center rounded text-Text-text-medium hover:text-Text-text-high"
              aria-label="Dismiss message"
            >
              <i class="fa-solid fa-xmark" aria-hidden="true"></i>
            </button>
          </div>
        <% _ -> %>
      <% end %>
    </div>
    """
  end
end
