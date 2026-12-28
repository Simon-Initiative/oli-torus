defmodule Oli.Lti.PlatformExternalToolsTest do
  use Oli.DataCase

  import Oli.Factory

  alias Oli.Lti.{Audited, PlatformExternalTools}
  alias Oli.Lti.PlatformExternalTools.BrowseOptions
  alias Oli.Repo.{Paging, Sorting}
  alias Oli.Resources.ResourceType

  describe "browse_platform_instances/3" do
    import Oli.Factory

    setup do
      # Create platform instances with different names and descriptions
      platform_1 =
        insert(:platform_instance, %{
          name: "AAA Tool",
          description: "First tool",
          client_id: "client_id_1"
        })

      platform_2 =
        insert(:platform_instance, %{
          name: "BBB Tool",
          description: "Second tool",
          client_id: "client_id_2"
        })

      platform_3 =
        insert(:platform_instance, %{
          name: "CCC Tool",
          description: "Third tool",
          client_id: "client_id_3"
        })

      # Create deployments for each platform instance
      deployment_1 =
        insert(:lti_external_tool_activity_deployment, %{
          platform_instance: platform_1,
          status: :enabled
        })

      deployment_2 =
        insert(:lti_external_tool_activity_deployment, %{
          platform_instance: platform_2,
          status: :disabled
        })

      deployment_3 =
        insert(:lti_external_tool_activity_deployment, %{
          platform_instance: platform_3,
          status: :enabled
        })

      %{
        platform_1: platform_1,
        platform_2: platform_2,
        platform_3: platform_3,
        deployment_1: deployment_1,
        deployment_2: deployment_2,
        deployment_3: deployment_3
      }
    end

    test "browse with default options returns all enabled instances", %{
      platform_1: platform_1,
      platform_3: platform_3
    } do
      results =
        PlatformExternalTools.browse_platform_external_tools(
          %Paging{offset: 0, limit: 10},
          %Sorting{field: :name, direction: :asc},
          %BrowseOptions{include_disabled: false}
        )

      assert length(results) == 2
      assert Enum.map(results, & &1.name) == [platform_1.name, platform_3.name]
    end

    test "browse with include_disabled returns all instances", %{
      platform_1: platform_1,
      platform_2: platform_2,
      platform_3: platform_3
    } do
      results =
        PlatformExternalTools.browse_platform_external_tools(
          %Paging{offset: 0, limit: 10},
          %Sorting{field: :name, direction: :asc},
          %BrowseOptions{include_disabled: true}
        )

      assert length(results) == 3
      assert Enum.map(results, & &1.name) == [platform_1.name, platform_2.name, platform_3.name]
    end

    test "browse with text search filters by name", %{platform_2: platform_2} do
      results =
        PlatformExternalTools.browse_platform_external_tools(
          %Paging{offset: 0, limit: 10},
          %Sorting{field: :name, direction: :asc},
          %BrowseOptions{text_search: "BBB", include_disabled: true}
        )

      assert length(results) == 1
      assert hd(results).name == platform_2.name
    end

    test "browse with text search filters by description", %{platform_3: platform_3} do
      results =
        PlatformExternalTools.browse_platform_external_tools(
          %Paging{offset: 0, limit: 10},
          %Sorting{field: :name, direction: :asc},
          %BrowseOptions{text_search: "Third", include_disabled: true}
        )

      assert length(results) == 1
      assert hd(results).description == platform_3.description
    end

    test "browse respects pagination", %{platform_1: platform_1, platform_2: platform_2} do
      results =
        PlatformExternalTools.browse_platform_external_tools(
          %Paging{offset: 0, limit: 2},
          %Sorting{field: :name, direction: :asc},
          %BrowseOptions{include_disabled: true}
        )

      assert length(results) == 2
      assert Enum.map(results, & &1.name) == [platform_1.name, platform_2.name]

      results =
        PlatformExternalTools.browse_platform_external_tools(
          %Paging{offset: 2, limit: 2},
          %Sorting{field: :name, direction: :asc},
          %BrowseOptions{include_disabled: true}
        )

      assert length(results) == 1
    end

    test "browse sorts by different fields", %{
      platform_1: platform_1,
      platform_2: platform_2,
      platform_3: platform_3
    } do
      # Test sorting by name desc
      results =
        PlatformExternalTools.browse_platform_external_tools(
          %Paging{offset: 0, limit: 10},
          %Sorting{field: :name, direction: :desc},
          %BrowseOptions{include_disabled: true}
        )

      assert Enum.map(results, & &1.name) == [platform_3.name, platform_2.name, platform_1.name]

      # Test sorting by description asc
      results =
        PlatformExternalTools.browse_platform_external_tools(
          %Paging{offset: 0, limit: 10},
          %Sorting{field: :description, direction: :asc},
          %BrowseOptions{include_disabled: true}
        )

      assert Enum.map(results, & &1.description) == [
               platform_1.description,
               platform_2.description,
               platform_3.description
             ]

      # Test sorting by status
      results =
        PlatformExternalTools.browse_platform_external_tools(
          %Paging{offset: 0, limit: 10},
          %Sorting{field: :status, direction: :asc},
          %BrowseOptions{include_disabled: true}
        )

      assert Enum.map(results, & &1.status) == [:disabled, :enabled, :enabled]
    end

    test "browse includes soft deleted tools depending on include_deleted options value", %{
      platform_1: platform_1,
      platform_2: platform_2,
      platform_3: platform_3,
      deployment_2: deployment_2
    } do
      # Soft delete platform_2 tool
      deployment_2
      |> Oli.Lti.PlatformExternalTools.LtiExternalToolActivityDeployment.changeset(%{
        "status" => :deleted
      })
      |> Repo.update!()

      # Should NOT include deleted tool by default
      results =
        PlatformExternalTools.browse_platform_external_tools(
          %Paging{offset: 0, limit: 10},
          %Sorting{field: :name, direction: :asc},
          %BrowseOptions{include_disabled: true, include_deleted: false}
        )

      assert Enum.all?(results, fn result ->
               result.name in [platform_1.name, platform_3.name]
             end)

      # Should include deleted tool if include_deleted is true
      results_with_deleted =
        PlatformExternalTools.browse_platform_external_tools(
          %Paging{offset: 0, limit: 10},
          %Sorting{field: :name, direction: :asc},
          %BrowseOptions{include_disabled: true, include_deleted: true}
        )

      assert Enum.all?(results_with_deleted, fn result ->
               result.name in [platform_1.name, platform_2.name, platform_3.name]
             end)
    end
  end

  describe "deployment availability" do
    test "a newly registered tool is Private" do
      institution = insert(:institution)

      {:ok, {_pi, _ar, deployment}} =
        Oli.Lti.Audited.register_external_tool(Oli.TestHelpers.audit_context(), %{
          "name" => "New Private Tool",
          "description" => "A test tool",
          "target_link_uri" => "https://example.com/launch",
          "client_id" => "new-private-tool",
          "login_url" => "https://example.com/login",
          "keyset_url" => "https://example.com/keyset",
          "redirect_uris" => "https://example.com/redirect",
          "institution_id" => institution.id
        })

      stored =
        Oli.Repo.get!(
          Oli.Lti.PlatformExternalTools.LtiExternalToolActivityDeployment,
          deployment.deployment_id
        )

      assert stored.availability == :private
    end

    test "a deployment row inserted without availability is stored as private" do
      registration = insert(:activity_registration)
      platform_instance = insert(:platform_instance)

      %{rows: [[availability]]} =
        Oli.Repo.query!(
          """
          INSERT INTO lti_external_tool_activity_deployments
            (activity_registration_id, platform_instance_id, inserted_at, updated_at)
          VALUES ($1, $2, now(), now())
          RETURNING availability
          """,
          [registration.id, platform_instance.id]
        )

      assert availability == "private"
    end
  end

  describe "availability and project grants" do
    test "availability and the enabled status change independently of each other" do
      context = Oli.TestHelpers.audit_context()

      deployment =
        tool_deployment(status: :disabled, availability: :public)

      assert {:ok, _} =
               Audited.set_external_tool_availability(context, deployment.deployment_id, :private)

      assert %{availability: :private, status: :disabled} = reload(deployment)

      assert {:ok, _} =
               Audited.update_external_tool_deployment(
                 context,
                 deployment.deployment_id,
                 %{status: :enabled, availability: :public}
               )

      assert %{availability: :private, status: :enabled} = reload(deployment)

      assert {:error, %Ecto.Changeset{}} =
               Audited.set_external_tool_availability(context, deployment.deployment_id, :global)

      assert %{availability: :private} = reload(deployment)
    end

    test "a grant neither adds nor enables the tool in the project" do
      registration = insert(:activity_registration, globally_available: false)

      deployment =
        insert(:lti_external_tool_activity_deployment,
          activity_registration: registration,
          availability: :private
        )

      not_added = insert(:project)
      added_disabled = insert(:project)

      insert(:activity_registration_project,
        activity_registration_id: registration.id,
        project_id: added_disabled.id,
        status: :disabled
      )

      assert {:ok, _} =
               Audited.grant_project(audit_context(), deployment.deployment_id, not_added.id)

      assert {:ok, _} =
               Audited.grant_project(audit_context(), deployment.deployment_id, added_disabled.id)

      assert granted_ids(deployment) == MapSet.new([not_added.id, added_disabled.id])
      refute association(deployment, not_added)
      assert association(deployment, added_disabled).status == :disabled
    end

    test "only an active project can be granted, once" do
      deployment = tool_deployment(availability: :private)
      deleted = insert(:project, status: :deleted)
      active = insert(:project)

      assert {:error, :project_not_active} =
               Audited.grant_project(audit_context(), deployment.deployment_id, deleted.id)

      assert {:error, :project_not_active} =
               Audited.grant_project(audit_context(), deployment.deployment_id, -1)

      assert {:ok, _} =
               Audited.grant_project(audit_context(), deployment.deployment_id, active.id)

      assert {:ok, _} =
               Audited.grant_project(audit_context(), deployment.deployment_id, active.id)

      assert granted_ids(deployment) == MapSet.new([active.id])
    end

    test "revoking a grant removes that grant only and keeps the tool in the project" do
      deployment = tool_deployment(availability: :private)
      other_deployment = tool_deployment(availability: :private)
      revoked = insert(:project)
      kept = insert(:project)

      {:ok, _} =
        Audited.grant_project(audit_context(), deployment.deployment_id, revoked.id)

      {:ok, _} =
        Audited.grant_project(audit_context(), deployment.deployment_id, kept.id)

      {:ok, _} =
        Audited.grant_project(audit_context(), other_deployment.deployment_id, revoked.id)

      add_enabled(deployment, revoked)

      assert {:ok, :revoked} =
               Audited.revoke_project(audit_context(), deployment.deployment_id, revoked.id)

      assert granted_ids(deployment) == MapSet.new([kept.id])
      assert granted_ids(other_deployment) == MapSet.new([revoked.id])
      assert association(deployment, revoked).status == :enabled
      assert reload(deployment).status == :enabled
    end

    test "a tool switched to Public and back to Private keeps its grants and its projects" do
      context = Oli.TestHelpers.audit_context()
      deployment = tool_deployment(availability: :private)
      granted = insert(:project)
      ungranted = insert(:project)

      {:ok, _} =
        Audited.grant_project(audit_context(), deployment.deployment_id, granted.id)

      add_enabled(deployment, granted)

      {:ok, deployment} =
        Audited.set_external_tool_availability(context, deployment.deployment_id, :public)

      assert %{availability: :public, status: :enabled} = reload(deployment)
      assert granted_ids(deployment) == MapSet.new([granted.id])
      add_enabled(deployment, ungranted)

      {:ok, deployment} =
        Audited.set_external_tool_availability(context, deployment.deployment_id, :private)

      assert %{availability: :private, status: :enabled} = reload(deployment)
      assert granted_ids(deployment) == MapSet.new([granted.id])
      assert association(deployment, granted).status == :enabled
      assert association(deployment, ungranted).status == :enabled
    end

    test "lists the deployment's granted projects by title" do
      deployment = tool_deployment(availability: :private)
      other_deployment = tool_deployment(availability: :private)
      zoology = insert(:project, title: "Zoology")
      astronomy = insert(:project, title: "Astronomy")
      botany = insert(:project, title: "Botany")

      {:ok, _} =
        Audited.grant_project(audit_context(), deployment.deployment_id, zoology.id)

      {:ok, _} =
        Audited.grant_project(audit_context(), deployment.deployment_id, astronomy.id)

      {:ok, _} =
        Audited.grant_project(audit_context(), other_deployment.deployment_id, botany.id)

      assert Enum.map(PlatformExternalTools.list_granted_projects(deployment), & &1.id) ==
               [astronomy.id, zoology.id]
    end

    test "search treats percent, underscore and backslash literally in titles and slugs" do
      deployment = tool_deployment(availability: :private)

      for field <- [:title, :slug],
          {literal, decoy} <- [{"rate%", "rateX"}, {"unit_7", "unitX7"}, {"path\\", "path%"}] do
        prefix = "literal#{field}#{String.length(literal)}"
        query = prefix <> literal

        for n <- 1..12 do
          insert(:project, Map.put(%{title: "A decoy #{n}"}, field, "A#{n} #{prefix}#{decoy}"))
        end

        target = insert(:project, Map.put(%{title: "Z target"}, field, "Z #{query}"))

        assert Enum.map(
                 PlatformExternalTools.search_projects_to_grant(
                   deployment,
                   "  #{String.upcase(query)}  ",
                   11
                 ),
                 & &1.id
               ) == [target.id],
               "expected only the literal #{inspect(literal)} target in #{field}"
      end
    end

    test "searches active projects not yet granted by title or slug, up to the limit" do
      deployment = tool_deployment(availability: :private)
      other_deployment = tool_deployment(availability: :private)

      insert(:project, title: "Photon Basics", slug: "basics_1")
      insert(:project, title: "Optics", slug: "photon_optics")
      granted_elsewhere = insert(:project, title: "Photon Lab", slug: "lab_1")
      granted = insert(:project, title: "Photon Granted", slug: "granted_1")
      insert(:project, title: "Photon Deleted", slug: "deleted_1", status: :deleted)
      insert(:project, title: "Electrons", slug: "electrons_1")

      {:ok, _} =
        Audited.grant_project(audit_context(), deployment.deployment_id, granted.id)

      {:ok, _} =
        Audited.grant_project(
          audit_context(),
          other_deployment.deployment_id,
          granted_elsewhere.id
        )

      assert titles(PlatformExternalTools.search_projects_to_grant(deployment, "PHOTON", 10)) ==
               ["Optics", "Photon Basics", "Photon Lab"]

      assert titles(PlatformExternalTools.search_projects_to_grant(deployment, "photon", 2)) ==
               ["Optics", "Photon Basics"]
    end
  end

  describe "Oli.Lti.Audited.update_external_tool/3" do
    setup do
      institution = insert(:institution)

      {:ok, {pi, ar, _}} =
        Oli.Lti.Audited.register_external_tool(Oli.TestHelpers.audit_context(), %{
          "name" => "Original Tool",
          "description" => "A test tool",
          "target_link_uri" => "https://example.com/launch",
          "client_id" => "abc-123",
          "login_url" => "https://example.com/login",
          "keyset_url" => "https://example.com/keyset",
          "redirect_uris" => "https://example.com/redirect",
          "institution_id" => institution.id
        })

      %{institution: institution, platform_instance: pi, activity_registration: ar}
    end

    test "updates the tool and its activity", %{platform_instance: pi, activity_registration: ar} do
      attrs = %{"name" => "Updated Tool Name", "description" => "Updated description"}

      assert {:ok, updated} =
               Oli.Lti.Audited.update_external_tool(Oli.TestHelpers.audit_context(), pi.id, attrs)

      assert updated.name == "Updated Tool Name"

      assert Repo.get!(Oli.Activities.ActivityRegistration, ar.id).description ==
               "Updated description"
    end

    test "fails when the platform instance is not found" do
      assert {:error, :not_found} =
               Oli.Lti.Audited.update_external_tool(Oli.TestHelpers.audit_context(), -1, %{
                 "name" => "Any"
               })
    end

    test "fails on a missing required field", %{platform_instance: pi} do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Oli.Lti.Audited.update_external_tool(Oli.TestHelpers.audit_context(), pi.id, %{
                 "description" => "Only description",
                 "name" => nil
               })

      assert changeset.errors[:name]
    end

    test "fails when the activity registration is not found", %{platform_instance: pi} do
      Repo.delete_all(from(d in Oli.Lti.PlatformExternalTools.LtiExternalToolActivityDeployment))

      assert {:error, :not_found} =
               Oli.Lti.Audited.update_external_tool(Oli.TestHelpers.audit_context(), pi.id, %{
                 "name" => "New name",
                 "description" => "New description"
               })
    end

    test "fails when the activity description is missing", %{platform_instance: pi} do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Oli.Lti.Audited.update_external_tool(Oli.TestHelpers.audit_context(), pi.id, %{
                 "name" => "Valid name"
               })

      assert changeset.errors[:description]
    end
  end

  describe "get_platform_instance/1" do
    test "returns a platform_instance when found" do
      pi = insert(:platform_instance)

      result = Oli.Lti.PlatformExternalTools.get_platform_instance(pi.id)

      assert result.id == pi.id
      assert result.client_id == pi.client_id
    end

    test "returns nil when no platform_instance is found" do
      refute Oli.Lti.PlatformExternalTools.get_platform_instance(-1)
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
        page_section_resource: page_section_resource
      }
    end

    test "returns empty map when section has no LTI activities" do
      empty_section = insert(:section)

      result = PlatformExternalTools.get_section_resources_with_lti_activities(empty_section)

      assert result == %{}
    end

    test "returns map of LTI activity IDs to section resources", %{
      section: section,
      lti_activity_resource: lti_activity_resource,
      page_section_resource: page_section_resource
    } do
      result = PlatformExternalTools.get_section_resources_with_lti_activities(section)

      assert is_map(result)
      assert map_size(result) == 1
      assert Map.has_key?(result, lti_activity_resource.id)

      section_resources = result[lti_activity_resource.id]
      assert is_list(section_resources)
      assert length(section_resources) == 1
      assert hd(section_resources).id == page_section_resource.id
    end

    test "handles multiple pages referencing the same LTI activity", %{
      section: section,
      lti_activity_resource: lti_activity_resource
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

      result = PlatformExternalTools.get_section_resources_with_lti_activities(section)

      section_resources = result[lti_activity_resource.id]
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

      result = PlatformExternalTools.get_section_resources_with_lti_activities(section)

      assert map_size(result) == 2
      assert Map.has_key?(result, lti_activity_resource2.id)

      section_resources = result[lti_activity_resource2.id]
      assert length(section_resources) == 1
      assert hd(section_resources).id == page_section_resource.id
    end

    test "ignores pages that don't reference LTI activities", %{
      section: section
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

      result = PlatformExternalTools.get_section_resources_with_lti_activities(section)

      assert is_map(result)
      assert map_size(result) == 1
    end
  end

  describe "get_sections_with_lti_activities_for_platform_instance_id/1" do
    test "returns only sections that include section resources referencing deployed LTI tools" do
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

      insert(:section_resource,
        section: section,
        resource_id: lti_activity_resource.id,
        revision_id: lti_activity_revision.id,
        activity_type_id: activity_registration.id
      )

      result =
        PlatformExternalTools.get_sections_with_lti_activities_for_platform_instance_id(
          lti_deployment.platform_instance_id
        )

      assert Enum.any?(result, fn s -> s.id == section.id end)
    end

    test "returns empty list when no LTI activity deployments exist for platform" do
      platform = insert(:platform_instance)

      assert PlatformExternalTools.get_sections_with_lti_activities_for_platform_instance_id(
               platform.id
             ) == []
    end

    test "returns empty list when LTI activity is not used in any section" do
      platform = insert(:platform_instance)
      reg = insert(:activity_registration)

      _deployment =
        insert(:lti_external_tool_activity_deployment,
          platform_instance: platform,
          activity_registration: reg
        )

      assert PlatformExternalTools.get_sections_with_lti_activities_for_platform_instance_id(
               platform.id
             ) == []
    end
  end

  describe "count_sections_by_platform_instance_ids/1" do
    test "counts distinct sections for each platform instance in PostgreSQL" do
      platform_1 = insert(:platform_instance)
      platform_2 = insert(:platform_instance)

      deployment_1 =
        insert(:lti_external_tool_activity_deployment, platform_instance: platform_1)

      deployment_2 =
        insert(:lti_external_tool_activity_deployment, platform_instance: platform_2)

      section_1 = insert(:section)
      section_2 = insert(:section)

      insert(:section_resource,
        section: section_1,
        activity_type_id: deployment_1.activity_registration_id
      )

      insert(:section_resource,
        section: section_1,
        activity_type_id: deployment_1.activity_registration_id
      )

      insert(:section_resource,
        section: section_2,
        activity_type_id: deployment_1.activity_registration_id
      )

      insert(:section_resource,
        section: section_2,
        activity_type_id: deployment_2.activity_registration_id
      )

      assert PlatformExternalTools.count_sections_by_platform_instance_ids([
               platform_1.id,
               platform_2.id
             ]) == %{
               platform_1.id => 2,
               platform_2.id => 1
             }
    end

    test "omits platform instances without section usage" do
      platform = insert(:platform_instance)

      assert PlatformExternalTools.count_sections_by_platform_instance_ids([platform.id]) == %{}
    end
  end

  describe "Oli.Lti.Audited.update_external_tool_deployment/3" do
    setup do
      deployment = insert(:lti_external_tool_activity_deployment)
      %{deployment: deployment}
    end

    test "updates the deployment", %{deployment: deployment} do
      assert {:ok, updated} =
               Oli.Lti.Audited.update_external_tool_deployment(
                 Oli.TestHelpers.audit_context(),
                 deployment.deployment_id,
                 %{status: :disabled}
               )

      assert updated.status == :disabled
    end

    test "returns an error changeset for invalid attrs", %{deployment: deployment} do
      assert {:error, changeset} =
               Oli.Lti.Audited.update_external_tool_deployment(
                 Oli.TestHelpers.audit_context(),
                 deployment.deployment_id,
                 %{status: :invalid_status}
               )

      refute changeset.valid?
    end
  end

  describe "get_platform_instance_with_deployment/1" do
    test "returns the platform_instance and associated deployment when found" do
      deployment =
        insert(:lti_external_tool_activity_deployment)

      assert {returned_pi, returned_deployment} =
               Oli.Lti.PlatformExternalTools.get_platform_instance_with_deployment(
                 deployment.platform_instance_id
               )

      assert returned_pi.id == deployment.platform_instance_id
      assert returned_deployment.deployment_id == deployment.deployment_id
    end

    test "returns nil when the platform_instance does not exist" do
      refute Oli.Lti.PlatformExternalTools.get_platform_instance_with_deployment(-1)
    end

    test "returns nil when there is no associated deployment" do
      platform_instance = insert(:platform_instance)

      refute Oli.Lti.PlatformExternalTools.get_platform_instance_with_deployment(
               platform_instance.id
             )
    end
  end

  defp create_section_resource(_) do
    section = insert(:section)
    resource = insert(:resource)

    %{
      section: section,
      resource: resource,
      valid_attrs: %{
        type: :ltiResourceLink,
        url: "https://example.com/resource",
        title: "Test Resource",
        text: "Test resource description",
        custom: %{"param1" => "value1"},
        section_id: section.id,
        resource_id: resource.id
      }
    }
  end

  describe "create_section_resource_deep_link/1" do
    setup [:create_section_resource]

    test "creates a deep link with valid attributes", %{valid_attrs: valid_attrs} do
      assert {:ok, deep_link} =
               Oli.TestHelpers.create_deep_link_fixture(valid_attrs)

      assert deep_link.type == :ltiResourceLink
      assert deep_link.url == "https://example.com/resource"
      assert deep_link.title == "Test Resource"
      assert deep_link.text == "Test resource description"
      assert deep_link.custom == %{"param1" => "value1"}
      assert deep_link.section_id == valid_attrs.section_id
      assert deep_link.resource_id == valid_attrs.resource_id
    end

    test "preserves tool-returned strings longer than 255 characters", %{valid_attrs: valid_attrs} do
      attrs =
        Map.merge(valid_attrs, %{
          url: "https://example.com/launch?selection=" <> String.duplicate("a", 300),
          title: String.duplicate("Writing practice ", 30),
          text: String.duplicate("<p>Detailed writing instructions.</p>", 100)
        })

      assert {:ok, deep_link} = Oli.TestHelpers.create_deep_link_fixture(attrs)
      saved = PlatformExternalTools.get_section_resource_deep_link_by(id: deep_link.id)

      assert saved.url == attrs.url
      assert saved.title == attrs.title
      assert saved.text == attrs.text
      assert saved.custom == attrs.custom
    end

    test "creates a deep link with minimal required attributes", %{
      section: section,
      resource: resource
    } do
      minimal_attrs = %{
        type: :ltiLink,
        section_id: section.id,
        resource_id: resource.id
      }

      assert {:ok, deep_link} =
               Oli.TestHelpers.create_deep_link_fixture(minimal_attrs)

      assert deep_link.type == :ltiLink
      assert deep_link.section_id == section.id
      assert deep_link.resource_id == resource.id
      assert deep_link.url == nil
      assert deep_link.title == nil
      assert deep_link.text == nil
      assert deep_link.custom == %{}
    end

    test "fails when required attributes are missing" do
      invalid_attrs = %{
        url: "https://example.com/resource",
        title: "Test Resource"
        # missing type, section_id, resource_id
      }

      assert {:error, changeset} =
               Oli.TestHelpers.create_deep_link_fixture(invalid_attrs)

      refute changeset.valid?
      # type has a default value, so only section_id and resource_id should have errors
      assert changeset.errors[:section_id]
      assert changeset.errors[:resource_id]
    end

    test "fails with invalid type" do
      invalid_attrs = %{
        type: :invalidType,
        section_id: 1,
        resource_id: 1
      }

      assert {:error, changeset} =
               Oli.TestHelpers.create_deep_link_fixture(invalid_attrs)

      refute changeset.valid?
      assert changeset.errors[:type]
    end
  end

  describe "upsert_section_resource_deep_link/1" do
    setup [:create_section_resource]

    test "creates a new deep link when none exists", %{valid_attrs: valid_attrs} do
      assert {:ok, deep_link} =
               Oli.TestHelpers.upsert_deep_link_fixture(valid_attrs)

      assert deep_link.type == :ltiResourceLink
      assert deep_link.url == "https://example.com/resource"
      assert deep_link.title == "Test Resource"
    end

    test "updates existing deep link when one exists", %{valid_attrs: valid_attrs} do
      # Create initial deep link
      {:ok, initial_deep_link} =
        Oli.TestHelpers.create_deep_link_fixture(valid_attrs)

      # Upsert with updated attributes
      updated_attrs =
        Map.merge(valid_attrs, %{
          url: "https://updated.com/resource",
          title: "Updated Resource",
          custom: %{"updated" => "value"}
        })

      assert {:ok, updated_deep_link} =
               Oli.TestHelpers.upsert_deep_link_fixture(updated_attrs)

      # Should have same ID (updated, not created new)
      assert updated_deep_link.id == initial_deep_link.id
      assert updated_deep_link.url == "https://updated.com/resource"
      assert updated_deep_link.title == "Updated Resource"
      assert updated_deep_link.custom == %{"updated" => "value"}

      # Verify only one record exists
      count =
        Repo.aggregate(Oli.Lti.PlatformExternalTools.LtiSectionResourceDeepLink, :count, :id)

      assert count == 1
    end

    test "handles conflict on section_id and resource_id combination", %{
      section: section,
      resource: resource
    } do
      attrs1 = %{
        type: :ltiResourceLink,
        url: "https://first.com",
        title: "First",
        section_id: section.id,
        resource_id: resource.id
      }

      attrs2 = %{
        type: :ltiResourceLink,
        url: "https://second.com",
        title: "Second",
        section_id: section.id,
        resource_id: resource.id
      }

      # Create first record
      {:ok, first_deep_link} =
        Oli.TestHelpers.upsert_deep_link_fixture(attrs1)

      # Upsert second record with same section_id and resource_id
      {:ok, second_deep_link} =
        Oli.TestHelpers.upsert_deep_link_fixture(attrs2)

      # Should be same record ID (updated)
      assert first_deep_link.id == second_deep_link.id
      assert second_deep_link.type == :ltiResourceLink
      assert second_deep_link.url == "https://second.com"
      assert second_deep_link.title == "Second"
    end
  end

  describe "get_section_resource_deep_link_by/1" do
    setup [:create_section_resource]

    test "returns deep link when found", %{valid_attrs: valid_attrs} do
      {:ok, created_deep_link} =
        Oli.TestHelpers.create_deep_link_fixture(valid_attrs)

      result =
        PlatformExternalTools.get_section_resource_deep_link_by(
          section_id: valid_attrs.section_id,
          resource_id: valid_attrs.resource_id
        )

      assert result.id == created_deep_link.id
      assert result.type == :ltiResourceLink
      assert result.url == "https://example.com/resource"
    end

    test "returns nil when not found" do
      result =
        PlatformExternalTools.get_section_resource_deep_link_by(
          section_id: 999,
          resource_id: 999
        )

      assert result == nil
    end

    test "can search by different attributes", %{valid_attrs: valid_attrs} do
      {:ok, created_deep_link} =
        Oli.TestHelpers.create_deep_link_fixture(valid_attrs)

      # Search by ID
      result =
        PlatformExternalTools.get_section_resource_deep_link_by(id: created_deep_link.id)

      assert result.id == created_deep_link.id

      # Search by type
      result =
        PlatformExternalTools.get_section_resource_deep_link_by(type: :ltiResourceLink)

      assert result.id == created_deep_link.id

      # Search by URL
      result =
        PlatformExternalTools.get_section_resource_deep_link_by(
          url: "https://example.com/resource"
        )

      assert result.id == created_deep_link.id
    end
  end

  describe "update_section_resource_deep_link/2" do
    setup [:create_section_resource]

    test "successfully updates deep link", %{valid_attrs: valid_attrs} do
      {:ok, deep_link} = Oli.TestHelpers.create_deep_link_fixture(valid_attrs)

      update_attrs = %{
        type: :ltiAssignmentAndGradeServices,
        url: "https://updated.com/resource",
        title: "Updated Title",
        text: "Updated description",
        custom: %{"new_param" => "new_value"}
      }

      assert {:ok, updated_deep_link} =
               Oli.TestHelpers.update_deep_link_fixture(deep_link, update_attrs)

      assert updated_deep_link.id == deep_link.id
      assert updated_deep_link.type == :ltiAssignmentAndGradeServices
      assert updated_deep_link.url == "https://updated.com/resource"
      assert updated_deep_link.title == "Updated Title"
      assert updated_deep_link.text == "Updated description"
      assert updated_deep_link.custom == %{"new_param" => "new_value"}
    end

    test "returns error changeset for invalid updates", %{valid_attrs: valid_attrs} do
      {:ok, deep_link} = Oli.TestHelpers.create_deep_link_fixture(valid_attrs)

      invalid_attrs = %{
        type: :invalidType
      }

      assert {:error, changeset} =
               Oli.TestHelpers.update_deep_link_fixture(deep_link, invalid_attrs)

      refute changeset.valid?
      assert changeset.errors[:type]
    end

    test "can partially update fields", %{valid_attrs: valid_attrs} do
      {:ok, deep_link} = Oli.TestHelpers.create_deep_link_fixture(valid_attrs)

      update_attrs = %{
        title: "Only Title Updated"
      }

      assert {:ok, updated_deep_link} =
               Oli.TestHelpers.update_deep_link_fixture(deep_link, update_attrs)

      # Only title should be updated
      assert updated_deep_link.title == "Only Title Updated"
      # Other fields should remain the same
      assert updated_deep_link.type == deep_link.type
      assert updated_deep_link.url == deep_link.url
      assert updated_deep_link.text == deep_link.text
      assert updated_deep_link.custom == deep_link.custom
    end
  end

  describe "delete_section_resource_deep_link/1" do
    setup [:create_section_resource]

    test "successfully deletes deep link", %{valid_attrs: valid_attrs} do
      {:ok, deep_link} = Oli.TestHelpers.create_deep_link_fixture(valid_attrs)

      assert {:ok, deleted_deep_link} =
               Oli.TestHelpers.delete_deep_link_fixture(deep_link)

      assert deleted_deep_link.id == deep_link.id

      # Verify it's actually deleted
      result = PlatformExternalTools.get_section_resource_deep_link_by(id: deep_link.id)
      assert result == nil
    end

    test "returns error when trying to delete non-existent record", %{
      section: section,
      resource: resource
    } do
      # Create and delete a deep link first
      {:ok, deep_link} =
        Oli.TestHelpers.create_deep_link_fixture(%{
          type: :ltiResourceLink,
          section_id: section.id,
          resource_id: resource.id
        })

      {:ok, _} = Oli.TestHelpers.delete_deep_link_fixture(deep_link)

      # Try to delete the same record again - this should raise a stale entry error
      assert_raise Ecto.StaleEntryError, fn ->
        Oli.TestHelpers.delete_deep_link_fixture(deep_link)
      end
    end
  end

  describe "integration scenarios" do
    setup [:create_section_resource]

    test "complete lifecycle: create, read, update, delete", %{
      section: section,
      resource: resource
    } do
      # Create
      attrs = %{
        type: :ltiResourceLink,
        url: "https://example.com",
        title: "Original Title",
        section_id: section.id,
        resource_id: resource.id
      }

      {:ok, deep_link} = Oli.TestHelpers.create_deep_link_fixture(attrs)
      assert deep_link.title == "Original Title"

      # Read
      found = PlatformExternalTools.get_section_resource_deep_link_by(id: deep_link.id)
      assert found.id == deep_link.id

      # Update
      {:ok, updated} =
        Oli.TestHelpers.update_deep_link_fixture(deep_link, %{
          title: "Updated Title"
        })

      assert updated.title == "Updated Title"

      # Delete
      {:ok, _} = Oli.TestHelpers.delete_deep_link_fixture(updated)

      # Verify deletion
      refute PlatformExternalTools.get_section_resource_deep_link_by(id: deep_link.id)
    end

    test "upsert behavior maintains referential integrity", %{
      section: section,
      resource: resource
    } do
      attrs = %{
        type: :ltiResourceLink,
        url: "https://example.com",
        section_id: section.id,
        resource_id: resource.id
      }

      # First upsert creates
      {:ok, first} = Oli.TestHelpers.upsert_deep_link_fixture(attrs)

      # Second upsert updates
      updated_attrs = Map.put(attrs, :title, "Updated")
      {:ok, second} = Oli.TestHelpers.upsert_deep_link_fixture(updated_attrs)

      # Should be same record
      assert first.id == second.id
      assert second.title == "Updated"

      # Should only have one record total
      count =
        Repo.aggregate(Oli.Lti.PlatformExternalTools.LtiSectionResourceDeepLink, :count, :id)

      assert count == 1
    end
  end

  defp tool_deployment(attrs) do
    insert(
      :lti_external_tool_activity_deployment,
      Keyword.merge(
        [activity_registration: build(:activity_registration, globally_available: false)],
        attrs
      )
    )
  end

  defp reload(deployment) do
    Repo.get!(
      Oli.Lti.PlatformExternalTools.LtiExternalToolActivityDeployment,
      deployment.deployment_id
    )
  end

  defp granted_ids(deployment) do
    deployment
    |> PlatformExternalTools.list_granted_projects()
    |> MapSet.new(& &1.id)
  end

  defp add_enabled(deployment, project) do
    insert(:activity_registration_project,
      activity_registration_id: deployment.activity_registration_id,
      project_id: project.id,
      status: :enabled
    )
  end

  defp association(%{activity_registration_id: registration_id}, project) do
    Repo.get_by(Oli.Activities.ActivityRegistrationProject,
      activity_registration_id: registration_id,
      project_id: project.id
    )
  end

  defp titles(projects), do: Enum.map(projects, & &1.title)
end
