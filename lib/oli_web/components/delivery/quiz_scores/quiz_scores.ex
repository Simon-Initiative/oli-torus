defmodule OliWeb.Components.Delivery.QuizScores do
  use OliWeb, :live_component

  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.EnrollmentBrowseOptions
  alias Oli.Grading
  alias Oli.Repo.Paging
  alias Oli.Repo.Sorting
  alias Oli.Resources
  alias OliWeb.Icons
  alias OliWeb.Common.{Params, SearchInput, StripedPagedTable}
  alias OliWeb.Grades.GradebookTableModel
  alias OliWeb.Router.Helpers, as: Routes
  alias Phoenix.LiveView.JS

  @default_params %{
    offset: 0,
    limit: 20,
    sort_order: :asc,
    sort_by: :index,
    text_search: nil,
    status: :enrolled,
    show_all_links: false
  }

  def update(%{params: params, section: section} = assigns, socket) do
    read_only = assigns[:read_only] || false
    socket = assign(socket, read_only: read_only)
    params = decode_params(params, assigns[:student_id])

    params =
      if read_only,
        do: Map.merge(params, %{status: :enrolled, show_all_links: false}),
        else: params

    if is_nil(assigns[:student_id]) do
      get_grades_all_students(section, assigns[:view], assigns[:patch_url_type], params, socket)
    else
      get_scores_for_student(
        assigns[:scores].scores,
        assigns[:student_id],
        section,
        assigns[:view],
        assigns[:patch_url_type],
        params,
        socket
      )
    end
  end

  attr(:params, :map, required: true)
  attr(:total_count, :integer, required: true)
  attr(:grades_table_model, :map, required: true)
  attr(:student_id, :integer, default: nil)
  attr(:scores, :map, default: %{})
  attr(:patch_url_type, :atom, default: nil)
  attr(:view, :atom)
  attr(:section_slug, :string)

  def render(assigns) do
    ~H"""
    <div class="container mx-auto flex flex-col gap-2 mb-10">
      <div class="bg-white dark:bg-gray-800 shadow-sm">
        <div class="py-4">
          <div class="flex justify-between items-center mb-6 pl-[16px] pr-4 sm:pr-9">
            <div class="justify-center text-Text-text-high text-lg font-bold leading-normal">
              Assessment Scores
            </div>
            <a
              :if={!@read_only}
              role="button"
              download="gradebook.csv"
              class="flex items-center justify-center gap-x-2 text-Text-text-button hover:text-Text-text-button-hover font-bold leading-none hover:no-underline"
              href={download_path(@section_slug, @student_id, @params.status)}
            >
              <span class="border-b border-transparent hover:border-Text-text-button-hover transition-all duration-100 ease-out py-1">
                Download CSV
              </span>
              <Icons.download />
            </a>
          </div>
          <div class="flex flex-col gap-6 pl-[16px]">
            <%= if is_nil(assigns[:student_id]) do %>
              <form :if={!@read_only} phx-change="enrollment_status" phx-target={@myself}>
                <label for="gradebook-status">{gettext("Enrollment status")}</label>
                <select id="gradebook-status" name="status">
                  <option
                    :for={
                      {value, label} <- [
                        {:enrolled, gettext("Active")},
                        {:unenrolled, gettext("Unenrolled")},
                        {:all, gettext("All")}
                      ]
                    }
                    value={value}
                    selected={@params.status == value}
                  >
                    {label}
                  </option>
                </select>
              </form>
              <div :if={!@read_only} class="form-check">
                <input
                  type="checkbox"
                  id="toggle_show_all_links"
                  class="form-check-input -mt-1"
                  checked={@params.show_all_links}
                  phx-click="show_all_links"
                  phx-target={@myself}
                  phx-debounce="500"
                />
                <label for="toggle_show_all_links" class="form-check-label">
                  Show links for all entries
                </label>
              </div>
            <% end %>
            <div class="inline-flex items-center gap-4 px-3 py-2 border border-Border-border-default bg-white dark:bg-gray-800 w-fit">
              <form for="search" phx-target={@myself} phx-change="search_student" class="w-auto">
                <SearchInput.render
                  id="student_search_input"
                  aria_label="Search students"
                  name="student_name"
                  text={@params.text_search}
                />
              </form>
            </div>
          </div>
        </div>

        <%= if @total_count > 0 do %>
          <StripedPagedTable.render
            table_model={@grades_table_model}
            total_count={@total_count}
            offset={@params.offset}
            limit={@params.limit}
            render_top_info={false}
            additional_table_class="instructor_dashboard_table"
            show_bottom_paging={false}
            sort={JS.push("paged_table_sort", target: @myself)}
            page_change={JS.push("paged_table_page_change", target: @myself)}
            limit_change={JS.push("paged_table_limit_change", target: @myself)}
            show_limit_change={true}
            overflow_class="block scrollbar"
            sticky_header_offset={0}
          />
        <% else %>
          <h6 class="text-center py-4 bg-white dark:bg-gray-800">
            There are no assessment scores to show
          </h6>
        <% end %>
      </div>
    </div>
    """
  end

  defp download_path(section_slug, nil, :enrolled),
    do: ~p"/sections/#{section_slug}/grades/export"

  defp download_path(section_slug, nil, status),
    do: ~p"/sections/#{section_slug}/grades/export?#{[status: status]}"

  defp download_path(section_slug, student_id, _status) do
    Routes.delivery_path(
      OliWeb.Endpoint,
      :download_quiz_scores,
      section_slug,
      student_id: student_id
    )
  end

  defp get_scores_for_student(scores, student_id, section, view, patch_url_type, params, socket) do
    {total_count, rows} = apply_filters(scores, params)

    {:ok, table_model} =
      GradebookTableModel.new(
        rows,
        section.slug,
        student_id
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
     assign(
       socket,
       total_count: total_count,
       grades_table_model: put_in(table_model.data[:read_only], socket.assigns.read_only),
       params: params,
       section_slug: section.slug,
       patch_url_type: patch_url_type,
       student_id: student_id,
       view: view
     )}
  end

  defp get_grades_all_students(section, view, patch_url_type, params, socket) do
    enrollments =
      Sections.browse_enrollments(
        section,
        %Paging{offset: params.offset, limit: params.limit},
        %Sorting{direction: params.sort_order, field: params.sort_by},
        %EnrollmentBrowseOptions{
          text_search: params.text_search,
          status: params.status,
          require_learner: true,
          is_student: true,
          is_instructor: false
        }
      )

    graded_pages = Oli.Delivery.Sections.SectionResourceDepot.graded_pages(section.id)

    lti_page_ids = Resources.get_page_resource_ids_with_lti_activities(section.id)

    graded_pages_with_lti_activity =
      Enum.map(graded_pages, fn page ->
        Map.put(page, :has_lti_activity, page.resource_id in lti_page_ids)
      end)

    visible_gradebook_rows = Grading.gradebook_rows(section, enrollments, graded_pages)

    {:ok, table_model} =
      GradebookTableModel.new_from_gradebook_rows(
        visible_gradebook_rows,
        graded_pages_with_lti_activity,
        section,
        params.show_all_links
      )

    table_model =
      Map.merge(table_model, %{
        sort_order: params.sort_order,
        sort_by_spec:
          Enum.find(table_model.column_specs, fn col_spec -> col_spec.name == params.sort_by end)
      })

    {:ok,
     assign(
       socket,
       total_count: determine_total(enrollments),
       grades_table_model: put_in(table_model.data[:read_only], socket.assigns.read_only),
       params: params,
       section_slug: section.slug,
       patch_url_type: patch_url_type,
       view: view
     )}
  end

  def handle_event("enrollment_status", _, %{assigns: %{read_only: true}} = socket),
    do: {:noreply, socket}

  def handle_event("enrollment_status", %{"status" => status}, socket) do
    params = %{status: Grading.enrollment_status(status), offset: 0}
    {:noreply, push_patch(socket, to: route_for(socket, params, socket.assigns.patch_url_type))}
  end

  def handle_event("search_student", %{"student_name" => student_name}, socket) do
    {:noreply,
     push_patch(socket,
       to:
         route_for(
           socket,
           %{text_search: student_name, offset: 0},
           socket.assigns.patch_url_type
         )
     )}
  end

  def handle_event("paged_table_page_change", %{"limit" => limit, "offset" => offset}, socket) do
    {:noreply,
     push_patch(socket,
       to:
         route_for(
           socket,
           %{limit: limit, offset: offset},
           socket.assigns.patch_url_type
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
         route_for(
           socket,
           %{limit: new_limit, offset: new_offset},
           socket.assigns.patch_url_type
         )
     )}
  end

  def handle_event("paged_table_sort", %{"sort_by" => sort_by} = _params, socket) do
    patch_url_type = socket.assigns.patch_url_type
    sort_by = String.to_existing_atom(sort_by)
    {:noreply, push_patch(socket, to: route_for(socket, %{sort_by: sort_by}, patch_url_type))}
  end

  def handle_event("show_all_links", _, %{assigns: %{read_only: true}} = socket),
    do: {:noreply, socket}

  def handle_event("show_all_links", _params, socket) do
    {:noreply,
     push_patch(socket,
       to:
         route_for(
           socket,
           %{show_all_links: !socket.assigns.params.show_all_links},
           socket.assigns.patch_url_type
         )
     )}
  end

  defp decode_params(params, student_id) do
    default_params =
      if student_id,
        do: @default_params,
        else: %{@default_params | sort_by: :name}

    %{
      status: Grading.enrollment_status(params["status"]),
      offset: Params.get_int_param(params, "offset", @default_params.offset),
      limit: Params.get_int_param(params, "limit", @default_params.limit),
      sort_order:
        Params.get_atom_param(params, "sort_order", [:asc, :desc], @default_params.sort_order),
      sort_by: Params.get_atom_param(params, "sort_by", [:index, :name], default_params.sort_by),
      text_search: Params.get_param(params, "text_search", @default_params.text_search),
      show_all_links:
        Params.get_boolean_param(params, "show_all_links", @default_params.show_all_links)
    }
  end

  defp apply_filters(scores, params) do
    scores =
      scores
      |> maybe_filter_by_text(params.text_search)
      |> sort_by(params.sort_by, params.sort_order)

    {length(scores), scores |> Enum.drop(params.offset) |> Enum.take(params.limit)}
  end

  defp sort_by(scores, :name, sort_order) do
    Enum.sort_by(scores, & &1.title, sort_order)
  end

  defp sort_by(scores, _sort_by, sort_order) do
    Enum.sort_by(scores, &{&1.index, &1.title}, sort_order)
  end

  defp maybe_filter_by_text(scores, nil), do: scores
  defp maybe_filter_by_text(scores, ""), do: scores

  defp maybe_filter_by_text(scores, text_search) do
    scores
    |> Enum.filter(fn score ->
      String.contains?(String.downcase(score.label), String.downcase(text_search))
    end)
  end

  defp determine_total(enrollments) do
    case(enrollments) do
      [] -> 0
      [hd | _] -> hd.total_count
    end
  end

  defp update_params(%{sort_by: current_sort_by, sort_order: current_sort_order} = params, %{
         sort_by: new_sort_by
       })
       when current_sort_by == new_sort_by do
    toggled_sort_order = if current_sort_order == :asc, do: :desc, else: :asc
    update_params(params, %{sort_order: toggled_sort_order})
  end

  defp update_params(params, new_params) do
    Map.merge(params, new_params)
    |> purge_default_params()
  end

  defp purge_default_params(params) do
    Map.filter(params, fn
      {key, value} -> @default_params[key] != value
    end)
  end

  defp route_for(socket, new_params, :gradebook_view) do
    Routes.live_path(
      socket,
      OliWeb.Grades.GradebookView,
      socket.assigns.section_slug,
      update_params(socket.assigns.params, new_params)
    )
  end

  defp route_for(socket, new_params, :quiz_scores_instructor) do
    Routes.live_path(
      socket,
      OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
      socket.assigns.section_slug,
      socket.assigns.view,
      :quiz_scores,
      update_params(socket.assigns.params, new_params)
    )
  end

  defp route_for(socket, new_params, :quiz_scores_student) do
    section_slug = socket.assigns.section_slug
    student_id = socket.assigns.student_id
    params = update_params(socket.assigns.params, new_params)
    ~p"/sections/#{section_slug}/student_dashboard/#{student_id}/quizz_scores?#{params}"
  end
end
