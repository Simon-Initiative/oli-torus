defmodule OliWeb.Admin.AuditLogLive do
  @moduledoc """
  The Audit Log page for system admins.

  The URL is the page's state (`OliWeb.Admin.AuditLog.Params`): every filter, sort, or page
  change patches the URL, and `handle_params/3` loads from it, so a reload, the back button,
  or a copied link shows the same page.

  Nothing is queried in `mount/3`. `handle_params/3` starts two tasks with `start_async/3`: the
  rows, kept in an `AsyncResult` so the previous rows stay on screen while the next ones load,
  and the capped count, so a slow count never delays the rows. When the rows arrive, a third
  task counts the events of their operations, so a row that is part of a bulk change (a bulk
  apply, a remix) can say so without delaying the rows. A newer task with the same name
  replaces an older one, so quick filter changes never show stale results. All queries live in
  `Oli.Auditing.Browse`.

  A text search first resolves the accounts, projects, and sections it names, in a task of its
  own, and then starts the rows and the count with them. The result is kept for that search, so
  paging, sorting, and the other filters start the rows and the count at once, and every page
  of the same search uses the same names.
  """

  use OliWeb, :live_view

  alias Oli.Auditing
  alias Oli.Auditing.{BrowseOptions, EventCatalog}
  alias Oli.Auditing.Browse.{Display, Identities, TextQuery}
  alias Oli.Repo.Paging
  alias OliWeb.Admin.AuditLog.{DetailModal, FilterChips, Params, TableModel}
  alias OliWeb.Common.{Breadcrumb, SearchInput, StripedPagedTable}
  alias OliWeb.Icons
  alias Phoenix.LiveView.{AsyncResult, JS}

  import OliWeb.Components.RemovableChip
  import OliWeb.DelegatedEvents

  @count_cap 10_000

  @actor_type_options [
    %{value: "", label: "All actors"},
    %{value: "user", label: "Users"},
    %{value: "author", label: "Authors"},
    %{value: "system", label: "System"}
  ]

  on_mount {OliWeb.AuthorAuth, :ensure_system_admin}
  on_mount OliWeb.LiveSessionPlugs.SetCtx

  @doc "Returns the breadcrumbs of the page after `previous`."
  def breadcrumb(previous) do
    previous ++ [Breadcrumb.new(%{full_title: "Audit Log", link: ~p"/admin/audit_log"})]
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       title: "Audit Log",
       breadcrumbs: breadcrumb(OliWeb.Admin.AdminView.breadcrumb()),
       # Alphabetical by label, so a family is easy to find among 25.
       families:
         EventCatalog.families()
         |> Enum.map(&{&1, EventCatalog.family_label(&1)})
         |> Enum.sort_by(&String.downcase(elem(&1, 1))),
       actor_type_options: @actor_type_options,
       options: %BrowseOptions{},
       paging: %Paging{offset: 0, limit: 20},
       chips: [],
       filter_records: nil,
       search: nil,
       count: nil,
       details_id: nil,
       page: AsyncResult.loading()
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {options, paging} = Params.parse(params)
    filter_records = filter_records(socket.assigns.filter_records, options)

    {:noreply,
     socket
     |> assign(
       options: options,
       paging: paging,
       details_id: nil,
       filter_records: filter_records,
       chips: FilterChips.chips(options, filter_records.records),
       count: nil
     )
     |> drop_failed_page()
     |> update(:page, &AsyncResult.loading/1)
     |> load(search_tokens(options))}
  end

  defp search_tokens(%BrowseOptions{text_search: nil}), do: []
  defp search_tokens(%BrowseOptions{text_search: text}), do: TextQuery.tokens(text)

  # The names a search matches are resolved once per search (`search`), then reused. Rows and
  # counts still loading for earlier parameters finish and are dropped (`current?/2`); killing
  # them mid-query would also drop their database connections.
  defp load(socket, []), do: start_loads(socket, nil)

  defp load(socket, tokens) do
    case socket.assigns.search do
      %{tokens: ^tokens, identities: :pending} ->
        socket

      %{tokens: ^tokens, identities: identities} ->
        start_loads(socket, identities)

      _ ->
        text = socket.assigns.options.text_search

        socket
        |> assign(search: %{tokens: tokens, identities: :pending})
        |> start_async(:search, fn -> {tokens, Auditing.search_identities(text)} end)
    end
  end

  # Each result carries the parameters it was loaded for, so a result that arrives after the
  # parameters changed is dropped.
  defp start_loads(socket, identities) do
    %{options: options, paging: paging} = socket.assigns
    loaded_for = {options, paging}

    socket
    |> start_async(:page, fn -> load_page(options, paging, identities, loaded_for) end)
    |> start_async(:count, fn ->
      {loaded_for, Auditing.count_events(options, @count_cap, identities)}
    end)
  end

  defp current?(socket, loaded_for),
    do: loaded_for == {socket.assigns.options, socket.assigns.paging}

  # A failed result keeps the rows from before the failure; a new load must not show them.
  defp drop_failed_page(%{assigns: %{page: %AsyncResult{failed: nil}}} = socket), do: socket
  defp drop_failed_page(socket), do: assign(socket, page: AsyncResult.loading())

  # The chip labels name the records of these four filters. Paging, sorting, and searching
  # keep them, so their names are looked up again only when one of these filters changes; the
  # previous names are replaced, not kept.
  defp filter_records(previous, options) do
    key = {options.actor, options.affected, options.project_id, options.section_id}

    case previous do
      %{key: ^key} -> previous
      _ -> %{key: key, records: Display.filter_records(options)}
    end
  end

  # The task returns only the rows and their records. The table model is built in this
  # process, in `handle_async/3`: a task's result is copied into the LiveView, and a model
  # built there would bring a second copy of the same rows.
  defp load_page(options, paging, identities, loaded_for) do
    events = Auditing.browse_events(options, paging, identities)
    %{events: events, display: Display.load(events), loaded_for: loaded_for}
  end

  @impl true
  def handle_async(:search, {:ok, {tokens, identities}}, socket) do
    socket = assign(socket, search: %{tokens: tokens, identities: identities})

    case search_tokens(socket.assigns.options) do
      ^tokens -> {:noreply, start_loads(socket, identities)}
      _ -> {:noreply, socket}
    end
  end

  def handle_async(:search, {:exit, reason}, socket) do
    case socket.assigns.search do
      %{tokens: tokens, identities: :pending} ->
        socket = assign(socket, search: nil)

        case search_tokens(socket.assigns.options) do
          ^tokens ->
            {:noreply,
             socket
             |> update(:page, &AsyncResult.failed(&1, {:exit, reason}))
             |> assign(count: :unavailable)}

          _ ->
            {:noreply, socket}
        end

      _ ->
        {:noreply, socket}
    end
  end

  # The operations of the page are counted only once its rows are on screen.
  def handle_async(:page, {:ok, %{loaded_for: loaded_for} = page}, socket) do
    case current?(socket, loaded_for) do
      true -> {:noreply, show_page(socket, page)}
      false -> {:noreply, socket}
    end
  end

  def handle_async(:page, {:exit, reason}, socket),
    do: {:noreply, update(socket, :page, &AsyncResult.failed(&1, {:exit, reason}))}

  # Sizes belong to operations, not to a page, so a late result is still true for the rows
  # it finds; without it, rows simply do not show their operation.
  def handle_async(:operations, {:ok, sizes}, socket) do
    case socket.assigns.page do
      %AsyncResult{ok?: true, result: page} = result ->
        page = %{page | table_model: TableModel.with_operation_sizes(page.table_model, sizes)}
        {:noreply, assign(socket, page: %{result | result: page})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_async(:operations, {:exit, _reason}, socket), do: {:noreply, socket}

  def handle_async(:count, {:ok, {loaded_for, count}}, socket) do
    case current?(socket, loaded_for) do
      true -> {:noreply, assign(socket, count: count)}
      false -> {:noreply, socket}
    end
  end

  def handle_async(:count, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, count: :unavailable)}

  defp show_page(socket, page) do
    options = socket.assigns.options

    {:ok, table_model} =
      TableModel.new(page.events, page.display, options.direction, options.text_search)

    page = page |> Map.delete(:loaded_for) |> Map.put(:table_model, table_model)
    operation_ids = for %{operation_id: id} when is_binary(id) <- page.events, do: id

    socket
    |> update(:page, &AsyncResult.ok(&1, page))
    |> start_async(:operations, fn -> Auditing.operation_sizes(operation_ids) end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <div class="flex flex-col gap-4 px-4">
        <h1 class="text-2xl font-bold text-Text-text-high leading-loose">Audit Log</h1>

        <%!-- The search has its own row, wide enough for its placeholder; the filters wrap below
             it, one per line on narrow screens. --%>
        <.form for={%{}} phx-change="search" class="w-full max-w-xl">
          <SearchInput.render
            id="text-search"
            name="q"
            class="!w-full"
            text={@options.text_search || ""}
            placeholder="Search by name, email, course, or project"
            aria_label="Search audit log"
          />
        </.form>

        <p
          :if={notice = capped_search_notice(@search, @options)}
          id="search-capped-notice"
          role="status"
          class="text-sm text-Text-text-high"
        >
          {notice}
        </p>

        <div class="flex flex-wrap items-center gap-x-4 gap-y-2">
          <.family_filter families={@families} applied={@options.families} />

          <.form for={%{}} phx-change="select_event" class="w-full sm:w-auto">
            <select
              name="event"
              id="select_event"
              aria-label="Event"
              class="custom-select h-9 w-full sm:max-w-xs border-Border-border-default pl-3 !pr-8 text-sm text-Text-text-high"
            >
              <option value="">All events</option>
              <optgroup
                :for={{family, label} <- event_groups(@families, @options.families)}
                label={label}
              >
                <option
                  :for={event <- events_by_label(family)}
                  value={event}
                  selected={@options.event_type == event}
                >
                  {EventCatalog.label(event)}
                </option>
              </optgroup>
            </select>
          </.form>

          <.form
            for={%{}}
            id="actor-type-form"
            phx-change="select_actor_type"
            class="w-full sm:w-auto"
          >
            <select
              name="actor_type"
              id="select_actor_type"
              aria-label="Actor type"
              class="custom-select h-9 w-full border-Border-border-default pl-3 !pr-8 text-sm text-Text-text-high"
            >
              <option
                :for={option <- @actor_type_options}
                value={option.value}
                selected={actor_type_value(@options.actor_type) == option.value}
              >
                {option.label}
              </option>
            </select>
          </.form>

          <.form
            for={%{}}
            phx-change="change_dates"
            class="flex w-full items-center gap-2 sm:w-auto"
          >
            <label for="date_from" class="text-sm text-Text-text-low-alpha">From</label>
            <input
              id="date_from"
              type="date"
              name="from"
              value={@options.date_from && Date.to_iso8601(@options.date_from)}
              max={@options.date_to && Date.to_iso8601(@options.date_to)}
              aria-describedby={reversed_dates?(@options) && "date-range-notice"}
              aria-invalid={reversed_dates?(@options) && "true"}
              class="h-9 min-w-0 flex-1 rounded border border-Border-border-default px-3 text-sm text-Text-text-high sm:flex-none dark:bg-transparent"
            />
            <label for="date_to" class="text-sm text-Text-text-low-alpha">To</label>
            <input
              id="date_to"
              type="date"
              name="to"
              value={@options.date_to && Date.to_iso8601(@options.date_to)}
              min={@options.date_from && Date.to_iso8601(@options.date_from)}
              aria-describedby={reversed_dates?(@options) && "date-range-notice"}
              aria-invalid={reversed_dates?(@options) && "true"}
              class="h-9 min-w-0 flex-1 rounded border border-Border-border-default px-3 text-sm text-Text-text-high sm:flex-none dark:bg-transparent"
            />
          </.form>
        </div>

        <p
          :if={reversed_dates?(@options)}
          id="date-range-notice"
          role="status"
          class="text-sm text-Text-text-high"
        >
          From is after To, so no event can match.
        </p>

        <div
          :if={@chips != []}
          id="applied-filters"
          class="flex flex-wrap items-center gap-x-1 gap-y-2"
        >
          <.removable_chip
            :for={chip <- @chips}
            label={chip.label}
            remove_label={chip.remove_label}
            on_remove="remove_filter"
            values={%{filter: chip.filter, item: chip.value}}
          />
          <button
            class="ml-3 flex items-center gap-x-1 text-sm font-normal leading-none text-Text-text-high hover:text-Text-text-button"
            phx-click="clear_all_filters"
          >
            <Icons.trash /> Clear All Filters
          </button>
        </div>

        <p id="result-count" class="text-sm text-Text-text-low-alpha" aria-live="polite">
          {count_text(@count, @paging, @page)}
        </p>
      </div>

      <div class="audit-log-table mt-2">
        <%= case table_state(@page) do %>
          <% :failed -> %>
            <p class="px-4 py-5 text-Text-text-danger">Could not load audit events.</p>
          <% :loading -> %>
            <p class="px-4 py-5 text-Text-text-low-alpha">Loading audit events...</p>
          <% {state, page} -> %>
            <div
              aria-busy={to_string(state == :reloading)}
              class={[state == :reloading && "opacity-50 transition-opacity"]}
            >
              <StripedPagedTable.render
                table_model={page.table_model}
                sort_button={true}
                show_paging_label={false}
                total_count={total_count(@count, @paging, page)}
                offset={@paging.offset}
                limit={@paging.limit}
                render_top_info={false}
                additional_table_class="instructor_dashboard_table"
                show_limit_change={true}
                sticky_header_offset={64}
                no_records_message="No audit events match these filters."
              />
            </div>
        <% end %>
      </div>

      <DetailModal.detail_modal
        :if={@details_id}
        event={details_event(@page, @details_id)}
        display={details_display(@page)}
        operation_sizes={details_operation_sizes(@page)}
      />
    </div>
    """
  end

  attr :families, :list, required: true
  attr :applied, :list, required: true

  # A native disclosure with one checkbox per family. Apply submits the checked families;
  # Cancel, a click outside, Escape, and the summary discard unapplied changes by resetting
  # the form, whose defaults are the applied families.
  defp family_filter(assigns) do
    ~H"""
    <details
      id="family-filter"
      class="group relative w-full sm:w-auto"
      phx-click-away={close_family_filter()}
      phx-window-keydown={close_family_filter()}
      phx-key="Escape"
    >
      <summary
        phx-click={JS.dispatch("click", to: "#family-filter-discard")}
        class="flex h-9 cursor-pointer list-none items-center justify-between gap-2 rounded border border-Border-border-default px-3 text-sm text-Text-text-high [&::-webkit-details-marker]:hidden"
      >
        {family_summary(@families, @applied)}
        <Icons.chevron_down
          width="16"
          height="16"
          class="fill-current transition-transform group-open:rotate-180"
        />
      </summary>
      <%!-- Above the table's sticky header (z-40), below the sidebar (45) and page header (50). --%>
      <form
        phx-submit={JS.push("apply_families") |> JS.remove_attribute("open", to: "#family-filter")}
        class="absolute z-[41] mt-1 flex w-64 flex-col gap-2 rounded border border-Border-border-default bg-Background-bg-primary p-3 shadow-lg"
      >
        <fieldset class="flex max-h-72 flex-col gap-1 overflow-y-auto">
          <legend class="sr-only">Event families</legend>
          <label
            :for={{family, label} <- @families}
            class="flex items-center gap-2 text-sm text-Text-text-high"
          >
            <input type="checkbox" name="families[]" value={family} checked={family in @applied} />
            {label}
          </label>
        </fieldset>
        <div class="flex justify-end gap-2">
          <%!-- Resets the form without closing it, for the summary's own toggle. --%>
          <button id="family-filter-discard" type="reset" class="hidden" tabindex="-1"></button>
          <button
            type="reset"
            phx-click={JS.remove_attribute("open", to: "#family-filter")}
            class="rounded border border-Border-border-default px-3 py-1 text-sm text-Text-text-high"
          >
            Cancel
          </button>
          <button
            type="submit"
            class="rounded bg-Fill-Buttons-fill-primary px-3 py-1 text-sm text-Text-text-white"
          >
            Apply
          </button>
        </div>
      </form>
    </details>
    """
  end

  # Only closes the panel. It runs on every click and Escape on the page, so it must not
  # dispatch a click: one landing outside an open modal would close that modal. Unapplied
  # checks are discarded when the panel opens, by the summary's click.
  defp close_family_filter, do: JS.remove_attribute("open", to: "#family-filter")

  # The applied families; past two, their number, so the summary keeps one line.
  defp family_summary(_families, []), do: "Family"

  defp family_summary(_families, applied) when length(applied) > 2,
    do: "Family: #{length(applied)} selected"

  defp family_summary(families, applied) do
    labels = for {family, label} <- families, family in applied, do: label
    "Family: " <> Enum.join(labels, ", ")
  end

  defp events_by_label(family),
    do:
      family
      |> EventCatalog.family_events()
      |> Enum.sort_by(&String.downcase(EventCatalog.label(&1)))

  # With families selected, the event list shows only their events.
  defp event_groups(families, []), do: families
  defp event_groups(families, selected), do: Enum.filter(families, &(elem(&1, 0) in selected))

  defp actor_type_value(nil), do: ""
  defp actor_type_value(actor_type), do: Atom.to_string(actor_type)

  # A failed load replaces old rows, which would otherwise read as results for the new
  # filters; while a new load runs, the old rows stay, marked busy.
  defp table_state(%AsyncResult{failed: failed}) when not is_nil(failed), do: :failed

  defp table_state(%AsyncResult{ok?: true, result: %{} = page, loading: nil}), do: {:loaded, page}
  defp table_state(%AsyncResult{ok?: true, result: %{} = page}), do: {:reloading, page}

  defp table_state(_page), do: :loading

  defp total_count({:exact, n}, _paging, _page), do: n
  defp total_count({:at_least, cap}, _paging, _page), do: cap

  # Without a count, a full page offers the next one, so paging never waits on the count,
  # up to the last offset a URL may ask for.
  defp total_count(_count, paging, page) do
    shown = length(page.events)

    case shown == paging.limit do
      true -> min(paging.offset + shown + 1, Params.max_offset() + paging.limit)
      false -> paging.offset + shown
    end
  end

  defp count_text(count, paging, page) do
    case {count, table_state(page)} do
      {_, state} when state in [:failed, :loading] -> ""
      {_, {:reloading, _}} -> ""
      {nil, _} -> ""
      {{:exact, 0}, _} -> "No events"
      {count, {:loaded, %{events: events}}} -> shown_text(count, paging, length(events))
    end
  end

  defp shown_text(_count, _paging, 0), do: "No events on this page"

  defp shown_text(:unavailable, paging, shown),
    do: "Showing #{range(paging, shown)}; total unavailable"

  defp shown_text(count, paging, shown),
    do: "Showing #{range(paging, shown)} of #{total_text(count)} events"

  defp range(paging, shown),
    do: "#{format(paging.offset + 1)}–#{format(paging.offset + shown)}"

  defp total_text({:exact, n}), do: format(n)
  defp total_text({:at_least, cap}), do: "#{format(cap)}+"

  defp format(n), do: n |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+$)/, ",")

  @impl true
  def handle_event("search", %{"q" => text}, socket) do
    patch_params(socket, %{"q" => text}, replace: true)
  end

  # Unchecking every box sends no `families` key.
  def handle_event("apply_families", params, socket) do
    selected = List.wrap(params["families"])
    families = Enum.filter(EventCatalog.families(), &(Atom.to_string(&1) in selected))

    patch(socket, with_families(socket.assigns.options, families))
  end

  def handle_event("select_event", %{"event" => event}, socket) do
    patch_params(socket, %{"event" => event})
  end

  def handle_event("select_actor_type", %{"actor_type" => actor_type}, socket) do
    patch_params(socket, %{"actor_type" => actor_type})
  end

  def handle_event("change_dates", %{"from" => from, "to" => to}, socket) do
    patch_params(socket, %{"from" => from, "to" => to})
  end

  # Buttons send their filter value as `item`: a clicked button's own `value` property
  # (empty) would overwrite a `value` key.
  def handle_event("remove_filter", %{"filter" => "family", "item" => family}, socket) do
    options = socket.assigns.options
    families = Enum.reject(options.families, &(Atom.to_string(&1) == family))

    patch(socket, with_families(options, families))
  end

  def handle_event("remove_filter", %{"filter" => filter}, socket) do
    patch_params(socket, %{filter => ""})
  end

  def handle_event("clear_all_filters", _params, socket) do
    {:noreply, push_patch(socket, to: ~p"/admin/audit_log")}
  end

  def handle_event("paged_table_sort", _params, socket) do
    options = socket.assigns.options

    direction =
      case options.direction do
        :desc -> :asc
        :asc -> :desc
      end

    patch(socket, %{options | direction: direction})
  end

  def handle_event("paged_table_page_change", %{"offset" => offset}, socket) do
    patch_params(socket, %{"offset" => offset}, keep_offset: true)
  end

  def handle_event("paged_table_limit_change", %{"limit" => limit}, socket) do
    patch_params(socket, %{"limit" => limit})
  end

  # Only the row's ID comes from the browser; the event is read from the loaded page.
  def handle_event("show_details", %{"id" => id}, socket) when is_binary(id) do
    {:noreply, assign(socket, details_id: id)}
  end

  def handle_event("close_details", _params, socket) do
    {:noreply, assign(socket, details_id: nil)}
  end

  def handle_event("add_filter", %{"filter" => filter, "item" => value}, socket)
      when filter in ~w(actor affected project section operation) do
    patch_params(socket, %{filter => value})
  end

  # Unknown events are logged, never raised on.
  def handle_event(event, params, socket) do
    delegate_to({event, params, socket, fn socket, _changes -> {:noreply, socket} end}, [])
  end

  defp details_event(%AsyncResult{ok?: true, result: %{events: events}}, id) do
    Enum.find(events, :missing, &(to_string(&1.id) == id))
  end

  defp details_event(_page, _id), do: :missing

  defp details_display(%AsyncResult{ok?: true, result: %{display: display}}), do: display

  defp details_display(_page),
    do: %{users: %{}, authors: %{}, projects: %{}, sections: %{}, resource_titles: %{}}

  defp details_operation_sizes(%AsyncResult{ok?: true, result: %{table_model: model}}),
    do: model.data.operation_sizes

  defp details_operation_sizes(_page), do: %{}

  # Set by a typed date or a pasted link; the date pickers' `min` and `max` prevent it otherwise.
  # Names a search matched past the identity limit; their events are only partly listed.
  defp capped_search_notice(%{identities: %{capped: [_ | _] = kinds}, tokens: tokens}, options) do
    case search_tokens(options) do
      ^tokens ->
        "More than #{Identities.limit()} #{kinds |> Enum.map(&Atom.to_string/1) |> join_kinds()} " <>
          "match this search, so some of their events may be missing. " <>
          "Add more words to narrow it."

      _ ->
        nil
    end
  end

  defp capped_search_notice(_search, _options), do: nil

  defp join_kinds([kind]), do: kind
  defp join_kinds(kinds), do: Enum.join(Enum.drop(kinds, -1), ", ") <> " and " <> List.last(kinds)

  defp reversed_dates?(%BrowseOptions{date_from: %Date{} = from, date_to: %Date{} = to}),
    do: Date.after?(from, to)

  defp reversed_dates?(_options), do: false

  # An event outside the remaining families would hide from the event list and match nothing.
  defp with_families(options, families) do
    event_type =
      case families == [] or event_in_families?(options.event_type, families) do
        true -> options.event_type
        false -> nil
      end

    %{options | families: families, event_type: event_type}
  end

  defp event_in_families?(nil, _families), do: true

  defp event_in_families?(event, families),
    do: EventCatalog.contract!(event).family in families

  # Any filter change returns to the first page.
  defp patch(socket, %BrowseOptions{} = options) do
    paging = %{socket.assigns.paging | offset: 0}
    to = ~p"/admin/audit_log?#{Params.to_params(options, paging)}"
    {:noreply, push_patch(socket, to: to)}
  end

  # Changes raw URL parameters and lets `Params` validate them, as a typed link would.
  defp patch_params(socket, changes, opts \\ []) do
    current = Params.to_params(socket.assigns.options, socket.assigns.paging)

    current =
      case Keyword.get(opts, :keep_offset, false) do
        true -> current
        false -> Map.delete(current, "offset")
      end

    {options, paging} = current |> Map.merge(changes) |> Params.parse()
    to = ~p"/admin/audit_log?#{Params.to_params(options, paging)}"
    {:noreply, push_patch(socket, to: to, replace: Keyword.get(opts, :replace, false))}
  end
end
