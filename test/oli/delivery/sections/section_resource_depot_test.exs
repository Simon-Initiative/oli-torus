defmodule Oli.Delivery.Sections.SectionResourceDepotTest do
  use Oli.DataCase

  import Ecto.Query
  import Oli.Factory

  alias Oli.Delivery.Depot
  alias Oli.Delivery.Hierarchy.HierarchyNode
  alias Oli.Delivery.Hierarchy
  alias Oli.Resources.Numbering
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Section
  alias Oli.Delivery.Sections.SectionResource
  alias Oli.Delivery.Sections.SectionResourceDepot
  alias Oli.Delivery.Sections.Scheduling
  alias Oli.Resources.ResourceType

  @depot_desc SectionResourceDepot.depot_desc()

  describe "get_full_hierarchy" do
    setup [:create_project]

    test "projects embedded schedule dates without changing cached or default resources", %{
      section: section,
      module_1_revision: module,
      page_1_revision: lesson,
      page_2_revision: assignment
    } do
      end_date = ~U[2027-06-01 00:00:00Z]

      for {revision, scheduling_type, start_date} <- [
            {module, :read_by, ~U[2027-01-01 00:00:00Z]},
            {lesson, :read_by, nil},
            {assignment, :due_by, ~U[2027-05-01 00:00:00Z]}
          ] do
        resource = Sections.get_section_resource(section.id, revision.resource_id)

        assert {:ok, _} =
                 resource
                 |> SectionResource.changeset(%{
                   removed_from_schedule: true,
                   scheduling_type: scheduling_type,
                   start_date: start_date,
                   end_date: end_date
                 })
                 |> Oli.Repo.update()
      end

      projected =
        SectionResourceDepot.get_full_hierarchy(
          section,
          [hidden: false],
          &Scheduling.for_display/1
        )

      default = SectionResourceDepot.get_full_hierarchy(section, hidden: false)

      for revision <- [module, lesson, assignment] do
        node =
          Hierarchy.find_in_hierarchy(projected, &(&1["resource_id"] == revision.resource_id))

        default_node =
          Hierarchy.find_in_hierarchy(default, &(&1["resource_id"] == revision.resource_id))

        cached = SectionResourceDepot.get_section_resource(section.id, revision.resource_id)

        assert default_node["section_resource"] == cached
        assert cached.end_date == end_date
        assert Repo.get!(SectionResource, cached.id).end_date == end_date
        assert node["numbering"] == default_node["numbering"]
        assert node["display_numbering"] == default_node["display_numbering"]

        case revision.resource_id == assignment.resource_id do
          true ->
            assert node["section_resource"].start_date == cached.start_date
            assert node["section_resource"].end_date == end_date

          false ->
            assert node["section_resource"].start_date == nil
            assert node["section_resource"].end_date == nil
        end
      end
    end

    test "gets hierarchy and triggers Depot", ctx do
      %{
        section: %{id: section_id} = section,
        container_revision: container_revision,
        module_1_revision: module_1_revision,
        page_1_revision: page_1_revision,
        page_2_revision: page_2_revision,
        hidden_page_revision: hidden_page_revision
      } = ctx

      container_revision_id = container_revision.id
      module_1_revision_id = module_1_revision.id
      page_1_revision_id = page_1_revision.id
      page_2_revision_id = page_2_revision.id
      hidden_page_revision_id = hidden_page_revision.id

      assert %{
               "id" => ^container_revision_id,
               "is_root?" => true,
               "numbering" => %{"index" => 1, "level" => 0},
               "children" => [
                 %{
                   "id" => ^module_1_revision_id,
                   "is_root?" => false,
                   "numbering" => %{"index" => 1, "level" => 1},
                   "children" => [
                     %{
                       "id" => ^page_1_revision_id,
                       "is_root?" => false,
                       "numbering" => %{"index" => 1, "level" => 2},
                       "children" => []
                     },
                     %{
                       "id" => ^page_2_revision_id,
                       "is_root?" => false,
                       "numbering" => %{"index" => 2, "level" => 2},
                       "children" => []
                     },
                     %{
                       "id" => ^hidden_page_revision_id,
                       "is_root?" => false,
                       "numbering" => %{"index" => 3, "level" => 2},
                       "children" => []
                     }
                   ]
                 }
               ]
             } =
               SectionResourceDepot.get_full_hierarchy(section)

      # Test Depot
      test_depot(section_id)
    end

    test "gets full hierarchy considering extra query conditions (like excluding hidden pages)",
         ctx do
      %{
        section: %{id: section_id} = section,
        container_revision: container_revision,
        module_1_revision: module_1_revision,
        page_1_revision: page_1_revision,
        page_2_revision: page_2_revision
      } = ctx

      container_revision_id = container_revision.id
      module_1_revision_id = module_1_revision.id
      page_1_revision_id = page_1_revision.id
      page_2_revision_id = page_2_revision.id

      assert %{
               "id" => ^container_revision_id,
               "is_root?" => true,
               "numbering" => %{"index" => 1, "level" => 0},
               "children" => [
                 %{
                   "id" => ^module_1_revision_id,
                   "is_root?" => false,
                   "numbering" => %{"index" => 1, "level" => 1},
                   "children" => [
                     %{
                       "id" => ^page_1_revision_id,
                       "is_root?" => false,
                       "numbering" => %{"index" => 1, "level" => 2},
                       "children" => []
                     },
                     %{
                       "id" => ^page_2_revision_id,
                       "is_root?" => false,
                       "numbering" => %{"index" => 2, "level" => 2},
                       "children" => []
                     }
                   ]
                 }
               ]
             } =
               SectionResourceDepot.get_full_hierarchy(section, hidden: false)

      # Test Depot
      test_depot(section_id)
    end
  end

  describe "get_delivery_resolver_full_hierarchy/1" do
    setup [:create_project]

    test "retrieves the full hierarchy of section resources for a given section", ctx do
      %{
        section: %{id: section_id} = section,
        container_revision: container_revision,
        module_1_revision: module_1_revision,
        page_1_revision: page_1_revision,
        page_2_revision: page_2_revision,
        hidden_page_revision: hidden_page_revision
      } = ctx

      container_revision_id = container_revision.id
      module_1_revision_id = module_1_revision.id
      page_1_revision_id = page_1_revision.id
      page_2_revision_id = page_2_revision.id
      hidden_page_revision_id = hidden_page_revision.id

      revision_ids =
        [
          container_revision_id,
          module_1_revision_id,
          page_1_revision_id,
          page_2_revision_id,
          hidden_page_revision_id
        ]

      [container_sr_id, module_1_sr_id, page_1_sr_id, page_2_sr_id, hidden_page_sr_id] =
        from(sr in SectionResource,
          join: r in Oli.Resources.Revision,
          on: r.resource_id == sr.resource_id,
          where: r.id in ^revision_ids,
          select: {r.id, sr.id}
        )
        |> Repo.all()
        |> Enum.reduce([nil, nil, nil, nil, nil], fn {r_id, sr_id}, acc ->
          index = Enum.find_index(revision_ids, fn revision_id -> revision_id == r_id end)
          List.replace_at(acc, index, sr_id)
        end)

      assert %HierarchyNode{
               numbering: %Numbering{level: 0, index: 1},
               section_resource: %SectionResource{id: ^container_sr_id},
               children: [
                 %HierarchyNode{
                   numbering: %Numbering{level: 1, index: 1},
                   section_resource: %SectionResource{id: ^module_1_sr_id},
                   children: [
                     %HierarchyNode{
                       numbering: %Numbering{level: 2, index: 1},
                       children: [],
                       section_resource: %SectionResource{id: ^page_1_sr_id}
                     },
                     %HierarchyNode{
                       numbering: %Numbering{level: 2, index: 2},
                       children: [],
                       section_resource: %SectionResource{id: ^page_2_sr_id}
                     },
                     %HierarchyNode{
                       numbering: %Numbering{level: 2, index: 3},
                       children: [],
                       section_resource: %SectionResource{id: ^hidden_page_sr_id}
                     }
                   ]
                 }
               ]
             } =
               SectionResourceDepot.get_delivery_resolver_full_hierarchy(section)

      # Test Depot
      test_depot(section_id)
    end
  end

  describe "graded_pages/2" do
    setup [:create_project]

    test "returns a list of SectionResource records for all graded pages for a given section",
         ctx do
      %{
        section: %{id: section_id} = _section,
        page_2_revision: page_2_revision
      } = ctx

      graded_page_resource_id = page_2_revision.resource_id

      graded_page_sr_id =
        from(sr in SectionResource,
          where: sr.resource_id == ^graded_page_resource_id,
          select: sr.id
        )
        |> Repo.one()

      assert [%Oli.Delivery.Sections.SectionResource{id: ^graded_page_sr_id}] =
               SectionResourceDepot.graded_pages(section_id)

      # Test Depot
      test_depot(section_id)
    end
  end

  describe "retrieve_schedule/2" do
    setup [:create_project]

    test "access the SectionResource records pertaining to the course schedule for pages", ctx do
      %{
        section: %{id: section_id} = _section,
        page_1_revision: page_1_revision,
        page_2_revision: page_2_revision,
        hidden_page_revision: hidden_page_revision
      } = ctx

      revision_ids = [page_1_revision.id, page_2_revision.id, hidden_page_revision.id]
      page_sr_ids = get_section_resource_ids(revision_ids)

      assert [%SectionResource{id: sr_1}, %SectionResource{id: sr_2}, %SectionResource{id: sr_3}] =
               SectionResourceDepot.retrieve_schedule(section_id, :pages)

      assert Enum.all?([sr_1, sr_2, sr_3], &(&1 in page_sr_ids))

      # Test Depot
      test_depot(section_id)
    end

    test "access the SectionResource records pertaining to the course schedule for containers",
         ctx do
      %{
        section: %{id: section_id} = _section,
        container_revision: container_revision,
        module_1_revision: module_1_revision
      } = ctx

      revision_ids = [container_revision.id, module_1_revision.id]
      container_sr_ids = get_section_resource_ids(revision_ids)

      assert [%SectionResource{id: sr_1}, %SectionResource{id: sr_2}] =
               SectionResourceDepot.retrieve_schedule(section_id, :containers)

      assert Enum.all?([sr_1, sr_2], &(&1 in container_sr_ids))

      # Test Depot
      test_depot(section_id)
    end
  end

  describe "get_lessons/2" do
    setup [:create_project]

    test "returns a list of SectionResource pages (graded + ungraded)", ctx do
      %{
        section: %{id: section_id} = _section,
        page_1_revision: page_1_revision,
        page_2_revision: page_2_revision
      } = ctx

      revision_ids = [page_1_revision.id, page_2_revision.id]
      page_sr_ids = get_section_resource_ids(revision_ids)

      assert [%SectionResource{id: sr_1}, %SectionResource{id: sr_2}] =
               SectionResourceDepot.get_lessons(section_id)

      assert Enum.all?([sr_1, sr_2], &(&1 in page_sr_ids))

      # Test Depot
      test_depot(section_id)
    end

    test "returns a list of SectionResource pages only graded", ctx do
      %{
        section: %{id: section_id} = _section,
        page_1_revision: page_1_revision,
        page_2_revision: page_2_revision
      } = ctx

      revision_ids = [page_1_revision.id, page_2_revision.id]
      page_sr_ids = get_section_resource_ids(revision_ids)

      assert [%SectionResource{id: sr_graded_page}] =
               SectionResourceDepot.get_lessons(section_id, true)

      assert Enum.all?([sr_graded_page], &(&1 in page_sr_ids))

      # Test Depot
      test_depot(section_id)
    end

    test "returns a list of SectionResource pages from page ids", ctx do
      %{
        section: %{id: section_id} = _section,
        page_1_revision: page_1_revision,
        page_2_revision: page_2_revision
      } = ctx

      revision_ids = [page_1_revision.id, page_2_revision.id]
      page_sr_ids = get_section_resource_ids(revision_ids)
      resource_ids = [page_1_revision.resource_id, page_2_revision.resource_id]

      [%SectionResource{id: id1}, %SectionResource{id: id2}] =
        SectionResourceDepot.get_pages(section_id, resource_ids)

      assert Enum.all?([id1, id2], &(&1 in page_sr_ids))

      assert Enum.empty?(SectionResourceDepot.get_pages(section_id, []))

      # Test Depot
      test_depot(section_id)
    end
  end

  describe "get_cached_resources_by_ids/2" do
    setup [:create_project]

    test "reads a section this node holds and never loads one", %{
      section: %{id: section_id},
      page_1_revision: page_1_revision
    } do
      resource_ids = [page_1_revision.resource_id]

      assert SectionResourceDepot.get_cached_resources_by_ids(section_id, resource_ids) ==
               :not_cached

      refute Depot.table_exists?(@depot_desc, section_id)

      SectionResourceDepot.get_resources_by_ids(section_id, resource_ids)

      assert {:ok, [%SectionResource{resource_id: resource_id}]} =
               SectionResourceDepot.get_cached_resources_by_ids(section_id, resource_ids)

      assert resource_id == page_1_revision.resource_id
    end

    test "reads each requested resource of a held section, skipping unknown IDs", %{
      section: %{id: section_id},
      page_1_revision: page_1,
      page_2_revision: page_2,
      module_1_revision: module_1
    } do
      SectionResourceDepot.get_resources_by_ids(section_id, [page_1.resource_id])
      wanted = [page_1.resource_id, page_2.resource_id, module_1.resource_id, page_1.resource_id]

      assert {:ok, found} =
               SectionResourceDepot.get_cached_resources_by_ids(section_id, wanted ++ [-1])

      assert found |> Enum.map(& &1.resource_id) |> Enum.sort() ==
               Enum.sort([page_1.resource_id, page_2.resource_id, module_1.resource_id])
    end

    test "checking a section that is not cached creates no atom" do
      section_id = System.unique_integer([:positive]) + 900_000_000
      name = "#{@depot_desc.table_name_prefix}_#{section_id}"

      assert SectionResourceDepot.get_cached_resources_by_ids(section_id, [1]) == :not_cached
      assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
    end
  end

  describe "get_section_resources_by_type_ids/2" do
    setup [:create_project]

    test "returns a list of SectionResource record filter type ids", ctx do
      %{section: %{id: section_id} = _section} = ctx

      page_type_id = Oli.Resources.ResourceType.id_for_page()
      container_type_id = Oli.Resources.ResourceType.id_for_container()

      assert SectionResourceDepot.get_section_resources_by_type_ids(
               section_id,
               [page_type_id]
             )
             |> Enum.count() == 3

      assert SectionResourceDepot.get_section_resources_by_type_ids(
               section_id,
               [container_type_id]
             )
             |> Enum.count() == 2

      assert SectionResourceDepot.get_section_resources_by_type_ids(
               section_id,
               [page_type_id, container_type_id]
             )
             |> Enum.count() == 5
    end
  end

  describe "fetch_recently_active_sections/0" do
    setup [
      :remove_depot_warmer_days_lookback_env_on_exit,
      :setup_for_fetch_recently_active_sections
    ]

    test "checks days_back", ctx do
      %{section_1_id: section_1_id, section_2_id: section_2_id, section_3_id: section_3_id} = ctx
      setup_depot_warmer_days_lookback_env("5")
      setup_depot_warmer_max_number_of_entries_env("10")

      active_sections = SectionResourceDepot.fetch_recently_active_sections()

      assert length(active_sections) == 2
      assert Enum.all?(active_sections, fn ac -> ac in [section_1_id, section_2_id] end)
      assert section_3_id not in active_sections
    end

    test "checks when max_entries is equal to 0" do
      setup_depot_warmer_days_lookback_env("5")
      setup_depot_warmer_max_number_of_entries_env("0")

      active_sections = SectionResourceDepot.fetch_recently_active_sections()

      assert length(active_sections) == 0
    end

    test "checks limit is apply when max_entries is defined", ctx do
      %{section_1_id: section_1_id} = ctx
      setup_depot_warmer_days_lookback_env("5")
      setup_depot_warmer_max_number_of_entries_env("1")

      assert [^section_1_id] = SectionResourceDepot.fetch_recently_active_sections()
    end
  end

  describe "containers/1 and /2" do
    setup [:create_project]

    test "returns all containers for a given section", ctx do
      %{
        section: %{id: section_id} = _section,
        container_revision: container_revision,
        module_1_revision: module_1_revision
      } = ctx

      revision_ids = [container_revision.id, module_1_revision.id]
      container_sr_ids = get_section_resource_ids(revision_ids)

      assert [%SectionResource{id: sr_1}, %SectionResource{id: sr_2}] =
               SectionResourceDepot.containers(section_id)

      assert Enum.all?([sr_1, sr_2], &(&1 in container_sr_ids))
    end

    test "returns all containers for a given section with a specific list of numbering levels",
         ctx do
      %{
        section: %{id: section_id} = _section,
        module_1_revision: module_1_revision
      } = ctx

      assert [%SectionResource{revision_id: revision_id}] =
               SectionResourceDepot.containers(section_id, numbering_level: {:in, [1, 2]})

      assert revision_id == module_1_revision.id
    end
  end

  describe "objectives/1 and /2" do
    setup [:create_section_with_objectives]

    test "returns all objectives for a given section", %{
      section: %{id: section_id},
      objective_revision: objective_revision,
      sub_objective_revision: sub_objective_revision
    } do
      revision_ids = [objective_revision.id, sub_objective_revision.id]
      objective_sr_ids = get_section_resource_ids(revision_ids)

      assert [%SectionResource{id: sr_1}, %SectionResource{id: sr_2}] =
               SectionResourceDepot.objectives(section_id)

      assert Enum.all?([sr_1, sr_2], &(&1 in objective_sr_ids))
    end

    test "returns objectives for a given section with additional query conditions", %{
      section: %{id: section_id},
      objective_revision: objective_revision,
      sub_objective_revision: sub_objective_revision
    } do
      # Hide the sub-objective
      sub_objective_sr =
        Sections.get_section_resource(section_id, sub_objective_revision.resource_id)

      put_section_resource_fields(sub_objective_sr, %{hidden: true})

      assert [%SectionResource{revision_id: revision_id}] =
               SectionResourceDepot.objectives(section_id, hidden: false)

      assert revision_id == objective_revision.id
    end
  end

  defp setup_depot_warmer_max_number_of_entries_env(max_entries) do
    Application.put_env(:oli, :depot_warmer_max_number_of_entries, max_entries)
  end

  defp setup_depot_warmer_days_lookback_env(days) do
    Application.put_env(:oli, :depot_warmer_days_lookback, days)
  end

  defp remove_depot_warmer_days_lookback_env_on_exit(_) do
    on_exit(fn -> Application.put_env(:oli, :depot_warmer_days_lookback, nil) end)
    on_exit(fn -> Application.put_env(:oli, :depot_warmer_max_number_of_entries, nil) end)
  end

  defp setup_for_fetch_recently_active_sections(_) do
    now = DateTime.utc_now()
    yesterday = DateTime.add(now, -1, :day)
    six_days_ago = DateTime.add(now, -6, :day)

    %{id: section_1_id} = section_1 = insert(:section)
    %{id: section_2_id} = section_2 = insert(:section)
    %{id: section_3_id} = section_3 = insert(:section)

    page_type_id = Oli.Resources.ResourceType.id_for_page()

    insert(:section_resource, section: section_1, resource_type_id: page_type_id)
    insert(:section_resource, section: section_2, resource_type_id: page_type_id)
    insert(:section_resource, section: section_3, resource_type_id: page_type_id)

    insert(:resource_access, section: section_1, updated_at: now)
    insert(:resource_access, section: section_2, updated_at: yesterday)
    insert(:resource_access, section: section_3, updated_at: six_days_ago)

    SectionResourceDepot.process_table_creation(section_1_id)
    SectionResourceDepot.process_table_creation(section_2_id)
    SectionResourceDepot.process_table_creation(section_3_id)
    %{section_1_id: section_1_id, section_2_id: section_2_id, section_3_id: section_3_id}
  end

  defp get_section_resource_ids(revision_ids) do
    from(sr in SectionResource,
      join: r in Oli.Resources.Revision,
      on: r.resource_id == sr.resource_id,
      where: r.id in ^revision_ids,
      select: sr.id
    )
    |> Repo.all()
  end

  defp test_depot(section_id) do
    resource_ids =
      from(s in Section,
        where: s.id == ^section_id,
        join: sr in assoc(s, :section_resources),
        select: sr.resource_id
      )
      |> Repo.all()

    assert Depot.count(@depot_desc, section_id) == 5

    for resource_id <- resource_ids do
      assert Depot.get(@depot_desc, section_id, resource_id)
    end
  end

  defp create_project(_) do
    # Revisions tree
    page_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        title: "Page 1"
      )

    # Graded page
    page_2_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        title: "Page 2",
        graded: true
      )

    # Hidden page
    hidden_page_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        title: "Hidden Page"
      )

    module_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_container(),
        children: [
          page_1_revision.resource_id,
          page_2_revision.resource_id,
          hidden_page_revision.resource_id
        ],
        title: "Module 1"
      )

    # Root container
    container_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_container(),
        title: "Root Container",
        children: [module_1_revision.resource_id]
      )

    instructor = insert(:user)
    project = insert(:project, authors: [instructor.author])

    all_revisions = [
      container_revision,
      module_1_revision,
      page_1_revision,
      page_2_revision,
      hidden_page_revision
    ]

    # Asociate resources to project
    Enum.each(all_revisions, fn revision ->
      insert(:project_resource, %{
        project_id: project.id,
        resource_id: revision.resource_id
      })
    end)

    # Publish project
    publication =
      insert(:publication, %{project: project, root_resource_id: container_revision.resource_id})

    # Publish resources
    Enum.each(all_revisions, fn revision ->
      insert(:published_resource, %{
        publication: publication,
        resource: revision.resource,
        revision: revision,
        author: instructor.author
      })
    end)

    # Create section
    section = insert(:section, base_project: project, title: "The Project")

    # Create section-resources
    {:ok, section} = Sections.create_section_resources(section, publication)

    # Set page as hidden
    section_resource = Sections.get_section_resource(section.id, hidden_page_revision.resource_id)
    put_section_resource_fields(section_resource, %{hidden: true})

    %{
      section: section,
      container_revision: container_revision,
      module_1_revision: module_1_revision,
      page_1_revision: page_1_revision,
      page_2_revision: page_2_revision,
      hidden_page_revision: hidden_page_revision
    }
  end

  defp create_section_with_objectives(_) do
    # Create objective revisions
    objective_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Main Objective"
      )

    sub_objective_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Sub Objective"
      )

    # Create a simple page to contain the objectives
    page_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        title: "Page with Objectives"
      )

    # Root container
    container_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_container(),
        title: "Root Container",
        children: [page_revision.resource_id]
      )

    instructor = insert(:user)
    project = insert(:project, authors: [instructor.author])

    all_revisions = [
      container_revision,
      page_revision,
      objective_revision,
      sub_objective_revision
    ]

    # Associate resources to project
    Enum.each(all_revisions, fn revision ->
      insert(:project_resource, %{
        project_id: project.id,
        resource_id: revision.resource_id
      })
    end)

    # Publish project
    publication =
      insert(:publication, %{project: project, root_resource_id: container_revision.resource_id})

    # Publish resources
    Enum.each(all_revisions, fn revision ->
      insert(:published_resource, %{
        publication: publication,
        resource: revision.resource,
        revision: revision,
        author: instructor.author
      })
    end)

    # Create section
    section = insert(:section, base_project: project, title: "The Project")

    # Create section-resources
    {:ok, section} = Sections.create_section_resources(section, publication)

    %{
      section: section,
      objective_revision: objective_revision,
      sub_objective_revision: sub_objective_revision,
      page_revision: page_revision,
      container_revision: container_revision
    }
  end
end
