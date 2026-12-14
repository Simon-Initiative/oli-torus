defmodule OliWeb.Admin.AuditLog.TableModel do
  @moduledoc """
  The Audit Log table: Timestamp, Event, Actor, Affected, Scope, and Summary. Only the
  timestamp sorts. The text comes from `OliWeb.Admin.AuditLog.EventText`; this module lays it
  out.

  Names of accounts, sections, and projects are buttons that add the matching filter; when the
  record still exists, a link next to the name opens its page.

  With a search, names, emails, the scope, the resource, and the summary mark the search
  words (`OliWeb.Admin.AuditLog.SearchMarks`).
  """

  use Phoenix.Component

  alias Oli.Auditing.{EventCatalog, LogEvent}
  alias Oli.Auditing.Browse.Display
  alias OliWeb.Admin.AuditLog.{EventText, SearchMarks}
  alias OliWeb.Common.Table.{ColumnSpec, SortableTableModel}
  alias OliWeb.Components.Tooltip
  alias OliWeb.Icons
  alias Phoenix.LiveView.JS

  import OliWeb.Components.Common, only: [badge: 1]

  # The tooltip's own classes with a wider bubble: an event's help lists its fields, which the
  # default width of 210 to 260 px stretches into a tall column. It never exceeds the viewport.
  @help_tooltip_class "px-3 py-2 w-[30rem] max-w-[calc(100vw-2rem)] text-Text-text-high " <>
                        "text-sm font-normal leading-5 bg-Surface-surface-background " <>
                        "border-[0.5px] border-Border-border-default rounded-sm shadow text-left"

  # A 24 px target around the 16 px icon (the WCAG minimum), with the tooltip's default focus
  # outline, which a custom trigger class replaces.
  @help_trigger_class "inline-flex min-h-6 min-w-6 items-center justify-center " <>
                        "focus-visible:outline focus-visible:outline-2 " <>
                        "focus-visible:outline-offset-2 focus-visible:outline-Fill-Buttons-fill-primary"

  @type help :: %{
          label: String.t(),
          family: String.t() | nil,
          description: String.t(),
          actors: String.t() | nil,
          affected: String.t() | nil,
          scope: String.t() | nil,
          changes: [String.t()],
          details: [String.t()],
          outcomes: String.t() | nil,
          historical?: boolean()
        }

  @doc """
  Builds the table model for a page of events and its display records, sorted by timestamp in
  `direction`. With `text_search`, the cells mark its words.

  The events keep the order the database returned, with `id` breaking ties; the model only
  marks the sorted column. `SortableTableModel` sorts its rows in memory and compares
  timestamps as structs, which misorders them (November 24 after December 7), so it gets no
  rows to sort and the events are set afterwards.
  """
  @spec new([LogEvent.t()], Display.t(), :asc | :desc, String.t() | nil) ::
          {:ok, %SortableTableModel{}}
  def new(events, display, direction, text_search) do
    {:ok, model} =
      SortableTableModel.new(
        rows: [],
        column_specs: [
          %ColumnSpec{
            name: :inserted_at,
            label: "Timestamp",
            render_fn: &render_timestamp/3
          },
          %ColumnSpec{
            name: :event_type,
            label: "Event",
            sortable: false,
            render_fn: &render_event/3
          },
          %ColumnSpec{
            name: :actor,
            label: "Actor",
            sortable: false,
            render_fn: &render_actor/3
          },
          %ColumnSpec{
            name: :affected,
            label: "Affected",
            sortable: false,
            render_fn: &render_affected/3
          },
          %ColumnSpec{
            name: :scope,
            label: "Scope",
            sortable: false,
            render_fn: &render_scope/3
          },
          %ColumnSpec{
            name: :summary,
            label: "Summary",
            sortable: false,
            render_fn: &render_summary/3
          }
        ],
        event_suffix: "",
        id_field: [:id],
        data: %{
          display: display,
          operation_sizes: %{},
          search_regex: SearchMarks.regex(text_search)
        }
      )

    {:ok, %{model | rows: events, sort_by_spec: hd(model.column_specs), sort_order: direction}}
  end

  @doc """
  Adds how many events each operation of the page recorded, as `Oli.Auditing.operation_sizes/1`
  returns them. They arrive after the rows; until then, no row shows its operation.
  """
  @spec with_operation_sizes(%SortableTableModel{}, %{optional(Ecto.UUID.t()) => pos_integer()}) ::
          %SortableTableModel{}
  def with_operation_sizes(model, sizes),
    do: %{model | data: Map.put(model.data, :operation_sizes, sizes)}

  @doc """
  Explains an event from its catalog contract, for the tooltip next to its label and the
  detail modal: what it means, who may act, who is affected, where it happens, what it
  records, and whether it is historical only. Unknown names get their humanized name and
  "No description available".
  """
  @spec event_help(atom()) :: help()
  def event_help(name) do
    case EventCatalog.fetch(name) do
      {:ok, contract} ->
        %{
          label: contract.label,
          family: EventCatalog.family_label(contract.family),
          description: contract.description,
          actors:
            kinds(contract.actor_kinds, %{user: "users", author: "authors", system: "the system"}),
          affected: affected_help(contract),
          scope: scope_help(contract),
          changes:
            contract.change_fields
            |> Enum.sort()
            |> Enum.map(fn
              {field, :secret} -> "#{EventText.field_label(name, field)} (hidden)"
              {field, :value} -> EventText.field_label(name, field)
            end),
          details: Enum.map(contract.detail_keys, &EventText.humanize/1),
          outcomes: kinds(contract.outcomes, %{}),
          historical?: contract.v1_only or contract.deprecated
        }

      :error ->
        %{
          label: EventCatalog.label(name),
          family: nil,
          description: "No description available",
          actors: nil,
          affected: nil,
          scope: nil,
          changes: [],
          details: [],
          outcomes: nil,
          historical?: false
        }
    end
  end

  defp kinds([], _names), do: nil

  defp kinds(values, names) do
    values
    |> Enum.map(&Map.get(names, &1, EventText.humanize(&1) |> String.downcase()))
    |> join_or()
    |> String.capitalize()
  end

  defp join_or([one]), do: one
  defp join_or([one, two]), do: "#{one} or #{two}"
  defp join_or(list), do: Enum.join(Enum.drop(list, -1), ", ") <> ", or " <> List.last(list)

  defp affected_help(%{subject_is_affected: true}), do: "The account the event is about"
  defp affected_help(%{affected_kinds: []}), do: nil

  defp affected_help(contract) do
    names = kinds(contract.affected_kinds, %{user: "a user", author: "an author"})

    case contract.affected_required do
      true -> names
      false -> "#{names}, when there is one"
    end
  end

  defp scope_help(contract) do
    columns =
      %{
        project_id: "project",
        section_id: "section",
        resource_id: "resource",
        institution_id: "institution"
      }

    required = Enum.map(contract.required, &columns[&1])
    one_of = Enum.map(contract.required_one_of, &columns[&1])

    case {required, one_of} do
      {[], []} -> nil
      {required, []} -> "Always a " <> join_and(required)
      {[], one_of} -> "A " <> join_or(one_of)
      {required, one_of} -> "Always a #{join_and(required)}, and a #{join_or(one_of)}"
    end
  end

  defp join_and([one]), do: one
  defp join_and(list), do: Enum.join(Enum.drop(list, -1), ", ") <> " and " <> List.last(list)

  defp render_timestamp(assigns, %LogEvent{inserted_at: inserted_at}, _spec) do
    assigns = put(assigns, inserted_at: inserted_at)

    # Date and time on separate lines keep the column narrow.
    ~H"""
    <time
      datetime={DateTime.to_iso8601(@inserted_at)}
      class="flex flex-col whitespace-nowrap text-sm text-Text-text-high"
    >
      <span>{Calendar.strftime(@inserted_at, "%b %-d, %Y")}</span>
      <span class="text-xs text-Text-text-low-alpha">
        {Calendar.strftime(@inserted_at, "%-I:%M %p UTC")}
      </span>
    </time>
    """
  end

  defp render_event(assigns, %LogEvent{} = event, _spec) do
    assigns =
      put(assigns,
        event: event,
        help: event_help(event.event_type),
        help_tooltip_class: @help_tooltip_class,
        help_trigger_class: @help_trigger_class
      )

    ~H"""
    <div class="flex flex-col gap-0.5">
      <div class="flex items-center gap-1">
        <span class="text-sm font-semibold text-Text-text-high">{@help.label}</span>
        <Tooltip.render
          id={"event-help-#{@event.id}"}
          label={"About #{@help.label}"}
          class={@help_tooltip_class}
          trigger_class={@help_trigger_class}
        >
          <:trigger><Icons.info class="h-4 w-4" /></:trigger>
          <:content><.event_help_body help={@help} /></:content>
        </Tooltip.render>
      </div>
      <span :if={@help.family} class="text-xs text-Text-text-low-alpha">{@help.family}</span>
    </div>
    """
  end

  attr :help, :map, required: true

  @doc "Renders an event's explanation, shared by the tooltip and the detail modal."
  def event_help_body(assigns) do
    ~H"""
    <div class="flex flex-col gap-2 text-left">
      <p class="font-semibold">{@help.label}</p>
      <p>{@help.description}</p>
      <p :if={@help.historical?} class="italic">Historical only: no longer recorded.</p>
      <dl class="grid grid-cols-[auto_1fr] gap-x-2 gap-y-1">
        <.help_row :if={@help.actors} term="Who acts" value={@help.actors} />
        <.help_row :if={@help.affected} term="Affected" value={@help.affected} />
        <.help_row :if={@help.scope} term="Where" value={@help.scope} />
        <.help_row :if={@help.changes != []} term="Changes" value={Enum.join(@help.changes, ", ")} />
        <.help_row :if={@help.details != []} term="Details" value={Enum.join(@help.details, ", ")} />
        <.help_row :if={@help.outcomes} term="Outcomes" value={@help.outcomes} />
      </dl>
    </div>
    """
  end

  attr :term, :string, required: true
  attr :value, :string, required: true

  defp help_row(assigns) do
    ~H"""
    <dt class="font-semibold">{@term}</dt>
    <dd>{@value}</dd>
    """
  end

  defp render_actor(assigns, %LogEvent{} = event, _spec) do
    assigns = put(assigns, party: EventText.actor(event, assigns.display), role: "actor")

    ~H"""
    <.party party={@party} role={@role} search_regex={@search_regex} />
    """
  end

  defp render_affected(assigns, %LogEvent{} = event, _spec) do
    assigns = put(assigns, party: EventText.affected(event, assigns.display), role: "affected")

    ~H"""
    <.party :if={@party} party={@party} role={@role} search_regex={@search_regex} />
    <span :if={!@party} class="text-Text-text-low-alpha">—</span>
    """
  end

  attr :party, :map, required: true
  attr :role, :string, required: true
  attr :search_regex, :any, default: nil, doc: "marks the search words, see `SearchMarks`"

  # A person or system actor: name (a filter button for accounts), email, and state.
  defp party(assigns) do
    ~H"""
    <%!-- The minimum width keeps a usual first and last name on one line. --%>
    <div class="flex min-w-[9rem] flex-col gap-0.5 text-sm">
      <div>
        <button
          :if={@party.filter}
          type="button"
          phx-click="add_filter"
          phx-value-filter={@role}
          phx-value-item={@party.filter}
          class="group/filter inline-flex items-center gap-1 text-left font-semibold text-Text-text-high"
          title={"Show only events with this #{@role}"}
          aria-label={"Filter by #{@role} #{@party.name}"}
        >
          <SearchMarks.marked text={@party.name} regex={@search_regex} />
          <Icons.filter class="h-3.5 w-3.5 shrink-0 stroke-current opacity-40 transition-opacity group-hover/filter:opacity-100 group-focus-visible/filter:opacity-100" />
        </button>
        <span :if={!@party.filter} class="font-semibold text-Text-text-high">
          <SearchMarks.marked text={@party.name} regex={@search_regex} />
        </span>
      </div>
      <span :if={@party.email} class="text-xs text-Text-text-low-alpha">
        <SearchMarks.marked text={@party.email} regex={@search_regex} />
      </span>
      <span class="text-xs text-Text-text-low-alpha">
        {kind_label(@party.kind)}{if @party.deleted?, do: " · deleted"}<.open_link
          link={@party.link}
          name={@party.name}
        />
      </span>
    </div>
    """
  end

  attr :link, :string, default: nil
  attr :name, :string, required: true

  # The "Open" link sits on the kind line so the name line keeps the full column width.
  defp open_link(assigns) do
    ~H"""
    <span :if={@link}>
      ·
      <a
        href={@link}
        aria-label={"Open #{@name}"}
        class="text-Text-text-button underline hover:no-underline"
      >
        Open
      </a>
    </span>
    """
  end

  defp kind_label(:user), do: "User"
  defp kind_label(:author), do: "Author"
  defp kind_label(:system), do: "System"
  defp kind_label(:unknown), do: "Unknown"

  defp render_scope(assigns, %LogEvent{} = event, _spec) do
    assigns =
      put(assigns,
        place: EventText.scope(event, assigns.display),
        resource: EventText.resource(event, assigns.display)
      )

    ~H"""
    <div class="flex flex-col gap-0.5 text-sm">
      <%= case @place do %>
        <% nil -> %>
          <span class="text-Text-text-low-alpha">—</span>
        <% place -> %>
          <div>
            <button
              type="button"
              phx-click="add_filter"
              phx-value-filter={elem(place.filter, 0)}
              phx-value-item={elem(place.filter, 1)}
              class="group/filter inline-flex min-w-0 items-center gap-1 break-words text-left font-semibold text-Text-text-high"
              title={"Show only events in this #{place.kind}"}
              aria-label={"Filter by #{place.kind} #{place.name}"}
            >
              <span class="min-w-0 break-words">
                <SearchMarks.marked text={place.name} regex={@search_regex} />
              </span>
              <Icons.filter class="h-3.5 w-3.5 shrink-0 stroke-current opacity-40 transition-opacity group-hover/filter:opacity-100 group-focus-visible/filter:opacity-100" />
            </button>
          </div>
          <span class="text-xs text-Text-text-low-alpha">
            {kind_label_place(place.kind)}{if place.deleted?, do: " · deleted"}<.open_link
              link={place.link}
              name={place.name}
            />
          </span>
      <% end %>
      <span :if={@resource} class="text-xs text-Text-text-high">
        <SearchMarks.marked text={@resource} regex={@search_regex} />
      </span>
    </div>
    """
  end

  defp kind_label_place(:section), do: "Section"
  defp kind_label_place(:project), do: "Project"

  defp render_summary(assigns, %LogEvent{} = event, _spec) do
    assigns =
      put(assigns,
        event: event,
        summary: EventText.summary(event),
        outcome: EventText.outcome(event),
        operation_size: Map.get(assigns.operation_sizes, event.operation_id)
      )

    ~H"""
    <div class="flex max-w-xs flex-col items-start gap-1 text-sm">
      <span class="break-words text-Text-text-high">
        <SearchMarks.marked text={@summary} regex={@search_regex} />
      </span>
      <.badge :if={@outcome} variant={elem(@outcome, 1)}>{elem(@outcome, 0)}</.badge>
      <.operation_filter
        :if={@operation_size}
        operation_id={@event.operation_id}
        size={@operation_size}
      />
      <button
        type="button"
        id={"view-details-#{@event.id}"}
        phx-click={JS.push_focus() |> JS.push("show_details", value: %{id: to_string(@event.id)})}
        class="text-sm text-Text-text-button hover:underline"
      >
        View details
      </button>
    </div>
    """
  end

  attr :operation_id, :string, required: true
  attr :size, :integer, required: true

  @doc """
  Renders the line of an event whose operation recorded other events too, as a bulk apply
  does; it adds the operation filter, which lists them all.
  """
  def operation_filter(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="add_filter"
      phx-value-filter="operation"
      phx-value-item={@operation_id}
      class="group/filter inline-flex items-center gap-1 text-left text-xs text-Text-text-low-alpha"
      title="Show only the events of this operation"
    >
      Part of {@size} changes made together
      <Icons.filter class="h-3.5 w-3.5 shrink-0 stroke-current opacity-40 transition-opacity group-hover/filter:opacity-100 group-focus-visible/filter:opacity-100" />
    </button>
    """
  end

  # Table cells receive a plain map of assigns, not a component's assigns.
  defp put(assigns, values), do: Map.merge(assigns, Map.new(values))
end
