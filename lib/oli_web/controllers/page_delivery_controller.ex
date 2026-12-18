defmodule OliWeb.PageDeliveryController do
  use OliWeb, :controller

  require Logger

  import OliWeb.Common.FormatDateTime

  alias OliWeb.Components.SecureAssessment
  alias Oli.Accounts
  alias Oli.Activities
  alias Oli.Delivery.Attempts.{Core, PageLifecycle}
  alias Oli.Delivery.LearningObjectives.PageElement, as: LearningObjectivesPageElement
  alias Oli.Delivery.Page.PageContext
  alias Oli.Delivery.{Paywall, PreviousNextIndex, Sections, Settings}
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Section
  alias Oli.Delivery.Sections.SectionResourceDepot
  alias Oli.Delivery.Paywall.Discount
  alias Oli.Publishing.DeliveryResolver, as: Resolver
  alias Oli.Grading
  alias Oli.PartComponents
  alias Oli.Rendering.{Context, Page}
  alias Oli.Utils.{Slug, Time}
  alias Oli.Resources
  alias Oli.Resources.{PageContent, Revision}
  alias Oli.Publishing.DeliveryResolver
  alias Oli.Delivery.Metrics
  alias OliWeb.Components.Delivery.AdaptiveIFrame
  alias OliWeb.Delivery.Instructor.PreviewReturn
  alias OliWeb.Delivery.Instructor.PreviewRoutes
  alias OliWeb.Delivery.Instructor.PreviewViewSwitch
  alias OliWeb.Delivery.Student.Utils, as: StudentUtils
  alias OliWeb.PageDeliveryView
  alias Lti_1p3.Roles.ContextRoles

  plug(Oli.Plugs.AuthorizeSection when action in [:export_enrollments, :export_gradebook])

  def index(conn, %{"section_slug" => section_slug}) do
    user = conn.assigns.current_user
    section = conn.assigns.section

    context = conn.assigns[:ctx]

    if Sections.is_enrolled?(user.id, section_slug) do
      case section
           |> Oli.Repo.preload([:base_project, :root_section_resource]) do
        nil ->
          render(conn, "error.html")

        section ->
          user_roles = Sections.get_user_roles(user, section_slug)

          if user_roles.is_instructor? do
            conn
            |> redirect(to: ~p"/sections/#{section_slug}/manage")
          else
            revision = DeliveryResolver.root_container(section_slug)

            effective_settings = Settings.get_combined_settings(revision, section.id, user.id)

            next_activities =
              Sections.get_next_activities_for_student(section_slug, user.id, context)
              |> Enum.map(fn sr ->
                case sr.scheduling_type do
                  :read_by -> Map.put(sr, :scheduling_type, "Read by")
                  :due_by -> Map.put(sr, :scheduling_type, "Due by")
                  :inclass_activity -> Map.put(sr, :scheduling_type, "Class activity")
                end
              end)

            render(conn, "index.html",
              title: section.title,
              description: section.description,
              section_slug: section_slug,
              hierarchy: Sections.build_hierarchy(section),
              display_curriculum_item_numbering: section.display_curriculum_item_numbering,
              instructor_view: false,
              page_link_url: &Routes.page_delivery_path(conn, :page, section_slug, &1),
              container_link_url: &Routes.page_delivery_path(conn, :container, section_slug, &1),
              collab_space_config: effective_settings.collab_space_config,
              revision_slug: revision.slug,
              is_instructor: user_roles.is_instructor?,
              is_student: user_roles.is_student?,
              progress: learner_progress(section.id, user.id),
              next_activities: next_activities,
              independent_learner: user.independent_learner,
              current_user_id: user.id,
              scheduled_dates:
                Sections.get_resources_scheduled_dates_for_student(section_slug, user.id),
              context: context,
              has_scheduled_resources?: SectionResourceDepot.has_scheduled_resources?(section.id)
            )
          end
      end
    else
      case section do
        %Section{open_and_free: true, requires_enrollment: false} ->
          conn
          |> redirect(to: Routes.delivery_path(conn, :show_enroll, section_slug))

        _ ->
          render(conn, "not_authorized.html")
      end
    end
  end

  defp learner_progress(section_id, user_id) do
    (Metrics.progress_for(section_id, user_id) * 100)
    |> round()
    # if there is any progress at all, we want to represent that by at least showing 1% min
    |> max(1)
    # ensure we never show progress above 100%
    |> min(100)
  end

  def exploration(conn, %{"section_slug" => section_slug}) do
    user = conn.assigns.current_user
    section = conn.assigns.section

    if Sections.is_enrolled?(user.id, section_slug) do
      case section
           |> Oli.Repo.preload([:base_project, :root_section_resource]) do
        nil ->
          render(conn, "error.html")

        section ->
          render(conn, "exploration.html",
            title: section.title,
            description: section.description,
            section_slug: section_slug,
            hierarchy: Sections.build_hierarchy(section),
            display_curriculum_item_numbering: section.display_curriculum_item_numbering,
            instructor_view: false,
            page_link_url: &Routes.page_delivery_path(conn, :page, section_slug, &1),
            container_link_url: &Routes.page_delivery_path(conn, :container, section_slug, &1)
          )
      end
    else
      case section do
        %Section{open_and_free: true, requires_enrollment: false} ->
          conn
          |> redirect(to: Routes.delivery_path(conn, :show_enroll, section_slug))

        _ ->
          render(conn, "not_authorized.html")
      end
    end
  end

  def deliberate_practice(conn, %{"section_slug" => section_slug}) do
    user = conn.assigns.current_user
    section = conn.assigns.section

    if Sections.is_enrolled?(user.id, section_slug) do
      case section
           |> Oli.Repo.preload([:base_project, :root_section_resource]) do
        nil ->
          render(conn, "error.html")

        section ->
          render(conn, "deliberate_practice.html",
            title: section.title,
            description: section.description,
            section_slug: section_slug,
            hierarchy: Sections.build_hierarchy(section),
            display_curriculum_item_numbering: section.display_curriculum_item_numbering,
            instructor_view: false,
            page_link_url: &Routes.page_delivery_path(conn, :page, section_slug, &1),
            container_link_url: &Routes.page_delivery_path(conn, :container, section_slug, &1)
          )
      end
    else
      case section do
        %Section{open_and_free: true, requires_enrollment: false} ->
          conn
          |> redirect(to: Routes.delivery_path(conn, :show_enroll, section_slug))

        _ ->
          render(conn, "not_authorized.html")
      end
    end
  end

  def assignments(conn, %{"section_slug" => section_slug}) do
    user = conn.assigns.current_user
    section = conn.assigns.section

    if Sections.is_enrolled?(user.id, section_slug) do
      assignments = Sections.get_graded_pages(section_slug, user.id)

      render(
        conn,
        "assignments.html",
        title: section.title,
        assignments: assignments,
        section_slug: section_slug,
        instructor_view: false,
        format_datetime_fn: format_datetime_fn(conn)
      )
    else
      case section do
        %Section{open_and_free: true, requires_enrollment: false} ->
          conn
          |> redirect(to: Routes.delivery_path(conn, :show_enroll, section_slug))

        _ ->
          render(conn, "not_authorized.html")
      end
    end
  end

  def discussion(conn, %{"section_slug" => section_slug}) do
    user = conn.assigns.current_user
    section = conn.assigns.section

    if Sections.is_enrolled?(user.id, section_slug) do
      case section
           |> Oli.Repo.preload([:base_project, :root_section_resource]) do
        nil ->
          render(conn, "error.html")

        section ->
          render(conn, "discussion.html",
            title: section.title,
            description: section.description,
            section_id: section.id,
            section_slug: section_slug,
            hierarchy: Sections.build_hierarchy(section),
            display_curriculum_item_numbering: section.display_curriculum_item_numbering,
            instructor_view: false,
            page_link_url: &Routes.page_delivery_path(conn, :page, section_slug, &1),
            container_link_url: &Routes.page_delivery_path(conn, :container, section_slug, &1),
            user: user
          )
      end
    else
      case section do
        %Section{open_and_free: true, requires_enrollment: false} ->
          conn
          |> redirect(to: Routes.delivery_path(conn, :show_enroll, section_slug))

        _ ->
          render(conn, "not_authorized.html")
      end
    end
  end

  def container(conn, %{"section_slug" => section_slug, "revision_slug" => revision_slug}) do
    user = conn.assigns.current_user
    author = conn.assigns.current_author
    section = conn.assigns.section

    if Accounts.at_least_content_admin?(author) or Sections.is_enrolled?(user.id, section_slug) do
      container_type_id = Oli.Resources.ResourceType.id_for_container()
      page_type_id = Oli.Resources.ResourceType.id_for_page()

      instructor_view = Map.get(conn.assigns, :instructor_view, false)

      conn =
        conn
        |> put_root_layout(html: {OliWeb.LayoutView, :delivery})
        |> put_layout(html: {OliWeb.Layouts, :page})
        |> assign_preview_header()

      return_params = PreviewReturn.return_to_params(conn.assigns.instructor_preview_return)

      {page_link_url, container_link_url} =
        if instructor_view do
          {&PreviewRoutes.lesson_path(section_slug, &1, return_params),
           &PreviewRoutes.container_path(section_slug, &1, return_params)}
        else
          {&StudentUtils.lesson_live_path(section_slug, &1, return_params),
           &Routes.page_delivery_path(conn, :container, section_slug, &1, return_params)}
        end

      case Resolver.from_revision_slug(section_slug, revision_slug) do
        nil ->
          render(conn, "error.html")

        # Specifically handle the case that a page was visited with a "container" structured
        # link.  In this case, we redirect to the actual page route so that we can render it
        %Revision{resource_type_id: ^page_type_id} ->
          conn
          |> redirect(to: Routes.delivery_path(conn, :page, section_slug, revision_slug))

        # Render a container in the most efficient manner: A single resolver call for child
        # revisions based on retrieval of child data from the PreviousNextIndex cache
        %Revision{resource_type_id: ^container_type_id, title: title} = revision ->
          {:ok, {previous, next, current}, previous_next_index} =
            PreviousNextIndex.retrieve(section, revision.resource_id)

          section_resource = Sections.get_section_resource(section.id, revision.resource_id)

          numbered_revisions = Sections.get_revision_indexes(section.slug)

          render(conn, "container.html",
            user: user,
            scripts: [],
            section: section,
            title: title,
            children:
              simulate_children_nodes(current, previous_next_index, section.customizations),
            container: simulate_node(current, section.customizations),
            section_slug: section_slug,
            previous_page: previous,
            next_page: next,
            numbered_revisions: numbered_revisions,
            current_page: current,
            page_number: section_resource.numbering_index,
            instructor_view: instructor_view,
            page_link_url: page_link_url,
            container_link_url: container_link_url,
            active_page: nil,
            revision: revision,
            resource_slug: revision.slug,
            display_curriculum_item_numbering: section.display_curriculum_item_numbering,
            bib_app_params: %{
              bibReferences: []
            },
            has_scheduled_resources?: SectionResourceDepot.has_scheduled_resources?(section.id)
          )

        # Any attempt to render a valid revision that is not container or page gets an error
        _ ->
          render(conn, "error.html")
      end
    else
      case section do
        %Section{open_and_free: true, requires_enrollment: false} ->
          conn
          |> redirect(to: Routes.delivery_path(conn, :page, section_slug, revision_slug))

        _ ->
          render(conn, "not_authorized.html")
      end
    end
  end

  # Route to render adaptive pages in a full screen mode with no torus navigation.
  # Used within an iframe when the adaptive page is embedded in a torus page.
  def page_fullscreen(
        conn,
        %{"section_slug" => section_slug, "revision_slug" => revision_slug}
      ) do
    user = conn.assigns.current_user
    section = conn.assigns.section
    datashop_session_id = Plug.Conn.get_session(conn, :datashop_session_id)

    if Sections.is_enrolled?(user.id, section_slug) do
      # Adaptive pages run without query params, so the Return destination is handed off through
      # the session by the redirect that opened this page (see RedirectByAttemptState). The iframe
      # of an adaptive page with chrome also lands here; the page around it already shows the
      # preview header, so only the full-screen adaptive lesson renders it.
      conn =
        case String.contains?(conn.request_path, "/adaptive_lesson/") do
          true -> assign_preview_header(conn, handed_off_return_to(conn, revision_slug))
          false -> conn
        end

      context = PageContext.create_for_visit(section, revision_slug, user, datashop_session_id)

      # Fullscreen lessons bypass LessonLive. Check expiry here, after access checks,
      # so an active attempt cannot be stranded on the prologue.
      with %{
             page: %{graded: true},
             review_mode: false,
             resource_attempts: [%{lifecycle_state: :active} = attempt | _]
           } <- context,
           {:expired, _} <-
             Settings.InProgressDeadlines.check_expiry(attempt, context.effective_settings) do
        # The adaptive URL omits query params. Carry the validated preview destination
        # from the session handoff back to the prologue when the attempt ends.
        return_params = PreviewReturn.put_return_to([], conn.assigns[:instructor_preview_return])
        prologue = StudentUtils.prologue_live_path(section_slug, revision_slug, return_params)

        case PageLifecycle.finalize(
               section_slug,
               attempt.attempt_guid,
               datashop_session_id,
               {:auto, user.id}
             ) do
          {:ok, summary} ->
            if section.grade_passback_enabled do
              PageLifecycle.GradeUpdateWorker.create(
                section.id,
                summary.resource_access.id,
                :inline
              )
            end

            redirect(conn, to: prologue)

          {:error, {:already_submitted}} ->
            redirect(conn, to: prologue)

          {:error, {:deadline_changed, _, _}} ->
            # Reload the full page context using the settings that won the race.
            redirect(conn, to: conn.request_path)

          {:error, _} ->
            send_resp(conn, 500, "Unable to finalize page")
        end
      else
        _ -> render_adaptive_fullscreen_content(context, conn, section_slug, false)
      end
    else
      render(conn, "not_authorized.html")
    end
  end

  def page(conn, %{"section_slug" => section_slug, "revision_slug" => revision_slug}) do
    # redirect request to old page view to the new lesson live view
    conn
    |> redirect(to: ~p"/sections/#{section_slug}/lesson/#{revision_slug}")
  end

  def render_content_html(
        %{section_slug: section_slug},
        %{"displayApplicationChrome" => true, "advancedDelivery" => true} = content,
        page_slug
      ) do
    # Render the internal page iframe for adaptive delivery within the torus navigation
    AdaptiveIFrame.delivery(section_slug, page_slug, content)
  end

  def render_content_html(render_context, content, _page_slug) do
    # Render a basic page content.  This is the default for all pages that do not have
    # displayApplicationChrome set to true
    Page.render(render_context, content, Page.Html)
  end

  def render_content_text(render_context, content, _page_slug) do
    # Render a basic page content.

    Page.render(render_context, content, Page.Markdown) |> :erlang.iolist_to_binary()
  end

  # Matches a not-started page that displays the "start attempt" button
  defp render_page(
         %PageContext{
           progress_state: :not_started,
           page: page,
           user: user,
           resource_attempts: resource_attempts,
           effective_settings: effective_settings
         } = context,
         conn,
         section_slug,
         _instructor_view
       ) do
    section = conn.assigns.section

    # Only consider graded attempts
    resource_attempts = Enum.filter(resource_attempts, fn a -> a.revision.graded == true end)
    attempts_taken = length(resource_attempts)

    instructor_view = Map.get(conn.assigns, :instructor_view, false)

    # The Oli.Plugs.MaybeGatedResource plug sets the blocking_gates assign if there is a blocking
    # gate that prevents this learning from starting another attempt of this resource
    blocking_gates = Map.get(conn.assigns, :blocking_gates, [])

    new_attempt_allowed =
      Settings.new_attempt_allowed(
        effective_settings,
        attempts_taken,
        blocking_gates
      )

    allow_attempt? = new_attempt_allowed == {:allowed}

    message =
      case new_attempt_allowed do
        {:blocking_gates} ->
          Oli.Delivery.Gating.details(blocking_gates, format_datetime: format_datetime_fn(conn))

        {:no_attempts_remaining} ->
          "You have no attempts remaining out of #{effective_settings.max_attempts} total attempt#{plural(effective_settings.max_attempts)}."

        {:before_start_date} ->
          before_start_date_message(conn, effective_settings)

        {:end_date_passed} ->
          "The deadline for this assignment has passed."

        {:allowed} ->
          if effective_settings.max_attempts == 0 do
            "You can take this scored page an unlimited number of times"
          else
            attempts_remaining = effective_settings.max_attempts - attempts_taken

            "You have #{attempts_remaining} attempt#{plural(attempts_remaining)} remaining out of #{effective_settings.max_attempts} total attempt#{plural(effective_settings.max_attempts)}."
          end
      end

    conn =
      conn
      |> put_root_layout(html: {OliWeb.LayoutView, :delivery})
      |> put_layout(html: {OliWeb.Layouts, :page})

    resource_attempts =
      Enum.filter(resource_attempts, fn r -> r.date_submitted != nil end)
      |> Enum.sort(fn r1, r2 ->
        DateTime.before?(r1.date_submitted, r2.date_submitted)
      end)

    {:ok, {previous, next, current}, _} = PreviousNextIndex.retrieve(section, page.resource_id)

    resource_access = Core.get_resource_access(page.resource_id, section.slug, user.id)

    section_resource = Sections.get_section_resource(section.id, page.resource_id)

    numbered_revisions = Sections.get_revision_indexes(section.slug)

    render(conn, "prologue.html", %{
      license: context.license,
      user: user,
      resource_access: resource_access,
      section_slug: section_slug,
      scripts: Activities.get_activity_scripts(),
      instructor_view: instructor_view,
      resource_attempts: resource_attempts,
      previous_page: previous,
      next_page: next,
      numbered_revisions: numbered_revisions,
      current_page: current,
      page_number: section_resource.numbering_index,
      title: context.page.title,
      allow_attempt?: allow_attempt?,
      message: message,
      resource_id: page.resource_id,
      slug: context.page.slug,
      max_attempts: effective_settings.max_attempts,
      effective_settings: effective_settings,
      requires_password?:
        effective_settings.password != nil and effective_settings.password != "",
      section: section,
      page_link_url: &Routes.page_delivery_path(conn, :page, section_slug, &1),
      container_link_url: &Routes.page_delivery_path(conn, :container, section_slug, &1),
      revision: context.page,
      resource_slug: context.page.slug,
      bib_app_params: %{
        bibReferences: context.bib_revisions
      },
      has_scheduled_resources?: SectionResourceDepot.has_scheduled_resources?(section.id)
    })
  end

  # Handles the 2 cases of adaptive delivery
  #  1. A fullscreen chromeless version
  #  2. A version inside the torus navigation with an iframe pointing to #1
  defp render_page(
         %PageContext{
           page: %{
             content:
               %{
                 "advancedDelivery" => true
               } = content
           }
         } = context,
         conn,
         section_slug,
         instructor_view
       ) do
    case Map.get(content, "displayApplicationChrome", false) do
      false ->
        render_adaptive_fullscreen_content(context, conn, section_slug, instructor_view)

      _ ->
        render_page_body(context, conn, section_slug)
    end
  end

  defp render_page(
         %PageContext{progress_state: :error},
         conn,
         _section_slug,
         _instructor_view
       ) do
    render(conn, "error.html")
  end

  # This case handles :in_progress and :revised progress states, in addition to
  # handling ungraded pages and review mode
  defp render_page(
         context,
         conn,
         section_slug,
         _instructor_view
       ) do
    render_page_body(context, conn, section_slug)
  end

  # This renders the page with navigation and the content inside it. The content might be either
  # core torus content or an iframe pointing to adaptive content which is determined in render_content_html
  def render_page_body(
        %PageContext{
          user: user,
          effective_settings: effective_settings,
          page: %{content: content}
        } = context,
        conn,
        section_slug
      ) do
    section = conn.assigns.section

    section_resource = Sections.get_section_resource(section.id, context.page.resource_id)

    instructor_view = Map.get(conn.assigns, :instructor_view, false)

    base_project_attributes = Sections.get_section_attributes(section)

    {submitted_surveys, resettable_surveys} =
      PageContent.survey_activities(hd(context.resource_attempts).content)
      |> Enum.reduce({%{}, %{}}, fn {survey_id, activity_ids}, {submitted_acc, resettable_acc} ->
        {survey_submitted, survey_resettable} =
          Enum.reduce_while(activity_ids, {true, true}, fn id, {_, resettable} ->
            case Map.get(context.activities, id) do
              %{
                lifecycle_state: lifecycle_state,
                has_more_attempts: has_more_attempts
              }
              when lifecycle_state in [:submitted, :evaluated] ->
                {:cont, {true, resettable && has_more_attempts == true}}

              _ ->
                {:halt, {false, false}}
            end
          end)

        {
          Map.put(submitted_acc, survey_id, survey_submitted),
          Map.put(resettable_acc, survey_id, survey_resettable)
        }
      end)

    {base_project_slug, enrollment} =
      Oli.Delivery.Sections.get_alternatives_render_context(
        section.id,
        user && user.id
      )

    render_context = %Context{
      # Allow admin authors to review student work
      enrollment: enrollment,
      user:
        if is_nil(user) do
          conn.assigns.current_author
        else
          user
        end,
      institution_id: section.institution_id,
      project_id: section.base_project_id,
      section_id: section.id,
      section_slug: section_slug,
      project_slug: base_project_slug,
      resource_attempt: hd(context.resource_attempts),
      mode:
        if context.review_mode do
          :review
        else
          :delivery
        end,
      activity_map: context.activities,
      resource_summary_fn: &Resources.resource_summary(&1, section_slug, Resolver),
      alternatives_groups_fn: fn -> Resources.alternatives_groups(section_slug, Resolver) end,
      alternatives_selector_fn: &Resources.Alternatives.select/2,
      extrinsic_read_section_fn: &Oli.Delivery.ExtrinsicState.read_section/3,
      bib_app_params: context.bib_revisions,
      submitted_surveys: submitted_surveys,
      resettable_surveys: resettable_surveys,
      historical_attempts: context.historical_attempts,
      learning_language: base_project_attributes.learning_language,
      effective_settings: effective_settings,
      page_link_params: [],
      internal_link_url: &StudentUtils.lesson_live_path(section_slug, &1)
    }

    this_attempt = context.resource_attempts |> hd

    attempt_content =
      if Enum.any?(this_attempt.errors, fn e ->
           e == "Selection failed to fulfill: no values provided for expression"
         end) and context.is_student do
        %{"model" => []}
      else
        this_attempt.content
      end

    render_context = %Context{
      render_context
      | learning_objectives:
          LearningObjectivesPageElement.prepare_render_payload(
            section,
            context.page.resource_id,
            attempt_content,
            render_context.user
          )
    }

    html = render_content_html(render_context, attempt_content, context.page.slug)

    # Cache the page as text to allow the AI agent LV to access it.
    page_as_text = render_content_text(render_context, attempt_content, context.page.slug)
    Oli.Converstation.PageContentCache.put(context.page.id, page_as_text)

    conn =
      conn
      |> put_root_layout(html: {OliWeb.LayoutView, :delivery})
      |> put_layout(html: {OliWeb.Layouts, :page})

    all_activities = Activities.list_activity_registrations()

    {:ok, {previous, next, current}, _} =
      PreviousNextIndex.retrieve(section, context.page.resource_id)

    resource_attempt = hd(context.resource_attempts)

    adaptive = Map.get(content, "advancedDelivery", false)

    numbered_revisions = Sections.get_revision_indexes(section.slug)

    # For testing, you can uncomment to introduce a time out
    # effective_settings = %{effective_settings | time_limit: 2, late_submit: :disallow}

    render(
      conn,
      "page.html",
      %{
        license: context.license,
        user: user,
        adaptive: adaptive,
        context: context,
        page: context.page,
        review_mode: context.review_mode,
        progress_state: context.progress_state,
        section_slug: section_slug,
        scripts: Enum.map(all_activities, fn a -> a.delivery_script end),
        instructor_view: instructor_view,
        activity_type_slug_mapping:
          Enum.reduce(all_activities, %{}, fn a, m -> Map.put(m, a.id, a.slug) end),
        previous_page: previous,
        next_page: next,
        numbered_revisions: numbered_revisions,
        current_page: current,
        page_number: section_resource.numbering_index,
        title: context.page.title,
        graded: context.page.graded,
        activity_count: map_size(context.activities),
        auto_finalize_single_embedded: auto_finalize_single_embedded?(context),
        html: html,
        objectives: context.objectives,
        slug: context.page.slug,
        resource_attempt: resource_attempt,
        attempt_guid: resource_attempt.attempt_guid,
        latest_attempts: context.latest_attempts,
        section: section,
        children: context.page.children,
        show_feedback: Settings.show_feedback?(effective_settings),
        page_link_url: &Routes.page_delivery_path(conn, :page, section_slug, &1),
        container_link_url: &Routes.page_delivery_path(conn, :container, section_slug, &1),
        revision: context.page,
        resource_slug: context.page.slug,
        bib_app_params: %{
          bibReferences: context.bib_revisions
        },
        collab_space_config: effective_settings.collab_space_config,
        is_instructor: context.is_instructor,
        is_student: context.is_student,
        scheduling_type: section_resource.scheduling_type,
        time_limit: effective_settings.time_limit,
        attempt_start_time: resource_attempt.inserted_at |> to_epoch,
        effective_end_time:
          Settings.determine_effective_deadline(resource_attempt, effective_settings)
          |> to_epoch,
        end_date: effective_settings.end_date,
        auto_submit: effective_settings.late_submit == :disallow,
        # TODO: implement reading time estimation
        est_reading_time: nil,
        has_scheduled_resources?: SectionResourceDepot.has_scheduled_resources?(section.id),
        show_sidebar: true
      }
    )
  end

  defp auto_finalize_single_embedded?(%{
         review_mode: false,
         effective_settings: %{batch_scoring: true},
         activities: activities
       })
       when is_map(activities) do
    case Map.values(activities) do
      [%{delivery_element: "oli-embedded-delivery", lifecycle_state: :active}] -> true
      _ -> false
    end
  end

  defp auto_finalize_single_embedded?(_), do: false

  # Renders an adaptive page fullscreen with no torus nav around it.
  #   Used in adaptive delivery full screen mode and when displayApplicationChrome is true
  #   inside an iframe.
  defp render_adaptive_fullscreen_content(
         context,
         conn,
         section_slug,
         instructor_view
       ) do
    # Disable idle timeout for all adaptive/chromeless rendering.
    # Adaptive pages should match basic Torus page behavior without session timeout.
    screen_idle_timeout_disabled? = true

    section = conn.assigns.section

    author = conn.assigns[:current_author]

    layout = "chromeless.html"

    conn = put_root_layout(conn, {OliWeb.LayoutView, layout})

    resource_attempt = Enum.at(context.resource_attempts, 0)

    {:ok, {previous, next, current}, _} =
      PreviousNextIndex.retrieve(section, context.page.resource_id)

    previous_url = url_from_desc(conn, section_slug, previous)
    next_url = url_from_desc(conn, section_slug, next)

    activity_types = Activities.activities_for_section()

    section_resource = Sections.get_section_resource(section.id, context.page.resource_id)

    numbered_revisions = Sections.get_revision_indexes(section.slug)

    # In review mode the context user is the attempt owner, not the viewer. Reviewing
    # one's own attempt (as in Student Preview) must not show the instructor tools.
    reviewing_own_attempt =
      context.review_mode and context.user.id == conn.assigns.current_user.id

    render(conn, "advanced_delivery.html", %{
      app_params:
        %{
          activityTypes: activity_types,
          resourceId: context.page.resource_id,
          sectionSlug: section_slug,
          userId: context.user.id,
          userName: context.user.name,
          pageTitle: context.page.title,
          pageSlug: context.page.slug,
          graded: context.page.graded,
          content:
            build_page_content(context.page.content, Plug.Conn.get_session(conn, :request_path)),
          resourceAttemptState: Core.fetch_extrinsic_state(resource_attempt),
          resourceAttemptGuid: resource_attempt.attempt_guid,
          resourceAttemptNumber: resource_attempt.attempt_number,
          currentServerTime: DateTime.utc_now() |> to_epoch,
          effectiveEndTime:
            Settings.determine_effective_deadline(
              resource_attempt,
              context.effective_settings
            )
            |> to_epoch,
          lateSubmit: context.effective_settings.late_submit,
          activityGuidMapping: context.activities,
          signoutUrl: unless(screen_idle_timeout_disabled?, do: ~p"/users/log_out"),
          previousPageURL: previous_url,
          nextPageURL: next_url,
          previewMode: instructor_view,
          reviewMode: context.review_mode,
          overviewURL: ~p"/sections/#{section_slug}",
          finalizeGradedURL:
            Routes.page_lifecycle_path(
              conn,
              :transition
            ),
          blobStorageProvider:
            if Application.get_env(:oli, :blob_storage)[:use_deprecated_api] == false do
              "new"
            else
              "deprecated"
            end,
          screenIdleTimeOutInSeconds:
            if(screen_idle_timeout_disabled?,
              do: 0,
              else: String.to_integer(System.get_env("SCREEN_IDLE_TIMEOUT_IN_SECONDS", "1800"))
            ),
          isAuthor: !is_nil(author),
          isAdmin: Accounts.is_admin?(author),
          isInstructor: context.is_instructor,
          reviewingOwnAttempt: reviewing_own_attempt,
          debuggerURL:
            if context.review_mode && !reviewing_own_attempt &&
                 Accounts.at_least_content_admin?(author) do
              ~p"/sections/#{section_slug}/debugger/#{resource_attempt.attempt_guid}"
            end
        }
        |> SecureAssessment.adaptive_params(conn.assigns[:user_session]),
      bib_app_params: %{
        bibReferences: context.bib_revisions
      },
      activity_type_slug_mapping: %{},
      activity_types: activity_types,
      additional_stylesheets: Map.get(context.page.content, "additionalStylesheets", []),
      graded: context.page.graded,
      latest_attempts: %{},
      mount_dialogue_window?:
        !Map.get(context.page.content, "displayApplicationChrome", false) and
          not (context.review_mode and section_resource.secure_delivery),
      next_page: next,
      current_page: current,
      numbered_revisions: numbered_revisions,
      page_number: section_resource.numbering_level,
      user_id: context.user.id,
      next_url: next_url,
      part_scripts: PartComponents.get_part_component_scripts(:delivery_script),
      instructor_view: instructor_view,
      previous_url: previous_url,
      previous_page: previous,
      resource_attempt_guid: resource_attempt.attempt_guid,
      resource_id: context.page.resource_id,
      section: section,
      page_link_url: &Routes.page_delivery_path(conn, :page, section_slug, &1),
      container_link_url: &Routes.page_delivery_path(conn, :container, section_slug, &1),
      revision: context.page,
      resource_slug: context.page.slug,
      section_slug: section_slug,
      slug: context.page.slug,
      scripts: Activities.get_activity_scripts(:delivery_script),
      title: context.page.title
    })
  end

  _docp = """
  In case there is a request path we add that path in the page content as 'backUrl'.
  This backUrl aims to return the student to the page they were on
  before they accessed the page we are building (i.e. the "Learn", "Home" or "Schedule" page)
  """

  defp build_page_content(content, request_path) when request_path in ["", nil], do: content
  defp build_page_content(content, request_path), do: Map.put(content, "backUrl", request_path)

  defp to_epoch(nil), do: nil

  defp to_epoch(date_time) do
    date_time
    |> DateTime.to_unix(:second)
    |> Kernel.*(1000)
  end

  # ----------------------------------------------------------
  # PREVIEW

  def index_preview(conn, %{"section_slug" => section_slug}) do
    current_user = conn.assigns.current_author || conn.assigns.current_user

    section =
      conn.assigns.section
      |> Oli.Repo.preload([:base_project, :root_section_resource])

    revision = DeliveryResolver.root_container(section_slug)

    effective_settings =
      Settings.get_combined_settings(
        revision,
        section.id,
        current_user.id
      )

    render(conn, "index.html",
      title: section.title,
      description: section.description,
      section_slug: section_slug,
      hierarchy: Sections.build_hierarchy(section),
      display_curriculum_item_numbering: section.display_curriculum_item_numbering,
      instructor_view: true,
      page_link_url: &PreviewRoutes.lesson_path(section_slug, &1),
      container_link_url: &Routes.page_delivery_path(conn, :container_preview, section_slug, &1),
      independent_learner: true,
      collab_space_config: effective_settings.collab_space_config,
      revision_slug: revision.slug,
      is_instructor: false,
      is_student: false,
      current_user_id: current_user.id,
      scheduled_dates:
        Sections.get_resources_scheduled_dates_for_student(section_slug, current_user.id),
      context: conn.assigns[:ctx],
      has_scheduled_resources?: SectionResourceDepot.has_scheduled_resources?(section.id)
    )
  end

  def exploration_preview(conn, %{"section_slug" => section_slug}) do
    section =
      conn.assigns.section
      |> Oli.Repo.preload([:base_project, :root_section_resource])

    render(conn, "exploration.html",
      title: section.title,
      description: section.description,
      section_slug: section_slug,
      hierarchy: Sections.build_hierarchy(section),
      display_curriculum_item_numbering: section.display_curriculum_item_numbering,
      instructor_view: true,
      page_link_url: &Routes.page_delivery_path(conn, :page, section_slug, &1),
      container_link_url: &Routes.page_delivery_path(conn, :container, section_slug, &1)
    )
  end

  def deliberate_practice_preview(conn, %{"section_slug" => section_slug}) do
    section =
      conn.assigns.section
      |> Oli.Repo.preload([:base_project, :root_section_resource])

    render(conn, "deliberate_practice.html",
      title: section.title,
      description: section.description,
      section_slug: section_slug,
      hierarchy: Sections.build_hierarchy(section),
      display_curriculum_item_numbering: section.display_curriculum_item_numbering,
      instructor_view: true,
      page_link_url: &Routes.page_delivery_path(conn, :page, section_slug, &1),
      container_link_url: &Routes.page_delivery_path(conn, :container, section_slug, &1)
    )
  end

  def discussion_preview(conn, %{"section_slug" => section_slug}) do
    section =
      conn.assigns.section
      |> Oli.Repo.preload([:base_project, :root_section_resource])

    render(conn, "discussion.html",
      title: section.title,
      description: section.description,
      section_id: section.id,
      section_slug: section_slug,
      hierarchy: Sections.build_hierarchy(section),
      display_curriculum_item_numbering: section.display_curriculum_item_numbering,
      instructor_view: true,
      page_link_url: &Routes.page_delivery_path(conn, :page, section_slug, &1),
      container_link_url: &Routes.page_delivery_path(conn, :container, section_slug, &1),
      user: conn.assigns.current_user || conn.assigns.current_author
    )
  end

  def assignments_preview(conn, %{"section_slug" => section_slug}) do
    section = conn.assigns.section
    user = conn.assigns.current_user || conn.assigns.current_author

    render(
      conn,
      "assignments.html",
      title: section.title,
      assignments: Sections.get_graded_pages(section_slug, user.id),
      section_slug: section_slug,
      instructor_view: true,
      format_datetime_fn: format_datetime_fn(conn)
    )
  end

  def container_preview(conn, %{"section_slug" => section_slug, "revision_slug" => revision_slug}) do
    conn
    |> assign(:instructor_view, true)
    |> container(%{"section_slug" => section_slug, "revision_slug" => revision_slug})
  end

  def page_preview(
        conn,
        %{
          "section_slug" => section_slug,
          "revision_slug" => revision_slug
        }
      ) do
    instructor_preview? = instructor_preview_request?(conn)

    case Resolver.from_revision_slug(section_slug, revision_slug) do
      revision when not instructor_preview? ->
        redirect(conn,
          to:
            StudentUtils.lesson_live_path(
              section_slug,
              revision.slug,
              delivery_redirect_params(conn)
            )
        )

      %{content: %{"advancedDelivery" => true}} = revision ->
        case conn.assigns.current_user do
          nil ->
            # instructor preview and user is nil, simply render a "preview unsupported" message for now
            section = conn.assigns.section

            {:ok, {previous, next, current}, _} =
              PreviousNextIndex.retrieve(section, revision.resource_id)

            html =
              ~s|<div class="text-center"><em>Instructor preview of adaptive activities by admin accounts is not supported</em></div>|

            effective_settings =
              Settings.get_combined_settings(
                revision,
                section.id
              )

            numbered_revisions = Sections.get_revision_indexes(section.slug)

            conn
            |> put_root_layout({OliWeb.LayoutView, :delivery})
            |> put_layout(html: {OliWeb.Layouts, :page})
            |> render(
              "instructor_page_preview.html",
              %{
                user: nil,
                summary: %{title: section.title},
                section_slug: section_slug,
                scripts: [],
                instructor_view: true,
                previous_page: previous,
                next_page: next,
                page_number: 1,
                graded: false,
                review_mode: false,
                numbered_revisions: numbered_revisions,
                current_page: current,
                title: revision.title,
                html: html,
                objectives: [],
                section: section,
                revision: revision,
                page_link_url: &PreviewRoutes.lesson_path(section_slug, &1),
                container_link_url:
                  &Routes.page_delivery_path(conn, :container_preview, section_slug, &1),
                resource_slug: revision.slug,
                display_curriculum_item_numbering: section.display_curriculum_item_numbering,
                bib_app_params: %{
                  bibReferences: []
                },
                collab_space_config: effective_settings.collab_space_config,
                is_instructor: true,
                is_student: false,
                has_scheduled_resources?:
                  SectionResourceDepot.has_scheduled_resources?(section.id),
                instructor_preview_return: resolve_preview_return(conn)
              }
            )

          user ->
            activity_types = Activities.activities_for_section()

            render_advanced_page_preview(
              conn,
              section_slug,
              revision,
              user,
              revision.content,
              revision.graded,
              activity_types,
              is_instructor: instructor_preview?
            )
        end

      revision ->
        redirect(conn,
          to:
            PreviewRoutes.lesson_path(
              section_slug,
              revision.slug,
              preview_lesson_redirect_params(conn)
            )
        )
    end
  end

  defp instructor_preview_request?(conn) do
    authorized_instructor_preview?(conn)
  end

  defp authorized_instructor_preview?(conn) do
    section_slug = preview_section_slug(conn)

    Accounts.is_admin?(conn.assigns[:current_author]) or
      Sections.is_instructor?(conn.assigns[:current_user], section_slug)
  end

  defp safe_preview_return_to(conn) do
    section_slug = preview_section_slug(conn)
    return_to = conn.query_params["return_to"] || conn.params["return_to"]

    cond do
      not is_binary(section_slug) -> nil
      not is_binary(return_to) -> nil
      return_to == "" -> nil
      PreviewReturn.sanitize_return_to(return_to, section_slug) == return_to -> return_to
      true -> nil
    end
  end

  defp preview_section_slug(%{params: %{"section_slug" => section_slug}}), do: section_slug
  defp preview_section_slug(%{assigns: %{section: %{slug: section_slug}}}), do: section_slug
  defp preview_section_slug(_conn), do: nil

  defp preview_lesson_redirect_params(conn) do
    preview_redirect_params(conn.params["section_slug"], conn.query_params, conn.params)
  end

  defp delivery_redirect_params(conn) do
    conn.query_params
    |> Map.take(["request_path", "selected_view", "sidebar_expanded"])
    |> Enum.reject(fn {_key, value} -> is_nil(value) or value == "" end)
    |> Map.new()
  end

  defp preview_redirect_params(section_slug, query_params, body_params) do
    query_params
    |> Map.take(["return_to"])
    |> Map.merge(Map.take(body_params, ["page", "return_to"]))
    |> reject_unsafe_preview_return_to(section_slug)
    |> Enum.reject(fn {_key, value} -> is_nil(value) or value == "" end)
    |> Map.new()
  end

  defp reject_unsafe_preview_return_to(
         %{"return_to" => "/" <> _ = return_to} = params,
         section_slug
       ) do
    prefix = "/sections/#{section_slug}"

    cond do
      String.starts_with?(return_to, "//") -> Map.drop(params, ["return_to"])
      return_to == prefix -> params
      String.starts_with?(return_to, prefix <> "/") -> params
      true -> Map.drop(params, ["return_to"])
    end
  end

  defp reject_unsafe_preview_return_to(params, _section_slug),
    do: Map.drop(params, ["return_to"])

  def adaptive_screen_preview(
        conn,
        %{
          "section_slug" => section_slug,
          "page_revision_slug" => page_revision_slug,
          "revision_slug" => revision_slug
        }
      ) do
    activity_types = Activities.activities_for_section()
    attempt_guid = conn.params["attempt_guid"]
    author = conn.assigns[:current_author]
    is_admin? = Accounts.at_least_content_admin?(author)

    with {:ok, page_revision, screen_revision} <-
           resolve_adaptive_preview_revisions(
             conn.params,
             section_slug,
             page_revision_slug,
             revision_slug
           ),
         %{activity_type_id: activity_type_id} <- screen_revision,
         %{slug: "oli_adaptive"} <- Enum.find(activity_types, &(&1.id == activity_type_id)),
         %{content: %{"advancedDelivery" => true}} <- page_revision,
         user when not is_nil(user) <- current_preview_user(conn) do
      case attempt_guid do
        guid when is_binary(guid) and guid != "" ->
          render_adaptive_screen_review_preview(
            conn,
            section_slug,
            page_revision,
            screen_revision,
            user,
            guid,
            is_admin?,
            activity_types
          )

        _ ->
          render_advanced_page_preview(
            conn,
            section_slug,
            page_revision,
            user,
            build_adaptive_single_screen_preview_content(page_revision, screen_revision),
            page_revision.graded,
            activity_types,
            review_mode: true
          )
      end
    else
      _ ->
        render(conn, "error.html")
    end
  end

  defp render_advanced_page_preview(
         conn,
         section_slug,
         revision,
         user,
         content,
         graded,
         activity_types,
         opts
       ) do
    section = conn.assigns.section

    conn
    |> put_root_layout({OliWeb.LayoutView, "chromeless.html"})
    |> put_view(OliWeb.ResourceView)
    |> render("advanced_page_preview.html",
      user: user,
      additional_stylesheets: Map.get(revision.content, "additionalStylesheets", []),
      activity_types: activity_types,
      scripts: Activities.get_activity_scripts(:delivery_script),
      part_scripts: PartComponents.get_part_component_scripts(:delivery_script),
      project_slug: section_slug,
      title: revision.title,
      instructor_view: true,
      instructor_preview_shell?: true,
      display_curriculum_item_numbering: section.display_curriculum_item_numbering,
      app_params: %{
        activityTypes: activity_types,
        resourceId: revision.resource_id,
        sectionSlug: section_slug,
        userId: user.id,
        pageSlug: revision.slug,
        pageTitle: revision.title,
        content: preview_content_with_back_url(content, conn),
        graded: graded,
        resourceAttemptState: Keyword.get(opts, :resource_attempt_state),
        resourceAttemptGuid: Keyword.get(opts, :resource_attempt_guid),
        activityGuidMapping: Keyword.get(opts, :activity_guid_mapping),
        previousPageURL: nil,
        nextPageURL: nil,
        previewMode: Keyword.get(opts, :instructor_view, true),
        reviewMode: Keyword.get(opts, :review_mode, false),
        preserveCapiIframeSize: Keyword.get(opts, :preserve_capi_iframe_size, false),
        isInstructor: Keyword.get(opts, :is_instructor, true)
      },
      instructor_preview_return: resolve_preview_return(conn),
      preview_switch_path:
        PreviewViewSwitch.path(
          request_path_with_query(conn),
          section_slug,
          :instructor,
          explicit_preview_return(conn)
        )
    )
  end

  defp render_adaptive_screen_review_preview(
         conn,
         section_slug,
         page_revision,
         screen_revision,
         user,
         attempt_guid,
         is_admin?,
         activity_types
       ) do
    page_context = PageContext.create_for_review(section_slug, attempt_guid, user, is_admin?)

    resource_attempt = hd(page_context.resource_attempts)

    activity_guid_mapping =
      Map.take(page_context.activities, [screen_revision.resource_id])

    resource_attempt_state = Core.fetch_extrinsic_state(resource_attempt)

    render_advanced_page_preview(
      conn,
      section_slug,
      page_revision,
      user,
      build_adaptive_single_screen_preview_content(
        page_revision,
        screen_revision,
        sequence_id:
          extract_sequence_id_for_screen(
            Map.get(resource_attempt, :content, %{}),
            screen_revision.resource_id
          )
      ),
      page_revision.graded,
      activity_types,
      instructor_view: false,
      review_mode: true,
      preserve_capi_iframe_size: conn.params["preserve_capi_iframe_size"] == "true",
      resource_attempt_state: resource_attempt_state,
      resource_attempt_guid: resource_attempt.attempt_guid,
      activity_guid_mapping: activity_guid_mapping
    )
  end

  defp build_adaptive_single_screen_preview_content(page_revision, screen_revision, opts \\ []) do
    page_revision.content
    |> Map.update("custom", %{"insightsStageOnlyPreview" => true}, fn custom ->
      Map.put(custom, "insightsStageOnlyPreview", true)
    end)
    |> Map.put("model", [
      %{
        "type" => "group",
        "layout" => "deck",
        "children" => [
          %{
            "type" => "activity-reference",
            "activity_id" => screen_revision.resource_id,
            "custom" => %{
              "sequenceId" =>
                Keyword.get(opts, :sequence_id, "insights-screen-#{screen_revision.resource_id}"),
              "sequenceName" => screen_revision.title
            }
          }
        ]
      }
    ])
  end

  defp extract_sequence_id_for_screen(%{"model" => _} = content, resource_id) do
    content
    |> Oli.Resources.PageContent.flat_filter(fn item ->
      item["type"] == "activity-reference" and item["activity_id"] == resource_id
    end)
    |> List.first()
    |> case do
      %{"custom" => %{"sequenceId" => sequence_id}} when is_binary(sequence_id) -> sequence_id
      _ -> nil
    end
  end

  defp extract_sequence_id_for_screen(_, _), do: nil

  defp current_preview_user(conn),
    do: conn.assigns[:current_user] || conn.assigns[:current_author]

  defp resolve_adaptive_preview_revisions(params, section_slug, page_revision_slug, revision_slug) do
    with attempt_guid when is_binary(attempt_guid) and attempt_guid != "" <-
           params["attempt_guid"],
         {:ok, page_revision_id} <- parse_integer_param(params["page_revision_id"]),
         {:ok, screen_revision_id} <- parse_integer_param(params["screen_revision_id"]),
         %Revision{} = page_revision <- Oli.Repo.get(Revision, page_revision_id),
         %Revision{} = screen_revision <- Oli.Repo.get(Revision, screen_revision_id) do
      {:ok, page_revision, screen_revision}
    else
      _ ->
        with %Revision{} = screen_revision <-
               Resolver.from_revision_slug(section_slug, revision_slug),
             %Revision{} = page_revision <-
               Resolver.from_revision_slug(section_slug, page_revision_slug) do
          {:ok, page_revision, screen_revision}
        else
          _ -> :error
        end
    end
  end

  defp parse_integer_param(value) when is_integer(value), do: {:ok, value}

  defp parse_integer_param(value) when is_binary(value) do
    case Integer.parse(value) do
      {parsed, ""} -> {:ok, parsed}
      _ -> :error
    end
  end

  defp parse_integer_param(_), do: :error

  # ----------------------------------------------------------
  # END PREVIEW

  def start_attempt_protected(conn, params) do
    start_attempt(conn, params)
  end

  def start_attempt(conn, %{"section_slug" => section_slug, "revision_slug" => revision_slug}) do
    user = conn.assigns.current_user
    section = conn.assigns.section
    password = Map.get(conn.body_params, "password", nil)

    if Sections.is_enrolled?(user.id, section_slug) do
      revision = Resolver.from_revision_slug(section_slug, revision_slug)

      effective_settings = Settings.get_combined_settings(revision, section.id, user.id)

      case check_settings_before_attempt(conn, effective_settings, password) do
        :ok ->
          do_start_attempt(conn, section, user, revision, effective_settings)

        {:error, error_message} ->
          conn
          |> put_flash(:error, error_message)
          |> redirect(to: Routes.page_delivery_path(conn, :page, section.slug, revision.slug))
      end
    else
      render(conn, "not_authorized.html")
    end
  end

  defp check_settings_before_attempt(conn, effective_settings, received_password) do
    case Oli.Delivery.Attempts.StartAttemptPolicy.validate(effective_settings,
           password: received_password
         ) do
      :ok ->
        :ok

      {:error, :password_required} ->
        {:error, "Empty password"}

      {:error, :incorrect_password} ->
        {:error, "Incorrect password"}

      {:error, :before_start_date} ->
        {:error, before_start_date_message(conn, effective_settings)}
    end
  end

  def do_start_attempt(conn, section, user, revision, effective_settings) do
    datashop_session_id = Plug.Conn.get_session(conn, :datashop_session_id)

    activity_provider =
      Oli.Delivery.Experiments.ActivityProvider.for_page(
        &Oli.Delivery.ActivityProvider.provide/6,
        section,
        revision,
        user
      )

    # We must check gating conditions here to account for gates that activated after
    # the prologue page was rendered, and for malicious/deliberate attempts to start an attempt via
    # hitting this endpoint.
    case Oli.Delivery.Gating.blocked_by(section, user, revision.resource_id) do
      [] ->
        case PageLifecycle.start(
               revision.slug,
               section.slug,
               datashop_session_id,
               user,
               effective_settings,
               activity_provider
             ) do
          {:ok, _} ->
            redirect(conn,
              to: Routes.page_delivery_path(conn, :page, section.slug, revision.slug)
            )

          {:error, {:end_date_passed}} ->
            redirect(conn,
              to: Routes.page_delivery_path(conn, :page, section.slug, revision.slug)
            )

          {:error, {:active_attempt_present}} ->
            redirect(conn,
              to: Routes.page_delivery_path(conn, :page, section.slug, revision.slug)
            )

          {:error, {:no_more_attempts}} ->
            redirect(conn,
              to: Routes.page_delivery_path(conn, :page, section.slug, revision.slug)
            )

          _ ->
            render(conn, "error.html")
        end

      _ ->
        # In the case where a gate exists we want to redirect to this page display, which will
        # then pick up the gate and show that feedback to the user
        redirect(conn, to: Routes.page_delivery_path(conn, :page, section.slug, revision.slug))
    end
  end

  def review_attempt(
        conn,
        %{
          "section_slug" => section_slug,
          "attempt_guid" => attempt_guid
        }
      ) do
    user = conn.assigns.current_user
    author = conn.assigns[:current_author]

    section = conn.assigns.section

    is_admin? = Accounts.at_least_content_admin?(author)

    if is_admin? or
         PageLifecycle.can_access_attempt?(attempt_guid, user, section) do
      page_context = PageContext.create_for_review(section_slug, attempt_guid, user, is_admin?)

      if Oli.Delivery.Attempts.ReviewPolicy.allowed?(
           attempt_guid,
           user,
           section,
           page_context,
           is_admin?: is_admin?
         ) do
        # Only an instructor reviewing their own attempt is in Student Preview; like the adaptive
        # lesson, the review gets the Return from the session hand-off.
        conn =
          case page_context.user do
            %{id: id} when id == user.id ->
              assign_preview_header(
                conn,
                handed_off_return_to(conn, conn.params["revision_slug"])
              )

            _ ->
              conn
          end

        render_page(page_context, conn, section_slug, false)
      else
        render(conn, "not_authorized.html")
      end
    else
      render(conn, "not_authorized.html")
    end
  end

  defp plural(num) do
    if num == 1 do
      ""
    else
      "s"
    end
  end

  def export_gradebook(conn, %{"section_slug" => section_slug}) do
    section = Sections.get_section_by(slug: section_slug)

    gradebook_csv = Grading.export_csv(section)

    filename = "#{Slug.slugify(section.title)}-#{Timex.format!(Time.now(), "{YYYY}-{M}-{D}")}.csv"

    conn
    |> put_resp_header("content-type", "text/csv")
    |> send_download({:binary, gradebook_csv}, filename: filename)
  end

  def export_enrollments(conn, %{"section_slug" => section_slug}) do
    section = Sections.get_section_by_slug(section_slug)

    enrollments_csv_text = build_enrollments_text(Sections.list_enrollments(section.slug))

    cost =
      case section do
        %Section{requires_payment: true, amount: amount} ->
          {:ok, m} = Money.to_string(amount)
          m

        _ ->
          "Free"
      end

    discount =
      case section do
        %Section{
          open_and_free: false,
          blueprint_id: blueprint_id,
          lti_1p3_deployment: lti_1p3_deployment
        } ->
          case Paywall.get_discount_by!(%{
                 section_id: blueprint_id,
                 institution_id: lti_1p3_deployment.institution.id
               }) do
            nil ->
              case Paywall.get_institution_wide_discount!(lti_1p3_deployment.institution.id) do
                nil -> "N/A"
                discount -> "By Institution: #{get_discount_string(discount)}"
              end

            discount ->
              "By Product-Institution: #{get_discount_string(discount)}"
          end

        _ ->
          "N/A"
      end

    csv_text = "Cost: #{cost}\r\nDiscount #{discount}\r\n\r\n" <> enrollments_csv_text

    filename =
      "Enrollments-#{Slug.slugify(section.title)}-#{Timex.format!(Time.now(), "{YYYY}-{M}-{D}")}.csv"

    conn
    |> put_resp_content_type("text/csv")
    |> put_resp_header("content-disposition", "attachment; filename=\"#{filename}\"")
    |> send_resp(200, csv_text)
  end

  # This is for index based navigation between page
  def navigate_by_index(conn, %{"section_slug" => section_slug}) do
    user = conn.assigns.current_user
    page_number = Map.get(conn.body_params, "page_number", nil) |> safe_to_integer()
    instructor_view = Map.get(conn.body_params, "instructor_view") == "true"

    if Sections.is_enrolled?(user.id, section_slug) do
      revision = Sections.get_revision_by_index(section_slug, page_number)

      case revision do
        nil ->
          case get_req_header(conn, "referer") do
            [] ->
              conn
              |> redirect(to: ~p"/sections/#{section_slug}")

            [origin_url] ->
              conn |> put_flash(:error, "Invalid page index") |> redirect(external: origin_url)
          end

        revision ->
          redirect_path =
            if instructor_view and not Map.get(revision.content || %{}, "advancedDelivery", false) and
                 not PageDeliveryView.container?(revision) do
              PreviewRoutes.lesson_path(
                section_slug,
                revision.slug,
                preview_redirect_params(section_slug, %{}, conn.body_params)
              )
            else
              Routes.page_delivery_path(
                OliWeb.Endpoint,
                PageDeliveryView.action(instructor_view, revision),
                section_slug,
                revision.slug
              )
            end

          conn |> redirect(to: redirect_path)
      end
    else
      render(conn, "not_authorized.html")
    end
  end

  def navigate_by_index(conn, _) do
    render(conn, "not_authorized.html")
  end

  @spec safe_to_integer(String.t()) :: integer() | nil
  defp safe_to_integer(string) do
    case Integer.parse(string) do
      :error -> nil
      {integer, _} -> integer
    end
  end

  defp build_enrollments_text(enrollments) do
    learner_role = ContextRoles.get_role(:context_learner)

    rows =
      enrollments
      |> Enum.filter(fn record ->
        ContextRoles.contains_role?(record.context_roles, learner_role)
      end)
      |> Enum.map(fn record ->
        [record.user.name, record.user.email, date(record.inserted_at)]
      end)

    ([["Student name", "Student email", "Enrolled on"]] ++ rows)
    |> CSV.encode()
    |> Enum.to_list()
    |> to_string()
  end

  defp get_discount_string(%Discount{type: :percentage, percentage: percentage}),
    do: "#{percentage}%"

  defp get_discount_string(%Discount{type: :fixed_amount, amount: amount}) do
    {:ok, m} = Money.to_string(amount)
    m
  end

  defp simulate_node(
         %{
           "level" => level_str,
           "index" => index_str,
           "title" => title,
           "id" => id_str,
           "type" => type,
           "graded" => graded,
           "slug" => slug
         },
         customizations
       ) do
    %Oli.Delivery.Hierarchy.HierarchyNode{
      uuid: UUID.uuid4(),
      numbering: %Oli.Resources.Numbering{
        level: String.to_integer(level_str),
        index: String.to_integer(index_str),
        labels: customizations
      },
      revision: %{
        slug: slug,
        title: title,
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type(type),
        graded:
          if graded == "true" do
            true
          else
            false
          end
      },
      children: [],
      resource_id: String.to_integer(id_str)
    }
  end

  defp simulate_children_nodes(current, previous_next_index, customizations) do
    Enum.map(current["children"], fn s ->
      {:ok, {_, _, child}, _} =
        PreviousNextIndex.retrieve(previous_next_index, String.to_integer(s))

      child
    end)
    |> Enum.map(fn link_desc -> simulate_node(link_desc, customizations) end)
  end

  defp format_datetime_fn(conn) do
    fn datetime ->
      date(datetime, conn: conn, precision: :minutes)
    end
  end

  defp url_from_desc(_, _, nil), do: nil

  defp url_from_desc(conn, section_slug, %{"type" => "container", "slug" => slug}),
    do: Routes.page_delivery_path(conn, :container_preview, section_slug, slug)

  defp url_from_desc(_conn, section_slug, %{"type" => "page", "slug" => slug}),
    do: PreviewRoutes.lesson_path(section_slug, slug)

  defp before_start_date_message(conn, effective_settings) do
    "This assessment is not yet available. It will be available on #{date(effective_settings.start_date, conn: conn, precision: :minutes)}."
  end

  # Assigns the preview header context (view, Return destination, and the same page in the other
  # view) for controller-rendered delivery pages. Learners get `preview_view: nil`.
  defp assign_preview_header(conn, handed_off_return_to \\ nil) do
    section_slug = conn.assigns.section.slug

    case PreviewViewSwitch.preview_view(conn.assigns) do
      nil ->
        assign(conn, preview_view: nil, preview_switch_path: nil, instructor_preview_return: nil)

      preview_view ->
        preview_return = explicit_preview_return(conn, handed_off_return_to)

        assign(conn,
          preview_view: preview_view,
          instructor_preview_return: preview_return,
          preview_switch_path:
            PreviewViewSwitch.path(
              request_path_with_query(conn),
              section_slug,
              preview_view,
              preview_return
            )
        )
    end
  end

  # The Return destination given in the request, without the Customize Content fallback, so
  # navigation only carries a destination the instructor actually came from.
  defp explicit_preview_return(conn, handed_off_return_to \\ nil) do
    section_slug = preview_section_slug(conn)

    case safe_preview_return_to(conn) || safe_return_to(handed_off_return_to, section_slug) do
      nil -> nil
      return_to -> PreviewReturn.resolve(section_slug, return_to)
    end
  end

  # The Return handed off through the session by RedirectByAttemptState, only for the page it was
  # handed to.
  defp handed_off_return_to(conn, revision_slug) do
    case Plug.Conn.get_session(conn, :preview_return_to) do
      %{"revision" => ^revision_slug, "path" => return_to} -> return_to
      _other_page_or_none -> nil
    end
  end

  defp safe_return_to(return_to, section_slug) when is_binary(return_to) and return_to != "" do
    case PreviewReturn.sanitize_return_to(return_to, section_slug) do
      ^return_to -> return_to
      _unsafe -> nil
    end
  end

  defp safe_return_to(_return_to, _section_slug), do: nil

  defp request_path_with_query(%{query_string: ""} = conn), do: conn.request_path
  defp request_path_with_query(conn), do: conn.request_path <> "?" <> conn.query_string

  defp resolve_preview_return(conn) do
    section_slug = preview_section_slug(conn)

    if return_to = safe_preview_return_to(conn) do
      PreviewReturn.resolve(section_slug, return_to)
    else
      PreviewReturn.fallback_context(section_slug)
    end
  end

  defp preview_content_with_back_url(content, conn) do
    case conn.query_params["request_path"] do
      request_path when is_binary(request_path) and request_path != "" ->
        Map.put(content, "backUrl", request_path)

      _ ->
        content
    end
  end
end
