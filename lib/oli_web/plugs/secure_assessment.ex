defmodule OliWeb.Plugs.SecureAssessment do
  @moduledoc """
  Scoped credentials are checked before route work. Ordinary section requests are
  checked after the section is loaded, using its resource depot as a fast guard.
  """
  import Plug.Conn

  alias Oli.Delivery.SecureAssessments, as: Policy
  alias Oli.Delivery.Sections.{Section, SectionResourceDepot}
  alias Oli.Repo

  @doc "Returns the attempt operation and identifiers shared by Delivery authorization and secure sessions."
  def attempt_request(controller, action, params) do
    case classify(controller, action, params) do
      {:attempts, kind, ids, operation} ->
        {kind, ids, operation}

      {:attempt_models, _} when is_map_key(params, "resource_attempt_guid") ->
        {:resource, [params["resource_attempt_guid"]], :dependency_read}

      _ ->
        nil
    end
  end

  @doc false
  def init(opts), do: opts

  @doc false
  def call(conn, :global) do
    case {Policy.supported?(), scoped?(conn)} do
      {false, false} ->
        conn

      {_, true} ->
        check_route(conn)

      {true, false} ->
        case unscoped_global_target?(conn.request_path) do
          true -> check_route(conn)
          false -> conn
        end
    end
  end

  def call(conn, :section) do
    case {Policy.supported?(), scoped?(conn)} do
      {false, _} ->
        conn

      {true, true} ->
        conn

      {true, false} ->
        {controller, action} = route_target(conn)

        case classify(controller, action, conn.params) do
          classification when classification in [:authentication, :unmapped] ->
            conn

          _ ->
            case secure_pages_in_section?(conn) do
              false -> conn
              true -> check_route(conn, controller, action)
            end
        end
    end
  end

  def call(conn, _), do: check_route(conn)

  defp scoped?(conn), do: match?(%{scope: %{}}, conn.assigns[:user_session])

  defp unscoped_global_target?(path) do
    Enum.any?(
      [
        "/api/v1/blob/",
        "/api/v1/page_lifecycle",
        "/api/v1/activity/report/",
        "/jcourse/superactivity/"
      ],
      &String.starts_with?(path, &1)
    )
  end

  defp secure_pages_in_section?(conn) do
    section_id =
      case conn.assigns[:section] do
        %Section{id: id} ->
          id

        _ ->
          case conn.params["section_slug"] do
            slug when is_binary(slug) ->
              case Repo.get_by(Section, slug: slug) do
                %Section{id: id} -> id
                _ -> nil
              end

            _ ->
              nil
          end
      end

    case section_id do
      nil ->
        true

      id ->
        SectionResourceDepot.has_secure_graded_pages?(id)
    end
  end

  defp check_route(conn) do
    {controller, action} = route_target(conn)
    check_route(conn, controller, action)
  end

  defp route_target(conn) do
    route = Phoenix.Router.route_info(OliWeb.Router, conn.method, conn.request_path, conn.host)

    case route do
      %{phoenix_live_view: {view, action, _, _}} -> {view, action}
      %{plug: controller, plug_opts: action} -> {controller, action}
      _ -> {nil, nil}
    end
  end

  defp check_route(conn, controller, action) do
    case check(conn.assigns[:user_session], controller, action, conn.params) do
      :ok ->
        case classify(controller, action, conn.params) do
          value when value in [:authentication, :unmapped] -> conn
          _ -> put_resp_header(conn, "cache-control", "no-store")
        end

      {:error, reason} ->
        deny(conn, reason)
    end
  end

  @doc "Checks current delivery policy when supported, always enforcing an issued credential's scope."
  def check_if_supported(session, controller, action, params) do
    case match?(%{scope: %{}}, session) or Policy.supported?() do
      true -> check(session, controller, action, params)
      false -> :ok
    end
  end

  @doc "Checks server-selected route actions without invoking their delivery side effects."
  def check(session, controller, action, params) do
    scope = session && session.scope
    user_id = session && session.user.id

    case classify(controller, action, params) do
      :authentication ->
        :ok

      :research_consent when is_nil(scope) ->
        :ok

      :research_consent ->
        authorize_consent_return(session, params["user_return_to"])

      :unmapped when is_nil(scope) ->
        :ok

      :unmapped ->
        {:error, :secure_resource_mismatch}

      {:page, operation} ->
        with {:ok, target} <- Policy.resolve_page(params["section_slug"], params["revision_slug"]),
             {:ok, _} <- Policy.authorize(scope, user_id, operation, target) do
          :ok
        end

      :index ->
        with {:ok, index} <- parse_index(params["page_number"]),
             revision when not is_nil(revision) <-
               Oli.Delivery.Sections.get_revision_by_index(params["section_slug"], index),
             {:ok, target} <- Policy.resolve_page(params["section_slug"], revision.slug),
             {:ok, _} <- Policy.authorize(scope, user_id, :deliver, target) do
          :ok
        else
          _ -> {:error, :not_found}
        end

      {:models, ids} ->
        authorize_models(scope, params["section_slug"], ids)

      {:attempt_models, ids} ->
        case params["resource_attempt_guid"] do
          nil ->
            authorize_models(scope, params["section_slug"], ids)

          guid ->
            with {:ok, ids} <- parse_ids(ids),
                 {:ok, target, _} <- Policy.resolve_models(guid, ids),
                 {:ok, parents} <- parents(params) do
              Policy.authorize_batch(scope, user_id, :dependency_read, [target], parents)
            end
        end

      {:report, section_id, resource_id} ->
        with {:ok, [section_id]} <- parse_ids([section_id]),
             section when not is_nil(section) <- Repo.get(Section, section_id) do
          authorize_models(scope, section.slug, [resource_id])
        else
          _ -> {:error, :not_found}
        end

      {:blob, guid, operation} ->
        case Policy.resolve_attempts(:resource, [guid]) do
          {:ok, targets} -> Policy.authorize_batch(scope, user_id, operation, targets)
          _ when is_nil(scope) -> :ok
          _ -> {:error, :secure_resource_mismatch}
        end

      {:legacy, guid, operation} ->
        case {scope, Policy.resolve_attempts(:activity, [guid])} do
          {%{}, _} ->
            {:error, :secure_resource_mismatch}

          {nil, {:ok, targets}} ->
            Policy.authorize_batch(scope, user_id, operation, targets)

          {nil, {:error, :not_found}} ->
            # Preserve the ordinary controller's preview and missing-attempt behavior.
            :ok

          {nil, error} ->
            error
        end

      {:attempts, kind, guids, operation} ->
        with :ok <- projection_limit(params),
             {:ok, targets} <- Policy.resolve_attempts(kind, guids, mutation?(operation)) do
          protected_targets =
            case scope do
              nil -> Enum.filter(targets, & &1.secure_delivery)
              _ -> targets
            end

          case protected_targets do
            [] ->
              :ok

            targets ->
              with {:ok, parents} <- parents(params),
                   :ok <- Policy.authorize_batch(scope, user_id, operation, targets, parents),
                   :ok <- nested_parts(scope, user_id, operation, params, parents) do
                :ok
              end
          end
        else
          {:error, :not_found} when is_nil(scope) ->
            case Policy.protected_attempts?(kind, guids) do
              true -> {:error, :not_found}
              false -> :ok
            end

          error ->
            error
        end
    end
  end

  # Consent is a launch prerequisite, but its return destination must remain
  # inside the assessment scope just like a direct delivery request.
  defp authorize_consent_return(session, return_to) when is_binary(return_to) do
    with %URI{scheme: nil, host: nil, query: nil, fragment: nil, path: "/" <> _ = path} <-
           URI.parse(return_to),
         %{path_params: params} = route <-
           Phoenix.Router.route_info(OliWeb.Router, "GET", path, "localhost"),
         {controller, action} <-
           (case route do
              %{phoenix_live_view: {view, action, _, _}} -> {view, action}
              %{plug: controller, plug_opts: action} -> {controller, action}
            end),
         {:page, :deliver} <- classify(controller, action, params) do
      check(session, controller, action, params)
    else
      _ -> {:error, :secure_resource_mismatch}
    end
  end

  defp authorize_consent_return(_, _), do: {:error, :secure_resource_mismatch}

  defp classify(OliWeb.LtiController, action, _) when action in [:login, :launch],
    do: :authentication

  defp classify(OliWeb.DeliveryController, action, _)
       when action in [:show_research_consent, :research_consent],
       do: :research_consent

  defp classify(OliWeb.UserSessionController, action, _) when action in [:new, :create, :delete],
    do: :authentication

  defp classify(OliWeb.SecureAssessmentController, action, _)
       when action in [:restricted, :exit, :signed_out], do: :authentication

  # These callbacks authenticate service credentials independently of browser sessions.
  defp classify(OliWeb.LtiAgsController, _, _), do: :authentication

  defp classify(OliWeb.Api.ActivityController, :retrieve_delivery, p),
    do: {:attempt_models, [p["resource"]]}

  defp classify(OliWeb.Api.ActivityController, :bulk_retrieve_delivery, p),
    do: {:attempt_models, p["resourceIds"]}

  defp classify(OliWeb.Api.LtiController, :launch_details, %{
         "section_slug" => _,
         "activity_id" => id
       }),
       do: {:models, [id]}

  defp classify(OliWeb.Api.DirectedDiscussionController, _, p),
    do: {:models, [p["resource_id"]]}

  defp classify(OliWeb.Api.ActivityReportDataController, :fetch, p),
    do: {:report, p["section_id"], p["resource_id"]}

  defp classify(OliWeb.PageDeliveryController, :navigate_by_index, _), do: :index

  defp classify(OliWeb.Api.BlobStorageController, action, p)
       when action in [:read_key, :write_key],
       do:
         {:blob, p["key"], if(action == :read_key, do: :dependency_read, else: :dependency_write)}

  defp classify(OliWeb.LegacySuperactivityController, :context, p),
    do: {:legacy, p["attempt_guid"], :dependency_read}

  defp classify(OliWeb.LegacySuperactivityController, :process, p),
    do:
      {:legacy, p["activityContextGuid"],
       if(
         p["commandName"] in [
           "loadClientConfig",
           "beginSession",
           "loadContentFile",
           "loadFileRecord",
           "deleteFileRecord"
         ],
         do: :dependency_read,
         else: :dependency_write
       )}

  defp classify(OliWeb.Api.AttemptController, :bulk_retrieve, p),
    do: {:attempts, :activity, p["attemptGuids"], :review}

  defp classify(OliWeb.Api.AttemptController, action, p) do
    operation =
      case action do
        :get_activity_attempt -> :review
        action when action in [:new_activity, :new_part] -> :start
        action when action in [:submit_part, :submit_activity, :submit_evaluations] -> :submit
        _ -> :save
      end

    case p["part_attempt_guid"] do
      nil -> {:attempts, :activity, [p["activity_attempt_guid"]], operation}
      guid -> {:attempts, :part, [guid], operation}
    end
  end

  defp classify(OliWeb.Api.ResourceAttemptStateController, action, p),
    do:
      {:attempts, :resource, [p["resource_attempt_guid"]],
       if(action == :read, do: :dependency_read, else: :dependency_write)}

  defp classify(OliWeb.Api.PageLifecycleController, _, p),
    do: {:attempts, :resource, [p["attempt_guid"]], :submit}

  defp classify(OliWeb.PageDeliveryController, :review_attempt, p),
    do: {:attempts, :resource, [p["attempt_guid"]], :review}

  defp classify(OliWeb.PageDeliveryController, action, _)
       when action in [:page, :page_fullscreen, :start_attempt, :start_attempt_protected],
       do: {:page, :deliver}

  defp classify(OliWeb.Delivery.Student.ReviewLive, _, p),
    do: {:attempts, :resource, [p["attempt_guid"]], :review}

  defp classify(OliWeb.Dialogue.WindowLive, _, %{"section_slug" => _, "resource_id" => id})
       when not is_nil(id), do: {:models, [id]}

  defp classify(view, _, _)
       when view in [OliWeb.Delivery.Student.PrologueLive, OliWeb.Delivery.Student.LessonLive],
       do: {:page, :deliver}

  defp classify(_, _, _), do: :unmapped

  defp mutation?(operation), do: operation in [:start, :save, :submit, :dependency_write]

  defp parse_index(index) when is_integer(index) and index >= 0 and index <= 2_147_483_647,
    do: {:ok, index}

  defp parse_index(index) when is_binary(index) and byte_size(index) <= 10 do
    case Integer.parse(index) do
      {value, ""} -> parse_index(value)
      _ -> :error
    end
  end

  defp parse_index(_), do: :error

  defp authorize_models(scope, section_slug, ids) do
    with true <- is_list(ids) and length(ids) <= 100,
         {:ok, ids} <- parse_ids(ids) do
      cond do
        not is_nil(scope) -> {:error, :secure_resource_mismatch}
        Policy.protected_models?(section_slug, ids) -> {:error, :secure_launch_required}
        true -> :ok
      end
    else
      _ -> {:error, :invalid_batch}
    end
  end

  defp projection_limit(%{"keys" => keys}) when is_list(keys) and length(keys) <= 100,
    do: :ok

  defp projection_limit(%{"keys" => _}), do: {:error, :invalid_batch}
  defp projection_limit(_), do: :ok

  defp parse_ids(ids) when is_list(ids) and length(ids) <= 100 do
    Enum.reduce_while(ids, {:ok, []}, fn
      id, {:ok, acc} when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 ->
        {:cont, {:ok, [id | acc]}}

      id, {:ok, acc} when is_binary(id) and byte_size(id) <= 19 ->
        case Integer.parse(id) do
          {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 -> {:cont, {:ok, [id | acc]}}
          _ -> {:halt, {:error, :invalid_batch}}
        end

      _, _ ->
        {:halt, {:error, :invalid_batch}}
    end)
  end

  defp parse_ids(_), do: {:error, :invalid_batch}

  defp parents(params) do
    base =
      Map.take(params, ["activity_attempt_guid", "resource_attempt_guid"])
      |> Map.new(fn
        {"activity_attempt_guid", v} -> {:activity_attempt_guid, v}
        {"resource_attempt_guid", v} -> {:resource_attempt_guid, v}
      end)

    case {params["section_slug"], params["revision_slug"]} do
      {nil, nil} ->
        {:ok, base}

      {slug, nil} ->
        case Repo.get_by(Section, slug: slug) do
          nil -> {:error, :not_found}
          section -> {:ok, Map.put(base, :section_id, section.id)}
        end

      {slug, revision} ->
        with {:ok, target} <- Policy.resolve_page(slug, revision) do
          {:ok, Map.merge(base, Map.take(target, [:section_id, :resource_id]))}
        end
    end
  end

  @doc "Checks that every part in a Delivery update belongs to its authorized activity."
  def check_parts(conn, operation, %{activity_attempt_guid: guid}) when is_binary(guid) do
    scope = get_in(conn.assigns, [:user_session, Access.key(:scope)])

    nested_parts(scope, conn.assigns.current_user.id, operation, conn.params, %{
      activity_attempt_guid: guid
    })
  end

  def check_parts(_, _, _), do: :ok

  defp nested_parts(scope, user_id, operation, params, parent) do
    Enum.reduce_while(["partInputs", "evaluations"], :ok, fn key, :ok ->
      case Map.fetch(params, key) do
        :error ->
          {:cont, :ok}

        {:ok, values} when is_list(values) and length(values) <= 1000 ->
          guids =
            Enum.map(values, fn
              %{"attemptGuid" => guid} -> guid
              _ -> nil
            end)

          result =
            with {:ok, targets} <- Policy.resolve_attempts(:part, guids, true) do
              Policy.authorize_batch(scope, user_id, operation, targets, parent)
            end

          case result do
            :ok -> {:cont, :ok}
            error -> {:halt, error}
          end

        _ ->
          {:halt, {:error, :invalid_batch}}
      end
    end)
  end

  @doc "Returns a non-cached, bounded denial without disclosing target or token identifiers."
  def deny(conn, reason) do
    conn =
      case conn.params do
        %Plug.Conn.Unfetched{} -> %{conn | params: %{"_format" => "html"}}
        _ -> conn
      end

    :telemetry.execute([:oli, :secure_assessment, :denied], %{count: 1}, %{
      reason: reason,
      transport: :http
    })

    status =
      case reason do
        :not_found -> 404
        :unauthenticated -> 401
        :invalid_batch -> 400
        _ -> 403
      end

    conn = conn |> put_resp_header("cache-control", "no-store") |> put_status(status)

    format = Phoenix.Controller.get_format(conn)

    cond do
      format == "json" or (is_nil(format) and String.starts_with?(conn.request_path, "/api/")) ->
        conn |> Phoenix.Controller.json(%{error: reason}) |> halt()

      format in ["text", "txt", "text/plain"] ->
        conn |> send_resp(status, "Assessment access restricted") |> halt()

      true ->
        title = Gettext.gettext(OliWeb.Gettext, "Assessment access restricted")

        message =
          Gettext.gettext(
            OliWeb.Gettext,
            "Use your approved secure assessment launch to access this assessment. Other ordinary browser sessions are not restricted."
          )

        scoped? = match?(%{scope: %{}}, conn.assigns[:user_session])

        section_slug =
          case conn.params do
            %Plug.Conn.Unfetched{} -> nil
            params -> params["section_slug"]
          end

        section =
          case {scoped?, reason, section_slug} do
            {false, :secure_launch_required, slug} when is_binary(slug) ->
              case Repo.get_by(Section, slug: slug) do
                nil ->
                  nil

                section ->
                  Repo.preload(section, [
                    :brand,
                    lti_1p3_deployment: [institution: [:default_brand]]
                  ])
              end

            _ ->
              nil
          end

        conn
        |> Phoenix.Controller.put_root_layout({OliWeb.LayoutView, :secure_restricted})
        |> Phoenix.Controller.put_layout(false)
        |> Phoenix.Controller.put_view(html: OliWeb.SecureAssessmentHTML)
        |> Phoenix.Controller.render(:restricted,
          title: title,
          page_title: title,
          message: message,
          scoped?: scoped?,
          section: section
        )
        |> halt()
    end
  end
end
