defmodule Oli.Auditing.Browse.Display do
  @moduledoc """
  Loads the current records that a page of Audit Log events refers to, for links and for
  telling a deleted record from a live one.

  One query per kind (users, authors, projects, sections), only for the IDs on the page, and
  skipped when there are none.

  ## Resource titles

  A resource title is looked up only when the event does not carry it: the entity snapshot of
  a resource event, or a reference label, is the title as it was when the event happened. The
  rest are read in this order:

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

  @type t :: %{
          users: %{pos_integer() => User.t()},
          authors: %{pos_integer() => Author.t()},
          projects: %{pos_integer() => Project.t()},
          sections: %{pos_integer() => Section.t()},
          resource_titles: %{{pos_integer(), pos_integer()} => String.t()}
        }

  @doc """
  Returns the live records referenced by `events`, keyed by ID. Resource titles are keyed by
  `{section_id, resource_id}`.
  """
  @spec load([LogEvent.t()]) :: t()
  def load(events) when is_list(events) do
    %{
      users: by_id(User, ids(events, [:user_id, :affected_user_id])),
      authors: by_id(Author, ids(events, [:author_id, :affected_author_id])),
      projects: by_id(Project, ids(events, [:project_id])),
      sections: by_id(Section, ids(events, [:section_id])),
      resource_titles: resource_titles(events)
    }
  end

  @doc """
  Returns the live records named by the project, section, actor, and affected filters of
  `options`, keyed by ID like `load/1`, for labeling the applied filters.
  """
  @spec filter_records(Oli.Auditing.BrowseOptions.t()) :: map()
  def filter_records(options) do
    accounts = Enum.reject([options.actor, options.affected], &is_nil/1)

    %{
      users: by_id(User, for({:user, id} <- accounts, uniq: true, do: id)),
      authors: by_id(Author, for({:author, id} <- accounts, uniq: true, do: id)),
      projects: by_id(Project, List.wrap(options.project_id)),
      sections: by_id(Section, List.wrap(options.section_id))
    }
  end

  defp ids(events, fields) do
    for event <- events,
        field <- fields,
        id = Map.fetch!(event, field),
        !is_nil(id),
        uniq: true,
        do: id
  end

  defp by_id(_schema, []), do: %{}

  defp by_id(schema, ids) do
    from(r in schema, where: r.id in ^ids)
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  @resource_types ["resource", "container", "objective"]

  defp resource_titles(events) do
    wanted =
      for event <- events,
          event.section_id && event.resource_id,
          !carries_title?(event),
          uniq: true,
          do: {event.section_id, event.resource_id}

    {cached, missing} = from_depot(wanted)
    Map.merge(cached, from_database(missing))
  end

  # The entity snapshot or a reference label already names the resource.
  defp carries_title?(%{resource_id: resource_id} = event) do
    id = to_string(resource_id)

    entity_title? =
      Atom.to_string(event.entity_type || :none) in @resource_types and
        event.entity_id == id and is_binary((event.entity_snapshot || %{})["title"])

    entity_title? or
      Enum.any?(event.refs || [], fn ref ->
        ref["type"] in @resource_types and to_string(ref["id"]) == id and
          is_binary(ref["label"])
      end)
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
