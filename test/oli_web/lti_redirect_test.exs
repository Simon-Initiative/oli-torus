defmodule OliWeb.LtiRedirectTest do
  use OliWeb.ConnCase

  import Oli.Factory

  alias Lti_1p3.Roles.{ContextRoles, PlatformRoles}
  alias Oli.Accounts
  alias Oli.Delivery.Sections
  alias OliWeb.LtiRedirect

  @telemetry_prefix [:oli, :lti]

  describe "redirect_from_lti_params/3" do
    test "routes a launch to the section of its own deployment, not another deployment's",
         %{conn: conn} do
      user = insert(:user, independent_learner: false)
      registration = insert(:lti_registration)
      context_id = "shared-context-#{System.unique_integer([:positive])}"

      first_deployment =
        insert(:lti_deployment, registration: registration, deployment_id: "deployment-a")

      second_deployment =
        insert(:lti_deployment, registration: registration, deployment_id: "deployment-b")

      first_section =
        insert(:section, lti_1p3_deployment: first_deployment, context_id: context_id)

      second_section =
        insert(:section, lti_1p3_deployment: second_deployment, context_id: context_id)

      lti_params = %{
        "iss" => registration.issuer,
        "aud" => [registration.client_id],
        "https://purl.imsglobal.org/spec/lti/claim/context" => %{"id" => context_id},
        "https://purl.imsglobal.org/spec/lti/claim/deployment_id" =>
          second_deployment.deployment_id,
        "https://purl.imsglobal.org/spec/lti/claim/roles" => [
          "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"
        ]
      }

      conn =
        conn
        |> assign(:current_user, user)
        |> LtiRedirect.redirect_from_lti_params(lti_params, source: :current_launch)

      assert redirected_to(conn) == "/sections/#{second_section.slug}"
      refute redirected_to(conn) == "/sections/#{first_section.slug}"
    end

    test "saved launch roles cannot restore instructor routing after designation or clearing", %{
      conn: conn
    } do
      section = insert(:section, type: :enrollable)
      user = insert(:user, independent_learner: false)
      admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)
      learner = Lti_1p3.Roles.ContextRoles.get_role(:context_learner)
      {:ok, _} = Oli.Delivery.Sections.enroll(user.id, section.id, [learner])
      claims = lti_params(section, "Instructor", %{})

      for choice <- [learner.id, :clear_override] do
        assert {:ok, _} =
                 Oli.Delivery.Sections.RoleDesignation.change_role(
                   admin,
                   section.id,
                   user.id,
                   choice
                 )

        response =
          conn
          |> assign(:current_user, user)
          |> LtiRedirect.redirect_from_lti_params(claims, source: :latest_user_lti_params)

        assert redirected_to(response) == "/sections/#{section.slug}"
      end
    end

    for role <- [:institution_administrator, :system_administrator] do
      @admin_role PlatformRoles.get_role(role)

      test "an enrolled LMS #{role} lands on Manage only within its institution" do
        home = insert(:section, type: :enrollable)
        other = insert(:section, type: :enrollable)
        admin = insert(:user, independent_learner: false, lti_institution_id: home.institution_id)

        {:ok, admin} =
          Accounts.Audited.sync_platform_roles(
            Oli.Auditing.Context.for_system(:provider_provisioning),
            admin.id,
            [@admin_role]
          )

        learner = ContextRoles.get_role(:context_learner)
        {:ok, _} = Sections.enroll(admin.id, home.id, [learner])
        {:ok, _} = Sections.enroll(admin.id, other.id, [learner])

        assert LtiRedirect.launch_destination(lti_params(home, "Learner", %{}), user: admin) ==
                 {:redirect, "/sections/#{home.slug}/manage"}

        assert LtiRedirect.launch_destination(lti_params(other, "Learner", %{}), user: admin) ==
                 {:redirect, "/sections/#{other.slug}"}

        {:ok, _} = Sections.enroll(admin.id, home.id, [learner], :suspended)

        assert LtiRedirect.launch_destination(lti_params(home, "Learner", %{}), user: admin) ==
                 {:redirect, "/sections/#{home.slug}"}
      end
    end

    test "emits redirect resolution telemetry with transport method", %{conn: conn} do
      handler_id = attach_handler([@telemetry_prefix ++ [:redirect_resolution]])

      user = insert(:user, independent_learner: false)
      deployment = insert(:lti_deployment)

      section =
        insert(:section,
          lti_1p3_deployment: deployment,
          context_id: "telemetry-context"
        )

      lti_params = %{
        "iss" => deployment.registration.issuer,
        "aud" => [deployment.registration.client_id],
        "https://purl.imsglobal.org/spec/lti/claim/context" => %{"id" => section.context_id},
        "https://purl.imsglobal.org/spec/lti/claim/deployment_id" => deployment.deployment_id,
        "https://purl.imsglobal.org/spec/lti/claim/roles" => [
          "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"
        ]
      }

      conn =
        conn
        |> assign(:current_user, user)
        |> LtiRedirect.redirect_from_lti_params(lti_params,
          source: :current_launch,
          transport_method: :session_storage
        )

      assert redirected_to(conn) == "/sections/#{section.slug}"

      assert_receive {:telemetry_event, [:oli, :lti, :redirect_resolution], %{count: 1}, meta}
      assert meta.transport_method == :session_storage
      assert meta.outcome == :section_home
      assert meta.source == :current_launch

      detach_handler(handler_id)
    end

    test "launch destination resolves against current section state instead of stored section snapshot",
         %{conn: conn} do
      user = insert(:user, independent_learner: false)
      deployment = insert(:lti_deployment)

      section =
        insert(:section,
          lti_1p3_deployment: deployment,
          context_id: "live-context"
        )

      lti_params = %{
        "iss" => deployment.registration.issuer,
        "aud" => [deployment.registration.client_id],
        "https://purl.imsglobal.org/spec/lti/claim/context" => %{"id" => section.context_id},
        "https://purl.imsglobal.org/spec/lti/claim/deployment_id" => deployment.deployment_id,
        "https://purl.imsglobal.org/spec/lti/claim/roles" => [
          "http://purl.imsglobal.org/vocab/lis/v2/membership#Learner"
        ]
      }

      conn =
        conn
        |> assign(:current_user, user)
        |> LtiRedirect.redirect_from_lti_params(lti_params, source: :current_launch)

      assert redirected_to(conn) == "/sections/#{section.slug}"
    end

    test "launch destination falls back to section creation when the current context has no section",
         %{conn: conn} do
      user = insert(:user, independent_learner: false)
      deployment = insert(:lti_deployment)

      lti_params = %{
        "iss" => deployment.registration.issuer,
        "aud" => [deployment.registration.client_id],
        "https://purl.imsglobal.org/spec/lti/claim/context" => %{"id" => "deleted-context"},
        "https://purl.imsglobal.org/spec/lti/claim/deployment_id" => deployment.deployment_id,
        "https://purl.imsglobal.org/spec/lti/claim/roles" => [
          "http://purl.imsglobal.org/vocab/lis/v2/membership#Instructor"
        ]
      }

      conn =
        conn
        |> assign(:current_user, user)
        |> LtiRedirect.redirect_from_lti_params(lti_params,
          allow_new_section_creation: true,
          source: :current_launch
        )

      assert redirected_to(conn) == "/sections/new/deleted-context"
    end

    test "launches a learner directly into a page named by the custom claim", %{conn: conn} do
      user = insert(:user, independent_learner: false)

      page_revision =
        insert(:revision, resource_type_id: Oli.Resources.ResourceType.id_for_page())

      {:ok, [section: section, project: _project, author: _author]} =
        section_with_pages(%{revisions: [page_revision]})

      conn =
        conn
        |> assign(:current_user, user)
        |> LtiRedirect.redirect_from_lti_params(
          lti_params(section, "Learner", %{
            "torus_resource_type" => "page",
            "torus_resource_id" => page_revision.slug
          })
        )

      assert redirected_to(conn) == "/sections/#{section.slug}/page/#{page_revision.slug}"
    end

    test "an old LMS slug resolves to the revision pinned to the launched section", %{conn: conn} do
      user = insert(:user, independent_learner: false)
      old = insert(:revision, resource_type_id: Oli.Resources.ResourceType.id_for_page())

      current =
        insert(:revision,
          resource: old.resource,
          resource_type_id: old.resource_type_id,
          title: "Published replacement"
        )

      {:ok, [section: section, project: _project, author: _author]} =
        section_with_pages(%{revisions: [current]})

      unpublished =
        insert(:revision,
          resource: old.resource,
          resource_type_id: old.resource_type_id,
          title: "Unpublished replacement"
        )

      assert old.slug != current.slug
      assert unpublished.slug != current.slug

      for role <- ["Learner", "Instructor"] do
        response =
          conn
          |> assign(:current_user, user)
          |> LtiRedirect.redirect_from_lti_params(
            lti_params(section, role, %{
              "torus_resource_type" => "page",
              "torus_resource_id" => old.slug
            })
          )

        assert redirected_to(response) == "/sections/#{section.slug}/page/#{current.slug}"
      end
    end

    test "a page claim cannot target a container in the section", %{conn: conn} do
      user = insert(:user, independent_learner: false)
      page = insert(:revision, resource_type_id: Oli.Resources.ResourceType.id_for_page())

      {:ok, [section: section, project: _project, author: _author]} =
        section_with_pages(%{revisions: [page]})

      root = Oli.Publishing.DeliveryResolver.root_container(section.slug)

      response =
        conn
        |> assign(:current_user, user)
        |> LtiRedirect.redirect_from_lti_params(
          lti_params(section, "Learner", %{
            "torus_resource_type" => "page",
            "torus_resource_id" => root.slug
          })
        )

      assert redirected_to(response) == "/sections/#{section.slug}"
    end

    test "launches an instructor directly into a page instead of section management", %{
      conn: conn
    } do
      user = insert(:user, independent_learner: false)

      page_revision =
        insert(:revision, resource_type_id: Oli.Resources.ResourceType.id_for_page())

      {:ok, [section: section, project: _project, author: _author]} =
        section_with_pages(%{revisions: [page_revision]})

      conn =
        conn
        |> assign(:current_user, user)
        |> LtiRedirect.redirect_from_lti_params(
          lti_params(section, "Instructor", %{
            "torus_resource_type" => "page",
            "torus_resource_id" => page_revision.slug
          })
        )

      assert redirected_to(conn) == "/sections/#{section.slug}/page/#{page_revision.slug}"
    end

    test "falls back to the normal destination when direct resource parameters are incomplete or unsupported",
         %{conn: conn} do
      user = insert(:user, independent_learner: false)
      section = insert(:section)

      for custom <- [
            %{"torus_resource_type" => "page"},
            %{"torus_resource_id" => "some-page"},
            %{"torus_resource_type" => "activity", "torus_resource_id" => "some-page"}
          ] do
        conn =
          conn
          |> assign(:current_user, user)
          |> LtiRedirect.redirect_from_lti_params(lti_params(section, "Learner", custom))

        assert redirected_to(conn) == "/sections/#{section.slug}"
      end
    end

    for {role, suffix} <- [{"Learner", ""}, {"Instructor", "/manage"}] do
      @role role
      @suffix suffix
      test "a mistyped page slug falls back to the ordinary #{@role} launch", %{conn: conn} do
        user = insert(:user, independent_learner: false)
        section = insert(:section)

        role = if @role == "Instructor", do: :context_instructor, else: :context_learner

        Oli.Delivery.Sections.enroll(user.id, section.id, [
          Lti_1p3.Roles.ContextRoles.get_role(role)
        ])

        claims =
          lti_params(section, @role, %{
            "torus_resource_type" => "page",
            "torus_resource_id" => "mistyped-page-slug"
          })

        assert %{resource: nil} = LtiRedirect.resolve_target(claims, section)

        response =
          conn
          |> assign(:current_user, user)
          |> LtiRedirect.redirect_from_lti_params(claims)

        assert redirected_to(response) == "/sections/#{section.slug}#{@suffix}"

        assert LtiRedirect.launch_destination(claims, user: user) ==
                 LtiRedirect.launch_destination(lti_params(section, @role, %{}), user: user)
      end
    end

    test "falls back to the normal destination when the page is not in the launched section", %{
      conn: conn
    } do
      user = insert(:user, independent_learner: false)
      section = insert(:section)
      other_page = insert(:revision, resource_type_id: Oli.Resources.ResourceType.id_for_page())

      conn =
        conn
        |> assign(:current_user, user)
        |> LtiRedirect.redirect_from_lti_params(
          lti_params(section, "Learner", %{
            "torus_resource_type" => "page",
            "torus_resource_id" => other_page.slug
          })
        )

      assert redirected_to(conn) == "/sections/#{section.slug}"
    end
  end

  defp lti_params(section, role, custom) do
    %{
      "iss" => section.lti_1p3_deployment.registration.issuer,
      "aud" => [section.lti_1p3_deployment.registration.client_id],
      "https://purl.imsglobal.org/spec/lti/claim/context" => %{"id" => section.context_id},
      "https://purl.imsglobal.org/spec/lti/claim/deployment_id" =>
        section.lti_1p3_deployment.deployment_id,
      "https://purl.imsglobal.org/spec/lti/claim/roles" => [
        "http://purl.imsglobal.org/vocab/lis/v2/membership##{role}"
      ],
      "https://purl.imsglobal.org/spec/lti/claim/custom" => custom
    }
  end

  defp attach_handler(events) do
    handler_id = "lti-redirect-test-#{System.unique_integer([:positive])}"
    parent = self()

    :telemetry.attach_many(
      handler_id,
      events,
      fn event_name, measurements, metadata, _ ->
        send(parent, {:telemetry_event, event_name, measurements, metadata})
      end,
      %{}
    )

    handler_id
  end

  defp detach_handler(handler_id), do: :telemetry.detach(handler_id)
end
