defmodule OliWeb.Delivery.NewCourse do
  use OliWeb, :live_view

  on_mount {OliWeb.UserAuth, :ensure_authenticated}
  on_mount OliWeb.LiveSessionPlugs.SetCtx
  on_mount OliWeb.LiveSessionPlugs.SetSection
  on_mount OliWeb.LiveSessionPlugs.SetBrand
  on_mount OliWeb.LiveSessionPlugs.SetPreviewMode

  alias Oli.Auditing.Context
  alias Oli.Delivery.DepotCoordinator
  alias Oli.Delivery.SectionCreationRequest
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{CopyOptions, Section, SectionResourceDepot, SectionSpecification}
  alias OliWeb.Common.{Breadcrumb, Stepper, FormatDateTime}
  alias OliWeb.Common.Stepper.Step
  alias OliWeb.Components.Common
  alias OliWeb.Delivery.NewCourse.{CopyChoiceModal, CourseDetails, NameCourse, SelectSource}

  alias Phoenix.LiveView.JS

  import OliWeb.Components.Delivery.Layouts

  @context_claims "https://purl.imsglobal.org/spec/lti/claim/context"
  @resource_link_claims "https://purl.imsglobal.org/spec/lti/claim/resource_link"

  @form_id "open_and_free_form"
  def mount(params, _session, socket) do
    current_user = socket.assigns.current_user

    steps = [
      %Step{
        title: "Select your source materials",
        description: "Select the source of materials to base your course curriculum on.",
        render_fn: fn assigns -> render_step(:select_source, assigns) end,
        on_next_step: JS.push("change_step", value: %{current_step: 1})
      },
      %Step{
        title: "Name your course",
        description: "Give your course section a name, a number, and tell us how you meet.",
        render_fn: fn assigns -> render_step(:name_course, assigns) end,
        on_previous_step:
          JS.push("change_step", value: %{form_id: "name-course-form", current_step: 0}),
        on_next_step:
          JS.push("change_step", value: %{form_id: "name-course-form", current_step: 2})
      },
      %Step{
        title: "Course details",
        description:
          "If you meet as a group, let us know what days of the week your class meets. Tell us your course’s start and end dates.",
        render_fn: fn assigns -> render_step(:course_details, assigns) end,
        on_previous_step:
          JS.push("change_step", value: %{form_id: "course-details-form", current_step: 1}),
        on_next_step:
          JS.push("change_step", value: %{form_id: "course-details-form", current_step: 3}),
        next_button_label: "Create section"
      }
    ]

    # Build section specification. If a context id is provided as a param, then we are creating
    # an LTI section. Otherwise, we are creating a direct delivery section.
    section_spec =
      case params do
        %{"context_id" => context_id} ->
          SectionSpecification.lti(current_user, context_id)

        _ ->
          SectionSpecification.direct()
      end

    # Create a changeset for the section that will be used by the form.
    # Suggest a title for the course based on the LTI resource link or context title and provide
    # any reasonable default values for the course section.
    suggested_title = suggest_title(section_spec)

    changeset =
      Sections.change_section(%Section{
        title: suggested_title,
        registration_open: true,
        requires_enrollment: true,
        timezone: "US/Eastern"
      })

    {:ok,
     assign(socket,
       form_id: @form_id,
       context_id: params["context_id"],
       steps: steps,
       current_step: 0,
       current_user: current_user,
       section_spec: section_spec,
       changeset: changeset,
       copy_options: default_copy_options(),
       copy_scope: :entire_course,
       show_copy_modal?: false,
       source: nil,
       source_title: nil,
       breadcrumbs: breadcrumbs(socket.assigns.live_action),
       loading: false,
       initial_source_filter: SelectSource.parse_source_filter(params["filter"]),
       initial_query: params["query"] || "",
       initial_sort_by: parse_sort_by(params["sort_by"]),
       initial_sort_order: parse_sort_order(params["sort_order"]),
       initial_view_type: parse_view_type(params["view"])
     )}
  end

  # Defaults to `:inserted_at` (Created) rather than `:title`: "Courses are sorted by Most
  # Recent by default" is a product requirement, not just this table's own internal default
  # (`TableModel.new/2` itself defaults to Title/desc — overridden here for every first load).
  defp parse_sort_by(value) when value in ~w(title type requires_payment inserted_at),
    do: String.to_existing_atom(value)

  defp parse_sort_by(_), do: :inserted_at

  # `:desc` on `:inserted_at` means most-recently-created first ("Most Recent" default).
  defp parse_sort_order("asc"), do: :asc
  defp parse_sort_order(_), do: :desc

  defp parse_view_type("list"), do: :list
  defp parse_view_type(_), do: :card

  # `SelectSource` can remount fresh when step 0 is re-entered (each step has its own
  # `render_fn`, so the component isn't part of the tree while on another step, and Phoenix can
  # garbage-collect its state in the meantime) and re-seeds itself from `initial_*` on that
  # first load. Without re-parsing `params` here, those `initial_*` assigns would stay frozen at
  # whatever the URL was at the original page mount, so filtering/sorting/searching on step 0,
  # moving to step 1, then coming back could silently drop back to the stale initial state even
  # though the URL (kept in sync via `SelectSource`'s own `push_patch` calls) still shows the
  # current filter/sort/query/view.
  def handle_params(params, _uri, socket) do
    {:noreply,
     assign(socket,
       initial_source_filter: SelectSource.parse_source_filter(params["filter"]),
       initial_query: params["query"] || "",
       initial_sort_by: parse_sort_by(params["sort_by"]),
       initial_sort_order: parse_sort_order(params["sort_order"]),
       initial_view_type: parse_view_type(params["view"])
     )}
  end

  attr(:breadcrumbs, :any, default: [Breadcrumb.new(%{full_title: "Course Creation"})])
  attr(:is_admin, :boolean, required: true)

  def render(assigns) do
    ~H"""
    <%= case @live_action do %>
      <% :admin -> %>
      <% _ -> %>
        <.header
          ctx={@ctx}
          section={@section}
          instructor_view={@instructor_view}
          is_admin={@is_admin}
          include_logo
        />
    <% end %>
    <div
      id={@form_id}
      phx-hook="SubmitForm"
      class={[
        "h-[calc(100vh-56px)]",
        if(@live_action == :admin, do: "mt-14")
      ]}
    >
      <.live_component
        id="course_creation_stepper"
        module={Stepper}
        variant={:course_creation}
        on_cancel={JS.push("redirect_to_courses")}
        steps={@steps || []}
        current_step={@current_step}
        next_step_disabled={next_step_disabled?(assigns) || @loading}
        show_spinner={@loading}
        data={get_step_data(assigns)}
      />

      <CopyChoiceModal.render
        :if={@show_copy_modal?}
        source_title={@source_title}
        copy_scope={@copy_scope}
        copy_options={@copy_options}
        loading={@loading}
      />
    </div>
    """
  end

  slot(:inner_block, required: true)

  defp new_course_header(assigns) do
    ~H"""
    <div>
      <h5 class="sticky top-0 z-10 bg-Background-bg-primary px-9 py-4 border-gray-200 dark:border-gray-600 border-b text-sm font-semibold">
        New course set up
      </h5>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr(:flash, :any, default: %{})

  defp render_flash(assigns) do
    ~H"""
    <%= if Phoenix.Flash.get(@flash, :form_error) do %>
      <div class="alert alert-danger m-0 flex flex-row justify-between w-full" role="alert">
        {Phoenix.Flash.get(@flash, :form_error)}

        <button
          type="button"
          class="close"
          data-bs-dismiss="alert"
          aria-label="Close"
          phx-click="lv:clear-flash"
          phx-value-key="error"
        >
          <i class="fa-solid fa-xmark fa-lg"></i>
        </button>
      </div>
    <% end %>
    """
  end

  def render_step(:select_source, assigns) do
    assigns =
      assigns
      |> Map.put(:request_path, section_setup_request_path(Map.get(assigns, :context_id)))
      |> Map.put(
        :base_path,
        current_wizard_path(assigns.live_action, Map.get(assigns, :context_id))
      )

    ~H"""
    <.new_course_header>
      <div
        class={[
          "flex flex-col gap-3 pr-9 pl-16 py-6",
          if(@loading, do: "pointer-events-none opacity-60")
        ]}
        aria-busy={@loading}
      >
        <.render_flash flash={@flash} />
        <.live_component
          id="select_source_step"
          module={SelectSource}
          ctx={@ctx}
          on_select={@on_select}
          source={@source}
          actor={@actor}
          current_user={@current_user}
          is_admin={@is_admin}
          section_spec={@section_spec}
          request_path={@request_path}
          base_path={@base_path}
          initial_source_filter={@initial_source_filter}
          initial_query={@initial_query}
          initial_sort_by={@initial_sort_by}
          initial_sort_order={@initial_sort_order}
          initial_view_type={@initial_view_type}
        />
      </div>
    </.new_course_header>
    """
  end

  def render_step(:name_course, assigns) do
    ~H"""
    <.new_course_header>
      <div class="flex flex-col items-center gap-3 pr-9 pl-16 py-6">
        <img src="/images/icons/course-creation-wizard-step-1.svg" style="height: 170px;" />
        <h2>Name your course</h2>
        <.render_flash flash={@flash} />
        <NameCourse.render changeset={to_form(@changeset)} />
      </div>
    </.new_course_header>
    """
  end

  def render_step(:course_details, assigns) do
    ~H"""
    <.new_course_header>
      <div class="flex flex-col items-center gap-3 pr-9 pl-16 py-6">
        <img src="/images/icons/course-creation-wizard-step-2.svg" style="height: 170px;" />
        <h2>Course details</h2>
        <.render_flash flash={@flash} />
        <CourseDetails.render changeset={to_form(@changeset)} />
      </div>
    </.new_course_header>
    """
  end

  def breadcrumbs(:admin) do
    OliWeb.Sections.SectionsView.set_breadcrumbs() ++
      [
        Breadcrumb.new(%{
          full_title: "Create Section",
          link: Routes.select_source_path(OliWeb.Endpoint, :admin)
        })
      ]
  end

  def breadcrumbs(_), do: []

  defp section_setup_request_path(nil), do: ~p"/sections/new"
  defp section_setup_request_path(context_id), do: ~p"/sections/new/#{context_id}"

  defp current_wizard_path(:admin, _context_id), do: ~p"/admin/sections/create"
  defp current_wizard_path(_live_action, nil), do: ~p"/sections/new"
  defp current_wizard_path(_live_action, context_id), do: ~p"/sections/new/#{context_id}"

  defp get_step_data(assigns) do
    case assigns.current_step do
      0 ->
        %{
          ctx: assigns.ctx,
          flash: assigns.flash,
          # While the copy-choice modal is open, the underlying source grid stays mounted
          # (current_step is still 0) but must never show the just-clicked card as
          # "selected" — that highlight is meant only for a same-step re-render, not for a
          # selection that's actually being decided in the modal on top of it.
          source: if(assigns.show_copy_modal?, do: nil, else: assigns[:source]),
          on_select: JS.push("source_selection", target: "##{@form_id}"),
          loading: assigns.loading,
          actor: actor(assigns),
          current_user: assigns.current_user,
          section_spec: assigns.section_spec,
          is_admin: assigns.is_admin,
          context_id: assigns[:context_id],
          live_action: assigns.live_action,
          initial_source_filter: assigns.initial_source_filter,
          initial_query: assigns.initial_query,
          initial_sort_by: assigns.initial_sort_by,
          initial_sort_order: assigns.initial_sort_order,
          initial_view_type: assigns.initial_view_type
        }

      1 ->
        %{
          changeset: assigns.changeset,
          flash: assigns.flash
        }

      _ ->
        %{
          changeset: assigns.changeset,
          flash: assigns.flash
        }
    end
  end

  defp next_step_disabled?(assigns) do
    case assigns.current_step do
      0 ->
        true

      _ ->
        false
    end
  end

  # Suggests a title for the section based on the LTI params. The title is suggested based on the
  # following order of precedence:
  #   1. The title from the resource link claims
  #   2. The title from the context claims
  defp suggest_title(%SectionSpecification.Lti{lti_params: lti_params}) do
    get_in(lti_params, [@resource_link_claims, "title"]) ||
      get_in(lti_params, [@context_claims, "title"])
  end

  defp suggest_title(_), do: nil

  def create_section(socket) do
    attrs =
      socket.assigns.changeset
      |> Ecto.Changeset.apply_changes()
      |> Map.from_struct()

    do_create_section(socket, attrs)
  end

  defp do_create_section(socket, attrs) do
    %{source: source, section_spec: section_spec} = socket.assigns

    actor = actor(socket.assigns)

    case SectionCreationRequest.new(actor, source, attrs, section_spec) do
      {:ok, request} ->
        request = %{
          request
          | copy_options: build_copy_options(source, socket.assigns.copy_options)
        }

        context = Context.for_actor(actor, source: :ui)

        liveview_pid = self()

        # start an async task to create the section and send the result back to the liveview
        Task.Supervisor.start_child(Oli.TaskSupervisor, fn ->
          case Sections.Audited.create_section(context, request) do
            {:ok, section_id, section_slug} ->
              send(liveview_pid, {:section_created, section_id, section_slug})

            {:error, error} ->
              send(liveview_pid, {:section_created_error, error})
          end
        end)

        {:noreply, assign(socket, loading: true)}

      {:error, error} ->
        {:noreply, put_flash(socket, :form_error, error_message(error))}
    end
  end

  defp actor(assigns),
    do: SectionCreationRequest.actor_account(assigns[:current_author], assigns[:current_user])

  def handle_info({:section_created, section_id, section_slug}, socket) do
    Task.Supervisor.start_child(Oli.TaskSupervisor, fn ->
      depot_desc = SectionResourceDepot.depot_desc()
      DepotCoordinator.init_if_necessary(depot_desc, section_id, SectionResourceDepot)
    end)

    socket
    |> redirect(to: ~p"/sections/#{section_slug}/manage?section_created=true")
    |> noreply_wrapper()
  end

  def handle_info({:section_created_error, error}, socket) do
    {:noreply,
     socket
     |> assign(loading: false)
     |> put_flash(:form_error, error_message(error))}
  end

  defp error_message(:unauthorized),
    do: "You are not allowed to create a course section from the selected source"

  defp error_message(error) when is_binary(error), do: error
  defp error_message(_error), do: "Failed to create new section"

  def handle_event("redirect_to_courses", _, socket) do
    {:noreply,
     push_navigate(socket,
       to:
         case socket.assigns.context_id do
           nil ->
             if Oli.Accounts.is_admin?(socket.assigns.current_author) do
               ~p"/admin/sections"
             else
               # If the user is not an author, redirect to the instructor workspace
               ~p"/workspaces/instructor"
             end

           context_id ->
             ~p"/sections/new/#{context_id}"
         end
     )}
  end

  # Guards against queuing multiple section creations: while a previous selection is still
  # being created (`do_create_section/2` set `loading: true` and started its async task), the
  # step-0 source grid stays mounted and fully clickable, so a fast instructor could otherwise
  # re-trigger this same event (e.g. reopening the copy modal, or jumping to step 1) before the
  # first creation's `{:section_created, ...}` redirect lands.
  def handle_event("source_selection", _params, %{assigns: %{loading: true}} = socket),
    do: {:noreply, socket}

  def handle_event("source_selection", %{"id" => source} = params, socket) do
    if section_source?(source) do
      :telemetry.execute(
        [:oli, :course_builder, :my_course_sections_card_activated],
        %{count: 1},
        %{}
      )

      {:noreply,
       assign(socket,
         source: source,
         source_title: params["title"],
         copy_scope: :entire_course,
         copy_options: default_copy_options(),
         show_copy_modal?: true
       )}
    else
      {:noreply, assign(socket, source: source, current_step: 1)}
    end
  end

  def handle_event("cancel_copy_modal", _params, socket) do
    {:noreply,
     assign(socket,
       show_copy_modal?: false,
       source: nil,
       source_title: nil
     )}
  end

  def handle_event("set_copy_scope", %{"scope" => scope}, socket)
      when scope in ["entire_course", "choose_what_to_copy"] do
    {:noreply, assign(socket, copy_scope: String.to_existing_atom(scope))}
  end

  # Defensive: these two radios have no enclosing <form>, so nothing stops a client from
  # pushing this event with an unexpected/missing "scope" (e.g. a stale or hand-crafted
  # socket payload) — fall back to a no-op instead of crashing the LiveView.
  def handle_event("set_copy_scope", _params, socket), do: {:noreply, socket}

  def handle_event("toggle_copy_group", %{"group" => "course_features"}, socket) do
    currently_selected? = Map.get(socket.assigns.copy_options, :section_settings, false)

    copy_options =
      socket.assigns.copy_options
      |> Map.put(:section_settings, !currently_selected?)
      |> Map.put(:ai_settings, !currently_selected?)

    {:noreply, assign(socket, copy_options: copy_options)}
  end

  def handle_event("toggle_copy_group", %{"group" => group}, socket)
      when group in ["schedule", "assessment_settings"] do
    group = String.to_existing_atom(group)
    currently_selected? = Map.get(socket.assigns.copy_options, group, false)

    copy_options = Map.put(socket.assigns.copy_options, group, !currently_selected?)

    {:noreply, assign(socket, copy_options: copy_options)}
  end

  # Defensive: "content" is locked (its checkbox never carries phx-click) and any other
  # value is unexpected client input — same rationale as `set_copy_scope/3` above.
  def handle_event("toggle_copy_group", _params, socket), do: {:noreply, socket}

  # Confirming the modal ends the workflow immediately for a My Course Section copy rather
  # than continuing into wizard steps 1/2. The new section is created straight from the
  # source section's own destination-field values (title gets a "(copy)" suffix; modality,
  # days, dates, and scheduling time/timezone carry over verbatim — see
  # `attrs_from_source_section/1` for the exact field list), so the instructor never has to
  # re-enter details the copy is meant to already have.
  # Same guard as `source_selection/3` above: a queued duplicate of this event (e.g. a second
  # click processed from the mailbox before the first click's `loading: true` reaches the
  # client) must not start a second `do_create_section/2` task.
  def handle_event("confirm_copy_modal", _params, %{assigns: %{loading: true}} = socket),
    do: {:noreply, socket}

  def handle_event("confirm_copy_modal", _params, socket) do
    copy_options =
      case socket.assigns.copy_scope do
        :entire_course -> all_copy_groups_selected()
        :choose_what_to_copy -> socket.assigns.copy_options
      end

    source_section = Sections.get_section!(section_id(socket.assigns.source))
    attrs = attrs_from_source_section(source_section)

    # `do_create_section/2` still needs `source` (read from socket.assigns) to build the
    # request, so it's cleared only after that call returns — otherwise, during the brief
    # `loading: true` window before the redirect lands, the still-mounted step-0 grid would
    # flash the just-clicked card back into its "selected" state.
    {:noreply, socket} =
      socket
      |> assign(show_copy_modal?: false, copy_options: copy_options)
      |> do_create_section(attrs)

    {:noreply, assign(socket, source: nil, source_title: nil)}
  end

  def handle_event(
        "change_step",
        %{"form_id" => _form_id, "current_step" => _current_step} = params,
        socket
      ) do
    {:noreply, push_event(socket, "js_form_data_request", Map.put(params, :target_id, @form_id))}
  end

  def handle_event(
        "change_step",
        %{"current_step" => current_step},
        socket
      ) do
    {:noreply, assign(socket, current_step: current_step)}
  end

  # This is the response returned from the SubmitForm hook
  def handle_event(
        "js_form_data_response",
        %{"section" => section, "current_step" => current_step},
        socket
      ) do
    section =
      case Map.get(section, "class_days") do
        class_days when not (is_nil(class_days) or is_list(class_days)) ->
          Map.put(section, "class_days", [class_days])

        _ ->
          section
      end
      |> convert_dates(socket.assigns.ctx)
      |> Map.put_new("timezone", Ecto.Changeset.get_field(socket.assigns.changeset, :timezone))

    changeset =
      socket.assigns.changeset
      |> Section.changeset(section)

    case current_step do
      step when step == 0 or step == 1 ->
        {:noreply,
         assign(socket,
           changeset: changeset,
           current_step: current_step,
           # Returning to step 0 must not leave the previously selected card looking
           # "selected" (`source` is only meant as momentary click feedback there);
           # `copy_options`/`source_title` already carry what step 1+ still need.
           source: source_for_step(current_step, socket.assigns.source)
         )}

      2 ->
        if validate_fields(changeset, [:title, :course_section_number, :class_modality]) do
          {:noreply,
           assign(socket,
             changeset: changeset,
             current_step: current_step
           )}
        else
          {:noreply,
           assign(socket, changeset: changeset)
           |> put_flash(:form_error, "Some fields require your attention")}
        end

      3 ->
        class_modality =
          Ecto.Changeset.fetch_field(changeset, :class_modality)
          |> elem(1)

        fields_to_validate =
          if class_modality != :never do
            [:class_days, :start_date, :end_date, :preferred_scheduling_time, :timezone]
          else
            [:start_date, :end_date, :preferred_scheduling_time, :timezone]
          end

        if validate_fields(changeset, fields_to_validate) do
          if validate_course_dates(changeset) do
            create_section(assign(socket, changeset: changeset))
          else
            {:noreply,
             assign(socket, changeset: localize_dates(changeset, socket.assigns.ctx))
             |> put_flash(
               :form_error,
               "The course's start date must be earlier than its end date"
             )}
          end
        else
          {:noreply,
           assign(socket, changeset: localize_dates(changeset, socket.assigns.ctx))
           |> put_flash(:form_error, "Some fields require your attention")}
        end
    end
  end

  def handle_event(
        "js_form_data_response",
        %{"current_step" => current_step},
        socket
      ) do
    {:noreply, assign(socket, current_step: current_step)}
  end

  defp validate_fields(changeset, fields) do
    fields
    |> Enum.map(&Ecto.Changeset.fetch_field(changeset, &1))
    |> Enum.all?(fn field ->
      case field do
        {_, nil} -> false
        {_, []} -> false
        :error -> false
        _ -> true
      end
    end)
  end

  defp convert_dates(%{"start_date" => start_date, "end_date" => end_date} = params, ctx) do
    utc_start_date = FormatDateTime.datestring_to_utc_datetime(start_date, ctx)
    utc_end_date = FormatDateTime.datestring_to_utc_datetime(end_date, ctx)

    params
    |> Map.put("start_date", utc_start_date)
    |> Map.put("end_date", utc_end_date)
  end

  defp convert_dates(params, _ctx), do: params

  defp localize_dates(changeset, ctx) do
    utc_start_date = Common.fetch_field(changeset, :start_date)
    utc_end_date = Common.fetch_field(changeset, :end_date)

    local_start_date = FormatDateTime.convert_datetime(utc_start_date, ctx)
    local_end_date = FormatDateTime.convert_datetime(utc_end_date, ctx)

    changeset
    |> Ecto.Changeset.put_change(:start_date, local_start_date)
    |> Ecto.Changeset.put_change(:end_date, local_end_date)
  end

  defp validate_course_dates(changeset) do
    {_, start_date} = Ecto.Changeset.fetch_field(changeset, :start_date)
    {_, end_date} = Ecto.Changeset.fetch_field(changeset, :end_date)
    DateTime.compare(start_date, end_date) == :lt
  end

  # Only Content is preselected when "Choose what to copy" is chosen; everything else
  # starts unchecked. "Copy entire course" always selects every group regardless of this.
  defp default_copy_options do
    Map.new(CopyOptions.groups(), &{&1, &1 == :content})
  end

  defp all_copy_groups_selected do
    Map.new(CopyOptions.groups(), &{&1, true})
  end

  defp build_copy_options("section:" <> _id, selected) do
    groups =
      selected |> Enum.filter(fn {_group, enabled?} -> enabled? end) |> Enum.map(&elem(&1, 0))

    {:ok, options} = CopyOptions.for_previous_section(groups)
    options
  end

  defp build_copy_options(_source, _selected), do: nil

  defp section_source?("section:" <> _id), do: true
  defp section_source?(_), do: false

  defp section_id("section:" <> id), do: String.to_integer(id)

  # `course_section_number` is deliberately left out: it has no edit surface anywhere in the
  # app after a section is created (for any section, not only copies), so copying it forward
  # would leave the new section durably stuck with a value the instructor can never change.
  defp attrs_from_source_section(%Section{} = source) do
    %{
      title: "#{source.title} (copy)",
      class_modality: source.class_modality,
      class_days: source.class_days,
      start_date: source.start_date,
      end_date: source.end_date,
      preferred_scheduling_time: source.preferred_scheduling_time,
      timezone: source.timezone
    }
  end

  defp source_for_step(0, _previous_source), do: nil
  defp source_for_step(_step, previous_source), do: previous_source
end
