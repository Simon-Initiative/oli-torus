defmodule OliWeb.Sections.AssessmentSettings.SettingsTable do
  use OliWeb, :live_component

  import OliWeb.ErrorHelpers
  import Phoenix.HTML.Form

  alias Oli.Auditing.Context
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Settings.AssessmentSettings
  alias Oli.Delivery.Settings.Audited, as: SettingsAudited
  alias Oli.Delivery.Sections.SectionResource
  alias Oli.Utils
  alias OliWeb.ViewHelpers
  alias OliWeb.Common.FormatDateTime
  alias OliWeb.Common.PagedTable
  alias OliWeb.Common.Paging
  alias OliWeb.Common.Params
  alias OliWeb.Common.Utils, as: CommonUtils
  alias OliWeb.Common.SearchInput
  alias OliWeb.Components.Modal
  alias OliWeb.Components.DesignTokens.Primitives.Button
  alias OliWeb.Router.Helpers, as: Routes
  alias OliWeb.Sections.AssessmentSettings.SettingsTableModel
  alias OliWeb.Sections.AssessmentSettings.TimeReductionNotice
  alias Phoenix.LiveView.JS

  @default_params %{
    offset: 0,
    limit: 10,
    sort_order: :asc,
    sort_by: :index,
    text_search: nil,
    bulk_apply_selected_assessment_id: nil
  }

  def mount(socket) do
    {:ok, assign(socket, modal_assigns: %{show: false})}
  end

  def update(%{update_sort_order: false} = _assigns, socket) do
    {:ok, socket}
  end

  def update(assigns, socket) do
    params = decode_params(assigns.params)

    {total_count, rows} = apply_filters(assigns.assessments, params)

    {:ok, table_model} =
      SettingsTableModel.new(
        rows,
        assigns.section.slug,
        assigns.ctx,
        JS.push("edit_date", target: socket.assigns.myself),
        JS.push("edit_password", target: socket.assigns.myself),
        JS.push("no_edit_password", target: socket.assigns.myself),
        nil,
        include_student_exceptions?: assigns.section.type != :blueprint,
        on_extend_time: JS.push("open_extend_time", target: socket.assigns.myself),
        return_to: assigns.return_to
      )

    table_model =
      Map.merge(table_model, %{
        rows: rows,
        sort_order: params.sort_order,
        sort_by_spec:
          Enum.find(table_model.column_specs, fn col_spec ->
            col_spec.name == params.sort_by
          end)
      })

    {:ok,
     assign(socket,
       table_model: table_model,
       total_count: total_count,
       params: params,
       section: assigns.section,
       user: assigns.user,
       ctx: assigns.ctx,
       assessments: assigns.assessments,
       form_id: UUID.uuid4(),
       bulk_apply_selected_assessment_id:
         get_valid_assessment_id(assigns.assessments, params.bulk_apply_selected_assessment_id),
       selected_assessment: nil,
       product_path_base: assigns[:product_path_base],
       return_to: assigns.return_to
     )}
  end

  attr(:assessments, :list, required: true)
  attr(:params, :map, required: true)
  attr(:section, :map, required: true)
  attr(:ctx, :map, required: true)
  attr(:update_sort_order, :boolean, required: true)
  attr(:product_path_base, :string, default: nil)
  attr(:return_to, :string, required: true)

  attr(:flash, :map)
  attr(:table_model, :map)
  attr(:modal_assigns, :map)
  attr(:total_count, :integer)
  attr(:form_id, :string)
  attr(:bulk_apply_selected_assessment_id, :integer)
  attr(:selected_assessment, :map)

  def render(assigns) do
    ~H"""
    <div id="settings_table" class="bg-Background-bg-secondary text-Text-text-high shadow-sm">
      {due_date_modal(assigns)}
      {available_date_modal(assigns)}
      {modal(@modal_assigns)}
      <div class="flex flex-col gap-4 pr-6 mb-4 lg:flex-row lg:items-center lg:justify-between lg:gap-6">
        <div class="flex flex-col pl-9 lg:shrink-0">
          <h4 class="torus-h4 whitespace-nowrap">Assessment Settings</h4>
          <p>These are your current assessment settings.</p>
        </div>
        <form
          for="bulk_apply_settings"
          phx-target={@myself}
          phx-submit="bulk_apply"
          class="ml-9 flex min-w-0 max-w-full flex-col gap-2 lg:ml-0 lg:flex-1 lg:max-w-2xl lg:pb-0 lg:pt-6 lg:items-start xl:max-w-3xl"
        >
          <label class="max-w-full">Copy and apply settings from one assessment to all:</label>
          <div class="flex min-w-0 max-w-full flex-col gap-3 sm:flex-row sm:items-center lg:mt-2 lg:w-full lg:gap-4">
            <select
              id="assessment_select"
              class="torus-select min-w-0 w-full max-w-full truncate sm:max-w-sm lg:flex-1 lg:max-w-xl xl:max-w-2xl"
              name="assessment_id"
              phx-target={@myself}
              phx-change="select_assessment"
            >
              <option
                :for={assessment <- @assessments}
                selected={assessment.resource_id == @bulk_apply_selected_assessment_id}
                value={assessment.resource_id}
                title={assessment.name_with_container_label}
              >
                {assessment.name_with_container_label}
              </option>
            </select>
            <button
              type="submit"
              class="torus-button flex shrink-0 justify-center primary h-9 px-4 whitespace-nowrap"
            >
              Bulk apply
            </button>
          </div>
        </form>
        <form
          for="search"
          phx-target={@myself}
          phx-change="search_assessment"
          class="pb-6 ml-9 sm:pb-0 w-56 lg:ml-0 lg:shrink-0"
        >
          <SearchInput.render
            id="assessments_search_input"
            aria_label="Search assessments"
            name="assessment_name"
            text={@params.text_search}
          />
        </form>
      </div>
      <Paging.render
        id="header_paging"
        total_count={@total_count}
        offset={@params.offset}
        limit={@params.limit}
        click={JS.push("paged_table_page_change", target: @myself)}
      />
      <form
        id={"form-#{@form_id}"}
        for="settings_table"
        phx-target={@myself}
        phx-change="update_setting"
      >
        <PagedTable.render
          table_model={@table_model}
          total_count={@total_count}
          offset={@params.offset}
          limit={@params.limit}
          sort={JS.push("paged_table_sort", target: @myself)}
          additional_table_class="instructor_dashboard_table"
          show_bottom_paging={false}
          show_top_paging={false}
          render_top_info={false}
        />
      </form>
    </div>
    """
  end

  def available_date_modal(assigns) do
    ~H"""
    <.live_component
      id="assessment_available_date_modal"
      title={if @selected_assessment, do: "#{@selected_assessment.name} available date"}
      module={OliWeb.Components.LiveModal}
      on_confirm={
        JS.dispatch("submit", to: "#assessment-available-date-form")
        |> JS.push("close", target: "#assessment_available_date_modal")
      }
      on_confirm_label="Save"
    >
      <div class="p-4">
        <form
          id="assessment-available-date-form"
          for="settings_table"
          phx-target={@myself}
          phx-submit="edit_date"
        >
          <label for="start_date_input">
            Please pick an available date for the selected assessment
          </label>
          <div class="flex gap-2 items-center mt-2">
            <input
              id="start_date_input"
              name="start_date"
              type="datetime-local"
              max={CommonUtils.datetime_input_limit(:start_date, @selected_assessment, @ctx)}
              phx-debounce={500}
              value={value_from_datetime(@selected_assessment.start_date, @ctx)}
            />
            <button
              class="torus-button primary"
              type="button"
              phx-click={JS.set_attribute({"value", ""}, to: "#start_date_input")}
            >
              Clear
            </button>
          </div>
        </form>
      </div>
    </.live_component>
    """
  end

  def due_date_modal(assigns) do
    ~H"""
    <.live_component
      id="assessment_due_date_modal"
      title={if @selected_assessment, do: "#{@selected_assessment.name} due date"}
      module={OliWeb.Components.LiveModal}
      on_confirm={
        JS.dispatch("submit", to: "#assessment-due-date-form")
        |> JS.push("close", target: "#assessment_due_date_modal")
      }
      on_confirm_label="Save"
    >
      <div class="p-4">
        <form
          id="assessment-due-date-form"
          for="settings_table"
          phx-target={@myself}
          phx-submit="edit_date"
        >
          <label for="end_date_input">Please pick a due date for the selected assessment</label>
          <div class="flex gap-2 items-center mt-2">
            <input
              id="end_date_input"
              name="end_date"
              type="datetime-local"
              min={CommonUtils.datetime_input_limit(:end_date, @selected_assessment, @ctx)}
              phx-debounce={500}
              value={value_from_datetime(@selected_assessment.end_date, @ctx)}
            />
            <button
              class="torus-button primary"
              type="button"
              phx-click={JS.set_attribute({"value", ""}, to: "#end_date_input")}
            >
              Clear
            </button>
          </div>
        </form>
      </div>
    </.live_component>
    """
  end

  def modal(%{show: "scheduled_feedback"} = assigns) do
    ~H"""
    <div
      id="scheduled_modal"
      class="modal fade show bg-gray-900 bg-opacity-50"
      tabindex="-1"
      role="dialog"
      aria-hidden="true"
      style="display: block;"
      phx-window-keydown={JS.dispatch("click", to: "#scheduled_cancel_button")}
      phx-key="Escape"
    >
      <div class="modal-dialog modal-dialog-centered" role="document">
        <div class="modal-content">
          <div class="modal-header">
            <h5 class="modal-title">View Feedback</h5>
            <button
              type="button"
              class="btn-close box-content w-4 h-4 p-1 border-none rounded-none opacity-50 focus:shadow-none focus:outline-none focus:opacity-100 hover:opacity-75 hover:no-underline"
              aria-label="Close"
              phx-click={JS.dispatch("click", to: "#scheduled_cancel_button")}
            >
              <i class="fa-solid fa-xmark fa-xl" />
            </button>
          </div>
          <div class="modal-body">
            <.form
              :let={f}
              for={@changeset}
              phx-submit="submit_scheduled_date"
              phx-change="validate_scheduled_date"
              phx-target={@myself}
            >
              <div class="flex flex-col space-y-2">
                {label(f, :feedback_scheduled_date, "Scheduled Date", class: "control-label")}
                {datetime_local_input(f, :feedback_scheduled_date, class: "mr-auto")}
                {error_tag(f, :feedback_scheduled_date, true)}
              </div>
              <div class="flex space-x-3 mt-6 justify-end">
                <button
                  type="button"
                  id="scheduled_cancel_button"
                  class="btn btn-link"
                  phx-click="cancel_scheduled_modal"
                  phx-target={@myself}
                >
                  Cancel
                </button>

                <button type="submit" class="btn btn-primary">Save</button>
              </div>
            </.form>
          </div>
        </div>
      </div>
    </div>
    """
  end

  def modal(%{show: "confirm_bulk_apply"} = assigns) do
    ~H"""
    <span
      id="bulk_apply_focus_return"
      hidden
      phx-remove={JS.focus(to: "form[for='bulk_apply_settings'] button[type='submit']")}
    >
    </span>
    <Modal.modal
      id="confirm_bulk_apply_modal"
      show={true}
      disable_click_away={true}
      class="max-w-lg"
      header_level={2}
      on_cancel={JS.push("hide_modal", target: @myself)}
    >
      <:title>Confirm Bulk Apply</:title>
      <.form
        for={%{}}
        as={:confirm_bulk_apply}
        phx-submit="confirm_bulk_apply"
        phx-target={@myself}
        class="flex flex-col gap-4"
      >
        <div id="confirm_bulk_apply_modal-description" class="flex flex-col gap-4">
          <p>
            Apply the <strong>{@base_assessment.name}</strong> settings to all other assessments?
          </p>
          <TimeReductionNotice.section
            :if={@preview.extended != []}
            mark="✓"
            title="Will get more time"
            text={more_time_text(@preview.extended_count)}
          >
            <div :for={exam <- @preview.extended}>
              <p class="font-semibold">{exam.name}</p>
              <TimeReductionNotice.students names={exam.students} />
            </div>
          </TimeReductionNotice.section>
          <TimeReductionNotice.section
            :if={@preview.skipped != []}
            title={"Time settings will not change on #{exam_count(@preview.skipped)}"}
            text={TimeReductionNotice.rule()}
          >
            <TimeReductionNotice.conflicts
              exams={@preview.skipped}
              note="Time limit, grace period and late submission stay as they are."
            />
          </TimeReductionNotice.section>
          <TimeReductionNotice.section
            :if={@scoring_locked != []}
            title={"Scoring mode will not change on #{exam_count(@scoring_locked)}"}
            text="It can't change once students have started an exam."
          >
            <ul class="ml-5 list-disc">
              <li :for={name <- @scoring_locked}>{name}</li>
            </ul>
          </TimeReductionNotice.section>
          <p :if={@preview.skipped != [] or @scoring_locked != []}>
            All other selected settings will be applied.
          </p>
        </div>
        <div class="flex justify-end gap-3">
          <Button.button
            id="cancel_bulk_apply_button"
            type="button"
            variant={:text}
            phx-click="hide_modal"
            phx-target={@myself}
          >
            Cancel
          </Button.button>
          <Button.button type="submit" variant={:primary}>Apply</Button.button>
        </div>
      </.form>
    </Modal.modal>
    """
  end

  def modal(%{show: "confirm_extension"} = assigns) do
    ~H"""
    <%!-- The server opens this modal after a change. Cancel replaces the form, so
    restore focus by selector on the new row instead of relying on the old DOM node. --%>
    <span id="extension_focus_return" hidden phx-remove={JS.focus(to: @return_focus)}></span>
    <Modal.modal
      id="confirm_extension_modal"
      show={true}
      show_close={false}
      disable_click_away={true}
      class="max-w-lg"
      header_level={2}
      on_cancel={JS.push("cancel_extension", target: @myself)}
      on_confirm={JS.push("confirm_extension", target: @myself)}
    >
      <:title>Extend exam time?</:title>
      <p id="confirm_extension_modal-description">
        This change will extend the time for {@count} {if @count == 1, do: "student", else: "students"} currently taking this exam. Continue?
      </p>
      <:cancel>Cancel</:cancel>
      <:confirm>Confirm</:confirm>
    </Modal.modal>
    """
  end

  def modal(%{show: "time_reduction"} = assigns) do
    ~H"""
    <span id="time_reduction_focus_return" hidden phx-remove={JS.focus(to: @return_focus)}></span>
    <TimeReductionNotice.rejection_modal
      title="This change was not saved"
      exams={@exams}
      on_close={JS.push("hide_modal", target: @myself)}
    />
    """
  end

  def modal(%{show: "extend_time"} = assigns) do
    ~H"""
    <%!-- Closing replaces the row, so restore focus by selector on the new button. --%>
    <span id="extend_time_focus_return" hidden phx-remove={JS.focus(to: @return_focus)}></span>
    <Modal.modal
      id="extend_time_modal"
      show={true}
      disable_click_away={true}
      class="max-w-lg"
      header_level={2}
      on_cancel={JS.push("hide_modal", target: @myself)}
    >
      <:title>Extend time</:title>
      <.form
        for={%{}}
        id="extend_time_form"
        phx-submit="confirm_extend_time"
        phx-target={@myself}
        class="flex flex-col gap-4"
      >
        <div id="extend_time_modal-description" class="flex flex-col gap-3">
          <p>
            Add minutes to the {@count} {if @count == 1, do: "student", else: "students"} currently taking this exam.
          </p>
          <p :if={@extended_minutes > 0} class="font-semibold">
            Extra time already added: up to {@extended_minutes} minutes.
          </p>
          <ul class="list-disc pl-5 text-sm text-Text-text-low">
            <li>The minutes are added to each student's deadline, even past the due date.</li>
            <li>Extensions add up and can't be undone.</li>
            <li>Students who start later, or already submitted, are not affected.</li>
          </ul>
        </div>
        <label for="extend_time_minutes" class="flex flex-col gap-1">
          Minutes to add
          <input
            id="extend_time_minutes"
            name="minutes"
            type="number"
            min="1"
            max="1440"
            step="1"
            required
            value={@minutes}
            aria-describedby={@error && "extend_time_error"}
            aria-invalid={@error && "true"}
            class="torus-input w-32"
          />
        </label>
        <p
          :if={@error}
          id="extend_time_error"
          class="text-sm text-red-700 dark:text-red-300"
          role="alert"
        >
          {@error}
        </p>
        <div class="flex justify-end gap-3">
          <Button.button variant={:text} size={:sm} phx-click="hide_modal" phx-target={@myself}>
            Cancel
          </Button.button>
          <Button.button type="submit" variant={:primary} size={:sm}>Extend time</Button.button>
        </div>
      </.form>
    </Modal.modal>
    """
  end

  def modal(%{show: false}), do: nil

  def handle_event("edit_date", %{"assessment_id" => assessment_id}, socket) do
    base_assessment =
      Enum.find(socket.assigns.assessments, fn a ->
        a.resource_id == String.to_integer(assessment_id)
      end)

    {:noreply, assign(socket, selected_assessment: base_assessment)}
  end

  def handle_event("edit_date", %{"start_date" => start_date}, socket),
    do: on_edit_date(:start_date, start_date, socket)

  def handle_event("edit_date", %{"end_date" => end_date}, socket),
    do: on_edit_date(:end_date, end_date, socket)

  def handle_event("cancel_extension", _, socket) do
    {:noreply, assign(socket, modal_assigns: %{show: false}, form_id: UUID.uuid4())}
  end

  def handle_event("confirm_extension", _, socket) do
    case socket.assigns.modal_assigns do
      %{show: "confirm_extension", edit: edit} ->
        save_edit(assign(socket, modal_assigns: %{show: false}), edit, false)

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("open_extend_time", %{"assessment_id" => assessment_id}, socket) do
    id = String.to_integer(assessment_id)

    case Enum.find(socket.assigns.assessments, &(&1.resource_id == id)) do
      nil ->
        {:noreply, socket}

      assessment ->
        {:noreply,
         assign(socket,
           modal_assigns: %{
             show: "extend_time",
             resource_id: id,
             count: assessment.in_progress_count,
             extended_minutes: assessment.in_progress_extended_minutes,
             minutes: "15",
             error: nil,
             return_focus: "#settings_table button[data-setting='extend_time-#{id}']",
             myself: socket.assigns.myself
           }
         )}
    end
  end

  def handle_event("confirm_extend_time", %{"minutes" => minutes}, socket) do
    case {socket.assigns.modal_assigns, Integer.parse(String.trim(minutes))} do
      {%{show: "extend_time", resource_id: id}, {value, ""}} when value in 1..1440 ->
        authorize_and_extend_time(socket, id, value)

      {%{show: "extend_time"} = modal, _} ->
        error = "Enter a whole number of minutes from 1 to 1440."
        {:noreply, assign(socket, modal_assigns: %{modal | minutes: minutes, error: error})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("hide_modal", _params, socket) do
    {:noreply,
     assign(socket,
       modal_assigns: %{show: false}
     )}
  end

  def handle_event("bulk_apply", %{"assessment_id" => assessment_id}, socket) do
    %{section: section, assessments: assessments} = socket.assigns
    id = String.to_integer(assessment_id)
    base_assessment = Enum.find(assessments, &(&1.resource_id == id))

    case SettingsAudited.preview_bulk_apply(section, id) do
      {:ok, preview} ->
        names = Map.new(assessments, &{&1.resource_id, &1.name})

        {:noreply,
         assign(socket,
           modal_assigns: %{
             show: "confirm_bulk_apply",
             myself: socket.assigns.myself,
             base_assessment: base_assessment,
             preview: TimeReductionNotice.preview(preview, names),
             scoring_locked: Enum.map(preview.scoring_locked, &Map.fetch!(names, &1))
           },
           bulk_apply_selected_assessment_id: base_assessment.resource_id
         )}

      {:error, :not_found} ->
        {:noreply, flash_to_liveview(socket, :error, "Could not find section resource")}
    end
  end

  def handle_event("select_assessment", %{"assessment_id" => assessment_id}, socket) do
    {:noreply,
     push_patch(socket,
       to:
         settings_path(
           socket,
           update_params(socket.assigns.params, %{
             bulk_apply_selected_assessment_id: String.to_integer(assessment_id)
           })
         )
     )}
  end

  def handle_event(
        "search_assessment",
        %{"assessment_name" => assessment_name},
        socket
      ) do
    {:noreply,
     push_patch(socket,
       to:
         settings_path(
           socket,
           update_params(socket.assigns.params, %{
             text_search: assessment_name,
             offset: 0,
             bulk_apply_selected_assessment_id: socket.assigns.bulk_apply_selected_assessment_id
           })
         )
     )}
  end

  def handle_event("confirm_bulk_apply", _params, socket) do
    %{section: section, user: user, modal_assigns: %{base_assessment: base_assessment}} =
      socket.assigns

    socket =
      case SettingsAudited.bulk_apply_assessment_settings(
             Context.for_actor(user, source: :ui),
             section,
             base_assessment.resource_id
           ) do
        {:ok, _changed} ->
          socket

        {:ok, _changed, skipped} ->
          put_flash(socket, :info, skipped_message(skipped))

        {:error, _reason} ->
          put_flash(socket, :error, "The settings could not be applied")
      end

    {:noreply,
     redirect(socket,
       to:
         settings_path(
           socket,
           update_params(socket.assigns.params, %{
             bulk_apply_selected_assessment_id: socket.assigns.bulk_apply_selected_assessment_id
           })
         )
     )}
  end

  def handle_event(
        "paged_table_page_change",
        %{"limit" => limit, "offset" => offset},
        socket
      ) do
    {:noreply,
     push_patch(socket,
       to:
         settings_path(
           socket,
           update_params(socket.assigns.params, %{
             limit: limit,
             offset: offset,
             bulk_apply_selected_assessment_id: socket.assigns.bulk_apply_selected_assessment_id
           })
         )
     )}
  end

  def handle_event(
        "paged_table_sort",
        %{"sort_by" => sort_by} = _params,
        socket
      ) do
    {:noreply,
     push_patch(socket,
       to:
         settings_path(
           socket,
           update_params(socket.assigns.params, %{
             sort_by: String.to_existing_atom(sort_by),
             bulk_apply_selected_assessment_id: socket.assigns.bulk_apply_selected_assessment_id
           })
         )
     )}
  end

  def handle_event(event, params, socket) when event in ["no_edit_password", "edit_password"] do
    edit_password_id =
      case params["assessment_id"] do
        nil -> nil
        assessment_id -> String.to_integer(assessment_id)
      end

    {:ok, table_model} =
      SettingsTableModel.new(
        socket.assigns.table_model.rows,
        socket.assigns.section.slug,
        socket.assigns.ctx,
        JS.push("edit_date", target: socket.assigns.myself),
        JS.push("edit_password", target: socket.assigns.myself),
        JS.push("no_edit_password", target: socket.assigns.myself),
        edit_password_id,
        include_student_exceptions?: socket.assigns.section.type != :blueprint,
        on_extend_time: JS.push("open_extend_time", target: socket.assigns.myself),
        return_to: socket.assigns.return_to
      )

    {:noreply,
     assign(socket,
       table_model: table_model
     )}
  end

  # In rare cases an instructor edits a second timing field after the first change
  # is sent but before the server responds with the confirmation dialog. When the
  # dialog takes focus, blur flushes the second field's debounced change. Keep the
  # original edit pending and remount the form to discard the unsaved input.
  def handle_event(
        "update_setting",
        _params,
        %{assigns: %{modal_assigns: %{show: "confirm_extension"}}} = socket
      ) do
    {:noreply, assign(socket, form_id: UUID.uuid4())}
  end

  def handle_event("update_setting", params, socket) do
    %{section: section, ctx: ctx, user: user, assessments: assessments} = socket.assigns

    case decode_target(params, ctx) do
      {:secure_delivery, assessment_setting_id, new_value} ->
        case Oli.Delivery.SecureAssessments.settings_available?() or new_value == false do
          true ->
            SettingsAudited.update_assessment_settings(
              Context.for_actor(user, source: :ui),
              section,
              assessment_setting_id,
              %{secure_delivery: new_value},
              %{assessments: assessments, ctx: ctx}
            )
            |> process_updated_result(socket)

          false ->
            process_updated_result({:error, :secure_delivery_unsupported}, socket)
        end

      {:feedback_mode, assessment_setting_id, :scheduled} ->
        assessment_for_scheduled =
          Sections.get_section_resource(section.id, assessment_setting_id)
          |> Map.update(:feedback_scheduled_date, nil, fn scheduled_date ->
            value_from_datetime(scheduled_date, ctx)
          end)

        changeset =
          SectionResource.changeset(assessment_for_scheduled, %{feedback_mode: :scheduled})

        {:noreply,
         assign(socket,
           modal_assigns: %{
             show: "scheduled_feedback",
             changeset: changeset,
             assessment_for_scheduled: assessment_for_scheduled,
             myself: socket.assigns.myself
           }
         )}

      {key = :password, assessment_setting_id, new_value} ->
        SettingsAudited.update_assessment_settings(
          Context.for_actor(user, source: :ui),
          section,
          assessment_setting_id,
          %{key => new_value},
          %{assessments: assessments, ctx: ctx}
        )
        |> process_updated_result(socket)

      {:batch_scoring, assessment_setting_id, new_value} ->
        assessment = Enum.find(assessments, &(&1.resource_id == assessment_setting_id))

        if scoring_mode_locked?(assessment) or
             AssessmentSettings.student_started?(section.id, assessment_setting_id) do
          {:noreply,
           flash_to_liveview(
             socket,
             :error,
             "Scoring mode cannot be changed because students have already started this assessment."
           )}
        else
          SettingsAudited.update_assessment_settings(
            Context.for_actor(user, source: :ui),
            section,
            assessment_setting_id,
            %{batch_scoring: new_value},
            %{assessments: assessments, ctx: ctx}
          )
          |> process_updated_result(socket)
        end

      {key, assessment_setting_id, new_value} when new_value != "" ->
        save_edit(socket, {assessment_setting_id, key, new_value}, true)

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("cancel_scheduled_modal", _params, socket) do
    {:noreply, assign(socket, modal_assigns: %{show: false})}
  end

  def handle_event(
        "validate_scheduled_date",
        %{
          "section_resource" => %{
            "feedback_scheduled_date" => feedback_scheduled_date
          }
        },
        socket
      ) do
    changeset =
      socket.assigns.modal_assigns.assessment_for_scheduled
      |> SectionResource.changeset(%{
        feedback_scheduled_date: feedback_scheduled_date
      })
      |> Ecto.Changeset.validate_required(:feedback_scheduled_date)
      |> Map.put(:action, :validate)

    {:noreply,
     assign(socket,
       modal_assigns: Map.merge(socket.assigns.modal_assigns, %{changeset: changeset})
     )}
  end

  def handle_event(
        "submit_scheduled_date",
        %{
          "section_resource" => %{
            "feedback_scheduled_date" => feedback_scheduled_date
          }
        },
        socket
      ) do
    %{section: section, ctx: ctx, user: user, assessments: assessments} = socket.assigns
    assessment = socket.assigns.modal_assigns.assessment_for_scheduled

    SettingsAudited.update_assessment_settings(
      Context.for_actor(user, source: :ui),
      section,
      assessment.resource_id,
      %{
        feedback_mode: :scheduled,
        feedback_scheduled_date: feedback_scheduled_date
      },
      %{assessments: assessments, ctx: ctx}
    )
    |> case do
      {:ok, result} ->
        {:noreply,
         socket
         |> refresh_assessment(result.assessment, false)
         |> flash_to_liveview(:info, "Setting updated!")
         |> assign(modal_assigns: %{show: false})
         |> assign(form_id: UUID.uuid4())}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         assign(socket,
           modal_assigns: Map.merge(socket.assigns.modal_assigns, %{changeset: changeset})
         )}

      {:error, {:invalid_feedback_schedule, :feedback_scheduled_date_required}} ->
        changeset =
          socket.assigns.modal_assigns.assessment_for_scheduled
          |> SectionResource.changeset(%{
            feedback_scheduled_date: feedback_scheduled_date,
            feedback_mode: :scheduled
          })
          |> Ecto.Changeset.validate_required(:feedback_scheduled_date)
          |> Map.put(:action, :validate)

        {:noreply,
         assign(socket,
           modal_assigns: Map.merge(socket.assigns.modal_assigns, %{changeset: changeset})
         )}

      # Nothing was saved: the modal closes and the row shows the saved feedback mode again
      {:error, _reason} ->
        {:noreply,
         socket
         |> flash_to_liveview(:error, "The scheduled feedback date could not be saved")
         |> assign(modal_assigns: %{show: false})
         |> assign(form_id: UUID.uuid4())}
    end
  end

  defp process_updated_result({:ok, %{assessment: assessment}}, socket) do
    {:noreply,
     refresh_assessment(socket, assessment, false)
     |> flash_to_liveview(:info, "Setting updated!")}
  end

  defp process_updated_result({:error, reason}, socket)
       when reason in [
              :not_authorized,
              :invalid_secure_delivery,
              :secure_delivery_unsupported,
              :invalid_secure_delivery_target
            ] do
    {:noreply, failed_update(socket, "Secure delivery setting could not be updated")}
  end

  defp process_updated_result({:error, :not_found}, socket) do
    {:noreply, failed_update(socket, "Could not find section resource")}
  end

  defp process_updated_result({:error, _reason}, socket) do
    {:noreply, failed_update(socket, "ERROR: Failed to update the section resource")}
  end

  # A new form ID re-renders the row from the saved assessments, so the control no longer shows
  # the value that was not saved.
  defp failed_update(socket, message) do
    socket
    |> flash_to_liveview(:error, message)
    |> assign(form_id: UUID.uuid4())
  end

  defp exam_count([_]), do: "1 exam"
  defp exam_count(exams), do: "#{length(exams)} exams"

  defp more_time_text(count) do
    students = if count == 1, do: "1 student", else: "#{count} students"
    "#{students} taking an exam right now will get more time as soon as you apply."
  end

  defp scoring_mode_locked?(%{has_student_attempts: true}), do: true
  defp scoring_mode_locked?(_), do: false

  defp on_edit_date(date_field, new_date, socket) do
    save_edit(
      socket,
      {socket.assigns.selected_assessment.resource_id, date_field, new_date},
      true
    )
  end

  # Students can start or submit attempts while the instructor considers the edit.
  # On confirmation, replay the edit with require_confirmation set to false so the
  # server recalculates the impact without opening the same dialog again.
  defp save_edit(socket, {id, key, value} = edit, require_confirmation) do
    %{section: section, ctx: ctx, user: user, assessments: assessments} = socket.assigns

    SettingsAudited.update_assessment_settings(
      Context.for_actor(user, source: :ui),
      section,
      id,
      %{key => value},
      %{assessments: assessments, ctx: ctx, confirm_extensions: require_confirmation}
    )
    |> case do
      {:error, {:confirm_extension, count}} ->
        {:noreply,
         assign(socket,
           modal_assigns: %{
             show: "confirm_extension",
             edit: edit,
             return_focus: edit_selector(id, key),
             count: count,
             myself: socket.assigns.myself
           }
         )}

      {:error, {:shortens_in_progress, conflicts}} ->
        names = Map.new(assessments, &{&1.resource_id, &1.name})

        {:noreply,
         assign(socket,
           modal_assigns: %{
             show: "time_reduction",
             exams: TimeReductionNotice.exams(conflicts, names),
             return_focus: edit_selector(id, key),
             myself: socket.assigns.myself
           },
           # re-renders the row, so the control no longer shows the refused value
           form_id: UUID.uuid4()
         )}

      {:ok, %{assessment: assessment, applied_changes: changes, deadline_impact: impact}} ->
        message =
          case key do
            date when date in [:start_date, :end_date] ->
              "Setting updated." <> date_adjustment_message(date, changes)

            _ ->
              "Setting updated!"
          end

        applied =
          case {require_confirmation, impact.extended} do
            {true, 0} -> ""
            {_, 1} -> " Extended time for 1 student."
            {_, n} -> " Extended time for #{n} students."
          end

        {:noreply,
         socket
         |> refresh_assessment(assessment, false)
         |> flash_to_liveview(:info, message <> applied)}

      error ->
        process_updated_result(error, socket)
    end
  end

  # The dialog already listed the exams and students, so this only confirms the outcome
  defp skipped_message(skipped) do
    exams = if length(skipped) == 1, do: "1 exam", else: "#{length(skipped)} exams"
    "Settings applied. Time settings were not changed for #{exams} that students are taking."
  end

  # An extension can't be undone, and the role may have changed since the page was
  # mounted, so permission is checked again at confirm time.
  defp authorize_and_extend_time(socket, id, minutes) do
    %{section: section, user: user} = socket.assigns

    case ViewHelpers.is_section_instructor_or_admin?(section.slug, user) do
      true ->
        extend_time(socket, id, minutes)

      false ->
        {:noreply,
         socket
         |> assign(modal_assigns: %{show: false})
         |> flash_to_liveview(
           :error,
           "You no longer have permission to extend time in this section."
         )}
    end
  end

  # The count is taken again at confirm time: students may have started or submitted
  # while the dialog was open.
  defp extend_time(socket, id, minutes) do
    %{section: section, user: user} = socket.assigns
    socket = assign(socket, modal_assigns: %{show: false})

    case SettingsAudited.extend_in_progress_time(
           Context.for_actor(user, source: :ui),
           section,
           id,
           minutes
         ) do
      {:ok, 0} ->
        {:noreply,
         socket
         |> update_assessments(id, [], false)
         |> focus_assessment_link(id)
         |> flash_to_liveview(:info, "No students are taking this exam now; nothing was changed.")}

      {:ok, count} ->
        students = if count == 1, do: "1 student", else: "#{count} students"

        {:noreply,
         socket
         |> update_assessments(id, [], false)
         |> flash_to_liveview(:info, "Added #{minutes} minutes for #{students}.")}

      {:error, _reason} ->
        {:noreply, flash_to_liveview(socket, :error, "The time could not be extended.")}
    end
  end

  # With nobody left taking the exam, the row no longer has the "Extend time" button
  # that the closing dialog returns focus to.
  defp focus_assessment_link(socket, id) do
    push_event(socket, "js-exec", %{to: "#assessment_link_#{id}", attr: "data-focus"})
  end

  defp edit_selector(id, key) when key in [:start_date, :end_date],
    do: "#settings_table button[data-setting='#{key}-#{id}']"

  defp edit_selector(id, key), do: "#settings_table [name='#{key}-#{id}']"

  defp date_adjustment_message(:start_date, %{end_date: _}),
    do:
      " The due date was adjusted to preserve the time distance between the start and end dates."

  defp date_adjustment_message(:end_date, %{start_date: _}),
    do:
      " The available date was adjusted to preserve the time distance between the start and end dates."

  defp date_adjustment_message(_date_field, _applied_changes), do: ""

  defp update_assessments(socket, assessment_setting_id, key_value_list, update_sort_order) do
    %{assigns: %{section: section, table_model: table_model}} = socket
    student_exceptions = AssessmentSettings.get_student_exceptions(section.id)
    assessments = AssessmentSettings.get_assessments(section, student_exceptions)

    {updated_assessment, updated_assessments} =
      Enum.reduce(assessments, {nil, []}, fn assessment, acc ->
        {current_assesment, current_assessments} = acc

        if assessment.resource_id == assessment_setting_id do
          updated_assessment = assessment |> Map.merge(Map.new(key_value_list))

          {updated_assessment, [updated_assessment | current_assessments]}
        else
          {current_assesment, [assessment | current_assessments]}
        end
      end)

    updated_rows =
      Enum.reduce(table_model.rows, [], fn row, acc ->
        if row.resource_id == assessment_setting_id do
          [updated_assessment | acc]
        else
          [row | acc]
        end
      end)
      |> Enum.reverse()

    updated_table_model = Map.merge(table_model, %{rows: updated_rows})

    send(self(), {:assessment_updated, updated_assessment, update_sort_order})

    assign(socket, assessments: updated_assessments, table_model: updated_table_model)
  end

  defp refresh_assessment(socket, assessment, update_sort_order) do
    refresh_keys =
      AssessmentSettings.supported_keys() ++
        [
          :scheduling_type,
          :name,
          :name_with_container_label,
          :revision_slug,
          :exceptions_count,
          :index,
          :is_adaptive,
          :has_student_attempts
        ]

    key_value_list =
      Enum.map(refresh_keys, fn key ->
        {key, Map.get(assessment, key)}
      end)

    update_assessments(socket, assessment.resource_id, key_value_list, update_sort_order)
  end

  defp decode_target(params, ctx) do
    [target_str] = params["_target"]
    [key, id] = String.split(target_str, "-")

    value =
      case {key, Map.get(params, target_str)} do
        {key, value}
        when key in ~w(late_policy retake_mode assessment_mode feedback_mode review_submission replacement_strategy) ->
          String.to_existing_atom(value)

        {key, value}
        when key in ~w(scoring_strategy_id time_limit max_attempts) and value != "" ->
          abs(String.to_integer(value))

        {key, value} when key in ~w(start_date end_date) ->
          FormatDateTime.datestring_to_utc_datetime(value, ctx)

        {key, value} when key in ~w(allow_hints batch_scoring secure_delivery) ->
          Utils.string_to_boolean(value)

        {_, value} ->
          value
      end

    {String.to_existing_atom(key), String.to_integer(id), value}
  end

  defp decode_params(params) do
    %{
      offset: Params.get_int_param(params, "offset", @default_params.offset),
      limit: Params.get_int_param(params, "limit", @default_params.limit),
      sort_order:
        Params.get_atom_param(
          params,
          "sort_order",
          [:asc, :desc],
          @default_params.sort_order
        ),
      sort_by:
        Params.get_atom_param(
          params,
          "sort_by",
          [
            :name,
            :available_date,
            :due_date,
            :max_attempts,
            :time_limit,
            :late_policy,
            :scoring,
            :grace_period,
            :retake_mode,
            :assessment_mode,
            :feedback_mode,
            :review_submission,
            :exceptions_count,
            :scoring_strategy_id,
            :allow_hints,
            :secure_delivery
          ],
          @default_params.sort_by
        ),
      text_search: Params.get_param(params, "text_search", @default_params.text_search),
      bulk_apply_selected_assessment_id:
        Params.get_int_param(
          params,
          "bulk_apply_selected_assessment_id",
          @default_params.bulk_apply_selected_assessment_id
        )
    }
  end

  defp settings_path(%{assigns: %{product_path_base: product_path_base}}, params)
       when is_binary(product_path_base) do
    query =
      params
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
      |> URI.encode_query()

    case query do
      "" -> "#{product_path_base}/assessment_settings/settings/all"
      query -> "#{product_path_base}/assessment_settings/settings/all?#{query}"
    end
  end

  defp settings_path(socket, params) do
    Routes.live_path(
      socket,
      OliWeb.Sections.AssessmentSettings.SettingsLive,
      socket.assigns.section.slug,
      :all,
      params
    )
  end

  defp apply_filters(assessments, params) do
    assessments =
      assessments
      |> maybe_filter_by_text(params.text_search)
      |> sort_by(params.sort_by, params.sort_order)

    {length(assessments), assessments |> Enum.drop(params.offset) |> Enum.take(params.limit)}
  end

  defp maybe_filter_by_text(assessments, nil), do: assessments
  defp maybe_filter_by_text(assessments, ""), do: assessments

  defp maybe_filter_by_text(assessments, text_search) do
    Enum.filter(assessments, fn assessment ->
      String.contains?(
        String.downcase(assessment.name),
        String.downcase(text_search)
      )
    end)
  end

  defp sort_by(assessments, sort_by, sort_order) do
    to_unix = fn
      nil -> 0
      datetime -> DateTime.to_unix(datetime)
    end

    case sort_by do
      :late_policy ->
        Enum.sort_by(
          assessments,
          fn
            %{late_start: :allow, late_submit: :allow} -> 1
            %{late_start: :disallow, late_submit: :allow} -> 2
            %{late_start: :disallow, late_submit: :disallow} -> 3
          end,
          sort_order
        )

      :available_date ->
        Enum.sort_by(assessments, fn a -> to_unix.(a.start_date) end, sort_order)

      :due_date ->
        Enum.sort_by(
          assessments,
          fn a ->
            if a.scheduling_type == :due_by, do: to_unix.(a.end_date), else: 0
          end,
          sort_order
        )

      _ ->
        Enum.sort_by(assessments, fn a -> Map.get(a, sort_by) end, sort_order)
    end
  end

  defp update_params(
         %{sort_by: current_sort_by, sort_order: current_sort_order} = params,
         %{
           sort_by: new_sort_by
         }
       )
       when current_sort_by == new_sort_by do
    toggled_sort_order = if current_sort_order == :asc, do: :desc, else: :asc
    update_params(params, %{sort_order: toggled_sort_order})
  end

  defp update_params(params, new_param) do
    Map.merge(params, new_param)
    |> purge_default_params()
  end

  defp purge_default_params(params) do
    # there is no need to add a param to the url if its value is equal to the default one
    Map.filter(params, fn {key, value} ->
      @default_params[key] != value
    end)
  end

  defp value_from_datetime(nil, _ctx), do: nil

  defp value_from_datetime(datetime, ctx) do
    datetime
    |> FormatDateTime.convert_datetime(ctx)
    |> FormatDateTime.format_datetime(precision: :simple_iso8601)
  end

  defp flash_to_liveview(socket, type, message) do
    send(self(), {:flash_message, type, message})
    socket
  end

  defp get_valid_assessment_id([], _), do: nil

  defp get_valid_assessment_id(assessments, nil),
    do: hd(assessments).resource_id

  defp get_valid_assessment_id(_assessments, id), do: id
end
