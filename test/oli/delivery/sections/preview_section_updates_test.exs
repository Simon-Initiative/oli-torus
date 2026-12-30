defmodule Oli.Delivery.Sections.PreviewSectionUpdatesTest do
  @moduledoc """
  Validates that publication updates apply the complete hierarchy to a project's
  Full Course Preview section (`type: :preview`): after each update the preview section
  must match a section built from scratch from the same publication.
  """
  use Oli.DataCase

  import Ecto.Query, warn: false

  alias Oli.Delivery.Sections

  alias Oli.Delivery.Sections.{
    ContainedPage,
    PostProcessing,
    Section,
    SectionResource,
    SectionResourceMigration
  }

  alias Oli.Delivery.PreviousNextIndex
  alias Oli.Publishing
  alias Oli.Publishing.{AuthoringResolver, DeliveryResolver}
  alias Oli.Repo
  alias Oli.Seeder

  describe "publication updates on a preview section" do
    setup do
      Seeder.base_project_with_resource2()
    end

    @tag capture_log: true
    test "apply additions, moves and removals of containers and pages", %{
      author: author,
      project: project,
      container: %{resource: root, revision: root_rev},
      page1: page1,
      page2: page2,
      revision2: revision2
    } do
      {:ok, pub1} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)
      preview = create_section(project, pub1, :preview)
      # An ordinary project section receiving the same updates, for parity checks.
      ordinary = create_section(project, pub1, :enrollable)
      sections = [preview, ordinary]
      assert_matches_fresh_section(preview, ordinary, project, pub1)

      # 1. Add a unit with a module and pages, plus a new top-level page.
      working = Publishing.project_working_publication(project.slug)

      %{resource: unit, revision: unit_rev} =
        Seeder.create_container("Unit", working, project, author)

      %{resource: module, revision: module_rev} =
        Seeder.create_container("Module", working, project, author)

      %{resource: unit_page} = Seeder.create_page("Unit page", working, project, author)
      %{resource: module_page} = Seeder.create_page("Module page", working, project, author)
      %{resource: top_page} = Seeder.create_page("Top page", working, project, author)

      _module_rev = Seeder.attach_pages_to([module_page], module, module_rev, working)
      unit_rev = Seeder.attach_pages_to([unit_page, module], unit, unit_rev, working)
      root_rev = Seeder.attach_pages_to([unit, top_page], root, root_rev, working)

      pub2 = publish_and_apply(project, author, sections)
      assert_matches_fresh_section(preview, ordinary, project, pub2)
      assert unit.id in hierarchy_resource_ids(preview)
      assert module_page.id in hierarchy_resource_ids(preview)

      # 2. Move a page out of the unit to the top level, reorder the root and delete a page.
      working = Publishing.project_working_publication(project.slug)
      _unit_rev = Seeder.replace_pages_with([module], unit, unit_rev, working)

      root_rev =
        Seeder.replace_pages_with(
          [top_page, unit, unit_page, page1, page2],
          root,
          root_rev,
          working
        )

      _page2_rev = Seeder.delete_page(page2, revision2, root, root_rev, working)

      pub3 = publish_and_apply(project, author, sections)
      assert_matches_fresh_section(preview, ordinary, project, pub3)
      refute page2.id in hierarchy_resource_ids(preview)

      # 3. Remove the whole unit (with its module and module page).
      working = Publishing.project_working_publication(project.slug)
      root_rev = AuthoringResolver.from_resource_id(project.slug, root.id)
      _root_rev = Seeder.replace_pages_with([top_page, unit_page, page1], root, root_rev, working)

      pub4 = publish_and_apply(project, author, sections)
      assert_matches_fresh_section(preview, ordinary, project, pub4)
      refute unit.id in hierarchy_resource_ids(preview)
      refute module_page.id in hierarchy_resource_ids(preview)
    end
  end

  defp create_section(project, publication, type) do
    {:ok, section} =
      Sections.create_section_from_source(
        %{
          title: project.title,
          registration_open: false,
          base_project_id: project.id,
          context_id: UUID.uuid4()
        },
        project,
        %Section{type: type}
      )

    # Same projection steps used when creating sections from a publication.
    {:ok, section} = Sections.create_section_resources(section, publication)
    {:ok, _} = SectionResourceMigration.migrate(section.id)
    {:ok, _} = Sections.rebuild_contained_pages(section)
    {:ok, _} = Sections.rebuild_contained_objectives(section)
    PostProcessing.apply(section, :all)
  end

  defp publish_and_apply(project, author, sections) do
    {:ok, publication} = Oli.TestHelpers.publish_project_fixture(project, "changes", author.id)

    Enum.each(sections, fn section ->
      assert {:ok, _} =
               Oli.Delivery.Sections.Audited.apply_publication_update(
                 Oli.TestHelpers.audit_context(),
                 section,
                 publication.id
               )

      assert Sections.get_current_publication(section.id, project.id).id == publication.id
    end)

    publication
  end

  # The learner-visible structure of the preview (hierarchy shape and numbering,
  # previous/next navigation, contained pages) must equal a section freshly created from
  # the same publication, and its section resources must equal those of an ordinary
  # project section that received the same updates.
  defp assert_matches_fresh_section(preview, ordinary, project, publication) do
    fresh = create_section(project, publication, :enrollable)

    assert hierarchy_shape(preview) == hierarchy_shape(fresh)
    assert navigation(preview) == navigation(fresh)
    assert contained_pages(preview) == contained_pages(fresh)
    assert resource_ids(preview) == resource_ids(ordinary)
  end

  defp hierarchy_shape(section) do
    section.slug
    |> DeliveryResolver.full_hierarchy()
    |> shape()
  end

  defp shape(node) do
    {node.resource_id, node.numbering.level, node.numbering.index,
     Enum.map(node.children, &shape/1)}
  end

  defp hierarchy_resource_ids(section) do
    section.slug
    |> DeliveryResolver.full_hierarchy()
    |> collect_ids()
  end

  defp collect_ids(node), do: [node.resource_id | Enum.flat_map(node.children, &collect_ids/1)]

  defp navigation(section) do
    # The index is built lazily; build it when a freshly created section has none yet.
    section = Repo.get!(Section, section.id)

    index =
      case section.previous_next_index do
        nil ->
          {:ok, _} = PreviousNextIndex.rebuild(section)
          Repo.get!(Section, section.id).previous_next_index

        index ->
          index
      end

    index
    |> Map.new(fn {resource_id, entry} ->
      {resource_id, Map.take(entry, ["prev", "next", "level", "index", "type"])}
    end)
  end

  defp contained_pages(section) do
    from(cp in ContainedPage,
      where: cp.section_id == ^section.id,
      select: {cp.container_id, cp.page_id}
    )
    |> Repo.all()
    |> MapSet.new()
  end

  defp resource_ids(section) do
    from(sr in SectionResource, where: sr.section_id == ^section.id, select: sr.resource_id)
    |> Repo.all()
    |> MapSet.new()
  end
end
