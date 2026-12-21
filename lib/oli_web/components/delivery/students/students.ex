defmodule OliWeb.Components.Delivery.Students do
  use OliWeb, :live_component

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.{Author, User}
  alias Oli.Delivery.{Metrics, GrantedCertificates}
  alias Oli.Delivery.Sections.InvitePartitioner
  alias OliWeb.Common.{SearchInput, Params, StripedPagedTable, Utils}
  alias OliWeb.Components.Delivery.CardHighlights

  alias OliWeb.Components.Delivery.InstructorDashboard.IntelligentDashboard.Tiles.DraftEmailModal
  alias OliWeb.Components.Delivery.Students.StudentSelection

  alias OliWeb.Components.Delivery.Utils, as: DeliveryUtils
  alias OliWeb.Delivery.Content.{PercentageSelector, MultiSelect, SelectDropdown}
  alias OliWeb.Delivery.InstructorDashboard.Helpers
  alias OliWeb.Delivery.InstructorDashboard.HTMLComponents
  alias OliWeb.Delivery.Sections.EnrollmentsTableModel
  alias OliWeb.Icons
  alias OliWeb.Router.Helpers, as: Routes
  alias Phoenix.LiveView.JS

  @default_params %{
    offset: 0,
    limit: 20,
    container_id: nil,
    section_slug: nil,
    page_id: nil,
    sort_order: :asc,
    sort_by: :name,
    text_search: nil,
    filter_by: :enrolled,
    payment_status: nil,
    selected_card_value: nil,
    container_filter_by: :students,
    navigation_data: Jason.encode!(%{}),
    progress_percentage: nil,
    progress_selector: nil,
    selected_proficiency_ids: Jason.encode!([])
  }

  @proficiency_options [
    %{id: 1, name: "Low", selected: false},
    %{id: 2, name: "Medium", selected: false},
    %{id: 3, name: "High", selected: false}
  ]

  def update(%{show_email_modal: show_email_modal} = _assigns, socket) do
    # Handle partial updates for show_email_modal
    {:ok, assign(socket, show_email_modal: show_email_modal)}
  end

  def update(
        %{
          params: params,
          section: section,
          ctx: ctx,
          students: students,
          dropdown_options: dropdown_options,
          active_tab: active_tab
        } = assigns,
        socket
      ) do
    {total_count, filtered_students, all_students} = apply_filters(students, params)

    certificate_pending_approval_count =
      Helpers.certificate_pending_approval_count(filtered_students, assigns[:certificate])

    active_ids =
      MapSet.new(
        for student <- all_students, student.enrollment_status == :enrolled, do: student.id
      )

    selected_students =
      Enum.filter(socket.assigns[:selected_students] || [], &MapSet.member?(active_ids, &1))

    {:ok, table_model} =
      EnrollmentsTableModel.new(
        filtered_students,
        section,
        ctx,
        assigns[:certificate],
        certificate_pending_approval_count,
        socket.assigns.myself,
        selected_students
      )

    read_only = assigns[:read_only] || false

    table_model =
      if read_only do
        %{
          table_model
          | column_specs:
              Enum.reject(
                table_model.column_specs,
                &(&1.name in [:selection, :payment_status, :certificate_status])
              )
        }
      else
        table_model
      end

    navigation_data = Jason.decode!(params.navigation_data)

    table_model =
      Map.merge(table_model, %{
        rows: filtered_students,
        sort_order: params.sort_order,
        sort_by_spec:
          Enum.find(table_model.column_specs, fn col_spec -> col_spec.name == params.sort_by end)
      })

    table_model_data = Map.put(table_model.data, :selected_students, selected_students)
    table_model = Map.put(table_model, :data, table_model_data)

    selected_card_value = Map.get(assigns.params, :selected_card_value, nil)
    students_count = students_count(students, params.filter_by)
    selected_emails = selected_student_emails(all_students, selected_students)

    card_props = [
      %{
        title: "Low Progress",
        count: Map.get(students_count, :low_progress),
        is_selected: selected_card_value == :low_progress,
        value: :low_progress
      },
      %{
        title: "Low Proficiency",
        count: Map.get(students_count, :low_proficiency),
        is_selected: selected_card_value == :low_proficiency,
        value: :low_proficiency
      },
      %{
        title: "Zero interaction in a week",
        count: Map.get(students_count, :zero_interaction_in_a_week),
        is_selected: selected_card_value == :zero_interaction_in_a_week,
        value: :zero_interaction_in_a_week
      }
    ]

    selected_proficiency_ids = Jason.decode!(params.selected_proficiency_ids)

    proficiency_options =
      update_proficiency_options(selected_proficiency_ids, @proficiency_options)

    selected_proficiency_options =
      Enum.reduce(proficiency_options, %{}, fn option, acc ->
        if option.selected,
          do: Map.put(acc, option.id, option.name),
          else: acc
      end)

    current_container =
      if assigns[:navigator_items] do
        Enum.find(assigns[:navigator_items], fn item ->
          item.resource_id == params.container_id
        end)
      else
        nil
      end

    title =
      case(active_tab) do
        :students -> "Students"
        :content -> get_container_title(current_container)
      end

    {:ok,
     assign(socket,
       id: assigns.id,
       total_count: total_count,
       table_model: table_model,
       params: params,
       section_id: section.id,
       section_slug: section.slug,
       section_open_and_free: section.open_and_free,
       section_title: section.title,
       read_only: read_only,
       email_scope_label: email_scope_label(active_tab, title),
       email_content_item: email_content_item(active_tab, title),
       section_certificate_enabled: section.certificate_enabled,
       all_students: all_students,
       dropdown_options: dropdown_options,
       view: assigns[:view],
       title: title,
       tab_name: Map.get(assigns, :tab_name, :students),
       show_progress_csv_download: Map.get(assigns, :show_progress_csv_download, false),
       add_enrollments_step: :step_1,
       add_enrollments_selected_role: :student,
       add_enrollments_emails: [],
       add_enrollments_invalid_emails: [],
       add_enrollments_grouped_by_status: %{
         enrolled: [],
         suspended: [],
         pending_confirmation: [],
         rejected: [],
         non_existing_users: [],
         not_enrolled_users: []
       },
       add_enrollments_effective_count: 0,
       inviter: if(is_nil(ctx.author), do: "user", else: "author"),
       current_user: ctx.user,
       current_author: ctx.author,
       card_props: card_props,
       navigation_data: navigation_data,
       navigator_items: assigns[:navigator_items],
       current_container: current_container,
       proficiency_options: proficiency_options,
       selected_proficiency_options: selected_proficiency_options,
       selected_proficiency_ids: selected_proficiency_ids,
       platform_name: Oli.Branding.brand_name(section),
       certificate: assigns[:certificate],
       certificate_requires_instructor_approval:
         assigns[:certificate] &&
           assigns.certificate.requires_instructor_approval,
       certificate_pending_email_notification_count:
         (assigns[:certificate] && assigns.certificate_pending_email_notification_count) || 0,
       selected_students: selected_students,
       selected_emails: selected_emails,
       show_email_modal: false
     )}
  end

  defp apply_filters(students, params) do
    students =
      students
      |> maybe_filter_by_text(params.text_search)
      |> maybe_filter_by_option(params.filter_by)
      |> maybe_filter_by_card(params.selected_card_value, params.filter_by)
      |> maybe_filter_by_progress(params.progress_selector, params.progress_percentage)
      |> maybe_filter_by_proficiency(params.selected_proficiency_ids)
      |> sort_by(params.sort_by, params.sort_order)

    {length(students), students |> Enum.drop(params.offset) |> Enum.take(params.limit), students}
  end

  defp maybe_filter_by_proficiency(students, "[]") do
    students
  end

  defp maybe_filter_by_proficiency(students, selected_proficiency_ids) do
    selected_proficiency_ids = Jason.decode!(selected_proficiency_ids)

    mapper_ids =
      Enum.reduce(selected_proficiency_ids, [], fn id, acc ->
        case id do
          1 -> ["Low" | acc]
          2 -> ["Medium" | acc]
          3 -> ["High" | acc]
          _ -> acc
        end
      end)

    Enum.filter(students, fn student ->
      student.overall_proficiency in mapper_ids
    end)
  end

  defp maybe_filter_by_progress(students, progress_selector, percentage) do
    case progress_selector do
      :is_equal_to ->
        Enum.filter(students, fn student ->
          parse_progress(student.progress || 0.0) == percentage
        end)

      :is_less_than_or_equal ->
        Enum.filter(students, fn student ->
          parse_progress(student.progress || 0.0) <= percentage
        end)

      :is_greather_than_or_equal ->
        Enum.filter(students, fn student ->
          parse_progress(student.progress || 0.0) >= percentage
        end)

      nil ->
        students
    end
  end

  defp parse_progress(progress) do
    {progress, _} =
      Float.round(progress * 100)
      |> Float.to_string()
      |> Integer.parse()

    progress
  end

  defp maybe_filter_by_text(students, nil), do: students
  defp maybe_filter_by_text(students, ""), do: students

  defp maybe_filter_by_text(students, text_search) do
    Enum.filter(students, fn student ->
      String.contains?(
        String.downcase(Utils.name(student.name, student.given_name, student.family_name)),
        String.downcase(text_search)
      )
    end)
  end

  defp maybe_filter_by_card(students, :low_progress, filter_by) do
    Enum.filter(students, fn student ->
      Metrics.progress_range(student.progress) == "Low" ||
        (is_nil(student.progress) and is_learner_selected(student, filter_by))
    end)
  end

  defp maybe_filter_by_card(students, :low_proficiency, filter_by) do
    Enum.filter(students, fn student ->
      student.overall_proficiency == "Low" ||
        (is_nil(student.overall_proficiency) and is_learner_selected(student, filter_by))
    end)
  end

  defp maybe_filter_by_card(students, :zero_interaction_in_a_week, filter_by) do
    Enum.filter(students, fn student ->
      inactive_for_week?(student.last_interaction) and is_learner_selected(student, filter_by)
    end)
  end

  defp maybe_filter_by_card(students, _, _filter_by), do: students

  defp inactive_for_week?(nil), do: false

  defp inactive_for_week?(last_interaction),
    do: Timex.diff(DateTime.utc_now(), last_interaction, :days) > 7

  defp maybe_filter_by_option(students, dropdown_value) do
    case dropdown_value do
      :all ->
        Enum.filter(students, &(&1.user_role_id == 4))

      status when status in [:enrolled, :unenrolled] ->
        Enum.filter(students, fn student ->
          student.enrollment_status == status and
            student.user_role_id == 4
        end)

      :suspended ->
        Enum.filter(students, fn student ->
          student.enrollment_status == :suspended and
            student.user_role_id == 4
        end)

      :paid ->
        Enum.filter(students, fn student ->
          student.enrollment_status == :enrolled and
            student.user_role_id == 4 and student.payment_status == :paid
        end)

      :not_paid ->
        Enum.filter(students, fn student ->
          student.enrollment_status == :enrolled and
            student.user_role_id == 4 and student.payment_status == :not_paid
        end)

      :grace_period ->
        Enum.filter(students, fn student ->
          student.enrollment_status == :enrolled and
            student.user_role_id == 4 and student.payment_status == :within_grace_period
        end)

      :non_students ->
        Enum.filter(students, fn student ->
          student.enrollment_status == :enrolled and
            student.user_role_id != 4
        end)

      :pending_confirmation ->
        Enum.filter(students, fn student -> student.enrollment_status == :pending_confirmation end)

      :rejected ->
        Enum.filter(students, fn student -> student.enrollment_status == :rejected end)

      _ ->
        students
    end
  end

  defp sort_by(students, sort_by, sort_order) do
    case sort_by do
      :name ->
        Enum.sort_by(
          students,
          fn student ->
            String.downcase(Utils.name(student.name, student.given_name, student.family_name))
          end,
          sort_order
        )

      :email ->
        Enum.sort_by(students, fn student -> String.downcase("#{student.email}") end, sort_order)

      :last_interaction ->
        Enum.sort_by(
          students,
          fn student ->
            case student.last_interaction do
              nil -> nil
              time -> NaiveDateTime.to_gregorian_seconds(time)
            end
          end,
          sort_order
        )

      :progress ->
        Enum.sort_by(
          students,
          fn student -> {student.progress || 0, student.family_name} end,
          sort_order
        )

      :overall_proficiency ->
        Enum.sort_by(
          students,
          fn student ->
            normalized = normalize_proficiency(student.overall_proficiency)

            {
              overall_proficiency_rank(normalized),
              normalized
            }
          end,
          sort_order
        )

      :engagement ->
        Enum.sort_by(students, fn student -> student.engagement end, sort_order)

      :payment_status ->
        Enum.sort_by(
          students,
          &{&1.payment_status, &1.payment_date && DateTime.to_unix(&1.payment_date)},
          sort_order
        )

      _ ->
        Enum.sort_by(
          students,
          fn student -> Utils.name(student.name, student.given_name, student.family_name) end,
          sort_order
        )
    end
  end

  attr(:ctx, :map, required: true)
  attr(:title, :string, default: "Students")
  attr(:tab_name, :atom, default: :students)
  attr(:section_slug, :string, default: nil)
  attr(:section_open_and_free, :boolean, default: false)
  attr(:params, :map, required: true)
  attr(:total_count, :integer, required: true)
  attr(:table_model, :map, required: true)
  attr(:dropdown_options, :list, required: true)
  attr(:show_progress_csv_download, :boolean, default: false)
  attr(:view, :atom)
  attr(:add_enrollments_step, :atom, default: :step_1)
  attr(:add_enrollments_selected_role, :atom, default: :student)
  attr(:add_enrollments_emails, :list, default: [])
  attr(:add_enrollments_invalid_emails, :list, default: [])
  attr(:current_user, :any, required: false)
  attr(:current_author, :any, required: false)
  attr(:inviter, :string, required: false)
  attr(:myself, :string, required: false)
  attr(:card_props, :list)
  attr(:previous_id, :integer)
  attr(:next_id, :integer)
  attr(:navigation_data, :map, required: true)
  attr(:show_email_modal, :boolean, default: false)

  def render(assigns) do
    ~H"""
    <div id={@id} class="flex flex-col gap-2 mb-10">
      <.live_component
        :if={!@read_only and @tab_name == :students}
        module={OliWeb.Components.LiveModal}
        id="students_table_add_enrollments_modal"
        title="Add enrollments"
        on_confirm={
          case @add_enrollments_step do
            :step_1 ->
              JS.push("add_enrollments_go_to_step_2", target: @myself)

            :step_2 ->
              JS.push("add_enrollments_go_to_step_3", target: @myself)

            :step_3 ->
              if(@add_enrollments_effective_count > 0,
                do: JS.dispatch("click", to: "#add_enrollments_form button"),
                else:
                  JS.dispatch("click",
                    to: "#students_table_add_enrollments_modal_backdrop button[phx-click='close']"
                  )
              )
          end
        }
        on_confirm_label={if @add_enrollments_step == :step_3, do: "Confirm", else: "Next"}
        on_cancel={
          if @add_enrollments_step == :step_1,
            do: nil,
            else: JS.push("add_enrollments_go_to_step_1", target: @myself)
        }
        on_confirm_disabled={if length(@add_enrollments_emails) == 0, do: true, else: false}
        on_cancel_label={if @add_enrollments_step == :step_1, do: nil, else: "Back"}
      >
        <.add_enrollments
          add_enrollments_emails={@add_enrollments_emails}
          add_enrollments_invalid_emails={@add_enrollments_invalid_emails}
          add_enrollments_step={@add_enrollments_step}
          add_enrollments_selected_role={@add_enrollments_selected_role}
          add_enrollments_grouped_by_status={@add_enrollments_grouped_by_status}
          add_enrollments_effective_count={@add_enrollments_effective_count}
          section_slug={@section_slug}
          target={@id}
          current_user={@current_user}
          current_author={@current_author}
          inviter={@inviter}
          myself={@myself}
        />
      </.live_component>

      <div :if={@params[:container_id]} class="flex flex-col mb-4">
        <div class="flex mt-4 mb-2">
          <.link navigate={@navigation_data["request_path"]} role="back button">
            <div class="flex gap-2 items-center">
              <Icons.left_chevron_blue />
              <div class="text-zinc-700 text-sm font-semibold tracking-tight dark:text-white">
                Back to {get_container_label(@current_container)}s
              </div>
            </div>
          </.link>
        </div>
        <div class="flex justify-center items-center">
          <.live_component
            id="containers_navigator"
            module={OliWeb.Components.Delivery.ListNavigator}
            items={@navigator_items}
            current_item_resource_id={@params[:container_id]}
            path_builder_fn={
              fn item ->
                ~p"/sections/#{@section_slug}/instructor_dashboard/insights/content?#{%{navigation_data: Jason.encode!(@navigation_data), container_id: item.resource_id}}"
              end
            }
          />
        </div>
      </div>

      <div class="bg-Surface-surface-primary shadow-sm">
        <div class="flex flex-row items-center justify-between px-4 pt-8 pb-4">
          <h4 class="self-center text-black dark:text-white text-lg font-bold leading-normal">
            {@title}
          </h4>
          <div :if={!@read_only} class="flex flex-row items-center gap-x-4">
            <button
              :if={@section_open_and_free and @tab_name == :students}
              phx-click="open"
              phx-target="#students_table_add_enrollments_modal"
              class="btn btn-sm rounded-md bg-Fill-Buttons-fill-primary text-Text-text-white text-sm font-semibold leading-none px-4 py-2"
            >
              Add Enrollments
            </button>
            <%= if @show_progress_csv_download do %>
              <a
                class="flex flex-row items-center gap-x-1 text-Text-text-link text-sm font-bold leading-none"
                href={
                  ~p(/sections/#{@section_slug}/instructor_dashboard/downloads/progress/#{@params.container_id || ""}/#{@title})
                }
                download="progress.csv"
              >
                Download Student Progress CSV <Icons.download stroke_class="stroke-Text-text-link" />
              </a>
            <% else %>
              <a
                href={
                  Routes.delivery_path(OliWeb.Endpoint, :download_students_progress, @section_slug,
                    status: @params.filter_by
                  )
                }
                download={"#{@section_slug}_students.csv"}
                class="flex flex-row items-center gap-x-1 text-Text-text-link text-sm font-bold leading-none"
              >
                Download <Icons.download stroke_class="stroke-Text-text-link" />
              </a>
            <% end %>
          </div>
        </div>

        <div class="flex flex-row mx-4 gap-x-4">
          <%= for card <- @card_props do %>
            <CardHighlights.render
              title={card.title}
              count={card.count}
              is_selected={card.is_selected}
              value={card.value}
              on_click={JS.push("select_card", target: @myself)}
              container_filter_by={@params.container_filter_by}
            />
          <% end %>
        </div>

        <div class="flex w-fit gap-2 mx-4 mt-4 mb-4 shadow-[0px_2px_6.099999904632568px_0px_rgba(0,0,0,0.10)] border border-Border-border-default bg-Background-bg-secondary">
          <div class="flex p-2 gap-2 items-center">
            <form for="search" phx-target={@myself} phx-change="search_student" class="w-56">
              <SearchInput.render
                id="students_search_input"
                aria_label="Search students"
                name="student_name"
                text={@params.text_search}
              />
            </form>

            <PercentageSelector.render
              target={@myself}
              percentage={@params.progress_percentage}
              selector={@params.progress_selector}
            />

            <MultiSelect.render
              id="proficiency_select"
              options={@proficiency_options}
              selected_values={@selected_proficiency_options}
              selected_ids={@selected_proficiency_ids}
              target={@myself}
              disabled={@proficiency_options == []}
              placeholder="Proficiency"
            />

            <SelectDropdown.render
              :if={!@read_only}
              id="filter-select"
              name="filter"
              phx_change="filter_by"
              target={@myself}
              selected_value={@params[:filter_by]}
              options={@dropdown_options}
              label="Enrolled"
            />

            <button
              class="ml-2 mr-6 text-center text-Text-text-high text-sm font-normal leading-none flex items-center gap-x-2 hover:text-Text-text-button"
              phx-click="clear_all_filters"
              phx-target={@myself}
            >
              <Icons.trash /> Clear All Filters
            </button>

            <.live_component
              :if={!@read_only}
              id="email_button_component"
              module={OliWeb.Components.Delivery.Students.EmailButton}
              selected_students={@selected_students}
              selected_emails={@selected_emails}
              students={@all_students}
              section_title={@section_title}
              instructor_email={issued_by_email(@current_author, @current_user)}
              section_slug={@section_slug}
              show_component={length(@selected_students) > 0}
            />

            <.live_component
              :if={!@read_only}
              id="bulk_email_certificate_status_component"
              module={OliWeb.Components.Delivery.Students.Certificates.BulkCertificateStatusEmail}
              show_component={
                @section_certificate_enabled and
                  @certificate_pending_email_notification_count > 0
              }
            />
          </div>
        </div>

        <StripedPagedTable.render
          table_model={@table_model}
          total_count={@total_count}
          offset={@params.offset}
          limit={@params.limit}
          render_top_info={false}
          additional_table_class="instructor_dashboard_table"
          sort={JS.push("paged_table_sort", target: @myself)}
          sort_button={true}
          sort_button_class="text-left"
          table_id="students-table"
          page_change={JS.push("paged_table_page_change", target: @myself)}
          limit_change={JS.push("paged_table_limit_change", target: @myself)}
          show_limit_change={true}
          allow_selection={!@read_only}
          selection_change={JS.push("paged_table_selection_change", target: @myself)}
          sticky_header_offset={56}
        />
        <HTMLComponents.view_example_student_progress_modal />

        <.live_component
          :if={!@read_only}
          id="certificate_email_notification_modals"
          module={OliWeb.Components.Delivery.Students.Certificates.EmailNotificationModals}
          actor={Map.take(assigns, [:current_user, :current_author])}
          selected_student={nil}
          platform_name={@platform_name}
          course_name={@section_title}
          instructor_email={issued_by_email(@current_author, @current_user)}
          selected_modal={nil}
          granted_certificate_guid={nil}
          section_slug={@section_slug}
          certificate_label={GrantedCertificates.certificate_label(false)}
        />

        <.live_component
          :if={!@read_only and @show_email_modal}
          id={"draft_email_modal_#{@id}"}
          module={DraftEmailModal}
          actor={Map.take(assigns, [:current_user, :current_author])}
          modal_dom_id={"draft_email_modal_#{@id}"}
          students={
            StudentSelection.recipients(
              @all_students,
              @selected_students,
              &Utils.name(&1.name, &1.given_name, &1.family_name)
            )
          }
          section_id={@section_id}
          section_title={@section_title}
          section_slug={@section_slug}
          instructor_email={issued_by_email(@current_author, @current_user)}
          instructor_name={issued_by_name(@current_author, @current_user)}
          situation_key={:beginning_course}
          scope_label={@email_scope_label}
          content_item={@email_content_item}
          show_modal={@show_email_modal}
          email_handler_id={@id}
        />
      </div>
    </div>
    """
  end

  defp issued_by_email(author, _user) when not is_nil(author), do: author.email
  defp issued_by_email(_author, user), do: user.email

  defp issued_by_name(author, _user) when not is_nil(author), do: DeliveryUtils.user_name(author)
  defp issued_by_name(_author, user), do: DeliveryUtils.user_name(user)

  defp selected_student_emails(all_students, selected_students) do
    selected_student_ids = MapSet.new(selected_students)

    all_students
    |> Enum.filter(&(MapSet.member?(selected_student_ids, &1.id) and is_binary(&1.email)))
    |> Enum.map(& &1.email)
    |> Oli.Utils.normalize_and_join_strings(", ", unique: true)
  end

  # The Students component is mounted for both the Student Overview
  # (active_tab :students) and the Content -> Student list (active_tab :content).
  # No actionable signal exists for either, so the situation is :beginning_course
  # (see gaps.md G-J02); the content scope is carried via scope_label + content_item.
  defp email_scope_label(:content, container_title) when is_binary(container_title),
    do: container_title

  defp email_scope_label(_active_tab, _title), do: "All students"

  defp email_content_item(:content, container_title) when is_binary(container_title),
    do: %{title: container_title}

  defp email_content_item(_active_tab, _title), do: nil

  #### Add enrollments modal related stuff ####
  def add_enrollments(%{add_enrollments_step: :step_1} = assigns) do
    ~H"""
    <div class="px-4">
      <p class="mb-2">
        Please write the email addresses of the users you want to invite to the course.
      </p>
      <OliWeb.Components.EmailList.render
        id="enrollments_email_list"
        emails_list={@add_enrollments_emails}
        invalid_emails={@add_enrollments_invalid_emails}
        on_update="add_enrollments_update_list"
        on_remove="add_enrollments_remove_from_list"
        target={@target}
      />
      <label class="flex flex-col mt-4 w-40 ml-auto">
        <small class="torus-small uppercase">Role</small>
        <form class="w-full" phx-change="add_enrollments_change_selected_role" phx-target={@myself}>
          <select name="role" class="torus-select w-full">
            <option selected={:instructor == @add_enrollments_selected_role} value={:instructor}>
              Instructor
            </option>
            <option selected={:student == @add_enrollments_selected_role} value={:student}>
              Student
            </option>
          </select>
        </form>
      </label>
    </div>
    """
  end

  def add_enrollments(%{add_enrollments_step: :step_2} = assigns) do
    ~H"""
    <div class="px-4 flex flex-col space-y-4">
      <div
        :if={@add_enrollments_grouped_by_status[:non_existing_users] not in [[], nil]}
        id="non_existing_users"
      >
        <p>
          The following emails don't exist in the database. If you still want to proceed, an email will be sent and they
          will become enrolled once they sign up. Please, review them and click on "Next" to continue.
        </p>
        <div>
          <li class="list-none mt-4 max-h-80 overflow-y-scroll">
            <%= for email <- @add_enrollments_grouped_by_status[:non_existing_users] do %>
              <ul class="odd:bg-Table-table-row-1 even:bg-Table-table-row-2 p-2 first:rounded-t last:rounded-b">
                <div class="flex items-center justify-between">
                  <p>{email}</p>
                  <button
                    phx-click={
                      JS.push("add_enrollments_remove_from_list",
                        value: %{email: email, status: :non_existing_users},
                        target: "##{@target}"
                      )
                    }
                    class="torus-button error"
                  >
                    Remove
                  </button>
                </div>
              </ul>
            <% end %>
          </li>
        </div>
      </div>

      <div
        :if={@add_enrollments_grouped_by_status[:pending_confirmation] not in [[], nil]}
        id="pending_confirmation_enrollments"
      >
        <p>
          The following emails have a "pending confirmation" invitation. A new invitation will be sent by email.
        </p>
        <div>
          <li class="list-none mt-4 max-h-80 overflow-y-scroll">
            <%= for email <- @add_enrollments_grouped_by_status[:pending_confirmation] do %>
              <ul class="odd:bg-Table-table-row-1 even:bg-Table-table-row-2 p-2 first:rounded-t last:rounded-b">
                <div class="flex items-center justify-between">
                  <p>{email}</p>
                  <button
                    phx-click={
                      JS.push("add_enrollments_remove_from_list",
                        value: %{email: email, status: :pending_confirmation},
                        target: "##{@target}"
                      )
                    }
                    class="torus-button error"
                  >
                    Remove
                  </button>
                </div>
              </ul>
            <% end %>
          </li>
        </div>
      </div>

      <div
        :if={@add_enrollments_grouped_by_status[:rejected] not in [[], nil]}
        id="rejected_enrollments"
      >
        <p>
          The following emails have a "rejected" invitation. A new invitation will be sent by email.
        </p>
        <div>
          <li class="list-none mt-4 max-h-80 overflow-y-scroll">
            <%= for email <- @add_enrollments_grouped_by_status[:rejected] do %>
              <ul class="odd:bg-Table-table-row-1 even:bg-Table-table-row-2 p-2 first:rounded-t last:rounded-b">
                <div class="flex items-center justify-between">
                  <p>{email}</p>
                  <button
                    phx-click={
                      JS.push("add_enrollments_remove_from_list",
                        value: %{email: email, status: :rejected},
                        target: "##{@target}"
                      )
                    }
                    class="torus-button error"
                  >
                    Remove
                  </button>
                </div>
              </ul>
            <% end %>
          </li>
        </div>
      </div>

      <div
        :if={@add_enrollments_grouped_by_status[:suspended] not in [[], nil]}
        id="suspended_enrollments"
      >
        <p>
          The following emails have a "suspended" enrollment. A new invitation will be sent by email so they can rejoin.
        </p>
        <div>
          <li class="list-none mt-4 max-h-80 overflow-y-scroll">
            <%= for email <- @add_enrollments_grouped_by_status[:suspended] do %>
              <ul class="odd:bg-Table-table-row-1 even:bg-Table-table-row-2 p-2 first:rounded-t last:rounded-b">
                <div class="flex items-center justify-between">
                  <p>{email}</p>
                  <button
                    phx-click={
                      JS.push("add_enrollments_remove_from_list",
                        value: %{email: email, status: :suspended},
                        target: "##{@target}"
                      )
                    }
                    class="torus-button error"
                  >
                    Remove
                  </button>
                </div>
              </ul>
            <% end %>
          </li>
        </div>
      </div>

      <div :if={@add_enrollments_grouped_by_status[:enrolled] not in [[], nil]} id="already_enrolled">
        <p>
          The following emails are already enrolled in the course (no email invitation will be sent)
        </p>
        <div>
          <li class="list-none mt-4 max-h-80 overflow-y-scroll">
            <%= for email <- @add_enrollments_grouped_by_status[:enrolled] do %>
              <ul class="odd:bg-Table-table-row-1 even:bg-Table-table-row-2 p-2 first:rounded-t last:rounded-b">
                <div class="flex items-center justify-between">
                  <p>{email}</p>
                  <button
                    phx-click={
                      JS.push("add_enrollments_remove_from_list",
                        value: %{email: email, status: :enrolled},
                        target: "##{@target}"
                      )
                    }
                    class="torus-button error"
                  >
                    Remove
                  </button>
                </div>
              </ul>
            <% end %>
          </li>
        </div>
      </div>
    </div>
    """
  end

  def add_enrollments(
        %{add_enrollments_step: :step_3, add_enrollments_effective_count: 0} = assigns
      ) do
    ~H"""
    <div class="px-4">
      <p>
        The emails you provided are already enrolled in the course. No email invitation will be sent.
      </p>
    </div>
    """
  end

  def add_enrollments(%{add_enrollments_step: :step_3} = assigns) do
    ~H"""
    <.form
      for={%{}}
      id="add_enrollments_form"
      class="hidden"
      method="POST"
      action={Routes.invite_path(OliWeb.Endpoint, :create_bulk, @section_slug)}
    >
      <input
        name="non_existing_users_emails"
        value={Jason.encode!(List.wrap(@add_enrollments_grouped_by_status[:non_existing_users]))}
        hidden
      />
      <input
        name="not_enrolled_users_emails"
        value={Jason.encode!(List.wrap(@add_enrollments_grouped_by_status[:not_enrolled_users]))}
        hidden
      />
      <input
        name="not_active_enrolled_users_emails"
        value={
          Jason.encode!(
            List.wrap(@add_enrollments_grouped_by_status[:suspended]) ++
              List.wrap(@add_enrollments_grouped_by_status[:pending_confirmation]) ++
              List.wrap(@add_enrollments_grouped_by_status[:rejected])
          )
        }
        hidden
      />
      <input name="role" value={@add_enrollments_selected_role} />
      <input name="section_slug" value={@section_slug} />
      <input name="inviter" value={@inviter} />
      <button type="submit" class="hidden" />
    </.form>
    <div class="px-4">
      <p>
        Are you sure you want to send an enrollment email invitation to {"#{if @add_enrollments_effective_count == 1, do: "one user", else: "#{@add_enrollments_effective_count} users"}"}?
      </p>
      <.inviter
        current_author={@current_author}
        current_user={@current_user}
        inviter={@inviter}
        myself={@myself}
      />
    </div>
    """
  end

  attr(:current_author, :any, required: true)
  attr(:current_user, :any, required: true)
  attr(:inviter, :string, required: true)
  attr(:myself, :string, required: true)

  defp inviter(assigns) do
    ~H"""
    <div
      :if={show_senders(@current_author, @current_user)}
      class="mt-5 p-5 border-solid border-2 border-Border-border-bold rounded"
    >
      <p>You're signed with two accounts.</p>
      <p>Please select the one to use as an inviter:</p>
      <fieldset class="mt-2">
        <div class="ml-2">
          <input
            type="radio"
            id="author"
            name="inviter"
            phx-value-inviter="author"
            phx-click="select_inviter"
            phx-target={@myself}
            checked={@inviter == "author"}
          />
          <label for="author" class="ml-2">{Map.get(@current_author, :name)}</label>
        </div>
        <div class="ml-2">
          <input
            type="radio"
            id="user"
            name="inviter"
            phx-value-inviter="user"
            phx-click="select_inviter"
            phx-target={@myself}
            checked={@inviter == "user"}
          />
          <label for="user" class="ml-2">{Map.get(@current_user, :name)}</label>
        </div>
      </fieldset>
    </div>
    """
  end

  def handle_event("add_enrollments_" <> _, _, %{assigns: %{read_only: true}} = socket),
    do: {:noreply, socket}

  def handle_event(event, _, %{assigns: %{read_only: true}} = socket)
      when event in ~w(select_inviter select_all_students paged_table_selection_change filter_by show_email_modal),
      do: {:noreply, socket}

  def handle_event("toggle_selected", %{"_target" => [id]}, socket) do
    selected_id = String.to_integer(id)
    do_update_selection(socket, selected_id)
  end

  def handle_event("apply_proficiency_filter", _params, socket) do
    %{
      selected_proficiency_ids: selected_proficiency_ids
    } = socket.assigns

    {:noreply,
     push_patch(socket,
       to:
         Routes.live_path(
           socket,
           OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
           socket.assigns.section_slug,
           socket.assigns.view,
           socket.assigns.tab_name,
           update_params(socket.assigns.params, %{
             selected_proficiency_ids: Jason.encode!(selected_proficiency_ids),
             offset: 0
           })
         )
     )}
  end

  def handle_event(
        "apply_progress_filter",
        %{
          "progress_percentage" => progress_percentage,
          "progress" => %{"option" => progress_selector}
        },
        socket
      ) do
    new_params = %{
      progress_percentage: progress_percentage,
      progress_selector: progress_selector
    }

    {:noreply,
     push_patch(socket,
       to:
         Routes.live_path(
           socket,
           OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
           socket.assigns.section_slug,
           socket.assigns.view,
           socket.assigns.tab_name,
           update_params(socket.assigns.params, Map.put(new_params, :offset, 0))
         )
     )}
  end

  def handle_event("clear_all_filters", _params, socket) do
    %{section_slug: section_slug, view: view, params: params} = socket.assigns

    path =
      case view do
        :overview ->
          ~p"/sections/#{section_slug}/instructor_dashboard/overview/students"

        :insights ->
          new_params = %{
            navigation_data: params.navigation_data,
            container_id: params.container_id
          }

          ~p"/sections/#{section_slug}/instructor_dashboard/insights/content?#{new_params}"
      end

    {:noreply, push_patch(socket, to: path)}
  end

  def handle_event("select_card", %{"selected" => value}, socket) do
    value =
      if String.to_existing_atom(value) == Map.get(socket.assigns.params, :selected_card_value),
        do: nil,
        else: String.to_existing_atom(value)

    send(
      self(),
      {:selected_card_students, {value, socket.assigns.params.container_id, socket.assigns.view}}
    )

    {:noreply, socket}
  end

  def handle_event("select_inviter", %{"inviter" => inviter}, socket) do
    {:noreply, assign(socket, :inviter, inviter)}
  end

  def handle_event("add_enrollments_go_to_step_1", _, socket) do
    {:noreply, assign(socket, :add_enrollments_step, :step_1)}
  end

  def handle_event("add_enrollments_go_to_step_2", _, socket) do
    all_required_enrollments =
      InvitePartitioner.normalize_emails(socket.assigns.add_enrollments_emails)

    add_enrollments_grouped_by_status =
      InvitePartitioner.partition(socket.assigns.section_slug, all_required_enrollments)

    if add_enrollment_warning_step_required?(
         add_enrollments_grouped_by_status,
         all_required_enrollments
       ) do
      {:noreply,
       assign(socket, %{
         add_enrollments_step: :step_2,
         add_enrollments_grouped_by_status: add_enrollments_grouped_by_status
       })}
    else
      {:noreply,
       assign(socket, %{
         add_enrollments_step: :step_3,
         add_enrollments_grouped_by_status: add_enrollments_grouped_by_status,
         add_enrollments_effective_count:
           add_enrollments_effective_count(add_enrollments_grouped_by_status)
       })}
    end
  end

  def handle_event("add_enrollments_go_to_step_3", _, socket) do
    {:noreply,
     assign(socket, %{
       add_enrollments_step: :step_3,
       add_enrollments_effective_count:
         add_enrollments_effective_count(socket.assigns.add_enrollments_grouped_by_status)
     })}
  end

  def handle_event("add_enrollments_change_selected_role", %{"role" => role}, socket) do
    {:noreply, assign(socket, :add_enrollments_selected_role, String.to_existing_atom(role))}
  end

  def handle_event("add_enrollments_update_list", %{"value" => list}, socket)
      when is_list(list) do
    current_emails = socket.assigns.add_enrollments_emails
    current_invalid_emails = socket.assigns.add_enrollments_invalid_emails

    {valid_emails, invalid_emails} = Enum.split_with(list, &Oli.Utils.validate_email/1)

    maybe_updated_add_enrollments_invalid_emails =
      remove_duplicates(current_invalid_emails, invalid_emails)

    maybe_updated_add_enrollments_emails = remove_duplicates(current_emails, valid_emails)

    socket =
      assign(socket,
        add_enrollments_emails: maybe_updated_add_enrollments_emails,
        add_enrollments_invalid_emails: maybe_updated_add_enrollments_invalid_emails
      )

    {:noreply, socket}
  end

  def handle_event("add_enrollments_update_list", %{"value" => value}, socket) do
    current_emails = socket.assigns.add_enrollments_emails
    current_invalid_emails = socket.assigns.add_enrollments_invalid_emails

    socket =
      if Oli.Utils.validate_email(value) do
        maybe_updated_add_enrollments_emails = remove_duplicates(current_emails, value)
        assign(socket, add_enrollments_emails: maybe_updated_add_enrollments_emails)
      else
        maybe_updated_add_enrollments_invalid_emails =
          remove_duplicates(current_invalid_emails, value)

        assign(socket,
          add_enrollments_invalid_emails: maybe_updated_add_enrollments_invalid_emails
        )
      end

    {:noreply, socket}
  end

  def handle_event(
        "add_enrollments_remove_from_list",
        %{"email" => email, "status" => status},
        socket
      ) do
    add_enrollments_emails = Enum.filter(socket.assigns.add_enrollments_emails, &(&1 != email))

    add_enrollments_grouped_by_status =
      update_enrollments_grouped_by_status(
        socket.assigns.add_enrollments_grouped_by_status,
        email,
        status
      )

    step =
      cond do
        length(add_enrollments_emails) == 0 ->
          :step_1

        socket.assigns.add_enrollments_step == :step_2 and
            !add_enrollment_warning_step_required?(
              add_enrollments_grouped_by_status,
              add_enrollments_emails
            ) ->
          :step_1

        true ->
          socket.assigns.add_enrollments_step
      end

    {:noreply,
     assign(socket, %{
       add_enrollments_emails: add_enrollments_emails,
       add_enrollments_grouped_by_status: add_enrollments_grouped_by_status,
       add_enrollments_effective_count:
         add_enrollments_effective_count(add_enrollments_grouped_by_status),
       add_enrollments_step: step
     })}
  end

  def handle_event(
        "add_enrollments_remove_from_list",
        %{"email" => email},
        socket
      ) do
    {:noreply,
     assign(socket, %{
       add_enrollments_emails: Enum.filter(socket.assigns.add_enrollments_emails, &(&1 != email))
     })}
  end

  #### End of enrollments modal related stuff ####

  def handle_event("search_student", %{"student_name" => student_name}, socket) do
    {:noreply,
     push_patch(socket,
       to:
         Routes.live_path(
           socket,
           OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
           socket.assigns.section_slug,
           socket.assigns.view,
           socket.assigns.tab_name,
           update_params(socket.assigns.params, %{text_search: student_name, offset: 0})
         )
     )}
  end

  def handle_event("paged_table_page_change", %{"limit" => limit, "offset" => offset}, socket) do
    {:noreply,
     push_patch(socket,
       to:
         Routes.live_path(
           socket,
           OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
           socket.assigns.section_slug,
           socket.assigns.view,
           socket.assigns.tab_name,
           update_params(socket.assigns.params, %{limit: limit, offset: offset})
         )
     )}
  end

  def handle_event(
        "paged_table_limit_change",
        params,
        %{assigns: %{params: current_params}} = socket
      ) do
    new_limit = Params.get_int_param(params, "limit", 20)

    new_offset =
      OliWeb.Common.PagingParams.calculate_new_offset(
        current_params.offset,
        new_limit,
        socket.assigns.total_count
      )

    {:noreply,
     push_patch(socket,
       to:
         Routes.live_path(
           socket,
           OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
           socket.assigns.section_slug,
           socket.assigns.view,
           socket.assigns.tab_name,
           update_params(socket.assigns.params, %{limit: new_limit, offset: new_offset})
         )
     )}
  end

  def handle_event("paged_table_sort", %{"sort_by" => sort_by} = _params, socket) do
    {:noreply,
     push_patch(socket,
       to:
         Routes.live_path(
           socket,
           OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
           socket.assigns.section_slug,
           socket.assigns.view,
           socket.assigns.tab_name,
           update_params(socket.assigns.params, %{
             sort_by: String.to_existing_atom(sort_by),
             offset: 0
           })
         )
     )}
  end

  def handle_event("select_all_students", _params, socket) do
    all_student_ids =
      for student <- socket.assigns.all_students,
          student.enrollment_status == :enrolled,
          do: student.id

    current_selected = MapSet.new(socket.assigns[:selected_students] || [])

    # If all students are already selected, deselect all; otherwise select all
    selected_students =
      if MapSet.size(current_selected) > 0 &&
           MapSet.equal?(current_selected, MapSet.new(all_student_ids)) do
        []
      else
        all_student_ids
      end

    # Recreate the table model with updated selected_students to refresh the header checkbox
    certificate_pending_approval_count =
      Helpers.certificate_pending_approval_count(
        socket.assigns.table_model.rows,
        socket.assigns[:certificate]
      )

    {:ok, new_table_model} =
      EnrollmentsTableModel.new(
        socket.assigns.table_model.rows,
        socket.assigns.table_model.data.section,
        socket.assigns.table_model.data.ctx,
        socket.assigns[:certificate],
        certificate_pending_approval_count,
        socket.assigns.myself,
        selected_students
      )

    # Preserve the existing table state (sort, etc.)
    table_model =
      Map.merge(new_table_model, %{
        sort_order: socket.assigns.table_model.sort_order,
        sort_by_spec: socket.assigns.table_model.sort_by_spec
      })

    {:noreply,
     assign(socket,
       selected_students: selected_students,
       selected_emails: selected_student_emails(socket.assigns.all_students, selected_students),
       table_model: table_model,
       show_email_modal: false
     )}
  end

  def handle_event("paged_table_selection_change", %{"id" => selected_student_id}, socket) do
    # Toggle selection - if already selected, remove it, otherwise add it
    selected_students = socket.assigns[:selected_students] || []

    selected_students =
      if Enum.any?(
           socket.assigns.all_students,
           &(&1.id == selected_student_id and &1.enrollment_status == :enrolled)
         ) do
        if selected_student_id in selected_students do
          List.delete(selected_students, selected_student_id)
        else
          [selected_student_id | selected_students]
        end
      else
        selected_students
      end

    # Recreate the table model with updated selected_students to refresh the header checkbox
    certificate_pending_approval_count =
      Helpers.certificate_pending_approval_count(
        socket.assigns.table_model.rows,
        socket.assigns[:certificate]
      )

    {:ok, new_table_model} =
      EnrollmentsTableModel.new(
        socket.assigns.table_model.rows,
        socket.assigns.table_model.data.section,
        socket.assigns.table_model.data.ctx,
        socket.assigns[:certificate],
        certificate_pending_approval_count,
        socket.assigns.myself,
        selected_students
      )

    # Preserve the existing table state (sort, etc.)
    table_model =
      Map.merge(new_table_model, %{
        sort_order: socket.assigns.table_model.sort_order,
        sort_by_spec: socket.assigns.table_model.sort_by_spec
      })

    {:noreply,
     assign(socket,
       selected_students: selected_students,
       selected_emails: selected_student_emails(socket.assigns.all_students, selected_students),
       table_model: table_model,
       show_email_modal: false
     )}
  end

  def handle_event("filter_by", %{"filter" => filter}, socket) do
    {:noreply,
     push_patch(socket,
       to:
         Routes.live_path(
           socket,
           OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
           socket.assigns.section_slug,
           socket.assigns.view,
           socket.assigns.tab_name,
           update_params(socket.assigns.params, %{
             filter_by: String.to_existing_atom(filter),
             offset: 0
           })
         )
     )}
  end

  def handle_event("show_email_modal", _params, socket) do
    {:noreply, assign(socket, show_email_modal: true)}
  end

  def decode_params(params) do
    %{
      offset: Params.get_int_param(params, "offset", @default_params.offset),
      limit: Params.get_int_param(params, "limit", @default_params.limit),
      container_id: Params.get_int_param(params, "container_id", @default_params.container_id),
      section_slug: Params.get_int_param(params, "section_slug", @default_params.section_slug),
      page_id: Params.get_int_param(params, "page_id", @default_params.page_id),
      sort_order:
        Params.get_atom_param(params, "sort_order", [:asc, :desc], @default_params.sort_order),
      sort_by:
        Params.get_atom_param(
          params,
          "sort_by",
          [
            :name,
            :email,
            :last_interaction,
            :progress,
            :overall_proficiency,
            :engagement,
            :payment_status
          ],
          @default_params.sort_by
        ),
      text_search: Params.get_param(params, "text_search", @default_params.text_search),
      filter_by:
        Params.get_atom_param(
          params,
          "filter_by",
          [
            :enrolled,
            :unenrolled,
            :all,
            :suspended,
            :paid,
            :not_paid,
            :grace_period,
            :non_students,
            :pending_confirmation,
            :rejected
          ],
          @default_params.filter_by
        ),
      selected_card_value:
        Params.get_atom_param(
          params,
          "selected_card_value",
          [:low_progress, :low_proficiency, :zero_interaction_in_a_week],
          @default_params.selected_card_value
        ),
      container_filter_by:
        Params.get_atom_param(
          params,
          "container_filter_by",
          [:students],
          @default_params.container_filter_by
        ),
      navigation_data:
        Params.get_param(params, "navigation_data", @default_params.navigation_data),
      progress_percentage:
        Params.get_int_param(params, "progress_percentage", @default_params.progress_percentage),
      progress_selector:
        Params.get_atom_param(
          params,
          "progress_selector",
          [:is_equal_to, :is_less_than_or_equal, :is_greather_than_or_equal],
          @default_params.progress_selector
        ),
      selected_proficiency_ids:
        Params.get_param(
          params,
          "selected_proficiency_ids",
          @default_params.selected_proficiency_ids
        )
    }
  end

  defp update_params(%{sort_by: current_sort_by, sort_order: current_sort_order} = params, %{
         sort_by: new_sort_by
       })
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

  defp show_senders(%Author{} = _current_author, %User{} = _current_user), do: true
  defp show_senders(_current_author, _current_user), do: false

  defp remove_duplicates(current_elements, new_elements) do
    new_elements
    |> List.wrap()
    |> MapSet.new()
    |> MapSet.union(MapSet.new(current_elements))
    |> MapSet.to_list()
  end

  defp students_count(students, filter_by) do
    %{
      low_progress:
        Enum.count(students, fn student ->
          (Metrics.progress_range(student.progress) == "Low" ||
             is_nil(student.progress)) and is_learner_selected(student, filter_by)
        end),
      low_proficiency:
        Enum.count(students, fn student ->
          student.overall_proficiency == "Low" ||
            (is_nil(student.overall_proficiency) and is_learner_selected(student, filter_by))
        end),
      zero_interaction_in_a_week:
        Enum.count(students, fn student ->
          inactive_for_week?(student.last_interaction) and is_learner_selected(student, filter_by)
        end)
    }
  end

  defp overall_proficiency_rank(value) do
    case value do
      "high" -> 0
      "medium" -> 1
      "low" -> 2
      _ -> 3
    end
  end

  defp normalize_proficiency(value) do
    value
    |> to_string()
    |> String.trim()
    |> String.downcase()
  end

  ## Determine if a learner is selected based on the filter_by value
  defp is_learner_selected(student, filter_by) do
    student_role_id = ContextRoles.get_role(:context_learner).id

    (filter_by == :all or student.enrollment_status == filter_by) and
      student.user_role_id == student_role_id
  end

  defp update_proficiency_options(selected_proficiency_ids, proficiency_options) do
    Enum.map(proficiency_options, fn option ->
      if option.id in selected_proficiency_ids,
        do: %{option | selected: true},
        else: option
    end)
  end

  defp do_update_selection(socket, selected_id) do
    %{proficiency_options: proficiency_options} = socket.assigns

    updated_options =
      Enum.map(proficiency_options, fn option ->
        if option.id == selected_id, do: %{option | selected: !option.selected}, else: option
      end)

    {selected_proficiency_options, selected_ids} =
      Enum.reduce(updated_options, {%{}, []}, fn option, {values, acc_ids} ->
        if option.selected,
          do: {Map.put(values, option.id, option.name), [option.id | acc_ids]},
          else: {values, acc_ids}
      end)

    {:noreply,
     assign(socket,
       selected_proficiency_options: selected_proficiency_options,
       proficiency_options: updated_options,
       selected_proficiency_ids: selected_ids
     )}
  end

  _docp = """
  Checks if the step 2 of the "add enrollments" wizard is required to be shown.
  It should be shown if not existing users and/or users with any enrollment
  status ("enrolled", "pending_confirmation", "rejected" or "suspended") where required by the instructor.
  """

  defp add_enrollment_warning_step_required?(
         add_enrollments_grouped_by_status,
         all_required_enrollments
       ),
       do:
         length(add_enrollments_grouped_by_status[:not_enrolled_users] || []) !=
           length(all_required_enrollments)

  _docp = """
  Counts the amount of enrollments invitations that will be sent, not
  considering the ones that are already enrolled to the course.
  """

  defp add_enrollments_effective_count(add_enrollments_grouped_by_status) do
    add_enrollments_grouped_by_status
    |> Map.drop([:enrolled])
    |> Enum.reduce(0, fn {_, emails}, acc ->
      length(emails) + acc
    end)
  end

  defp update_enrollments_grouped_by_status(
         add_enrollments_grouped_by_status,
         email,
         status
       ) do
    Map.update(
      add_enrollments_grouped_by_status,
      String.to_existing_atom(status),
      [],
      fn emails ->
        Enum.filter(emails, fn e -> e != email end)
      end
    )
  end

  defp get_container_label(nil), do: ""

  defp get_container_label(container) do
    case container.numbering_level do
      1 -> "Unit"
      2 -> "Module"
      _ -> "Section"
    end
  end

  # A container absent from the suppression-aware numbering map (an unnumbered top-level
  # unit, or a descendant of one) has `numbering_index: nil`; show its bare title instead
  # of a numbering prefix, matching how Learn presents a suppressed unit.
  defp get_container_title(%{numbering_index: nil} = container) do
    "#{container.title} Student Insights"
  end

  defp get_container_title(container) do
    "#{get_container_label(container)} #{container.numbering_index}: #{container.title} Student Insights"
  end
end
