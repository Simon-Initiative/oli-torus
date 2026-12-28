defmodule OliWeb.Api.LtiControllerTest do
  use OliWeb.ConnCase

  import Oli.Factory
  import Mox

  setup :verify_on_exit!

  alias Oli.Authoring.Editing.{ActivityEditor, PageEditor}
  alias Oli.Delivery.Sections
  alias Oli.Test.MockHTTP

  defp accept_json(%{conn: conn}) do
    {:ok, conn: put_req_header(conn, "accept", "application/json")}
  end

  setup [:accept_json]

  describe "authoring launch_details" do
    setup [:setup_project]

    test "returns LTI launch details", %{conn: conn, project: project, activity_id: activity_id} do
      conn = get(conn, ~p"/api/v1/lti/projects/#{project.slug}/launch_details/#{activity_id}")
      response = json_response(conn, 200)
      launch_params = response["launch_params"]

      assert response["name"] == "some name"

      assert launch_params["iss"] == Oli.Utils.get_base_url()
      assert launch_params["client_id"] == "some client_id"

      assert launch_params["target_link_uri"] == "some target_link_uri"

      assert launch_params["login_url"] == "some login_url"
      assert launch_params["login_hint"] != nil
      assert launch_params["lti_deployment_id"] != nil
      assert launch_params["lti_message_hint"] != nil
      assert launch_params["lti_message_hint"] != launch_params["login_hint"]
      assert response["status"] != nil

      assert {:ok, payload} =
               Phoenix.Token.verify(
                 OliWeb.Endpoint,
                 "lti_message_hint",
                 launch_params["lti_message_hint"]
               )

      assert payload == %{
               "deployment_id" => launch_params["lti_deployment_id"],
               "endpoint" => "project_launch_details",
               "login_hint" => launch_params["login_hint"],
               "resource_id" => to_string(activity_id)
             }
    end
  end

  describe "delivery launch_details" do
    setup [:setup_section]

    test "returns LTI launch details", %{conn: conn, section: section, activity_id: activity_id} do
      conn = get(conn, ~p"/api/v1/lti/sections/#{section.slug}/launch_details/#{activity_id}")
      response = json_response(conn, 200)
      launch_params = response["launch_params"]

      assert response["name"] == "some name"
      assert launch_params["iss"] == Oli.Utils.get_base_url()
      assert launch_params["client_id"] == "some client_id"

      assert launch_params["target_link_uri"] == "some target_link_uri"

      assert launch_params["login_url"] == "some login_url"
      assert launch_params["login_hint"] != nil
      assert launch_params["lti_deployment_id"] != nil
      assert launch_params["lti_message_hint"] != nil
      assert launch_params["lti_message_hint"] != launch_params["login_hint"]
      assert response["status"] != nil

      assert {:ok, payload} =
               Phoenix.Token.verify(
                 OliWeb.Endpoint,
                 "lti_message_hint",
                 launch_params["lti_message_hint"]
               )

      assert payload == %{
               "deployment_id" => launch_params["lti_deployment_id"],
               "endpoint" => "section_launch_details",
               "login_hint" => launch_params["login_hint"],
               "resource_id" => to_string(activity_id)
             }
    end
  end

  describe "auth_token" do
    setup [:accept_json]

    defp generate_client_assertion(client_id, key, kid) do
      now = DateTime.utc_now() |> DateTime.to_unix()

      claims = %{
        "iss" => client_id,
        "sub" => client_id,
        "aud" => client_id,
        "iat" => now,
        "exp" => now + 3600,
        "jti" => UUID.uuid4()
      }

      jwk = JOSE.JWK.from_pem(key)

      {_, jwt} =
        JOSE.JWT.sign(
          jwk,
          %{"alg" => "RS256", "kid" => kid},
          claims
        )
        |> JOSE.JWS.compact()

      jwt
    end

    test "returns access token for valid client_assertion", %{conn: conn} do
      client_id = "test-client-id"
      key_pem = File.read!("test/support/fixtures/test_rsa_private.pem")

      public_jwk =
        JOSE.JWK.from_pem(key_pem)
        |> JOSE.JWK.to_public()
        |> JOSE.JWK.to_map()
        |> elem(1)
        |> Map.put("kid", "test-kid")

      keyset_url = "https://some-tool.example.edu/.well-known/jwks.json"

      # Insert a platform instance using Oli.Factory
      insert(:platform_instance, %{
        client_id: client_id,
        keyset_url: keyset_url
      })

      # Expect HTTP request to fetch the keyset using Mox
      MockHTTP
      |> expect(:get, fn ^keyset_url ->
        {:ok,
         %HTTPoison.Response{
           status_code: 200,
           body: Jason.encode!(%{"keys" => [public_jwk]})
         }}
      end)

      client_assertion = generate_client_assertion(client_id, key_pem, "test-kid")

      params = %{
        "grant_type" => "client_credentials",
        "client_assertion" => client_assertion,
        "scope" =>
          "https://purl.imsglobal.org/spec/lti-ags/scope/result.readonly https://purl.imsglobal.org/spec/lti-ags/scope/score https://purl.imsglobal.org/spec/lti-ags/scope/lineitem"
      }

      conn = post(conn, ~p"/lti/auth/token", params)
      resp = json_response(conn, 200)
      assert resp["access_token"]
      assert resp["token_type"] == "bearer"
      assert resp["expires_in"] == 3600

      assert resp["scope"] ==
               "https://purl.imsglobal.org/spec/lti-ags/scope/result.readonly https://purl.imsglobal.org/spec/lti-ags/scope/score https://purl.imsglobal.org/spec/lti-ags/scope/lineitem"
    end

    @tag capture_log: true
    test "returns 401 for invalid client_assertion", %{conn: conn} do
      params = %{
        "grant_type" => "client_credentials",
        "client_assertion" => "invalid.jwt.token",
        "scope" => "scope1"
      }

      conn = post(conn, ~p"/lti/auth/token", params)
      assert json_response(conn, 401)["error"] == "invalid_request"
    end

    @tag capture_log: true
    test "returns 400 for missing params", %{conn: conn} do
      conn = post(conn, ~p"/lti/auth/token", %{})
      assert json_response(conn, 400)["error"] == "invalid_request"
    end
  end

  describe "developer key json" do
    test "returns developer key json", %{conn: conn} do
      conn = get(conn, Routes.lti_path(conn, :developer_key_json))

      {:ok, active_jwk} = Lti_1p3.get_active_jwk()

      public_jwk =
        JOSE.JWK.from_pem(active_jwk.pem)
        |> JOSE.JWK.to_public()
        |> JOSE.JWK.to_map()
        |> (fn {_kty, public_jwk} -> public_jwk end).()
        |> Map.put("kid", active_jwk.kid)

      assert json_response(conn, 200) != nil

      assert json_response(conn, 200)
             |> Map.get("extensions")
             |> Enum.find(fn %{"platform" => p} -> p == "canvas.instructure.com" end)
             |> Map.get("privacy_level") =~ "public"

      assert json_response(conn, 200) |> Map.get("title") =~ "OLI Torus"

      assert json_response(conn, 200) |> Map.get("description") =~
               "Create, deliver and iteratively improve course content"

      assert json_response(conn, 200) |> Map.get("oidc_initiation_url") =~
               "https://localhost/lti/login"

      assert json_response(conn, 200) |> Map.get("target_link_uri") =~
               "https://localhost/lti/launch"

      assert json_response(conn, 200) |> Map.get("public_jwk_url") =~
               "https://localhost/.well-known/jwks.json"

      assert json_response(conn, 200) |> Map.get("scopes") == [
               "https://purl.imsglobal.org/spec/lti-ags/scope/lineitem",
               "https://purl.imsglobal.org/spec/lti-ags/scope/lineitem.readonly",
               "https://purl.imsglobal.org/spec/lti-ags/scope/result.readonly",
               "https://purl.imsglobal.org/spec/lti-ags/scope/score",
               "https://purl.imsglobal.org/spec/lti-nrps/scope/contextmembership.readonly"
             ]

      %{"extensions" => [%{"settings" => %{"placements" => placements}} | _]} =
        json_response(conn, 200)

      assert placements == [
               %{
                 "icon_url" => "https://localhost/branding/prod/oli_torus_icon.png",
                 "message_type" => "LtiResourceLinkRequest",
                 "placement" => "link_selection"
               },
               %{
                 "message_type" => "LtiResourceLinkRequest",
                 "placement" => "assignment_selection"
               },
               %{
                 "message_type" => "LtiResourceLinkRequest",
                 "placement" => "course_navigation",
                 "default" => "disabled",
                 "windowTarget" => "_blank"
               }
             ]

      assert json_response(conn, 200) |> Map.get("public_jwk") |> Map.get("kid") ==
               public_jwk["kid"]

      assert json_response(conn, 200) |> Map.get("public_jwk") |> Map.get("n") == public_jwk["n"]
    end

    test "with course navigation enabled", %{conn: conn} do
      conn =
        get(
          conn,
          Routes.lti_path(conn, :developer_key_json, course_navigation_default: "enabled")
        )

      %{"extensions" => [%{"settings" => %{"placements" => placements}} | _]} =
        json_response(conn, 200)

      assert placements == [
               %{
                 "icon_url" => "https://localhost/branding/prod/oli_torus_icon.png",
                 "message_type" => "LtiResourceLinkRequest",
                 "placement" => "link_selection"
               },
               %{
                 "message_type" => "LtiResourceLinkRequest",
                 "placement" => "assignment_selection"
               },
               %{
                 "message_type" => "LtiResourceLinkRequest",
                 "placement" => "course_navigation",
                 "default" => "enabled",
                 "windowTarget" => "_blank"
               }
             ]
    end
  end

  defp create_lti_external_tool_activity() do
    attrs = %{
      "client_id" => "some client_id",
      "custom_params" => "some custom_params",
      "description" => "some description",
      "keyset_url" => "some keyset_url",
      "login_url" => "some login_url",
      "name" => "some name",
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
