defmodule OliWeb.Admin.AuditLog.DetailModal do
  @moduledoc """
  The detail of one Audit Log event: its label, when it happened, who acted, who was affected,
  where, what changed (a Before / After table), and its details and references. Two collapsed
  sections close it: the technical one with its operation and event key, and the explanation
  of the event type, the same one the Event column's tooltip shows.

  The event comes from the rows already loaded for the page, so opening it runs no query and
  trusts no data from the browser. The schema version is never shown, and secret fields show
  "changed (hidden)".
  """

  use Phoenix.Component

  alias Oli.Auditing.LogEvent
  alias OliWeb.Admin.AuditLog.{EventText, TableModel}
  alias OliWeb.Common.FormatDateTime
  alias OliWeb.Components.Modal

  attr :event, :any, required: true, doc: "the event, or `:missing` when it left the page"
  attr :display, :map, required: true

  attr :operation_sizes, :map,
    default: %{},
    doc: "events per operation of the page, for operations that recorded more than one"

  @doc "Renders the open detail modal; closing it sends `close_details`."
  def detail_modal(assigns) do
    ~H"""
    <Modal.modal
      id="audit-event-details"
      show={true}
      on_cancel={Phoenix.LiveView.JS.push("close_details")}
      class="md:w-3/4 lg:w-1/2"
    >
      <:title>Event details</:title>
      <%= case @event do %>
        <% :missing -> %>
          <p>This event is no longer on the page.</p>
        <% %LogEvent{} = event -> %>
          <.event_detail
            event={event}
            display={@display}
            operation_size={Map.get(@operation_sizes, event.operation_id)}
          />
      <% end %>
    </Modal.modal>
    """
  end

  attr :event, LogEvent, required: true
  attr :display, :map, required: true
  attr :operation_size, :integer, default: nil

  defp event_detail(assigns) do
    event = assigns.event
    display = assigns.display

    assigns =
      assign(assigns,
        help: TableModel.event_help(event.event_type),
        actor: EventText.actor(event, display),
        affected: EventText.affected(event, display),
        place: EventText.scope(event, display),
        resource: EventText.resource(event, display),
        changes: EventText.change_rows(event),
        details: EventText.detail_rows(event),
        references: EventText.reference_rows(event),
        outcome: EventText.outcome(event),
        occurred_at: occurred_at(event)
      )

    ~H"""
    <div class="flex flex-col gap-6 text-sm text-Text-text-high">
      <h3 class="text-base font-semibold">{@help.label}</h3>

      <dl class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-2">
        <dt class="font-semibold">Recorded</dt>
        <dd>{FormatDateTime.format_datetime(@event.inserted_at, show_timezone: true)}</dd>
        <dt :if={@occurred_at} class="font-semibold">Happened</dt>
        <dd :if={@occurred_at}>
          {FormatDateTime.format_datetime(@occurred_at, show_timezone: true)}
        </dd>
        <dt class="font-semibold">Actor</dt>
        <dd>{party_text(@actor)}</dd>
        <dt :if={@affected} class="font-semibold">Affected</dt>
        <dd :if={@affected}>{party_text(@affected)}</dd>
        <dt :if={@place} class="font-semibold">Scope</dt>
        <dd :if={@place}>{@place.name}{if @place.deleted?, do: " (deleted)"}</dd>
        <dt :if={@resource} class="font-semibold">Resource</dt>
        <dd :if={@resource}>{@resource}</dd>
        <dt :if={@outcome} class="font-semibold">Outcome</dt>
        <dd :if={@outcome}>{elem(@outcome, 0)}</dd>
        <dt :if={@event.source} class="font-semibold">Source</dt>
        <dd :if={@event.source}>{EventText.source(@event)}</dd>
      </dl>

      <section :if={@changes != []}>
        <h3 id="audit-event-changes" class="mb-2 text-base font-semibold">Changes</h3>
        <table aria-labelledby="audit-event-changes" class="w-full text-left">
          <thead>
            <tr class="border-b border-Border-border-default">
              <th scope="col" class="py-1 pr-4">Field</th>
              <th scope="col" class="py-1 pr-4">Before</th>
              <th scope="col" class="py-1">After</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={row <- @changes} class="border-b border-Border-border-subtle align-top">
              <td class="py-1 pr-4 font-semibold">{row.field}</td>
              <%= if row.hidden? do %>
                <td class="py-1" colspan="2">changed (hidden)</td>
              <% else %>
                <td class="py-1 pr-4 break-words">{row.before || "—"}</td>
                <td class="py-1 break-words">
                  {row.after || "—"}
                  <span :if={row.note} class="block text-xs text-Text-text-low-alpha">
                    {row.note}
                  </span>
                </td>
              <% end %>
            </tr>
          </tbody>
        </table>
      </section>

      <section :if={@details != []}>
        <h3 class="mb-2 text-base font-semibold">Details</h3>
        <dl class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1">
          <%= for {label, value} <- @details do %>
            <dt class="font-semibold">{label}</dt>
            <dd class="break-words">{value}</dd>
          <% end %>
        </dl>
      </section>

      <section :if={@references != []}>
        <h3 class="mb-2 text-base font-semibold">References</h3>
        <dl class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1">
          <%= for {role, label} <- @references do %>
            <dt class="font-semibold">{role}</dt>
            <dd class="break-words">{label}</dd>
          <% end %>
        </dl>
      </section>

      <div class="flex flex-col gap-2">
        <details :if={@event.operation_id || @event.event_key}>
          <summary class="cursor-pointer font-semibold">Technical details</summary>
          <dl class="mt-2 grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-xs">
            <dt :if={@event.operation_id} class="font-semibold">Operation</dt>
            <dd :if={@event.operation_id} class="flex flex-col items-start gap-1">
              <span class="break-all">{@event.operation_id}</span>
              <TableModel.operation_filter
                :if={@operation_size}
                operation_id={@event.operation_id}
                size={@operation_size}
              />
            </dd>
            <dt :if={@event.parent_operation_id} class="font-semibold">Parent operation</dt>
            <dd :if={@event.parent_operation_id} class="break-all">{@event.parent_operation_id}</dd>
            <dt :if={@event.event_key} class="font-semibold">Event key</dt>
            <dd :if={@event.event_key} class="break-all">{@event.event_key}</dd>
          </dl>
        </details>

        <%!-- The same help as the Event column's tooltip: what this kind of event means
        and everything it can record, not what this event recorded. --%>
        <details>
          <summary class="cursor-pointer font-semibold">About this event type</summary>
          <div class="mt-2">
            <TableModel.event_help_body help={@help} />
          </div>
        </details>
      </div>
    </div>
    """
  end

  defp party_text(party) do
    [party.name, party.email && "(#{party.email})", party.deleted? && "· deleted"]
    |> Enum.filter(& &1)
    |> Enum.join(" ")
  end

  # Shown only when it differs from the recorded time, as for late async outcomes.
  defp occurred_at(%LogEvent{occurred_at: nil}), do: nil

  defp occurred_at(%LogEvent{occurred_at: occurred_at, inserted_at: inserted_at}) do
    case DateTime.compare(occurred_at, inserted_at) do
      :eq -> nil
      _ -> occurred_at
    end
  end
end
