defmodule OliWeb.Admin.AuditLog.FilterChips do
  @moduledoc """
  The chips of the Audit Log's applied filters: one per filter value, each removable on its
  own.

  Labels carry the whole value; the chip cuts a long one on screen and shows it whole on hover.

  Each chip carries the URL parameter it removes (`filter`) and, for families, which one
  (`value`). Records named by ID are labeled with their current name or title, from
  `Oli.Auditing.Browse.Display.filter_records/1`; a deleted record shows its kind and ID.
  """

  alias Oli.Auditing.{BrowseOptions, EventCatalog}

  @type chip :: %{
          filter: String.t(),
          value: String.t(),
          label: String.t(),
          remove_label: String.t()
        }

  @actor_types %{user: "User", author: "Author", system: "System"}

  @doc "Returns the chips of the filters set in `options`, in the order of the filter bar."
  @spec chips(BrowseOptions.t(), map()) :: [chip()]
  def chips(%BrowseOptions{} = options, records) do
    [
      options.text_search && chip("q", "Search", options.text_search),
      Enum.map(options.families, &chip("family", "Family", EventCatalog.family_label(&1), &1)),
      options.event_type && chip("event", "Event", EventCatalog.label(options.event_type)),
      options.actor_type && chip("actor_type", "Actor type", @actor_types[options.actor_type]),
      options.date_from && chip("from", "From", Date.to_iso8601(options.date_from)),
      options.date_to && chip("to", "To", Date.to_iso8601(options.date_to)),
      options.project_id &&
        chip("project", "Project", title(records.projects, options.project_id, "Project")),
      options.section_id &&
        chip("section", "Section", title(records.sections, options.section_id, "Section")),
      options.actor && chip("actor", "Actor", account(records, options.actor)),
      options.affected && chip("affected", "Affected", account(records, options.affected)),
      options.operation_id &&
        chip("operation", "Operation", options.operation_id)
    ]
    |> List.flatten()
    |> Enum.reject(&(&1 in [nil, false]))
  end

  defp chip(filter, name, text, value \\ "") do
    label = "#{name}: #{text}"

    %{
      filter: filter,
      value: to_string(value),
      label: label,
      remove_label: "Remove filter #{label}"
    }
  end

  defp title(records, id, kind) do
    case Map.get(records, id) do
      %{title: title} when is_binary(title) -> title
      _ -> "#{kind} ##{id}"
    end
  end

  defp account(records, {:user, id}), do: name(Map.get(records.users, id), "User ##{id}")
  defp account(records, {:author, id}), do: name(Map.get(records.authors, id), "Author ##{id}")

  defp name(%{name: name}, _fallback) when is_binary(name) and name != "", do: name
  defp name(%{email: email}, _fallback) when is_binary(email) and email != "", do: email
  defp name(_record, fallback), do: fallback
end
