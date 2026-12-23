defmodule Oli.Delivery.SectionsTest do
  use OliWeb.ConnCase

  import Ecto.Query
  import Oli.Utils.Seeder.Utils
  import Oli.Factory

  alias Oli.Utils.Seeder
  alias Oli.Factory
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.LinkedActivities

  alias Oli.Delivery.Sections.{
    ContainedObjective,
    PostProcessing,
    SectionResource,
    SectionResourceDepot,
    ScheduledContainerGroup,
    ScheduledSectionResource
  }

  alias Oli.Delivery.Attempts.Core
  alias Oli.Delivery.Attempts.Core.ResourceAccess

  alias Oli.Publishing
  alias Oli.Publishing.DeliveryResolver
  alias Oli.Resources.ResourceType
  alias Oli.Resources.Revision
  alias Lti_1p3.Roles.ContextRoles

  defp set_progress(
         section_id,
         resource_id,
         user_id,
         progress,
         revision,
         opts \\ [attempt_state: :evaluated]
       ) do
    {:ok, resource_access} =
      Core.track_access(resource_id, section_id, user_id)
      |> Core.update_resource_access(%{progress: progress, score: 5.0, out_of: 10.0})

    attempt_attrs =
      case opts[:updated_at] do
        nil ->
          %{}

        updated_at ->
          Ecto.Changeset.change(resource_access, updated_at: updated_at)
          |> Oli.Repo.update()

          %{updated_at: updated_at}
      end

    insert(
      :resource_attempt,
      Map.merge(attempt_attrs, %{
        resource_access: resource_access,
        revision: revision,
        lifecycle_state: opts[:attempt_state],
        date_submitted:
          if(opts[:attempt_state] == :evaluated, do: ~U[2024-05-16 20:00:00Z], else: nil)
      })
    )

    insert(:resource_summary, %{
      resource_id: resource_id,
      section_id: section_id,
      user_id: user_id
    })
  end

  defp initiate_resource_attempt(
         page,
         student,
         section,
         attempt_updated_at \\ nil
       ) do
    resource_access =
      case Oli.Repo.get_by(
             ResourceAccess,
             resource_id: page.resource_id,
             section_id: section.id,
             user_id: student.id
           ) do
        nil ->
          insert(:resource_access, %{
            resource: page.resource,
            section: section,
            user: student
          })

        ra ->
          ra
      end

    attempt_attrs =
      case attempt_updated_at do
        nil -> %{}
        updated_at -> %{updated_at: updated_at}
      end

    insert(
      :resource_attempt,
      Map.merge(attempt_attrs, %{
        resource_access: resource_access,
        revision: page,
        lifecycle_state: :active,
        score: 0,
        out_of: 1
      })
    )
  end

  defp create_maths_project(_) do
    author = insert(:author)
    maths_project = insert(:project, authors: [author])

    # revisions...

    ## pages...
    page_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 1",
        duration_minutes: 10
      )

    ## modules...
    module_1_revision =
      insert(:revision, %{
        resource_type_id: ResourceType.get_id_by_type("container"),
        children: [page_1_revision.resource_id],
        title: "How to use this course"
      })

    ## units...
    unit_1_revision =
      insert(:revision, %{
        resource_type_id: ResourceType.get_id_by_type("container"),
        children: [module_1_revision.resource_id],
        title: "Introduction"
      })

    ## root container...
    container_revision =
      insert(:revision, %{
        resource_type_id: ResourceType.get_id_by_type("container"),
        children: [unit_1_revision.resource_id],
        title: "Root Container"
      })

    all_revisions = [page_1_revision, module_1_revision, unit_1_revision, container_revision]

    # asociate resources to project
    Enum.each(all_revisions, fn revision ->
      insert(:project_resource, %{
        project_id: maths_project.id,
        resource_id: revision.resource_id
      })
    end)

    # publish project
    publication =
      insert(:publication, %{
        project: maths_project,
        root_resource_id: container_revision.resource_id
      })

    # publish resources
    Enum.each(all_revisions, fn revision ->
      insert(:published_resource, %{
        publication: publication,
        resource: revision.resource,
        revision: revision,
        author: author
      })
    end)

    # create section...
    section =
      insert(:section,
        base_project: maths_project,
        title: "Maths Course",
        start_date: ~U[2023-10-30 20:00:00Z],
        analytics_version: :v2
      )

    {:ok, section} = Sections.create_section_resources(section, publication)
    {:ok, _} = Sections.rebuild_contained_pages(section)
    {:ok, _} = Sections.rebuild_contained_objectives(section)

    %{
      maths_author: author,
      maths_section: section,
      maths_project: maths_project,
      maths_publication: publication,
      maths_page_1: page_1_revision,
      maths_module_1: module_1_revision,
      maths_unit_1: unit_1_revision,
      maths_container_revision: container_revision
    }
  end

  defp create_elixir_project(_) do
    author = insert(:author)
    project = insert(:project, authors: [author])

    # revisions...

    ## pages...
    page_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 1",
        duration_minutes: 10
      )

    page_2_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 2",
        duration_minutes: 15
      )

    page_3_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 3",
        graded: true,
        purpose: :application
      )

    page_4_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 4",
        graded: true
      )

    ## modules...
    module_1_revision =
      insert(:revision, %{
        resource_type_id: ResourceType.get_id_by_type("container"),
        children: [page_1_revision.resource_id, page_2_revision.resource_id],
        title: "How to use this course"
      })

    module_2_revision =
      insert(:revision, %{
        resource_type_id: ResourceType.get_id_by_type("container"),
        children: [page_3_revision.resource_id],
        title: "Configure your setup"
      })

    deleted_module_revision =
      insert(:revision, %{
        resource_type_id: ResourceType.get_id_by_type("container"),
        children: [],
        title: "Deleted Module",
        deleted: true
      })

    ## units...
    unit_1_revision =
      insert(:revision, %{
        resource_type_id: ResourceType.get_id_by_type("container"),
        children: [
          module_1_revision.resource_id,
          module_2_revision.resource_id,
          deleted_module_revision.resource_id
        ],
        title: "Introduction"
      })

    ## root container...
    container_revision =
      insert(:revision, %{
        resource_type_id: ResourceType.get_id_by_type("container"),
        intro_content: %{
          "children" => [
            %{
              "children" => [%{"text" => "Welcome to the best course ever!"}],
              "id" => "3477687079",
              "type" => "p"
            }
          ],
          "type" => "p"
        },
        children: [
          unit_1_revision.resource_id,
          page_4_revision.resource_id
        ],
        title: "Root Container"
      })

    all_revisions =
      [
        page_1_revision,
        page_2_revision,
        page_3_revision,
        page_4_revision,
        module_1_revision,
        module_2_revision,
        deleted_module_revision,
        unit_1_revision,
        container_revision
      ]

    # asociate resources to project
    Enum.each(all_revisions, fn revision ->
      insert(:project_resource, %{
        project_id: project.id,
        resource_id: revision.resource_id
      })
    end)

    # publish project
    publication =
      insert(:publication, %{project: project, root_resource_id: container_revision.resource_id})

    # publish resources
    Enum.each(all_revisions, fn revision ->
      insert(:published_resource, %{
        publication: publication,
        resource: revision.resource,
        revision: revision,
        author: author
      })
    end)

    # create section...
    section =
      insert(:section,
        base_project: project,
        title: "The best course ever!",
        start_date: ~U[2023-10-30 20:00:00Z],
        analytics_version: :v2
      )

    {:ok, section} = Sections.create_section_resources(section, publication)
    {:ok, _} = Sections.rebuild_contained_pages(section)
    {:ok, _} = Sections.rebuild_contained_objectives(section)

    # schedule start and end date for unit 1 section_resource
    Sections.get_section_resource(section.id, unit_1_revision.resource_id)
    |> put_section_resource_fields(%{
      start_date: ~U[2023-10-31 20:00:00Z],
      end_date: ~U[2023-12-31 20:00:00Z]
    })

    # schedule start and end date for module 1 section_resource
    Sections.get_section_resource(section.id, module_1_revision.resource_id)
    |> put_section_resource_fields(%{
      start_date: ~U[2023-11-01 20:00:00Z],
      end_date: ~U[2023-11-15 20:00:00Z]
    })

    # schedule start and end date for page 1 to 3 section_resource
    Sections.get_section_resource(section.id, page_1_revision.resource_id)
    |> put_section_resource_fields(%{
      start_date: ~U[2023-11-01 20:00:00Z],
      end_date: ~U[2023-11-02 20:00:00Z]
    })

    Sections.get_section_resource(section.id, page_2_revision.resource_id)
    |> put_section_resource_fields(%{
      start_date: ~U[2023-11-02 20:00:00Z],
      end_date: ~U[2023-11-03 20:00:00Z]
    })

    Sections.get_section_resource(section.id, page_3_revision.resource_id)
    |> put_section_resource_fields(%{
      start_date: ~U[2023-11-03 20:00:00Z],
      end_date: ~U[2023-11-04 20:00:00Z]
    })

    %{
      author: author,
      section: section,
      project: project,
      publication: publication,
      page_1: page_1_revision,
      page_2: page_2_revision,
      page_3: page_3_revision,
      page_4: page_4_revision,
      module_1: module_1_revision,
      module_2: module_2_revision,
      deleted_module: deleted_module_revision,
      unit_1: unit_1_revision,
      container_revision: container_revision
    }
  end

  describe "PostProcessing.apply/2 case :discussions" do
    alias ResourceType
    alias Oli.Resources.Collaboration.CollabSpaceConfig
    import Oli.Factory
    import Oli.TestHelpers
    @page_type_id ResourceType.id_for_page()
    @container_type_id ResourceType.id_for_container()

    test "sets contains_discussions to true when having active discussions" do
      # Project and Author
      %{authors: [author]} = project = create_project_with_assocs()

      # Root container
      %{resource: container_resource, revision: container_revision, publication: publication} =
        create_bundle_for(@container_type_id, project, author, nil, nil, title: "Root container")

      # Resources
      pages =
        for _x <- 1..3, do: create_bundle_for(@page_type_id, project, author, publication)

      others =
        for _x <- 1..2, do: create_bundle_for(@container_type_id, project, author, publication)

      pages_resources = Enum.map(pages, & &1.resource)
      others_resources = Enum.map(others, & &1.resource)
      # Links container - page
      assoc_resources(
        pages_resources ++ others_resources,
        container_revision,
        container_resource,
        publication
      )

      # Section and its section_resources
      {:ok, section} =
        insert(:section, base_project: project, open_and_free: true)
        |> Sections.create_section_resources(publication)

      refute section.contains_discussions

      all_section_resources =
        section |> Oli.Repo.preload(:section_resources) |> Map.get(:section_resources)

      {pages_section_resources, _rest_section_resources} =
        Enum.split_with(all_section_resources, fn sr ->
          sr.resource_id in Enum.map(pages_resources, & &1.id)
        end)

      [id_sec_res_1, id_sec_res_2, id_sec_res_3] = Enum.map(pages_section_resources, & &1.id)

      enabled_collab_space_config = set_collab_space_config_status(:enabled)
      disabled_collab_space_config = set_collab_space_config_status(:disabled)
      archived_collab_space_config = set_collab_space_config_status(:archived)

      add_collab_space_config_to_section_resource(id_sec_res_1, enabled_collab_space_config)
      add_collab_space_config_to_section_resource(id_sec_res_2, disabled_collab_space_config)
      add_collab_space_config_to_section_resource(id_sec_res_3, archived_collab_space_config)

      PostProcessing.apply(section, :discussions)

      assert Oli.Repo.reload!(section).contains_discussions
    end

    test "sets contains_discussions to false when NO having active discussions" do
      # Project and Author
      %{authors: [author]} = project = create_project_with_assocs()

      # Root container
      %{resource: container_resource, revision: container_revision, publication: publication} =
        create_bundle_for(@container_type_id, project, author, nil, nil, title: "Root container")

      # Resources
      pages =
        for _x <- 1..3, do: create_bundle_for(@page_type_id, project, author, publication)

      others =
        for _x <- 1..2, do: create_bundle_for(@container_type_id, project, author, publication)

      pages_resources = Enum.map(pages, & &1.resource)
      others_resources = Enum.map(others, & &1.resource)
      # Links container - page
      assoc_resources(
        pages_resources ++ others_resources,
        container_revision,
        container_resource,
        publication
      )

      # Section and its section_resources
      {:ok, section} =
        insert(:section, base_project: project, open_and_free: true)
        |> Sections.create_section_resources(publication)

      refute section.contains_discussions

      all_section_resources =
        section |> Oli.Repo.preload(:section_resources) |> Map.get(:section_resources)

      {pages_section_resources, _rest_section_resources} =
        Enum.split_with(all_section_resources, fn sr ->
          sr.resource_id in Enum.map(pages_resources, & &1.id)
        end)

      [id_sec_res_1, id_sec_res_2, id_sec_res_3] = Enum.map(pages_section_resources, & &1.id)

      disabled_collab_space_config = set_collab_space_config_status(:disabled)
      archived_collab_space_config = set_collab_space_config_status(:archived)

      add_collab_space_config_to_section_resource(id_sec_res_1, disabled_collab_space_config)
      add_collab_space_config_to_section_resource(id_sec_res_2, disabled_collab_space_config)
      add_collab_space_config_to_section_resource(id_sec_res_3, archived_collab_space_config)

      PostProcessing.apply(section, :discussions)

      refute Oli.Repo.reload!(section).contains_discussions
    end

    defp set_collab_space_config_status(status) do
      %CollabSpaceConfig{}
      |> CollabSpaceConfig.changeset(%{status: status})
      |> Ecto.Changeset.apply_changes()
    end

    defp add_collab_space_config_to_section_resource(section_resource_id, collab_space_config) do
      SectionResource
      |> Oli.Repo.get!(section_resource_id)
      |> SectionResource.changeset()
      |> Ecto.Changeset.put_embed(:collab_space_config, collab_space_config)
      |> Oli.Repo.update!()
    end
  end

  describe "sections" do
    setup(%{conn: conn}) do
      %{conn: conn}
      |> Seeder.Project.create_author(author_tag: :author)
      |> Seeder.Project.create_sample_project(
        ref(:author),
        project_tag: :proj,
        publication_tag: :pub,
        unscored_page1_tag: :unscored_page1,
        unscored_page1_activity_tag: :unscored_page1_activity,
        scored_page2_tag: :scored_page2,
        scored_page2_activity_tag: :scored_page2_activity
      )
      |> Seeder.Project.ensure_published(ref(:pub))
      |> Seeder.Section.create_section(
        ref(:proj),
        ref(:pub),
        nil,
        %{},
        section_tag: :section
      )
      |> Seeder.Section.create_and_enroll_learner(
        ref(:section),
        %{},
        user_tag: :student1
      )
    end

    @tag capture_log: true
    test "opens section overview when there is a scheduled gating condition and end_datetime is nil",
         seeds do
      stub_current_time(~U[2023-11-04 20:00:00Z])

      start_date = yesterday()
      end_date = nil

      %{conn: conn, section: section} =
        seeds
        |> Seeder.Section.create_schedule_gating_condition(
          ref(:section),
          ref(:unscored_page1),
          start_date,
          end_date
        )
        |> Seeder.Session.login_as_user(ref(:student1))
        |> Seeder.Section.ensure_user_visit(ref(:student1), ref(:section))

      conn =
        conn
        |> get(~p"/sections/#{section.slug}")

      assert html_response(conn, 200) =~ "Example Section"
    end
  end

  describe "rebuild_contained_objectives/1 for a section with objectives" do
    setup [:create_full_project_with_objectives]

    ## Course Hierarchy
    #
    # Root Container --> Page 1 --> Activity X
    #                |--> Unit Container --> Module Container 1 --> Page 2 --> Activity Y
    #                |                                                     |--> Activity Z
    #                |--> Module Container 2 --> Page 3 --> Activity W
    #
    ## Objectives Hierarchy
    #
    # Page 1 --> Objective A
    # Page 2 --> Objective B
    #
    # Activity Y --> Objective C
    #           |--> SubObjective C1
    # Activity Z --> Objective D
    # Activity W --> Objective E
    #           |--> Objective F
    #
    # Note: Activity X does not have objectives
    test "it includes objectives attached directly to pages", %{
      section: section,
      resources: resources
    } do
      assert {:ok, _} = Sections.rebuild_contained_objectives(section)

      # Check Root Container objectives
      root_container_objectives = Sections.get_section_contained_objectives(section.id, nil)

      # Objectives A and B are attached directly to pages
      [resources.obj_resource_a, resources.obj_resource_b]
      |> Enum.each(fn objective ->
        assert Enum.find(root_container_objectives, &(&1 == objective.id))
      end)

      assert Sections.get_section_by(slug: section.slug).v25_migration == :done
    end

    test "it creates contained objectives for each objective in the inner activities", %{
      section: section,
      resources: resources
    } do
      assert {:ok, _} = Sections.rebuild_contained_objectives(section)

      # Check Module Container 1 objectives
      module_container_1_objectives =
        Sections.get_section_contained_objectives(section.id, resources.module_resource_1.id)

      # B is attached to Page 2 and C, C1, D are attached to inner activities
      assert length(module_container_1_objectives) == 4

      assert Enum.sort(module_container_1_objectives) ==
               Enum.sort([
                 resources.obj_resource_b.id,
                 resources.obj_resource_c.id,
                 resources.obj_resource_c1.id,
                 resources.obj_resource_d.id
               ])

      # Check Unit Container objectives
      unit_container_objectives =
        Sections.get_section_contained_objectives(section.id, resources.unit_resource.id)

      # B is attached to Page 2 and C, C1, D are attached to the nested activities
      assert length(unit_container_objectives) == 4

      assert Enum.sort(unit_container_objectives) ==
               Enum.sort([
                 resources.obj_resource_b.id,
                 resources.obj_resource_c.id,
                 resources.obj_resource_c1.id,
                 resources.obj_resource_d.id
               ])

      # Check Module Container 2 objectives
      module_container_2_objectives =
        Sections.get_section_contained_objectives(section.id, resources.module_resource_2.id)

      # E and F are the objectives attached to the inner activities
      assert length(module_container_2_objectives) == 2

      assert Enum.sort(module_container_2_objectives) ==
               Enum.sort([
                 resources.obj_resource_e.id,
                 resources.obj_resource_f.id
               ])

      # Check Root Container objectives
      root_container_objectives = Sections.get_section_contained_objectives(section.id, nil)

      # A and B are page-attached; C, C1, D, E and F come from nested activities
      assert length(root_container_objectives) == 7

      assert Enum.sort(root_container_objectives) ==
               Enum.sort([
                 resources.obj_resource_a.id,
                 resources.obj_resource_b.id,
                 resources.obj_resource_c.id,
                 resources.obj_resource_c1.id,
                 resources.obj_resource_d.id,
                 resources.obj_resource_e.id,
                 resources.obj_resource_f.id
               ])

      assert Sections.get_section_by(slug: section.slug).v25_migration == :done
    end
  end

  describe "rebuild_contained_objectives/1 for a section without objectives" do
    setup [:create_full_project_with_objectives]

    test "it does not insert any contained objective" do
      section = Factory.insert(:section)

      assert {:ok, _} = Sections.rebuild_contained_objectives(section)

      assert [] == Sections.get_section_contained_objectives(section.id, nil)
    end
  end

  describe "section_container_has_graded_pages?/2" do
    test "returns false when the scope has no graded pages" do
      section = insert(:section)

      refute Sections.section_container_has_graded_pages?(section.id)
      refute Sections.section_container_has_graded_pages?(section.id, 999_999)
    end

    test "returns true for course scope when the section has a graded page" do
      section = insert(:section)

      insert(:section_resource,
        section: section,
        resource_type_id: ResourceType.id_for_page(),
        graded: true
      )

      assert Sections.section_container_has_graded_pages?(section.id)
    end
  end

  describe "build_page_link_map/1" do
    setup(_) do
      %{}
      |> Seeder.Project.create_author(author_tag: :author)
      |> Seeder.Project.create_large_sample_project(ref(:author))
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:project),
        nil,
        %{
          title: "Non-Hierarchical Page 15",
          graded: false
        },
        revision_tag: :non_hierarchical_page15
      )
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:project),
        nil,
        %{
          title: "Non-Hierarchical Exploration Page 16",
          purpose: :application
        },
        revision_tag: :non_hierarchical_page16
      )
      |> Seeder.Project.edit_page(
        ref(:project),
        ref(:unit1_module1_page2),
        refs([:non_hierarchical_page15], fn [non_hierarchical_page15] ->
          %{
            content: %{
              "model" => [
                %{
                  "type" => "content",
                  "children" => [
                    %{
                      "type" => "page_link",
                      "idref" => non_hierarchical_page15.resource_id,
                      "purpose" => "none",
                      "children" => [%{"text" => "Link to detached page"}]
                    }
                  ]
                }
              ]
            }
          }
        end),
        revision_tag: :unit1_module1_page2
      )
      |> Seeder.Project.edit_page(
        ref(:project),
        ref(:unit1_module1_section1_page5),
        refs([:non_hierarchical_page16], fn [non_hierarchical_page16] ->
          %{
            content: %{
              "model" => [
                %{
                  "type" => "content",
                  "children" => [
                    %{
                      "type" => "page_link",
                      "idref" => non_hierarchical_page16.resource_id,
                      "purpose" => "none",
                      "children" => [%{"text" => "Link to detached page"}]
                    }
                  ]
                }
              ]
            }
          }
        end),
        revision_tag: :unit1_module1_section1_page5
      )
      |> Seeder.Project.ensure_published(ref(:publication))
      |> Seeder.Section.create_section(
        ref(:project),
        ref(:publication),
        nil,
        %{},
        section_tag: :section
      )
    end

    test "returns a map with linked page resource ids", %{
      publication: publication,
      curriculum: curriculum,
      unit1: unit1,
      unit1_page1: unit1_page1,
      unit1_module1: unit1_module1,
      unit1_module1_page2: unit1_module1_page2,
      unit1_module1_section1: unit1_module1_section1,
      unit1_module1_section_1_page4: unit1_module1_section_1_page4,
      unit1_module1_section1_page5: unit1_module1_section1_page5,
      unit1_module1_exploration_page6: unit1_module1_exploration_page6,
      unit1_module1_scored_page7: unit1_module1_scored_page7,
      unit1_module2: unit1_module2,
      unit1_module2_page8: unit1_module2_page8,
      unit1_exploration_page9: unit1_exploration_page9,
      unit1_scored_page10: unit1_scored_page10,
      unit2: unit2,
      unit2_page11: unit2_page11,
      unit2_module3: unit2_module3,
      unit2_module3_page12: unit2_module3_page12,
      unit2_exploration_page13: unit2_exploration_page13,
      unit2_scored_page14: unit2_scored_page14,
      non_hierarchical_page15: non_hierarchical_page15,
      non_hierarchical_page16: non_hierarchical_page16
    } do
      page_link_map = Sections.build_resource_link_map([publication.id])

      assert page_link_map[unit1.resource_id] == [curriculum.resource_id]
      assert page_link_map[unit1_page1.resource_id] == [unit1.resource_id]
      assert page_link_map[unit1_module1.resource_id] == [unit1.resource_id]
      assert page_link_map[unit1_module1_page2.resource_id] == [unit1_module1.resource_id]
      assert page_link_map[unit1_module1_section1.resource_id] == [unit1_module1.resource_id]

      assert page_link_map[unit1_module1_section_1_page4.resource_id] == [
               unit1_module1_section1.resource_id
             ]

      assert page_link_map[unit1_module1_section1_page5.resource_id] == [
               unit1_module1_section1.resource_id
             ]

      assert page_link_map[unit1_module1_exploration_page6.resource_id] == [
               unit1_module1.resource_id
             ]

      assert page_link_map[unit1_module1_scored_page7.resource_id] == [
               unit1_module1.resource_id
             ]

      assert page_link_map[unit1_module2.resource_id] == [
               unit1.resource_id
             ]

      assert page_link_map[unit1_module2_page8.resource_id] == [
               unit1_module2.resource_id
             ]

      assert page_link_map[unit1_exploration_page9.resource_id] == [unit1.resource_id]
      assert page_link_map[unit1_scored_page10.resource_id] == [unit1.resource_id]
      assert page_link_map[unit2.resource_id] == [curriculum.resource_id]
      assert page_link_map[unit2_page11.resource_id] == [unit2.resource_id]
      assert page_link_map[unit2_module3.resource_id] == [unit2.resource_id]
      assert page_link_map[unit2_module3_page12.resource_id] == [unit2_module3.resource_id]
      assert page_link_map[unit2_exploration_page13.resource_id] == [unit2.resource_id]
      assert page_link_map[unit2_scored_page14.resource_id] == [unit2.resource_id]

      assert page_link_map[non_hierarchical_page15.resource_id] == [
               unit1_module1_page2.resource_id
             ]

      assert page_link_map[non_hierarchical_page15.resource_id] == [
               unit1_module1_page2.resource_id
             ]

      assert page_link_map[non_hierarchical_page16.resource_id] == [
               unit1_module1_section1_page5.resource_id
             ]
    end

    test "find_parent_container/4", %{
      section: section,
      publication: publication,
      unit1: unit1,
      unit1_page1: unit1_page1,
      unit1_module1: unit1_module1,
      unit1_exploration_page9: unit1_exploration_page9,
      non_hierarchical_page15: non_hierarchical_page15
    } do
      page_link_map = Sections.build_resource_link_map([publication.id])

      all_containers =
        DeliveryResolver.revisions_of_type(
          section.slug,
          ResourceType.get_id_by_type("container")
        )

      container_ids = Enum.map(all_containers, fn c -> c.resource_id end)

      {parent_resource_id, _} =
        Sections.find_parent_container(
          unit1_exploration_page9.resource_id,
          page_link_map,
          MapSet.new(container_ids),
          MapSet.new()
        )

      assert parent_resource_id == unit1.resource_id

      {parent_resource_id, _} =
        Sections.find_parent_container(
          non_hierarchical_page15.resource_id,
          page_link_map,
          MapSet.new(container_ids),
          MapSet.new()
        )

      assert parent_resource_id == unit1_module1.resource_id

      {parent_resource_id, _} =
        Sections.find_parent_container(
          unit1_page1.resource_id,
          page_link_map,
          MapSet.new(container_ids),
          MapSet.new()
        )

      assert parent_resource_id == unit1.resource_id
    end
  end

  describe "get_explorations_by_containers/1" do
    setup(_) do
      %{}
      |> Seeder.Project.create_author(author_tag: :author)
      |> Seeder.Project.create_sample_project(
        ref(:author),
        project_tag: :proj,
        publication_tag: :pub,
        curriculum_revision_tag: :curriculum,
        unit1_tag: :unit1,
        unscored_page1_tag: :unscored_page1,
        unscored_page1_activity_tag: :unscored_page1_activity,
        scored_page2_tag: :scored_page2,
        scored_page2_activity_tag: :scored_page2_activity
      )
      |> Seeder.Project.create_container(
        ref(:author),
        ref(:proj),
        ref(:unit1),
        %{
          title: "Nested Unit 1 Module 1"
        },
        revision_tag: :unit1_module1
      )
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:proj),
        nil,
        %{
          title: "Exploration Page 3",
          purpose: :application
        },
        revision_tag: :exploration_page3
      )
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:proj),
        nil,
        %{
          title: "Exploration Page 4",
          purpose: :application
        },
        revision_tag: :exploration_page4
      )
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:proj),
        ref(:unit1_module1),
        refs([:exploration_page3], fn [exploration_page3] ->
          %{
            content: %{
              "model" => [
                %{
                  "type" => "content",
                  "children" => [
                    %{
                      "type" => "page_link",
                      "idref" => exploration_page3.resource_id,
                      "purpose" => "none",
                      "children" => [%{"text" => "Link to Exploration 3"}]
                    }
                  ]
                }
              ]
            }
          }
        end),
        revision_tag: :unit1_module1_page5
      )
      |> Seeder.Project.edit_page(
        ref(:proj),
        ref(:unscored_page1),
        refs([:exploration_page4], fn [exploration_page4] ->
          %{
            content: %{
              "model" => [
                %{
                  "type" => "content",
                  "children" => [
                    %{
                      "type" => "page_link",
                      "idref" => exploration_page4.resource_id,
                      "purpose" => "none",
                      "children" => [%{"text" => "Link to Exploration 4"}]
                    }
                  ]
                }
              ]
            }
          }
        end),
        revision_tag: :unscored_page1
      )
      |> Seeder.Project.ensure_published(ref(:pub))
      |> Seeder.Section.create_section(
        ref(:proj),
        ref(:pub),
        nil,
        %{slug: "section_#{UUID.uuid4()}"},
        section_tag: :section
      )
    end

    @tag capture_log: true
    test "returns ordered exploration groups with container ids and labels", %{
      section: section,
      exploration_page3: exploration_page3,
      exploration_page4: exploration_page4
    } do
      explorations = Sections.get_explorations_by_containers(section, nil)

      exploration_page3_id = exploration_page3.id
      exploration_page4_id = exploration_page4.id

      assert [
               %{
                 container_id: _unit_id,
                 container_name: "Unit 1: Unit 1",
                 explorations: [
                   {%Oli.Resources.Revision{id: ^exploration_page4_id}, :not_started}
                 ]
               },
               %{
                 container_id: _module_id,
                 container_name: "Module 1: Nested Unit 1 Module 1",
                 explorations: [
                   {%Oli.Resources.Revision{id: ^exploration_page3_id}, :not_started}
                 ]
               }
             ] = explorations
    end
  end

  describe "get_ordered_container_labels/1" do
    setup(_) do
      %{}
      |> Seeder.Project.create_author(author_tag: :author)
      |> Seeder.Project.create_large_sample_project(ref(:author))
      |> Seeder.Project.ensure_published(ref(:publication))
      |> Seeder.Section.create_section(
        ref(:project),
        ref(:publication),
        nil,
        %{},
        section_tag: :section
      )
    end

    test "returns the correct ordered container labels for a section", %{
      section: section,
      curriculum: curriculum,
      unit1: unit1,
      unit1_module1: unit1_module1,
      unit1_module1_section1: unit1_module1_section1,
      unit1_module2: unit1_module2,
      unit2: unit2,
      unit2_module3: unit2_module3
    } do
      ordered_labels = Sections.fetch_ordered_container_labels(section.slug)

      assert Enum.count(ordered_labels) == 7

      assert Enum.at(ordered_labels, 0) == {curriculum.resource_id, "Curriculum 1: Curriculum"}

      assert Enum.at(ordered_labels, 1) == {unit1.resource_id, "Unit 1: Unit 1"}

      assert Enum.at(ordered_labels, 2) ==
               {unit1_module1.resource_id, "Module 1: Unit 1 Module 1"}

      assert Enum.at(ordered_labels, 3) ==
               {unit1_module1_section1.resource_id, "Section 1: Unit 1 Module 1 Section 1"}

      assert Enum.at(ordered_labels, 4) ==
               {unit1_module2.resource_id, "Module 2: Unit 1 Module 2"}

      assert Enum.at(ordered_labels, 5) == {unit2.resource_id, "Unit 2: Unit 2"}

      assert Enum.at(ordered_labels, 6) ==
               {unit2_module3.resource_id, "Module 3: Unit 2 Module 3"}
    end
  end

  describe "decorated_numbering_map/1" do
    setup(_) do
      %{}
      |> Seeder.Project.create_author(author_tag: :author)
      |> Seeder.Project.create_large_sample_project(ref(:author))
      |> Seeder.Project.ensure_published(ref(:publication))
      |> Seeder.Section.create_section(
        ref(:project),
        ref(:publication),
        nil,
        %{},
        section_tag: :section
      )
    end

    test "matches canonical numbering for every container when no units are suppressed", %{
      section: section,
      curriculum: curriculum,
      unit1: unit1,
      unit1_module1: unit1_module1,
      unit2: unit2,
      unit2_module3: unit2_module3
    } do
      map = Sections.decorated_numbering_map(section)

      for revision <- [curriculum, unit1, unit1_module1, unit2, unit2_module3] do
        sr =
          Oli.Repo.get_by!(SectionResource,
            section_id: section.id,
            resource_id: revision.resource_id
          )

        assert map[revision.resource_id].level == sr.numbering_level
        assert map[revision.resource_id].index == sr.numbering_index
      end
    end

    test "omits a suppressed top-level unit and renumbers its numbered sibling", %{
      section: section,
      unit1: unit1,
      unit2: unit2
    } do
      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit1.resource_id]})

      map = Sections.decorated_numbering_map(section)

      refute Map.has_key?(map, unit1.resource_id)
      assert map[unit2.resource_id].level == 1
      assert map[unit2.resource_id].index == 1
    end

    test "omits modules nested under a suppressed top-level unit", %{
      section: section,
      unit1: unit1,
      unit1_module1: unit1_module1,
      unit1_module2: unit1_module2,
      unit2_module3: unit2_module3
    } do
      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit1.resource_id]})

      map = Sections.decorated_numbering_map(section)

      refute Map.has_key?(map, unit1_module1.resource_id)
      refute Map.has_key?(map, unit1_module2.resource_id)
      assert Map.has_key?(map, unit2_module3.resource_id)
    end
  end

  describe "get_units_and_modules_containers/1" do
    setup(_) do
      %{}
      |> Seeder.Project.create_author(author_tag: :author)
      |> Seeder.Project.create_large_sample_project(ref(:author))
      |> Seeder.Project.ensure_published(ref(:publication))
      |> Seeder.Section.create_section(
        ref(:project),
        ref(:publication),
        nil,
        %{},
        section_tag: :section
      )
    end

    test "matches canonical numbering_index for every container when no units are suppressed",
         %{section: section, unit1: unit1, unit2: unit2} do
      {count, containers} = Sections.get_units_and_modules_containers(section)

      assert count == length(containers)

      unit1_container = Enum.find(containers, &(&1.id == unit1.resource_id))
      unit2_container = Enum.find(containers, &(&1.id == unit2.resource_id))

      assert unit1_container.numbering_index == 1
      assert unit2_container.numbering_index == 2
    end

    test "sets numbering_index to nil for a suppressed unit and renumbers its sibling, leaving numbering_level untouched",
         %{section: section, unit1: unit1, unit2: unit2} do
      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit1.resource_id]})

      {_count, containers} = Sections.get_units_and_modules_containers(section)

      unit1_container = Enum.find(containers, &(&1.id == unit1.resource_id))
      unit2_container = Enum.find(containers, &(&1.id == unit2.resource_id))

      assert unit1_container.numbering_index == nil
      assert unit1_container.numbering_level == 1
      assert unit2_container.numbering_index == 1
    end
  end

  describe "overlay_suppression_aware_numbering/2" do
    setup(_) do
      %{}
      |> Seeder.Project.create_author(author_tag: :author)
      |> Seeder.Project.create_large_sample_project(ref(:author))
      |> Seeder.Project.ensure_published(ref(:publication))
      |> Seeder.Section.create_section(
        ref(:project),
        ref(:publication),
        nil,
        %{},
        section_tag: :section
      )
    end

    test "matches raw numbering_index for every container when no units are suppressed", %{
      section: section,
      unit1: unit1
    } do
      containers = SectionResourceDepot.containers(section.id, numbering_level: {:in, [1, 2]})
      overlaid = Sections.overlay_suppression_aware_numbering(containers, section)

      unit1_sr = Enum.find(overlaid, &(&1.resource_id == unit1.resource_id))
      assert unit1_sr.numbering_index == 1
    end

    test "sets numbering_index to nil for a suppressed container and leaves numbering_level untouched",
         %{section: section, unit1: unit1, unit2: unit2} do
      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit1.resource_id]})

      containers = SectionResourceDepot.containers(section.id, numbering_level: {:in, [1, 2]})
      overlaid = Sections.overlay_suppression_aware_numbering(containers, section)

      unit1_sr = Enum.find(overlaid, &(&1.resource_id == unit1.resource_id))
      unit2_sr = Enum.find(overlaid, &(&1.resource_id == unit2.resource_id))

      assert unit1_sr.numbering_index == nil
      assert unit1_sr.numbering_level == 1
      assert unit2_sr.numbering_index == 1
    end
  end

  describe "overlay_and_order_containers_by_document_position/2" do
    setup do
      author = insert(:author)
      project = insert(:project, authors: [author])

      unit_a =
        insert(:revision, resource_type_id: ResourceType.id_for_container(), title: "Alpha")

      unit_b = insert(:revision, resource_type_id: ResourceType.id_for_container(), title: "Beta")

      unit_c =
        insert(:revision, resource_type_id: ResourceType.id_for_container(), title: "Gamma")

      container_revision =
        insert(:revision,
          resource_type_id: ResourceType.id_for_container(),
          children: [unit_a.resource_id, unit_b.resource_id, unit_c.resource_id],
          title: "Root Container"
        )

      all_revisions = [unit_a, unit_b, unit_c, container_revision]

      Enum.each(all_revisions, fn revision ->
        insert(:project_resource, project_id: project.id, resource_id: revision.resource_id)
      end)

      publication =
        insert(:publication, project: project, root_resource_id: container_revision.resource_id)

      Enum.each(all_revisions, fn revision ->
        insert(:published_resource,
          publication: publication,
          resource: revision.resource,
          revision: revision,
          author: author
        )
      end)

      section = insert(:section, base_project: project)
      {:ok, section} = Sections.create_section_resources(section, publication)

      [section: section, unit_a: unit_a, unit_b: unit_b, unit_c: unit_c]
    end

    test "matches document order when no unit is suppressed", %{
      section: section,
      unit_a: unit_a,
      unit_b: unit_b,
      unit_c: unit_c
    } do
      containers = SectionResourceDepot.containers(section.id, numbering_level: {:in, [1]})
      overlaid = Sections.overlay_and_order_containers_by_document_position(containers, section)

      assert Enum.map(overlaid, & &1.resource_id) == [
               unit_a.resource_id,
               unit_b.resource_id,
               unit_c.resource_id
             ]
    end

    test "keeps a suppressed middle unit in its document position instead of sorting it by its nil numbering_index",
         %{section: section, unit_a: unit_a, unit_b: unit_b, unit_c: unit_c} do
      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit_b.resource_id]})

      containers = SectionResourceDepot.containers(section.id, numbering_level: {:in, [1]})
      overlaid = Sections.overlay_and_order_containers_by_document_position(containers, section)

      # Beta is suppressed (numbering_index: nil), but it must stay between Alpha and
      # Gamma -- its real position in the course -- not get sorted to either end of the
      # list the way a plain `Enum.sort_by(& &1.numbering_index)` would push it.
      assert Enum.map(overlaid, & &1.resource_id) == [
               unit_a.resource_id,
               unit_b.resource_id,
               unit_c.resource_id
             ]

      unit_b_sr = Enum.find(overlaid, &(&1.resource_id == unit_b.resource_id))
      assert unit_b_sr.numbering_index == nil
    end

    test "with a mix of units and modules, each module is flattened in immediately after its own parent unit, not sorted by its own raw index" do
      author = insert(:author)
      project = insert(:project, authors: [author])

      unit_a_module =
        insert(:revision, resource_type_id: ResourceType.id_for_container(), title: "Alpha Mod")

      unit_a =
        insert(:revision,
          resource_type_id: ResourceType.id_for_container(),
          children: [unit_a_module.resource_id],
          title: "Alpha"
        )

      unit_b_module =
        insert(:revision, resource_type_id: ResourceType.id_for_container(), title: "Beta Mod")

      unit_b =
        insert(:revision,
          resource_type_id: ResourceType.id_for_container(),
          children: [unit_b_module.resource_id],
          title: "Beta"
        )

      unit_c_module =
        insert(:revision, resource_type_id: ResourceType.id_for_container(), title: "Gamma Mod")

      unit_c =
        insert(:revision,
          resource_type_id: ResourceType.id_for_container(),
          children: [unit_c_module.resource_id],
          title: "Gamma"
        )

      container_revision =
        insert(:revision,
          resource_type_id: ResourceType.id_for_container(),
          children: [unit_a.resource_id, unit_b.resource_id, unit_c.resource_id],
          title: "Root Container"
        )

      all_revisions = [
        unit_a_module,
        unit_a,
        unit_b_module,
        unit_b,
        unit_c_module,
        unit_c,
        container_revision
      ]

      Enum.each(all_revisions, fn revision ->
        insert(:project_resource, project_id: project.id, resource_id: revision.resource_id)
      end)

      publication =
        insert(:publication, project: project, root_resource_id: container_revision.resource_id)

      Enum.each(all_revisions, fn revision ->
        insert(:published_resource,
          publication: publication,
          resource: revision.resource,
          revision: revision,
          author: author
        )
      end)

      section = insert(:section, base_project: project)
      {:ok, section} = Sections.create_section_resources(section, publication)

      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit_b.resource_id]})

      containers = SectionResourceDepot.containers(section.id, numbering_level: {:in, [1, 2]})
      overlaid = Sections.overlay_and_order_containers_by_document_position(containers, section)

      # A raw-index-only sort would put both modules (level 2, indices 1-3) before any
      # unit whose raw index is 2 or 3 (level 1), interleaving levels incorrectly. The
      # correct, document-order result puts each module immediately after its own parent
      # unit, and the suppressed unit's module stays right after its (unnumbered) parent
      # instead of moving anywhere else.
      assert Enum.map(overlaid, & &1.resource_id) == [
               unit_a.resource_id,
               unit_a_module.resource_id,
               unit_b.resource_id,
               unit_b_module.resource_id,
               unit_c.resource_id,
               unit_c_module.resource_id
             ]

      unit_b_sr = Enum.find(overlaid, &(&1.resource_id == unit_b.resource_id))
      unit_b_module_sr = Enum.find(overlaid, &(&1.resource_id == unit_b_module.resource_id))
      assert unit_b_sr.numbering_index == nil
      assert unit_b_module_sr.numbering_index == nil
    end
  end

  describe "build_hierarchy/1 with a suppressed unit" do
    setup(_) do
      %{}
      |> Seeder.Project.create_author(author_tag: :author)
      |> Seeder.Project.create_large_sample_project(ref(:author))
      |> Seeder.Project.ensure_published(ref(:publication))
      |> Seeder.Section.create_section(
        ref(:project),
        ref(:publication),
        nil,
        %{},
        section_tag: :section
      )
    end

    test "carries suppression-aware display numbering through from previous_next_index", %{
      section: section,
      unit1: unit1,
      unit2: unit2
    } do
      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit1.resource_id]})

      section = Oli.Repo.preload(section, :root_section_resource)

      hierarchy = Sections.build_hierarchy(section)

      unit1_entry = Enum.find(hierarchy.children, &(&1["id"] == to_string(unit1.resource_id)))
      unit2_entry = Enum.find(hierarchy.children, &(&1["id"] == to_string(unit2.resource_id)))

      # Unit 1 is suppressed: no display numbering. Unit 2 is renumbered to display index 1.
      assert unit1_entry["display_numbering"] == nil
      assert unit2_entry["display_numbering"] == %{"level" => "1", "index" => "1"}
    end
  end

  describe "get_ordered_schedule/1" do
    setup do
      %{}
      |> Seeder.Project.create_author(author_tag: :author)
      |> Seeder.Project.create_sample_project(
        ref(:author),
        project_tag: :proj,
        publication_tag: :pub,
        curriculum_revision_tag: :curriculum,
        unit1_tag: :unit1,
        unscored_page1_tag: :unscored_page1,
        unscored_page1_activity_tag: :unscored_page1_activity,
        scored_page2_tag: :scored_page2,
        scored_page2_activity_tag: :scored_page2_activity
      )
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:proj),
        nil,
        %{
          title: "Assessment 3",
          graded: true
        },
        resource_tag: :page3_resource,
        revision_tag: :page3
      )
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:proj),
        nil,
        %{
          title: "Assessment 4",
          graded: true
        },
        resource_tag: :page4_resource,
        revision_tag: :page4
      )
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:proj),
        nil,
        %{
          title: "Assessment 5",
          graded: true
        },
        resource_tag: :page5_resource,
        revision_tag: :page5
      )
      # attach pages to unit in a different order than creation
      |> Seeder.Project.attach_to(
        [ref(:page4_resource), ref(:page5_resource), ref(:page3_resource)],
        ref(:unit1),
        ref(:pub),
        container_revision_tag: :unit1
      )
      |> Seeder.Project.ensure_published(ref(:pub), publication_tag: :pub)
      |> Seeder.Section.create_section(
        ref(:proj),
        ref(:pub),
        nil,
        %{
          slug: "section_#{UUID.uuid4()}",
          start_date: ~U[2023-01-24 23:59:59Z]
        },
        section_tag: :section
      )
      |> then(fn seeds ->
        section = seeds[:section]
        page3 = seeds[:page3]
        page4 = seeds[:page4]
        page5 = seeds[:page5]

        # create soft scheduling for pages
        scheduled_resources =
          Sections.Scheduling.retrieve(section)
          |> Enum.reduce(%{}, fn sr, acc -> Map.put(acc, sr.resource_id, sr) end)

        assert {:ok, 3} =
                 Sections.Audited.update_schedule(
                   audit_context(),
                   section,
                   [
                     %{
                       id: scheduled_resources[page3.resource_id].id,
                       scheduling_type: "due_by",
                       start_date: "2023-01-25",
                       end_date: "2023-01-27",
                       manually_scheduled: true,
                       removed_from_schedule: false
                     },
                     %{
                       id: scheduled_resources[page4.resource_id].id,
                       scheduling_type: "due_by",
                       start_date: "2023-02-01",
                       end_date: "2023-02-04",
                       manually_scheduled: true,
                       removed_from_schedule: false
                     },
                     %{
                       id: scheduled_resources[page5.resource_id].id,
                       scheduling_type: "due_by",
                       start_date: "2023-02-06",
                       end_date: "2023-02-08",
                       manually_scheduled: true,
                       removed_from_schedule: false
                     }
                   ],
                   "Etc/UTC"
                 )

        seeds
      end)
      |> Seeder.Section.create_and_enroll_learner(
        ref(:section),
        %{},
        user_tag: :student1
      )
      |> Seeder.Section.create_and_enroll_instructor(
        ref(:section),
        %{},
        user_tag: :instructor1
      )
    end

    @tag capture_log: true
    test "get_ordered_schedule", %{
      section: section,
      student1: student1,
      unit1: unit1,
      page3: page3,
      page4: page4,
      page5: page5
    } do
      {:ok, _} = Sections.rebuild_contained_pages(section)

      unit1_resource_id = unit1.resource_id
      page3_resource_id = page3.resource_id
      page4_resource_id = page4.resource_id
      page5_resource_id = page5.resource_id

      assert [
               {
                 {1, 2023},
                 [
                   {1,
                    [
                      {{~U[2023-01-25 23:59:59Z], ~U[2023-01-27 23:59:59Z]},
                       [
                         %ScheduledContainerGroup{
                           unit_id: ^unit1_resource_id,
                           unit_label: "Unit 1",
                           graded: true,
                           progress: nil,
                           resources: [
                             %ScheduledSectionResource{
                               resource: %Oli.Delivery.Sections.SectionResource{
                                 scheduling_type: :due_by,
                                 manually_scheduled: true,
                                 removed_from_schedule: false,
                                 start_date: ~U[2023-01-25 23:59:59Z],
                                 end_date: ~U[2023-01-27 23:59:59Z],
                                 resource_id: ^page3_resource_id,
                                 title: "Assessment 3"
                               },
                               purpose: :foundation,
                               progress: nil,
                               raw_avg_score: nil,
                               resource_attempt_count: 0,
                               effective_settings: %Oli.Delivery.Settings.Combined{
                                 resource_id: ^page3_resource_id
                               }
                             }
                           ]
                         }
                       ]}
                    ]}
                 ]
               },
               {{2, 2023},
                [
                  {2,
                   [
                     {{~U[2023-02-01 23:59:59Z], ~U[2023-02-04 23:59:59Z]},
                      [
                        %ScheduledContainerGroup{
                          unit_id: ^unit1_resource_id,
                          unit_label: "Unit 1",
                          graded: true,
                          progress: nil,
                          resources: [
                            %ScheduledSectionResource{
                              resource: %Oli.Delivery.Sections.SectionResource{
                                scheduling_type: :due_by,
                                manually_scheduled: true,
                                removed_from_schedule: false,
                                start_date: ~U[2023-02-01 23:59:59Z],
                                end_date: ~U[2023-02-04 23:59:59Z],
                                resource_id: ^page4_resource_id,
                                title: "Assessment 4"
                              },
                              purpose: :foundation,
                              progress: nil,
                              raw_avg_score: nil,
                              resource_attempt_count: 0,
                              effective_settings: %Oli.Delivery.Settings.Combined{
                                resource_id: ^page4_resource_id
                              }
                            }
                          ]
                        }
                      ]}
                   ]},
                  {3,
                   [
                     {{~U[2023-02-06 23:59:59Z], ~U[2023-02-08 23:59:59Z]},
                      [
                        %ScheduledContainerGroup{
                          unit_id: ^unit1_resource_id,
                          unit_label: "Unit 1",
                          graded: true,
                          progress: nil,
                          resources: [
                            %ScheduledSectionResource{
                              resource: %Oli.Delivery.Sections.SectionResource{
                                scheduling_type: :due_by,
                                manually_scheduled: true,
                                removed_from_schedule: false,
                                start_date: ~U[2023-02-06 23:59:59Z],
                                end_date: ~U[2023-02-08 23:59:59Z],
                                resource_id: ^page5_resource_id,
                                title: "Assessment 5"
                              },
                              purpose: :foundation,
                              progress: nil,
                              raw_avg_score: nil,
                              resource_attempt_count: 0,
                              effective_settings: %Oli.Delivery.Settings.Combined{
                                resource_id: ^page5_resource_id
                              }
                            }
                          ]
                        }
                      ]}
                   ]}
                ]}
             ] =
               Sections.get_ordered_schedule(section, student1.id, nil)
    end
  end

  describe "get_not_scheduled_agenda/2" do
    setup do
      %{}
      |> Seeder.Project.create_author(author_tag: :author)
      |> Seeder.Project.create_sample_project(
        ref(:author),
        project_tag: :proj,
        publication_tag: :pub,
        curriculum_revision_tag: :curriculum,
        unit1_tag: :unit1,
        unscored_page1_tag: :unscored_page1,
        unscored_page1_activity_tag: :unscored_page1_activity,
        scored_page2_tag: :scored_page2,
        scored_page2_activity_tag: :scored_page2_activity
      )
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:proj),
        nil,
        %{
          title: "Assessment 3",
          graded: true
        },
        resource_tag: :page3_resource,
        revision_tag: :page3
      )
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:proj),
        nil,
        %{
          title: "Assessment 4",
          graded: true
        },
        resource_tag: :page4_resource,
        revision_tag: :page4
      )
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:proj),
        nil,
        %{
          title: "Assessment 5",
          graded: true
        },
        resource_tag: :page5_resource,
        revision_tag: :page5
      )
      # attach pages to unit in a different order than creation
      |> Seeder.Project.attach_to(
        [ref(:page4_resource), ref(:page5_resource), ref(:page3_resource)],
        ref(:unit1),
        ref(:pub),
        container_revision_tag: :unit1
      )
      |> Seeder.Project.ensure_published(ref(:pub), publication_tag: :pub)
      |> Seeder.Section.create_section(
        ref(:proj),
        ref(:pub),
        nil,
        %{
          slug: "section_#{UUID.uuid4()}",
          start_date: ~U[2023-01-24 23:59:59Z]
        },
        section_tag: :section
      )
      |> Seeder.Section.create_and_enroll_learner(
        ref(:section),
        %{},
        user_tag: :student1
      )
      |> Seeder.Section.create_and_enroll_instructor(
        ref(:section),
        %{},
        user_tag: :instructor1
      )
    end

    @tag capture_log: true
    test "get_not_scheduled_agenda", %{
      section: section,
      student1: student1,
      unit1: unit1
    } do
      {:ok, _} = Sections.rebuild_contained_pages(section)

      unit1_resource_id = unit1.resource_id

      assert %{
               {nil, nil} => [
                 %ScheduledContainerGroup{
                   unit_id: ^unit1_resource_id,
                   unit_label: "Unit 1",
                   graded: nil,
                   progress: nil,
                   resources: ordered_resources
                 }
               ]
             } =
               Sections.get_not_scheduled_agenda(section, nil, student1.id)

      # verify that the resources are sorted by hierarchy (numbering index)
      assert [
               "Unscored page one",
               "Scored page two",
               "Assessment 4",
               "Assessment 5",
               "Assessment 3"
             ] =
               Enum.map(ordered_resources, fn res -> res.resource.title end)
    end
  end

  describe "get_graded_pages/2" do
    setup do
      %{}
      |> Seeder.Project.create_author(author_tag: :author)
      |> Seeder.Project.create_sample_project(
        ref(:author),
        project_tag: :proj,
        publication_tag: :pub,
        curriculum_revision_tag: :curriculum,
        unit1_tag: :unit1,
        unscored_page1_tag: :unscored_page1,
        unscored_page1_activity_tag: :unscored_page1_activity,
        scored_page2_tag: :scored_page2,
        scored_page2_activity_tag: :scored_page2_activity
      )
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:proj),
        nil,
        %{
          title: "Assessment 3",
          graded: true
        },
        resource_tag: :page3_resource,
        revision_tag: :page3
      )
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:proj),
        nil,
        %{
          title: "Assessment 4",
          graded: true
        },
        resource_tag: :page4_resource,
        revision_tag: :page4
      )
      |> Seeder.Project.create_page(
        ref(:author),
        ref(:proj),
        nil,
        %{
          title: "Assessment 5",
          graded: true
        },
        resource_tag: :page5_resource,
        revision_tag: :page5
      )
      # attach pages to unit in a different order than creation
      |> Seeder.Project.attach_to(
        [ref(:page4_resource), ref(:page5_resource), ref(:page3_resource)],
        ref(:unit1),
        ref(:pub),
        container_revision_tag: :unit1
      )
      |> Seeder.Project.ensure_published(ref(:pub), publication_tag: :pub)
      |> Seeder.Section.create_section(
        ref(:proj),
        ref(:pub),
        nil,
        %{},
        section_tag: :section
      )
      |> Seeder.Section.create_and_enroll_learner(
        ref(:section),
        %{},
        user_tag: :student1
      )
      |> Seeder.Section.create_and_enroll_instructor(
        ref(:section),
        %{},
        user_tag: :instructor1
      )
    end

    test "properly sorts assignments first by schedule and second hierarchy", %{
      student1: student1,
      section: section,
      page3: page3,
      page4: page4,
      page5: page5,
      scored_page2: scored_page2
    } do
      scheduled_resources =
        Sections.Scheduling.retrieve(section)
        |> Enum.reduce(%{}, fn sr, acc -> Map.put(acc, sr.resource_id, sr) end)

      # update assignments to have same scheduled date and different start_date
      assert {:ok, 3} =
               Sections.Audited.update_schedule(
                 audit_context(),
                 section,
                 [
                   %{
                     id: scheduled_resources[page3.resource_id].id,
                     scheduling_type: "due_by",
                     start_date: "2023-02-03",
                     end_date: "2023-02-06",
                     manually_scheduled: true,
                     removed_from_schedule: false
                   },
                   %{
                     id: scheduled_resources[page4.resource_id].id,
                     scheduling_type: "due_by",
                     start_date: "2023-02-04",
                     end_date: "2023-02-06",
                     manually_scheduled: true,
                     removed_from_schedule: false
                   },
                   %{
                     id: scheduled_resources[page5.resource_id].id,
                     scheduling_type: "due_by",
                     start_date: "2023-02-05",
                     end_date: "2023-02-06",
                     manually_scheduled: true,
                     removed_from_schedule: false
                   }
                 ],
                 "Etc/UTC"
               )

      page4_resource_id = page4.resource_id
      page5_resource_id = page5.resource_id
      page3_resource_id = page3.resource_id
      scored_page2_resource_id = scored_page2.resource_id

      page_4_numbering_index =
        Sections.get_section_resource(section.id, page4.resource_id).numbering_index

      page_5_numbering_index =
        Sections.get_section_resource(section.id, page5.resource_id).numbering_index

      page_3_numbering_index =
        Sections.get_section_resource(section.id, page3.resource_id).numbering_index

      scored_page_2_numbering_index =
        Sections.get_section_resource(section.id, scored_page2.resource_id).numbering_index

      # verify that the assignments are sorted by schedule and then by hierarchy
      # assignments without a scheduled date are listed after and are just sorted by hierarchy
      # to sort the resources does not matter the start_date
      # as the resources has the same scheduled date, so the order is by hierarchy
      assert [
               %{resource_id: ^page4_resource_id, numbering_index: ^page_4_numbering_index},
               %{resource_id: ^page5_resource_id, numbering_index: ^page_5_numbering_index},
               %{resource_id: ^page3_resource_id, numbering_index: ^page_3_numbering_index},
               %{
                 resource_id: ^scored_page2_resource_id,
                 numbering_index: ^scored_page_2_numbering_index
               }
             ] =
               Sections.get_graded_pages(section.slug, student1.id)
    end

    test "properly sorts assignments without a scheduled date by hierarchy", %{
      student1: student1,
      section: section,
      page3: page3,
      page4: page4,
      page5: page5,
      scored_page2: scored_page2
    } do
      page4_resource_id = page4.resource_id
      page5_resource_id = page5.resource_id
      page3_resource_id = page3.resource_id
      scored_page2_resource_id = scored_page2.resource_id

      page_4_numbering_index =
        Sections.get_section_resource(section.id, page4.resource_id).numbering_index

      page_5_numbering_index =
        Sections.get_section_resource(section.id, page5.resource_id).numbering_index

      page_3_numbering_index =
        Sections.get_section_resource(section.id, page3.resource_id).numbering_index

      scored_page_2_numbering_index =
        Sections.get_section_resource(section.id, scored_page2.resource_id).numbering_index

      # verify that the assignments are sorted by hierarchy because they do not have a scheduled date
      # scored_page_2_numbering_index: 2
      # page_4_numbering_index: 3
      # page_5_numbering_index: 4
      # page_3_numbering_index: 5

      assert [
               %{
                 resource_id: ^scored_page2_resource_id,
                 numbering_index: ^scored_page_2_numbering_index
               },
               %{resource_id: ^page4_resource_id, numbering_index: ^page_4_numbering_index},
               %{resource_id: ^page5_resource_id, numbering_index: ^page_5_numbering_index},
               %{resource_id: ^page3_resource_id, numbering_index: ^page_3_numbering_index}
             ] =
               Sections.get_graded_pages(section.slug, student1.id)
    end

    test "properly sorts assignments with different scheduled date by scheduled date", %{
      student1: student1,
      section: section,
      page3: page3,
      page4: page4,
      page5: page5,
      scored_page2: scored_page2
    } do
      scheduled_resources =
        Sections.Scheduling.retrieve(section)
        |> Enum.reduce(%{}, fn sr, acc -> Map.put(acc, sr.resource_id, sr) end)

      # update assignments to have differents scheduled date (end_date)
      assert {:ok, 4} =
               Sections.Audited.update_schedule(
                 audit_context(),
                 section,
                 [
                   %{
                     id: scheduled_resources[page3.resource_id].id,
                     scheduling_type: "due_by",
                     start_date: "2023-02-04",
                     end_date: "2023-02-06",
                     manually_scheduled: true,
                     removed_from_schedule: false
                   },
                   %{
                     id: scheduled_resources[page4.resource_id].id,
                     scheduling_type: "due_by",
                     start_date: "2023-02-05",
                     end_date: "2023-02-07",
                     manually_scheduled: true,
                     removed_from_schedule: false
                   },
                   %{
                     id: scheduled_resources[page5.resource_id].id,
                     scheduling_type: "due_by",
                     start_date: "2023-02-03",
                     end_date: "2023-02-08",
                     manually_scheduled: true,
                     removed_from_schedule: false
                   },
                   %{
                     id: scheduled_resources[scored_page2.resource_id].id,
                     scheduling_type: "due_by",
                     start_date: "2023-02-02",
                     end_date: "2023-02-09",
                     manually_scheduled: true,
                     removed_from_schedule: false
                   }
                 ],
                 "Etc/UTC"
               )

      page4_resource_id = page4.resource_id
      page5_resource_id = page5.resource_id
      page3_resource_id = page3.resource_id
      scored_page2_resource_id = scored_page2.resource_id

      # verify that the assignments have different scheduled date then are sorted by scheduled date (end_date)

      assert [
               %{resource_id: ^page3_resource_id},
               %{resource_id: ^page4_resource_id},
               %{resource_id: ^page5_resource_id},
               %{
                 resource_id: ^scored_page2_resource_id
               }
             ] =
               Sections.get_graded_pages(section.slug, student1.id)
    end

    test "properly sorts assignments that have due_by and read_by scheduling_type", %{
      student1: student1,
      section: section,
      page3: page3,
      page4: page4,
      page5: page5,
      scored_page2: scored_page2
    } do
      scheduled_resources =
        Sections.Scheduling.retrieve(section)
        |> Enum.reduce(%{}, fn sr, acc -> Map.put(acc, sr.resource_id, sr) end)

      # update assignments to have differents scheduled date, and set numbering_level and numbering_index
      assert {:ok, 4} =
               Sections.Audited.update_schedule(
                 audit_context(),
                 section,
                 [
                   %{
                     id: scheduled_resources[page3.resource_id].id,
                     scheduling_type: "due_by",
                     start_date: "2023-02-04",
                     end_date: "2023-02-06",
                     manually_scheduled: true,
                     removed_from_schedule: false
                   },
                   %{
                     id: scheduled_resources[page4.resource_id].id,
                     scheduling_type: "due_by",
                     start_date: "2023-02-05",
                     end_date: "2023-02-07",
                     manually_scheduled: true,
                     removed_from_schedule: false
                   },
                   %{
                     id: scheduled_resources[page5.resource_id].id,
                     scheduling_type: "read_by",
                     start_date: "2023-02-03",
                     end_date: nil,
                     manually_scheduled: true,
                     removed_from_schedule: false
                   },
                   %{
                     id: scheduled_resources[scored_page2.resource_id].id,
                     scheduling_type: "read_by",
                     start_date: "2023-02-02",
                     end_date: nil,
                     manually_scheduled: true,
                     removed_from_schedule: false
                   }
                 ],
                 "Etc/UTC"
               )

      page4_resource_id = page4.resource_id
      page5_resource_id = page5.resource_id
      page3_resource_id = page3.resource_id
      scored_page2_resource_id = scored_page2.resource_id

      # verify that the assignments are sorted by scheduled date (end_date) and then by hierarchy
      # first are ordered the assignments with scheduling_type = "due_by" depending this date, and then are ordered the assignments by hierarchy (numbering_index)

      assert [
               %{resource_id: ^page3_resource_id},
               %{resource_id: ^page4_resource_id},
               %{
                 resource_id: ^scored_page2_resource_id
               },
               %{resource_id: ^page5_resource_id}
             ] =
               Sections.get_graded_pages(section.slug, student1.id)
    end
  end

  describe "get_container_label_and_numbering/3" do
    setup _ do
      author = insert(:author)
      project = insert(:project, authors: [author])

      # revisions...
      ## section container...
      section_1_revision =
        insert(:revision, %{
          resource_type_id: ResourceType.get_id_by_type("container")
        })

      section_2_revision =
        insert(:revision, %{
          resource_type_id: ResourceType.get_id_by_type("container")
        })

      ## module...
      module_1_revision =
        insert(:revision, %{
          resource_type_id: ResourceType.get_id_by_type("container"),
          children: [section_1_revision.resource_id, section_2_revision.resource_id]
        })

      module_2_revision =
        insert(:revision, %{
          resource_type_id: ResourceType.get_id_by_type("container")
        })

      ## unit...
      unit_1_revision =
        insert(:revision, %{
          resource_type_id: ResourceType.get_id_by_type("container"),
          children: [module_1_revision.resource_id, module_2_revision.resource_id]
        })

      unit_2_revision =
        insert(:revision, %{
          resource_type_id: ResourceType.get_id_by_type("container")
        })

      ## root container...
      container_revision =
        insert(:revision, %{
          resource_type_id: ResourceType.get_id_by_type("container"),
          children: [unit_1_revision.resource_id, unit_2_revision.resource_id],
          title: "Root Container"
        })

      all_revisions =
        [
          section_1_revision,
          section_2_revision,
          module_1_revision,
          module_2_revision,
          unit_1_revision,
          unit_2_revision,
          container_revision
        ]

      # asociate resources to project
      Enum.each(all_revisions, fn revision ->
        insert(:project_resource, %{
          project_id: project.id,
          resource_id: revision.resource_id
        })
      end)

      # publish project
      publication =
        insert(:publication, %{project: project, root_resource_id: container_revision.resource_id})

      # publish resources
      Enum.each(all_revisions, fn revision ->
        insert(:published_resource, %{
          publication: publication,
          resource: revision.resource,
          revision: revision,
          author: author
        })
      end)

      # create section...
      section =
        insert(:section,
          base_project: project,
          analytics_version: :v2
        )

      {:ok, section} = Sections.create_section_resources(section, publication)
      {:ok, _} = Sections.rebuild_contained_pages(section)
      {:ok, _} = Sections.rebuild_contained_objectives(section)

      %{
        section: section,
        project: project,
        publication: publication,
        section_1: section_1_revision,
        section_2: section_2_revision,
        module_1: module_1_revision,
        module_2: module_2_revision,
        unit_1: unit_1_revision,
        unit_2: unit_2_revision
      }
    end

    test "returns the correct label for a section without custom labels", %{
      section: section,
      section_1: section_1,
      section_2: section_2,
      module_1: module_1,
      module_2: module_2,
      unit_1: unit_1,
      unit_2: unit_2
    } do
      section_1_section_resource =
        Sections.get_section_resource(section.id, section_1.resource_id)

      section_2_section_resource =
        Sections.get_section_resource(section.id, section_2.resource_id)

      module_1_section_resource =
        Sections.get_section_resource(section.id, module_1.resource_id)

      module_2_section_resource =
        Sections.get_section_resource(section.id, module_2.resource_id)

      unit_1_section_resource =
        Sections.get_section_resource(section.id, unit_1.resource_id)

      unit_2_section_resource =
        Sections.get_section_resource(section.id, unit_2.resource_id)

      assert Sections.get_container_label_and_numbering(
               section_1_section_resource.numbering_level,
               section_1_section_resource.numbering_index,
               section.customizations
             ) == "Section 1"

      assert Sections.get_container_label_and_numbering(
               section_2_section_resource.numbering_level,
               section_2_section_resource.numbering_index,
               section.customizations
             ) == "Section 2"

      assert Sections.get_container_label_and_numbering(
               module_1_section_resource.numbering_level,
               module_1_section_resource.numbering_index,
               section.customizations
             ) == "Module 1"

      assert Sections.get_container_label_and_numbering(
               module_2_section_resource.numbering_level,
               module_2_section_resource.numbering_index,
               section.customizations
             ) == "Module 2"

      assert Sections.get_container_label_and_numbering(
               unit_1_section_resource.numbering_level,
               unit_1_section_resource.numbering_index,
               section.customizations
             ) == "Unit 1"

      assert Sections.get_container_label_and_numbering(
               unit_2_section_resource.numbering_level,
               unit_2_section_resource.numbering_index,
               section.customizations
             ) == "Unit 2"
    end

    test "returns the correct label for a section with custom labels", %{
      section: section,
      section_1: section_1,
      section_2: section_2,
      module_1: module_1,
      module_2: module_2,
      unit_1: unit_1,
      unit_2: unit_2
    } do
      section_1_section_resource =
        Sections.get_section_resource(section.id, section_1.resource_id)

      section_2_section_resource =
        Sections.get_section_resource(section.id, section_2.resource_id)

      module_1_section_resource =
        Sections.get_section_resource(section.id, module_1.resource_id)

      module_2_section_resource =
        Sections.get_section_resource(section.id, module_2.resource_id)

      unit_1_section_resource =
        Sections.get_section_resource(section.id, unit_1.resource_id)

      unit_2_section_resource =
        Sections.get_section_resource(section.id, unit_2.resource_id)

      custom_labels = %{unit: "Volume", module: "Chapter", section: "Lesson"}

      assert Sections.get_container_label_and_numbering(
               section_1_section_resource.numbering_level,
               section_1_section_resource.numbering_index,
               custom_labels
             ) == "Lesson 1"

      assert Sections.get_container_label_and_numbering(
               section_2_section_resource.numbering_level,
               section_2_section_resource.numbering_index,
               custom_labels
             ) == "Lesson 2"

      assert Sections.get_container_label_and_numbering(
               module_1_section_resource.numbering_level,
               module_1_section_resource.numbering_index,
               custom_labels
             ) == "Chapter 1"

      assert Sections.get_container_label_and_numbering(
               module_2_section_resource.numbering_level,
               module_2_section_resource.numbering_index,
               custom_labels
             ) == "Chapter 2"

      assert Sections.get_container_label_and_numbering(
               unit_1_section_resource.numbering_level,
               unit_1_section_resource.numbering_index,
               custom_labels
             ) == "Volume 1"

      assert Sections.get_container_label_and_numbering(
               unit_2_section_resource.numbering_level,
               unit_2_section_resource.numbering_index,
               custom_labels
             ) == "Volume 2"
    end
  end

  describe "get_last_open_and_unfinished_page/2" do
    setup [:create_elixir_project]

    test "returns nil when no pages are open", %{section: section} do
      user = insert(:user)
      refute Sections.get_last_open_and_unfinished_page(section, user.id)
    end

    test "returns last open and unfinished page", %{
      section: section,
      page_1: page_1,
      page_3: page_3
    } do
      user = insert(:user)
      stub_current_time(~U[2023-11-04 20:00:00Z])

      # Initiate attempt for page 1
      initiate_resource_attempt(page_1, user, section)
      set_progress(section.id, page_1.resource_id, user.id, 1.0, page_1)

      # Initiate attempt for page 3
      initiate_resource_attempt(page_3, user, section)
      set_progress(section.id, page_3.resource_id, user.id, 0.9, page_3)

      page = Sections.get_last_open_and_unfinished_page(section, user.id)

      # Returns page 3 since it is the last open and unfinished page
      assert page.slug == page_3.slug
    end
  end

  describe "get_nearest_upcoming_lessons/3" do
    setup [:create_elixir_project]

    test "returns empty list if there are no upcoming lessons", %{section: section} do
      stub_current_time(~U[2024-01-01 00:00:00Z])
      assert Sections.get_nearest_upcoming_lessons(section, insert(:user).id, 1) == []
    end

    test "returns the nearest upcoming lesson", %{section: section, page_3: page_3} do
      stub_current_time(~U[2023-11-03 00:00:00Z])

      [page] = Sections.get_nearest_upcoming_lessons(section, insert(:user).id, 1)

      assert page.slug == page_3.slug
    end

    test "returns empty list if all lessons are in progress", %{section: section, page_3: page_3} do
      stub_current_time(~U[2023-11-03 00:00:00Z])
      user = insert(:user)
      set_progress(section.id, page_3.resource_id, user.id, 0.5, page_3)

      assert Sections.get_nearest_upcoming_lessons(section, user.id, 1) == []
    end

    test "attempts in another section do not exclude this section's upcoming page", %{
      section: section,
      page_3: page
    } do
      stub_current_time(~U[2023-11-03 00:00:00Z])
      user = insert(:user)
      other_section = insert(:section)
      set_progress(other_section.id, page.resource_id, user.id, 0.5, page)

      [upcoming] = Sections.get_nearest_upcoming_lessons(section, user.id, 1)
      assert upcoming.resource_id == page.resource_id
    end

    for {type, policy, exception_policy, eligible?} <- [
          {:read_by, :allow, nil, false},
          {:inclass_activity, :allow, nil, false},
          {:inclass_activity, :disallow, nil, true},
          {:inclass_activity, :allow, :disallow, true},
          {:inclass_activity, :disallow, :allow, false},
          {:due_by, :allow, nil, true}
        ] do
      test "removed #{type} with #{policy} late starts and #{inspect(exception_policy)} exception has upcoming eligibility #{eligible?}",
           %{section: section, page_2: reading, page_3: removed, page_4: assignment} do
        stub_current_time(~U[2027-01-01 00:00:00Z])
        user = insert(:user)
        end_date = ~U[2027-01-02 20:00:00Z]

        for {page, date, scheduling_type, removed?} <- [
              {removed, end_date, unquote(type), true},
              {reading, ~U[2027-01-03 20:00:00Z], :read_by, false},
              {assignment, ~U[2027-01-04 20:00:00Z], :due_by, false}
            ] do
          Sections.get_section_resource(section.id, page.resource_id)
          |> Oli.TestHelpers.put_section_resource_fields(%{
            start_date: nil,
            end_date: date,
            scheduling_type: scheduling_type,
            removed_from_schedule: removed?,
            late_start: unquote(policy)
          })
        end

        case unquote(exception_policy) do
          nil ->
            :ok

          policy ->
            insert(:student_exception,
              section: section,
              user: user,
              resource: removed.resource,
              late_start: policy
            )
        end

        # Filtering happens before LIMIT, so stale removed dates cannot crowd out
        # the next scheduled reading or graded assignment.
        [next] = Sections.get_nearest_upcoming_lessons(section, user.id, 1)

        assert next.resource_id ==
                 if(unquote(eligible?), do: removed.resource_id, else: reading.resource_id)

        [next_assignment] =
          Sections.get_nearest_upcoming_lessons(section, user.id, 1, only_graded: true)

        assert next_assignment.resource_id ==
                 if(unquote(eligible?), do: removed.resource_id, else: assignment.resource_id)

        ids =
          Sections.get_nearest_upcoming_lessons(section, user.id, 10)
          |> Enum.map(& &1.resource_id)

        expected = [reading.resource_id, assignment.resource_id]
        assert ids == if(unquote(eligible?), do: [removed.resource_id | expected], else: expected)
        assert Sections.get_section_resource(section.id, removed.resource_id).end_date == end_date
      end
    end

    for date_field <- [:start_date, :end_date] do
      test "student #{date_field} exceptions select removed readings before first access", %{
        section: section,
        page_1: removed,
        page_2: scheduled
      } do
        stub_current_time(~U[2027-01-01 00:00:00Z])
        user = insert(:user)

        Sections.get_section_resource(section.id, removed.resource_id)
        |> Oli.TestHelpers.put_section_resource_fields(%{
          start_date: nil,
          end_date: ~U[2027-01-02 20:00:00Z],
          removed_from_schedule: true
        })

        Sections.get_section_resource(section.id, scheduled.resource_id)
        |> Oli.TestHelpers.put_section_resource_fields(%{
          start_date: nil,
          end_date: ~U[2027-01-03 20:00:00Z]
        })

        exception_date = ~U[2027-01-04 20:00:00Z]

        insert(
          :student_exception,
          Map.merge(%{section: section, user: user, resource: removed.resource}, %{
            unquote(date_field) => exception_date
          })
        )

        [first, second] = Sections.get_nearest_upcoming_lessons(section, user.id, 2)
        assert first.resource_id == scheduled.resource_id
        assert second.resource_id == removed.resource_id
        assert Map.fetch!(second, unquote(date_field)) == exception_date
      end
    end

    test "removed reading availability remains eligible without its advisory completion date", %{
      section: section,
      page_1: removed,
      page_2: scheduled
    } do
      stub_current_time(~U[2027-01-01 00:00:00Z])
      user = insert(:user)

      Sections.get_section_resource(section.id, removed.resource_id)
      |> Oli.TestHelpers.put_section_resource_fields(%{
        start_date: ~U[2027-01-02 20:00:00Z],
        end_date: ~U[2027-01-05 20:00:00Z],
        removed_from_schedule: true
      })

      Sections.get_section_resource(section.id, scheduled.resource_id)
      |> Oli.TestHelpers.put_section_resource_fields(%{
        start_date: nil,
        end_date: ~U[2027-01-03 20:00:00Z]
      })

      [first, second] = Sections.get_nearest_upcoming_lessons(section, user.id, 2)
      assert first.resource_id == removed.resource_id
      assert first.start_date == ~U[2027-01-02 20:00:00Z]
      assert first.end_date == nil
      assert second.resource_id == scheduled.resource_id
    end

    test "ignoring the schedule follows course order despite removed items and stale dates", %{
      section: section,
      page_1: first,
      page_2: second,
      page_3: third,
      page_4: fourth
    } do
      stub_current_time(~U[2027-01-01 00:00:00Z])

      Sections.get_section_resource(section.id, first.resource_id)
      |> Oli.TestHelpers.put_section_resource_fields(%{
        start_date: nil,
        end_date: ~U[2100-01-01 00:00:00Z],
        removed_from_schedule: true
      })

      pages =
        Sections.get_nearest_upcoming_lessons(section, insert(:user).id, 4, ignore_schedule: true)

      assert Enum.map(pages, & &1.resource_id) ==
               Enum.map([first, second, third, fourth], & &1.resource_id)
    end
  end

  describe "fetch_all_modules/1" do
    setup [:create_elixir_project]

    test "returns all non-deleted modules for the specified section slug",
         %{
           section: section,
           module_1: module_1,
           module_2: module_2,
           deleted_module: deleted_module
         } do
      result = Sections.fetch_all_modules(section.slug) |> Enum.map(& &1.id)
      assert length(result) == 2

      # Deleted module is not returned
      refute deleted_module.id in result

      # Module 1 and Module 2 are returned
      assert module_1.id in result
      assert module_2.id in result
    end

    test "returns an empty list when there are no matching revisions" do
      assert Sections.fetch_all_modules("non-existent-section") == []
    end
  end

  describe "get_ordered_containers_per_page/1" do
    setup [:create_elixir_project]

    test "fetches and orders containers by numbering level", %{section: section} = context do
      result = Sections.get_ordered_containers_per_page(section)
      # There are exactly 4 pages
      assert length(result) == 4

      # Page 1 and Page 2 have same containers
      for {_, page} <- Map.take(context, [:page_1, :page_2]) do
        assert Enum.find(result, fn pc -> pc[:page_id] == page.resource_id end) == %{
                 page_id: page.resource_id,
                 containers: [
                   %{
                     "id" => context.unit_1.resource_id,
                     "title" => context.unit_1.title,
                     "numbering_level" => 1
                   },
                   %{
                     "id" => context.module_1.resource_id,
                     "title" => context.module_1.title,
                     "numbering_level" => 2
                   }
                 ]
               }
      end

      # Page 3
      assert Enum.find(result, fn pc -> pc[:page_id] == context.page_3.resource_id end) == %{
               page_id: context.page_3.resource_id,
               containers: [
                 %{
                   "id" => context.unit_1.resource_id,
                   "title" => context.unit_1.title,
                   "numbering_level" => 1
                 },
                 %{
                   "id" => context.module_2.resource_id,
                   "title" => context.module_2.title,
                   "numbering_level" => 2
                 }
               ]
             }

      # Page 4 (in root container)
      refute Enum.member?(result, fn pc -> pc[:page_id] == context.page_4.resource_id end)
    end

    test "fetches only specified page ids",
         %{section: section, page_1: page_1} = context do
      result = Sections.get_ordered_containers_per_page(section, [page_1.resource_id])
      assert length(result) == 1

      # Only Page 1 is returned
      assert Enum.find(result, fn pc -> pc[:page_id] == page_1.resource_id end) == %{
               page_id: page_1.resource_id,
               containers: [
                 %{
                   "id" => context.unit_1.resource_id,
                   "title" => context.unit_1.title,
                   "numbering_level" => 1
                 },
                 %{
                   "id" => context.module_1.resource_id,
                   "title" => context.module_1.title,
                   "numbering_level" => 2
                 }
               ]
             }

      # Pages 2, 3 and 4 are not returned
      for {_, page} <- Map.take(context, [:page_2, :page_3, :page_4]) do
        refute Enum.member?(result, fn pc -> pc[:page_id] == page.resource_id end)
      end
    end
  end

  describe "container_titles/1" do
    setup [:create_elixir_project]

    test "returns a map of resource IDs to titles for container resources", %{
      section: section,
      module_1: module_1,
      module_2: module_2,
      unit_1: unit_1
    } do
      result = Sections.container_titles(section)

      assert Map.get(result, unit_1.resource_id) == unit_1.title
      assert Map.get(result, module_1.resource_id) == module_1.title
      assert Map.get(result, module_2.resource_id) == module_2.title
    end
  end

  describe "get_parent_containers_map/2" do
    setup [:create_elixir_project]

    test "returns empty map for empty page_ids list", %{section: section} do
      result = Sections.get_parent_containers_map(section.id, [])
      assert result == %{}
    end

    test "returns empty map for nil section_id" do
      result = Sections.get_parent_containers_map(nil, [1, 2, 3])
      assert result == %{}
    end

    test "returns parent container info for pages in containers", %{
      section: section,
      page_1: page_1,
      page_2: page_2,
      page_3: page_3,
      module_1: module_1,
      module_2: module_2
    } do
      # Rebuild contained_pages to ensure the data is set up correctly
      {:ok, _} = Sections.rebuild_contained_pages(section)

      page_ids = [page_1.resource_id, page_2.resource_id, page_3.resource_id]
      result = Sections.get_parent_containers_map(section.id, page_ids)

      # Page 1 and Page 2 are in module_1, which is in unit_1
      # Should return module_1 (higher numbering_level = 2) as the parent
      assert Map.has_key?(result, page_1.resource_id)
      assert Map.has_key?(result, page_2.resource_id)

      page_1_parent = result[page_1.resource_id]
      assert page_1_parent.container_id == module_1.resource_id
      assert page_1_parent.numbering_level == 2
      assert page_1_parent.numbering_index == 1

      # Page 3 is in module_2, which is in unit_1
      assert Map.has_key?(result, page_3.resource_id)
      page_3_parent = result[page_3.resource_id]
      assert page_3_parent.container_id == module_2.resource_id
      assert page_3_parent.numbering_level == 2
      assert page_3_parent.numbering_index == 2
    end

    test "excludes pages in root container (numbering_level 0)", %{
      section: section,
      page_4: page_4
    } do
      # Rebuild contained_pages to ensure the data is set up correctly
      {:ok, _} = Sections.rebuild_contained_pages(section)

      # Page 4 is directly in root container
      result = Sections.get_parent_containers_map(section.id, [page_4.resource_id])

      # Root container has numbering_level 0, so it should not be included
      refute Map.has_key?(result, page_4.resource_id)
    end

    test "returns highest numbering_level parent when page has multiple containers", %{
      section: section,
      page_1: page_1,
      module_1: module_1,
      unit_1: unit_1
    } do
      # Rebuild contained_pages to ensure the data is set up correctly
      {:ok, _} = Sections.rebuild_contained_pages(section)

      # Page 1 is in module_1 (level 2) which is in unit_1 (level 1)
      # Should return module_1 (higher level) as the parent
      result = Sections.get_parent_containers_map(section.id, [page_1.resource_id])

      page_1_parent = result[page_1.resource_id]
      assert page_1_parent.container_id == module_1.resource_id
      assert page_1_parent.numbering_level == 2
      # Should not return unit_1 (level 1) since module_1 (level 2) is higher
      refute page_1_parent.container_id == unit_1.resource_id
    end

    test "handles pages that don't exist in section", %{section: section} do
      # Rebuild contained_pages to ensure the data is set up correctly
      {:ok, _} = Sections.rebuild_contained_pages(section)

      # Use non-existent page IDs
      result = Sections.get_parent_containers_map(section.id, [999_999, 999_998])
      assert result == %{}
    end

    test "excludes pages whose parent container's top-level unit is suppressed", %{
      section: section,
      page_1: page_1,
      page_2: page_2,
      page_3: page_3,
      unit_1: unit_1
    } do
      {:ok, _} = Sections.rebuild_contained_pages(section)

      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit_1.resource_id]})

      page_ids = [page_1.resource_id, page_2.resource_id, page_3.resource_id]
      result = Sections.get_parent_containers_map(section.id, page_ids)

      # module_1 and module_2 are both descendants of the suppressed unit_1, so pages nested
      # under either of them are treated the same as pages with no parent container at all.
      refute Map.has_key?(result, page_1.resource_id)
      refute Map.has_key?(result, page_2.resource_id)
      refute Map.has_key?(result, page_3.resource_id)
    end
  end

  describe "name_with_container_label/3" do
    test "returns just page title when parent_container_info is nil" do
      page_title = "Introduction Quiz"
      result = Sections.name_with_container_label(page_title, nil, %{})
      assert result == page_title
    end

    test "returns just page title when parent_container_info is nil with customizations" do
      page_title = "Introduction Quiz"
      customizations = %{unit: "Unidad", module: "Módulo"}
      result = Sections.name_with_container_label(page_title, nil, customizations)
      assert result == page_title
    end

    test "formats page title with unit container label and numbering" do
      page_title = "Introduction Quiz"
      parent_info = %{numbering_level: 1, numbering_index: 2}
      result = Sections.name_with_container_label(page_title, parent_info, nil)

      assert result == "Unit 2: Introduction Quiz"
    end

    test "formats page title with module container label and numbering" do
      page_title = "Quiz 1"
      parent_info = %{numbering_level: 2, numbering_index: 3}
      result = Sections.name_with_container_label(page_title, parent_info, nil)

      assert result == "Module 3: Quiz 1"
    end

    test "formats page title with section container label and numbering" do
      page_title = "Practice Exercise"
      parent_info = %{numbering_level: 3, numbering_index: 1}
      result = Sections.name_with_container_label(page_title, parent_info, nil)

      assert result == "Section 1: Practice Exercise"
    end

    test "respects custom container labels" do
      page_title = "Introduction Quiz"
      parent_info = %{numbering_level: 1, numbering_index: 2}
      customizations = %{unit: "Unidad", module: "Módulo", section: "Sección"}
      result = Sections.name_with_container_label(page_title, parent_info, customizations)

      assert result == "Unidad 2: Introduction Quiz"
    end

    test "respects custom module labels" do
      page_title = "Quiz 1"
      parent_info = %{numbering_level: 2, numbering_index: 3}
      customizations = %{unit: "Unidad", module: "Módulo", section: "Sección"}
      result = Sections.name_with_container_label(page_title, parent_info, customizations)

      assert result == "Módulo 3: Quiz 1"
    end

    test "respects custom section labels" do
      page_title = "Practice Exercise"
      parent_info = %{numbering_level: 3, numbering_index: 1}
      customizations = %{unit: "Unidad", module: "Módulo", section: "Sección"}
      result = Sections.name_with_container_label(page_title, parent_info, customizations)

      assert result == "Sección 1: Practice Exercise"
    end

    test "handles nil customizations by using defaults" do
      page_title = "Introduction Quiz"
      parent_info = %{numbering_level: 1, numbering_index: 2}
      result = Sections.name_with_container_label(page_title, parent_info, nil)

      assert result == "Unit 2: Introduction Quiz"
    end
  end

  describe "get_last_completed_or_started_assignments/3" do
    setup [:create_elixir_project]

    test "returns empty list if there are no completed or started pages", %{section: section} do
      assert Sections.get_last_completed_or_started_assignments(section, insert(:user).id, 3) ==
               []
    end

    test "returns last completed or started pages", %{
      section: section,
      page_1: page_1,
      page_2: page_2,
      page_3: page_3,
      page_4: page_4
    } do
      user = insert(:user)

      stub_current_time(~U[2024-04-22 20:00:00Z])

      set_progress(section.id, page_1.resource_id, user.id, 1.0, page_1,
        attempt_state: :evaluated,
        updated_at: ~U[2024-04-22 20:00:00Z]
      )

      stub_current_time(~U[2024-04-22 21:00:00Z])

      set_progress(section.id, page_2.resource_id, user.id, 0.5, page_2,
        attempt_state: :evaluated,
        updated_at: ~U[2024-04-22 21:00:00Z]
      )

      set_progress(section.id, page_3.resource_id, user.id, 0.3, page_3,
        attempt_state: :evaluated,
        updated_at: ~U[2024-04-22 22:00:00Z]
      )

      set_progress(section.id, page_4.resource_id, user.id, 0.5, page_4,
        attempt_state: :evaluated,
        updated_at: ~U[2024-04-22 22:30:00Z]
      )

      # Insert active resource attempt for Page 4
      initiate_resource_attempt(page_4, user, section, ~U[2024-04-22 23:00:00Z])

      # A newer attempt on the same revision in another section must not leak into this one
      other_section_access =
        insert(:resource_access,
          user: user,
          section: insert(:section),
          resource: page_4.resource
        )

      insert(:resource_attempt,
        resource_access: other_section_access,
        revision: page_4,
        lifecycle_state: :evaluated,
        extended_minutes: 30,
        updated_at: DateTime.utc_now() |> DateTime.add(1, :day) |> DateTime.truncate(:second)
      )

      [last_page, second_last_page] =
        Sections.get_last_completed_or_started_assignments(section, user.id, 2)

      # Returns Page 4 since it is the last started page
      assert last_page.slug == page_4.slug
      assert last_page.progress == 0.5
      assert last_page.score == 5.0
      assert last_page.out_of == 10.0
      assert last_page.last_attempt_state == :active
      assert last_page.last_attempt_extended_minutes == 0

      # Returns Page 3 since it is the second last completed page
      assert second_last_page.slug == page_3.slug
      assert second_last_page.progress == 0.3
      assert second_last_page.score == 5.0
      assert second_last_page.out_of == 10.0
      assert second_last_page.last_attempt_state == :evaluated
    end
  end

  describe "get_last_attempt_per_page_id/2" do
    setup do
      data = create_elixir_project(%{})

      # Enroll student
      user = insert(:user)
      Sections.enroll(user.id, data.section.id, [ContextRoles.get_role(:context_learner)])

      # Create attempts for resources
      set_progress(
        data.section.id,
        data.page_1.resource_id,
        user.id,
        1.0,
        data.page_1,
        attempt_state: :evaluated
      )

      set_progress(
        data.section.id,
        data.page_2.resource_id,
        user.id,
        1.0,
        data.page_2,
        attempt_state: :evaluated
      )

      # Newer attempt
      set_progress(data.section.id, data.page_2.resource_id, user.id, 0.5, data.page_2,
        attempt_state: :active
      )

      Map.put(data, :user, user)
    end

    test "fetches the latest attempt for each resource within a section", %{
      section: section,
      user: user,
      page_1: page_1,
      page_2: page_2
    } do
      result = Sections.get_last_attempt_per_page_id(section.slug, user.id)
      assert length(result) == 2
      # Check that the results contain the latest attempt states and ids
      assert Enum.any?(result, fn {id, %{state: state}} ->
               id == page_1.resource_id and state == :evaluated
             end)

      # Check that only the latest attempts are returned
      assert Enum.any?(result, fn {id, %{state: state}} ->
               id == page_2.resource_id and state == :active
             end)
    end

    test "includes the minutes the latest attempt was extended by", %{
      section: section,
      user: user,
      page_2: page_2
    } do
      Oli.Repo.update_all(
        from(a in Oli.Delivery.Attempts.Core.ResourceAttempt,
          where: a.lifecycle_state == :active
        ),
        set: [extended_minutes: 20]
      )

      result = Map.new(Sections.get_last_attempt_per_page_id(section.slug, user.id))

      assert %{state: :active, extended_minutes: 20} = result[page_2.resource_id]
    end

    test "returns an empty list when there are no attempts for the user", %{section: section} do
      invalid_user_id = -1
      assert Sections.get_last_attempt_per_page_id(section.slug, invalid_user_id) == []
    end

    test "returns an empty list when section does not exist", %{user: user} do
      assert Sections.get_last_attempt_per_page_id("invalid_section", user.id) == []
    end
  end

  describe "get_sections_containing_resources_of_given_project/1" do
    setup [:create_elixir_project, :create_maths_project]

    test "returns sections containing resources of the given project", %{
      maths_section: maths_section,
      project: elixir_project,
      publication: elixir_publication,
      maths_project: maths_project
    } do
      # the maths course has some content that belongs to the elixir project
      # (in other words, the maths course has been remixed with some elixir pages)
      insert(:section_project_publication, %{
        section: maths_section,
        project: elixir_project,
        publication: elixir_publication
      })

      sections_for_elixir_project =
        Sections.get_sections_containing_resources_of_given_project(elixir_project.id)

      assert length(sections_for_elixir_project) == 2

      sections_for_maths_project =
        Sections.get_sections_containing_resources_of_given_project(maths_project.id)

      assert length(sections_for_maths_project) == 1
    end

    test "returns an empty list when there are no sections containing resources of the given project" do
      assert Sections.get_sections_containing_resources_of_given_project(-1) == []
    end
  end

  describe "list_user_open_and_free_sections/1" do
    test "lists the courses the user is enrolled to, sorted by enrollment date descending" do
      user = insert(:user)

      # Create sections
      section_1 = insert(:section, title: "Elixir", open_and_free: true)
      section_2 = insert(:section, title: "Phoenix", open_and_free: true)
      section_3 = insert(:section, title: "LiveView", open_and_free: true)

      # Enroll user to sections in a different order as sections were created
      insert(:enrollment, %{
        section: section_2,
        user: user,
        inserted_at: ~U[2023-01-01 00:00:00Z],
        updated_at: ~U[2023-01-01 00:00:00Z]
      })

      insert(:enrollment, %{
        section: section_3,
        user: user,
        inserted_at: ~U[2023-01-02 00:00:00Z],
        updated_at: ~U[2023-01-02 00:00:00Z]
      })

      insert(:enrollment, %{
        section: section_1,
        user: user,
        inserted_at: ~U[2023-01-03 00:00:00Z],
        updated_at: ~U[2023-01-03 00:00:00Z]
      })

      # function returns sections sorted by enrollment date descending
      [s1, s3, s2] = Sections.list_user_open_and_free_sections(user)

      assert s1.title == "Elixir"
      assert s3.title == "LiveView"
      assert s2.title == "Phoenix"
    end

    test "retrieve open_and_free active sections by roles" do
      user = insert(:user)

      # Create sections
      section_1 = insert(:section, title: "Elixir", open_and_free: true, status: :active)
      section_2 = insert(:section, title: "Phoenix", open_and_free: true, status: :active)
      section_3 = insert(:section, title: "LiveView", open_and_free: true, status: :archived)

      Sections.enroll(user.id, section_1.id, [
        Lti_1p3.Roles.ContextRoles.get_role(:context_instructor)
      ])

      Sections.enroll(user.id, section_2.id, [
        Lti_1p3.Roles.ContextRoles.get_role(:context_learner)
      ])

      Sections.enroll(user.id, section_3.id, [
        Lti_1p3.Roles.ContextRoles.get_role(:context_learner)
      ])

      sections =
        Sections.get_open_and_free_active_sections_by_roles(user.id, [
          Lti_1p3.Roles.ContextRoles.get_role(:context_learner),
          Lti_1p3.Roles.ContextRoles.get_role(:context_instructor)
        ])

      assert length(sections) == 2
      section_ids = Enum.map(sections, & &1.id)
      assert section_1.id in section_ids
      assert section_2.id in section_ids
    end
  end

  describe "get_enrollment/2" do
    test "returns the enrollment for the specified section and user when the status is :enrolled" do
      user = insert(:user)
      section = insert(:section)

      insert(:enrollment, %{
        user: user,
        section: section,
        status: :enrolled
      })

      enrollment = Sections.get_enrollment(section.slug, user.id)
      assert enrollment.status == :enrolled
      assert enrollment.section_id == section.id
      assert enrollment.user_id == user.id

      # enrolments with status different than :enrolled are not returned
      user_2 = insert(:user)

      insert(:enrollment, %{
        user: user_2,
        section: section,
        status: :pending_confirmation
      })

      refute Sections.get_enrollment(section.slug, user_2.id)
    end

    test "returns the enrollment for the specified section when the opts is filter_by_status = false" do
      user = insert(:user)
      section = insert(:section)

      insert(:enrollment, %{
        user: user,
        section: section,
        status: :enrolled
      })

      enrollment = Sections.get_enrollment(section.slug, user.id, filter_by_status: false)
      assert enrollment.status == :enrolled
      assert enrollment.section_id == section.id
      assert enrollment.user_id == user.id

      user_2 = insert(:user)

      insert(:enrollment, %{
        user: user_2,
        section: section,
        status: :pending_confirmation
      })

      enrollment_2 = Sections.get_enrollment(section.slug, user_2.id, filter_by_status: false)
      assert enrollment_2.status == :pending_confirmation
      assert enrollment_2.section_id == section.id
      assert enrollment_2.user_id == user_2.id
    end
  end

  describe "get_alternatives_render_context/2" do
    test "loads the project slug and active enrollment with one query" do
      project = insert(:project)
      section = insert(:section, base_project: project, status: :active)
      user = insert(:user)
      enrollment = insert(:enrollment, section: section, user: user, status: :enrolled)
      parent = self()
      handler_id = "alternatives-render-context-query-count-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler_id,
        [:oli, :repo, :query],
        fn _, _, metadata, _ ->
          case metadata.query do
            "SELECT" <> _ -> send(parent, :alternatives_render_context_query)
            _ -> :ok
          end
        end,
        %{}
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      assert {project_slug, loaded_enrollment} =
               Sections.get_alternatives_render_context(section.id, user.id)

      assert project_slug == project.slug
      assert loaded_enrollment.id == enrollment.id
      assert_receive :alternatives_render_context_query
      refute_receive :alternatives_render_context_query
    end
  end

  describe "enroll/3" do
    test "enrolls a list of users to a section with the specified roles and status :enrolled by default" do
      user_1 = insert(:user)
      user_2 = insert(:user)
      section = insert(:section)

      Sections.enroll([user_1.id, user_2.id], section.id, [
        ContextRoles.get_role(:context_learner)
      ])

      user_1_enrollment =
        Sections.get_enrollment(section.slug, user_1.id) |> Oli.Repo.preload(:context_roles)

      user_2_enrollment =
        Sections.get_enrollment(section.slug, user_2.id) |> Oli.Repo.preload(:context_roles)

      assert user_1_enrollment.status == :enrolled
      assert user_1_enrollment.section_id == section.id

      assert hd(user_2_enrollment.context_roles).uri ==
               "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"

      assert user_2_enrollment.status == :enrolled
      assert user_2_enrollment.section_id == section.id

      assert hd(user_2_enrollment.context_roles).uri ==
               "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"
    end
  end

  describe "enroll/4" do
    test "enrolls a list of users to a section with the specified roles and defined status" do
      user_1 = insert(:user)
      user_2 = insert(:user)
      section = insert(:section)

      Sections.enroll(
        [user_1.id, user_2.id],
        section.id,
        [ContextRoles.get_role(:context_learner)],
        :pending_confirmation
      )

      user_1_enrollment =
        Sections.get_enrollment(section.slug, user_1.id, filter_by_status: false)
        |> Oli.Repo.preload(:context_roles)

      user_2_enrollment =
        Sections.get_enrollment(section.slug, user_2.id, filter_by_status: false)
        |> Oli.Repo.preload(:context_roles)

      assert user_1_enrollment.status == :pending_confirmation
      assert user_1_enrollment.section_id == section.id

      assert hd(user_2_enrollment.context_roles).uri ==
               "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"

      assert user_2_enrollment.status == :pending_confirmation
      assert user_2_enrollment.section_id == section.id

      assert hd(user_2_enrollment.context_roles).uri ==
               "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"
    end
  end

  describe "ensure_student_enrollment/2" do
    test "creates a learner enrollment when one does not exist" do
      user = insert(:user)
      section = insert(:section)

      assert {:ok, %{outcome: :created, enrollment: enrollment}} =
               Sections.ensure_student_enrollment(user.id, section.id)

      assert enrollment.user_id == user.id
      assert enrollment.section_id == section.id
      assert enrollment.status == :enrolled

      assert Enum.any?(
               enrollment.context_roles,
               &(&1.id == ContextRoles.get_role(:context_learner).id)
             )
    end

    test "reuses the existing learner enrollment without creating duplicates" do
      user = insert(:user)
      section = insert(:section)

      assert {:ok, %{outcome: :created}} = Sections.ensure_student_enrollment(user.id, section.id)

      assert {:ok, %{outcome: :reused, enrollment: enrollment}} =
               Sections.ensure_student_enrollment(user.id, section.id)

      count =
        Oli.Repo.aggregate(
          from(e in Oli.Delivery.Sections.Enrollment,
            where: e.user_id == ^user.id and e.section_id == ^section.id
          ),
          :count,
          :id
        )

      assert count == 1
      assert enrollment.status == :enrolled
      assert Enum.count(enrollment.context_roles) == 1
    end

    test "reactivates a suspended enrollment and adds the learner role when needed" do
      user = insert(:user)
      section = insert(:section)

      {:ok, enrollment} =
        Sections.enroll(
          user.id,
          section.id,
          [ContextRoles.get_role(:context_instructor)],
          :suspended
        )

      assert {:ok, %{outcome: :reused, enrollment: ensured}} =
               Sections.ensure_student_enrollment(user.id, section.id)

      assert ensured.id == enrollment.id
      assert ensured.status == :enrolled

      role_ids = Enum.map(ensured.context_roles, & &1.id)
      assert ContextRoles.get_role(:context_instructor).id in role_ids
      assert ContextRoles.get_role(:context_learner).id in role_ids
    end
  end

  describe "get_independent_enrollments_by_emails/2" do
    test "returns enrollments only for independent learner users" do
      section = insert(:section)
      independent_user = insert(:user, email: "shared@example.com", independent_learner: true)
      lti_user = insert(:user, email: "shared@example.com", independent_learner: false)

      Sections.enroll(independent_user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(lti_user.id, section.id, [ContextRoles.get_role(:context_learner)])

      enrollments =
        Sections.get_independent_enrollments_by_emails(section.slug, ["shared@example.com"])

      assert length(enrollments) == 1
      assert hd(enrollments).user_id == independent_user.id
    end
  end

  describe "get_section_resources_with_lti_activities/1" do
    setup do
      section = insert(:section)

      lti_deployment = insert(:lti_external_tool_activity_deployment)

      activity_registration =
        insert(:activity_registration,
          lti_external_tool_activity_deployment: lti_deployment
        )

      lti_activity_revision =
        insert(:revision,
          activity_type_id: activity_registration.id
        )

      lti_activity_resource = lti_activity_revision.resource

      lti_section_resource =
        insert(:section_resource,
          section: section,
          resource_id: lti_activity_resource.id,
          revision_id: lti_activity_revision.id
        )

      page_revision =
        insert(:revision,
          resource_type_id: ResourceType.id_for_page(),
          activity_refs: [lti_activity_resource.id]
        )

      page_section_resource =
        insert(:section_resource,
          section: section,
          resource_id: page_revision.resource_id,
          revision_id: page_revision.id
        )

      %{
        section: section,
        lti_activity_resource: lti_activity_resource,
        lti_section_resource: lti_section_resource,
        page_section_resource: page_section_resource,
        activity_registration: activity_registration
      }
    end

    test "returns empty map when section has no LTI activities" do
      empty_section = insert(:section)

      result = Sections.get_section_resources_with_lti_activities(empty_section)

      assert result == %{}
    end

    test "returns map of LTI activity registration IDs to section resources", %{
      section: section,
      activity_registration: activity_registration,
      page_section_resource: page_section_resource
    } do
      result = Sections.get_section_resources_with_lti_activities(section)

      assert is_map(result)
      assert map_size(result) == 1
      assert Map.has_key?(result, activity_registration.id)

      section_resources = result[activity_registration.id]
      assert is_list(section_resources)
      assert length(section_resources) == 1
      assert hd(section_resources).id == page_section_resource.id
    end

    test "handles multiple pages referencing the same LTI activity", %{
      section: section,
      lti_activity_resource: lti_activity_resource,
      activity_registration: activity_registration
    } do
      another_page_revision =
        insert(:revision,
          resource_type_id: ResourceType.id_for_page(),
          activity_refs: [lti_activity_resource.id]
        )

      another_page_section_resource =
        insert(:section_resource,
          section: section,
          resource_id: another_page_revision.resource_id,
          revision_id: another_page_revision.id
        )

      result = Sections.get_section_resources_with_lti_activities(section)

      section_resources = result[activity_registration.id]
      assert length(section_resources) == 2

      section_resource_ids = Enum.map(section_resources, & &1.id)
      assert Enum.member?(section_resource_ids, another_page_section_resource.id)
    end

    test "handles multiple LTI activities referenced by pages", %{
      section: section
    } do
      lti_deployment2 = insert(:lti_external_tool_activity_deployment)

      activity_registration2 =
        insert(:activity_registration,
          lti_external_tool_activity_deployment: lti_deployment2
        )

      lti_activity_revision2 =
        insert(:revision,
          activity_type_id: activity_registration2.id
        )

      lti_activity_resource2 = lti_activity_revision2.resource

      insert(:section_resource,
        section: section,
        resource_id: lti_activity_resource2.id,
        revision_id: lti_activity_revision2.id
      )

      page_revision =
        insert(:revision,
          resource_type_id: ResourceType.id_for_page(),
          activity_refs: [lti_activity_resource2.id]
        )

      page_section_resource =
        insert(:section_resource,
          section: section,
          resource_id: page_revision.resource_id,
          revision_id: page_revision.id
        )

      result = Sections.get_section_resources_with_lti_activities(section)

      assert map_size(result) == 2
      assert Map.has_key?(result, activity_registration2.id)

      section_resources = result[activity_registration2.id]
      assert length(section_resources) == 1
      assert hd(section_resources).id == page_section_resource.id
    end

    test "ignores pages that don't reference LTI activities", %{
      section: section,
      activity_registration: activity_registration
    } do
      page_revision =
        insert(:revision,
          resource_type_id: ResourceType.id_for_page(),
          activity_refs: []
        )

      insert(:section_resource,
        section: section,
        resource_id: page_revision.resource_id,
        revision_id: page_revision.id
      )

      result = Sections.get_section_resources_with_lti_activities(section)

      assert is_map(result)
      assert map_size(result) == 1
      assert Map.has_key?(result, activity_registration.id)
    end
  end

  describe "create_section_resources/2" do
    setup do
      author = insert(:author)
      project = insert(:project, authors: [author])

      # Create revisions with different retake_mode values
      page_1_revision =
        insert(:revision,
          resource_type_id: ResourceType.get_id_by_type("page"),
          title: "Page 1",
          retake_mode: :normal
        )

      page_2_revision =
        insert(:revision,
          resource_type_id: ResourceType.get_id_by_type("page"),
          title: "Page 2",
          retake_mode: :targeted
        )

      module_1_revision =
        insert(:revision, %{
          resource_type_id: ResourceType.get_id_by_type("container"),
          children: [page_1_revision.resource_id, page_2_revision.resource_id],
          title: "Module 1"
        })

      container_revision =
        insert(:revision, %{
          resource_type_id: ResourceType.get_id_by_type("container"),
          children: [module_1_revision.resource_id],
          title: "Root Container"
        })

      all_revisions = [page_1_revision, page_2_revision, module_1_revision, container_revision]

      Enum.each(all_revisions, fn revision ->
        insert(:project_resource, %{
          project_id: project.id,
          resource_id: revision.resource_id
        })
      end)

      publication =
        insert(:publication, %{project: project, root_resource_id: container_revision.resource_id})

      Enum.each(all_revisions, fn revision ->
        insert(:published_resource, %{
          publication: publication,
          resource: revision.resource,
          revision: revision,
          author: author
        })
      end)

      section =
        insert(:section,
          base_project: project,
          title: "Test Course"
        )

      %{
        section: section,
        publication: publication,
        page_1_revision: page_1_revision,
        page_2_revision: page_2_revision
      }
    end

    test "creates all section resources for the section and publication", %{
      section: section,
      publication: publication
    } do
      {:ok, section} = Sections.create_section_resources(section, publication)
      section_resources = Sections.get_section_resources(section.id)
      assert length(section_resources) == 4
    end

    test "section resources have correct retake_mode from revision", %{
      section: section,
      publication: publication,
      page_1_revision: page_1_revision,
      page_2_revision: page_2_revision
    } do
      {:ok, section} = Sections.create_section_resources(section, publication)
      sr1 = Sections.get_section_resource(section.id, page_1_revision.resource_id)
      sr2 = Sections.get_section_resource(section.id, page_2_revision.resource_id)
      assert sr1.retake_mode == :normal
      assert sr2.retake_mode == :targeted
    end
  end

  describe "LinkedActivities.get_activities_for_objective/2" do
    setup do
      setup_objectives_and_activities_test()
    end

    test "returns activities for objective A", %{
      section: section,
      objectives: %{objective_a: objective_a},
      activities: activities
    } do
      result = LinkedActivities.get_activities_for_objective(section, objective_a.resource_id)

      # Includes objective A and activities attached to its sub-objectives.
      assert length(result) == 3

      activity = Enum.find(result, &(&1.resource_id == activities.page_1_mcq_1.resource_id))
      assert activity.resource_id == activities.page_1_mcq_1.resource_id
      assert activity.title == "Page 1 MCQ 1"
      assert activity.question_stem == "What is the capital of France?"
      assert activity.attempts == 0
      assert is_nil(activity.percent_correct)
      assert is_nil(activity.avg_score)
    end

    test "indexes only the objective's own activities by page", %{
      section: section,
      objectives: %{objective_a: objective_a},
      activities: activities
    } do
      page =
        insert(:revision,
          resource_type_id: ResourceType.id_for_page(),
          title: "Mixed objectives page",
          activity_refs: [
            activities.page_1_mcq_1.resource_id,
            activities.page_4_mcq_1.resource_id
          ],
          graded: false
        )

      insert(:section_resource,
        section: section,
        project: section.base_project,
        resource_id: page.resource_id,
        revision_id: page.id,
        resource_type_id: ResourceType.id_for_page(),
        hidden: false
      )

      Oli.Delivery.DepotCoordinator.clear(
        Oli.Delivery.Sections.SectionResourceDepot.depot_desc(),
        section.id
      )

      handler = {__MODULE__, make_ref()}
      parent = self()

      :ok =
        :telemetry.attach(
          handler,
          [:oli, :delivery, :linked_activities, :load],
          fn _, _, metadata, _ -> send(parent, {handler, metadata}) end,
          nil
        )

      on_exit(fn -> :telemetry.detach(handler) end)

      result = LinkedActivities.get_activities_for_objective(section, objective_a.resource_id)

      assert_received {^handler, %{activity_count: activity_count, page_group_count: page_groups}}
      assert activity_count == length(result)
      assert activities.page_1_mcq_1.resource_id in Enum.map(result, & &1.resource_id)
      refute activities.page_4_mcq_1.resource_id in Enum.map(result, & &1.resource_id)
      assert page_groups == 1
    end

    test "returns activities for objective C (multiple activities)", %{
      section: section,
      objectives: %{objective_c: objective_c},
      activities: activities
    } do
      result = LinkedActivities.get_activities_for_objective(section, objective_c.resource_id)

      # Should return 3 activities that have objective C:
      # - page_1_mcq_4 (has both objective_b and objective_c)
      # - page_4_mcq_1 (has objective_c)
      # - page_5_mcq (has objective_c)
      assert length(result) == 3

      activity_ids = Enum.map(result, & &1.resource_id)
      assert activities.page_1_mcq_4.resource_id in activity_ids
      assert activities.page_4_mcq_1.resource_id in activity_ids
      assert activities.page_5_mcq.resource_id in activity_ids
    end

    test "returns activities for objective D (graded and practice)", %{
      section: section,
      objectives: %{objective_d: objective_d},
      activities: activities
    } do
      result = LinkedActivities.get_activities_for_objective(section, objective_d.resource_id)

      # Should return 2 activities that have objective D:
      # - page_4_mcq_2 (graded)
      # - page_6_mcq (practice)
      assert length(result) == 2

      activity_ids = Enum.map(result, & &1.resource_id)
      assert activities.page_4_mcq_2.resource_id in activity_ids
      assert activities.page_6_mcq.resource_id in activity_ids
    end

    test "returns activities for sub-objective A.1", %{
      section: section,
      objectives: %{sub_objective_a1: sub_objective_a1},
      activities: activities
    } do
      result =
        LinkedActivities.get_activities_for_objective(section, sub_objective_a1.resource_id)

      # Should return 1 activity that has sub-objective A.1
      assert length(result) == 1

      activity = List.first(result)
      assert activity.resource_id == activities.page_1_mcq_2.resource_id
      assert activity.title == "Page 1 MCQ 2"
      assert activity.question_stem == "What is 2 + 2?"
    end

    test "returns empty list for non-existent objective", %{section: section} do
      non_existent_objective_id = 99999
      result = LinkedActivities.get_activities_for_objective(section, non_existent_objective_id)

      assert result == []
    end

    test "handles activities with no question stem", %{
      section: section,
      objectives: %{objective_a: objective_a},
      author: author,
      publication: publication
    } do
      # Create activity with no stem
      activity_no_stem =
        insert(:revision,
          resource_type_id: ResourceType.id_for_activity(),
          title: "Activity No Stem",
          content: %{},
          objectives: %{"1" => [objective_a.resource_id]}
        )

      # Add to publication only (not as a project resource since activities are contained in pages)
      insert(:published_resource, %{
        publication: publication,
        resource: activity_no_stem.resource,
        revision: activity_no_stem,
        author: author
      })

      # Create section resource for the new activity
      {:ok, _} =
        Sections.Updates.ensure_section_resource_exists(
          section.slug,
          activity_no_stem.resource_id
        )

      {:ok, _} = Sections.rebuild_contained_pages(section)
      Sections.rebuild_contained_objectives(section)
      Sections.PostProcessing.apply(section, :all)

      result = LinkedActivities.get_activities_for_objective(section, objective_a.resource_id)

      # Should now return 4 activities (direct + two sub-objective activities + new one)
      assert length(result) == 4

      activity_no_stem_result =
        Enum.find(result, &(&1.resource_id == activity_no_stem.resource_id))

      assert activity_no_stem_result.question_stem == "No question stem available"
    end

    test "returns activities with zero attempts when no attempts exist", %{
      section: section,
      objectives: %{objective_a: objective_a}
    } do
      result = LinkedActivities.get_activities_for_objective(section, objective_a.resource_id)

      # All activities should have no measured score when no attempts exist
      assert length(result) > 0

      Enum.each(result, fn activity ->
        assert activity.attempts == 0
        assert is_nil(activity.percent_correct)
        assert is_nil(activity.avg_score)
      end)
    end

    test "calculates attempts and percent correct accurately", %{
      section: section,
      objectives: %{objective_a: objective_a},
      activities: activities,
      pages: %{page_1: page_1}
    } do
      # Create test students
      student1 = insert(:user)
      student2 = insert(:user)

      # Enroll students in section
      Sections.enroll(student1.id, section.id, [
        Lti_1p3.Roles.ContextRoles.get_role(:context_learner)
      ])

      Sections.enroll(student2.id, section.id, [
        Lti_1p3.Roles.ContextRoles.get_role(:context_learner)
      ])

      # Get activities for objective A initially
      result = LinkedActivities.get_activities_for_objective(section, objective_a.resource_id)
      first_activity = List.first(result)

      # Initially there is no measured score
      assert first_activity.attempts == 0
      assert is_nil(first_activity.percent_correct)
      assert is_nil(first_activity.avg_score)

      # Create some attempts using the helper function
      # Student 1: 2 attempts, 1 correct (50%)
      create_attempt(student1, section, page_1, %{
        activities.page_1_mcq_1.resource_id => %{score: 0.0, out_of: 1.0}
      })

      create_attempt(student1, section, page_1, %{
        activities.page_1_mcq_1.resource_id => %{score: 1.0, out_of: 1.0}
      })

      # Student 2: 1 attempt, 1 correct (100%)
      create_attempt(student2, section, page_1, %{
        activities.page_1_mcq_1.resource_id => %{score: 1.0, out_of: 1.0}
      })

      # Get fresh results after creating attempts
      updated_result =
        LinkedActivities.get_activities_for_objective(section, objective_a.resource_id)

      updated_activity =
        Enum.find(updated_result, &(&1.resource_id == activities.page_1_mcq_1.resource_id))

      # Verify calculations: 3 total attempts, 2 correct = 66.67%
      assert updated_activity.attempts == 3
      assert_in_delta updated_activity.percent_correct, 66.67, 0.1
    end

    test "reports section-wide summary counts once for an activity placed on several pages", %{
      section: section,
      objectives: %{objective_a: objective_a},
      activities: activities
    } do
      activity = activities.page_1_mcq_1

      # Deliver two extra pages that both reference the same activity, so it resolves through
      # more than one page context.
      host_pages =
        for title <- ["First host page", "Second host page"] do
          page =
            insert(:revision,
              resource_type_id: ResourceType.id_for_page(),
              title: title,
              activity_refs: [activity.resource_id],
              graded: false
            )

          insert(:section_resource,
            section: section,
            project: section.base_project,
            resource_id: page.resource_id,
            revision_id: page.id,
            resource_type_id: ResourceType.id_for_page(),
            hidden: false
          )

          page
        end

      Oli.Delivery.DepotCoordinator.clear(
        Oli.Delivery.Sections.SectionResourceDepot.depot_desc(),
        section.id
      )

      # A single section-wide summary row holds the totals for the activity. `ResourceSummary`
      # is scoped to the section and not to the page, so it must be read once per activity:
      # reading it once per containing page and summing would report twice these counts.
      Oli.Repo.insert!(%Oli.Analytics.Summary.ResourceSummary{
        project_id: -1,
        section_id: section.id,
        user_id: -1,
        resource_id: activity.resource_id,
        part_id: "1",
        num_attempts: 10,
        num_correct: 4
      })

      part_response =
        Oli.Repo.insert!(%Oli.Analytics.Summary.ResourcePartResponse{
          resource_id: activity.resource_id,
          part_id: "1",
          response: "choice_a",
          label: "A"
        })

      # Response rows are what tie an activity to a page, so one per host page is required for
      # the page-scoped summary lookup to resolve this activity at all.
      for page <- host_pages do
        Oli.Repo.insert!(%Oli.Analytics.Summary.ResponseSummary{
          project_id: -1,
          section_id: section.id,
          page_id: page.resource_id,
          activity_id: activity.resource_id,
          part_id: "1",
          resource_part_response_id: part_response.id,
          count: 1
        })
      end

      contexts =
        LinkedActivities.resolve_context(section.id, objective_a.resource_id)
        |> elem(1)
        |> Map.fetch!(:activity_page_contexts)
        |> Map.get(activity.resource_id, [])

      assert length(contexts) > 1,
             "expected more than one page context, got #{length(contexts)}"

      row =
        LinkedActivities.get_activities_for_objective(section, objective_a.resource_id)
        |> Enum.find(&(&1.resource_id == activity.resource_id))

      assert row.attempts == 10, "section-wide attempts were counted more than once"
      assert row.percent_correct == 40.0
    end

    test "sums every part of a multi-part activity, as the detail pane does", %{
      section: section,
      objectives: %{objective_a: objective_a},
      activities: activities
    } do
      activity = activities.page_1_mcq_1

      for {part_id, attempts, correct} <- [{"1", 10, 10}, {"2", 5, 2}] do
        Oli.Repo.insert!(%Oli.Analytics.Summary.ResourceSummary{
          project_id: -1,
          section_id: section.id,
          user_id: -1,
          resource_id: activity.resource_id,
          part_id: part_id,
          num_attempts: attempts,
          num_correct: correct
        })
      end

      row =
        LinkedActivities.get_activities_for_objective(section, objective_a.resource_id)
        |> Enum.find(&(&1.resource_id == activity.resource_id))

      assert row.attempts == 15
      assert row.percent_correct == 80.0
    end
  end

  describe "get_objectives_and_subobjectives/2" do
    setup do
      setup_objectives_and_activities_test()
    end

    test "returns objectives and subobjectives with default options", %{
      section: section,
      objectives: %{objective_a: objective_a, objective_b: objective_b}
    } do
      result = Sections.get_objectives_and_subobjectives(section)

      # Should return 8 items: 4 top-level objectives + 4 subobjectives. The fifth top-level
      # objective is not contained by any page or activity, so it is not part of the course
      # as it is currently delivered.
      assert length(result) == 8

      # Find top-level objectives
      top_level_a = Enum.find(result, &(&1.objective_resource_id == objective_a.resource_id))
      top_level_b = Enum.find(result, &(&1.objective_resource_id == objective_b.resource_id))

      # Verify top-level objective A structure
      assert top_level_a.objective == "Objective A"
      assert top_level_a.objective_resource_id == objective_a.resource_id
      assert top_level_a.subobjective == nil
      assert top_level_a.subobjective_resource_id == nil
      assert top_level_a.student_proficiency_subobj == nil
      assert top_level_a.section_id == section.id
      assert is_list(top_level_a.container_ids)

      # Verify top-level objective B structure
      assert top_level_b.objective == "Objective B"
      assert top_level_b.objective_resource_id == objective_b.resource_id
      assert top_level_b.subobjective == nil
      assert top_level_b.subobjective_resource_id == nil
      assert top_level_b.student_proficiency_subobj == nil
      assert top_level_b.section_id == section.id
      assert is_list(top_level_b.container_ids)

      # Find subobjectives
      subobjectives = Enum.filter(result, &(&1.subobjective != nil))
      assert length(subobjectives) == 4

      sub_a1 = Enum.find(subobjectives, &(&1.subobjective == "Sub-objective A.1"))
      sub_a2 = Enum.find(subobjectives, &(&1.subobjective == "Sub-objective A.2"))
      sub_b1 = Enum.find(subobjectives, &(&1.subobjective == "Sub-objective B.1"))
      sub_b2 = Enum.find(subobjectives, &(&1.subobjective == "Sub-objective B.2"))

      # Verify subobjective structure
      assert sub_a1.objective == "Objective A"
      assert sub_a1.objective_resource_id == objective_a.resource_id
      assert sub_a1.subobjective == "Sub-objective A.1"
      assert sub_a1.subobjective_resource_id != nil
      assert sub_a1.section_id == section.id
      assert is_list(sub_a1.container_ids)

      assert sub_a2.objective == "Objective A"
      assert sub_a2.objective_resource_id == objective_a.resource_id
      assert sub_a2.subobjective == "Sub-objective A.2"
      assert sub_a2.subobjective_resource_id != nil
      assert sub_a2.section_id == section.id
      assert is_list(sub_a2.container_ids)

      assert sub_b1.objective == "Objective B"
      assert sub_b1.objective_resource_id == objective_b.resource_id
      assert sub_b1.subobjective == "Sub-objective B.1"
      assert sub_b1.subobjective_resource_id != nil
      assert sub_b1.section_id == section.id
      assert is_list(sub_b1.container_ids)

      assert sub_b2.objective == "Objective B"
      assert sub_b2.objective_resource_id == objective_b.resource_id
      assert sub_b2.subobjective == "Sub-objective B.2"
      assert sub_b2.subobjective_resource_id != nil
      assert sub_b2.section_id == section.id
      assert is_list(sub_b2.container_ids)
    end

    test "confidence is nil for naive sections", %{section: section} do
      assert section.learning_model_version == :naive

      result = Sections.get_objectives_and_subobjectives(section)

      assert Enum.all?(result, &(&1.confidence_obj == nil))
      assert Enum.all?(result, &(&1.confidence_subobj == nil))
    end

    test "excludes subobjectives when exclude_sub_objectives is true", %{
      section: section,
      objectives: %{objective_a: objective_a, objective_b: objective_b}
    } do
      result = Sections.get_objectives_and_subobjectives(section, exclude_sub_objectives: true)

      # Should return only the 4 contained top-level objectives
      assert length(result) == 4

      # Verify only top-level objectives are returned
      objective_ids = Enum.map(result, & &1.objective_resource_id)
      assert objective_a.resource_id in objective_ids
      assert objective_b.resource_id in objective_ids

      # Verify no subobjectives are included
      subobjectives = Enum.filter(result, &(&1.subobjective != nil))
      assert length(subobjectives) == 0
    end

    test "includes related activities count when include_related_activities_count is true", %{
      section: section,
      objectives: %{objective_a: objective_a, objective_b: objective_b}
    } do
      result =
        Sections.get_objectives_and_subobjectives(section, include_related_activities_count: true)

      # Find top-level objectives
      top_level_a = Enum.find(result, &(&1.objective_resource_id == objective_a.resource_id))
      top_level_b = Enum.find(result, &(&1.objective_resource_id == objective_b.resource_id))

      # Verify related_activities_count is included
      assert Map.has_key?(top_level_a, :related_activities_count)
      assert Map.has_key?(top_level_b, :related_activities_count)

      # Objective A: page_1_mcq_1 plus one activity under each of its two sub-objectives
      assert top_level_a.related_activities_count == 3

      # Objective B: page_1_mcq_4 plus one activity under each of its two sub-objectives
      assert top_level_b.related_activities_count == 3

      # Find subobjectives and verify they also have the count
      subobjectives = Enum.filter(result, &(&1.subobjective != nil))

      Enum.each(subobjectives, fn sub ->
        assert Map.has_key?(sub, :related_activities_count)
        assert is_integer(sub.related_activities_count)
      end)
    end

    test "the count matches the destination page for a sub-objective missing containment records",
         %{
           section: section,
           objectives: %{objective_a: objective_a, sub_objective_a2: sub_objective_a2}
         } do
      drop_containment_records(section, sub_objective_a2)

      result =
        Sections.get_objectives_and_subobjectives(section, include_related_activities_count: true)

      refute Enum.any?(result, &(&1.subobjective_resource_id == sub_objective_a2.resource_id))

      parent_row =
        Enum.find(
          result,
          &(&1.objective_resource_id == objective_a.resource_id and is_nil(&1.subobjective))
        )

      assert parent_row.related_activities_count == 3

      {:ok, context} = LinkedActivities.resolve_context(section.id, objective_a.resource_id)

      assert length(context.activity_ids) == parent_row.related_activities_count
    end

    test "a parent whose projected children were cleared counts only its own activities", %{
      section: section,
      objectives: %{objective_a: objective_a}
    } do
      clear_projected_children(section, objective_a)

      parent_row =
        Sections.get_objectives_and_subobjectives(section,
          include_related_activities_count: true
        )
        |> Enum.find(
          &(&1.objective_resource_id == objective_a.resource_id and is_nil(&1.subobjective))
        )

      assert parent_row.related_activities_count == 1

      {:ok, context} = LinkedActivities.resolve_context(section.id, objective_a.resource_id)

      assert length(context.activity_ids) == parent_row.related_activities_count
    end

    test "filters by student_id when provided", %{
      section: section,
      objectives: %{objective_a: objective_a, sub_objective_a1: sub_objective_a1}
    } do
      student = insert(:user)
      objective_type_id = ResourceType.id_for_objective()

      insert(:resource_summary, %{
        project_id: -1,
        section_id: section.id,
        user_id: student.id,
        resource_id: objective_a.resource_id,
        resource_type_id: objective_type_id,
        part_id: "unknown",
        num_correct: 3,
        num_attempts: 3,
        num_hints: 0,
        num_first_attempts: 3,
        num_first_attempts_correct: 3
      })

      insert(:resource_summary, %{
        project_id: -1,
        section_id: section.id,
        user_id: student.id,
        resource_id: sub_objective_a1.resource_id,
        resource_type_id: objective_type_id,
        part_id: "unknown",
        num_correct: 0,
        num_attempts: 3,
        num_hints: 0,
        num_first_attempts: 3,
        num_first_attempts_correct: 0
      })

      result = Sections.get_objectives_and_subobjectives(section, student_id: student.id)

      top_level_a = Enum.find(result, &(&1.objective_resource_id == objective_a.resource_id))
      assert top_level_a != nil
      assert top_level_a.section_id == section.id

      # objective_a has Sub-LOs (sub_objective_a1 and sub_objective_a2), so its
      # displayed proficiency now reflects its Sub-LOs' combined evidence in
      # addition to its own directly-tagged evidence — always combined, never
      # excluded, per a deliberate product decision (Darren Siegel, Slack,
      # 2026-09-01, "Option B" in
      # docs/exec-plans/current/epics/learning_model_v2/lo_aggregation/parent_evidence_aggregation_options.md):
      # objective_a's own evidence (3/3 first attempts, proficiency 1.0) and
      # sub_objective_a1's evidence (0/3, proficiency 0.2) combine as
      # (1.0*3 + 0.2*3) / (3+3) = 0.6 => "Medium" (sub_objective_a2 has no
      # evidence and contributes nothing). Previously this showed only
      # objective_a's own evidence directly ("High"), ignoring its Sub-LOs
      # entirely.
      assert top_level_a.student_proficiency_obj == "Medium"
      assert top_level_a.student_proficiency_obj_dist == nil

      sub_a1 = Enum.find(result, &(&1.subobjective == "Sub-objective A.1"))
      assert sub_a1 != nil
      # student_proficiency_obj on a sub-objective's row always mirrors its
      # parent's (combined) proficiency, not the sub-objective's own.
      assert sub_a1.student_proficiency_obj == "Medium"
      # student_proficiency_subobj is sub_objective_a1's own proficiency. It
      # is itself a leaf (no Sub-LOs of its own), so it is unaffected by the
      # parent's combined value.
      assert sub_a1.student_proficiency_subobj == "Low"
      assert sub_a1.student_proficiency_subobj_dist == nil
    end

    test "reflects incomplete coverage instead of ignoring an under-evidenced Sub-LO", %{
      section: section,
      objectives: %{
        objective_a: objective_a,
        sub_objective_a1: sub_objective_a1,
        sub_objective_a2: sub_objective_a2
      }
    } do
      student = insert(:user)
      objective_type_id = ResourceType.id_for_objective()

      # sub_objective_a1: well-attempted, perfect proficiency.
      insert(:resource_summary, %{
        project_id: -1,
        section_id: section.id,
        user_id: student.id,
        resource_id: sub_objective_a1.resource_id,
        resource_type_id: objective_type_id,
        part_id: "unknown",
        num_correct: 10,
        num_attempts: 10,
        num_hints: 0,
        num_first_attempts: 10,
        num_first_attempts_correct: 10
      })

      # sub_objective_a2: under-evidenced (attempted, but with a thin, nonzero
      # count), not wholly unattempted. This distinguishes "correctly weighted
      # in" from "silently dropped": a zero-count child can't change a weighted
      # average by definition, so testing only that case wouldn't prove
      # anything (see the aggregate_weighted_proficiency/1 unit tests for that
      # boundary case instead).
      insert(:resource_summary, %{
        project_id: -1,
        section_id: section.id,
        user_id: student.id,
        resource_id: sub_objective_a2.resource_id,
        resource_type_id: objective_type_id,
        part_id: "unknown",
        num_correct: 0,
        num_attempts: 5,
        num_hints: 0,
        num_first_attempts: 5,
        num_first_attempts_correct: 0
      })

      result =
        Sections.get_objectives_and_subobjectives(section, student_id: student.id)
        |> Enum.find(&(&1.objective_resource_id == objective_a.resource_id))

      # If sub_objective_a2's under-evidenced result were silently dropped,
      # objective_a would be computed as if only sub_objective_a1 existed:
      # proficiency 1.0 => "High". Correctly weighting both Sub-LOs together
      # instead yields (1.0*10 + 0.2*5) / 15 = 0.733 => "Medium" — a different
      # bucket, so this test actually discriminates between the two outcomes.
      # (0.2, not 0.0, because the naive formula gives 0.2 partial credit per
      # incorrect first attempt rather than 0 — see the SQL fragment in
      # Metrics.raw_proficiency_per_student_for_objective/3: sub_objective_a2's
      # 0 correct out of 5 first attempts is (1.0*0 + 0.2*5) / 5 = 0.2, not
      # 0.0.)
      assert result.student_proficiency_obj == "Medium"
    end

    test "a leaf Learning Objective with no Sub-LOs uses only its own evidence, unaffected by aggregation",
         %{section: section, objectives: %{objective_c: objective_c}} do
      student = insert(:user)
      objective_type_id = ResourceType.id_for_objective()

      insert(:resource_summary, %{
        project_id: -1,
        section_id: section.id,
        user_id: student.id,
        resource_id: objective_c.resource_id,
        resource_type_id: objective_type_id,
        part_id: "unknown",
        num_correct: 2,
        num_attempts: 4,
        num_hints: 0,
        num_first_attempts: 4,
        num_first_attempts_correct: 2
      })

      result =
        Sections.get_objectives_and_subobjectives(section, student_id: student.id)
        |> Enum.find(&(&1.objective_resource_id == objective_c.resource_id))

      assert objective_c.children == []
      # (1.0*2 + 0.2*2) / 4 = 0.6 => "Medium", identical to reading
      # objective_c's own evidence directly (no Sub-LOs to combine).
      assert result.student_proficiency_obj == "Medium"
    end

    test "returns proficiency data with correct structure", %{section: section} do
      result = Sections.get_objectives_and_subobjectives(section)

      # All results should have proficiency data
      Enum.each(result, fn item ->
        assert Map.has_key?(item, :student_proficiency_obj)
        assert Map.has_key?(item, :student_proficiency_obj_dist)
        assert is_map(item.student_proficiency_obj_dist)

        # If it's a subobjective, it should also have subobjective proficiency
        if item.subobjective != nil do
          assert Map.has_key?(item, :student_proficiency_subobj)
          assert Map.has_key?(item, :student_proficiency_subobj_dist)
          assert is_map(item.student_proficiency_subobj_dist)
        end
      end)
    end

    test "handles objective proficiency summaries for non-enrolled users without crashing", %{
      section: section,
      objectives: %{objective_a: objective_a}
    } do
      # Reproduces production issue: summary rows exist, but none belong to enrolled students.
      assert Sections.enrolled_student_ids(section.slug) == []

      non_enrolled_user = insert(:user)
      objective_type_id = ResourceType.id_for_objective()

      insert(:resource_summary, %{
        project_id: -1,
        section_id: section.id,
        user_id: non_enrolled_user.id,
        resource_id: objective_a.resource_id,
        resource_type_id: objective_type_id,
        part_id: "unknown",
        num_correct: 1,
        num_attempts: 1,
        num_hints: 0,
        num_first_attempts: 1,
        num_first_attempts_correct: 1
      })

      result = Sections.get_objectives_and_subobjectives(section)

      top_level_a = Enum.find(result, &(&1.objective_resource_id == objective_a.resource_id))
      assert top_level_a.student_proficiency_obj == "Not enough data"
      assert top_level_a.student_proficiency_obj_dist == %{"Not enough data" => 0}
    end

    test "handles section with no objectives", %{section: section} do
      # Create a section with no objectives
      empty_section = insert(:section, base_project: section.base_project)

      result = Sections.get_objectives_and_subobjectives(empty_section)
      assert result == []
    end

    test "excludes objectives that no active page or activity references", %{
      section: section,
      objectives: %{objective_no_activities: objective_no_activities}
    } do
      result =
        Sections.get_objectives_and_subobjectives(section, include_related_activities_count: true)

      refute Enum.any?(
               result,
               &(&1.objective_resource_id == objective_no_activities.resource_id)
             )
    end

    test "excludes uncontained objectives for the individual student view", %{
      section: section,
      objectives: %{
        objective_a: objective_a,
        objective_no_activities: objective_no_activities
      }
    } do
      student = insert(:user)
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      result = Sections.get_objectives_and_subobjectives(section, student_id: student.id)

      assert Enum.any?(result, &(&1.objective_resource_id == objective_a.resource_id))

      refute Enum.any?(
               result,
               &(&1.objective_resource_id == objective_no_activities.resource_id)
             )
    end

    test "preserves a parent objective when only one of its subobjectives is contained", %{
      section: section,
      objectives: %{
        objective_a: objective_a,
        sub_objective_a1: sub_objective_a1,
        sub_objective_a2: sub_objective_a2
      }
    } do
      # Objective A is attached to "Page 1 MCQ 1", A.1 to "Page 1 MCQ 2" and A.2 to "Page 1 MCQ 3".
      # Dropping the containment of the parent and of A.2 leaves A.1 as the only contained member
      # of the tree, which is the case where the parent must still be reported.
      uncontained_ids = [objective_a.resource_id, sub_objective_a2.resource_id]

      from(co in ContainedObjective,
        where:
          co.section_id == ^section.id and
            co.objective_id in ^uncontained_ids
      )
      |> Oli.Repo.delete_all()

      result = Sections.get_objectives_and_subobjectives(section)

      parent_row =
        Enum.find(
          result,
          &(&1.objective_resource_id == objective_a.resource_id and is_nil(&1.subobjective))
        )

      assert parent_row != nil
      assert parent_row.objective == "Objective A"

      assert Enum.any?(
               result,
               &(&1.subobjective_resource_id == sub_objective_a1.resource_id)
             )

      refute Enum.any?(
               result,
               &(&1.subobjective_resource_id == sub_objective_a2.resource_id)
             )

      # The preserved parent must not depend on whether subobjectives are expanded.
      assert Sections.get_objectives_and_subobjectives(section, exclude_sub_objectives: true)
             |> Enum.any?(&(&1.objective_resource_id == objective_a.resource_id))
    end

    test "JIT projection repairs objective hierarchy before depot reads",
         %{
           section: section,
           objectives: %{objective_a: objective_a}
         } do
      objective_type_id = ResourceType.id_for_objective()

      from(sr in SectionResource,
        where:
          sr.section_id == ^section.id and
            sr.resource_type_id == ^objective_type_id and
            sr.resource_id == ^objective_a.resource_id
      )
      |> Oli.Repo.update_all(set: [children: []])

      from(s in Oli.Delivery.Sections.Section, where: s.id == ^section.id)
      |> Oli.Repo.update_all(set: [section_resource_migration_version: 1])

      result = Sections.get_objectives_and_subobjectives(section)

      top_level_a = Enum.find(result, &(&1.objective_resource_id == objective_a.resource_id))
      sub_a1 = Enum.find(result, &(&1.subobjective == "Sub-objective A.1"))
      sub_a2 = Enum.find(result, &(&1.subobjective == "Sub-objective A.2"))

      assert top_level_a != nil
      assert sub_a1 != nil
      assert sub_a1.objective_resource_id == objective_a.resource_id
      assert sub_a2 != nil
      assert sub_a2.objective_resource_id == objective_a.resource_id

      projected_parent =
        Oli.Repo.get_by!(SectionResource,
          section_id: section.id,
          resource_id: objective_a.resource_id
        )

      assert projected_parent.children != []
    end
  end

  describe "get_objectives_and_subobjectives/2 for a section built from a publication with deleted objectives" do
    setup [:create_project_with_objectives]

    test "omits an objective deleted in authoring before the section was created", %{
      project: project,
      publication: publication,
      obj_revision_1: obj_revision_1,
      obj_revision_2: obj_revision_2
    } do
      %{authors: [author]} = project

      # The author deletes Objective 2 and detaches it from Page 2.
      {:ok, _} =
        Oli.Resources.update_revision(obj_revision_2, %{deleted: true, author_id: author.id})

      page_2 = Oli.Repo.one!(from(r in Revision, where: r.slug == "page_2"))

      {:ok, _} =
        Oli.Resources.update_revision(page_2, %{
          objectives: %{"attached" => []},
          author_id: author.id
        })

      {:ok, _} = Publishing.update_publication(publication, %{published: nil})

      {:ok, new_publication} =
        Oli.TestHelpers.publish_project_fixture(project, "deleted objective 2", author.id)

      # A section created from this publication gets a section resource for the deleted
      # objective, because create_nonstructural_section_resources/3 builds them from the
      # published resource mappings without excluding deleted revisions.
      section =
        insert(:section,
          base_project: project,
          context_id: UUID.uuid4(),
          open_and_free: true,
          registration_open: true,
          type: :enrollable
        )

      {:ok, section} = Sections.create_section_resources(section, new_publication)
      {:ok, _} = Sections.rebuild_contained_pages(section)
      {:ok, _} = Sections.rebuild_contained_objectives(section)

      deleted_objective_id = obj_revision_2.resource_id

      assert Oli.Repo.exists?(
               from(sr in SectionResource,
                 where: sr.section_id == ^section.id and sr.resource_id == ^deleted_objective_id
               )
             ),
             "expected the deleted objective to still have a section resource"

      refute Oli.Repo.exists?(
               from(co in ContainedObjective,
                 where:
                   co.section_id == ^section.id and
                     co.objective_id == ^deleted_objective_id and
                     is_nil(co.container_id)
               )
             ),
             "expected the deleted objective to have no root containment"

      titles = Sections.get_objectives_and_subobjectives(section) |> Enum.map(& &1.objective)

      assert obj_revision_1.title in titles
      refute obj_revision_2.title in titles
    end
  end

  describe "get_section_by_slug_with_base_project/1" do
    test "returns section with base_project preloaded when slug exists" do
      section = insert(:section)

      assert fetched = Sections.get_section_by_slug_with_base_project(section.slug)
      assert fetched.id == section.id
      assert fetched.base_project != nil
      assert fetched.base_project.id == section.base_project.id
    end

    test "returns nil when slug does not exist" do
      assert Sections.get_section_by_slug_with_base_project("non-existent-slug") == nil
    end
  end

  # Helper function for creating attempts
  # activities_data should be a map of activity_id => %{score: X, out_of: Y, revision: revision}
  # If an activity is not provided, it will get a score of 0
  defp create_attempt(
         student,
         section,
         page_revision,
         activities_data
       ) do
    resource_access = get_or_insert_resource_access(student, section, page_revision)

    # Get all activity references from the page
    page_activity_ids = Oli.Resources.activity_references(page_revision)

    # Create activity attempts for each activity in the page
    {activity_attempts, total_score, total_out_of} =
      page_activity_ids
      |> Enum.reduce({[], 0.0, 0.0}, fn activity_id, {attempts_acc, score_acc, out_of_acc} ->
        activity_data = Map.get(activities_data, activity_id, %{})

        activity_revision =
          activity_data[:revision] || get_activity_revision(section, activity_id)

        activity_score = activity_data[:score] || 0.0
        activity_out_of = activity_data[:out_of] || 0.0

        # Create activity attempt directly with the correct resource_id
        activity_attempt =
          %Oli.Delivery.Attempts.Core.ActivityAttempt{
            attempt_guid: Ecto.UUID.generate(),
            attempt_number: 1,
            lifecycle_state: activity_data[:lifecycle_state] || :evaluated,
            date_submitted: activity_data[:date_submitted] || ~U[2023-11-14 20:00:00Z],
            date_evaluated: activity_data[:date_evaluated] || ~U[2023-11-14 20:30:00Z],
            score: activity_score,
            out_of: activity_out_of,
            scoreable: activity_data[:scoreable] != false,
            transformed_model: activity_data[:transformed_model] || %{},
            # Use the original activity_id
            resource_id: activity_id,
            revision_id: activity_revision.id,
            inserted_at:
              activity_data[:inserted_at] || DateTime.utc_now() |> DateTime.truncate(:second)
          }
          |> Oli.Repo.insert!()

        {[activity_attempt | attempts_acc], score_acc + activity_score,
         out_of_acc + activity_out_of}
      end)

    # Create resource attempt with calculated scores
    resource_attempt =
      insert(:resource_attempt, %{
        resource_access: resource_access,
        revision: page_revision,
        date_submitted: ~U[2023-11-14 20:00:00Z],
        date_evaluated: ~U[2023-11-14 20:30:00Z],
        score: total_score,
        out_of: total_out_of,
        lifecycle_state: :evaluated,
        content: %{model: []},
        inserted_at: DateTime.utc_now() |> DateTime.truncate(:second)
      })

    # Update activity attempts with the resource_attempt reference
    activity_attempts
    |> Enum.each(fn activity_attempt ->
      activity_attempt
      |> Ecto.Changeset.change(resource_attempt_id: resource_attempt.id)
      |> Oli.Repo.update!()
    end)

    %{resource_attempt: resource_attempt, activity_attempts: activity_attempts}
  end

  # Helper to get activity revision from section
  defp get_activity_revision(section, activity_id) do
    Oli.Publishing.DeliveryResolver.from_resource_id(section.slug, activity_id)
  end

  defp get_or_insert_resource_access(student, section, revision) do
    Oli.Repo.get_by(
      Oli.Delivery.Attempts.Core.ResourceAccess,
      user_id: student.id,
      section_id: section.id,
      resource_id: revision.resource_id
    ) ||
      insert(:resource_access, %{
        user: student,
        section: section,
        resource: revision.resource
      })
  end

  # Helper function to create a test section with objectives and activities
  defp clear_projected_children(section, objective) do
    from(sr in SectionResource,
      where: sr.section_id == ^section.id and sr.resource_id == ^objective.resource_id
    )
    |> Oli.Repo.update_all(set: [children: []])

    Oli.Delivery.DepotCoordinator.clear(
      Oli.Delivery.Sections.SectionResourceDepot.depot_desc(),
      section.id
    )
  end

  defp drop_containment_records(section, objective) do
    from(co in ContainedObjective,
      where: co.section_id == ^section.id and co.objective_id == ^objective.resource_id
    )
    |> Oli.Repo.delete_all()
  end

  defp setup_objectives_and_activities_test do
    # Create author and project
    author = insert(:author)
    project = insert(:project, authors: [author])

    # Create objectives following the specified structure
    objective_a =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Objective A"
      )

    objective_b =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Objective B"
      )

    objective_c =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Objective C"
      )

    objective_d =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Objective D"
      )

    sub_objective_a1 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Sub-objective A.1"
      )

    sub_objective_a2 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Sub-objective A.2"
      )

    sub_objective_b1 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Sub-objective B.1"
      )

    sub_objective_b2 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Sub-objective B.2"
      )

    # Create an objective with no activities attached
    objective_no_activities =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Objective No Activities",
        children: []
      )

    # Update parent objectives to include children
    objective_a =
      objective_a
      |> Ecto.Changeset.change(
        children: [sub_objective_a1.resource_id, sub_objective_a2.resource_id]
      )
      |> Oli.Repo.update!()

    objective_b =
      objective_b
      |> Ecto.Changeset.change(
        children: [sub_objective_b1.resource_id, sub_objective_b2.resource_id]
      )
      |> Oli.Repo.update!()

    # Create activities with objectives as specified
    # Page 1 activities
    page_1_mcq_1 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_activity(),
        title: "Page 1 MCQ 1",
        content: %{
          "stem" => %{
            "content" => [
              %{
                "type" => "p",
                "children" => [%{"text" => "What is the capital of France?"}]
              }
            ]
          }
        },
        objectives: %{"1" => [objective_a.resource_id]}
      )

    page_1_mcq_2 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_activity(),
        title: "Page 1 MCQ 2",
        content: %{
          "stem" => %{
            "content" => [
              %{
                "type" => "p",
                "children" => [%{"text" => "What is 2 + 2?"}]
              }
            ]
          }
        },
        objectives: %{"1" => [sub_objective_a1.resource_id]}
      )

    page_1_mcq_3 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_activity(),
        title: "Page 1 MCQ 3",
        content: %{
          "stem" => %{
            "content" => [
              %{
                "type" => "p",
                "children" => [%{"text" => "What is 3 + 3?"}]
              }
            ]
          }
        },
        objectives: %{"1" => [sub_objective_a2.resource_id]}
      )

    page_1_mcq_4 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_activity(),
        title: "Page 1 MCQ 4",
        content: %{
          "stem" => %{
            "content" => [
              %{
                "type" => "p",
                "children" => [%{"text" => "Multiple objectives question?"}]
              }
            ]
          }
        },
        objectives: %{"1" => [objective_b.resource_id, objective_c.resource_id]}
      )

    # Page 2 activity
    page_2_mcq =
      insert(:revision,
        resource_type_id: ResourceType.id_for_activity(),
        title: "Page 2 MCQ",
        content: %{
          "stem" => %{
            "content" => [
              %{
                "type" => "p",
                "children" => [%{"text" => "Page 2 question?"}]
              }
            ]
          }
        },
        objectives: %{"1" => [sub_objective_b1.resource_id]}
      )

    # Page 3 activity
    page_3_mcq =
      insert(:revision,
        resource_type_id: ResourceType.id_for_activity(),
        title: "Page 3 MCQ",
        content: %{
          "stem" => %{
            "content" => [
              %{
                "type" => "p",
                "children" => [%{"text" => "Page 3 question?"}]
              }
            ]
          }
        },
        objectives: %{"1" => [sub_objective_b2.resource_id]}
      )

    # Page 4 activities
    page_4_mcq_1 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_activity(),
        title: "Page 4 MCQ 1",
        content: %{
          "stem" => %{
            "content" => [
              %{
                "type" => "p",
                "children" => [%{"text" => "Page 4 first question?"}]
              }
            ]
          }
        },
        objectives: %{"1" => [objective_c.resource_id]}
      )

    page_4_mcq_2 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_activity(),
        title: "Page 4 MCQ 2",
        content: %{
          "stem" => %{
            "content" => [
              %{
                "type" => "p",
                "children" => [%{"text" => "Page 4 second question?"}]
              }
            ]
          }
        },
        objectives: %{"1" => [objective_d.resource_id]}
      )

    # Page 5 activity
    page_5_mcq =
      insert(:revision,
        resource_type_id: ResourceType.id_for_activity(),
        title: "Page 5 MCQ",
        content: %{
          "stem" => %{
            "content" => [
              %{
                "type" => "p",
                "children" => [%{"text" => "Page 5 question?"}]
              }
            ]
          }
        },
        objectives: %{"1" => [objective_c.resource_id]}
      )

    # Page 6 activity (practice)
    page_6_mcq =
      insert(:revision,
        resource_type_id: ResourceType.id_for_activity(),
        title: "Page 6 MCQ",
        content: %{
          "stem" => %{
            "content" => [
              %{
                "type" => "p",
                "children" => [%{"text" => "Practice question?"}]
              }
            ]
          }
        },
        objectives: %{"1" => [objective_d.resource_id]}
      )

    # Create pages with activities in content model, not children
    page_1 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        title: "Page 1",
        graded: true,
        children: [],
        content: %{
          "model" => [
            %{
              "activity_id" => page_1_mcq_1.resource_id,
              "id" => 1,
              "type" => "activity-reference"
            },
            %{
              "activity_id" => page_1_mcq_2.resource_id,
              "id" => 2,
              "type" => "activity-reference"
            },
            %{
              "activity_id" => page_1_mcq_3.resource_id,
              "id" => 3,
              "type" => "activity-reference"
            },
            %{
              "activity_id" => page_1_mcq_4.resource_id,
              "id" => 4,
              "type" => "activity-reference"
            }
          ]
        }
      )

    page_2 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        title: "Page 2",
        graded: true,
        children: [],
        content: %{
          "model" => [
            %{
              "activity_id" => page_2_mcq.resource_id,
              "id" => 1,
              "type" => "activity-reference"
            }
          ]
        }
      )

    page_3 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        title: "Page 3",
        graded: true,
        children: [],
        content: %{
          "model" => [
            %{
              "activity_id" => page_3_mcq.resource_id,
              "id" => 1,
              "type" => "activity-reference"
            }
          ]
        }
      )

    page_4 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        title: "Page 4",
        graded: true,
        children: [],
        content: %{
          "model" => [
            %{
              "activity_id" => page_4_mcq_1.resource_id,
              "id" => 1,
              "type" => "activity-reference"
            },
            %{
              "activity_id" => page_4_mcq_2.resource_id,
              "id" => 2,
              "type" => "activity-reference"
            }
          ]
        }
      )

    page_5 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        title: "Page 5",
        graded: true,
        children: [],
        content: %{
          "model" => [
            %{
              "activity_id" => page_5_mcq.resource_id,
              "id" => 1,
              "type" => "activity-reference"
            }
          ]
        }
      )

    page_6 =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        title: "Page 6",
        graded: false,
        children: [],
        content: %{
          "model" => [
            %{
              "activity_id" => page_6_mcq.resource_id,
              "id" => 1,
              "type" => "activity-reference"
            }
          ]
        }
      )

    # Create root container
    root_container =
      insert(:revision,
        resource_type_id: ResourceType.id_for_container(),
        title: "Root Container",
        children: [
          page_1.resource_id,
          page_2.resource_id,
          page_3.resource_id,
          page_4.resource_id,
          page_5.resource_id,
          page_6.resource_id
        ]
      )

    # Associate all resources to project (including activities as they should be project resources)
    all_revisions = [
      objective_a,
      objective_b,
      objective_c,
      objective_d,
      sub_objective_a1,
      sub_objective_a2,
      sub_objective_b1,
      sub_objective_b2,
      objective_no_activities,
      page_1_mcq_1,
      page_1_mcq_2,
      page_1_mcq_3,
      page_1_mcq_4,
      page_2_mcq,
      page_3_mcq,
      page_4_mcq_1,
      page_4_mcq_2,
      page_5_mcq,
      page_6_mcq,
      page_1,
      page_2,
      page_3,
      page_4,
      page_5,
      page_6,
      root_container
    ]

    Enum.each(all_revisions, fn revision ->
      insert(:project_resource, %{
        project_id: project.id,
        resource_id: revision.resource_id
      })
    end)

    # Create publication
    publication =
      insert(:publication, %{
        project: project,
        root_resource_id: root_container.resource_id
      })

    # Publish all resources
    Enum.each(all_revisions, fn revision ->
      insert(:published_resource, %{
        publication: publication,
        resource: revision.resource,
        revision: revision,
        author: author
      })
    end)

    # Create section
    section = insert(:section, base_project: project)

    # Create section resources
    {:ok, section} = Sections.create_section_resources(section, publication)
    {:ok, _} = Sections.rebuild_contained_pages(section)
    Sections.rebuild_contained_objectives(section)
    Sections.PostProcessing.apply(section, :all)

    %{
      section: section,
      project: project,
      publication: publication,
      author: author,
      objectives: %{
        objective_a: objective_a,
        objective_b: objective_b,
        objective_c: objective_c,
        objective_d: objective_d,
        sub_objective_a1: sub_objective_a1,
        sub_objective_a2: sub_objective_a2,
        sub_objective_b1: sub_objective_b1,
        sub_objective_b2: sub_objective_b2,
        objective_no_activities: objective_no_activities
      },
      activities: %{
        page_1_mcq_1: page_1_mcq_1,
        page_1_mcq_2: page_1_mcq_2,
        page_1_mcq_3: page_1_mcq_3,
        page_1_mcq_4: page_1_mcq_4,
        page_2_mcq: page_2_mcq,
        page_3_mcq: page_3_mcq,
        page_4_mcq_1: page_4_mcq_1,
        page_4_mcq_2: page_4_mcq_2,
        page_5_mcq: page_5_mcq,
        page_6_mcq: page_6_mcq
      },
      pages: %{
        page_1: page_1,
        page_2: page_2,
        page_3: page_3,
        page_4: page_4,
        page_5: page_5,
        page_6: page_6
      }
    }
  end

  describe "get_section_with_base_project/1" do
    test "returns the section with base_project preloaded" do
      project = insert(:project)
      section = insert(:section, base_project: project)

      result = Sections.get_section_with_base_project(section.id)

      assert result.id == section.id
      assert result.base_project.id == project.id
    end

    test "returns nil for a non-existent section id" do
      refute Sections.get_section_with_base_project(-1)
    end
  end
end
