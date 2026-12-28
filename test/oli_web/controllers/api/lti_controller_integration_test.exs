defmodule OliWeb.Api.LtiControllerIntegrationTest do
  use OliWeb.ConnCase

  import Mox

  setup :verify_on_exit!

  alias Oli.Lti.PlatformExternalTools
  alias Oli.Authoring.Editing.{ActivityEditor, PageEditor}
  alias Oli.Delivery.Sections

  defp accept_json(%{conn: conn}) do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:accept_json]

  describe "LTI API Response Structure Integration Tests - Authoring" do
    setup [:setup_project]

    test "API response structure matches frontend component expectations for authoring", %{
      conn: conn,
      project: project,
      activity_id: activity_id
    } do
      conn = get(conn, ~p"/api/v1/lti/projects/#{project.slug}/launch_details/#{activity_id}")

      response = json_response(conn, 200)

      # Test that the response has the expected top-level structure
      assert Map.has_key?(response, "name")
      assert Map.has_key?(response, "launch_params")
      assert Map.has_key?(response, "status")
      assert Map.has_key?(response, "deep_linking_enabled")
      assert Map.has_key?(response, "can_configure_tool")

      # Test that status is at the top level
      refute Map.has_key?(response["launch_params"], "status")
      assert response["status"] != nil

      # Test that launch_params contains expected LTI parameters
      launch_params = response["launch_params"]
      assert Map.has_key?(launch_params, "iss")
      assert Map.has_key?(launch_params, "login_hint")
      assert Map.has_key?(launch_params, "client_id")
      assert Map.has_key?(launch_params, "target_link_uri")
      assert Map.has_key?(launch_params, "login_url")
      assert Map.has_key?(launch_params, "lti_deployment_id")
      assert Map.has_key?(launch_params, "lti_message_hint")
      assert launch_params["lti_message_hint"] != launch_params["login_hint"]
    end
  end

  describe "LTI API Response Structure Integration Tests - Delivery" do
    setup [:setup_project, :setup_section]

    test "API response structure matches frontend component expectations for delivery", %{
      conn: conn,
      section: section,
      activity_id: activity_id
    } do
      conn = get(conn, ~p"/api/v1/lti/sections/#{section.slug}/launch_details/#{activity_id}")

      response = json_response(conn, 200)

      # Test that the response has the expected top-level structure
      assert Map.has_key?(response, "name")
      assert Map.has_key?(response, "launch_params")
      assert Map.has_key?(response, "status")
      assert Map.has_key?(response, "deep_linking_enabled")
      assert Map.has_key?(response, "deep_link")
      assert Map.has_key?(response, "can_configure_tool")

      # Test that status is at the top level
      refute Map.has_key?(response["launch_params"], "status")
      assert response["status"] != nil

      # Test that launch_params contains expected LTI parameters
      launch_params = response["launch_params"]
      assert Map.has_key?(launch_params, "iss")
      assert Map.has_key?(launch_params, "login_hint")
      assert Map.has_key?(launch_params, "client_id")
      assert Map.has_key?(launch_params, "target_link_uri")
      assert Map.has_key?(launch_params, "login_url")
      assert Map.has_key?(launch_params, "lti_deployment_id")
      assert Map.has_key?(launch_params, "lti_message_hint")
      assert launch_params["lti_message_hint"] != launch_params["login_hint"]
    end

    test "deep linking launch details matches frontend component expectations", %{
      conn: conn,
      section: section,
      activity_id: activity_id,
      student: student,
      project: project
    } do
      enable_configuration(project, section, activity_id, student)

      conn =
        post(
          put_req_header(
            conn,
            "origin",
            Oli.Utils.get_base_url() |> URI.parse() |> Map.put(:path, nil) |> URI.to_string()
          ),
          ~p"/api/v1/lti/sections/#{section.slug}/deep_linking_launch_details/#{activity_id}"
        )

      response = json_response(conn, 200)

      # Test that the response has the expected structure
      assert Map.has_key?(response, "name")
      assert Map.has_key?(response, "launch_params")
      assert Map.has_key?(response, "status")

      # Test that status is at the top level (consistent with regular launch details)
      refute Map.has_key?(response["launch_params"], "status")
      assert response["status"] != nil

      # Test that launch_params contains expected LTI parameters for deep linking
      launch_params = response["launch_params"]
      assert Map.has_key?(launch_params, "iss")
      assert Map.has_key?(launch_params, "login_hint")
      assert Map.has_key?(launch_params, "client_id")
      assert Map.has_key?(launch_params, "target_link_uri")
      assert Map.has_key?(launch_params, "login_url")
      assert Map.has_key?(launch_params, "lti_deployment_id")
      assert Map.has_key?(launch_params, "lti_message_hint")
      assert Map.has_key?(launch_params, "lti_message_type")
      assert launch_params["lti_message_type"] == "LtiDeepLinkingRequest"
      assert launch_params["lti_message_hint"] != launch_params["login_hint"]

      assert {:ok, payload} =
               Phoenix.Token.verify(
                 OliWeb.Endpoint,
                 "lti_message_hint",
                 launch_params["lti_message_hint"]
               )

      assert payload == %{
               "deployment_id" => launch_params["lti_deployment_id"],
               "endpoint" => "deep_linking_launch_details",
               "login_hint" => launch_params["login_hint"],
               "lti_message_type" => "LtiDeepLinkingRequest",
               "resource_id" => to_string(activity_id)
             }
    end

    test "deep linking message hint changes with message type context", %{
      conn: conn,
      section: section,
      activity_id: activity_id,
      student: student,
      project: project
    } do
      enable_configuration(project, section, activity_id, student)

      standard_conn =
        get(conn, ~p"/api/v1/lti/sections/#{section.slug}/launch_details/#{activity_id}")

      deep_linking_conn =
        post(
          put_req_header(
            conn,
            "origin",
            Oli.Utils.get_base_url() |> URI.parse() |> Map.put(:path, nil) |> URI.to_string()
          ),
          ~p"/api/v1/lti/sections/#{section.slug}/deep_linking_launch_details/#{activity_id}"
        )

      standard_launch_params = json_response(standard_conn, 200)["launch_params"]
      deep_linking_launch_params = json_response(deep_linking_conn, 200)["launch_params"]

      assert standard_launch_params["lti_message_hint"] !=
               deep_linking_launch_params["lti_message_hint"]
    end
  end

  defp enable_configuration(project, section, activity_id, instructor) do
    {:ok, _} =
      Sections.enroll(instructor.id, section.id, [
        Lti_1p3.Roles.ContextRoles.get_role(:context_instructor)
      ])

    revision = Oli.Publishing.AuthoringResolver.from_resource_id(project.slug, activity_id)

    deployment =
      PlatformExternalTools.get_lti_external_tool_activity_deployment_by(
        activity_registration_id: revision.activity_type_id
      )

    {:ok, _} =
      Oli.Lti.Audited.update_external_tool_deployment(
        Oli.TestHelpers.audit_context(),
        deployment.deployment_id,
        %{
          deep_linking_enabled: true
        }
      )
  end

  defp create_lti_external_tool_activity() do
    # Use unique client_id to avoid conflicts
    unique_id = UUID.uuid4()

    attrs = %{
      "client_id" => "integration_test_client_#{unique_id}",
      "custom_params" => "some custom_params",
      "description" => "some description",
      "keyset_url" => "some keyset_url",
      "login_url" => "some login_url",
      "name" => "Integration Test Tool #{unique_id}",
      "redirect_uris" => "some redirect_uris",
      "target_link_uri" => "some target_link_uri"
    }

    Oli.Lti.Audited.register_external_tool(Oli.TestHelpers.audit_context(), attrs)
  end

  def setup_section(%{conn: conn}) do
    {:ok, seeds} = setup_project(%{conn: conn})

    {:ok, pub1} =
      Oli.TestHelpers.publish_project_fixture(seeds.project, "some changes", seeds.author.id)

    {:ok, section} =
      Sections.create_section(%{
        title: "3",
        registration_open: true,
        open_and_free: true,
        context_id: UUID.uuid4(),
        institution_id: seeds.institution.id,
        base_project_id: seeds.project.id,
        analytics_version: :v1
      })
      |> then(fn {:ok, section} -> section end)
      |> Sections.create_section_resources(pub1)

    student = user_fixture(%{independent_learner: false})

    Sections.enroll(student.id, section.id, [
      Lti_1p3.Roles.ContextRoles.get_role(:context_learner)
    ])

    conn =
      log_in_user(
        conn,
        student
      )

    {:ok,
     Map.merge(seeds, %{
       conn: conn,
       section: section,
       student: student
     })}
  end

  def setup_project(%{conn: conn}) do
    {:ok, {_platform_instance, activity_registration, deployment}} =
      create_lti_external_tool_activity()

    seeds = Oli.Seeder.base_project_with_resource2()

    project = Map.get(seeds, :project)

    {:ok, _grant} =
      Oli.Lti.Audited.grant_project(audit_context(), deployment.deployment_id, project.id)

    revision = Map.get(seeds, :revision1)
    author = Map.get(seeds, :author)

    content = %{
      "openInNewTab" => "true",
      "authoring" => %{
        "parts" => []
      }
    }

    {:ok, {%{slug: slug, resource_id: activity_id}, _}} =
      ActivityEditor.create(project.slug, activity_registration.slug, author, content, [])

    {:ok, {%{slug: slug2, resource_id: activity_id2}, _}} =
      ActivityEditor.create(project.slug, activity_registration.slug, author, content, [])

    # Existing activities must still launch after the Private tool grant is removed.
    {:ok, :revoked} =
      Oli.Lti.Audited.revoke_project(audit_context(), deployment.deployment_id, project.id)

    seeds = Map.put(seeds, :activity_id, activity_id) |> Map.put(:activity_id2, activity_id2)

    update = %{
      "content" => %{
        "version" => "0.1.0",
        "model" => [
          %{
            "type" => "activity-reference",
            "id" => "1",
            "activity_id" => Oli.Resources.get_resource_from_slug(slug).id
          },
          %{
            "type" => "activity-reference",
            "id" => "2",
            "activity_id" => Oli.Resources.get_resource_from_slug(slug2).id
          }
        ]
      }
    }

    PageEditor.acquire_lock(project.slug, revision.slug, author.email)

    assert {:ok, _} =
             Oli.Authoring.Audited.edit_page(
               author_audit_context(),
               project.slug,
               revision.slug,
               author.email,
               update
             )

    conn =
      log_in_author(
        conn,
        seeds.author
      )

    {:ok, Map.merge(%{conn: conn}, seeds)}
  end
end
