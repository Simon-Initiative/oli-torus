defmodule Oli.CloneTest do
  use Oli.DataCase
  import Ecto.Query, warn: false
  import Oli.Factory
  alias Oli.Repo

  alias Oli.Authoring.Collaborators
  alias Oli.Publishing
  alias Oli.Publishing.AuthoringResolver
  alias Oli.Authoring.Locks
  alias Oli.Authoring.MediaLibrary
  alias Oli.Authoring.Course.Project
  alias Oli.Authoring.Course.Family
  alias Oli.Authoring.Clone
  alias Oli.Authoring.Editing.PageEditor
  alias Oli.Delivery.Sections
  alias Oli.LearningModel.Parameters
  alias Oli.Lti.PlatformExternalTools.LtiExternalToolProjectGrant
  alias Oli.LearningModel.V2.{ActivityParameters, PartParameters}
  alias Oli.Publishing.PublishedResource
  alias Oli.Resources

  describe "need for new revision checks" do
    setup do
      Oli.Seeder.base_project_with_resource2()
    end

    test "needs_new_revision_for_edit?/2", %{
      project: project,
      revision1: revision1,
      author2: author2
    } do
      refute Oli.Publishing.needs_new_revision_for_edit?(project.slug, revision1.id)

      {:ok, _} = Oli.TestHelpers.duplicate_project_fixture(project.slug, author2)
      assert Oli.Publishing.needs_new_revision_for_edit?(project.slug, revision1.id)
    end
  end

  describe "project duplication" do
    setup do
      project_map = Oli.Seeder.base_project_with_resource2()

      _survey_revision =
        Oli.TestHelpers.create_project_survey_fixture(project_map.project, project_map.author)

      project =
        Repo.get!(Oli.Authoring.Course.Project, project_map.project.id)

      # Acquire a lock to edit the published_resource mapping in place
      Locks.acquire(
        project.slug,
        project_map.publication.id,
        project_map.container.resource.id,
        project_map.author.id
      )

      {:ok, duplicated_project} =
        Oli.TestHelpers.duplicate_project_fixture(project.slug, project_map.author2)

      Map.put(
        Map.put(project_map, :project, project),
        :duplicated,
        Repo.preload(duplicated_project, [:parent_project, :family])
      )
    end

    test "clone_project/2 with a product works well", %{
      project: project,
      author2: author2,
      publication: publication
    } do
      # Create 2 products that are associated with the project
      %{product_1: product_1, product_2: product_2} =
        %{}
        |> Oli.Utils.Seeder.Project.ensure_published(publication)
        |> Oli.Utils.Seeder.Project.create_product("Product 1", project, product_tag: :product_1)
        |> Oli.Utils.Seeder.Project.create_product("Product 2", project, product_tag: :product_2)

      # Verify that the section_products_publications mapping is created and correct for the
      # original products
      assert Repo.get_by(Sections.SectionsProjectsPublications,
               project_id: project.id,
               section_id: product_1.id,
               publication_id: publication.id
             )

      assert Repo.get_by(Sections.SectionsProjectsPublications,
               project_id: project.id,
               section_id: product_2.id,
               publication_id: publication.id
             )

      # Clone the project
      {:ok, duplicated_project} = Oli.TestHelpers.duplicate_project_fixture(project.slug, author2)

      duplicated_publication =
        Publishing.project_working_publication(duplicated_project.slug)

      %{}
      |> Oli.Utils.Seeder.Project.ensure_published(duplicated_publication,
        publication_tag: :publication
      )

      # Check if the products are cloned
      duplicated_product_1 =
        Sections.get_section_by(base_project_id: duplicated_project.id, title: "Product 1 Copy")

      duplicated_product_2 =
        Sections.get_section_by(base_project_id: duplicated_project.id, title: "Product 2 Copy")

      assert duplicated_product_1
      assert duplicated_product_2

      # Verify that the section_products_publications mapping is created and correct for the
      # duplicated products
      assert Repo.get_by(Sections.SectionsProjectsPublications,
               project_id: duplicated_project.id,
               section_id: duplicated_product_1.id,
               publication_id: duplicated_publication.id
             )

      assert Repo.get_by(Sections.SectionsProjectsPublications,
               project_id: duplicated_project.id,
               section_id: duplicated_product_2.id,
               publication_id: duplicated_publication.id
             )

      # Create a new section from duplicated product 1
      %{section: section} =
        %{}
        |> Oli.Utils.Seeder.Section.create_section_from_product(duplicated_product_1)

      # Verify that the section_products_publications mapping is created and correct for the new section
      assert Repo.get_by(Sections.SectionsProjectsPublications,
               project_id: duplicated_project.id,
               section_id: section.id,
               publication_id: duplicated_publication.id
             )
    end

    test "already_has_clone?/2 and existing_clones/2 works", %{
      project: project,
      author2: author2,
      author: author
    } do
      assert Clone.already_has_clone?(project.slug, author2)
      refute Clone.already_has_clone?(project.slug, author)

      # Clone the project again for author2
      Oli.TestHelpers.duplicate_project_fixture(project.slug, author2)
      assert Clone.already_has_clone?(project.slug, author2)
      refute Clone.already_has_clone?(project.slug, author)

      assert Clone.existing_clones(project.slug, author2) |> Enum.count() == 2

      # Now clone it for the original author
      {:ok, %{id: id}} = Oli.TestHelpers.duplicate_project_fixture(project.slug, author)
      assert Clone.already_has_clone?(project.slug, author)

      assert [%{id: ^id}] = Clone.existing_clones(project.slug, author)
    end

    test "clone_project/2 creates a new family", %{family: family, duplicated: duplicated} do
      assert %Family{} = duplicated.family
      assert family.title <> " Copy" == duplicated.family.title
      assert family.description == duplicated.family.description
      assert family.slug != duplicated.family.slug
    end

    test "clone_project/2 creates a new project", %{project: project, duplicated: duplicated} do
      assert project.title <> " Copy" == duplicated.title
      assert duplicated.version == "1.0.0"
      assert project.family_id != duplicated.family_id
      assert duplicated.project_id == project.id
      assert duplicated.publisher_id == project.publisher_id
    end

    test "clone_project/2 preserves learning model selection", %{
      project: project,
      author2: author2
    } do
      project =
        project
        |> Project.trusted_learning_model_changeset(%{learning_model_version: :lkt_aoa})
        |> Repo.update!()

      assert {:ok, duplicated} = Oli.TestHelpers.duplicate_project_fixture(project.slug, author2)
      assert duplicated.learning_model_version == :lkt_aoa
    end

    test "clone_project/2 preserves learning-objective compatibility state", %{
      project: project,
      author2: author2
    } do
      Enum.each([true, false, nil], fn lo_well_formed ->
        project =
          project
          |> Project.trusted_lo_well_formed_changeset(%{lo_well_formed: lo_well_formed})
          |> Repo.update!()

        assert {:ok, duplicated} =
                 Oli.TestHelpers.duplicate_project_fixture(project.slug, author2)

        assert duplicated.lo_well_formed == lo_well_formed
      end)
    end

    test "clone_project/2 shares exact parameterized published Revisions", %{
      project: project,
      publication: publication,
      author: author,
      author2: author2
    } do
      parameters = activity_parameters("part-1", -0.6)

      %{resource: resource, revision: revision} =
        Oli.Seeder.create_activity(
          %{
            title: "Parameterized Activity",
            content: %{"authoring" => %{"parts" => [%{"id" => "part-1"}]}},
            learning_model_parameters: parameters
          },
          publication,
          project,
          author
        )

      assert {:ok, duplicated_project} =
               Oli.TestHelpers.duplicate_project_fixture(project.slug, author2)

      duplicated_publication =
        Publishing.project_working_publication(duplicated_project.slug)

      duplicated_mapping =
        Repo.one!(
          from(pr in PublishedResource,
            where:
              pr.publication_id == ^duplicated_publication.id and
                pr.resource_id == ^resource.id,
            preload: [:revision]
          )
        )

      assert duplicated_mapping.revision_id == revision.id
      assert duplicated_mapping.revision.learning_model_parameters == parameters
      assert Resources.get_revision!(revision.id).learning_model_parameters == parameters
    end

    test "clone_project/2 copies required survey", %{project: project, duplicated: duplicated} do
      assert project.required_survey_resource_id
      assert duplicated.required_survey_resource_id == project.required_survey_resource_id
    end

    test "clone_project/2 creates a new collaborator", %{author2: author, duplicated: duplicated} do
      # AuthorProject schema
      collaborator = Collaborators.get_collaborator(author.id, duplicated.id)
      assert collaborator.author_id == author.id
      assert collaborator.project_id == duplicated.id
    end

    test "clone_project/2 creates a new publication", %{project: project, duplicated: duplicated} do
      new_publication = Publishing.project_working_publication(duplicated.slug)
      base_root_container = AuthoringResolver.root_container(project.slug)

      assert new_publication.project_id == duplicated.id
      assert new_publication.root_resource_id == base_root_container.resource_id
    end

    test "clone_project/2 clears all locks", %{
      publication: publication,
      container: %{resource: resource}
    } do
      # Lock acquisition is done in setup, since the project is duplicated there

      # Check locks for locked revision in the base course
      assert Enum.empty?(Publishing.retrieve_lock_info([resource.id], publication.id))
    end

    test "clone_all_published_resources/2 works", %{
      container: %{resource: resource},
      publication: publication,
      duplicated: duplicated
    } do
      # Create a new publication
      {:ok, cloned_publication} =
        Publishing.create_publication(%{
          project_id: duplicated.id,
          root_resource_id: resource.id
        })

      Clone.clone_all_published_resources(publication.id, cloned_publication.id)

      base_count =
        Oli.Repo.aggregate(
          from(mapping in Oli.Publishing.PublishedResource,
            where: mapping.publication_id == ^publication.id
          ),
          :count,
          :id
        )

      cloned_resources =
        Oli.Repo.all(
          from mapping in Oli.Publishing.PublishedResource,
            where: mapping.publication_id == ^cloned_publication.id
        )

      assert Enum.count(cloned_resources) == base_count
      assert Enum.all?(cloned_resources, &(&1.publication_id == cloned_publication.id))
    end

    test "clone_project/2 creates a new project with the author email in the name when optional field is passed in",
         %{project: project, author2: author2} do
      {:ok, duplicated} =
        Oli.TestHelpers.duplicate_project_fixture(project.slug, author2,
          author_in_project_title: true
        )

      assert project.title <> " <#{author2.email}>" == duplicated.title
    end

    test "clone_all_media_items/2 works", %{project: project, duplicated: duplicated} do
      {:ok, _dummy_media_item} =
        MediaLibrary.create_media_item(%{
          url: "www.google.com",
          file_name: "test",
          mime_type: "jpg",
          file_size: 10,
          md5_hash: "123",
          deleted: false,
          project_id: project.id
        })

      {:ok, {_items, item_count}} =
        MediaLibrary.items(duplicated.slug, %MediaLibrary.ItemOptions{})

      assert item_count == 0

      Clone.clone_all_media_items(project.id, duplicated.id)

      {:ok, {items, item_count}} =
        MediaLibrary.items(duplicated.slug, %MediaLibrary.ItemOptions{})

      assert item_count == 1
      assert hd(items).project_id == duplicated.id
    end

    test "clone_project/2 keeps each added activity's enabled or disabled status", %{
      project: project,
      author2: author2
    } do
      disabled_activity =
        insert(:activity_registration, %{title: "Disabled Activity", globally_available: false})

      enabled_activity =
        insert(:activity_registration, %{title: "Enabled Activity", globally_available: false})

      insert(:activity_registration_project,
        activity_registration_id: disabled_activity.id,
        project_id: project.id,
        status: :disabled
      )

      insert(:activity_registration_project,
        activity_registration_id: enabled_activity.id,
        project_id: project.id,
        status: :enabled
      )

      {:ok, copy} = Oli.TestHelpers.duplicate_project_fixture(project.slug, author2)

      copied_statuses =
        from(arp in Oli.Activities.ActivityRegistrationProject,
          where: arp.project_id == ^copy.id,
          select: {arp.activity_registration_id, arp.status}
        )
        |> Repo.all()
        |> Map.new()

      assert copied_statuses[disabled_activity.id] == :disabled
      assert copied_statuses[enabled_activity.id] == :enabled

      event = assert_audited(:project_duplicated, project_id: copy.id)

      assert event.details["copied_activity_registration_statuses"] ==
               Map.new(copied_statuses, fn {id, status} -> {to_string(id), to_string(status)} end)
    end

    test "clone_project/2 gives the copy the original's tool grants only when the author can access the original",
         %{project: project, author: collaborator} do
      non_collaborator = insert(:author)

      content_admin =
        insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().content_admin)

      private_tool = fn ->
        insert(:lti_external_tool_activity_deployment,
          availability: :private,
          activity_registration: build(:activity_registration, globally_available: false)
        )
      end

      added_and_granted = private_tool.()
      granted_only = private_tool.()
      added_without_grant = private_tool.()
      granted_elsewhere = private_tool.()
      other_project = insert(:project)

      for tool <- [added_and_granted, added_without_grant] do
        insert(:activity_registration_project,
          activity_registration_id: tool.activity_registration_id,
          project_id: project.id
        )
      end

      for tool <- [added_and_granted, granted_only] do
        {:ok, :granted} =
          Oli.Lti.Audited.grant_project(audit_context(), tool.deployment_id, project.id)
      end

      {:ok, :granted} =
        Oli.Lti.Audited.grant_project(
          audit_context(),
          granted_elsewhere.deployment_id,
          other_project.id
        )

      {:ok, collaborator_copy} =
        Oli.TestHelpers.duplicate_project_fixture(project.slug, collaborator)

      assert granted_deployments(collaborator_copy) ==
               MapSet.new([added_and_granted.deployment_id, granted_only.deployment_id])

      refute added_without_grant.deployment_id in granted_deployments(collaborator_copy)
      refute granted_elsewhere.deployment_id in granted_deployments(collaborator_copy)

      {:ok, non_collaborator_copy} =
        Oli.TestHelpers.duplicate_project_fixture(project.slug, non_collaborator)

      assert Repo.get_by(Oli.Activities.ActivityRegistrationProject,
               project_id: non_collaborator_copy.id,
               activity_registration_id: added_and_granted.activity_registration_id
             )

      assert granted_deployments(non_collaborator_copy) == MapSet.new()

      {:ok, content_admin_copy} =
        Oli.TestHelpers.duplicate_project_fixture(project.slug, content_admin)

      assert granted_deployments(content_admin_copy) ==
               MapSet.new([added_and_granted.deployment_id, granted_only.deployment_id])

      assert granted_deployments(project) ==
               MapSet.new([added_and_granted.deployment_id, granted_only.deployment_id])

      assert granted_deployments(other_project) == MapSet.new([granted_elsewhere.deployment_id])

      copies = [collaborator_copy, non_collaborator_copy, content_admin_copy]

      audited_settings =
        Enum.map(copies, fn copy ->
          event = assert_audited(:project_duplicated, project_id: copy.id)

          {event.details["copied_lti_deployment_ids"],
           event.details["copied_activity_registration_statuses"]}
        end)

      copied_deployment_ids =
        Enum.sort([added_and_granted.deployment_id, granted_only.deployment_id])

      copied_statuses = %{
        to_string(added_and_granted.activity_registration_id) => "enabled",
        to_string(added_without_grant.activity_registration_id) => "enabled"
      }

      assert audited_settings == [
               {copied_deployment_ids, copied_statuses},
               {[], copied_statuses},
               {copied_deployment_ids, copied_statuses}
             ]
    end

    test "editing a cloned project revision -> in base project", %{
      author: author1,
      duplicated: duplicated,
      project: project,
      page1: page1
    } do
      base_revision = AuthoringResolver.from_resource_id(project.slug, page1.id)
      # Author 1 starts editing the page in the original project
      PageEditor.acquire_lock(project.slug, base_revision.slug, author1.email)

      some_new_content = %{
        "content" => %{
          "version" => "0.1.0",
          "model" => [%{"type" => "content", "children" => [%{"text" => "A paragraph."}]}]
        }
      }

      Oli.Authoring.Audited.edit_page(
        author_audit_context(),
        project.slug,
        base_revision.slug,
        author1.email,
        some_new_content
      )

      author1_edit_revision = AuthoringResolver.from_resource_id(project.slug, page1.id)
      # Verify that editing created a new revision
      refute author1_edit_revision.id == base_revision.id
      assert author1_edit_revision.content == some_new_content["content"]

      # Verify that the latest revision in the duplicated course does not have the changes
      duplicated_revision = AuthoringResolver.from_resource_id(duplicated.slug, page1.id)
      refute author1_edit_revision.id == duplicated_revision.id
      refute duplicated_revision.content == some_new_content["content"]
    end

    test "editing a cloned project revision -> in cloned project", %{
      author2: author2,
      duplicated: duplicated,
      project: project,
      page1: page1
    } do
      duplicated_revision = AuthoringResolver.from_resource_id(duplicated.slug, page1.id)
      # Author 2 starts editing the page in the cloned project
      PageEditor.acquire_lock(duplicated.slug, duplicated_revision.slug, author2.email)

      some_new_content = %{
        "content" => %{
          "version" => "0.1.0",
          "model" => [%{"type" => "content", "children" => [%{"text" => "A paragraph."}]}]
        }
      }

      Oli.Authoring.Audited.edit_page(
        author_audit_context(),
        duplicated.slug,
        duplicated_revision.slug,
        author2.email,
        some_new_content
      )

      author2_edit_revision =
        AuthoringResolver.from_resource_id(duplicated.slug, duplicated_revision.resource_id)

      # Verify that editing created a new revision
      refute author2_edit_revision.id == duplicated_revision.id
      assert author2_edit_revision.content == some_new_content["content"]

      # Verify that the latest revision in the original course does not have the changes
      base_revision = AuthoringResolver.from_resource_id(project.slug, page1.id)
      refute author2_edit_revision.id == duplicated_revision.id
      refute base_revision.content == some_new_content["content"]
    end
  end

  defp activity_parameters(part_id, beta_difficulty) do
    %Parameters{
      schema_version: 1,
      model: :lkt_aoa,
      model_version: 2,
      parameter_type: :activity,
      payload: %ActivityParameters{
        parts: %{part_id => %PartParameters{beta_difficulty: beta_difficulty}}
      }
    }
  end

  defp granted_deployments(project) do
    from(g in LtiExternalToolProjectGrant,
      where: g.project_id == ^project.id,
      select: g.deployment_id
    )
    |> Repo.all()
    |> MapSet.new()
  end
end
