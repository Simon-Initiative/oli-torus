defmodule OliWeb.Delivery.Student.LessonLive do
  use OliWeb, :live_view
  use Appsignal.Instrumentation.Decorators

  import OliWeb.Delivery.Student.Utils,
    only: [
      page_header: 1,
      scripts: 1,
      references: 1,
      reset_attempts_button: 1,
      go_to_course_button: 1,
      required_survey_status: 1,
      emit_page_viewed_event: 1
    ]

  alias OliWeb.Components.SecureAssessment
  alias Oli.Accounts
  alias Oli.Accounts.User
  alias Oli.Delivery.Attempts.PageLifecycle
  alias Oli.Delivery.Attempts.PageLifecycle.Broadcaster
  alias Oli.Delivery.Attempts.PageLifecycle.FinalizationSummary
  alias Oli.Delivery.Attempts.Core
  alias Oli.Delivery.Experiments.PageDecisions
  alias Oli.Publishing.DeliveryResolver, as: Resolver
  alias Oli.Auditing.Context
  alias Oli.Resources.PageContent
  alias Oli.Resources.Collaboration
  alias Oli.Resources.Collaboration.CollabSpaceConfig
  alias Oli.Resources.Collaboration.Post
  alias OliWeb.Delivery.Instructor.PreviewReturn
  alias OliWeb.Delivery.Student.Utils
  alias OliWeb.Delivery.Student.Lesson.Annotations
  alias OliWeb.Delivery.Student.Lesson.Components.OutlineComponent
  alias Oli.Delivery.{Hierarchy, Metrics, Sections, Settings}
  alias Oli.Delivery.Sections.SectionResourceDepot
  alias OliWeb.Delivery.Student.Lesson.Components.OneAtATimeQuestion
  alias OliWeb.Icons

  require Logger
  import OliWeb.ViewHelpers, only: [is_section_instructor_or_admin?: 2]

  on_mount {OliWeb.LiveSessionPlugs.InitPage, :init_context_state}
  on_mount {OliWeb.LiveSessionPlugs.InitPage, :previous_next_index}

  # this is an optimization to reduce the memory footprint of the liveview process
  @required_keys_per_assign %{
    section:
      {[
         :id,
         :slug,
         :title,
         :brand,
         :display_curriculum_item_numbering,
         :unnumbered_unit_ids,
         :lti_1p3_deployment,
         :customizations,
         :open_and_free,
         :required_survey_resource_id,
         :root_section_resource_id,
         :assistant_enabled
       ], %Sections.Section{}},
    current_user: {[:id, :name, :email, :sub], %User{}}
  }

  @default_selected_view :gallery
  @survey_completion_retry_delays [500, 1_500, 3_500, 7_500, 15_000, 30_000, 60_000]

  @decorate transaction_event()
  def mount(params, _session, %{assigns: %{view: :practice_page}} = socket) do
    socket = assign_assistant_available(socket)

    # when updating to Liveview 0.20 we should replace this with assign_async/3
    # https://hexdocs.pm/phoenix_live_view/Phoenix.LiveView.html#assign_async/3
    if connected?(socket) do
      thin_hierarchy = get_thin_hierarchy(socket.assigns.section)

      %{current_user: current_user, section: section, page_context: page_context} = socket.assigns
      instructor_view = socket.assigns[:instructor_view] == true

      async_load_annotations(
        section,
        page_context.page.resource_id,
        current_user,
        page_context.collab_space_config,
        if(instructor_view, do: :public, else: :private),
        nil
      )

      send(self(), :gc)

      socket =
        socket
        |> assign_experiment_decisions()
        |> emit_page_viewed_event()
        |> assign_html_and_scripts()
        |> annotations_assigns(page_context.collab_space_config, instructor_view)
        |> assign(
          active_sidebar_panel:
            if(
              not SecureAssessment.restrict_navigation?(socket.assigns[:user_session]) and
                Accounts.get_user_preference(
                  current_user.id,
                  :page_outline_panel_active?,
                  false
                ),
              do: :outline,
              else: nil
            ),
          selected_view: get_selected_view(params),
          page_resource_id: page_context.page.resource_id
        )
        |> assign_objectives()
        |> slim_assigns()

      possibly_fire_page_trigger(section, page_context.page)

      script_sources =
        Enum.map(socket.assigns.scripts, fn script -> "/js/#{script}" end)

      {:ok, push_event(socket, "load_survey_scripts", %{script_sources: script_sources}),
       temporary_assigns: [hierarchy: thin_hierarchy]}

      # These temp assigns were disabled in MER-3672
      #  temporary_assigns: [scripts: [], html: [], page_context: %{}]}
    else
      {:ok, socket}
    end
  end

  def mount(
        _params,
        _session,
        %{assigns: %{view: :graded_page}} =
          socket
      ) do
    socket = assign_assistant_available(socket)
    %{page_context: page_context, section: section} = socket.assigns

    if connected?(socket) do
      send(self(), :gc)
      resource_attempt = hd(page_context.resource_attempts)

      effective_end_time =
        Settings.determine_effective_deadline(resource_attempt, page_context.effective_settings)
        |> to_epoch()

      auto_submit = page_context.effective_settings.late_submit == :disallow
      batch_scoring = page_context.effective_settings.batch_scoring
      single_embedded_page = single_embedded_page?(page_context)
      auto_finalize_single_embedded = auto_finalize_single_embedded?(page_context)

      now = DateTime.utc_now() |> to_epoch

      attempt_expired_auto_submit =
        with true <- now > effective_end_time,
             true <- auto_submit,
             false <- page_context.review_mode do
          true
        else
          _ ->
            false
        end

      Oli.Delivery.ScoreAsYouGoNotifications.subscribe(resource_attempt.id)

      if single_embedded_page do
        Broadcaster.subscribe_to_page_attempt_finalized(resource_attempt.attempt_guid)

        case Core.get_resource_attempt_lifecycle_state(resource_attempt.attempt_guid) do
          lifecycle_state when lifecycle_state not in [:active, nil] ->
            send(self(), {:page_attempt_finalized, resource_attempt.attempt_guid})

          _ ->
            :ok
        end
      end

      # Get the latest ResourceAccess for this resource to get the current out_of value
      resource_access =
        Core.get_resource_access(
          page_context.page.resource_id,
          section.slug,
          page_context.user.id
        )

      current_out_of =
        if resource_access, do: resource_access.out_of, else: resource_attempt.out_of

      socket =
        socket
        |> assign_experiment_decisions()
        |> emit_page_viewed_event()
        |> assign_html_and_scripts()
        |> assign_objectives()
        |> maybe_assign_questions(page_context.effective_settings.assessment_mode)
        |> assign(
          revision_slug: page_context.page.slug,
          attempt_guid: hd(page_context.resource_attempts).attempt_guid,
          effective_end_time: effective_end_time,
          auto_submit: auto_submit,
          batch_scoring: batch_scoring,
          auto_finalize_single_embedded: auto_finalize_single_embedded,
          time_limit: page_context.effective_settings.time_limit,
          grace_period: page_context.effective_settings.grace_period,
          attempt_start_time: resource_attempt.inserted_at |> to_epoch,
          review_mode: page_context.review_mode,
          current_score: resource_attempt.score,
          current_out_of: current_out_of,
          effective_settings: page_context.effective_settings,
          sayg_saved_work_notice: sayg_saved_work_notice(page_context.effective_settings)
        )
        |> slim_assigns()
        |> assign(attempt_expired_auto_submit: attempt_expired_auto_submit)

      script_sources =
        Enum.map(socket.assigns.scripts, fn script -> "/js/#{script}" end)

      {:ok,
       push_event(socket, "load_survey_scripts", %{
         script_sources: script_sources
       })}

      # These temp assigns were disabled in MER-3672
      #  , temporary_assigns: [scripts: [], html: [], page_context: %{}]}
    else
      {:ok, socket}
    end
  end

  def mount(
        _params,
        _session,
        %{assigns: %{view: :adaptive_chromeless}} =
          socket
      ) do
    socket = assign_assistant_available(socket)

    if connected?(socket) do
      send(self(), :gc)

      %{page_context: page_context} = socket.assigns

      # Check if attempt has expired and should be finalized
      attempt_expired_auto_submit = check_attempt_expired_auto_submit(page_context)

      socket =
        socket
        |> assign_experiment_decisions()
        |> emit_page_viewed_event()
        |> assign_scripts()
        |> slim_assigns()
        |> assign(attempt_expired_auto_submit: attempt_expired_auto_submit)

      authoring_scripts =
        Enum.map(socket.assigns.activity_types, fn at -> at.authoring_script end)

      script_sources =
        Enum.map(
          socket.assigns.scripts ++
            socket.assigns.part_scripts ++ ["delivery.js"] ++ authoring_scripts,
          fn script ->
            "/js/#{script}"
          end
        )

      {:ok, push_event(socket, "load_survey_scripts", %{script_sources: script_sources}),
       layout: false}

      # These temp assigns were disabled in MER-3672
      #  , temporary_assigns: [scripts: [], page_context: %{}]}
    else
      {:ok, socket}
    end
  end

  def mount(
        params,
        _session,
        %{assigns: %{view: :adaptive_with_chrome}} = socket
      ) do
    socket = assign_assistant_available(socket)

    if connected?(socket) do
      send(self(), :gc)
      %{page_context: page_context} = socket.assigns
      is_graded = page_context.page.graded

      # Check if attempt has expired and should be finalized
      attempt_expired_auto_submit = check_attempt_expired_auto_submit(page_context)

      socket =
        socket
        |> assign_experiment_decisions()
        |> emit_page_viewed_event()
        |> assign_scripts()
        |> assign(is_graded: is_graded)
        |> maybe_sidebar_panel_assigns(params, is_graded)
        |> slim_assigns()
        |> assign(attempt_expired_auto_submit: attempt_expired_auto_submit)

      script_sources =
        Enum.map(socket.assigns.scripts, fn script -> "/js/#{script}" end)

      if is_graded do
        {:ok, push_event(socket, "load_survey_scripts", %{script_sources: script_sources})}
      else
        thin_hierarchy = get_thin_hierarchy(socket.assigns.section)

        {:ok, push_event(socket, "load_survey_scripts", %{script_sources: script_sources}),
         temporary_assigns: [hierarchy: thin_hierarchy]}
      end
    else
      {:ok, socket}
    end
  end

  def mount(_params, _session, socket) do
    {:ok, assign(socket, assistant_available?: false)}
  end

  defp format_score(nil), do: "--"
  defp format_score(v), do: Utils.parse_score(v)

  defp sayg_saved_work_notice(%{batch_scoring: false, end_date: end_date})
       when is_nil(end_date) do
    "Your work has been saved. You can resume the assignment anytime."
  end

  defp sayg_saved_work_notice(%{
         batch_scoring: false,
         scheduling_type: :read_by,
         end_date: _end_date
       }) do
    "Your work has been saved. You can resume the assignment anytime before the read by date."
  end

  defp sayg_saved_work_notice(%{batch_scoring: false}) do
    "Your work has been saved. You can resume the assignment anytime before the due date."
  end

  defp sayg_saved_work_notice(_effective_settings), do: nil

  defp sayg_navigation_notice_source(assigns) do
    ~H"""
    <div
      :if={@message}
      id="sayg_navigation_notice_source"
      phx-hook="ScoreAsYouGoNavigationNotice"
      data-message={@message}
    >
    </div>
    """
  end

  def handle_event("survey_scripts_loaded", %{"error" => _}, socket) do
    {:noreply, assign(socket, error: true)}
  end

  def handle_event("survey_scripts_loaded", _params, socket) do
    {:noreply, assign(socket, scripts_loaded: true)}
  end

  def handle_event("survey_submitted", _params, socket) do
    if socket.assigns[:required_survey_page?] &&
         not is_nil(socket.assigns.page_context.user) do
      generation = socket.assigns[:required_survey_completion_generation] + 1

      socket =
        socket
        |> cancel_async(:required_survey_completion)
        |> cancel_async(:required_survey_completion_refresh)
        |> assign(
          required_survey_completion_generation: generation,
          required_survey_completion_refresh_pending?: true
        )

      schedule_required_survey_completion_check(0, generation)

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  def handle_event("survey_reset", _params, socket) do
    socket =
      socket
      |> cancel_async(:required_survey_completion)
      |> cancel_async(:required_survey_completion_refresh)
      |> update(:required_survey_completion_generation, &(&1 + 1))

    {:noreply,
     assign(socket,
       required_survey_completed?: false,
       required_survey_submitted?: false,
       required_survey_completion_refresh_pending?: false
     )}
  end

  def handle_event("finalize_attempt", _params, socket) do
    finalize_attempt(socket)
  end

  def handle_event("update_point_markers", %{"point_markers" => point_markers}, socket) do
    markers = Enum.map(point_markers, fn pm -> %{id: pm["id"], top: pm["top"]} end)

    {:noreply, assign_annotations(socket, point_markers: markers)}
  end

  def handle_event("toggle_outline_sidebar", _params, socket) do
    active_sidebar_panel =
      if socket.assigns.active_sidebar_panel != :outline, do: :outline, else: nil

    user = socket.assigns.current_user

    _ =
      Accounts.Audited.update_preferences(Context.for_actor(user, source: :ui), user, %{
        page_outline_panel_active?: active_sidebar_panel == :outline
      })

    {:noreply, assign(socket, active_sidebar_panel: active_sidebar_panel)}
  end

  def handle_event("toggle_notes_sidebar", _params, socket) do
    active_sidebar_panel = if socket.assigns.active_sidebar_panel != :notes, do: :notes, else: nil

    %{selected_point: selected_point} = socket.assigns.annotations

    {:noreply,
     socket
     |> assign(active_sidebar_panel: active_sidebar_panel)
     |> push_event("request_point_markers", %{})
     |> then(fn socket ->
       case active_sidebar_panel do
         nil ->
           push_event(socket, "clear_highlighted_point_markers", %{})

         :notes ->
           push_event(socket, "highlight_point_marker", %{id: selected_point})
       end
     end)}
  end

  def handle_event("toggle_annotation_point", params, socket) do
    %{
      instructor_view: instructor_view,
      annotations: %{selected_point: selected_point},
      page_resource_id: page_resource_id,
      collab_space_config: collab_space_config
    } =
      socket.assigns

    point_marker_id =
      case params do
        %{"point-marker-id" => point_marker_id} -> point_marker_id
        _ -> :page
      end

    if selected_point == point_marker_id do
      # unselect the point marker and load all annotations
      async_load_annotations(
        socket.assigns.section,
        page_resource_id,
        socket.assigns.current_user,
        collab_space_config,
        visibility_for_active_tab(socket.assigns.annotations.active_tab, instructor_view),
        nil
      )

      {:noreply,
       socket
       |> assign_annotations(selected_point: nil, posts: nil)
       |> push_event("clear_highlighted_point_markers", %{})}
    else
      # select the point marker and load annotations for that point
      async_load_annotations(
        socket.assigns.section,
        page_resource_id,
        socket.assigns.current_user,
        collab_space_config,
        visibility_for_active_tab(socket.assigns.annotations.active_tab, instructor_view),
        point_marker_id
      )

      {:noreply,
       socket
       |> assign_annotations(selected_point: point_marker_id, posts: nil)
       |> push_event("highlight_point_marker", %{id: point_marker_id})
       |> push_event("js-exec", %{to: "#annotation_input", attr: "phx-focus-on-select"})}
    end
  end

  def handle_event("begin_create_annotation", _, socket) do
    {:noreply, assign_annotations(socket, create_new_annotation: true)}
  end

  def handle_event("cancel_create_annotation", _, socket) do
    {:noreply, assign_annotations(socket, create_new_annotation: false)}
  end

  def handle_event("create_annotation", %{"content" => ""}, socket) do
    {:noreply, put_flash(socket, :error, "Note cannot be empty")}
  end

  def handle_event("create_annotation", %{"content" => value} = params, socket) do
    %{
      current_user: current_user,
      instructor_view: instructor_view,
      section: section,
      page_resource_id: page_resource_id,
      collab_space_config: collab_space_config,
      annotations: %{
        selected_point: selected_point,
        active_tab: active_tab,
        auto_approve_annotations: auto_approve_annotations
      }
    } = socket.assigns

    # if the selected point is the page resource id, we treat it as nil
    selected_point =
      if(selected_point == :page, do: nil, else: selected_point)

    attrs = %{
      status: if(auto_approve_annotations, do: :approved, else: :submitted),
      user_id: current_user.id,
      section_id: section.id,
      resource_id: page_resource_id,
      annotated_resource_id: page_resource_id,
      annotated_block_id: selected_point,
      annotation_type: if(selected_point, do: :point, else: :none),
      anonymous: collab_space_config.anonymous_posting && params["anonymous"] == "true",
      visibility: visibility_for_active_tab(active_tab, instructor_view),
      content: %Collaboration.PostContent{message: value}
    }

    require_certification_check = socket.assigns.require_certification_check

    case Oli.CertificationEligibility.create_post_and_verify_qualification(
           attrs,
           require_certification_check
         ) do
      {:ok, post} ->
        {:noreply,
         socket
         |> put_flash(:info, "Note created successfully")
         |> optimistically_add_post(selected_point, post)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to create note")}
    end
  end

  def handle_event("select_tab", %{"tab" => tab}, socket) do
    %{instructor_view: instructor_view} = socket.assigns

    tab =
      case tab do
        "my_notes" -> :my_notes
        "class_notes" -> :class_notes
        _ -> :my_notes
      end

    if socket.assigns.annotations.search_term not in [nil, ""] do
      %{
        current_user: current_user,
        section: section,
        page_resource_id: page_resource_id,
        annotations: %{
          selected_point: selected_point,
          search_term: search_term
        }
      } = socket.assigns

      async_search_annotations(
        section,
        page_resource_id,
        current_user,
        visibility_for_active_tab(tab, instructor_view),
        selected_point,
        search_term
      )

      {:noreply,
       socket
       |> assign_annotations(search_results: :loading, active_tab: tab)}
    else
      async_load_annotations(
        socket.assigns.section,
        socket.assigns.page_resource_id,
        socket.assigns.current_user,
        socket.assigns.collab_space_config,
        visibility_for_active_tab(tab, instructor_view),
        socket.assigns.annotations.selected_point
      )

      {:noreply, assign_annotations(socket, active_tab: tab, posts: nil)}
    end
  end

  def handle_event("toggle_post_replies", %{"post-id" => post_id}, socket) do
    %{current_user: current_user} = socket.assigns

    post_id = String.to_integer(post_id)
    post = get_post(socket, post_id)

    case post.replies do
      nil ->
        # load replies
        async_load_post_replies(current_user.id, post_id)

        {:noreply, update_post_replies(socket, post_id, :loading, fn _ -> :loading end)}

      _ ->
        # unload replies
        {:noreply, update_post_replies(socket, post_id, nil, fn _ -> nil end)}
    end
  end

  # handle toggle_reaction for reply posts
  def handle_event(
        "toggle_reaction",
        %{"parent-post-id" => parent_post_id, "post-id" => post_id, "reaction" => reaction},
        socket
      ) do
    %{current_user: current_user} = socket.assigns

    parent_post_id = String.to_integer(parent_post_id)
    post_id = String.to_integer(post_id)
    reaction = String.to_existing_atom(reaction)

    case Collaboration.toggle_reaction(post_id, current_user.id, reaction) do
      {:ok, change} ->
        {:noreply,
         update_post_replies(socket, parent_post_id, nil, fn replies ->
           Enum.map(
             replies,
             fn %Collaboration.Post{} = post ->
               if post.id == post_id do
                 %Collaboration.Post{
                   post
                   | reaction_summaries: update_reaction_summaries(post, reaction, change)
                 }
               else
                 post
               end
             end
           )
         end)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to update reaction for post")}
    end
  end

  # handle toggle_reaction for root posts
  def handle_event(
        "toggle_reaction",
        %{"post-id" => post_id, "reaction" => reaction},
        socket
      ) do
    %{current_user: current_user, annotations: %{posts: posts}} = socket.assigns

    post_id = String.to_integer(post_id)
    reaction = String.to_existing_atom(reaction)

    case Collaboration.toggle_reaction(post_id, current_user.id, reaction) do
      {:ok, change} ->
        {:noreply,
         assign_annotations(socket,
           posts:
             Enum.map(
               posts,
               fn %Collaboration.Post{} = post ->
                 if post.id == post_id do
                   %Collaboration.Post{
                     post
                     | reaction_summaries: update_reaction_summaries(post, reaction, change)
                   }
                 else
                   post
                 end
               end
             )
         )}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to update reaction for post")}
    end
  end

  def handle_event("create_reply", %{"content" => ""}, socket) do
    {:noreply, put_flash(socket, :error, "Reply cannot be empty")}
  end

  def handle_event(
        "create_reply",
        %{"parent-post-id" => parent_post_id, "content" => value} = params,
        socket
      ) do
    parent_post_id = String.to_integer(parent_post_id)

    %{
      current_user: current_user,
      instructor_view: instructor_view,
      section: section,
      page_resource_id: page_resource_id,
      collab_space_config: collab_space_config,
      annotations: %{
        selected_point: selected_point,
        active_tab: active_tab,
        auto_approve_annotations: auto_approve_annotations
      }
    } = socket.assigns

    # if the selected point is the page, we treat it as nil
    selected_point =
      if(selected_point == :page, do: nil, else: selected_point)

    attrs = %{
      status: if(auto_approve_annotations, do: :approved, else: :submitted),
      user_id: current_user.id,
      section_id: section.id,
      resource_id: page_resource_id,
      annotated_resource_id: page_resource_id,
      annotated_block_id: selected_point,
      annotation_type: if(selected_point, do: :point, else: :none),
      anonymous: collab_space_config.anonymous_posting && params["anonymous"] == "true",
      visibility: visibility_for_active_tab(active_tab, instructor_view),
      content: %Collaboration.PostContent{message: value},
      parent_post_id: parent_post_id,
      thread_root_id: parent_post_id
    }

    require_certification_check = socket.assigns.require_certification_check

    case Oli.CertificationEligibility.create_post_and_verify_qualification(
           attrs,
           require_certification_check
         ) do
      {:ok, %Collaboration.Post{} = post} ->
        {:noreply,
         socket
         |> put_flash(:info, "Reply successfully created")
         |> optimistically_add_reply_post(
           %Collaboration.Post{post | reaction_summaries: %{}},
           parent_post_id
         )}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to create reply")}
    end
  end

  def handle_event("search", %{"search_term" => ""}, socket) do
    {:noreply, assign_annotations(socket, search_results: nil, search_term: "")}
  end

  def handle_event("search", %{"search_term" => search_term}, socket) do
    %{
      current_user: current_user,
      instructor_view: instructor_view,
      section: section,
      page_resource_id: page_resource_id,
      annotations: %{
        selected_point: selected_point,
        active_tab: active_tab
      }
    } = socket.assigns

    async_search_annotations(
      section,
      page_resource_id,
      current_user,
      visibility_for_active_tab(active_tab, instructor_view),
      selected_point,
      search_term
    )

    {:noreply, assign_annotations(socket, search_results: :loading, search_term: search_term)}
  end

  def handle_event("clear_search", _, socket) do
    async_load_annotations(
      socket.assigns.section,
      socket.assigns.page_resource_id,
      socket.assigns.current_user,
      socket.assigns.collab_space_config,
      visibility_for_active_tab(
        socket.assigns.annotations.active_tab,
        socket.assigns.instructor_view
      ),
      socket.assigns.annotations.selected_point
    )

    {:noreply, assign_annotations(socket, search_results: nil, posts: nil, search_term: "")}
  end

  def handle_event(
        "reveal_post",
        %{"post-id" => post_id} = params,
        socket
      ) do
    %{
      section: section,
      page_resource_id: page_resource_id,
      current_user: current_user,
      instructor_view: instructor_view,
      annotations: %{
        active_tab: active_tab
      },
      collab_space_config: collab_space_config
    } = socket.assigns

    point_marker_id =
      case params do
        %{"point-marker-id" => point_marker_id} -> point_marker_id
        _ -> :page
      end

    async_load_annotations(
      section,
      page_resource_id,
      current_user,
      collab_space_config,
      visibility_for_active_tab(active_tab, instructor_view),
      point_marker_id,
      String.to_integer(post_id)
    )

    {:noreply,
     assign_annotations(socket,
       selected_point: point_marker_id,
       search_results: nil,
       search_term: ""
     )}
  end

  def handle_event("select_question", %{"question_number" => question_number}, socket) do
    questions =
      socket.assigns.questions
      |> Enum.map(fn question ->
        Map.put(question, :selected, question.number == question_number)
      end)

    {:noreply, assign(socket, questions: questions)}
  end

  def handle_event(
        "set_delete_post_id",
        %{"post-id" => post_id, "visibility" => _visibility},
        socket
      ) do
    %{current_user: current_user, section: section} = socket.assigns
    post_id = String.to_integer(post_id)

    case Collaboration.get_post_by(%{id: post_id}) do
      %Post{} = post ->
        if authorized_to_delete?(post, current_user, section) do
          {:noreply,
           assign_annotations(socket,
             delete_post_id: {post.visibility, post.id}
           )}
        else
          {:noreply, put_flash(socket, :error, "You are not authorized to delete this note")}
        end

      _ ->
        {:noreply, put_flash(socket, :error, "You are not authorized to delete this note")}
    end
  end

  def handle_event("delete_post", _params, socket) do
    %{annotations: %{delete_post_id: {_visibility, post_id}}} = socket.assigns

    %{current_user: current_user, section: section} = socket.assigns

    case Collaboration.Audited.delete_post(
           Context.for_actor(current_user, source: :ui),
           section,
           post_id,
           cascade: false,
           authorize: current_user
         ) do
      {:ok, _count} ->
        {:noreply, mark_post_deleted(socket, post_id)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to delete note")}
    end
  end

  def handle_info(
        {:question_answered,
         %{score: score, out_of: out_of, activity_attempt_guid: attempt_guid}},
        socket
      ) do
    case socket.assigns[:questions] do
      nil ->
        {:noreply, assign(socket, current_score: score, current_out_of: out_of)}

      _ ->
        questions =
          Enum.map(socket.assigns.questions, fn
            %{selected: true} = selected_question ->
              Map.merge(selected_question, %{
                state:
                  OneAtATimeQuestion.get_updated_state(
                    attempt_guid,
                    socket.assigns.effective_settings
                  ),
                submitted: true
              })

            not_selected_question ->
              not_selected_question
          end)

        {:noreply,
         assign(socket, current_score: score, current_out_of: out_of, questions: questions)}
    end
  end

  def handle_info(
        {:page_attempt_finalized, attempt_guid},
        %{assigns: %{attempt_guid: attempt_guid, effective_settings: effective_settings}} = socket
      ) do
    redirect_after_finalization(socket, effective_settings)
  end

  def handle_info({:page_attempt_finalized, _attempt_guid}, socket), do: {:noreply, socket}

  def handle_info({:disable_question_inputs, question_id}, socket) do
    {:noreply, push_event(socket, "disable_question_inputs", %{"question_id" => question_id})}
  end

  def handle_info({:refresh_required_survey_completion, attempt, generation}, socket) do
    if socket.assigns[:required_survey_completion_refresh_pending?] &&
         generation == socket.assigns[:required_survey_completion_generation] do
      %{section: section, page_context: page_context} = socket.assigns

      socket =
        start_async(socket, :required_survey_completion_refresh, fn ->
          %{
            completed?:
              Oli.Delivery.required_survey_completed?(
                section,
                page_context.page.resource_id,
                page_context.user.id
              ),
            attempt: attempt,
            generation: generation
          }
        end)

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  # handle assigns directly from async tasks
  def handle_info({ref, result}, socket) do
    Process.demonitor(ref, [:flush])

    case result do
      {:assign_annotations, annotations} ->
        {:noreply, assign_annotations(socket, annotations)}

      {:assign_post_replies, {parent_post_id, replies}} ->
        {:noreply, update_post_replies(socket, parent_post_id, replies, fn _ -> replies end)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to load annotations")}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_info(:gc, socket) do
    :erlang.garbage_collect(socket.transport_pid)
    :erlang.garbage_collect(self())
    {:noreply, socket}
  end

  def handle_info({:fire_trigger, slug, trigger}, socket) do
    socket = push_event(socket, "fire_page_trigger", %{"slug" => slug, "trigger" => trigger})
    {:noreply, socket}
  end

  def handle_async(
        :required_survey_completion_refresh,
        {:ok, %{completed?: true, generation: generation}},
        socket
      ) do
    if generation == socket.assigns[:required_survey_completion_generation] do
      {:noreply,
       assign(socket,
         required_survey_completed?: true,
         required_survey_submitted?: true,
         required_survey_completion_refresh_pending?: false
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_async(
        :required_survey_completion_refresh,
        {:ok, %{completed?: false, attempt: attempt, generation: generation}},
        socket
      ) do
    case {generation == socket.assigns[:required_survey_completion_generation],
          Enum.at(@survey_completion_retry_delays, attempt + 1)} do
      {false, _} ->
        {:noreply, socket}

      {true, nil} ->
        {:noreply, assign(socket, required_survey_completion_refresh_pending?: false)}

      {true, delay} ->
        schedule_required_survey_completion_check(attempt + 1, generation, delay)
        {:noreply, socket}
    end
  end

  def handle_async(
        :required_survey_completion,
        {:ok, %{completed?: completed?, generation: generation}},
        socket
      ) do
    if generation != socket.assigns[:required_survey_completion_generation] or
         socket.assigns[:required_survey_completion_refresh_pending?] do
      {:noreply, socket}
    else
      {:noreply,
       assign(socket,
         required_survey_completed?: completed?,
         required_survey_submitted?: completed?
       )}
    end
  end

  def handle_async(
        :required_survey_completion_refresh,
        {:exit, reason},
        socket
      ) do
    Logger.warning("Required survey completion refresh failed: #{inspect(reason)}")

    {:noreply, assign(socket, required_survey_completion_refresh_pending?: false)}
  end

  def handle_async(:required_survey_completion, {:exit, reason}, socket) do
    Logger.warning("Required survey completion check failed: #{inspect(reason)}")
    {:noreply, assign(socket, required_survey_completed?: false)}
  end

  def handle_params(_params, _url, socket) do
    if Map.has_key?(socket.assigns, :attempt_expired_auto_submit) and
         socket.assigns.attempt_expired_auto_submit do
      finalize_attempt(socket)
    else
      {:noreply, socket}
    end
  end

  def render(%{show_blocking_gates?: true} = assigns) do
    ~H"""
    <div class="flex flex-col w-full items-center gap-15 flex-1 overflow-auto">
      <div class="flex-1 w-full max-w-[1040px] px-4 sm:px-[80px] pt-4 sm:pt-20 pb-10 flex-col justify-start items-center inline-flex">
        <.page_header
          page_context={@page_context}
          ctx={@ctx}
          objectives={@objectives}
          index={@current_page["index"]}
          container_label={
            Utils.get_container_label(
              @current_page["id"],
              @section,
              @section.display_curriculum_item_numbering
            )
          }
          display_curriculum_item_numbering={@section.display_curriculum_item_numbering}
        />
        <div class="self-stretch h-[0px] opacity-80 dark:opacity-20 bg-white border border-gray-200 mt-3 mb-10">
        </div>

        <Utils.blocking_gates_warning
          attempt_message={@attempt_message}
          restrict_navigation?={SecureAssessment.restrict_navigation?(@user_session)}
        />
      </div>
    </div>
    """
  end

  def render(%{view: :practice_page, annotations: %{}} = assigns) do
    # For practice page the activity scripts and activity_bridge script are needed as soon as the page loads.
    ~H"""
    <div id="fire_page_trigger" phx-hook="FirePageTrigger"></div>
    <div
      :if={@required_survey_page?}
      id="student_lesson_survey_events"
      phx-hook="StudentLessonSurveyEvents"
    >
    </div>
    <.page_content_with_sidebar_layout active_sidebar_panel={@active_sidebar_panel}>
      <.page_header
        page_context={@page_context}
        ctx={@ctx}
        index={@current_page["index"]}
        objectives={@objectives}
        container_label={
          Utils.get_container_label(
            @current_page["id"],
            @section,
            @section.display_curriculum_item_numbering
          )
        }
        display_curriculum_item_numbering={@section.display_curriculum_item_numbering}
      />

      <div
        id="page_content"
        class="content"
        phx-update="ignore"
        role="region"
        aria-label="Page content"
        phx-hook="PointMarkers"
      >
        {raw(@html)}
        <div class="flex w-full flex-col items-center">
          <.reset_attempts_button
            activity_count={@activity_count}
            advanced_delivery={@advanced_delivery}
            page_context={@page_context}
            section_slug={@section.slug}
          />
        </div>
        <.references ctx={@ctx} bib_app_params={@bib_app_params} />
      </div>

      <div class="flex w-full flex-col items-center">
        <.required_survey_status available?={
          not SecureAssessment.restrict_navigation?(@user_session) &&
            @required_survey_completed? &&
            @required_survey_submitted?
        } />
        <.go_to_course_button
          :if={
            not SecureAssessment.restrict_navigation?(@user_session) &&
              @required_survey_page? &&
              (not @required_survey_block_present? ||
                 (@required_survey_completed? && @required_survey_submitted?))
          }
          section_slug={@section.slug}
          instructor_view={@instructor_view}
        />
      </div>

      <:point_markers :if={@active_sidebar_panel == :notes && @annotations.point_markers}>
        <% total_bubbles = length(@annotations.point_markers) + 1 %>
        <div id="annotation_bubbles_container" phx-hook="AnnotationBubbles">
          <Annotations.annotation_bubble
            point_marker={:page}
            selected={@annotations.selected_point == :page}
            count={@annotations.post_counts && @annotations.post_counts[nil]}
            index={0}
            total_bubbles={total_bubbles}
          />
          <Annotations.annotation_bubble
            :for={{point_marker, idx} <- Enum.with_index(@annotations.point_markers, 1)}
            point_marker={point_marker}
            selected={@annotations.selected_point == point_marker.id}
            count={@annotations.post_counts && @annotations.post_counts[point_marker.id]}
            index={idx}
            total_bubbles={total_bubbles}
          />
        </div>
      </:point_markers>
    </.page_content_with_sidebar_layout>

    <div
      :if={not SecureAssessment.restrict_navigation?(@user_session)}
      id="sticky_panel"
      class="absolute w-full sm:w-auto sm:top-4 sm:right-0 z-50 sm:h-full"
    >
      <div class="fixed z-50 bottom-0 w-full sm:sticky sm:ml-auto sm:top-20 sm:right-0">
        <div class={[
          "hidden sm:inline-flex absolute top-24",
          if(@active_sidebar_panel == :outline, do: "sm:right-[380px]"),
          if(@active_sidebar_panel == :notes, do: "sm:right-[505px]"),
          if(@active_sidebar_panel == nil, do: "sm:right-0")
        ]}>
          <div class="inline-flex h-32 rounded-tl-xl rounded-bl-xl justify-start items-center">
            <div class={[
              "px-2 py-6 bg-Surface-surface-background shadow flex-col justify-center gap-4 inline-flex",
              if(@active_sidebar_panel,
                do: "rounded-t-xl rounded-b-xl",
                else: "rounded-tl-xl rounded-bl-xl"
              )
            ]}>
              <Annotations.toggle_notes_button is_active={@active_sidebar_panel == :notes}>
                <Annotations.annotations_icon />
              </Annotations.toggle_notes_button>

              <OutlineComponent.toggle_outline_button is_active={@active_sidebar_panel == :outline}>
                <OutlineComponent.outline_icon />
              </OutlineComponent.toggle_outline_button>
            </div>
          </div>
        </div>

        <%= case @active_sidebar_panel do %>
          <% :notes -> %>
            <Annotations.panel
              section_slug={@section.slug}
              collab_space_config={@collab_space_config}
              create_new_annotation={@annotations.create_new_annotation}
              annotations={@annotations.posts}
              current_user={@current_user}
              instructor_view={@instructor_view}
              active_tab={@annotations.active_tab}
              search_results={@annotations.search_results}
              search_term={@annotations.search_term}
              selected_point={@annotations.selected_point}
            />
          <% :outline -> %>
            <.live_component
              :if={not SecureAssessment.restrict_navigation?(@user_session)}
              module={OutlineComponent}
              id="outline_component"
              hierarchy={@hierarchy}
              section_slug={@section.slug}
              section_id={@section.id}
              user_id={@current_user.id}
              page_resource_id={@page_resource_id}
              selected_view={@selected_view}
              display_curriculum_item_numbering={@section.display_curriculum_item_numbering}
              return_to={assigns[:instructor_preview_return][:path]}
            />
          <% nil -> %>
            <div></div>
        <% end %>
      </div>
    </div>
    <Annotations.delete_post_modal />
    """
  end

  def render(%{view: :practice_page} = assigns) do
    # For practice page the activity scripts and activity_bridge script are needed as soon as the page loads.
    ~H"""
    <div id="fire_page_trigger" phx-hook="FirePageTrigger"></div>
    <div
      :if={@required_survey_page?}
      id="student_lesson_survey_events"
      phx-hook="StudentLessonSurveyEvents"
    >
    </div>
    <.page_content_with_sidebar_layout active_sidebar_panel={@active_sidebar_panel}>
      <.page_header
        page_context={@page_context}
        ctx={@ctx}
        objectives={@objectives}
        index={@current_page["index"]}
        container_label={
          Utils.get_container_label(
            @current_page["id"],
            @section,
            @section.display_curriculum_item_numbering
          )
        }
        display_curriculum_item_numbering={@section.display_curriculum_item_numbering}
      />

      <div
        id="page_content"
        class="content"
        phx-update="ignore"
        role="region"
        aria-label="Page content"
      >
        {raw(@html)}
        <div class="flex w-full flex-col items-center">
          <.reset_attempts_button
            activity_count={@activity_count}
            advanced_delivery={@advanced_delivery}
            page_context={@page_context}
            section_slug={@section.slug}
          />
        </div>
        <.references ctx={@ctx} bib_app_params={@bib_app_params} />
      </div>

      <div class="flex w-full flex-col items-center">
        <.required_survey_status available?={
          not SecureAssessment.restrict_navigation?(@user_session) &&
            @required_survey_completed? &&
            @required_survey_submitted?
        } />
        <.go_to_course_button
          :if={
            not SecureAssessment.restrict_navigation?(@user_session) &&
              @required_survey_page? &&
              (not @required_survey_block_present? ||
                 (@required_survey_completed? && @required_survey_submitted?))
          }
          section_slug={@section.slug}
          instructor_view={@instructor_view}
        />
      </div>
    </.page_content_with_sidebar_layout>

    <div
      :if={not SecureAssessment.restrict_navigation?(@user_session)}
      id="sticky_panel"
      class="absolute w-full sm:w-auto sm:top-4 sm:right-0 z-50 sm:h-full"
    >
      <div class="fixed z-50 bottom-0 w-full sm:sticky sm:ml-auto sm:top-20 sm:right-0">
        <div class={[
          "hidden sm:inline-flex absolute top-24",
          if(@active_sidebar_panel == :outline, do: "sm:right-[380px]", else: "right-0")
        ]}>
          <div class="h-32 rounded-tl-xl rounded-bl-xl justify-start items-center inline-flex">
            <div class={[
              "px-2 py-6 bg-Surface-surface-background shadow flex-col justify-center gap-4 inline-flex",
              if(@active_sidebar_panel,
                do: "rounded-t-xl rounded-b-xl",
                else: "rounded-tl-xl rounded-bl-xl"
              )
            ]}>
              <OutlineComponent.toggle_outline_button is_active={@active_sidebar_panel == :outline}>
                <OutlineComponent.outline_icon />
              </OutlineComponent.toggle_outline_button>
            </div>
          </div>
        </div>

        <.live_component
          :if={
            @active_sidebar_panel == :outline and
              not SecureAssessment.restrict_navigation?(@user_session)
          }
          module={OutlineComponent}
          id="outline_component"
          hierarchy={@hierarchy}
          section_slug={@section.slug}
          section_id={@section.id}
          user_id={@current_user.id}
          page_resource_id={@page_resource_id}
          selected_view={@selected_view}
          display_curriculum_item_numbering={@section.display_curriculum_item_numbering}
          return_to={assigns[:instructor_preview_return][:path]}
        />
      </div>
    </div>
    """
  end

  def render(
        %{
          view: :graded_page,
          page_context: %{effective_settings: %{assessment_mode: :one_at_a_time}}
        } = assigns
      ) do
    ~H"""
    <.countdown {assigns} />
    <.sayg_navigation_notice_source message={@sayg_saved_work_notice} />
    <div class="flex pb-20 flex-col w-full items-center gap-15 flex-1">
      <div class="flex flex-col items-center w-full">
        <.scored_page_banner {assigns} />
        <.score_header
          batch_scoring={@page_context.effective_settings.batch_scoring}
          current_score={@current_score}
          current_out_of={@current_out_of}
          preview_header={assigns[:preview_view] in [:instructor, :student]}
        />

        <div class="flex-1 w-full max-w-[1170px] px-4 sm:px-[80px] lg:px-0 sm:pt-20 pb-24 lg:pb-10 flex-col justify-start items-center gap-10 inline-flex">
          <.page_header
            page_context={@page_context}
            ctx={@ctx}
            objectives={@objectives}
            index={@current_page["index"]}
            container_label={
              Utils.get_container_label(
                @current_page["id"],
                @section,
                @section.display_curriculum_item_numbering
              )
            }
            display_curriculum_item_numbering={@section.display_curriculum_item_numbering}
          />

          <div :if={@questions != []} class="relative min-h-[500px] w-full justify-center">
            <.live_component
              id="one_at_a_time_questions"
              user_session={@user_session}
              secure_route_params={@secure_route_params}
              module={OliWeb.Delivery.Student.Lesson.Components.OneAtATimeQuestion}
              questions={@questions}
              attempt_number={@attempt_number}
              max_attempt_number={@max_attempt_number}
              datashop_session_id={@datashop_session_id}
              ctx={@ctx}
              bib_app_params={@bib_app_params}
              section_slug={@section.slug}
              effective_settings={@page_context.effective_settings}
            />
          </div>
          <div :if={@questions == []} class="flex w-full justify-center">
            <p>
              There are no questions available for this page.
            </p>
          </div>
        </div>
      </div>
    </div>
    <.scripts scripts={@scripts} user_token={@user_token} />
    """
  end

  def render(%{view: :graded_page} = assigns) do
    # For graded page with attempt in progress the activity scripts and activity_bridge script are needed as soon as the page loads.
    ~H"""
    <.countdown {assigns} />
    <.sayg_navigation_notice_source message={@sayg_saved_work_notice} />
    <div class="flex pb-20 flex-col w-full items-center gap-15 flex-1">
      <div class="flex flex-col items-center w-full">
        <.scored_page_banner {assigns} />
        <.score_header
          batch_scoring={@page_context.effective_settings.batch_scoring}
          current_score={@current_score}
          current_out_of={@current_out_of}
          preview_header={assigns[:preview_view] in [:instructor, :student]}
        />

        <div class="flex-1 w-full max-w-[1040px] px-4 sm:px-[80px] pt-4 sm:pt-20 pb-10 flex-col justify-start items-center gap-10 inline-flex">
          <.page_header
            page_context={@page_context}
            ctx={@ctx}
            objectives={@objectives}
            index={@current_page["index"]}
            container_label={
              Utils.get_container_label(
                @current_page["id"],
                @section,
                @section.display_curriculum_item_numbering
              )
            }
            display_curriculum_item_numbering={@section.display_curriculum_item_numbering}
          />

          <div
            id="page_content"
            class="content w-full"
            phx-update="ignore"
            role="region"
            aria-label="Page content"
            data-auto-finalize-single-embedded={to_string(@auto_finalize_single_embedded)}
            data-revision-slug={@revision_slug}
          >
            {raw(@html)}
            <.submit_button
              batch_scoring={@page_context.effective_settings.batch_scoring}
              auto_finalize_single_embedded={@auto_finalize_single_embedded}
            />
            <.references ctx={@ctx} bib_app_params={@bib_app_params} />
          </div>
        </div>
      </div>
    </div>
    """
  end

  def render(%{view: :adaptive_chromeless} = assigns) do
    ~H"""
    <div id="eventIntercept" phx-hook="LoadSurveyScripts">
      <div :if={connected?(@socket) and assigns[:scripts_loaded]}>
        <script>
          window.userToken = "<%= @user_token %>";
        </script>
        <%= if SecureAssessment.restrict_navigation?(@user_session) do %>
          <OliWeb.Components.SecureAssessment.shell>
            {OliWeb.Common.React.component(%{is_liveview: true}, "Components.Delivery", @app_params,
              id: "adaptive_content"
            )}
          </OliWeb.Components.SecureAssessment.shell>
        <% else %>
          {OliWeb.Common.React.component(%{is_liveview: true}, "Components.Delivery", @app_params,
            id: "adaptive_content"
          )}
        <% end %>
      </div>

      {OliWeb.LayoutView.additional_stylesheets(%{additional_stylesheets: @additional_stylesheets})}
    </div>
    """
  end

  # Display only sidebar panel when it is a practice page
  def render(%{view: :adaptive_with_chrome, is_graded: false} = assigns) do
    iframe_url =
      Routes.page_delivery_path(
        OliWeb.Endpoint,
        :page_fullscreen,
        assigns.section.slug,
        assigns.page_context.page.slug
      )

    assigns = assign(assigns, iframe_url: iframe_url)

    ~H"""
    <style>
      #adaptive_with_chrome_container {
        overflow: auto;
      }

      #adaptive_content_iframe {
        display: block;
        width: 85%;
        height: calc(100vh - 180px);
        min-height: 600px;
        border: none;
        overflow-y: auto;
        overflow-x: hidden;
        background: white;
      }

      .fullscreen-container {
        position: fixed !important;
        top: 0 !important;
        left: 0 !important;
        width: 100vw !important;
        height: 100vh !important;
        margin: 0 !important;
        padding: 0 !important;
        z-index: 1000 !important;
      }

      .fullscreen-iframe {
        position: fixed !important;
        top: 0 !important;
        left: 0 !important;
        width: 100vw !important;
        height: 100vh !important;
        margin: 0 !important;
        padding: 0 !important;
        border: none !important;
        z-index: 1000 !important;
      }
    </style>
    <div
      :if={not SecureAssessment.restrict_navigation?(@user_session)}
      id="sticky_panel"
      class="absolute right-0 z-50 h-full"
    >
      <div class="sticky ml-auto top-20 right-0">
        <div class={[
          "absolute top-24",
          if(@active_sidebar_panel == :outline, do: "right-[380px]", else: "right-0")
        ]}>
          <div class="h-32 rounded-tl-xl rounded-bl-xl justify-start items-center inline-flex">
            <div class={[
              "px-2 py-6 bg-white dark:bg-black shadow flex-col justify-center gap-4 inline-flex",
              if(@active_sidebar_panel,
                do: "rounded-t-xl rounded-b-xl",
                else: "rounded-tl-xl rounded-bl-xl"
              )
            ]}>
              <OutlineComponent.toggle_outline_button is_active={@active_sidebar_panel == :outline}>
                <OutlineComponent.outline_icon />
              </OutlineComponent.toggle_outline_button>
            </div>
          </div>
        </div>

        <.live_component
          :if={
            @active_sidebar_panel == :outline and
              not SecureAssessment.restrict_navigation?(@user_session)
          }
          module={OutlineComponent}
          id="outline_component"
          hierarchy={@hierarchy}
          section_slug={@section.slug}
          section_id={@section.id}
          user_id={@current_user.id}
          page_resource_id={@page_resource_id}
          selected_view={@selected_view}
          display_curriculum_item_numbering={@section.display_curriculum_item_numbering}
          return_to={assigns[:instructor_preview_return][:path]}
        />
      </div>
    </div>

    <div class="flex-1 flex flex-col w-full">
      <div class={[
        "flex-1 flex flex-col overflow-auto",
        if(@active_sidebar_panel == :notes, do: "xl:mr-[550px]"),
        if(@active_sidebar_panel == :outline, do: "xl:mr-[360px]")
      ]}>
        <div class={[
          "flex-1 px-[80px] relative",
          if(@active_sidebar_panel == :notes, do: "xl:mr-[80px]")
        ]}>
          <div
            class="flex justify-center items-start self-start w-full"
            id="adaptive_with_chrome_container"
            phx-hook="AdaptiveIframeResize"
          >
            <iframe
              id="adaptive_content_iframe"
              src={@iframe_url}
              allow="autoplay; fullscreen"
              frameborder="0"
              marginheight="0"
              marginwidth="0"
              scrolling="auto"
            >
            </iframe>
          </div>
        </div>
      </div>
    </div>
    """
  end

  def render(%{view: :adaptive_with_chrome} = assigns) do
    iframe_url =
      Routes.page_delivery_path(
        OliWeb.Endpoint,
        :page_fullscreen,
        assigns.section.slug,
        assigns.page_context.page.slug
      )

    assigns = assign(assigns, iframe_url: iframe_url)

    ~H"""
    <style>
      #adaptive_with_chrome_container {
        overflow: auto;
      }

      #adaptive_content_iframe {
        display: block;
        width: 80%;
        height: calc(100vh - 180px);
        min-height: 600px;
        border: none;
        overflow-y: auto;
        overflow-x: hidden;
        background: white;
      }

      .fullscreen-container {
        position: fixed !important;
        top: 0 !important;
        left: 0 !important;
        width: 100vw !important;
        height: 100vh !important;
        margin: 0 !important;
        padding: 0 !important;
        z-index: 1000 !important;
      }

      .fullscreen-iframe {
        position: fixed !important;
        top: 0 !important;
        left: 0 !important;
        width: 100vw !important;
        height: 100vh !important;
        margin: 0 !important;
        padding: 0 !important;
        border: none !important;
        z-index: 1000 !important;
      }
    </style>

    <div
      class="flex justify-center items-start self-start w-full"
      id="adaptive_with_chrome_container"
      phx-hook="AdaptiveIframeResize"
    >
      <iframe
        id="adaptive_content_iframe"
        src={@iframe_url}
        allow="autoplay; fullscreen"
        frameborder="0"
        marginheight="0"
        marginwidth="0"
        scrolling="auto"
      >
      </iframe>
    </div>
    """
  end

  def render(assigns) do
    ~H"""
    <div></div>
    """
  end

  attr :batch_scoring, :boolean, default: false
  attr :current_score, :float
  attr :current_out_of, :float
  attr :preview_header, :boolean, default: false

  def score_header(%{batch_scoring: false} = assigns) do
    ~H"""
    <div class={[
      "sticky",
      if(@preview_header, do: "top-[136px]", else: "top-14"),
      "z-[50] isolate w-full border-b border-Border-border-default bg-Surface-surface-background shadow-[0px_2px_10px_rgba(0,50,99,0.1)]"
    ]}>
      <div class="mx-auto flex w-full max-w-[1040px] items-center justify-end px-4 py-3 sm:px-[80px]">
        <.score score={@current_score} out_of={@current_out_of} />
      </div>
    </div>
    """
  end

  def score_header(assigns) do
    ~H"""
    """
  end

  attr :score, :float
  attr :out_of, :float

  def score(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center justify-end gap-2 sm:gap-3">
      <span class="font-open-sans text-[14px] font-normal leading-[21px] text-Text-text-high">
        Overall Page Score
      </span>
      <div class="inline-flex items-center gap-1.5 rounded-[4px] bg-Fill-Accent-fill-accent-green-bold px-3 py-2 text-Text-text-white">
        <Icons.star color="text-white" />
        <strong class="font-open-sans text-[16px] font-bold leading-[16px]">
          {format_score(@score)} / {format_score(@out_of)}
        </strong>
      </div>
    </div>
    """
  end

  attr :batch_scoring, :boolean, default: false
  attr :auto_finalize_single_embedded, :boolean, default: false

  def submit_button(assigns) do
    button_style =
      cond do
        assigns[:batch_scoring] && assigns[:auto_finalize_single_embedded] ->
          "hidden cursor-pointer px-5 py-2.5 hover:bg-opacity-40 bg-blue-600 rounded-[3px] shadow justify-center items-center gap-2.5 inline-flex text-white text-sm font-normal font-['Open Sans'] leading-tight"

        assigns[:batch_scoring] ->
          "cursor-pointer px-5 py-2.5 hover:bg-opacity-40 bg-blue-600 rounded-[3px] shadow justify-center items-center gap-2.5 inline-flex text-white text-sm font-normal font-['Open Sans'] leading-tight"

        true ->
          "invisible"
      end

    assigns = assign(assigns, button_style: button_style)

    ~H"""
    <div class="flex w-full justify-center">
      <button id="submit_answers" phx-hook="DelayedSubmit" class={@button_style}>
        <span class="button-text">Submit Answers</span>
        <span class="spinner hidden ml-2 animate-spin">
          <svg
            class="w-5 h-5 text-white"
            xmlns="http://www.w3.org/2000/svg"
            fill="none"
            viewBox="0 0 24 24"
            stroke="currentColor"
          >
            <circle class="opacity-25" cx="12" cy="12" r="10" stroke="currentColor" stroke-width="4">
            </circle>
            <path
              class="opacity-75"
              fill="currentColor"
              d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4z"
            >
            </path>
          </svg>
        </span>
      </button>
    </div>
    """
  end

  def countdown(assigns) do
    ~H"""
    <%= if !@review_mode and @time_limit > 0 do %>
      <div
        id="countdown_timer_display"
        phx-update="ignore"
        class="relative w-full px-4 py-2 text-center text-lg font-['Open Sans'] tracking-tight text-zinc-700 dark:text-[#EEEBF5] sm:absolute sm:top-2 sm:right-6 sm:mt-4 sm:w-auto sm:p-0"
        phx-hook="CountdownTimer"
        data-timer-id="countdown_timer_display"
        data-submit-button-id="submit_answers"
        data-time-out-in-mins={@time_limit}
        data-start-time-in-ms={@attempt_start_time}
        data-effective-time-in-ms={@effective_end_time}
        data-grace-period-in-mins={@grace_period}
        data-auto-submit={if @auto_submit, do: "true", else: "false"}
      >
      </div>
    <% else %>
      <%= if !@review_mode and !is_nil(@effective_end_time) do %>
        <div
          id="countdown_timer_display"
          phx-update="ignore"
          class="relative w-full px-4 py-2 text-center text-lg font-['Open Sans'] tracking-tight text-zinc-700 dark:text-[#EEEBF5] sm:absolute sm:top-2 sm:right-6 sm:mt-4 sm:w-auto sm:p-0"
          phx-hook="EndDateTimer"
          data-timer-id="countdown_timer_display"
          data-submit-button-id="submit_answers"
          data-effective-time-in-ms={@effective_end_time}
          data-auto-submit={if @auto_submit, do: "true", else: "false"}
        >
        </div>
      <% end %>
    <% end %>
    """
  end

  defp schedule_required_survey_completion_check(attempt, generation, delay \\ nil) do
    delay = delay || Enum.at(@survey_completion_retry_delays, attempt, 0)
    jitter = :rand.uniform(250) - 1

    Process.send_after(
      self(),
      {:refresh_required_survey_completion, attempt, generation},
      delay + jitter
    )
  end

  attr :show_sidebar, :boolean, default: false
  attr :active_sidebar_panel, :atom, default: nil
  slot :inner_block, required: true
  slot :point_markers

  defp page_content_with_sidebar_layout(assigns) do
    ~H"""
    <div class="flex-1 flex flex-col w-full">
      <div class={[
        "flex-1 flex flex-col overflow-auto",
        if(@active_sidebar_panel == :notes, do: "xl:mr-[550px]"),
        if(@active_sidebar_panel == :outline, do: "xl:mr-[360px]")
      ]}>
        <div class={[
          "flex-1 mt-4 sm:mt-20 px-4 sm:px-[80px] relative",
          if(@active_sidebar_panel == :notes,
            do: "border-r border-gray-300 pr-6 mr-8 sm:mr-0 xl:mr-[80px]"
          )
        ]}>
          <div class="container mx-auto max-w-[880px] pb-20">
            {render_slot(@inner_block)}
          </div>

          {render_slot(@point_markers)}
        </div>
      </div>
    </div>
    """
  end

  def scored_page_banner(
        %{page_context: %{effective_settings: %{batch_scoring: false}}} = assigns
      ) do
    ~H"""
    <div class="w-full px-4 py-9 sm:px-10 lg:px-20 bg-orange-500 bg-opacity-10 flex flex-col justify-center items-center gap-2.5">
      <div class="px-3 py-1.5 rounded justify-start items-start gap-2.5 flex">
        <div class="dark:text-white text-sm font-bold uppercase tracking-wider">
          Score as you go Activity
        </div>
      </div>
      <div class="max-w-[880px] w-full mx-auto opacity-90 dark:text-white text-sm font-normal leading-6 text-center sm:text-left">
        You can start or stop at any time, and your progress will be saved. Your score is updated as you complete questions on this page.
      </div>
    </div>
    """
  end

  def scored_page_banner(assigns) do
    ~H"""
    <div class="w-full px-4 py-9 sm:px-10 lg:px-20 bg-orange-500 bg-opacity-10 flex flex-col justify-center items-center gap-2.5">
      <div class="px-3 py-1.5 rounded justify-start items-start gap-2.5 flex">
        <div class="dark:text-white text-sm font-bold uppercase tracking-wider">
          Scored Activity
        </div>
      </div>
      <div class="max-w-[880px] w-full mx-auto opacity-90 dark:text-white text-sm font-normal leading-6 text-center sm:text-left">
        You can start or stop at any time, and your progress will be saved. When you submit your answers using the Submit button, it will count as an attempt. So make sure you have answered all the questions before submitting.
      </div>
    </div>
    """
  end

  defp assign_html_and_scripts(socket) do
    %{section: section, page_context: page_context} = socket.assigns
    required_survey_page? = required_survey_page?(section, page_context)

    required_survey_submitted? =
      required_survey_page? &&
        required_survey_block_present?(page_context) &&
        Utils.required_survey_submitted?(page_context)

    required_survey_block_present? = required_survey_block_present?(page_context)

    socket =
      socket
      |> assign(
        required_survey_completed?: false,
        required_survey_page?: required_survey_page?,
        required_survey_block_present?: required_survey_block_present?,
        required_survey_submitted?: required_survey_submitted?,
        required_survey_completion_refresh_pending?: false,
        required_survey_completion_generation: 0
      )
      |> assign_scripts()
      |> assign_html()

    if required_survey_page? && required_survey_block_present? && not is_nil(page_context.user) do
      start_async(socket, :required_survey_completion, fn ->
        %{
          completed?:
            Oli.Delivery.required_survey_completed?(
              section,
              page_context.page.resource_id,
              page_context.user.id
            ),
          generation: 0
        }
      end)
    else
      socket
    end
  end

  defp required_survey_page?(
         %{required_survey_resource_id: required_survey_resource_id},
         %{page: %{resource_id: resource_id}}
       ),
       do: required_survey_resource_id == resource_id

  defp required_survey_page?(_section, _page_context), do: false

  defp required_survey_block_present?(%{resource_attempts: [resource_attempt | _]}) do
    PageContent.survey_activities(resource_attempt.content) |> map_size() > 0
  end

  defp required_survey_block_present?(_page_context), do: false

  defp assign_experiment_decisions(socket) do
    %{section: section, page_context: page_context} = socket.assigns

    assign(socket, PageDecisions.prepare(section, page_context))
  end

  @decorate transaction_event()
  defp assign_scripts(socket) do
    assign(socket,
      scripts: Utils.get_required_activity_scripts(socket.assigns.page_context)
    )
  end

  @decorate transaction_event()
  defp assign_html(socket) do
    assign(socket, html: Utils.build_html(socket.assigns, :delivery, is_liveview: true))
  end

  @decorate transaction_event()
  defp assign_objectives(socket) do
    %{page_context: %{page: page}, current_user: current_user, section: section} =
      socket.assigns

    page_attached_objectives =
      Resolver.objectives_by_resource_ids(page.objectives["attached"], section.slug)

    student_proficiency_per_page_level_learning_objective =
      Metrics.proficiency_for_student_per_learning_objective(
        page_attached_objectives,
        current_user.id,
        section
      )

    objectives =
      page_attached_objectives
      |> Enum.map(fn rev ->
        %{
          resource_id: rev.resource_id,
          title: rev.title,
          proficiency:
            Map.get(
              student_proficiency_per_page_level_learning_objective,
              rev.resource_id,
              "Not enough data"
            )
        }
      end)

    assign(socket,
      objectives: objectives
    )
  end

  defp finalize_attempt(
         %{
           assigns: %{
             section: section,
             datashop_session_id: datashop_session_id,
             request_path: request_path,
             revision_slug: revision_slug,
             attempt_guid: attempt_guid
           }
         } = socket
       ) do
    case PageLifecycle.finalize(section.slug, attempt_guid, datashop_session_id) do
      {:ok,
       %FinalizationSummary{
         graded: true,
         resource_access: %Oli.Delivery.Attempts.Core.ResourceAccess{id: id},
         effective_settings: effective_settings
       }} ->
        # graded resource finalization success
        section = Sections.get_section_by(slug: section.slug)

        if section.grade_passback_enabled,
          do: PageLifecycle.GradeUpdateWorker.create(section.id, id, :inline)

        redirect_after_finalization(socket, effective_settings)

      {:ok, %FinalizationSummary{graded: false}} ->
        {:noreply,
         redirect(socket,
           to:
             Utils.lesson_live_path(
               section.slug,
               revision_slug,
               PreviewReturn.put_return_to(
                 [request_path: request_path],
                 socket.assigns[:instructor_preview_return]
               )
             )
         )}

      {:error, {:already_submitted}} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Failed to submit. This attempt has already been submitted."
         )}

      {:error, {reason}}
      when reason in [:active_attempt_present, :no_more_attempts] ->
        {:noreply, put_flash(socket, :error, "Unable to finalize page")}

      e ->
        error_msg = Kernel.inspect(e)
        Logger.error("Page finalization error encountered: #{error_msg}")
        Oli.Utils.Appsignal.capture_error(error_msg)

        {:noreply, put_flash(socket, :error, "Unable to finalize page")}
    end
  end

  defp redirect_after_finalization(
         %{
           assigns: %{
             section: section,
             request_path: request_path,
             revision_slug: revision_slug,
             attempt_guid: attempt_guid
           }
         } = socket,
         effective_settings
       ) do
    # Student Preview keeps the original Return destination across the post-submission redirect.
    navigation_params =
      PreviewReturn.put_return_to(
        [request_path: request_path],
        socket.assigns[:instructor_preview_return]
      )

    redirect_to =
      case effective_settings.review_submission do
        :allow ->
          Utils.review_live_path(
            section.slug,
            revision_slug,
            attempt_guid,
            navigation_params
          )

        _ ->
          Utils.lesson_live_path(
            section.slug,
            revision_slug,
            navigation_params
          )
      end

    {:noreply, redirect(socket, to: redirect_to)}
  end

  defp auto_finalize_single_embedded?(%{
         effective_settings: %{batch_scoring: true},
         review_mode: false,
         activities: activities
       })
       when is_map(activities) do
    case map_size(activities) do
      1 ->
        Enum.any?(activities, fn
          {_id, %{delivery_element: "oli-embedded-delivery", lifecycle_state: :active}} -> true
          _ -> false
        end)

      _ ->
        false
    end
  end

  defp auto_finalize_single_embedded?(_), do: false

  defp single_embedded_page?(%{
         effective_settings: %{batch_scoring: true},
         review_mode: false,
         activities: activities
       })
       when is_map(activities) do
    case map_size(activities) do
      1 ->
        Enum.any?(activities, fn
          {_id, %{delivery_element: "oli-embedded-delivery"}} -> true
          _ -> false
        end)

      _ ->
        false
    end
  end

  defp single_embedded_page?(_), do: false

  defp get_post(socket, post_id) do
    Enum.find(socket.assigns.annotations.posts, fn post -> post.id == post_id end)
  end

  defp update_post_replies(socket, post_id, default, updater) do
    %{posts: posts} = socket.assigns.annotations

    socket
    |> assign_annotations(
      posts:
        Enum.map(posts, fn post ->
          if post.id == post_id do
            Map.update(post, :replies, default, updater)
          else
            post
          end
        end)
    )
  end

  defp annotations_assigns(socket, collab_space_config, instructor_view) do
    case collab_space_config do
      %CollabSpaceConfig{status: :enabled, auto_accept: auto_accept} ->
        assign(socket,
          annotations: %{
            point_markers: nil,
            selected_point: nil,
            post_counts: nil,
            posts: nil,
            active_tab: if(instructor_view, do: :class_notes, else: :my_notes),
            create_new_annotation: false,
            auto_approve_annotations: auto_accept,
            search_results: nil,
            search_term: "",
            delete_post_id: nil
          },
          collab_space_config: collab_space_config
        )

      _ ->
        assign(socket, annotations: nil)
    end
  end

  defp async_load_annotations(
         section,
         resource_id,
         current_user,
         collab_space_config,
         visibility,
         point_block_id,
         load_replies_for_post_id \\ nil
       ) do
    if current_user do
      Task.async(fn ->
        case collab_space_config do
          %CollabSpaceConfig{status: :enabled, auto_accept: auto_accept} ->
            # load post counts
            post_counts =
              Collaboration.list_post_counts_for_user_in_section(
                section.id,
                resource_id,
                current_user.id,
                visibility
              )

            # load posts
            posts =
              Collaboration.list_posts_for_user_in_point_block(
                section.id,
                resource_id,
                current_user.id,
                visibility,
                point_block_id
              )

            # load_replies_for_post_id is an option that allows a specific post to be loaded with
            # its replies, used for when a user click "View Original Post" in the search results
            posts =
              if load_replies_for_post_id do
                post_replies =
                  Collaboration.list_replies_for_post(
                    current_user.id,
                    load_replies_for_post_id
                  )

                Enum.map(posts, fn %Collaboration.Post{} = post ->
                  if post.id == load_replies_for_post_id do
                    %Collaboration.Post{post | replies: post_replies}
                  else
                    post
                  end
                end)
              else
                posts
              end

            {:assign_annotations,
             %{
               post_counts: post_counts,
               posts: posts,
               auto_approve_annotations: auto_accept
             }}

          _ ->
            # do nothing
            nil
        end
      end)
    end
  end

  defp async_load_post_replies(user_id, post_id) do
    Task.async(fn ->
      post_replies = Collaboration.list_replies_for_post(user_id, post_id)

      {:assign_post_replies, {post_id, post_replies}}
    end)
  end

  defp async_search_annotations(
         section,
         resource_id,
         current_user,
         visibility,
         point_block_id,
         search_term
       ) do
    Task.async(fn ->
      search_results =
        Collaboration.search_posts_for_user_in_point_block(
          section.id,
          resource_id,
          current_user.id,
          visibility,
          point_block_id,
          search_term
        )

      {:assign_annotations, %{search_results: search_results}}
    end)
  end

  defp assign_annotations(socket, annotations) do
    assign(socket, annotations: Enum.into(annotations, socket.assigns.annotations))
  end

  defp visibility_for_active_tab(_, true), do: :public
  defp visibility_for_active_tab(:class_notes, _is_instructor), do: :public
  defp visibility_for_active_tab(:my_notes, _is_instructor), do: :private
  defp visibility_for_active_tab(_, _is_instructor), do: :private

  defp optimistically_add_post(socket, selected_point, %Collaboration.Post{} = post) do
    %{posts: posts, post_counts: post_counts} = socket.assigns.annotations

    socket
    |> assign_annotations(
      posts: [%Collaboration.Post{post | replies_count: 0, reaction_summaries: %{}} | posts],
      post_counts: Map.update(post_counts, selected_point, 1, &(&1 + 1)),
      create_new_annotation: false
    )
  end

  defp optimistically_add_reply_post(socket, reply_post, parent_post_id) do
    %{posts: posts} = socket.assigns.annotations

    socket
    |> assign_annotations(
      posts:
        Annotations.find_and_update_post(posts, parent_post_id, fn %Collaboration.Post{} = post ->
          if post.id == parent_post_id do
            %Collaboration.Post{
              post
              | replies_count: post.replies_count + 1,
                replies:
                  case post.replies do
                    nil -> [reply_post]
                    replies -> replies ++ [reply_post]
                  end
            }
          else
            post
          end
        end)
    )
  end

  def update_reaction_summaries(post, reaction, change) do
    Map.update(
      post.reaction_summaries,
      reaction,
      %{count: 1, reacted: true},
      &%{
        count: &1.count + change,
        reacted: if(change > 0, do: true, else: false)
      }
    )
  end

  defp mark_post_deleted(socket, post_id) do
    %{posts: posts} = socket.assigns.annotations

    socket
    |> assign_annotations(
      posts:
        Annotations.find_and_update_post(posts, post_id, fn %Collaboration.Post{} = post ->
          %Collaboration.Post{post | status: :deleted}
        end)
    )
  end

  defp authorized_to_delete?(post, %Oli.Accounts.User{} = current_user, section) do
    post.user_id == current_user.id ||
      is_section_instructor_or_admin?(section.slug, current_user)
  end

  defp authorized_to_delete?(_, _, _), do: false

  defp slim_assigns(socket) do
    Enum.reduce(@required_keys_per_assign, socket, fn {assign_name, {required_keys, struct}},
                                                      socket ->
      assign(
        socket,
        assign_name,
        Map.merge(
          struct,
          Map.filter(socket.assigns[assign_name], fn {k, _v} -> k in required_keys end)
        )
      )
    end)
  end

  _docp = """
  In case the page is configured to show one question at a time,
  we pre-process the html content to assign all the questions to the socket.
  """

  defp maybe_assign_questions(socket, :traditional), do: socket

  defp maybe_assign_questions(socket, :one_at_a_time) do
    activity_part_points_mapper =
      build_activity_part_points_mapper(socket.assigns.page_context.activities)

    scale_to_out_of = fn part_points, out_of ->
      total = Enum.reduce(part_points, 0, fn {_, points}, acc -> acc + points end)

      scale_factor =
        case out_of do
          nil ->
            1.0

          -0.0 ->
            1.0

          +0.0 ->
            1.0

          _ ->
            case total do
              -0.0 -> 1.0
              +0.0 -> 1.0
              _ -> out_of / total
            end
        end

      Enum.reduce(part_points, %{}, fn {part_id, points}, acc ->
        Map.put(acc, part_id, points * scale_factor)
      end)
    end

    questions =
      socket.assigns.html
      |> List.flatten()
      |> Enum.reduce({1, []}, fn element, {index, activities} ->
        if String.contains?(element, "activity-container") do
          state =
            element
            |> Floki.parse_fragment!()
            |> Floki.attribute("state")
            |> hd()
            |> Jason.decode!()

          context =
            element
            |> Floki.parse_fragment!()
            |> Floki.attribute("context")
            |> hd()
            |> Jason.decode!()

          {index + 1,
           [
             %{
               number: index,
               raw_content: element,
               selected: index == 1,
               state: state,
               context: context,
               answered: !Enum.any?(state["parts"], fn part -> part["response"] in ["", nil] end),
               submitted:
                 !Enum.any?(state["parts"], fn part -> part["dateSubmitted"] in ["", nil] end),
               part_points:
                 activity_part_points_mapper[state["activityId"]]
                 |> scale_to_out_of.(state["outOf"]),
               out_of: state["outOf"]
             }
             | activities
           ]}
        else
          {index, activities}
        end
      end)
      |> elem(1)
      |> Enum.reverse()

    assign(socket,
      questions: questions,
      attempt_number: attempt_number(socket.assigns.page_context),
      max_attempt_number: max_attempt_number(socket.assigns.page_context)
    )
  end

  defp max_attempt_number(%{effective_settings: %{max_attempts: 0}} = _page_context),
    do: "unlimited"

  defp max_attempt_number(%{effective_settings: %{max_attempts: max_attempts}} = _page_context),
    do: max_attempts

  defp attempt_number(%{resource_attempts: resource_attempts} = _page_context),
    do: hd(resource_attempts).attempt_number

  defp build_activity_part_points_mapper(activities) do
    # activity_id => %{"part_id" => total_part_points}
    # %{
    #   12742 => %{"1" => 1},
    #   12745 => %{"1" => 1},
    #   12746 => %{"1" => 1, "3660145108" => 1}
    # }

    Enum.reduce(activities, %{}, fn {activity_id, activity_summary}, act_acum ->
      part_scores =
        activity_summary.unencoded_model["authoring"]["parts"]
        |> Enum.reduce(%{}, fn part, part_acum ->
          Map.merge(part_acum, %{
            part["id"] =>
              Enum.reduce(part["responses"], 0, fn response, acum_score ->
                acum_score + response["score"]
              end)
          })
        end)

      Map.merge(act_acum, %{activity_id => part_scores})
    end)
  end

  defp to_epoch(nil), do: nil

  defp to_epoch(date_time) do
    date_time
    |> DateTime.to_unix(:second)
    |> Kernel.*(1000)
  end

  defp check_attempt_expired_auto_submit(page_context) do
    if page_context.page.graded && length(page_context.resource_attempts) > 0 do
      resource_attempt = hd(page_context.resource_attempts)

      effective_end_time =
        Settings.determine_effective_deadline(
          resource_attempt,
          page_context.effective_settings
        )
        |> to_epoch()

      late_submit_disallowed = page_context.effective_settings.late_submit == :disallow
      now = DateTime.utc_now() |> to_epoch

      with true <- !is_nil(effective_end_time),
           true <- now > effective_end_time,
           true <- late_submit_disallowed,
           false <- page_context.review_mode do
        true
      else
        _ ->
          false
      end
    else
      false
    end
  end

  defp get_selected_view(params) do
    case params["selected_view"] do
      nil -> @default_selected_view
      view when view not in ~w(gallery outline) -> @default_selected_view
      view -> String.to_existing_atom(view)
    end
  end

  defp possibly_fire_page_trigger(section, page) do
    case page do
      %{content: %{"trigger" => %{"trigger_type" => "page"} = trigger}} ->
        if Sections.assistant_enabled_for_page?(section, page) do
          trigger = Map.put(trigger, "resource_id", page.resource_id)

          pid = self()

          # wait 2 seconds before firing the trigger
          Process.send_after(pid, {:fire_trigger, section.slug, trigger}, 2000)
        end

        :ok

      _ ->
        :ok
    end
  end

  defp get_thin_hierarchy(section) do
    section
    |> SectionResourceDepot.get_full_hierarchy(hidden: false)
    |> Hierarchy.thin_hierarchy(
      [
        "id",
        "slug",
        "title",
        "numbering",
        "display_numbering",
        "resource_id",
        "resource_type_id",
        "children",
        "graded",
        "section_resource"
      ],
      # only include units, modules, sections or pages until level 3
      fn node -> node["numbering"]["level"] <= 3 end
    )
  end

  defp assign_assistant_available(socket) do
    section = socket.assigns[:section]
    page_context = socket.assigns[:page_context]

    assign(
      socket,
      assistant_available?:
        not SecureAssessment.restrict_navigation?(socket.assigns[:user_session]) &&
          section && page_context &&
          Sections.assistant_enabled_for_page?(section, page_context.page)
    )
  end

  defp maybe_sidebar_panel_assigns(socket, params, false = _is_graded) do
    %{current_user: current_user, page_context: page_context} = socket.assigns

    assign(
      socket,
      active_sidebar_panel:
        if(
          Accounts.get_user_preference(
            current_user.id,
            :page_outline_panel_active?,
            false
          ),
          do: :outline,
          else: nil
        ),
      selected_view: get_selected_view(params),
      page_resource_id: page_context.page.resource_id
    )
  end

  defp maybe_sidebar_panel_assigns(socket, _, _), do: socket
end
