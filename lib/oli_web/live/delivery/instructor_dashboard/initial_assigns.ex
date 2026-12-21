defmodule OliWeb.Delivery.InstructorDashboard.InitialAssigns do
  @moduledoc """
  Ensure common assigns are applied to all InstructorDashboard LiveViews attaching this hook.
  """
  alias Oli.Delivery.AuthorizationPolicy
  alias OliWeb.Sections.Mount
  alias OliWeb.Router.Helpers, as: Routes

  import Phoenix.LiveView
  import Phoenix.Component

  def on_mount(:default, :not_mounted_at_router, _session, socket) do
    {:cont, socket}
  end

  def on_mount(:default, %{"section_slug" => section_slug}, session, socket) do
    action =
      if socket.view == OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive and
           socket.assigns[:live_action] != :preview, do: :read_dashboard, else: :manage_section

    case Mount.for(section_slug, socket, action) do
      {:error, error} ->
        {:halt, redirect(socket, to: Routes.static_page_path(OliWeb.Endpoint, error))}

      {_, actor, section} ->
        permissions =
          case actor do
            %Oli.Accounts.User{} -> AuthorizationPolicy.user_permissions(socket.assigns, section)
            _ -> AuthorizationPolicy.resolve(actor, section)
          end

        read_only =
          section.type == :enrollable and
            not AuthorizationPolicy.allowed?(permissions, :manage_section)

        section =
          section
          |> Oli.Repo.preload([:base_project, :root_section_resource, :institution])

        {:cont,
         socket
         |> assign(read_only: read_only, dashboard_permissions: permissions)
         |> attach_hook(:dashboard_tabs, :handle_params, &check_tab/3)
         |> attach_hook(:dashboard_permissions, :handle_event, &check_event/3)
         |> assign(
           browser_timezone: Map.get(session, "browser_timezone"),
           dashboard_instructors:
             if(read_only, do: Oli.Delivery.Sections.fetch_instructors(section.slug)),
           title: section.title,
           description: section.description,
           section_slug: section_slug,
           preview_mode: socket.assigns[:live_action] == :preview,
           section: section,
           audit_actor: actor
         )}
    end
  end

  defp check_tab(_, _, %{assigns: %{read_only: false}} = socket), do: {:cont, socket}

  defp check_tab(params, _, socket) do
    action =
      case {params["view"], params["active_tab"]} do
        {"overview", tab} when tab in [nil, "course_content"] ->
          :read_curriculum

        {"overview", tab} when tab in ["students", "quiz_scores"] ->
          :read_dashboard

        {"overview", "recommended_actions"} ->
          :read_recommendations

        {"insights", tab}
        when tab in ~w(content learning_objectives scored_pages practice_pages surveys) ->
          :read_dashboard

        {"discussions", nil} ->
          :read_discussions

        _ ->
          :forbidden
      end

    check_access(
      socket,
      AuthorizationPolicy.allowed?(socket.assigns.dashboard_permissions, action)
    )
  end

  defp check_event(_, _, %{assigns: %{read_only: true}} = socket), do: {:halt, socket}

  defp check_event("student_support_parameters_" <> _, _, socket),
    do: authorize_event(socket, :manage_student_support)

  defp check_event("summary_recommendation_regenerate" <> _, _, socket),
    do: authorize_event(socket, :manage_recommendations)

  defp check_event(_, _, socket), do: {:cont, socket}

  defp authorize_event(socket, action) do
    check_access(
      socket,
      AuthorizationPolicy.authorize_current(socket.assigns, action, socket.assigns.section) == :ok
    )
  end

  defp check_access(socket, allowed?) do
    case allowed? do
      true ->
        {:cont, socket}

      false ->
        {:halt, redirect(socket, to: Routes.static_page_path(OliWeb.Endpoint, :unauthorized))}
    end
  end
end
