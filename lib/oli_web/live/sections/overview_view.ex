defmodule OliWeb.Sections.OverviewView do
  use OliWeb, :live_view
  use OliWeb.Common.Modal

  alias Oli.Repo.{Paging, Sorting}
  alias OliWeb.Common.{Breadcrumb, CoverImageUpload, DeleteModalNoConfirmation}
  alias OliWeb.Common.Properties.{Groups, Group, ReadOnly}
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{Section, EnrollmentBrowseOptions}
  alias Oli.Auditing.Context
  alias Oli.Delivery.Sections.Audited, as: SectionsAudited
  alias OliWeb.Router.Helpers, as: Routes
  alias OliWeb.Sections.Details.ImageUpload
  alias OliWeb.Sections.{Instructors, Mount}
  alias OliWeb.Projects.RequiredSurvey
  alias OliWeb.Live.Components.Sections.AiAssistantComponent
  alias OliWeb.Live.Components.Sections.InstructorAiRecommendationsComponent
  alias OliWeb.Live.Components.Sections.NotesComponent
  alias OliWeb.Live.Components.Sections.CourseDiscussionsComponent
  alias OliWeb.Live.Components.Sections.SectionDefaultsHelpers
  alias Oli.Repo
  alias OliWeb.Icons

  require Logger

  on_mount {OliWeb.UserAuth, :ensure_authenticated}
  on_mount OliWeb.LiveSessionPlugs.SetCtx

  def set_breadcrumbs(:admin, section) do
    OliWeb.Sections.SectionsView.set_breadcrumbs()
    |> breadcrumb(section)
  end

  def set_breadcrumbs(_, section) do
    breadcrumb([], section)
  end

  def breadcrumb(previous, section) do
    previous ++
      [
        Breadcrumb.new(%{
          full_title: "Manage",
          link: ~p"/sections/#{section.slug}/manage"
        })
      ]
  end

  @impl true
  def mount(params, session, socket) do
    section_slug =
      case params do
        :not_mounted_at_router -> Map.get(session, "section_slug")
        _ -> Map.get(params, "section_slug")
      end

    case Mount.for(section_slug, socket) do
      {:error, e} ->
        Mount.handle_error(socket, {:error, e})

      {type, user, section} ->
        updates_count =
          Sections.check_for_available_publication_updates(section)
          |> Enum.count()

        component_data = SectionDefaultsHelpers.load_component_data(section)

        %{base_project: base_project} = section |> Repo.preload(:base_project)

        show_section_created_setup = section_created_setup?(params)

        {:ok,
         assign(
           socket,
           Map.merge(component_data, %{
             roster_sync_availability:
               Oli.Delivery.RosterSync.availability(Mount.roster_sync_actor(socket), section.id),
             is_lms_or_system_admin: Mount.is_lms_or_system_admin?(user, section),
             is_admin:
               Oli.Delivery.AuthorizationPolicy.access(user, :administer_section, section),
             breadcrumbs: set_breadcrumbs(type, section),
             instructors: fetch_instructors(section),
             user: user,
             section: section,
             show_section_created_setup: show_section_created_setup,
             changeset: Section.changeset(section, %{}),
             updates_count: updates_count,
             has_submitted_attempts:
               Oli.Delivery.Attempts.ManualGrading.has_submitted_attempts(section),
             base_project: base_project
           })
         )
         |> Phoenix.LiveView.allow_upload(:cover_image,
           accept: ~w(.jpg .jpeg .png),
           max_entries: 1,
           auto_upload: true,
           max_file_size: 5_000_000
         )}
    end
  end

  @impl true
  def handle_params(params, _url, socket) do
    {:noreply, assign(socket, show_section_created_setup: section_created_setup?(params))}
  end

  defp section_created_setup?(params), do: Map.get(params, "section_created") == "true"

  defp fetch_instructors(section) do
    Sections.browse_enrollments(
      section,
      %Paging{offset: 0, limit: 50},
      %Sorting{direction: :asc, field: :name},
      %EnrollmentBrowseOptions{
        is_student: false,
        is_instructor: true,
        text_search: nil
      }
    )
    |> Enum.filter(fn u -> !u.hidden end)
  end

  attr(:user, :any)
  attr(:modal, :any, default: nil)
  attr(:breadcrumbs, :any)
  attr(:title, :string, default: "Section Details")
  attr(:section, :any, default: nil)
  attr(:instructors, :list, default: [])
  attr(:updates_count, :integer)
  attr(:has_submitted_attempts, :boolean)
  attr(:section_has_student_data, :boolean)
  attr(:show_section_created_setup, :boolean, default: false)

  def render(assigns) do
    assigns = assign(assigns, deployment: assigns.section.lti_1p3_deployment)

    ~H"""
    {render_modal(assigns)}

    <Groups.render>
      <.section_created_setup_card
        :if={@show_section_created_setup}
        section={@section}
      />
      <div
        :if={@show_section_created_setup}
        id="section-created-url-cleanup"
        class="hidden"
        phx-hook="SectionCreatedUrlCleanup"
      />

      <Group.render label="Details" description="Overview of course section details">
        <ReadOnly.render label="Course Section ID" value={@section.slug} />
        <ReadOnly.render label="Title" value={@section.title} />
        <ReadOnly.render label="Course Section Type" value={type_to_string(@section)} />
        <ReadOnly.render
          :if={@is_admin}
          label="URL"
          show_copy_btn={true}
          value={url(~p"/sections/#{@section.slug}")}
        />
        <%= unless is_nil(@deployment) do %>
          <ReadOnly.render
            label="Institution"
            type={if @is_admin, do: "link"}
            link_label={@deployment.institution.name}
            value={
              if @is_admin,
                do: Routes.institution_path(OliWeb.Endpoint, :show, @deployment.institution_id),
                else: @deployment.institution.name
            }
          />
        <% end %>
        <div class="flex flex-col form-group">
          <label>Base Project</label>
          <a
            href={~p"/workspaces/course_author/#{@base_project.slug}/overview"}
            class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
          >
            {@base_project.title}
          </a>
        </div>
        <%= unless is_nil(@section.blueprint_id) do %>
          <div class="flex flex-col form-group">
            <label>Template</label>
            <a
              href={
                Routes.live_path(
                  OliWeb.Endpoint,
                  OliWeb.Products.DetailsView,
                  @section.blueprint.slug
                )
              }
              class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
            >
              {@section.blueprint.title}
            </a>
          </div>
        <% end %>
      </Group.render>
      <Group.render label="Instructors" description="Manage users with instructor level access">
        <Instructors.render users={@instructors} />
      </Group.render>
      <Group.render label="Curriculum" description="Manage content delivered to students">
        <ul class="link-list">
          <li>
            <a
              target="_blank"
              href={
                ~p"/sections/#{@section.slug}?#{%{return_to: ~p"/sections/#{@section.slug}/manage"}}"
              }
              class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
            >
              <span>Preview Course as Student</span>
              <i class="fas fa-external-link-alt self-center ml-1" />
            </a>
          </li>
          <li>
            <a
              href={Routes.live_path(OliWeb.Endpoint, OliWeb.Delivery.RemixSection, @section.slug)}
              class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
            >
              Customize Content
            </a>
          </li>
          <li>
            <a
              href={~p"/sections/#{@section.slug}/lti_external_tools"}
              class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
            >
              LTI 1.3 External Tools
            </a>
          </li>
          <li>
            <a
              href={Routes.live_path(OliWeb.Endpoint, OliWeb.Sections.ScheduleView, @section.slug)}
              class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
            >
              Scheduling and Assessment Settings
            </a>
          </li>
          <li>
            <a
              disabled={@updates_count == 0}
              href={
                Routes.source_materials_path(
                  OliWeb.Endpoint,
                  OliWeb.Delivery.ManageSourceMaterials,
                  @section.slug
                )
              }
              class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
            >
              Manage Source Materials
              <%= if @updates_count > 0 do %>
                <span class="badge badge-primary">{@updates_count} available</span>
              <% end %>
            </a>
          </li>
        </ul>
      </Group.render>
      <Group.render
        :if={@section.certificate_enabled or @is_admin}
        label="Certificate Settings"
        description="Review certificate requirements and design. Monitor students who have been issued certificates."
        description_class="max-w-[30rem]"
      >
        <div class="flex flex-col md:col-span-8 gap-2">
          <div>
            This course <b>does {unless @section.certificate_enabled, do: "not"}</b>
            produce a certificate
          </div>
          <div>
            <a href={~p"/sections/#{@section.slug}/certificate_settings"}>
              View certificate settings
            </a>
          </div>
        </div>
      </Group.render>
      <Group.render label="Manage" description="Manage all aspects of course delivery">
        <ul class="link-list">
          <li :if={@roster_sync_availability != {:error, :unauthorized}}>
            <.link
              navigate={~p"/sections/#{@section.slug}/manage/roster_sync"}
              class="text-Text-text-link hover:underline"
            >
              {gettext("Roster Synchronization")}
            </.link>
            <span :if={match?({:error, _}, @roster_sync_availability)}>
              {gettext("LMS configuration needs attention.")}
            </span>
          </li>
          <%= if @section.open_and_free do %>
            <li>
              <a
                href={Routes.live_path(OliWeb.Endpoint, OliWeb.Sections.InviteView, @section.slug)}
                class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
              >
                Invite Students
              </a>
            </li>
          <% end %>
          <li>
            <a
              href={Routes.live_path(OliWeb.Endpoint, OliWeb.Sections.EditView, @section.slug)}
              class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
            >
              Edit Section Details
            </a>
          </li>
          <li>
            <a
              href={~p"/sections/#{@section.slug}/collaborative_spaces"}
              class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
            >
              Browse Collaborative Spaces
            </a>
          </li>

          <li>
            <button
              type="button"
              class="text-[#ef4444] hover:text-[#dc2626] dark:text-[#dc2626] dark:hover:text-[#ef4444] hover:underline pr-3 py-2"
              phx-click="show_delete_modal"
            >
              Delete Section
            </button>
          </li>
        </ul>
      </Group.render>
      <Group.render
        label="Required Survey"
        description="Show a required to students who access the course for the first time"
        description_class="max-w-[30rem]"
      >
        <%= if @show_required_section_config do %>
          <.live_component
            module={RequiredSurvey}
            actor={@user}
            project={@section}
            enabled={@section.required_survey_resource_id}
            is_section={true}
            id="section-required-survey-section"
          />
        <% else %>
          <div class="flex items-center h-full ml-8">
            <p class="m-0">
              You are not allowed to have student surveys in this resource.<br />Please contact the admin to be granted with that permission.
            </p>
          </div>
        <% end %>
      </Group.render>

      <Group.render
        label="Notes"
        description="Enable students to annotate content for saving and sharing within the class community."
      >
        <.live_component
          module={NotesComponent}
          actor={@user}
          id={"notes-#{@section.id}"}
          section={@section}
          collab_space_pages_count={@collab_space_pages_count}
          pages_count={@pages_count}
        />
      </Group.render>
      <Group.render
        label="Course Discussions"
        description="Give students a course discussion board."
      >
        <.live_component
          module={CourseDiscussionsComponent}
          actor={@user}
          id={"discussions-#{@section.id}"}
          section={@section}
          collab_space_config={@root_collab_space_config}
          root_section_resource={@root_section_resource}
        />
      </Group.render>

      <Group.render label="Scoring" description="View and manage student scores and progress">
        <ul class="link-list">
          <li>
            <a
              href={
                Routes.live_path(
                  OliWeb.Endpoint,
                  OliWeb.ManualGrading.ManualGradingView,
                  @section.slug
                )
              }
              class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
            >
              Manual Scoring
              <%= if @has_submitted_attempts do %>
                <span class="badge badge-primary">*</span>
              <% end %>
            </a>
          </li>
          <li>
            <a
              href={Routes.live_path(OliWeb.Endpoint, OliWeb.Grades.GradebookView, @section.slug)}
              class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
            >
              Assessment Scores
            </a>
          </li>

          <%= if !@section.open_and_free do %>
            <li>
              <a
                href={Routes.live_path(OliWeb.Endpoint, OliWeb.Grades.GradesLive, @section.slug)}
                class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
              >
                Manage LMS Gradebook
              </a>
            </li>
            <li>
              <a
                href={
                  Routes.live_path(
                    OliWeb.Endpoint,
                    OliWeb.Grades.FailedGradeSyncLive,
                    @section.slug
                  )
                }
                class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
              >
                View scores that failed to sync
              </a>
            </li>
            <%= if @is_lms_or_system_admin do %>
              <li>
                <a
                  href={
                    Routes.live_path(
                      OliWeb.Endpoint,
                      OliWeb.Grades.ObserveGradeUpdatesView,
                      @section.slug
                    )
                  }
                  class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
                >
                  Observe score updates in real-time
                </a>
              </li>
            <% end %>
            <li>
              <a
                href={
                  Routes.live_path(
                    OliWeb.Endpoint,
                    OliWeb.Grades.BrowseUpdatesView,
                    @section.slug
                  )
                }
                class="text-[#006CD9] hover:text-[#1B67B2] dark:text-[#4CA6FF] dark:hover:text-[#99CCFF] hover:underline"
              >
                Browse LMS Score Update Log
              </a>
            </li>
          <% end %>
        </ul>
      </Group.render>

      <Group.render
        label="Cover Image"
        description="Manage the cover image for this section. Max file size is 5 MB."
        is_last={!@is_admin}
      >
        <section>
          <ImageUpload.render
            section={@section}
            uploads={@uploads}
            changeset={to_form(@changeset)}
            upload_event="update_image"
            change="change"
            cancel_upload="cancel_upload"
          />
        </section>
      </Group.render>

      <div :if={@is_admin} class="border-t dark:border-gray-700">
        <Group.render
          label="Feature Flags"
          description="Manage scoped feature flags for this section"
        >
          <.live_component
            module={OliWeb.Components.ScopedFeatureToggleComponent}
            id="section_scoped_features"
            scopes={[:delivery, :both]}
            source_id={@section.id}
            source_type={:section}
            source={@section}
            current_author={@user}
            title="Section Features"
          />
        </Group.render>

        <Group.render
          label="AI Assistant"
          description="View and manage the AI Assistant details"
          is_last={false}
        >
          <.live_component
            module={AiAssistantComponent}
            actor={@user}
            id={"ai-assistant-#{@section.id}"}
            section={@section}
          />
          <div :if={Sections.assistant_enabled?(@section)}>
            <section class="flex flex-col space-y-4">
              <ul class="link-list">
                <li>
                  <a
                    href={~p"/sections/#{@section.slug}/assistant/conversations"}
                    class="btn btn-link"
                  >
                    Browse Student Conversations
                  </a>
                </li>
              </ul>
            </section>
          </div>
        </Group.render>
      </div>

      <div class="border-t dark:border-gray-700">
        <Group.render
          label="Instructor AI Recommendations"
          description="View and edit the prompt used to generate instructor recommendations in the learning dashboard."
          label_class="text-[#373A44] dark:text-white"
          description_class="text-[#737373]"
          is_last={true}
        >
          <.live_component
            module={InstructorAiRecommendationsComponent}
            actor={@user}
            id={"instructor-ai-recommendations-#{@section.id}"}
            section={@section}
          />
        </Group.render>
      </div>
    </Groups.render>
    """
  end

  attr :section, :map, required: true

  defp section_created_setup_card(assigns) do
    ~H"""
    <div
      id="section-created-setup-card"
      class="mb-5 rounded-2xl bg-Surface-surface-primary p-6 shadow-[0px_2px_10px_0px_rgba(0,50,99,0.10)]"
    >
      <div class="mb-4 flex justify-end">
        <button
          type="button"
          class="rounded p-1 text-Icon-icon-default hover:text-Text-text-high focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-Text-text-link"
          aria-label="Dismiss section setup message"
          phx-click="dismiss_section_created_setup"
        >
          <Icons.close_sm />
        </button>
      </div>
      <div class="grid gap-4 lg:grid-cols-[minmax(0,1fr)_1px_minmax(0,1fr)] lg:items-stretch">
        <div class="rounded-xl bg-Fill-Chip-Green p-5 shadow-sm" role="status" aria-live="polite">
          <div class="flex items-start gap-3">
            <Icons.checkmark class="h-5 w-5 shrink-0 text-Icon-icon-active" />
            <div>
              <h3 class="m-0 text-lg font-semibold leading-6 text-Text-text-high">
                Section created successfully!
              </h3>
              <p class="m-0 mt-2 text-base font-normal leading-6 text-Text-text-high">
                Your course section has been created and is ready for configuration.
              </p>
            </div>
          </div>
        </div>

        <div class="hidden w-px bg-Border-border-default lg:block" />

        <div
          id="course-setup-recommendation"
          class="rounded-xl bg-Surface-surface-background p-5 shadow-sm"
        >
          <div class="flex flex-col gap-4">
            <div class="flex min-w-0 items-start gap-3">
              <Icons.clipboard class="mt-0.5 h-5 w-5 shrink-0 text-Icon-icon-default" />
              <div>
                <h3 class="m-0 text-lg font-semibold leading-6 text-Text-text-high">
                  Course setup recommended
                </h3>
                <p class="m-0 mt-2 text-base font-normal leading-6 text-Text-text-high">
                  Review your schedule and assessment settings before students begin the course.
                </p>
              </div>
            </div>
            <div class="flex flex-wrap items-center gap-3 pl-8">
              <.link
                navigate={~p"/sections/#{@section.slug}/assessment_settings/settings/all"}
                class="torus-button primary h-9 px-4"
              >
                Review Settings
              </.link>
              <button
                type="button"
                class="btn btn-link"
                phx-click="dismiss_section_created_setup"
              >
                Dismiss
              </button>
            </div>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp type_to_string(section) do
    case section.open_and_free do
      true -> "Direct Delivery"
      _ -> "LTI"
    end
  end

  def handle_event("show_delete_modal", _params, socket) do
    section_has_student_data = Sections.has_student_data?(socket.assigns.section.slug)

    {message, action} =
      if section_has_student_data do
        {"""
           This section has student data and will be archived rather than deleted.
           Are you sure you want to archive it? You will no longer have access to the data. Archiving this section will make it so students can no longer access it.
         """, "Archive"}
      else
        {"""
           This action cannot be undone. Are you sure you want to delete this section?
         """, "Delete"}
      end

    modal_assigns = %{
      id: "delete_section_modal",
      description: message,
      entity_type: "section",
      entity_id: socket.assigns.section.id,
      delete_enabled: true,
      delete: "delete_section",
      modal_action: action
    }

    modal = fn assigns ->
      ~H"""
      <DeleteModalNoConfirmation.render {@modal_assigns} />
      """
    end

    {:noreply,
     show_modal(socket, modal,
       modal_assigns: modal_assigns,
       section_has_student_data: section_has_student_data
     )}
  end

  def handle_event("dismiss_section_created_setup", _params, socket) do
    {:noreply, assign(socket, show_section_created_setup: false)}
  end

  def handle_event("delete_section", _, socket) do
    socket = clear_flash(socket)

    socket =
      if socket.assigns.section_has_student_data ==
           Sections.has_student_data?(socket.assigns.section.slug) do
        {action_function, action} =
          if socket.assigns.section_has_student_data do
            {&SectionsAudited.archive_section/2, "archived"}
          else
            {&SectionsAudited.delete_section/2, "deleted"}
          end

        context = Context.for_actor(socket.assigns.user, source: :ui)

        case action_function.(context, socket.assigns.section) do
          {:ok, _section} ->
            socket
            |> put_flash(:info, "Section successfully #{action}.")
            |> redirect(to: ~p"/sections")

          {:error, _} ->
            put_flash(
              socket,
              :error,
              "Section couldn't be #{action}."
            )
        end
      else
        put_flash(
          socket,
          :error,
          "Section had student activity recently. It can now only be archived, please try again."
        )
      end

    {:noreply, socket |> hide_modal(modal_assigns: nil, section_has_student_data: nil)}
  end

  def handle_event("update_image", _, socket) do
    bucket_name = Application.fetch_env!(:oli, :s3_media_bucket_name)

    case CoverImageUpload.upload(
           socket,
           bucket_name,
           socket.assigns.section,
           Context.for_actor(socket.assigns.user, source: :ui)
         ) do
      {:ok, section} ->
        socket = put_flash(socket, :info, "Section changes saved")
        {:noreply, assign(socket, section: section, changeset: Section.changeset(section, %{}))}

      {:error, %Ecto.Changeset{} = changeset} ->
        socket = put_flash(socket, :error, "Couldn't update section image")
        {:noreply, assign(socket, changeset: changeset)}

      {:error, :no_upload} ->
        socket = put_flash(socket, :error, "Couldn't update section image")
        {:noreply, socket}

      {:error, payload} ->
        Logger.error("Error uploading section image to S3: #{inspect(payload)}")
        socket = put_flash(socket, :error, "Couldn't update section image")
        {:noreply, socket}
    end
  end

  def handle_event("cancel_upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :cover_image, ref)}
  end

  def handle_event("validate_image", _, socket) do
    {:noreply, socket}
  end

  # Generic flash handler for child LiveComponents
  @impl true
  def handle_info({:flash, level, message}, socket) do
    {:noreply, put_flash(socket, level, message)}
  end

  # Component sync handlers — delegated to shared helpers
  def handle_info({:section_updated, %Section{} = updated}, socket),
    do: {:noreply, SectionDefaultsHelpers.handle_section_updated(socket, :section, updated)}

  def handle_info({:notes_count_updated, count}, socket),
    do: {:noreply, SectionDefaultsHelpers.handle_notes_count_updated(socket, count)}

  def handle_info({:collab_space_config_updated, config, root_sr}, socket),
    do:
      {:noreply,
       SectionDefaultsHelpers.handle_collab_space_config_updated(socket, config, root_sr)}

  def handle_info({:scoped_feature_updated, feature_name, enabled, _source}, socket) do
    action = if enabled, do: "enabled", else: "disabled"
    message = "Feature '#{feature_name}' #{action} successfully"
    {:noreply, put_flash(socket, :info, message)}
  end

  def handle_info({:scoped_feature_error, feature_name, error_message}, socket) do
    message = "Failed to update feature '#{feature_name}': #{error_message}"
    {:noreply, put_flash(socket, :error, message)}
  end

  def handle_info({:scoped_feature_notice, type, message}, socket) do
    level = if type == :error, do: :error, else: :info
    {:noreply, put_flash(socket, level, message)}
  end
end
