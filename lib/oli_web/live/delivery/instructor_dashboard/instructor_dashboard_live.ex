defmodule OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive do
  @moduledoc """
  Primary LiveView for the instructor dashboard experience.

  This module coordinates the different instructor-facing dashboard surfaces for
  a section, including student/insight tabs, learning objectives, scored and
  practice page views, and the Intelligent Dashboard shell. It owns the shared
  section context, tab routing, and the high-level state transitions needed to
  keep dashboard content synchronized as instructors navigate between views.

  Recommendation PubSub handling is only one part of that responsibility: it
  lets the Intelligent Dashboard summary tile reconcile in-flight recommendation
  updates without splitting that live state into a separate LiveView.
  """

  use OliWeb, :live_view
  use OliWeb.Common.Modal

  require Logger

  alias Oli.Delivery.Metrics
  alias Oli.Delivery.Hierarchy
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.SectionResourceDepot
  alias Oli.Features
  alias Oli.ScopedFeatureFlags
  alias OliWeb.Components.Delivery.InstructorDashboard.IntelligentDashboard.Tiles.DraftEmailModal
  alias OliWeb.Delivery.InstructorDashboard.IntelligentDashboardTab
  alias OliWeb.Delivery.InstructorDashboard.HTMLComponents
  alias Oli.Delivery.RecommendedActions
  alias OliWeb.Components.Delivery.InstructorDashboard, as: InstructorDashboardComponents
  alias OliWeb.Components.Delivery.InstructorDashboard.IntelligentDashboard.Shell
  alias OliWeb.Components.Delivery.InstructorDashboard.TabLink
  alias OliWeb.Components.Delivery.Students
  alias OliWeb.Delivery.InstructorDashboard.Helpers

  on_mount {OliWeb.UserAuth, :ensure_authenticated}
  on_mount OliWeb.LiveSessionPlugs.SetCtx

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    {:ok, socket}
  end

  defp do_handle_students_params(%{"active_tab" => active_tab} = params, _, socket) do
    view = String.to_existing_atom(params["view"])
    params = Students.decode_params(params)
    params = if socket.assigns.read_only, do: %{params | filter_by: :enrolled}, else: params

    roster_status =
      case {active_tab, params.filter_by} do
        _ when socket.assigns.read_only -> :enrolled
        {"students", filter} when filter in [:all, :unenrolled] -> filter
        _ -> :current_roster
      end

    roster_params = Map.put(params, :roster_status, roster_status)

    users =
      if socket.assigns.read_only do
        Helpers.get_students(socket.assigns.section, roster_params, :context_learner)
      else
        Helpers.get_students(socket.assigns.section, roster_params)
      end

    socket =
      socket
      |> assign(
        params: params,
        view: view,
        active_tab: maybe_get_tab_from_params(active_tab, :content),
        users: users
      )
      |> assign(dropdown_options: get_dropdown_options(socket.assigns.section, active_tab))
      |> Helpers.maybe_assign_certificate_data()

    socket =
      if params.container_id do
        selected_container =
          socket.assigns.section
          |> Helpers.get_containers()
          |> elem(1)
          |> Enum.find(&(&1.id == params.container_id))

        async_calculate_proficiency(socket.assigns.section)

        socket
        |> assign(:selected_container, selected_container)
        |> assign(
          :navigator_items,
          if(selected_container,
            do:
              SectionResourceDepot.containers(socket.assigns.section.id,
                numbering_level: selected_container.numbering_level
              ),
            else: SectionResourceDepot.containers(socket.assigns.section.id)
          )
          |> Sections.overlay_and_order_containers_by_document_position(socket.assigns.section)
        )
      else
        socket
        |> assign(:selected_container, nil)
        |> assign(
          :navigator_items,
          SectionResourceDepot.containers(socket.assigns.section.id)
          |> Sections.overlay_and_order_containers_by_document_position(socket.assigns.section)
        )
      end

    case {active_tab, params.container_id, socket.assigns[:selected_container]} do
      {"content", id, nil} when not is_nil(id) ->
        {:noreply,
         redirect(socket,
           to:
             path_for(
               :insights,
               :content,
               socket.assigns.section_slug,
               socket.assigns.preview_mode
             )
         )}

      _ ->
        {:noreply, socket}
    end
  end

  @impl Phoenix.LiveView
  def handle_params(
        %{"view" => "insights", "active_tab" => "content", "container_id" => _container_id} =
          params,
        uri,
        socket
      ) do
    do_handle_students_params(params, uri, socket)
  end

  @impl Phoenix.LiveView
  def handle_params(
        %{"view" => "insights", "active_tab" => "learning_objectives"} = params,
        _,
        socket
      ) do
    socket =
      socket
      |> assign(
        params: params,
        view: :insights,
        active_tab: :learning_objectives,
        section: socket.assigns.section
      )
      |> assign_new(:objectives_tab, fn ->
        %{
          objectives:
            Sections.get_objectives_and_subobjectives(socket.assigns.section,
              exclude_sub_objectives: false,
              include_related_activities_count: true
            ),
          navigator_items:
            SectionResourceDepot.containers(socket.assigns.section.id,
              numbering_level: {:in, [1, 2]}
            )
            |> Sections.overlay_and_order_containers_by_document_position(socket.assigns.section)
        }
      end)

    {:noreply, socket}
  end

  @impl Phoenix.LiveView
  def handle_params(
        %{"view" => "insights", "active_tab" => "scored_pages"} = params,
        _,
        socket
      ) do
    socket =
      socket
      |> assign(
        params: params,
        view: :insights,
        active_tab: :scored_pages
      )
      |> assign_new(:students, fn ->
        page_students(socket.assigns)
      end)
      |> assign_new(:scored_pages, fn %{students: students} ->
        result =
          Helpers.get_assessments(socket.assigns.section, students)
          |> visible_pages(socket.assigns.read_only)

        pid = self()

        Task.async(fn ->
          result_with_metrics = Helpers.load_metrics(result, socket.assigns.section, students)
          send(pid, {:pages, :scored, result_with_metrics})
        end)

        result
      end)
      |> assign_new(:activities, fn -> Oli.Activities.list_activity_registrations() end)
      |> assign_new(:scripts, fn %{activities: activities} ->
        part_components = Oli.PartComponents.get_part_component_scripts(:delivery_script)

        Enum.map(activities, fn a -> a.authoring_script end)
        |> Enum.concat(part_components)
        |> Enum.map(fn s -> Routes.static_path(OliWeb.Endpoint, "/js/" <> s) end)
      end)
      |> assign_new(:activity_types_map, fn %{activities: activities} ->
        Enum.reduce(activities, %{}, fn e, m -> Map.put(m, e.id, e) end)
      end)
      |> assign_new(:list_lti_activities, fn ->
        Enum.map(Oli.Activities.list_lti_activity_registrations(), & &1.id)
      end)

    {:noreply, socket}
  end

  @impl Phoenix.LiveView
  def handle_params(
        %{"view" => "insights", "active_tab" => "practice_pages"} = params,
        _,
        socket
      ) do
    socket =
      socket
      |> assign(
        params: params,
        view: :insights,
        active_tab: :practice_pages
      )
      |> assign_new(:students, fn ->
        page_students(socket.assigns)
      end)
      |> assign_new(:practice_pages, fn %{students: students} ->
        result =
          Helpers.get_practice_pages(socket.assigns.section, students)
          |> visible_pages(socket.assigns.read_only)

        pid = self()

        Task.async(fn ->
          result_with_metrics = Helpers.load_metrics(result, socket.assigns.section, students)
          send(pid, {:pages, :practice, result_with_metrics})
        end)

        result
      end)
      |> assign_new(:activities, fn -> Oli.Activities.list_activity_registrations() end)
      |> assign_new(:scripts, fn %{activities: activities} ->
        part_components = Oli.PartComponents.get_part_component_scripts(:delivery_script)

        Enum.map(activities, fn a -> a.authoring_script end)
        |> Enum.concat(part_components)
        |> Enum.map(fn s -> Routes.static_path(OliWeb.Endpoint, "/js/" <> s) end)
      end)
      |> assign_new(:activity_types_map, fn %{activities: activities} ->
        Enum.reduce(activities, %{}, fn e, m -> Map.put(m, e.id, e) end)
      end)
      |> assign_new(:units_and_modules_options, fn ->
        Helpers.build_units_and_modules_options(socket.assigns.section.id)
      end)
      |> assign_new(:list_lti_activities, fn ->
        Enum.map(Oli.Activities.list_lti_activity_registrations(), & &1.id)
      end)

    {:noreply, socket}
  end

  @impl Phoenix.LiveView
  def handle_params(
        %{"view" => "insights", "active_tab" => "surveys"} = params,
        _,
        socket
      ) do
    socket =
      socket
      |> assign(
        params: params,
        view: :insights,
        active_tab: :surveys
      )
      |> assign_new(:students, fn ->
        page_students(socket.assigns)
      end)
      |> assign_new(:surveys, fn %{students: students} ->
        result =
          Helpers.get_assessments_with_surveys(socket.assigns.section, students)
          |> visible_pages(socket.assigns.read_only)

        pid = self()

        Task.async(fn ->
          result_with_metrics = Helpers.load_metrics(result, socket.assigns.section, students)
          send(pid, {:surveys, result_with_metrics})
        end)

        result
      end)
      |> assign_new(:activities, fn -> Oli.Activities.list_activity_registrations() end)
      |> assign_new(:scripts, fn %{activities: activities} ->
        part_components = Oli.PartComponents.get_part_component_scripts(:delivery_script)

        Enum.map(activities, fn a -> a.authoring_script end)
        |> Enum.concat(part_components)
        |> Enum.map(fn s -> Routes.static_path(OliWeb.Endpoint, "/js/" <> s) end)
      end)
      |> assign_new(:activity_types_map, fn %{activities: activities} ->
        Enum.reduce(activities, %{}, fn e, m -> Map.put(m, e.id, e) end)
      end)

    {:noreply, socket}
  end

  @impl Phoenix.LiveView
  def handle_params(
        %{"view" => "insights", "active_tab" => "analytics"} = params,
        _,
        socket
      ) do
    if analytics_enabled?(socket.assigns.section) do
      section_id = socket.assigns.section.id

      {load_state, comprehensive_section_analytics} =
        case Oli.InstructorDashboard.Oracles.SectionAnalytics.section_analytics_loaded?(
               section_id
             ) do
          {:ok, true} ->
            {:loaded,
             Oli.InstructorDashboard.Oracles.SectionAnalytics.comprehensive_section_analytics(
               section_id
             )}

          {:ok, false} ->
            {:not_loaded, nil}

          {:error, reason} ->
            error_message = if is_binary(reason), do: reason, else: inspect(reason)
            {{:error, error_message}, nil}
        end

      socket =
        socket
        |> assign(
          params: params,
          view: :insights,
          active_tab: :analytics,
          selected_analytics_category: params["analytics_category"],
          analytics_data: nil,
          analytics_spec: nil,
          section_analytics_load_state: load_state,
          comprehensive_section_analytics: comprehensive_section_analytics
        )
        |> maybe_load_analytics_data()

      {:noreply, socket}
    else
      {:noreply,
       socket
       |> put_flash(:info, "Analytics is not enabled for this section.")
       |> redirect(
         to:
           path_for(
             :insights,
             :content,
             socket.assigns.section.slug,
             socket.assigns.preview_mode
           )
       )}
    end
  end

  @impl Phoenix.LiveView
  def handle_params(
        %{"view" => "insights", "active_tab" => "dashboard"} = params,
        _,
        socket
      ) do
    IntelligentDashboardTab.handle_dashboard_params(socket, params)
  end

  @impl Phoenix.LiveView
  def handle_params(%{"view" => "insights"} = params, _, socket) do
    active_tab =
      case params["active_tab"] do
        nil -> :dashboard
        tab -> maybe_get_tab_from_params(tab, :dashboard)
      end

    if active_tab == :dashboard do
      # Bare `/insights` should resolve to the canonical Dashboard route so the
      # active scope is always reflected in the URL before loading the tab.
      {socket, scope_selector} = IntelligentDashboardTab.resolve_scope_context(socket, params)

      {:noreply, push_patch(socket, to: IntelligentDashboardTab.path(socket, scope_selector))}
    else
      socket =
        socket
        |> assign(params: params, view: :insights, active_tab: active_tab)
        |> assign_new(:containers, fn ->
          containers = Helpers.get_containers(socket.assigns.section)
          async_calculate_proficiency(socket.assigns.section)
          containers
        end)

      {:noreply, socket}
    end
  end

  @impl Phoenix.LiveView
  def handle_params(
        %{"view" => "overview", "active_tab" => "students"} = params,
        uri,
        socket
      ) do
    do_handle_students_params(params, uri, socket)
  end

  @impl Phoenix.LiveView
  def handle_params(
        %{"view" => "overview", "active_tab" => "recommended_actions", "section_slug" => _ss} =
          params,
        _,
        socket
      ) do
    socket =
      case socket.assigns[:has_scheduled_resources] do
        nil ->
          section = socket.assigns.section

          has_scheduled_resources =
            RecommendedActions.section_has_scheduled_resources?(section.id)

          scoring_pending_activities_count =
            RecommendedActions.section_scoring_pending_activities_count(section.id)

          approval_pending_posts_count =
            RecommendedActions.section_approval_pending_posts_count(section.id)

          has_pending_updates = RecommendedActions.section_has_pending_updates?(section.id)

          has_due_soon_activities =
            RecommendedActions.section_has_due_soon_activities?(section.id)

          assign(socket,
            recommendation_messages:
              if(socket.assigns.read_only,
                do: Oli.InstructorDashboard.Recommendations.ready_messages(section.id),
                else: []
              ),
            has_scheduled_resources: has_scheduled_resources,
            scoring_pending_activities_count: scoring_pending_activities_count,
            approval_pending_posts_count: approval_pending_posts_count,
            has_pending_updates: has_pending_updates,
            has_due_soon_activities: has_due_soon_activities
          )

        _ ->
          socket
      end

    {:noreply, assign(socket, params: params, view: :overview, active_tab: :recommended_actions)}
  end

  @impl Phoenix.LiveView
  def handle_params(%{"view" => "overview", "section_slug" => _section_slug} = params, _, socket) do
    socket =
      case maybe_get_tab_from_params(params["active_tab"], :course_content) do
        value when value == :course_content ->
          socket
          |> assign_new(:course_content_section, fn ->
            socket.assigns.section
            |> Oli.Repo.preload([:base_project, :root_section_resource])
          end)
          |> then(fn socket ->
            assign(socket,
              section: socket.assigns.course_content_section,
              params: params,
              view: :overview,
              active_tab: :course_content
            )
          end)
          |> then(fn socket ->
            assign_new(socket, :hierarchy, fn ->
              build_course_content_hierarchy(socket.assigns.section)
            end)
          end)
          |> then(fn socket ->
            assign(socket,
              page:
                if(socket.assigns.read_only && params["page"] not in [nil, ""],
                  do:
                    Helpers.page_summary(
                      socket.assigns.dashboard_permissions,
                      socket.assigns.section,
                      params["page"]
                    )
                ),
              current_position: 0,
              current_level: 0,
              breadcrumbs_tree: [{0, 0, "Curriculum"}],
              current_level_nodes: socket.assigns.hierarchy["children"]
            )
          end)

        tab ->
          socket
          |> assign(view: :overview, params: params, active_tab: tab)
      end

    {:noreply, socket}
  end

  @impl Phoenix.LiveView
  def handle_params(params, _, socket) do
    allowed_routes = [
      {nil, nil},
      {"overview", "course_content"},
      {"overview", "students"},
      {"overview", "quiz_scores"},
      {"overview", "recommended_actions"},
      {"insights", nil},
      {"insights", "content"},
      {"insights", "dashboard"},
      {"insights", "learning_objectives"},
      {"insights", "scored_pages"},
      {"insights", "practice_pages"},
      {"insights", "surveys"},
      {"insights", "analytics"},
      {"insights", "course_discussion"},
      {"discussions", nil}
    ]

    if {params["view"], params["active_tab"]} in allowed_routes do
      view =
        case params["view"] do
          nil -> :overview
          tab -> maybe_get_tab_from_params(tab, :overview)
        end

      active_tab =
        case params["active_tab"] do
          nil -> nil
          tab -> maybe_get_tab_from_params(tab, :course_content)
        end

      {:noreply,
       assign(socket,
         params: params,
         view: view,
         active_tab: active_tab
       )}
    else
      if params["view"] == "manage" do
        # redirect to the manage page new route
        {:noreply, redirect(socket, to: "/sections/#{params["section_slug"]}/manage")}
      else
        {:noreply,
         assign(socket,
           params: params,
           view: :not_found
         )}
      end
    end
  end

  defp build_course_content_hierarchy(section) do
    hierarchy = SectionResourceDepot.get_delivery_resolver_full_hierarchy(section)
    previous_next_index = Hierarchy.build_navigation_link_map(hierarchy)

    top_level_resource_ids =
      Enum.map(hierarchy.children, fn child -> Integer.to_string(child.resource_id) end)

    %{
      "children" =>
        Sections.build_hierarchy_from_top_level(top_level_resource_ids, previous_next_index)
    }
    |> OliWeb.Components.Delivery.CourseContent.adjust_hierarchy_for_only_pages()
  end

  defp path_for(view, tab, section_slug, true = _preview_mode) do
    Routes.instructor_dashboard_path(OliWeb.Endpoint, :preview, section_slug, view, tab)
  end

  defp path_for(view, tab, section_slug, false = _preview_mode) do
    Routes.live_path(
      OliWeb.Endpoint,
      OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
      section_slug,
      view,
      tab
    )
  end

  defp is_active_tab?(tab, active_tab), do: tab == active_tab

  defp overview_tabs(section_slug, preview_mode, active_tab) do
    [
      %TabLink{
        label: "Course Content",
        path: path_for(:overview, :course_content, section_slug, preview_mode),
        badge: nil,
        active: is_active_tab?(:course_content, active_tab)
      },
      %TabLink{
        label: "Students",
        path: path_for(:overview, :students, section_slug, preview_mode),
        badge: nil,
        active: is_active_tab?(:students, active_tab)
      },
      %TabLink{
        label: "Assessment Scores",
        path: path_for(:overview, :quiz_scores, section_slug, preview_mode),
        badge: nil,
        active: is_active_tab?(:quiz_scores, active_tab)
      },
      %TabLink{
        label: "Recommended Actions",
        path: path_for(:overview, :recommended_actions, section_slug, preview_mode),
        badge: nil,
        active: is_active_tab?(:recommended_actions, active_tab)
      }
    ]
  end

  defp insights_tabs(section, preview_mode, active_tab, read_only) do
    section_slug = section.slug

    base_tabs = [
      %TabLink{
        label: "Dashboard",
        path: path_for(:insights, :dashboard, section_slug, preview_mode),
        badge: nil,
        active: is_active_tab?(:dashboard, active_tab)
      },
      %TabLink{
        label: "Content",
        path: path_for(:insights, :content, section_slug, preview_mode),
        badge: nil,
        active: is_active_tab?(:content, active_tab)
      },
      %TabLink{
        label: "Learning Objectives",
        path: path_for(:insights, :learning_objectives, section_slug, preview_mode),
        badge: nil,
        active: is_active_tab?(:learning_objectives, active_tab)
      },
      %TabLink{
        label: "Scored Pages",
        path: path_for(:insights, :scored_pages, section_slug, preview_mode),
        badge: nil,
        active: is_active_tab?(:scored_pages, active_tab)
      },
      %TabLink{
        label: "Practice Pages",
        path: path_for(:insights, :practice_pages, section_slug, preview_mode),
        badge: nil,
        active: is_active_tab?(:practice_pages, active_tab)
      },
      %TabLink{
        label: "Surveys",
        path: path_for(:insights, :surveys, section_slug, preview_mode),
        badge: nil,
        active: is_active_tab?(:surveys, active_tab)
      }
    ]

    if read_only do
      tl(base_tabs)
    else
      if analytics_enabled?(section) do
        base_tabs ++
          [
            %TabLink{
              label: "Analytics",
              path: path_for(:insights, :analytics, section_slug, preview_mode),
              badge: nil,
              active: is_active_tab?(:analytics, active_tab)
            }
          ]
      else
        base_tabs
      end
    end
  end

  defp analytics_enabled?(section) do
    Features.enabled?("clickhouse-olap") and
      ScopedFeatureFlags.enabled?(:instructor_dashboard_analytics, section)
  end

  defp page_students(%{read_only: true, section: section}),
    do: Sections.enrolled_students(section.slug, [:context_learner], :enrolled)

  defp page_students(%{section: section}),
    do: Sections.enrolled_students(section.slug) |> Enum.filter(&(&1.user_role_id == 4))

  defp visible_pages(pages, true), do: Enum.reject(pages, & &1.hidden)
  defp visible_pages(pages, false), do: pages

  @impl Phoenix.LiveView
  def render(%{view: :overview, active_tab: :students} = assigns) do
    ~H"""
    <InstructorDashboardComponents.tabs tabs={
      overview_tabs(@section_slug, @preview_mode, @active_tab)
    } />

    <div class="container mx-auto">
      <.live_component
        id="students_table"
        module={OliWeb.Components.Delivery.Students}
        read_only={@read_only}
        params={@params}
        ctx={@ctx}
        section={@section}
        view={@view}
        active_tab={@active_tab}
        students={@users}
        certificate={if !@read_only, do: @certificate}
        certificate_pending_email_notification_count={@certificate_pending_email_notification_count}
        dropdown_options={@dropdown_options}
        navigator_items={@navigator_items}
      />
    </div>
    """
  end

  def render(%{view: :overview, active_tab: :quiz_scores} = assigns) do
    ~H"""
    <InstructorDashboardComponents.tabs tabs={
      overview_tabs(@section_slug, @preview_mode, @active_tab)
    } />

    <div class="container mx-auto">
      <.live_component
        id="quiz_scores_table"
        module={OliWeb.Components.Delivery.QuizScores}
        read_only={@read_only}
        params={@params}
        section={@section}
        view={@view}
        patch_url_type={:quiz_scores_instructor}
      />
    </div>
    """
  end

  def render(%{view: :overview, active_tab: :recommended_actions} = assigns) do
    ~H"""
    <InstructorDashboardComponents.tabs tabs={
      overview_tabs(@section_slug, @preview_mode, @active_tab)
    } />

    <div class="container mx-auto mb-10 p-6 bg-white dark:bg-gray-800 shadow-sm">
      <p :for={message <- @recommendation_messages} class="mb-4">{message}</p>
      <OliWeb.Components.Delivery.RecommendedActions.render
        read_only={@read_only}
        section_slug={@section_slug}
        has_scheduled_resources={@has_scheduled_resources}
        scoring_pending_activities_count={@scoring_pending_activities_count}
        approval_pending_posts_count={@approval_pending_posts_count}
        has_pending_updates={@has_pending_updates}
        has_due_soon_activities={@has_due_soon_activities}
      />
    </div>
    """
  end

  def render(%{view: :overview, active_tab: :course_content} = assigns) do
    ~H"""
    <InstructorDashboardComponents.tabs tabs={
      overview_tabs(@section_slug, @preview_mode, @active_tab)
    } />

    <div class="container mx-auto mb-10 bg-white dark:bg-gray-800 shadow-sm">
      <.live_component
        module={OliWeb.Components.Delivery.CourseContent}
        read_only={@read_only}
        page={@page}
        id="course_content_tab"
        ctx={assigns.ctx}
        hierarchy={assigns.hierarchy}
        current_position={assigns.current_position}
        current_level={assigns.current_level}
        breadcrumbs_tree={assigns.breadcrumbs_tree}
        current_level_nodes={assigns.current_level_nodes}
        section={assigns.section}
        is_instructor={true}
        preview_mode={@preview_mode}
      />
    </div>
    """
  end

  def render(
        %{view: :insights, active_tab: :content, params: %{container_id: _container_id}} = assigns
      ) do
    ~H"""
    <InstructorDashboardComponents.tabs tabs={
      insights_tabs(@section, @preview_mode, @active_tab, @read_only)
    } />

    <div class="container mx-auto">
      <.live_component
        id="container_details_table"
        module={OliWeb.Components.Delivery.Students}
        read_only={@read_only}
        title={@selected_container.title}
        tab_name={@active_tab}
        show_progress_csv_download={true}
        params={@params}
        ctx={@ctx}
        section={@section}
        view={@view}
        active_tab={@active_tab}
        students={@users}
        dropdown_options={@dropdown_options}
        navigator_items={@navigator_items}
      />
    </div>
    """
  end

  def render(%{view: :insights, active_tab: :content} = assigns) do
    ~H"""
    <InstructorDashboardComponents.tabs tabs={
      insights_tabs(@section, @preview_mode, @active_tab, @read_only)
    } />

    <div class="container mx-auto">
      <.live_component
        id="content_table"
        module={OliWeb.Components.Delivery.Content}
        read_only={@read_only}
        params={@params}
        section_slug={@section.slug}
        view={@view}
        active_tab={@active_tab}
        containers={@containers}
        patch_url_type={:instructor_dashboard}
      />
    </div>
    <HTMLComponents.view_example_student_progress_modal />
    """
  end

  def render(%{view: :insights, active_tab: :learning_objectives} = assigns) do
    ~H"""
    <InstructorDashboardComponents.tabs tabs={
      insights_tabs(@section, @preview_mode, @active_tab, @read_only)
    } />

    <div class="container mx-auto">
      <.live_component
        id={"objectives_table_#{@section_slug}"}
        module={OliWeb.Components.Delivery.LearningObjectives}
        read_only={@read_only}
        actor={Map.take(assigns, [:current_user, :current_author])}
        params={@params}
        view={@view}
        objectives_tab={@objectives_tab}
        section_slug={@section_slug}
        section_id={@section.id}
        section_title={@section.title}
        v25_migration={@section.v25_migration}
        patch_url_type={:instructor_dashboard}
        current_user={@current_user}
        confidence_supported?={Oli.Delivery.Proficiency.confidence_supported?(@section)}
      />
    </div>
    """
  end

  def render(%{view: :insights, active_tab: :scored_pages} = assigns) do
    ~H"""
    <InstructorDashboardComponents.tabs tabs={
      insights_tabs(@section, @preview_mode, @active_tab, @read_only)
    } />

    <div class="container mx-auto mb-10">
      <.live_component
        id="scored_pages_tab"
        module={OliWeb.Components.Delivery.Pages}
        read_only={@read_only}
        section={@section}
        params={@params}
        pages={@scored_pages}
        students={@students}
        scripts={@scripts}
        activity_types_map={@activity_types_map}
        list_lti_activities={@list_lti_activities}
        view={@view}
        active_tab={@active_tab}
        ctx={@ctx}
      />
    </div>
    """
  end

  def render(%{view: :insights, active_tab: :practice_pages} = assigns) do
    ~H"""
    <InstructorDashboardComponents.tabs tabs={
      insights_tabs(@section, @preview_mode, @active_tab, @read_only)
    } />

    <div class="container mx-auto mb-10">
      <.live_component
        id="practice_pages_tab"
        module={OliWeb.Components.Delivery.Pages}
        read_only={@read_only}
        section={@section}
        params={@params}
        pages={@practice_pages}
        students={@students}
        scripts={@scripts}
        activity_types_map={@activity_types_map}
        list_lti_activities={@list_lti_activities}
        view={@view}
        active_tab={@active_tab}
        ctx={@ctx}
      />
    </div>
    """
  end

  def render(%{view: :insights, active_tab: :surveys} = assigns) do
    ~H"""
    <InstructorDashboardComponents.tabs tabs={
      insights_tabs(@section, @preview_mode, @active_tab, @read_only)
    } />

    <div class="container mx-auto mb-10">
      <.live_component
        id="surveys_tab"
        module={OliWeb.Components.Delivery.Surveys}
        read_only={@read_only}
        section={@section}
        params={@params}
        assessments={@surveys}
        students={@students}
        scripts={@scripts}
        activity_types_map={@activity_types_map}
        view={@view}
        ctx={@ctx}
      />
    </div>
    """
  end

  def render(%{view: :insights, active_tab: :analytics} = assigns) do
    ~H"""
    <InstructorDashboardComponents.tabs tabs={
      insights_tabs(@section, @preview_mode, @active_tab, @read_only)
    } />

    <.live_component
      id="section_analytics"
      module={OliWeb.Components.Delivery.InstructorDashboard.SectionAnalytics}
      section={@section}
      selected_analytics_category={@selected_analytics_category}
      comprehensive_section_analytics={@comprehensive_section_analytics}
      section_analytics_load_state={@section_analytics_load_state}
      analytics_data={@analytics_data}
      analytics_spec={@analytics_spec}
    />
    """
  end

  def render(%{view: :insights, active_tab: :dashboard} = assigns) do
    ~H"""
    <InstructorDashboardComponents.tabs tabs={
      insights_tabs(@section, @preview_mode, @active_tab, @read_only)
    } />

    <.live_component
      module={Shell}
      id="learning_dashboard"
      containers={@dashboard_navigator_items}
      ctx={@ctx}
      current_author={@current_author}
      current_user={@current_user}
      dashboard={@dashboard}
      dashboard_scope={@dashboard_scope}
      dashboard_visible_sections={@dashboard_visible_sections}
      params={@params}
      progress_tile_state={@progress_tile_state}
      section={@section}
      assessments_tile_state={@assessments_tile_state}
      student_support_tile_state={@student_support_tile_state}
      show_student_support_parameters_modal={
        Map.get(assigns, :show_student_support_parameters_modal, false)
      }
      student_support_parameters_draft={Map.get(assigns, :student_support_parameters_draft)}
      student_support_parameters_error={Map.get(assigns, :student_support_parameters_error)}
      student_support_parameters_changeset={Map.get(assigns, :student_support_parameters_changeset)}
      summary_tile_state={@summary_tile_state}
    />
    """
  end

  def render(%{view: :discussions} = assigns) do
    ~H"""
    <div class="container mx-auto">
      <.live_component
        id="discussion_activity_table"
        module={OliWeb.Components.Delivery.DiscussionActivity}
        read_only={@read_only}
        ctx={@ctx}
        params={@params}
        section={@section}
        actor={@audit_actor}
      />
    </div>
    """
  end

  def render(assigns) do
    ~H"""
    <Components.Common.not_found />
    """
  end

  defp get_dropdown_options(section, active_tab) do
    membership =
      case active_tab do
        "students" ->
          [
            %{value: :enrolled, label: gettext("Active")},
            %{value: :unenrolled, label: gettext("Unenrolled")},
            %{value: :all, label: gettext("All")}
          ]

        _ ->
          [%{value: :enrolled, label: gettext("Enrolled")}]
      end

    payment =
      if section.requires_payment do
        [
          %{value: :paid, label: gettext("Paid")},
          %{value: :not_paid, label: gettext("Not Paid")},
          %{value: :grace_period, label: gettext("Grace Period")}
        ]
      else
        []
      end

    membership ++
      [%{value: :suspended, label: gettext("Suspended")}] ++
      payment ++
      [
        %{value: :non_students, label: gettext("Non-Students")},
        %{value: :pending_confirmation, label: gettext("Pending Confirmation")},
        %{value: :rejected, label: gettext("Invitation Rejected")}
      ]
  end

  defp async_calculate_proficiency(section) do
    pid = self()

    Task.async(fn ->
      contained_pages = Oli.Delivery.Sections.get_contained_pages(section)
      proficiency_per_container = Metrics.proficiency_per_container(section, contained_pages)

      send(pid, {:proficiency, proficiency_per_container})
    end)
  end

  defp maybe_load_analytics_data(socket) do
    case {socket.assigns[:selected_analytics_category],
          socket.assigns[:section_analytics_load_state]} do
      {nil, _} ->
        socket

      {_, state} when state != :loaded ->
        socket

      {category, :loaded} ->
        pid = self()

        Task.async(fn ->
          {data, spec} = get_analytics_data_and_spec(category, socket.assigns.section.id)
          send(pid, {:analytics_data_loaded, category, data, spec})
        end)

        socket
    end
  end

  defp get_analytics_data_and_spec(category, section_id) do
    # For engagement analytics, use default filters for initial load
    case category do
      "engagement" ->
        # Get resource title map for engagement analytics
        resource_title_map =
          OliWeb.Components.Delivery.InstructorDashboard.SectionAnalytics.load_resource_title_map(
            section_id
          )

        # Get section to determine default date range
        section = Oli.Delivery.Sections.get_section!(section_id)
        # Use section dates as default filters, fallback to relative dates if not set
        start_date =
          case section.start_date do
            nil -> Date.add(Date.utc_today(), -30) |> Date.to_string()
            start_date -> DateTime.to_date(start_date) |> Date.to_string()
          end

        end_date =
          case section.end_date do
            nil -> Date.utc_today() |> Date.to_string()
            end_date -> DateTime.to_date(end_date) |> Date.to_string()
          end

        Logger.info("=== PARENT LIVEVIEW FILTER DEFAULTS ===")
        Logger.info("Section ID: #{section_id}")
        Logger.info("Section start_date: #{inspect(section.start_date)}")
        Logger.info("Section end_date: #{inspect(section.end_date)}")
        Logger.info("Calculated start_date: #{start_date}")
        Logger.info("Calculated end_date: #{end_date}")
        Logger.info("=== END PARENT LIVEVIEW FILTER DEFAULTS ===")
        max_pages = 25

        OliWeb.Components.Delivery.InstructorDashboard.SectionAnalytics.get_engagement_analytics_with_filters(
          section_id,
          start_date,
          end_date,
          max_pages,
          resource_title_map
        )

      _ ->
        # Delegate to the component's analytics functions for other categories
        OliWeb.Components.Delivery.InstructorDashboard.SectionAnalytics.get_analytics_data_and_spec(
          category,
          section_id
        )
    end
  end

  defp maybe_get_tab_from_params(tab, default) do
    # if the user manually changed the url and entered an invalid tab
    # we prevent the app from crashing by returning the default tab
    try do
      String.to_existing_atom(tab)
    rescue
      _e -> default
    end
  end

  @impl Phoenix.LiveView
  def handle_info({:practice_activities, results}, socket) do
    {:noreply, assign(socket, practice_activities: results)}
  end

  @impl Phoenix.LiveView
  def handle_info({:pages, :practice, results}, socket) do
    {:noreply, assign(socket, practice_pages: results)}
  end

  @impl Phoenix.LiveView
  def handle_info({:pages, :scored, results}, socket) do
    {:noreply, assign(socket, scored_pages: results)}
  end

  @impl Phoenix.LiveView
  def handle_info({:surveys, results}, socket) do
    {:noreply, assign(socket, surveys: results)}
  end

  @impl Phoenix.LiveView
  def handle_info({:proficiency, proficiency_per_container}, socket) do
    case Map.get(socket.assigns, :containers) do
      nil ->
        {:noreply, socket}

      {total, containers} ->
        containers_with_metrics =
          Enum.map(containers, fn container ->
            Map.merge(container, %{
              student_proficiency:
                if(total > 0,
                  do: Map.get(proficiency_per_container, container.id, "Not enough data"),
                  else: container.student_proficiency
                )
            })
          end)

        {:noreply, assign(socket, containers: {total, containers_with_metrics})}
    end
  end

  def handle_info({:put_flash, type, message}, socket) do
    {:noreply, put_flash(socket, type, message)}
  end

  def handle_info({:redirect_with_warning, message}, socket) do
    {:noreply,
     redirect(
       socket |> put_flash(:info, message),
       to:
         ~p"/sections/#{socket.assigns.section_slug}/instructor_dashboard/#{socket.assigns.view}/#{socket.assigns.active_tab}"
     )}
  end

  def handle_info(
        {:selected_card_pages, value, view},
        socket
      ) do
    params = Map.merge(socket.assigns.params, %{"selected_card_value" => value})

    {:noreply,
     push_patch(socket,
       to:
         ~p"/sections/#{socket.assigns.section.slug}/instructor_dashboard/insights/#{Atom.to_string(view)}?#{params}"
     )}
  end

  def handle_info(
        {:selected_activity_card, value, view},
        socket
      ) do
    params =
      Map.merge(socket.assigns.params, %{"selected_activity_card_value" => value})
      |> Map.drop(["selected_activity"])

    {:noreply,
     push_patch(socket,
       to:
         ~p"/sections/#{socket.assigns.section.slug}/instructor_dashboard/insights/#{Atom.to_string(view)}?#{params}"
     )}
  end

  def handle_info(
        {:selected_card_containers, value},
        socket
      ) do
    params = Map.merge(socket.assigns.params, %{"selected_card_value" => value})

    {:noreply,
     push_patch(socket,
       to:
         ~p"/sections/#{socket.assigns.section.slug}/instructor_dashboard/insights/content?#{params}"
     )}
  end

  def handle_info(
        {:selected_card_students, {value, container_id, :insights = _view}},
        socket
      ) do
    params =
      Map.merge(socket.assigns.params, %{
        "selected_card_value" => value,
        "container_id" => container_id,
        "offset" => 0
      })

    {:noreply,
     push_patch(socket,
       to:
         ~p"/sections/#{socket.assigns.section.slug}/instructor_dashboard/insights/content?#{params}"
     )}
  end

  def handle_info(
        {:selected_card_students, {value, _container_id, :overview = _view}},
        socket
      ) do
    params =
      Map.merge(socket.assigns.params, %{
        "selected_card_value" => value,
        "offset" => 0
      })

    {:noreply,
     push_patch(socket,
       to:
         ~p"/sections/#{socket.assigns.section.slug}/instructor_dashboard/overview/students?#{params}"
     )}
  end

  @impl Phoenix.LiveView
  def handle_info({:flash_message, {type, message}}, socket) when type in [:error, :info] do
    {:noreply, put_flash(socket, type, message)}
  end

  def handle_info({:show_email_modal, caller_assigns}, socket) do
    # Only send update if the Students component is currently rendered
    case {socket.assigns.view, socket.assigns.active_tab} do
      {:overview, :students} ->
        send_update(OliWeb.Components.Delivery.Students,
          id: "students_table",
          show_email_modal: true
        )

      {:insights, :content} ->
        send_update(OliWeb.Components.Delivery.Students,
          id: "container_details_table",
          show_email_modal: true
        )

      {:insights, :learning_objectives} ->
        # The modal is rendered by LearningObjectives (a sibling of the objectives table),
        # not the in-row expanded-objective student table, so it overlays the page correctly.
        send_update(OliWeb.Components.Delivery.LearningObjectives,
          id: "objectives_table_#{socket.assigns.section_slug}",
          email_modal_payload: caller_assigns.email_modal_payload
        )

      {:insights, :dashboard} ->
        send_update(
          OliWeb.Components.Delivery.InstructorDashboard.IntelligentDashboard.Tiles.StudentSupportTile,
          id: caller_assigns.email_handler_id || "student_support_tile",
          show_email_modal: true
        )

      _ ->
        :ok
    end

    {:noreply, socket}
  end

  def handle_info({:hide_email_modal, email_handler_id}, socket) do
    # Only send update if the Students component is currently rendered
    case {socket.assigns.view, socket.assigns.active_tab} do
      {:overview, :students} ->
        send_update(OliWeb.Components.Delivery.Students,
          id: email_handler_id || "students_table",
          show_email_modal: false
        )

      {:insights, :content} ->
        send_update(OliWeb.Components.Delivery.Students,
          id: email_handler_id || "container_details_table",
          show_email_modal: false
        )

      {:insights, :learning_objectives} ->
        send_update(OliWeb.Components.Delivery.LearningObjectives,
          id: "objectives_table_#{socket.assigns.section_slug}",
          email_modal_payload: nil
        )

      {:insights, :dashboard} ->
        send_update(
          OliWeb.Components.Delivery.InstructorDashboard.IntelligentDashboard.Tiles.StudentSupportTile,
          id: email_handler_id || "student_support_tile",
          show_email_modal: false
        )

        send_update(
          OliWeb.Components.Delivery.InstructorDashboard.IntelligentDashboard.Tiles.AssessmentsTile,
          id: email_handler_id || "assessments_tile",
          show_email_modal: false
        )

      _ ->
        :ok
    end

    {:noreply, socket}
  end

  def handle_info(
        {:generate_draft, component_id, previous_request_id, request_id, email_context},
        socket
      ) do
    # Cancel a superseded generation first — a new {:draft, id, request_id} key does NOT
    # auto-cancel the previous {:draft, id, previous_request_id} task (LiveView stores async by
    # key). The result is keyed by request_id so the modal can drop anything but the current one.
    socket = cancel_draft_async(socket, component_id, previous_request_id)

    if email_context do
      # `start_async` runs the GenAI draft under LiveView supervision: auto-cancelled when this
      # LiveView terminates (navigate-away), and a task crash is delivered to `handle_async/3` as
      # `{:exit, reason}` instead of taking down the dashboard.
      {:noreply,
       start_async(socket, {:draft, component_id, request_id}, fn ->
         Oli.InstructorDashboard.Email.generate_draft(email_context)
       end)}
    else
      DraftEmailModal.deliver_draft_result(component_id, request_id, {:error, :no_context})
      {:noreply, socket}
    end
  end

  # Modal closed: cancel the in-flight draft for that request id (no-op if none / already done).
  # The modal also clears its current request id on close, so even a result that completed just
  # before this cancel is dropped on arrival (it no longer matches).
  def handle_info({:cancel_draft, component_id, request_id}, socket) do
    {:noreply, cancel_draft_async(socket, component_id, request_id)}
  end

  # Linked `Task.async` helpers in this LiveView deliver their results via explicit
  # tagged `send/2`; their `{ref, result}` completion replies are inert and discarded
  # (draft generation now runs through `start_async`/`handle_async`).
  def handle_info({ref, _result}, socket) when is_reference(ref) do
    {:noreply, socket}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, socket) do
    IntelligentDashboardTab.handle_summary_recommendation_task_down(socket, ref, reason)
  end

  def handle_info({:analytics_data_loaded, category, data, spec}, socket) do
    if socket.assigns.selected_analytics_category == category do
      {:noreply,
       assign(socket,
         analytics_data: data,
         analytics_spec: spec
       )}
    else
      {:noreply, socket}
    end
  end

  @impl Phoenix.LiveView
  def handle_info({:select_analytics_category, category}, socket) do
    # Navigate to the section analytics page with the selected category
    {:noreply,
     push_patch(socket,
       to:
         ~p"/sections/#{socket.assigns.section.slug}/instructor_dashboard/insights/analytics?analytics_category=#{category}"
     )}
  end

  @impl Phoenix.LiveView
  def handle_info(
        {OliWeb.Components.Delivery.LearningObjectives.ExpandedObjectiveView, component_id,
         loaded_data},
        socket
      ) do
    # Forward the async loaded data to the component
    Phoenix.LiveView.send_update(
      OliWeb.Components.Delivery.LearningObjectives.ExpandedObjectiveView,
      id: component_id,
      loaded_data: loaded_data
    )

    {:noreply, socket}
  end

  @impl Phoenix.LiveView
  def handle_info({:dashboard_request_timeout, request_token}, socket) do
    IntelligentDashboardTab.handle_dashboard_request_timeout(socket, request_token)
  end

  @impl Phoenix.LiveView
  def handle_info(
        {:summary_recommendation_regenerate_completed, scope_selector, recommendation_id, result},
        socket
      ) do
    IntelligentDashboardTab.handle_summary_recommendation_regenerate_completed(
      socket,
      scope_selector,
      recommendation_id,
      result
    )
  end

  @impl Phoenix.LiveView
  def handle_info(
        {:summary_recommendation_sentiment_completed, scope_selector, recommendation_id,
         sentiment, result},
        socket
      ) do
    IntelligentDashboardTab.handle_summary_recommendation_sentiment_completed(
      socket,
      scope_selector,
      recommendation_id,
      sentiment,
      result
    )
  end

  @impl Phoenix.LiveView
  def handle_info(
        {:summary_recommendation_additional_feedback_completed, scope_selector, recommendation_id,
         result},
        socket
      ) do
    IntelligentDashboardTab.handle_summary_recommendation_additional_feedback_completed(
      socket,
      scope_selector,
      recommendation_id,
      result
    )
  end

  @impl Phoenix.LiveView
  def handle_info(
        {:dashboard_runtime_oracle_result, request_token, context, oracle_key, oracle_result},
        socket
      ) do
    IntelligentDashboardTab.handle_dashboard_runtime_oracle_result(
      socket,
      request_token,
      context,
      oracle_key,
      oracle_result
    )
  end

  @impl Phoenix.LiveView
  def handle_info({:dashboard_runtime_stream_complete, task_pid, completion_ref}, socket) do
    IntelligentDashboardTab.acknowledge_dashboard_runtime_stream(
      socket,
      task_pid,
      completion_ref
    )
  end

  @impl Phoenix.LiveView
  def handle_info(
        {:dashboard_summary_recommendation_trigger, request_token, scope_selector, oracle_context,
         snapshot},
        socket
      ) do
    IntelligentDashboardTab.handle_dashboard_summary_recommendation_trigger(
      socket,
      request_token,
      scope_selector,
      oracle_context,
      snapshot
    )
  end

  @impl Phoenix.LiveView
  def handle_info(
        {:dashboard_summary_recommendation_result, request_token, scope_selector, result},
        socket
      ) do
    IntelligentDashboardTab.handle_dashboard_summary_recommendation_result(
      socket,
      request_token,
      scope_selector,
      result
    )
  end

  @impl Phoenix.LiveView
  def handle_info(
        {:instructor_dashboard_recommendation, :generating_started, section_id, scope_selector,
         recommendation},
        socket
      ) do
    IntelligentDashboardTab.handle_remote_recommendation_generating(
      socket,
      section_id,
      scope_selector,
      recommendation
    )
  end

  @impl Phoenix.LiveView
  def handle_info(
        {:instructor_dashboard_recommendation, :updated, section_id, scope_selector,
         recommendation},
        socket
      ) do
    IntelligentDashboardTab.handle_remote_recommendation_updated(
      socket,
      section_id,
      scope_selector,
      recommendation
    )
  end

  def handle_info(_any, socket) do
    {:noreply, socket}
  end

  @impl Phoenix.LiveView
  def handle_async({:dashboard_runtime, oracle_keys, _ref}, result, socket) do
    IntelligentDashboardTab.handle_dashboard_runtime_async(socket, oracle_keys, result)
  end

  # Intentional cancellation (modal close / superseded generation). Not a failure — deliver
  # nothing. Must precede the generic {:exit, reason} clause, which would surface it as an error.
  def handle_async({:draft, _component_id, _request_id}, {:exit, {:shutdown, :cancel}}, socket) do
    {:noreply, socket}
  end

  def handle_async({:draft, component_id, request_id}, {:ok, result}, socket) do
    DraftEmailModal.deliver_draft_result(component_id, request_id, result)
    {:noreply, socket}
  end

  def handle_async({:draft, component_id, request_id}, {:exit, reason}, socket) do
    DraftEmailModal.deliver_draft_result(component_id, request_id, {:error, reason})
    {:noreply, socket}
  end

  defp cancel_draft_async(socket, _component_id, nil), do: socket

  defp cancel_draft_async(socket, component_id, request_id),
    do: cancel_async(socket, {:draft, component_id, request_id})

  @impl Phoenix.LiveView
  def handle_event(
        "dashboard_section_toggled",
        %{"section_id" => section_id, "expanded" => expanded},
        socket
      ) do
    expanded? = expanded in [true, "true"]

    case IntelligentDashboardTab.handle_section_toggled(socket, section_id, expanded?) do
      {:ok, socket} ->
        {:noreply, socket}

      {:error, :save_failed, socket} ->
        {:noreply, put_flash(socket, :error, "Could not save dashboard layout.")}

      {:error, :unknown_section, socket} ->
        {:noreply, socket}
    end
  end

  def handle_event("dashboard_sections_reordered", %{"section_ids" => section_ids}, socket)
      when is_list(section_ids) do
    case IntelligentDashboardTab.handle_sections_reordered(socket, section_ids) do
      {:ok, socket} ->
        {:noreply, socket}

      {:error, :save_failed, socket} ->
        {:noreply, put_flash(socket, :error, "Could not save dashboard layout.")}

      {:error, :invalid_order, socket} ->
        {:noreply, put_flash(socket, :error, "Invalid dashboard section order.")}
    end
  end

  def handle_event(
        "dashboard_section_resized",
        %{"section_id" => section_id, "split" => split},
        socket
      ) do
    case parse_dashboard_section_split(split) do
      {:ok, split} ->
        case IntelligentDashboardTab.handle_section_resized(socket, section_id, split) do
          {:ok, socket} ->
            {:noreply, socket}

          {:error, :save_failed, socket} ->
            {:noreply, put_flash(socket, :error, "Could not save dashboard layout.")}

          {:error, :invalid_resize, socket} ->
            {:noreply, put_flash(socket, :error, "Invalid dashboard tile resize.")}
        end

      :error ->
        {:noreply, put_flash(socket, :error, "Invalid dashboard tile resize.")}
    end
  end

  def handle_event("student_support_bucket_selected", %{"bucket_id" => bucket_id}, socket) do
    {:noreply,
     push_patch(socket,
       to:
         IntelligentDashboardTab.student_support_path(socket, %{
           bucket: bucket_id,
           page: 1
         })
     )}
  end

  def handle_event("student_support_activity_filter_selected", %{"filter" => filter}, socket) do
    {:noreply,
     push_patch(socket,
       to:
         IntelligentDashboardTab.student_support_path(socket, %{
           filter: filter,
           page: 1
         })
     )}
  end

  def handle_event("student_support_search_changed", %{"value" => value}, socket) do
    {:noreply,
     push_patch(socket,
       to:
         IntelligentDashboardTab.student_support_path(socket, %{
           q: value,
           page: 1
         })
     )}
  end

  def handle_event("student_support_load_more", _params, socket) do
    current_page =
      socket.assigns
      |> Map.get(:student_support_tile_state, %{})
      |> Map.get(:page, 1)

    {:noreply,
     push_patch(socket,
       to: IntelligentDashboardTab.student_support_path(socket, %{page: current_page + 1})
     )}
  end

  def handle_event("student_support_parameters_opened", _params, socket) do
    {:ok, socket} = IntelligentDashboardTab.handle_student_support_parameters_opened(socket)
    {:noreply, socket}
  end

  def handle_event("student_support_parameters_cancelled", _params, socket) do
    {:ok, socket} = IntelligentDashboardTab.handle_student_support_parameters_cancelled(socket)
    {:noreply, socket}
  end

  def handle_event("student_support_parameters_saved", params, socket) do
    case IntelligentDashboardTab.handle_student_support_parameters_saved(socket, params) do
      {:ok, socket} ->
        {:noreply, put_flash(socket, :info, "Student support parameters saved.")}

      {:error, :save_failed, socket} ->
        {:noreply, put_flash(socket, :error, "Could not save student support parameters.")}

      {:error, :reprojection_failed, socket} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Student support parameters were saved, but the tile could not be refreshed."
         )}
    end
  end

  def handle_event("summary_recommendation_regenerate", _params, socket) do
    case IntelligentDashboardTab.handle_summary_recommendation_regenerate(socket) do
      {:ok, socket} ->
        {:noreply, socket}

      {:error, _reason, socket} ->
        {:noreply,
         update(socket, :dashboard, fn current ->
           current = current || %{}
           Map.put(current, :summary_status, "Unable to regenerate recommendation")
         end)}
    end
  end

  def handle_event("assessment_row_toggled", %{"assessment_id" => assessment_id}, socket) do
    current_expanded_assessment_id =
      socket.assigns
      |> Map.get(:assessments_tile_state, %{})
      |> Map.get(:expanded_assessment_id)

    expanded_assessment_id =
      case Integer.parse(assessment_id) do
        {parsed_id, ""} when current_expanded_assessment_id == parsed_id -> nil
        {parsed_id, ""} -> parsed_id
        _ -> current_expanded_assessment_id
      end

    {:noreply,
     push_patch(socket,
       to:
         IntelligentDashboardTab.assessments_path(socket, %{
           expanded: expanded_assessment_id
         })
     )}
  end

  def handle_event(
        "summary_recommendation_regenerate_requested",
        %{"recommendation_id" => recommendation_id},
        socket
      ) do
    case IntelligentDashboardTab.handle_summary_recommendation_regenerate_requested(
           socket,
           recommendation_id
         ) do
      {:ok, socket} ->
        {:noreply, socket}

      {:error, :not_allowed, socket} ->
        {:noreply,
         put_flash(socket, :error, "You are not allowed to regenerate this recommendation.")}

      {:error, _reason, socket} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Something went wrong while regenerating the recommendation. Please try again."
         )}
    end
  end

  def handle_event(
        "summary_recommendation_sentiment_submitted",
        %{"recommendation_id" => recommendation_id, "sentiment" => sentiment},
        socket
      ) do
    case IntelligentDashboardTab.handle_summary_recommendation_sentiment_submitted(
           socket,
           recommendation_id,
           sentiment
         ) do
      {:ok, socket} ->
        {:noreply, socket}

      {:error, :not_allowed, socket} ->
        {:noreply, socket}

      {:error, _reason, socket} ->
        {:noreply, socket}
    end
  end

  def handle_event(
        "summary_recommendation_additional_feedback_opened",
        %{"recommendation_id" => recommendation_id},
        socket
      ) do
    case IntelligentDashboardTab.handle_summary_recommendation_additional_feedback_opened(
           socket,
           recommendation_id
         ) do
      {:ok, socket} -> {:noreply, socket}
      {:error, _reason, socket} -> {:noreply, socket}
    end
  end

  def handle_event("summary_recommendation_additional_feedback_changed", params, socket) do
    {:ok, socket} =
      IntelligentDashboardTab.handle_summary_recommendation_additional_feedback_changed(
        socket,
        params
      )

    {:noreply, socket}
  end

  def handle_event("summary_recommendation_additional_feedback_cancelled", _params, socket) do
    {:ok, socket} =
      IntelligentDashboardTab.handle_summary_recommendation_additional_feedback_cancelled(socket)

    {:noreply, socket}
  end

  def handle_event(
        "summary_recommendation_additional_feedback_submitted",
        %{"recommendation_id" => recommendation_id},
        socket
      ) do
    case IntelligentDashboardTab.handle_summary_recommendation_additional_feedback_submitted(
           socket,
           recommendation_id
         ) do
      {:ok, socket} -> {:noreply, socket}
      {:error, _reason, socket} -> {:noreply, socket}
    end
  end

  def handle_event(event, params, socket) do
    Logger.warning(
      "Unhandled event in InstructorDashboardLive: #{inspect(event)}, #{inspect(params)}"
    )

    {:noreply, socket}
  end

  defp parse_dashboard_section_split(split) when is_integer(split), do: {:ok, split}

  defp parse_dashboard_section_split(split) when is_binary(split) do
    case Integer.parse(split) do
      {parsed, ""} -> {:ok, parsed}
      _ -> :error
    end
  end

  defp parse_dashboard_section_split(_split), do: :error
end
