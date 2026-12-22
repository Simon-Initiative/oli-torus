defmodule Oli.Auditing.Browse.Display do
  @moduledoc """
  Loads the current records that a page of Audit Log events refers to, for links and for
  telling a deleted record from a live one.

  One query per kind (users, authors, projects, sections), only for the IDs on the page, and
  skipped when there are none. Each reads only the columns the page shows: the ID, name, and
  email of an account; the ID, title, slug, and status of a project or section. Whole records
  would keep password hashes and large settings in the LiveView's memory for nothing.

  ## Resource titles

  A resource title is looked up only when the event does not carry it
  (`event_resource_label/1`): the entity snapshot of a resource event, or a reference label, is
  the title as it was when the event happened. The rest are read in this order:

    * from `Oli.Delivery.Sections.SectionResourceDepot`, only for sections it already holds;
    * from `section_resources`, in one query by `(section_id, resource_id)` through its unique
      index.

  The depot is never asked to load a section here. Its first read of a section takes a
  cluster-wide lock, locks the section row and may migrate the section's projection, then
  keeps every page, container, and objective of the section in memory; nothing evicts it
  later. The depot is meant to serve active sections, and its warmer preloads only the
  sections with recent learner activity. The Audit Log reaches any section in the history,
  including those of past terms, so loading them for a title would fill memory with sections
  nobody is using, and make a read-only admin page lock and write section rows.

  Resources of events without a section have no title here.
  """

  import Ecto.Query, warn: false

  alias Oli.Accounts.{Author, User}
  alias Oli.Auditing.LogEvent
  alias Oli.Authoring.Course.Project
  alias Oli.Delivery.Sections.{Section, SectionResource, SectionResourceDepot}
  alias Oli.Repo

  @typedoc "A user or author: what the page shows of it."
  @type account :: %{id: pos_integer(), name: String.t() | nil, email: String.t() | nil}

  @typedoc "A project or section: what the page shows of it."
  @type scope :: %{
          id: pos_integer(),
          title: String.t() | nil,
          slug: String.t(),
          status: atom()
        }

  @typedoc "The records named by the filters, keyed by ID."
  @type records :: %{
          users: %{optional(pos_integer()) => account()},
          authors: %{optional(pos_integer()) => account()},
          projects: %{optional(pos_integer()) => scope()},
          sections: %{optional(pos_integer()) => scope()}
        }

  @type t :: %{
          users: %{optional(pos_integer()) => account()},
          authors: %{optional(pos_integer()) => account()},
          projects: %{optional(pos_integer()) => scope()},
          sections: %{optional(pos_integer()) => scope()},
          resource_titles: %{optional({pos_integer(), pos_integer()}) => String.t()}
        }

  @resource_types ~w(resource container objective page)

  @doc """
  Returns the live records referenced by `events`, keyed by ID. Resource titles are keyed by
  `{section_id, resource_id}`.
  """
  @spec load([LogEvent.t()]) :: t()
  def load(events) when is_list(events) do
    %{
      users: accounts(User, ids(events, [:user_id, :affected_user_id])),
      authors: accounts(Author, ids(events, [:author_id, :affected_author_id])),
      projects: scopes(Project, ids(events, [:project_id])),
      sections: scopes(Section, ids(events, [:section_id])),
      resource_titles: resource_titles(events)
    }
  end

  @doc """
  Returns the live records named by the project, section, actor, and affected filters of
  `options`, keyed by ID like `load/1`, for labeling the applied filters.
  """
  @spec filter_records(Oli.Auditing.BrowseOptions.t()) :: records()
  def filter_records(options) do
    accounts = Enum.reject([options.actor, options.affected], &is_nil/1)

    %{
      users: accounts(User, for({:user, id} <- accounts, uniq: true, do: id)),
      authors: accounts(Author, for({:author, id} <- accounts, uniq: true, do: id)),
      projects: scopes(Project, List.wrap(options.project_id)),
      sections: scopes(Section, List.wrap(options.section_id))
    }
  end

  @doc """
  Returns the resource name the event carries, or nil when it carries none: the title, label,
  or slug of its entity snapshot when the entity is the event's resource, else the label of a
  reference to it. These are the names as they were when the event happened, so the resource
  is looked up only when this is nil.
  """
  @spec event_resource_label(LogEvent.t()) :: String.t() | nil
  def event_resource_label(%LogEvent{resource_id: nil}), do: nil

  def event_resource_label(%LogEvent{resource_id: resource_id} = event) do
    id = to_string(resource_id)
    snapshot_label(event, id) || ref_label(event.refs, id)
  end

  defp snapshot_label(%LogEvent{entity_type: type, entity_id: id, entity_snapshot: snapshot}, id)
       when is_atom(type) and not is_nil(type) do
    case Atom.to_string(type) in @resource_types do
      true -> text(snapshot, "title") || text(snapshot, "label") || text(snapshot, "slug")
      false -> nil
    end
  end

  defp snapshot_label(_event, _id), do: nil

  defp ref_label(refs, id) when is_list(refs) do
    Enum.find_value(refs, fn ref ->
      (ref["type"] in @resource_types and to_string(ref["id"]) == id) && text(ref, "label")
    end)
  end

  defp ref_label(_refs, _id), do: nil

  defp text(map, key) when is_map(map) do
    case Map.get(map, key) do
      value when is_binary(value) and value != "" -> value
      _ -> nil
    end
  end

  defp text(_map, _key), do: nil

  defp ids(events, fields) do
    for event <- events,
        field <- fields,
        id = Map.fetch!(event, field),
        !is_nil(id),
        uniq: true,
        do: id
  end

  defp accounts(_schema, []), do: %{}

  defp accounts(schema, ids) do
    from(r in schema, where: r.id in ^ids, select: %{id: r.id, name: r.name, email: r.email})
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  defp scopes(_schema, []), do: %{}

  defp scopes(schema, ids) do
    from(r in schema,
      where: r.id in ^ids,
      select: %{id: r.id, title: r.title, slug: r.slug, status: r.status}
    )
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  defp resource_titles(events) do
    wanted =
      for event <- events,
          event.section_id && event.resource_id,
          is_nil(event_resource_label(event)),
          uniq: true,
          do: {event.section_id, event.resource_id}

    {cached, missing} = from_depot(wanted)
    Map.merge(cached, from_database(missing))
  end

  # The depot holds only pages, containers, and objectives; other resources, and sections it
  # does not hold, fall through to the database.
  defp from_depot(wanted) do
    cached =
      wanted
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.flat_map(fn {section_id, resource_ids} ->
        case SectionResourceDepot.get_cached_resources_by_ids(section_id, resource_ids) do
          {:ok, section_resources} ->
            Enum.map(section_resources, &{{section_id, &1.resource_id}, &1.title})

          :not_cached ->
            []
        end
      end)
      |> Map.new()

    {cached, Enum.reject(wanted, &Map.has_key?(cached, &1))}
  end

  defp from_database([]), do: %{}

  defp from_database(pairs) do
    {section_ids, resource_ids} = Enum.unzip(pairs)

    from(sr in SectionResource,
      join:
        k in fragment(
          "SELECT * FROM unnest(?::bigint[], ?::bigint[]) AS k(section_id, resource_id)",
          ^section_ids,
          ^resource_ids
        ),
      on: sr.section_id == k.section_id and sr.resource_id == k.resource_id,
      select: {{sr.section_id, sr.resource_id}, sr.title}
    )
    |> Repo.all()
    |> Map.new()
  end
end
