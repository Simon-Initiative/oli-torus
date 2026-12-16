defmodule OliWeb.Delivery.StudentDashboard.InitialAssigns do
  @moduledoc """
  Ensure common assigns are applied to all StudentDashboard LiveViews attaching this hook.
  """
  use OliWeb, :verified_routes

  alias OliWeb.Sections.Mount
  alias OliWeb.LiveSessionPlugs.SetSection
  alias OliWeb.Common.Breadcrumb
  alias OliWeb.Components.Delivery.Utils
  alias OliWeb.Router.Helpers, as: Routes
  alias Oli.Accounts
  alias Oli.Delivery.{AuthorizationPolicy, Metrics}

  import Phoenix.LiveView
  import Phoenix.Component

  def on_mount(:default, :not_mounted_at_router, _session, socket) do
    {:cont, socket}
  end

  def on_mount(
        :default,
        %{"section_slug" => section_slug, "student_id" => student_id} = params,
        session,
        socket
      ) do
    action =
      if socket.assigns[:live_action] == :preview,
        do: :manage_section,
        else: :read_student_details

    socket = SetSection.assign_permissions(socket, section_slug)
    permissions = socket.assigns.delivery_permissions

    with {kind, _, section} = mounted <- Mount.for(section_slug, socket, action),
         read_only =
           kind == :user and not AuthorizationPolicy.allowed?(permissions, :manage_section),
         socket = assign(socket, :read_only, read_only),
         {id, ""} <- Integer.parse(to_string(student_id)),
         enrollment <-
           Oli.Delivery.Sections.get_enrollment(section.slug, id, filter_by_status: false),
         true <- not read_only or allowed_student?(params, section, id),
         true <- not is_nil(enrollment) or params["active_tab"] == "actions",
         {:cont, socket} <- SetSection.guard_membership(socket, section) do
      load_student(mounted, id, session, assign(socket, :missing_enrollment, is_nil(enrollment)))
    else
      {:halt, socket} ->
        {:halt, socket}

      {:error, error} ->
        {:halt, redirect(socket, to: Routes.static_page_path(OliWeb.Endpoint, error))}

      _ ->
        {:halt, redirect(socket, to: Routes.static_page_path(OliWeb.Endpoint, :unauthorized))}
    end
  end

  defp allowed_student?(params, section, id) do
    params["active_tab"] in ~w(content learning_objectives quizz_scores progress) and
      :student in AuthorizationPolicy.membership(id, section.slug).roles
  end

  defp load_student({_user_type, actor, section}, student_id, session, socket) do
    section_slug = section.slug

    section =
      section
      |> Oli.Repo.preload([:base_project, :root_section_resource])

    preview? = socket.assigns[:live_action] == :preview

    permissions =
      case actor do
        %Oli.Accounts.User{} -> socket.assigns.delivery_permissions
        _ -> AuthorizationPolicy.resolve(actor, section)
      end

    student =
      Accounts.get_user!(student_id)
      |> add_students_survey_data(section_slug)
      |> add_students_metrics(section.id)

    {:cont,
     assign(socket,
       browser_timezone: Map.get(session, "browser_timezone"),
       student: student,
       role_editor_actor: actor,
       can_manage_role:
         not preview? and section.type == :enrollable and
           AuthorizationPolicy.allowed?(permissions, :designate_section_role),
       can_manage_payment:
         not preview? and AuthorizationPolicy.allowed?(permissions, :manage_payment),
       can_transfer:
         not preview? and AuthorizationPolicy.allowed?(permissions, :transfer_enrollment),
       preview_mode: preview?,
       section: section
     )
     |> Phoenix.LiveView.attach_hook(
       :maybe_set_breadcrumbs,
       :handle_params,
       &maybe_set_breadcrumbs/3
     )}
  end

  def maybe_set_breadcrumbs(%{"active_tab" => tab}, _, %{assigns: %{read_only: true}} = socket)
      when tab not in ~w(content learning_objectives quizz_scores progress) do
    {:halt, redirect(socket, to: Routes.static_page_path(OliWeb.Endpoint, :unauthorized))}
  end

  # Only the Actions tab supports a missing enrollment, so an instructor can try recovery.
  def maybe_set_breadcrumbs(
        %{"active_tab" => tab},
        _,
        %{assigns: %{missing_enrollment: true}} = socket
      )
      when tab != "actions" do
    {:halt, redirect(socket, to: Routes.static_page_path(OliWeb.Endpoint, :unauthorized))}
  end

  def maybe_set_breadcrumbs(params, _url, socket) do
    socket =
      if !socket.assigns[:breadcrumbs] and socket.assigns[:route_name] do
        assign(socket, breadcrumbs: set_breadcrumbs(socket, params))
      else
        socket
      end

    {:cont, socket}
  end

  defp set_breadcrumbs(socket, params) do
    url_params =
      if !is_nil(params["container_id"]), do: %{container_id: params["container_id"]}, else: %{}

    case socket.assigns[:route_name] do
      :student_dashboard_preview ->
        [
          Breadcrumb.new(%{
            full_title: "Student reports",
            link:
              Routes.instructor_dashboard_path(
                socket,
                :preview,
                socket.assigns.section.slug,
                :reports,
                :students,
                url_params
              )
          }),
          Breadcrumb.new(%{
            full_title: "#{Utils.user_name(socket.assigns.student)} information"
          })
        ]

      _ ->
        [
          Breadcrumb.new(%{
            full_title: "Student reports",
            link:
              ~p"/sections/#{socket.assigns.section.slug}/instructor_dashboard/overview/students"
          }),
          Breadcrumb.new(%{
            full_title: "#{Utils.user_name(socket.assigns.student)} information"
          })
        ]
    end
  end

  defp add_students_metrics(student, section_id) do
    progress = Metrics.progress_for(section_id, student.id)

    avg_score =
      Metrics.avg_score_for(section_id, student.id)
      |> Map.get(student.id, nil)

    Map.merge(student, %{
      avg_score: avg_score,
      progress: progress
    })
  end

  defp add_students_survey_data(student, _section_slug) do
    # TODO get real data from students initial course survey (MER-1722)
    Map.merge(student, %{purpose: nil, experience: nil, pronouns: nil, mayor: nil})
  end
end
