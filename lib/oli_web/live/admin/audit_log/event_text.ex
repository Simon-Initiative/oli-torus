defmodule OliWeb.Admin.AuditLog.EventText do
  @moduledoc """
  The text the Audit Log shows for an event: who acted, who was affected, where it happened,
  what changed, and what the event means. Pure functions over the event, the display records
  of its page (`Oli.Auditing.Browse.Display.load/1`), and its catalog contract; the table and
  the detail modal only lay this text out.

  ## Names

  Accounts are named by the event first, because that is what they were called when the
  event happened: the actor snapshot, the entity snapshot of an account event, or a reference
  label, then the event's details (migrated rows keep some names there). Then by the live
  record, and last by the kind and ID, such as `User #9`.

  Projects and sections that still exist show their current title, which is what search, the
  filter chip, and the "Open" link find. Once deleted, or marked deleted (`status: :deleted`),
  they show "deleted", get no link, and keep their filter; a removed row falls back to the
  title the event carries.

  Resources show the name the event carries
  (`Oli.Auditing.Browse.Display.event_resource_label/1`), then the title found for the page,
  then `Resource #id`.

  ## Secret fields

  Changes to fields the contract marks `:secret` are stored without values, and show as
  "changed (hidden)".

  ## IDs

  A field that holds IDs says so in its label: by its name (`publisher_id` shows as
  "Publisher id"), or, when the name does not, by a note such as "Children (resource IDs)".

  ## Screen names

  A stored value whose settings screen shows different words keeps the stored value and adds
  the screen's name, as in `global (Open)` or `2 (Best)`; `OliWeb.Admin.AuditLog.ValueLabels`
  holds those names and explains how they are kept current.
  """

  use OliWeb, :verified_routes

  alias Oli.Auditing.{Context, EventCatalog, LogEvent}
  alias Oli.Auditing.Browse.Display
  alias OliWeb.Admin.AuditLog.ValueLabels

  @system_labels Map.new(Context.system_keys(), &{Atom.to_string(&1), Context.system_label(&1)})
  @max_value_length 80

  # Fields whose names do not say that they hold IDs.
  @id_field_notes %{
    "children" => "resource IDs",
    "objectives" => "objective IDs",
    "parent" => "resource ID"
  }

  @type party :: %{
          kind: :user | :author | :system | :unknown,
          name: String.t(),
          email: String.t() | nil,
          link: String.t() | nil,
          deleted?: boolean(),
          filter: String.t() | nil
        }

  @type place :: %{
          kind: :section | :project,
          name: String.t(),
          link: String.t() | nil,
          deleted?: boolean(),
          filter: {String.t(), String.t()}
        }

  @type change_row :: %{
          field: String.t(),
          operation: String.t(),
          before: String.t() | nil,
          after: String.t() | nil,
          note: String.t() | nil,
          hidden?: boolean()
        }

  @doc "Returns who acted: an account, a system actor, or unknown for migrated rows."
  @spec actor(LogEvent.t(), map()) :: party()
  def actor(%LogEvent{actor_type: :system} = event, _display) do
    key = event.actor_key

    name =
      text(event.actor_snapshot, "label") || Map.get(@system_labels, key || "") ||
        humanize(key || "system")

    %{kind: :system, name: name, email: nil, link: nil, deleted?: false, filter: nil}
  end

  def actor(%LogEvent{user_id: id} = event, display) when is_integer(id) do
    account(:user, id, Map.get(display.users, id), [event.actor_snapshot, actor_details(event)])
  end

  def actor(%LogEvent{author_id: id} = event, display) when is_integer(id) do
    account(:author, id, Map.get(display.authors, id), [
      event.actor_snapshot,
      actor_details(event)
    ])
  end

  def actor(%LogEvent{} = event, _display) do
    name = text(event.actor_snapshot, "name") || text(event.details, "actor_name") || "Unknown"
    %{kind: :unknown, name: name, email: nil, link: nil, deleted?: false, filter: nil}
  end

  @doc "Returns the account the action was applied to, or nil when the event has none."
  @spec affected(LogEvent.t(), map()) :: party() | nil
  def affected(%LogEvent{affected_user_id: id} = event, display) when is_integer(id) do
    account(:user, id, Map.get(display.users, id), affected_sources(event, :user, id))
  end

  def affected(%LogEvent{affected_author_id: id} = event, display) when is_integer(id) do
    account(:author, id, Map.get(display.authors, id), affected_sources(event, :author, id))
  end

  def affected(%LogEvent{} = event, _display) do
    case text(event.details, "author_name") do
      nil ->
        nil

      name ->
        %{
          kind: :author,
          name: name,
          email: text(event.details, "author_email"),
          link: nil,
          deleted?: false,
          filter: nil
        }
    end
  end

  @doc "Returns the section or project the event happened in, or nil when it has neither."
  @spec scope(LogEvent.t(), map()) :: place() | nil
  def scope(%LogEvent{section_id: id} = event, display) when is_integer(id) do
    case Map.get(display.sections, id) do
      %{status: :deleted} = section ->
        deleted_scope(:section, section.title || scope_label(event, :section, id), id)

      nil ->
        %{
          kind: :section,
          name: scope_label(event, :section, id),
          link: nil,
          deleted?: true,
          filter: {"section", to_string(id)}
        }

      section ->
        %{
          kind: :section,
          name: section.title,
          link: ~p"/sections/#{section.slug}/instructor_dashboard/overview",
          deleted?: false,
          filter: {"section", to_string(id)}
        }
    end
  end

  def scope(%LogEvent{project_id: id} = event, display) when is_integer(id) do
    case Map.get(display.projects, id) do
      %{status: :deleted} = project ->
        deleted_scope(:project, project.title || scope_label(event, :project, id), id)

      nil ->
        %{
          kind: :project,
          name: scope_label(event, :project, id),
          link: nil,
          deleted?: true,
          filter: {"project", to_string(id)}
        }

      project ->
        %{
          kind: :project,
          name: project.title,
          link: ~p"/workspaces/course_author/#{project.slug}/overview",
          deleted?: false,
          filter: {"project", to_string(id)}
        }
    end
  end

  def scope(%LogEvent{}, _display), do: nil

  defp deleted_scope(kind, name, id) do
    %{kind: kind, name: name, link: nil, deleted?: true, filter: {to_string(kind), to_string(id)}}
  end

  @doc """
  Returns the title of the event's resource, or nil when it has none. The event's own text
  comes first (`Display.event_resource_label/1`), then the title `Display.load/1` found, then
  `Resource #id`.
  """
  @spec resource(LogEvent.t(), map()) :: String.t() | nil
  def resource(%LogEvent{resource_id: nil}, _display), do: nil

  def resource(%LogEvent{resource_id: id} = event, display) do
    Display.event_resource_label(event) ||
      Map.get(display.resource_titles, {event.section_id, id}) ||
      "Resource ##{id}"
  end

  @doc """
  Returns the one-line summary of an event: up to two changes, then "+N more"; for events
  without changes, the role transition or the first detail the contract lists, otherwise the
  catalog label.
  """
  @spec summary(LogEvent.t()) :: String.t()
  # Role changes record role IDs as changes; their details carry the role names.
  def summary(
        %LogEvent{event_type: :author_role_changed, details: %{"previous_role" => _}} = event
      ),
      do: no_change_summary(event)

  def summary(%LogEvent{} = event) do
    case change_rows(event) do
      [] ->
        no_change_summary(event)

      rows ->
        shown = rows |> Enum.take(2) |> Enum.map_join("; ", &(&1 |> shortened() |> row_text()))

        case length(rows) - 2 do
          more when more > 0 -> "#{shown}; +#{more} more"
          _ -> shown
        end
    end
  end

  @doc "Returns the event's changes as rows with display text, sorted by field."
  @spec change_rows(LogEvent.t()) :: [change_row()]
  def change_rows(%LogEvent{changes: changes} = event) when is_map(changes) do
    secret = secret_fields(event.event_type)

    changes
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {field, record} ->
      change_row({event.event_type, field}, record, field in secret)
    end)
  end

  def change_rows(_event), do: []

  @doc "Returns the event's details as label and value pairs, in key order."
  @spec detail_rows(LogEvent.t()) :: [{String.t(), String.t()}]
  def detail_rows(%LogEvent{details: details}) when is_map(details) do
    details
    |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {key, value} -> {humanize(key), value(value)} end)
  end

  def detail_rows(_event), do: []

  @doc "Returns the event's references as role, type, and label rows."
  @spec reference_rows(LogEvent.t()) :: [{String.t(), String.t()}]
  def reference_rows(%LogEvent{refs: refs}) when is_list(refs) do
    for ref <- refs do
      {humanize(ref["role"] || "reference"),
       ref["label"] || "#{humanize(ref["type"] || "record")} ##{ref["id"]}"}
    end
  end

  def reference_rows(_event), do: []

  @doc "Returns a readable outcome, or nil for success and for migrated rows without one."
  @spec outcome(LogEvent.t()) :: {String.t(), atom()} | nil
  def outcome(%LogEvent{outcome: outcome}) do
    case outcome do
      nil -> nil
      :succeeded -> nil
      :failed -> {"Failed", :danger}
      :canceled -> {"Canceled", :warning}
      :partial -> {"Partial", :warning}
      :initiated -> {"Initiated", :info}
      :unknown -> {"Outcome unknown", :info}
    end
  end

  @doc "Turns a stored key into a label: `deleted_by` becomes \"Deleted by\"."
  @spec humanize(String.t() | atom()) :: String.t()
  def humanize(key) do
    key
    |> to_string()
    |> String.replace("_", " ")
    |> String.trim()
    |> upcase_first()
  end

  # Keeps the rest as stored, so a value such as "Content Admin" is not lowercased.
  defp upcase_first(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
  defp upcase_first(""), do: ""

  @doc """
  Returns the label of a changed field in an event of `event_type`: the title its screen gives
  it when that differs, as in "Assessment mode (Presentation)", or the IDs it holds when its
  name does not say so, as in "Children (resource IDs)".
  """
  @spec field_label(atom() | String.t() | nil, String.t() | atom()) :: String.t()
  def field_label(event_type, field) do
    note =
      ValueLabels.field_title(event_type, field) || Map.get(@id_field_notes, to_string(field))

    case note do
      nil -> humanize(field)
      note -> "#{humanize(field)} (#{note})"
    end
  end

  @doc """
  Returns the event's source with what it means, as in `api (Web app, through API)`, or `nil`
  when the event has none.
  """
  @spec source(LogEvent.t()) :: String.t() | nil
  def source(%LogEvent{source: nil}), do: nil

  def source(%LogEvent{source: source, actor_type: actor_type}) do
    case ValueLabels.source_name(source, actor_type) do
      nil -> to_string(source)
      name -> "#{source} (#{name})"
    end
  end

  # A missing value reads "—", so it is not mistaken for a stored `none`.
  defp value(nil), do: "—"
  defp value(true), do: "Yes"
  defp value(false), do: "No"
  defp value(value) when is_binary(value), do: value
  defp value(value) when is_number(value), do: to_string(value)

  defp value(list) when is_list(list) do
    case Enum.all?(list, &(is_binary(&1) or is_number(&1))) do
      true -> Enum.map_join(list, ", ", &to_string/1)
      false -> Jason.encode!(list)
    end
  end

  defp value(value) when is_map(value), do: Jason.encode!(value)
  defp value(value), do: inspect(value)

  defp account(kind, id, live, sources) do
    name = Enum.find_value(sources, &name_in/1) || live_name(live) || "#{humanize(kind)} ##{id}"
    email = Enum.find_value(sources, &text(&1, "email")) || (live && live.email)

    %{
      kind: kind,
      name: name,
      email: (email != name && email) || nil,
      link: live && account_link(kind, id),
      deleted?: is_nil(live),
      filter: "#{kind}:#{id}"
    }
  end

  defp account_link(:user, id), do: ~p"/admin/users/#{id}"
  defp account_link(:author, id), do: ~p"/admin/authors/#{id}"

  defp name_in(source), do: text(source, "name") || text(source, "email")

  defp live_name(nil), do: nil
  defp live_name(%{name: name}) when is_binary(name) and name != "", do: name
  defp live_name(%{email: email}) when is_binary(email) and email != "", do: email
  defp live_name(_live), do: nil

  # Migrated role changes keep the acting admin in their details.
  defp actor_details(%LogEvent{details: details}) when is_map(details) do
    %{"name" => details["actor_name"], "email" => details["actor_email"]}
  end

  defp actor_details(_event), do: %{}

  defp affected_sources(event, kind, id) do
    id_text = to_string(id)

    entity =
      case {event.entity_type, event.entity_id} do
        {^kind, ^id_text} -> event.entity_snapshot
        _ -> %{}
      end

    details = event.details || %{}

    [
      entity,
      %{"name" => details["#{kind}_name"], "email" => details["#{kind}_email"]},
      ref_snapshot(event, Atom.to_string(kind), id)
    ]
  end

  defp ref_snapshot(event, type, id) do
    case ref_label(event, [type], id) do
      nil -> %{}
      label -> %{"name" => label}
    end
  end

  defp scope_label(event, kind, id) do
    entity_title(event, [Atom.to_string(kind)], id) ||
      ref_label(event, [Atom.to_string(kind)], id) ||
      "#{humanize(kind)} ##{id}"
  end

  defp entity_title(
         %LogEvent{entity_type: type, entity_id: entity_id, entity_snapshot: snapshot},
         types,
         id
       ) do
    case not is_nil(type) and Atom.to_string(type) in types and entity_id == to_string(id) do
      true -> text(snapshot, "title") || text(snapshot, "label") || text(snapshot, "slug")
      _ -> nil
    end
  end

  defp ref_label(%LogEvent{refs: refs}, types, id) when is_list(refs) do
    Enum.find_value(refs, fn ref ->
      (ref["type"] in types and to_string(ref["id"]) == to_string(id)) && text(ref, "label")
    end)
  end

  defp ref_label(_event, _types, _id), do: nil

  defp no_change_summary(%LogEvent{event_type: :author_role_changed, details: details})
       when is_map(details) and is_map_key(details, "previous_role") do
    "#{humanize(details["previous_role"] || "none")} → #{humanize(details["new_role"] || "none")}"
  end

  defp no_change_summary(%LogEvent{} = event) do
    details = event.details || %{}

    case EventCatalog.fetch(event.event_type) do
      {:ok, contract} ->
        Enum.find_value(contract.detail_keys, contract.label, fn key ->
          case Map.get(details, key) do
            value when value in [nil, "", [], %{}] -> nil
            value -> "#{humanize(key)}: #{value |> value() |> cut()}"
          end
        end)

      :error ->
        EventCatalog.label(event.event_type)
    end
  end

  defp secret_fields(event_type) do
    case EventCatalog.fetch(event_type) do
      {:ok, contract} ->
        for {field, :secret} <- contract.change_fields, do: Atom.to_string(field)

      :error ->
        []
    end
  end

  # `source` is `{event_type, field}`: the screen name of a value depends on both.
  defp change_row({event_type, field} = source, record, secret?) when is_map(record) do
    hidden? = secret? or record["redacted"] == true
    qualifier = qualifier(record)

    %{
      field: field_label(event_type, field),
      operation: record["operation"] || "set",
      before: (!hidden? && side(source, record, "before", qualifier)) || nil,
      after: (!hidden? && side(source, record, "after", qualifier)) || nil,
      note: note(source, record, qualifier, hidden?),
      hidden?: hidden?
    }
  end

  # A bare value, as rows written before the change format may hold.
  defp change_row({event_type, field} = source, value, secret?),
    do: %{
      field: field_label(event_type, field),
      operation: "set",
      before: nil,
      after: (!secret? && field_value(source, value)) || nil,
      note: nil,
      hidden?: secret?
    }

  defp side(source, record, key, qualifier) do
    case Map.fetch(record, key) do
      {:ok, value} -> field_value(source, value) <> qualifier
      :error -> nil
    end
  end

  # A value its screen names differently keeps the stored value and adds the screen's name; one
  # that differs only in capitals and underscores shows the screen's name alone.
  defp field_value({event_type, field}, value) do
    stored = value(value)

    case ValueLabels.label(event_type, field, value) do
      nil -> stored
      name -> formatted_or_both(stored, name)
    end
  end

  defp formatted_or_both(stored, name) do
    case String.downcase(name) == stored |> String.replace("_", " ") |> String.downcase() do
      true -> name
      false -> "#{stored} (#{name})"
    end
  end

  defp qualifier(record) do
    case {record["unit"], record["currency"]} do
      {nil, nil} -> ""
      {unit, nil} -> " #{unit}"
      {_unit, currency} -> " #{currency}"
    end
  end

  defp note(_source, _record, _qualifier, true), do: "changed (hidden)"

  defp note(source, record, qualifier, false) do
    reset = record["operation"] == "reset" && "reset"
    effective_before = effective(source, record, "effective_before", "was in effect", qualifier)

    effective_after =
      effective(
        source,
        record,
        "effective_after",
        (reset && "now inherits") || "now in effect",
        qualifier
      )

    source =
      case record["result_source"] do
        nil -> nil
        source -> "from #{humanize(source) |> String.downcase()}"
      end

    case Enum.filter([reset, effective_before, effective_after, source], & &1) do
      [] -> nil
      parts -> Enum.join(parts, "; ")
    end
  end

  defp effective(source, record, key, label, qualifier) do
    case Map.fetch(record, key) do
      {:ok, value} -> "#{label} #{field_value(source, value)}#{qualifier}"
      :error -> nil
    end
  end

  defp row_text(%{hidden?: true, field: field}), do: "#{field} changed (hidden)"

  defp row_text(%{operation: "added", field: field, after: after_text}),
    do: "#{field} added: #{after_text}"

  defp row_text(%{operation: "removed", field: field, before: before}),
    do: "#{field} removed: #{before}"

  defp row_text(%{operation: "reset", field: field} = row), do: "#{field} #{row.note}"
  defp row_text(%{field: field, before: nil, after: after_text}), do: "#{field}: #{after_text}"
  defp row_text(%{field: field, before: before, after: nil}), do: "#{field}: #{before} → none"

  defp row_text(%{field: field, before: before, after: after_text}),
    do: "#{field} #{before} → #{after_text}"

  # The table summary is one line; the modal shows the full values.
  defp shortened(row) do
    %{row | before: row.before && cut(row.before), after: row.after && cut(row.after)}
  end

  defp text(map, key) when is_map(map) do
    case Map.get(map, key) do
      value when is_binary(value) and value != "" -> value
      _ -> nil
    end
  end

  defp text(_map, _key), do: nil

  defp cut(text) do
    case String.length(text) > @max_value_length do
      true -> String.slice(text, 0, @max_value_length - 1) <> "…"
      false -> text
    end
  end
end
