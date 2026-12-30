defmodule OliWeb.LtiController do
  use OliWeb, :controller
  use OliWeb, :verified_routes

  alias Oli.Accounts
  alias Oli.Auditing.Context
  alias Oli.Delivery.PreviewContext
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Section
  alias Oli.Delivery.SecureAssessments
  alias Oli.Institutions
  alias Oli.Institutions.PendingRegistration
  alias Oli.Lti.AuthoringLaunch
  alias Oli.Lti.KeysetCache
  alias Oli.Lti.LaunchErrors
  alias Oli.Lti.LaunchIdentity
  alias Oli.Lti.LtiParams
  alias Oli.Lti.SecureLaunch
  alias Oli.Delivery.Attempts.Core
  alias Oli.Delivery.Attempts.Core.ResourceAttempt
  alias Oli.Lti.PlatformInstances
  alias Oli.Lti.SectionDeepLinkLaunch
  alias Oli.Lti.Tokens
  alias Oli.Predefined
  alias Oli.Slack
  alias OliWeb.Common.Utils
  alias OliWeb.LtiRedirect
  alias OliWeb.UserAuth
  alias Lti_1p3
  alias Lti_1p3.Roles.ContextRoles
  alias Lti_1p3.Roles.PlatformRoles
  alias Lti_1p3.Tool.Services.AGS
  alias Lti_1p3.Tool.Services.NRPS

  require Logger
  @telemetry_prefix [:oli, :lti]

  ## LTI 1.3
  def login(conn, params) do
    case Lti_1p3.Tool.OidcLogin.oidc_login_redirect_url(params) do
      {:ok, state_token, redirect_url} ->
        Logger.info(
          "Prepared LTI login " <>
            format_log_metadata(%{
              request_id: request_id(conn),
              state_id: state_identifier(state_token),
              transport_method: :session_storage
            })
        )

        conn
        |> put_session("state", state_token)
        |> redirect(external: redirect_url)

      {:error,
       %{
         reason: :invalid_registration,
         msg: _msg,
         issuer: issuer,
         client_id: client_id,
         lti_deployment_id: lti_deployment_id
       }} ->
        observe_registration_handoff(:invalid_registration, issuer, client_id, lti_deployment_id,
          request_id: request_id(conn),
          state_id: state_identifier(Map.get(params, "state"))
        )

        handle_invalid_registration(conn, issuer, client_id, lti_deployment_id)

      {:error, %{msg: msg}} ->
        render_launch_error(conn, :validation_failure,
          request_id: request_id(conn),
          reason: msg,
          state_id: state_identifier(Map.get(params, "state")),
          transport_method: :session_storage
        )

      {:error, reason} ->
        render_launch_error(conn, :unknown_failure,
          request_id: request_id(conn),
          reason: reason,
          state_id: state_identifier(Map.get(params, "state")),
          transport_method: :session_storage
        )
    end
  end

  def launch(conn, params) do
    with :ok <- validate_session_state(conn, params),
         {:ok, lti_params} <- validate_launch(params, conn) do
      case handle_valid_lti_1p3_launch(lti_params) do
        {:ok, %{user: user, token: token, destination: destination, mode: mode}} ->
          observe_secure_admission(:accepted, mode)

          conn
          |> UserAuth.install_session(user, token)
          |> put_resp_header("cache-control", "private, no-store")
          |> LtiRedirect.redirect_to_destination(destination)

        {:error, classification}
        when classification in [
               :secure_launch_required,
               :secure_target_invalid,
               :secure_delivery_unsupported,
               :secure_session_persistence_failed,
               :not_enrolled
             ] ->
          observe_secure_admission(:rejected, classification)

          render_launch_error(conn, secure_error_classification(classification),
            request_id: request_id(conn),
            transport_method: :session_storage
          )

        {:error, :independent_learner_not_allowed} ->
          render_launch_error(conn, :independent_learner_not_allowed,
            request_id: request_id(conn),
            state_id: state_identifier(Map.get(params, "state")),
            transport_method: :session_storage
          )

        {:error, :invalid_launch_identity} ->
          render_launch_error(conn, :invalid_launch_identity,
            request_id: request_id(conn),
            state_id: state_identifier(Map.get(params, "state")),
            transport_method: :session_storage
          )

        {:error, error} ->
          Logger.error("Failed to handle valid LTI 1.3 launch: #{inspect(error)}")

          render_launch_error(conn, :launch_handler_failure,
            request_id: request_id(conn),
            state_id: state_identifier(Map.get(params, "state")),
            transport_method: :session_storage
          )
      end
    else
      {:error, {:invalid_registration, issuer, client_id}} ->
        observe_registration_handoff(:invalid_registration, issuer, client_id, nil,
          request_id: request_id(conn),
          state_id: state_identifier(Map.get(params, "state"))
        )

        handle_invalid_registration(conn, issuer, client_id)

      {:error, {:invalid_deployment, registration_id, deployment_id}} ->
        registration = Institutions.get_registration!(registration_id)

        observe_registration_handoff(
          :invalid_deployment,
          registration.issuer,
          registration.client_id,
          deployment_id,
          request_id: request_id(conn),
          state_id: state_identifier(Map.get(params, "state"))
        )

        handle_invalid_deployment(conn, params, registration, deployment_id)

      {:error, classification} ->
        render_launch_error(conn, classification,
          request_id: request_id(conn),
          state_id: state_identifier(Map.get(params, "state")),
          transport_method: :session_storage
        )
    end
  end

  defp handle_valid_lti_1p3_launch(lti_params) do
    case LaunchIdentity.from_claims(lti_params) do
      {:ok, identity} -> handle_valid_lti_1p3_launch(lti_params, identity)
      :error -> {:error, :invalid_launch_identity}
    end
  end

  # Parsed before anything is read from the claims or written for this launch.
  defp handle_valid_lti_1p3_launch(lti_params, %LaunchIdentity{} = identity) do
    %LaunchIdentity{issuer: issuer, client_id: client_id, deployment_id: deployment_id} = identity

    Oli.Repo.transaction(fn ->
      with {:ok, institution, registration} <-
             get_institution_and_registration(issuer, client_id, deployment_id),
           {:ok, user} <- create_or_update_lti_user(lti_params, institution),
           :ok <- create_or_update_lti_params(user, lti_params),
           :ok <- update_user_platform_roles(user, lti_params),
           {:ok, section} <- get_and_update_lti_section_details(lti_params, registration),
           :ok <- enroll_user(user, section, lti_params) do
        target = LtiRedirect.resolve_target(lti_params, section)

        with {:ok, admission} <- SecureLaunch.admission(user, target, lti_params),
             {:ok, token} <- issue_launch_session(user, admission) do
          destination =
            LtiRedirect.launch_destination(lti_params,
              target: target,
              allow_new_section_creation: true,
              source: :current_launch,
              transport_method: :session_storage
            )

          %{
            user: user,
            token: token,
            destination: destination,
            mode:
              case admission do
                nil -> :ordinary
                _ -> :secure
              end
          }
        else
          {:error, reason} -> Oli.Repo.rollback(reason)
        end
      else
        {:error, error} ->
          Oli.Repo.rollback(error)
      end
    end)
  end

  # Runs inside the launch transaction, so a later launch failure also rolls back the session
  # and its login event.
  defp issue_launch_session(user, nil) do
    Ecto.Multi.new()
    |> Accounts.Audited.issue_session_multi(
      :session,
      Context.for_actor(user, source: :ui),
      {user, :lti, []}
    )
    |> Oli.Repo.transaction()
    |> case do
      {:ok, %{session: %{token: token}}} -> {:ok, token}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  defp issue_launch_session(user, admission), do: SecureAssessments.issue_session(user, admission)

  defp get_institution_and_registration(issuer, client_id, deployment_id) do
    case Institutions.get_institution_registration_deployment(issuer, client_id, deployment_id) do
      nil ->
        {:error, :invalid_registration}

      {institution, registration, _deployment} ->
        {:ok, institution, registration}
    end
  end

  defp lti_roles_claim(lti_params) do
    case lti_params["https://purl.imsglobal.org/spec/lti/claim/roles"] do
      nil -> {:error, :roles_claim_missing}
      roles -> {:ok, roles}
    end
  end

  defp get_and_update_lti_section_details(lti_params, registration) do
    case Sections.get_section_from_lti_params(lti_params) do
      nil ->
        {:ok, nil}

      section ->
        Sections.sync_lti_services(section, %{
          grade_passback_enabled: AGS.grade_passback_enabled?(lti_params),
          line_items_service_url: AGS.get_line_items_url(lti_params, registration),
          nrps_enabled: NRPS.nrps_enabled?(lti_params),
          nrps_context_memberships_url: NRPS.get_context_memberships_url(lti_params)
        })
    end
  end

  defp create_or_update_lti_user(lti_params, institution) do
    Accounts.insert_or_update_lms_user(
      %{
        sub: lti_params["sub"],
        name: lti_params["name"],
        given_name: lti_params["given_name"],
        family_name: lti_params["family_name"],
        middle_name: lti_params["middle_name"],
        nickname: lti_params["nickname"],
        preferred_username: lti_params["preferred_username"],
        profile: lti_params["profile"],
        picture: lti_params["picture"],
        website: lti_params["website"],
        email: lti_params["email"],
        email_verified: true,
        gender: lti_params["gender"],
        birthdate: lti_params["birthdate"],
        zoneinfo: lti_params["zoneinfo"],
        locale: lti_params["locale"],
        phone_number: lti_params["phone_number"],
        phone_number_verified: lti_params["phone_number_verified"],
        address: lti_params["address"],
        lti_institution_id: institution.id
      },
      institution.id
    )
  end

  defp update_user_platform_roles(user, lti_params) do
    with {:ok, lti_roles} <- lti_roles_claim(lti_params),
         platform_roles <- PlatformRoles.get_roles_by_uris(lti_roles) do
      context = Context.for_system(:provider_provisioning)

      # Composed into the launch transaction; a failure rolls the whole launch back.
      Ecto.Multi.new()
      |> Accounts.Audited.sync_platform_roles_multi(:roles, context, {user.id, platform_roles})
      |> Oli.Repo.transaction()
      |> case do
        {:ok, _changes} -> :ok
        {:error, _step, _reason, _changes} -> {:error, :failed_to_update_platform_roles}
      end
    end
  end

  defp create_or_update_lti_params(user, lti_params) do
    case LtiParams.create_or_update_lti_params(lti_params, user.id) do
      {:ok, _lti_params} -> :ok
      {:error, _changeset} -> {:error, :failed_to_create_or_update_lti_params}
    end
  end

  defp enroll_user(user, section, lti_params) do
    case section do
      nil ->
        # No section to enroll in, return :ok
        :ok

      section ->
        context_roles =
          ContextRoles.get_roles_by_uris(
            lti_params["https://purl.imsglobal.org/spec/lti/claim/roles"]
          )

        # Composed into the launch transaction. A suspended enrollment is left as it is, and a
        # launch that changes nothing records nothing.
        with :ok <- Sections.ensure_enrollment_allowed(user, section) do
          case Sections.Audited.provision_lti_enrollment(
                 Context.for_system(:provider_provisioning),
                 section,
                 user,
                 context_roles
               ) do
            {:ok, _enrollment_or_suspended} -> :ok
            {:error, _reason} -> {:error, :failed_to_enroll_user_in_section}
          end
        end
    end
  end

  def test(conn, params) do
    session_state = Plug.Conn.get_session(conn, "state")

    case Lti_1p3.Tool.LaunchValidation.validate(params, session_state) do
      {:ok, lti_params} ->
        render(conn, "lti_test.html", lti_params: lti_params)

      {:error, %{reason: _reason, msg: msg}} ->
        render(conn, "lti_error.html", reason: msg)
    end
  end

  @doc """
  Completes the tool's OIDC authorization using the stored launch context.
  Rechecks authoring/configuration access and signed request correlation before
  issuing the appropriate resource-launch or Deep Linking claims to the tool.
  """
  def authorize_redirect(conn, params) do
    case Lti_1p3.Platform.LoginHints.get_login_hint_by_value(params["login_hint"]) do
      nil ->
        render(conn, "lti_error.html",
          reason: "The current user must be the same user initiating the LTI request"
        )

      %Lti_1p3.Platform.LoginHint{context: context, session_user_id: session_user_id} ->
        # Login-hint context has a 255-character limit; new authoring hints store a project ID.
        context =
          case context do
            %{"project_id" => project_id} ->
              case Oli.Repo.get(Oli.Authoring.Course.Project, project_id) do
                %{slug: slug} -> Map.put(context, "project", slug)
                _ -> context
              end

            %{"section_id" => section_id} ->
              case Sections.get_section_by(id: section_id) do
                %{slug: slug} -> Map.put(context, "section", slug)
                nil -> context
              end

            _ ->
              context
          end

        with {:ok, configuration} <-
               authorize_configuration(
                 conn,
                 context,
                 session_user_id,
                 params
               ) do
          client_id = params["client_id"]

          {:ok, platform_instance} =
            PlatformInstances.get_platform_instance_by_client_id(client_id)

          {user, target_link_uri, activity_resource_id, roles, additional_claims, message_type} =
            case context do
              %{"project" => project_slug, "resource_id" => activity_resource_id} ->
                build_authorization_for(
                  :authoring,
                  conn,
                  platform_instance,
                  project_slug,
                  activity_resource_id,
                  session_user_id,
                  {context, configuration}
                )

              %{
                "section" => section_slug,
                "resource_id" => activity_resource_id,
                "configure_deep_linking" => "true"
              } ->
                build_authorization_for(
                  :configure_deep_linking,
                  conn,
                  platform_instance,
                  section_slug,
                  activity_resource_id,
                  session_user_id,
                  {context, configuration}
                )

              %{"section" => _, "resource_id" => activity_resource_id} ->
                build_authorization_for(
                  :delivery,
                  conn,
                  platform_instance,
                  configuration,
                  activity_resource_id,
                  session_user_id,
                  context
                )

              _ ->
                Logger.error(
                  "Unsupported context value in login hint: #{Kernel.inspect(context)}"
                )

                throw("Unsupported context value in login hint")
            end

          issuer = Oli.Utils.get_base_url()

          deployment =
            case configuration do
              {_author, _revision, deployment, _request_token} ->
                deployment

              {_section, deployment} ->
                deployment

              # A delivery launch: a `%Section{}`, or the `%PreviewContext{}` of a project preview.
              _delivery ->
                Oli.Lti.PlatformExternalTools.get_lti_external_tool_activity_deployment_by(
                  platform_instance_id: platform_instance.id
                )
            end

          # Use the message type determined by the context
          message_type_claim =
            case message_type do
              :deep_linking_request ->
                Lti_1p3.Claims.MessageType.message_type(:lti_deep_linking_request)

              _ ->
                Lti_1p3.Claims.MessageType.message_type(:lti_resource_link_request)
            end

          claims = [
            # Required claims
            message_type_claim,
            Lti_1p3.Claims.Version.version("1.3.0"),
            Lti_1p3.Claims.DeploymentId.deployment_id(deployment.deployment_id),
            Lti_1p3.Claims.TargetLinkUri.target_link_uri(target_link_uri),
            Lti_1p3.Claims.Roles.roles(roles),
            # Optional claims
            Lti_1p3.Claims.PlatformInstance.platform_instance(
              PlatformInstances.platform_instance_guid(platform_instance),
              contact_email: Oli.VendorProperties.support_email(),
              description: Oli.VendorProperties.product_description(),
              name: Oli.VendorProperties.product_full_name(),
              url: Oli.Utils.get_base_url(),
              product_family_code: "oli-torus",
              version: Application.fetch_env!(:oli, :build).version
            )
            | additional_claims
          ]

          # Add resource link claim only for resource link requests
          claims =
            case message_type do
              :deep_linking_request -> claims
              _ -> [Lti_1p3.Claims.ResourceLink.resource_link(activity_resource_id) | claims]
            end

          case Lti_1p3.Platform.AuthorizationRedirect.authorize_redirect(
                 params,
                 user,
                 issuer,
                 claims
               ) do
            {:ok, redirect_uri, state, id_token} ->
              conn
              |> put_view(OliWeb.LtiHTML)
              |> put_root_layout({OliWeb.LayoutView, :lti_redirect})
              |> render("post_redirect.html",
                redirect_uri: redirect_uri,
                state: state,
                id_token: id_token
              )

            {:error, %{reason: _reason, msg: msg}} ->
              render(conn, "lti_error.html", reason: msg)
          end
        else
          _ -> conn |> put_status(:forbidden) |> text("Tool configuration is unavailable")
        end
    end
  end

  # Rechecks the initiating account and deployment for configuration and authoring,
  # and resolves the current section for delivery.
  defp authorize_configuration(
         conn,
         %{"configure_deep_linking" => "true"} = context,
         user_id,
         params
       ) do
    client_id = params["client_id"]

    actor =
      SectionDeepLinkLaunch.actor(conn.assigns[:current_user], conn.assigns[:current_author])

    with %{id: ^user_id} <- actor,
         true <- SectionDeepLinkLaunch.actor_type(actor) == context["actor_type"],
         true <- is_binary(context["request_id"]),
         {:ok, section, _, deployment} <-
           SectionDeepLinkLaunch.resolve(actor, context["section"], context["resource_id"]),
         true <- deployment.platform_instance.client_id == client_id do
      {:ok, {section, deployment}}
    else
      _ -> {:error, :configuration_unavailable}
    end
  end

  defp authorize_configuration(
         conn,
         %{"project" => project, "resource_id" => activity} = context,
         author_id,
         params
       ) do
    with %{id: ^author_id} = author <- conn.assigns[:current_author],
         true <- Map.get(context, "role", "developer") in ["developer", "instructor"],
         true <- Map.get(context, "launch_type", "regular") in ["regular", "deep_link"],
         {:ok, revision, deployment} <- AuthoringLaunch.resolve(author, project, activity),
         true <- deployment.platform_instance.client_id == params["client_id"],
         {:ok, token} <-
           authorize_authoring_request(author, project, activity, context, deployment, params) do
      {:ok, {author, revision, deployment, token}}
    else
      _ -> {:error, :configuration_unavailable}
    end
  end

  defp authorize_configuration(conn, %{"section" => slug}, user_id, _params) do
    case Sections.get_section_by_slug(slug) do
      # A project preview only launches as the logged-in author's current preview user, never as
      # the learner logged in to the browser. Retired previews fail the same check.
      %Section{type: :preview} = section ->
        case PreviewContext.validate(conn.assigns[:current_author], user_id, section) do
          {:ok, context} -> {:ok, context}
          {:error, _reason} -> {:error, :configuration_unavailable}
        end

      %Section{} = section ->
        {:ok, section}

      nil ->
        {:error, :configuration_unavailable}
    end
  end

  defp authorize_configuration(_conn, _context, _user_id, _params),
    do: {:error, :configuration_unavailable}

  # Regular authoring needs no configuration request token. Deep Linking must
  # recover and validate the request captured after the editor's pending saves.
  defp authorize_authoring_request(author, project, activity, context, deployment, params) do
    case Map.get(context, "launch_type", "regular") do
      "regular" ->
        {:ok, nil}

      "deep_link" ->
        validate_authoring_request_hint(author, project, activity, context, deployment, params)
    end
  end

  # Verifies the echoed signed message hint belongs to this login/deployment/route,
  # then checks its original authoring request against the current editor state.
  defp validate_authoring_request_hint(author, project, activity, context, deployment, params) do
    with hint when is_binary(hint) <- params["lti_message_hint"],
         {:ok, wrapper} <-
           Phoenix.Token.verify(OliWeb.Endpoint, "lti_message_hint", hint, max_age: 1800),
         true <-
           wrapper["login_hint"] == params["login_hint"] and
             wrapper["endpoint"] == "project_deep_linking_launch_details" and
             wrapper["deployment_id"] == deployment.deployment_id and
             to_string(wrapper["resource_id"]) == to_string(activity),
         {:ok, request} <-
           AuthoringLaunch.validate_request(
             author,
             project,
             activity,
             wrapper["authoring_request"]
           ),
         true <- request["request_id"] == context["request_id"] do
      {:ok, wrapper["authoring_request"]}
    else
      _ -> {:error, :configuration_unavailable}
    end
  end

  # Builds authoring identity and claims using the chosen role and launch type.
  # Regular reuses the selection (the external tool's chosen resource configuration);
  # Deep Linking targets the selector and offers current custom values as optional hints.
  defp build_authorization_for(
         :authoring,
         _conn,
         platform_instance,
         project_slug,
         activity_resource_id,
         _author_id,
         {launch_context, {author, revision, deployment, request_token}}
       ) do
    project = Oli.Authoring.Course.get_project_by_slug(project_slug)

    role =
      case Map.get(launch_context, "role", "developer") do
        "instructor" -> :context_instructor
        "developer" -> :context_content_developer
      end

    roles =
      [Lti_1p3.Roles.ContextRoles.get_role(role)] ++
        if Oli.Accounts.is_admin?(author),
          do: [
            Lti_1p3.Roles.PlatformRoles.get_role(:system_administrator),
            Lti_1p3.Roles.PlatformRoles.get_role(:institution_administrator)
          ],
          else: []

    # Build additional claims
    additional_claims = [
      Lti_1p3.Claims.Context.context(project.slug,
        title: project.title,
        type: ["http://purl.imsglobal.org/vocab/lis/v2/course#CourseOffering"]
      )
    ]

    {target, additional_claims, message_type} =
      case Map.get(launch_context, "launch_type", "regular") do
        "deep_link" ->
          true = deployment.deep_linking_enabled

          selection = Map.get(revision.content, "deepLink") || %{}

          settings =
            Lti_1p3.Claims.DeepLinkingSettings.deep_linking_settings(
              Oli.Utils.get_base_url() <> "/lti/authoring_deep_link",
              ["ltiResourceLink"],
              ["iframe"],
              accept_multiple: false,
              auto_create: true,
              data: request_token
            )

          {platform_instance.target_link_uri,
           [settings | additional_claims] ++ deep_link_custom_claims(selection["custom"]),
           :deep_linking_request}

        "regular" ->
          selection = Map.get(revision.content, "deepLink") || %{}

          {selection["url"] || platform_instance.target_link_uri,
           additional_claims ++ maybe_add_custom_claims(selection["custom"]),
           :resource_link_request}
      end

    {%Accounts.User{
       id: author.id,
       sub: "author-#{author.id}",
       email: author.email,
       email_verified: true,
       name: author.name,
       given_name: author.given_name,
       family_name: author.family_name,
       picture: author.picture
     }, target, activity_resource_id, roles, additional_claims, message_type}
  end

  # Builds a learner/instructor resource launch from enrollment roles and this
  # section's selection (the external tool's chosen resource configuration),
  # including grading endpoints when a corresponding activity attempt exists.
  defp build_authorization_for(
         :delivery,
         conn,
         platform_instance,
         configuration,
         activity_resource_id,
         user_id,
         _launch_context
       ) do
    author = conn.assigns[:current_author]
    {section, user} = delivery_launch_identity(conn, user_id, configuration)

    context_roles = Lti_1p3.Roles.Lti_1p3_User.get_context_roles(user, section.slug)
    platform_roles = Lti_1p3.Roles.Lti_1p3_User.get_platform_roles(user)

    roles =
      context_roles ++
        platform_roles ++
        if section.type != :preview and Oli.Accounts.is_admin?(author),
          do: [
            PlatformRoles.get_role(:system_administrator),
            PlatformRoles.get_role(:institution_administrator)
          ],
          else: []

    # If there is a section resource deep link for the activity,
    # use that as the target link URI. Otherwise, use the platform instance's target link URI.
    {target_link_uri, additional_claims} =
      case Oli.Lti.PlatformExternalTools.get_section_resource_deep_link_by(
             section_id: section.id,
             resource_id: activity_resource_id
           ) do
        nil ->
          {platform_instance.target_link_uri, []}

        %Oli.Lti.PlatformExternalTools.LtiSectionResourceDeepLink{url: nil, custom: custom} ->
          {platform_instance.target_link_uri, maybe_add_custom_claims(custom)}

        %Oli.Lti.PlatformExternalTools.LtiSectionResourceDeepLink{url: url, custom: custom} ->
          {url, maybe_add_custom_claims(custom)}
      end

    # Build additional claims
    additional_claims = [
      Lti_1p3.Claims.Context.context(section.slug,
        title: section.title,
        type: ["http://purl.imsglobal.org/vocab/lis/v2/course#CourseSection"]
      )
      | additional_claims
    ]

    # If the user has an activity attempt for the given activity_resource_id,
    # add the AGS endpoint to the additional claims
    additional_claims =
      case Core.get_latest_user_resource_attempt_for_activity(
             section.slug,
             user.id,
             # activity_resource_id is expected to be an database id integer
             String.to_integer(activity_resource_id)
           ) do
        %ResourceAttempt{attempt_guid: page_attempt_guid} ->
          [
            Lti_1p3.Claims.AgsEndpoint.endpoint(
              [
                "https://purl.imsglobal.org/spec/lti-ags/scope/lineitem",
                "https://purl.imsglobal.org/spec/lti-ags/scope/result.readonly",
                "https://purl.imsglobal.org/spec/lti-ags/scope/score"
              ],
              lineitem:
                Oli.Utils.get_base_url() <>
                  "/lti/lineitems/#{page_attempt_guid}/#{activity_resource_id}"
            )
            | additional_claims
          ]

        _ ->
          additional_claims
      end

    {user, target_link_uri, activity_resource_id, roles, additional_claims,
     :resource_link_request}
  end

  # Builds the section selector request for the authorized actor, binding the
  # callback to its pending request. The current selection (the external tool's
  # chosen resource configuration) supplies optional custom hints, without project fallback.
  defp build_authorization_for(
         :configure_deep_linking,
         conn,
         platform_instance,
         section_slug,
         activity_resource_id,
         _user_id,
         {launch_context, {section, deployment}}
       ) do
    actor =
      SectionDeepLinkLaunch.actor(conn.assigns[:current_user], conn.assigns[:current_author])

    {user, roles} = configuration_identity(actor, section.slug)

    selection =
      Oli.Lti.PlatformExternalTools.get_section_resource_deep_link_by(
        section_id: section.id,
        resource_id: activity_resource_id
      )

    custom_claims =
      case selection do
        %{custom: custom} -> deep_link_custom_claims(custom)
        nil -> []
      end

    # Build additional claims for deep linking
    additional_claims = [
      Lti_1p3.Claims.Context.context(section.slug,
        title: section.title,
        type: ["http://purl.imsglobal.org/vocab/lis/v2/course#CourseSection"]
      ),
      Lti_1p3.Claims.DeepLinkingSettings.deep_linking_settings(
        Oli.Utils.get_base_url() <> "/lti/deep_link/#{section_slug}/#{activity_resource_id}",
        ["ltiResourceLink"],
        ["iframe", "window"],
        accept_multiple: false,
        auto_create: true,
        data:
          SectionDeepLinkLaunch.sign_request(
            actor,
            section,
            activity_resource_id,
            deployment,
            launch_context["request_id"]
          )
      )
    ]

    {user, platform_instance.target_link_uri, nil, roles, additional_claims ++ custom_claims,
     :deep_linking_request}
  end

  # A project preview launches only as the preview user that `authorize_configuration/4` already
  # validated. It is not validated again, so no later change can switch it to another user.
  defp delivery_launch_identity(
         _conn,
         _user_id,
         %PreviewContext{section: section, preview_user: preview_user}
       ),
       do: {section, Oli.Repo.preload(preview_user, :platform_roles)}

  # The login hint names the user who started the launch. In a Student Preview tab that is the
  # logged-in author's preview user, which the browser session never holds (a real learner may be
  # logged in to the same browser), so the hint's user launches when the author may still preview
  # the section as that user. Any other launch uses the session's user, as before.
  defp delivery_launch_identity(conn, user_id, %Section{} = section) do
    user =
      case PreviewContext.validate(conn.assigns[:current_author], user_id, section) do
        {:ok, %PreviewContext{preview_user: preview_user}} ->
          Oli.Repo.preload(preview_user, :platform_roles)

        {:error, _reason} ->
          conn.assigns[:current_user] || Accounts.get_user!(user_id, preload: [:platform_roles])
      end

    {section, user}
  end

  # Produces the tool-facing identity and roles for either account namespace.
  # Delivery users retain enrollment roles; admin authors use an author-prefixed
  # subject and instructor/admin roles rather than impersonating a delivery user.
  defp configuration_identity(%Accounts.User{} = actor, section_slug) do
    user = Accounts.get_user!(actor.id, preload: [:platform_roles])

    roles =
      Lti_1p3.Roles.Lti_1p3_User.get_context_roles(user, section_slug) ++
        Lti_1p3.Roles.Lti_1p3_User.get_platform_roles(user)

    {user, roles}
  end

  defp configuration_identity(%Accounts.Author{} = actor, _section_slug) do
    user = %Accounts.User{
      id: actor.id,
      sub: "author-#{actor.id}",
      email: actor.email,
      name: actor.name,
      given_name: actor.given_name,
      family_name: actor.family_name,
      email_verified: true
    }

    {user,
     [
       ContextRoles.get_role(:context_instructor),
       PlatformRoles.get_role(:system_administrator),
       PlatformRoles.get_role(:institution_administrator)
     ]}
  end

  # LTI requires string custom values. Preserve compliant values verbatim; legacy values
  # remain stored unchanged and are omitted only from this optional configuration hint.
  defp deep_link_custom_claims(custom) when is_map(custom) do
    values =
      custom
      |> Enum.filter(fn {key, value} -> is_binary(key) and is_binary(value) end)
      |> Map.new()

    case map_size(values) do
      0 -> []
      _ -> maybe_add_custom_claims(values)
    end
  end

  defp deep_link_custom_claims(_), do: []

  # Wraps saved custom configuration in the standard claim without coercing values;
  # a missing configuration contributes no claim.
  defp maybe_add_custom_claims(nil), do: []

  defp maybe_add_custom_claims(custom),
    do: [
      Lti_1p3.Claims.Custom.custom(custom)
    ]

  defp extract_state_token(%{"state" => state_token})
       when is_binary(state_token) and state_token != "",
       do: {:ok, state_token}

  defp extract_state_token(_params), do: {:error, :missing_state}

  defp validate_session_state(conn, params) do
    with {:ok, state_token} <- extract_state_token(params) do
      validate_legacy_session_state(conn, state_token)
    end
  end

  defp validate_legacy_session_state(conn, state_token) do
    case get_session(conn, "state") do
      nil -> {:error, :storage_blocked}
      ^state_token -> :ok
      _other -> {:error, :mismatched_state}
    end
  end

  defp validate_launch(params, conn) do
    session_state = get_session(conn, "state")

    case Lti_1p3.Tool.LaunchValidation.validate(params, session_state) do
      {:ok, lti_params} ->
        {:ok, lti_params}

      {:error, %{reason: :invalid_registration, issuer: issuer, client_id: client_id}} ->
        {:error, {:invalid_registration, issuer, client_id}}

      {:error,
       %{
         reason: :invalid_deployment,
         registration_id: registration_id,
         deployment_id: deployment_id
       }} ->
        {:error, {:invalid_deployment, registration_id, deployment_id}}

      {:error, reason} ->
        log_launch_validation_failure(reason, params)
        {:error, :validation_failure}
    end
  end

  defp observe_secure_admission(outcome, classification) do
    :telemetry.execute([:oli, :secure_assessment, :admission], %{count: 1}, %{
      outcome: outcome,
      classification: classification
    })
  end

  defp secure_error_classification(:not_enrolled), do: :secure_target_invalid

  defp secure_error_classification(:secure_session_persistence_failed),
    do: :launch_handler_failure

  defp secure_error_classification(classification), do: classification

  defp render_launch_error(conn, classification, opts) do
    details = LaunchErrors.details(classification)
    log_launch_error_render(classification, opts)

    conn
    |> put_status(Keyword.get(opts, :status, :bad_request))
    |> render("lti_error.html",
      guidance: details.guidance,
      message: details.message || inspect(Keyword.get(opts, :reason)),
      reason: Keyword.get(opts, :reason),
      request_id: Keyword.get(opts, :request_id),
      title: details.title
    )
  end

  defp log_launch_error_render(classification, opts) do
    metadata =
      %{
        classification: classification,
        request_id: Keyword.get(opts, :request_id),
        state_id: Keyword.get(opts, :state_id),
        transport_method: Keyword.get(opts, :transport_method)
      }
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
      |> Enum.map_join(" ", fn {key, value} -> "#{key}=#{inspect(value)}" end)

    Logger.warning("LTI launch rendered error #{metadata}")

    :telemetry.execute(@telemetry_prefix ++ [:launch_error], %{count: 1}, %{
      classification: classification,
      transport_method: Keyword.get(opts, :transport_method)
    })
  end

  defp request_id(conn) do
    conn.assigns[:request_id] ||
      List.first(Plug.Conn.get_req_header(conn, "x-request-id")) ||
      UUID.uuid4()
  end

  defp log_launch_validation_failure(reason, params) do
    claims = peek_launch_claims(params)
    kid = peek_launch_kid(params)

    metadata =
      %{
        reason: inspect(reason),
        kid: kid,
        issuer: claims["iss"],
        client_id: LtiParams.peek_client_id(claims),
        deployment_id: claims["https://purl.imsglobal.org/spec/lti/claim/deployment_id"],
        state_id: state_identifier(Map.get(params, "state")),
        transport_method: :session_storage
      }
      |> Map.merge(
        registration_keyset_metadata(claims["iss"], LtiParams.peek_client_id(claims)) || %{}
      )

    Logger.warning("LTI launch validation failed #{format_log_metadata(metadata)}")
  end

  defp registration_keyset_metadata(nil, _client_id), do: nil
  defp registration_keyset_metadata(_issuer, nil), do: nil

  defp registration_keyset_metadata(issuer, client_id) do
    case Institutions.get_registration_by_issuer_client_id(issuer, client_id) do
      nil ->
        nil

      registration ->
        case KeysetCache.get_keyset(registration.key_set_url) do
          {:ok, %{keys: keys, expires_at: expires_at}} ->
            %{
              key_set_url: registration.key_set_url,
              cached_kids: Enum.map(keys, &Map.get(&1, "kid")),
              keyset_expires_at: expires_at
            }

          {:error, :not_found} ->
            %{key_set_url: registration.key_set_url, cached_kids: [], keyset_cache: :miss}
        end
    end
  end

  defp peek_launch_claims(%{"id_token" => id_token}) when is_binary(id_token) do
    case Lti_1p3.Utils.peek_claims(id_token) do
      {:ok, claims} -> claims
      _ -> %{}
    end
  end

  defp peek_launch_claims(_params), do: %{}

  defp peek_launch_kid(%{"id_token" => id_token}) when is_binary(id_token) do
    case Joken.peek_header(id_token) do
      {:ok, %{"kid" => kid}} -> kid
      _ -> nil
    end
  end

  defp peek_launch_kid(_params), do: nil

  defp observe_registration_handoff(classification, issuer, client_id, deployment_id, opts) do
    metadata = %{
      classification: classification,
      client_id: client_id,
      deployment_id: deployment_id,
      handoff_type: :registration_request,
      issuer: issuer,
      request_id: Keyword.get(opts, :request_id),
      state_id: Keyword.get(opts, :state_id),
      transport_method: :session_storage
    }

    Logger.info("LTI registration handoff prepared #{format_log_metadata(metadata)}")
    :telemetry.execute(@telemetry_prefix ++ [:registration_handoff], %{count: 1}, metadata)
  end

  defp format_log_metadata(metadata) do
    metadata
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Enum.map_join(" ", fn {key, value} -> "#{key}=#{inspect(value)}" end)
  end

  defp state_identifier(state_token) when is_binary(state_token) and state_token != "" do
    state_token
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 12)
  end

  defp state_identifier(_), do: nil

  @doc """
  Handles the Deep Linking response from the LTI tool.
  This endpoint receives the JWT containing the content items selected by the user.
  Persists the selection (the resource configuration chosen in the external tool)
  only after signature, initiating-request and current-permission checks succeed,
  then reports the request identity back to the configuration dialog.
  """
  def deep_link(
        conn,
        %{"JWT" => jwt, "section_slug" => section_slug, "resource_id" => resource_id} = _params
      ) do
    with {:ok, claims} <- validate_deep_linking_jwt(jwt),
         {:ok, content_item} <- require_single_content_item(claims),
         :ok <- require_lti_resource_link_type(content_item),
         {:ok, section} <- get_section_by_slug(section_slug),
         {:ok, request_id} <-
           SectionDeepLinkLaunch.persist_return(claims, content_item, section, resource_id) do
      # Render success page with postMessage communication
      conn
      |> put_view(OliWeb.LtiHTML)
      |> put_layout(false)
      |> put_format("html")
      |> render(:deep_link_success, content_item: content_item, request_id: request_id)
    else
      {:error, _reason, error_description} ->
        conn
        |> put_view(OliWeb.LtiHTML)
        |> put_layout(false)
        |> put_format("html")
        |> put_status(:bad_request)
        |> render(:deep_link_error, error_description: error_description)

      {:error, reason} ->
        error_description = section_return_error(reason)

        conn
        |> put_view(OliWeb.LtiHTML)
        |> put_layout(false)
        |> put_format("html")
        |> put_status(:bad_request)
        |> render(:deep_link_error, error_description: error_description)
    end
  end

  # Converts expected validation, replay and persistence failures into bounded
  # dialog feedback without including the tool's JWT or configuration payload.
  defp section_return_error(:invalid_section_return),
    do: "The tool selection could not be validated. Close this window and try again."

  defp section_return_error(:request_already_used),
    do: "This selection request is no longer active. Close this window and try again."

  defp section_return_error(:failed_to_create_deep_link),
    do: "The tool selection could not be saved. Close this window and try again."

  defp section_return_error(reason), do: to_string(reason)

  defp get_section_by_slug(section_slug) do
    case Sections.get_section_by_slug(section_slug) do
      %Sections.Section{} = section ->
        {:ok, section}

      nil ->
        {:error, :section_not_found}
    end
  end

  @doc """
  Validates a project Deep Linking response and hands its selection (the resource
  configuration chosen in the external tool) back to the editor as a signed result.
  This callback does not write activity content; the editor must save the result.
  """
  def authoring_deep_link(conn, %{"JWT" => jwt}) do
    result =
      with {:ok, claims} <- validate_deep_linking_jwt(jwt),
           {:ok, request} <- AuthoringLaunch.validate_return(claims),
           [%{"type" => "ltiResourceLink"} = item] <-
             claims["https://purl.imsglobal.org/spec/lti-dl/claim/content_items"],
           {:ok, selection} <- AuthoringLaunch.selection(item) do
        token =
          AuthoringLaunch.result_token(request, selection)

        %{token: token, request_id: request["request_id"]}
      else
        _ ->
          %{error: "The tool selection could not be validated. Close this window and try again."}
      end

    conn
    |> put_view(OliWeb.LtiHTML)
    |> put_layout(false)
    |> put_format("html")
    |> render(:authoring_deep_link, result: result)
  end

  # Resolves the tool's signing key from its issuer/key ID, verifies the signature,
  # audience and message type, and normalizes malformed responses without logging
  # raw tokens. Flow-specific correlation and expiry checks follow in the domain layer.
  defp validate_deep_linking_jwt(jwt) do
    with {:ok, %JOSE.JWT{fields: %{"iss" => client_id, "aud" => audience}}} <-
           Tokens.peek_jwt(jwt),
         %JOSE.JWS{fields: %{"kid" => kid}} <- JOSE.JWT.peek_protected(jwt),
         {:ok, platform_instance} <-
           PlatformInstances.get_platform_instance_by_client_id(client_id),
         {:ok, jwk} <- Tokens.get_jwk_for_assertion(platform_instance.keyset_url, kid),
         {true, jwt, _jws} <- JOSE.JWT.verify(jwk, jwt),
         jwt_claims <- jwt.fields,
         :ok <- validate_audience(audience),
         :ok <- validate_message_type(jwt_claims) do
      {:ok, jwt_claims}
    else
      _ ->
        Logger.warning("Failed to validate tool Deep Linking JWT")
        {:error, :invalid_deep_linking_jwt}
    end
  rescue
    _error in [ArgumentError, BadMapError, Jason.DecodeError] ->
      Logger.warning("Failed to decode tool Deep Linking JWT or keyset")
      {:error, :invalid_deep_linking_jwt}
  end

  # Accepts the configured Torus issuer as a scalar audience or within an all-string
  # audience list, regardless of its position in that list.
  defp validate_audience(audience) when is_list(audience) do
    case Enum.all?(audience, &is_binary/1) and Oli.Utils.get_base_url() in audience do
      true -> :ok
      false -> {:error, :invalid_audience}
    end
  end

  defp validate_audience(audience) do
    expected_audience = Oli.Utils.get_base_url()

    if audience == expected_audience do
      :ok
    else
      {:error, :invalid_audience}
    end
  end

  defp validate_message_type(%{
         "https://purl.imsglobal.org/spec/lti/claim/message_type" => "LtiDeepLinkingResponse"
       }) do
    :ok
  end

  defp validate_message_type(_) do
    {:error, :invalid_message_type}
  end

  # Requires exactly one selection (the resource configuration returned by the
  # external tool); missing, non-list or multiple content items cannot be persisted.
  defp require_single_content_item(%{
         "https://purl.imsglobal.org/spec/lti-dl/claim/content_items" => content_items
       }) do
    case content_items do
      [item] ->
        {:ok, item}

      items when is_list(items) ->
        {:error, :invalid_content_item, "Expected exactly one content item, got #{length(items)}"}

      _ ->
        {:error, :invalid_content_item, "Expected exactly one content item"}
    end
  end

  defp require_single_content_item(_),
    do: {:error, :invalid_content_item, "Expected exactly one content item"}

  defp require_lti_resource_link_type(%{"type" => "ltiResourceLink"}), do: :ok

  defp require_lti_resource_link_type(_),
    do: {:error, :invalid_content_item_type, "Expected content item type to be 'ltiResourceLink'"}

  @doc """
  Displays the registration form for institutions using explicit request parameters.
  """
  def show_registration_form(conn, params) do
    issuer = params["issuer"]
    client_id = params["client_id"]
    deployment_id = params["deployment_id"]

    show_registration_page(conn, issuer, client_id, deployment_id)
  end

  def request_registration(
        conn,
        %{"pending_registration" => pending_registration_attrs} = _params
      ) do
    with :ok <- verify_registration_recaptcha(conn),
         {:ok, pending_registration} <-
           Institutions.create_pending_registration(pending_registration_attrs) do
      # send a Slack notification regarding the new registration request
      Slack.send(%{
        "username" => "Torus Bot",
        "icon_emoji" => ":robot_face:",
        "blocks" => [
          %{
            "type" => "section",
            "text" => %{
              "type" => "mrkdwn",
              "text" =>
                "New registration request from *#{pending_registration.name}*. <#{conn.scheme}://#{conn.host}/admin/institutions|Click here to view all pending requests>"
            }
          },
          %{
            "type" => "section",
            "fields" => [
              %{
                "type" => "mrkdwn",
                "text" => "*Name:*\n#{pending_registration.name}"
              },
              %{
                "type" => "mrkdwn",
                "text" => "*Institution Url:*\n#{pending_registration.institution_url}"
              },
              %{
                "type" => "mrkdwn",
                "text" => "*Contact Email:*\n#{pending_registration.institution_email}"
              },
              %{
                "type" => "mrkdwn",
                "text" => "*Location:*\n#{pending_registration.country_code}"
              },
              %{
                "type" => "mrkdwn",
                "text" =>
                  "*Date:*\n#{Utils.render_precise_date(pending_registration, :inserted_at, conn.assigns.ctx)}"
              }
            ]
          },
          %{
            "type" => "actions",
            "elements" => [
              %{
                "type" => "button",
                "text" => %{
                  "type" => "plain_text",
                  "text" => "Review Request"
                },
                "url" => "#{conn.scheme}://#{conn.host}/admin/institutions"
              }
            ]
          }
        ]
      })

      conn
      |> render("registration_pending.html", pending_registration: pending_registration)
    else
      {:error, :invalid_recaptcha} ->
        conn
        |> render_registration_form(
          PendingRegistration.changeset(%PendingRegistration{}, pending_registration_attrs),
          pending_registration_attrs,
          recaptcha_error: "reCAPTCHA failed, please try again"
        )

      {:error, changeset} ->
        conn
        |> render_registration_form(changeset, pending_registration_attrs)
    end
  end

  defp handle_invalid_registration(conn, issuer, client_id, deployment_id \\ nil) do
    redirect(conn,
      to:
        Routes.lti_path(conn, :show_registration_form, %{
          issuer: issuer,
          client_id: client_id,
          deployment_id: deployment_id
        })
    )
  end

  defp handle_invalid_deployment(conn, _params, registration, deployment_id) do
    redirect(conn,
      to:
        Routes.lti_path(conn, :show_registration_form, %{
          issuer: registration.issuer,
          client_id: registration.client_id,
          deployment_id: deployment_id
        })
    )
  end

  defp show_registration_page(conn, issuer, client_id, deployment_id) do
    # Only try to fetch pending registration if we have valid params.
    # Ecto queries don't allow comparison with nil, so we check first.
    pending_registration =
      if issuer != nil and client_id != nil do
        Oli.Institutions.get_pending_registration(issuer, client_id, deployment_id)
      else
        nil
      end

    case pending_registration do
      nil ->
        conn
        |> render_registration_form(
          Institutions.change_pending_registration(%PendingRegistration{}),
          %{
            "issuer" => issuer,
            "client_id" => client_id,
            "deployment_id" => deployment_id
          }
        )

      pending_registration ->
        conn
        |> render("registration_pending.html", pending_registration: pending_registration)
    end
  end

  defp verify_registration_recaptcha(conn) do
    g_recaptcha_response = conn.params["g-recaptcha-response"] || ""

    if Oli.Utils.LoadTesting.enabled?() or
         Oli.Recaptcha.verify(g_recaptcha_response) == {:success, true} do
      :ok
    else
      {:error, :invalid_recaptcha}
    end
  end

  defp render_registration_form(conn, changeset, attrs, opts \\ []) do
    render(conn, "register.html",
      conn: conn,
      changeset: changeset,
      submit_action: Routes.lti_path(conn, :request_registration),
      country_codes: Predefined.country_codes(),
      world_universities_and_domains: Predefined.world_universities_and_domains(),
      lti_config_defaults: Predefined.lti_config_defaults(),
      issuer: attrs["issuer"],
      client_id: attrs["client_id"],
      deployment_id: attrs["deployment_id"],
      recaptcha_error: Keyword.get(opts, :recaptcha_error)
    )
  end
end
