defmodule Oli.Delivery.Sections.SectionResourceDepot do
  @moduledoc """
  This module provides a data store for cached section resource records.

  It largely delegates to the more generic Depot module, but layers on top of
  it SectionResource specific logic. In this manner, we can have client
  code use the SectionResourceDepot module without needing to know the underlying
  implementation details (such as the Depot query syntax).

  Any client code that is making changes to SectionResource records must
  be calling the DepotCoordinator module to ensure that (potentially distributed)
  caches are invalidated.  This module is only for reading data.

  Note: only containers, pages and objectives are included in the SectionResourceCache at the moment. There just wasn't a need yet to include activities and tags or any other resource type.
  """

  import Ecto.Query
  alias Oli.Delivery.Attempts.Core.ResourceAccess
  alias Oli.Delivery.Depot
  alias Oli.Delivery.Depot.DepotDesc
  alias Oli.Delivery.Sections.Section
  alias Oli.Delivery.Sections.SectionResource
  alias Oli.Delivery.Sections.SectionResourceMigration
  alias Oli.Repo

  @depot_desc %DepotDesc{
    name: "SectionResource",
    schema: SectionResource,
    table_name_prefix: :section_resources,
    key_field: :resource_id,
    table_id_field: :section_id
  }

  def depot_desc(), do: @depot_desc

  @doc """
  Retrieve the full hierarchy of section resources for a given section.

  Useful for generating a full hierarchy of section resources for a section,
  in places where code had been calling Oli.Delivery.Hierarchy.full_hierarchy
  directly.

  An optional keyword list can be passed to extend the filtering conditions.
  An optional mapper projects embedded section resources during hierarchy node
  construction, without changing the cached records. By default, records are
  embedded unchanged.

  Example:
    SectionResourceDepot.get_full_hierarchy(some_section_id, [hidden: false])
  """
  def get_full_hierarchy(
        %Section{} = section,
        additional_query_conditions \\ [],
        section_resource_mapper \\ &Function.identity/1
      ) do
    depot_coordinator().init_if_necessary(@depot_desc, section.id, __MODULE__)

    page = Oli.Resources.ResourceType.id_for_page()
    container = Oli.Resources.ResourceType.id_for_container()

    query_conditions =
      Keyword.merge([{:resource_type_id, {:in, [page, container]}}], additional_query_conditions)

    srs = Depot.query(@depot_desc, section.id, query_conditions)
    Oli.Delivery.Hierarchy.full_hierarchy(section, srs, section_resource_mapper)
  end

  @doc """
  Retrieve the full hierarchy of section resources for a given section as would
  the DeliveryResolver.

  Usefull for generating a full hierarchy of section resources for a section,
  in places where code had been calling Oli.Publishing.DeliveryResolver.full_hierarchy
  directly.
  """
  def get_delivery_resolver_full_hierarchy(%Section{} = section) do
    depot_coordinator().init_if_necessary(@depot_desc, section.id, __MODULE__)

    page = Oli.Resources.ResourceType.id_for_page()
    container = Oli.Resources.ResourceType.id_for_container()

    srs = Depot.query(@depot_desc, section.id, [{:resource_type_id, {:in, [page, container]}}])
    Oli.Publishing.DeliveryResolver.full_hierarchy(section, srs)
  end

  @doc """
  Returns a list of SectionResource records for all graded pages for a given section.

  An optional keyword list can be passed to extend the filtering conditions.

  Example:
    SectionResourceDepot.graded_pages(some_section_id, [hidden: false])
  """
  def graded_pages(section_id, additional_query_conditions \\ []) do
    depot_coordinator().init_if_necessary(@depot_desc, section_id, __MODULE__)

    page = Oli.Resources.ResourceType.id_for_page()

    query_conditions =
      Keyword.merge([graded: true, resource_type_id: page], additional_query_conditions)

    Depot.query(
      @depot_desc,
      section_id,
      query_conditions
    )
    |> Enum.sort_by(&{&1.numbering_index, &1.title})
  end

  @doc "Returns whether a section has any graded page configured for secure delivery."
  @spec has_secure_graded_pages?(integer()) :: boolean()
  def has_secure_graded_pages?(section_id) when is_integer(section_id) do
    case depot_coordinator().init_if_necessary(@depot_desc, section_id, __MODULE__) do
      {:ok, _} ->
        Depot.exists?(@depot_desc, section_id,
          graded: true,
          resource_type_id: Oli.Resources.ResourceType.id_for_page(),
          secure_delivery: true
        )

      _ ->
        # A failed cache load must not disable the authorization boundary.
        true
    end
  end

  @doc """
  Returns a list of SectionResource records for all containers.
  An optional keyword list can be passed to extend the filtering conditions.
  For example, SectionResourceDepot.containers(some_section_id, numbering_level: {:in, [1, 2]}) will
  return all units and moduled for the given section.
  """
  def containers(section_id, additional_conditions \\ []) do
    depot_coordinator().init_if_necessary(@depot_desc, section_id, __MODULE__)

    conditions =
      Keyword.merge(
        [resource_type_id: Oli.Resources.ResourceType.id_for_container()],
        additional_conditions
      )

    Depot.query(@depot_desc, section_id, conditions)
    |> Enum.sort_by(& &1.numbering_index)
  end

  @doc """
  Return the SectionResource records for a given section and a list of page ids.
  """
  def get_pages(section_id, page_ids) do
    depot_coordinator().init_if_necessary(@depot_desc, section_id, __MODULE__)

    query_conditions = {:resource_id, {:in, page_ids}}

    Depot.query(
      @depot_desc,
      section_id,
      query_conditions
    )
    |> Enum.sort_by(& &1.numbering_index)
  end

  @doc """
  Returns the SectionResource records for a section and a list of resource ids only when this
  node already holds the section, without loading it.

  `:not_cached` means the section is not in this node's depot. Unlike
  `get_resources_by_ids/2`, this never loads a section, so occasional readers of arbitrary
  sections (such as the Audit Log) do not keep inactive sections in memory. The resource ID is
  the table's key, so each one is read directly instead of scanning the section.
  """
  @spec get_cached_resources_by_ids(integer(), [integer()]) ::
          {:ok, [%SectionResource{}]} | :not_cached
  def get_cached_resources_by_ids(section_id, resource_ids) do
    # `Depot.table_exists?/2` would create the table's name atom, and atoms are never freed,
    # so checking arbitrary sections uses the existing name only.
    with {:ok, table} <- DepotDesc.existing_table_name(@depot_desc, section_id),
         true <- :ets.info(table) != :undefined do
      {:ok,
       resource_ids
       |> Enum.uniq()
       |> Enum.flat_map(fn id -> List.wrap(Depot.get(@depot_desc, section_id, id)) end)}
    else
      _ -> :not_cached
    end
  rescue
    # The table can be dropped between the check and the read.
    ArgumentError -> :not_cached
  end

  @doc """
  Return the SectionResource records for a given section and a list of resource ids.
  """
  def get_resources_by_ids(section_id, resource_ids) do
    depot_coordinator().init_if_necessary(@depot_desc, section_id, __MODULE__)

    query_conditions = {:resource_id, {:in, resource_ids}}

    Depot.query(
      @depot_desc,
      section_id,
      query_conditions
    )
  end

  @doc """
  Returns a list of SectionResource records for all practice pages for a given section.
  """
  def practice_pages(section_id, additional_query_conditions \\ []) do
    depot_coordinator().init_if_necessary(@depot_desc, section_id, __MODULE__)

    page = Oli.Resources.ResourceType.id_for_page()

    query_conditions =
      Keyword.merge([graded: false, resource_type_id: page], additional_query_conditions)

    Depot.query(
      @depot_desc,
      section_id,
      query_conditions
    )
    |> Enum.sort_by(& &1.numbering_index)
  end

  @doc """
  Returns a list of SectionResource records for all objectives for a given section.
  An optional keyword list can be passed to extend the filtering conditions.

  Example:
    SectionResourceDepot.objectives(some_section_id, [hidden: false])
  """
  def objectives(section_id, additional_query_conditions \\ []) do
    depot_coordinator().init_if_necessary(@depot_desc, section_id, __MODULE__)

    objective_type_id = Oli.Resources.ResourceType.id_for_objective()

    query_conditions =
      Keyword.merge([resource_type_id: objective_type_id], additional_query_conditions)

    Depot.query(@depot_desc, section_id, query_conditions)
  end

  @doc """
  Returns objective SectionResource records with `children` normalized to objective resource ids.

  The versioned SectionResource projection guarantees that stored children are
  SectionResource IDs, including an empty list for leaf objectives.
  """
  def objectives_with_effective_children(section_id, additional_query_conditions \\ []) do
    section_id
    |> objectives(additional_query_conditions)
    |> hydrate_objective_children()
  end

  @doc """
  Returns effective child resource IDs for only the requested objectives.

  Version-two SectionResource children are stored as SectionResource IDs. This
  bounded lookup resolves those references without hydrating every objective in
  the course.
  """
  def objectives_with_effective_children_for(section_id, resource_ids) do
    requested = objectives(section_id, resource_id: {:in, resource_ids})
    child_refs = requested |> Enum.flat_map(&List.wrap(&1.children)) |> Enum.uniq()

    referenced_by_section_resource_id =
      case child_refs do
        [] ->
          []

        ids ->
          objectives(section_id, id: {:in, ids})
      end
      |> Map.new(&{&1.id, &1.resource_id})

    Enum.map(requested, fn section_resource ->
      children =
        section_resource.children
        |> List.wrap()
        |> Enum.map(&Map.get(referenced_by_section_resource_id, &1))

      %{section_resource | children: Enum.reject(children, &is_nil/1)}
    end)
  end

  @doc """
  Access the SectionResource records pertaining to the course schedule.
  """
  def retrieve_schedule(section_id, filter_resource_type \\ false) do
    depot_coordinator().init_if_necessary(@depot_desc, section_id, __MODULE__)

    page_type_id = Oli.Resources.ResourceType.id_for_page()
    container_type_id = Oli.Resources.ResourceType.id_for_container()

    filter_by_resource_type =
      case filter_resource_type do
        :pages ->
          [{:resource_type_id, {:==, page_type_id}}]

        :containers ->
          [{:resource_type_id, {:==, container_type_id}}]

        _ ->
          [{:resource_type_id, {:in, [container_type_id, page_type_id]}}]
      end

    Depot.query(@depot_desc, section_id, filter_by_resource_type)
  end

  @doc """
  Returns a list of SectionResource pages (graded + ungraded) for a given section.
  An optional parameter `graded_only` can be passed to filter only graded pages.
  """
  def get_lessons(section_id, graded_only \\ false) do
    depot_coordinator().init_if_necessary(@depot_desc, section_id, __MODULE__)

    page_type_id = Oli.Resources.ResourceType.id_for_page()

    conditions =
      case graded_only do
        true -> [resource_type_id: page_type_id, graded: true, hidden: false]
        false -> [resource_type_id: page_type_id, hidden: false]
      end

    Depot.query(@depot_desc, section_id, conditions)
  end

  @doc """
  Returns true if the section has any scheduled resources.
  """
  def has_scheduled_resources?(section_id) do
    depot_coordinator().init_if_necessary(@depot_desc, section_id, __MODULE__)

    Depot.exists?(
      @depot_desc,
      section_id,
      [
        [start_date: {:!=, nil}],
        [end_date: {:!=, nil}]
      ]
    )
  end

  @doc """
  Returns a list of SectionResource records filtered by type ids for a given section.
  """
  def get_section_resources_by_type_ids(section_id, type_ids) do
    depot_coordinator().init_if_necessary(@depot_desc, section_id, __MODULE__)
    Depot.query(@depot_desc, section_id, [{:resource_type_id, {:in, type_ids}}])
  end

  @doc """
  Returns all SectionResources needed for proficiency membership after ensuring
  the versioned depot projection is available.
  """
  def proficiency_resources(section_id) do
    type_ids = [
      Oli.Resources.ResourceType.id_for_page(),
      Oli.Resources.ResourceType.id_for_container(),
      Oli.Resources.ResourceType.id_for_objective()
    ]

    with {:ok, _status} <-
           depot_coordinator().init_if_necessary(@depot_desc, section_id, __MODULE__) do
      {:ok, Depot.query(@depot_desc, section_id, resource_type_id: {:in, type_ids})}
    end
  end

  @doc """
  Returns a SectionResource record for a given section and resource id.
  """

  def get_section_resource(section_id, resource_id) do
    depot_coordinator().init_if_necessary(@depot_desc, section_id, __MODULE__)
    Depot.get(@depot_desc, section_id, resource_id)
  end

  @doc """
  Updates a SectionResource record's entry in the (potentially distributed) cache.
  """
  def update_section_resource(section_resource) do
    Oli.Delivery.DepotCoordinator.update_all(@depot_desc, [section_resource])
  end

  @doc """
  Public function responsible for creating the ETS table
  """
  def process_table_creation(section_id) do
    # The version marker, not an empty projection array, proves readiness. Load
    # ETS only after the locked migration transaction has committed successfully.
    with {:ok, _status} <- SectionResourceMigration.ensure_current(section_id) do
      load(section_id)
    end
  end

  defp load(section_id) do
    page = Oli.Resources.ResourceType.id_for_page()
    container = Oli.Resources.ResourceType.id_for_container()
    objective = Oli.Resources.ResourceType.id_for_objective()

    query =
      from sr in SectionResource,
        where: sr.section_id == ^section_id,
        where: sr.resource_type_id in [^page, ^container, ^objective],
        select: sr

    results = Repo.all(query)

    create_table_unless_exists(section_id)
    Depot.clear_and_set(@depot_desc, section_id, results)
  end

  defp create_table_unless_exists(section_id) do
    if Depot.table_exists?(@depot_desc, section_id) do
      :ok
    else
      Depot.create_table(@depot_desc, section_id)
      :ok
    end
  rescue
    ArgumentError -> :ok
  end

  @doc """
  Resolves SectionResource-id children onto resource ids, the hierarchy delivery reads.

  Objectives whose projected children are empty stay empty: the projection clears them on purpose
  when the pinned revision is deleted.
  """
  def hydrate_objective_children(objectives_section_resources) do
    section_resource_id_to_resource_id =
      Enum.reduce(objectives_section_resources, %{}, fn sr, acc ->
        Map.put(acc, sr.id, sr.resource_id)
      end)

    Enum.map(objectives_section_resources, fn sr ->
      children =
        sr.children
        |> List.wrap()
        |> Enum.map(&Map.get(section_resource_id_to_resource_id, &1))
        |> Enum.reject(&is_nil/1)

      %{sr | children: children}
    end)
  end

  def fetch_recently_active_sections() do
    now = DateTime.utc_now()
    days_lookback = DateTime.add(now, -days_lookback(), :day)
    max_number_of_entries = max_number_of_entries()

    if max_number_of_entries == 0 do
      []
    else
      from(ra in ResourceAccess,
        where: ra.updated_at >= ^days_lookback,
        distinct: ra.section_id,
        limit: ^max_number_of_entries,
        order_by: [desc: ra.updated_at],
        select: ra.section_id
      )
      |> Repo.all()
    end
  end

  defp max_number_of_entries() do
    Application.get_env(:oli, :depot_warmer_max_number_of_entries)
    |> String.to_integer()
  end

  defp days_lookback() do
    Application.get_env(:oli, :depot_warmer_days_lookback)
    |> String.to_integer()
  end

  defp depot_coordinator(), do: Application.get_env(:oli, :depot_coordinator)
end
