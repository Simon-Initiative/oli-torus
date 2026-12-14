defmodule OliWeb.Components.Delivery.LearningObjectives do
  use OliWeb, :live_component

  alias Oli.Delivery.Sections.SectionResourceDepot
  alias OliWeb.Common.{Params, StripedPagedTable, SearchInput}
  alias OliWeb.Components.Delivery.CardHighlights
  alias OliWeb.Components.Delivery.InstructorDashboard.IntelligentDashboard.Tiles.DraftEmailModal
  alias OliWeb.Delivery.Content.MultiSelect
  alias OliWeb.Delivery.LearningObjectives.ObjectivesTableModel
  alias OliWeb.Router.Helpers, as: Routes
  alias OliWeb.Icons
  alias Phoenix.LiveView.JS
  import Phoenix.LiveView, only: [push_event: 3, push_patch: 2]

  @default_params %{
    offset: 0,
    limit: 20,
    container_id: nil,
    sort_order: :asc,
    sort_by: :objective,
    text_search: nil,
    filter_by: "root",
    selected_proficiency_ids: [],
    selected_confidence_ids: [],
    selected_card_value: nil,
    navigation_source: nil,
    objective_id: nil,
    subobjective_id: nil
  }

  @proficiency_options [
    %{id: 1, name: "Low", selected: false},
    %{id: 2, name: "Medium", selected: false},
    %{id: 3, name: "High", selected: false},
    %{id: 4, name: "Not Enough Data", selected: false}
  ]

  @confidence_options [
    %{id: 1, name: "Low", selected: false},
    %{id: 2, name: "Medium", selected: false},
    %{id: 3, name: "High", selected: false}
  ]

  def update(
        %{
          objectives_tab: objectives_tab,
          params: params,
          section_slug: section_slug,
          v25_migration: v25_migration
        } = assigns,
        socket
      ) do
    params = decode_params(params)
    patch_url_type = assigns[:patch_url_type]
    confidence_supported? = Map.get(assigns, :confidence_supported?, false)
    scoped_objectives = scoped_objectives(objectives_tab.objectives, params, patch_url_type)

    params =
      maybe_adjust_params_for_navigation(
        scoped_objectives,
        params,
        patch_url_type
      )

    socket = maybe_handle_tile_navigation(socket, scoped_objectives, params)

    {total_count, rows, search_expanded_parent_ids} =
      apply_filters(scoped_objectives, params, patch_url_type)

    indexed_rows =
      Enum.with_index(rows)
      |> Enum.map(fn {row, index} ->
        Map.put(row, :unique_id, "row_#{row.resource_id}_#{index}")
      end)

    {:ok, objectives_table_model} =
      ObjectivesTableModel.new(indexed_rows, patch_url_type, confidence_supported?)

    # A new search term resets the expansion state to whatever that term dictates. While the
    # term holds, rows the user collapsed by hand stay collapsed across sorting and paging.
    # socket.assigns[:params] still holds the previous params here: they are reassigned at the
    # end of this function.
    search_changed? = socket.assigns[:params][:text_search] != params.text_search
    new_search_with_results? = search_changed? and rows != []

    socket =
      maybe_scroll_to_first_search_match(socket, params, new_search_with_results?, patch_url_type)

    expanded_objectives =
      if search_changed?, do: MapSet.new(), else: starting_expanded_objectives(socket, params)

    manually_collapsed_rows =
      if search_changed?,
        do: MapSet.new(),
        else: socket.assigns[:manually_collapsed_rows] || MapSet.new()

    expanded_objectives =
      expanded_objectives
      |> MapSet.union(initial_expanded_rows(scoped_objectives, params))
      |> MapSet.union(search_expanded_rows(search_expanded_parent_ids, rows))
      |> MapSet.difference(manually_collapsed_rows)

    objectives_table_model =
      Map.merge(objectives_table_model, %{
        rows: indexed_rows,
        sort_order: params.sort_order,
        sort_by_spec:
          Enum.find(objectives_table_model.column_specs, fn col_spec ->
            col_spec.name == params.sort_by
          end),
        data:
          Map.merge(objectives_table_model.data, %{
            section_slug: section_slug,
            section_id: assigns[:section_id],
            confidence_supported?: confidence_supported?,
            sub_objective_confidences:
              Map.new(objectives_tab.objectives, fn objective ->
                {objective.resource_id, Map.get(objective, :confidence_subobj)}
              end),
            section_title: assigns[:section_title],
            current_user: assigns[:current_user],
            current_params: encode_params_for_url(params),
            text_search: params.text_search,
            component_target: socket.assigns.myself,
            expanded_rows: expanded_objectives
          })
      })

    selected_card_value = Map.get(assigns.params, "selected_card_value", nil)

    objectives_count = objectives_count(scoped_objectives)

    card_props = [
      %{
        title: "Low Proficiency Learning Objectives",
        count: Map.get(objectives_count, :low_proficiency_outcomes),
        is_selected: selected_card_value == "low_proficiency_outcomes",
        value: :low_proficiency_outcomes,
        subtitle: "Learning objective"
      },
      %{
        title: "Low Proficiency Sub-Objectives",
        count: Map.get(objectives_count, :low_proficiency_skills),
        is_selected: selected_card_value == "low_proficiency_skills",
        value: :low_proficiency_skills,
        subtitle: "Sub-objective"
      }
    ]

    selected_proficiency_ids = params.selected_proficiency_ids

    proficiency_options =
      update_options(selected_proficiency_ids, @proficiency_options)

    selected_proficiency_options =
      Enum.reduce(proficiency_options, %{}, fn option, acc ->
        if option.selected,
          do: Map.put(acc, option.id, option.name),
          else: acc
      end)

    selected_confidence_ids = params.selected_confidence_ids

    confidence_options =
      update_options(selected_confidence_ids, @confidence_options)

    selected_confidence_options =
      Enum.reduce(confidence_options, %{}, fn option, acc ->
        if option.selected,
          do: Map.put(acc, option.id, option.name),
          else: acc
      end)

    {:ok,
     socket
     |> assign(
       table_model: objectives_table_model,
       total_count: total_count,
       params: params,
       student_id: assigns[:student_id],
       patch_url_type: assigns.patch_url_type,
       section_slug: section_slug,
       navigator_items: build_navigator_items(objectives_tab.navigator_items),
       filter_disabled?: filter_by_module_disabled?(v25_migration),
       view: assigns[:view],
       proficiency_options: proficiency_options,
       selected_proficiency_options: selected_proficiency_options,
       selected_proficiency_ids: selected_proficiency_ids,
       confidence_supported?: confidence_supported?,
       confidence_options: confidence_options,
       selected_confidence_options: selected_confidence_options,
       selected_confidence_ids: selected_confidence_ids,
       card_props: card_props,
       expanded_objectives: expanded_objectives,
       manually_collapsed_rows: manually_collapsed_rows
     )
     |> assign(
       :email_modal_payload,
       Map.get(assigns, :email_modal_payload, socket.assigns[:email_modal_payload])
     )}
  end

  # Partial update from the root LiveView to open/close the Draft Email modal. The main update/2
  # clause above only matches the full assign set (it requires objectives_tab, params,
  # section_slug, v25_migration), so a send_update carrying only :email_modal_payload does not
  # match it and falls through to this clause. The modal is rendered by this component (a sibling
  # of the objectives table), not the in-row expanded-objective student table, so it escapes
  # the table's sticky-header stacking context and overlays the page correctly.
  def update(%{email_modal_payload: payload}, socket) do
    {:ok, assign(socket, :email_modal_payload, payload)}
  end

  attr(:params, :any)
  attr(:table_model, :any)
  attr(:total_count, :integer)
  attr(:navigator_items, :map)
  attr(:student_id, :integer)
  attr(:patch_url_type, :atom, required: true)
  attr(:filter_disabled?, :boolean)
  attr(:view, :atom)
  attr(:section_slug, :string)
  attr(:card_props, :list)

  def render(assigns) do
    ~H"""
    <div class="flex flex-col gap-2 mb-10">
      <div :if={!@filter_disabled?} class="flex justify-center mb-4">
        <.live_component
          id="objectives_containers_navigator"
          module={OliWeb.Components.Delivery.ListNavigator}
          navigation_type={:patch}
          items={@navigator_items}
          current_item_resource_id={@params.filter_by}
          path_builder_fn={
            if assigns[:patch_url_type] == :instructor_dashboard do
              fn item ->
                ~p"/sections/#{@section_slug}/instructor_dashboard/insights/learning_objectives?#{%{filter_by: item.resource_id}}"
              end
            else
              fn item ->
                ~p"/sections/#{@section_slug}/student_dashboard/#{@student_id}/learning_objectives?#{%{filter_by: item.resource_id}}"
              end
            end
          }
        />
      </div>
      <div class="bg-white shadow-sm dark:bg-gray-800">
        <div class="flex justify-between items-center px-4 pt-8 pb-4 instructor_dashboard_table">
          <div class="flex flex-col gap-3">
            <h4 class="justify-center text-Text-text-high text-lg font-bold leading-normal">
              Learning Objectives
            </h4>
            <p class="text-sm font-normal leading-4 text-Text-text-high dark:text-[#EEEBF5]">
              Look at student proficiency by learning objective to identify where to focus
              instruction and support students.
            </p>
          </div>

          <a
            href={
              Routes.delivery_path(
                OliWeb.Endpoint,
                :download_learning_objectives,
                @section_slug,
                download_params(@student_id)
              )
            }
            download={"#{@section_slug}_learning_objectives.csv"}
            class="flex items-center justify-center gap-x-2 text-Text-text-button font-bold"
          >
            Download CSV <Icons.download />
          </a>
        </div>
        <div class="flex flex-row mx-4 gap-x-4">
          <%= for card <- @card_props do %>
            <CardHighlights.render
              title={card.title}
              count={card.count}
              is_selected={card.is_selected}
              value={card.value}
              on_click={JS.push("select_card", target: @myself)}
              container_filter_by={card.subtitle}
            />
          <% end %>
        </div>

        <div class="flex w-fit gap-2 mx-4 mt-4 mb-4 shadow-[0px_2px_6.099999904632568px_0px_rgba(0,0,0,0.10)] border border-Border-border-default bg-Background-bg-secondary">
          <div class="flex p-2 gap-2">
            <.form for={%{}} phx-target={@myself} phx-change="search_objective" class="w-56">
              <SearchInput.render
                id="objective_search_input"
                aria_label="Search learning objectives"
                name="objective_name"
                text={@params.text_search}
              />
            </.form>

            <MultiSelect.render
              id="proficiency_select"
              options={@proficiency_options}
              selected_values={@selected_proficiency_options}
              selected_ids={@selected_proficiency_ids}
              target={@myself}
              placeholder="Proficiency"
            />

            <MultiSelect.render
              :if={@confidence_supported?}
              id="confidence_select"
              options={@confidence_options}
              selected_values={@selected_confidence_options}
              selected_ids={@selected_confidence_ids}
              target={@myself}
              placeholder="Confidence"
              label="Confidence"
              toggle_event="toggle_confidence_selected"
              submit_event="apply_confidence_filter"
            />

            <button
              class="ml-2 mr-4 text-center text-Text-text-high text-sm font-normal leading-none flex items-center gap-x-1 hover:text-Text-text-button"
              phx-click="clear_all_filters"
              phx-target={@myself}
            >
              <Icons.trash /> Clear All Filters
            </button>
          </div>
        </div>

        <%= if @total_count > 0 do %>
          <div id="objectives-table">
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
              table_id="learning-objectives-table"
              page_change={JS.push("paged_table_page_change", target: @myself)}
              limit_change={JS.push("paged_table_limit_change", target: @myself)}
              selection_change={JS.push("paged_table_selection_change", target: @myself)}
              show_limit_change={true}
              show_bottom_paging={false}
              allow_selection={true}
              additional_row_class="!h-20"
              details_render_fn={&ObjectivesTableModel.render_objective_details/2}
              sticky_header_offset={if @patch_url_type == :instructor_dashboard, do: 56, else: 0}
            />
          </div>
        <% else %>
          <h6 class="text-center py-4 bg-white dark:bg-gray-800">There are no objectives to show</h6>
        <% end %>
      </div>

      <.live_component
        :if={@email_modal_payload}
        id={"draft_email_modal_objectives_#{@section_slug}"}
        module={DraftEmailModal}
        modal_dom_id={"draft_email_modal_objectives_#{@section_slug}"}
        show_modal={true}
        email_handler_id={"objectives_table_#{@section_slug}"}
        {@email_modal_payload}
      />
    </div>
    """
  end

  defp download_params(nil), do: []
  defp download_params(student_id), do: [student_id: student_id]

  def handle_event("select_card", %{"selected" => value}, socket) do
    value =
      if String.to_existing_atom(value) == Map.get(socket.assigns.params, :selected_card_value),
        do: nil,
        else: String.to_existing_atom(value)

    {:noreply,
     push_patch(socket,
       to:
         route_for(
           socket,
           %{selected_card_value: value},
           socket.assigns.patch_url_type
         )
     )}
  end

  def handle_event("toggle_selected", %{"_target" => [id]}, socket) do
    selected_id = String.to_integer(id)

    do_toggle_selection(
      socket,
      selected_id,
      :proficiency_options,
      :selected_proficiency_options,
      :selected_proficiency_ids
    )
  end

  def handle_event("toggle_confidence_selected", %{"_target" => [id]}, socket) do
    selected_id = String.to_integer(id)

    do_toggle_selection(
      socket,
      selected_id,
      :confidence_options,
      :selected_confidence_options,
      :selected_confidence_ids
    )
  end

  def handle_event("apply_confidence_filter", _params, socket),
    do: apply_selection_filter(socket, :selected_confidence_ids)

  def handle_event("apply_proficiency_filter", _params, socket),
    do: apply_selection_filter(socket, :selected_proficiency_ids)

  def handle_event("clear_all_filters", _params, socket) do
    section_slug = socket.assigns.section_slug

    path =
      case Map.get(socket.assigns, :student_id) do
        nil ->
          ~p"/sections/#{section_slug}/instructor_dashboard/insights/learning_objectives"

        student_id ->
          ~p"/sections/#{section_slug}/student_dashboard/#{student_id}/learning_objectives"
      end

    {:noreply,
     socket
     |> assign(expanded_objectives: MapSet.new(), manually_collapsed_rows: MapSet.new())
     |> push_patch(to: path)}
  end

  def handle_event("filter_by", %{"filter" => filter}, socket) do
    {:noreply,
     push_patch(socket,
       to:
         route_for(
           socket,
           %{filter_by: filter, offset: 0},
           socket.assigns.patch_url_type
         )
     )}
  end

  def handle_event(
        "search_objective",
        %{"objective_name" => objective_name},
        socket
      ) do
    {:noreply,
     push_patch(socket,
       to:
         route_for(
           socket,
           %{text_search: trim_text_search(objective_name), offset: 0},
           socket.assigns.patch_url_type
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
         route_for(
           socket,
           %{sort_by: String.to_existing_atom(sort_by)},
           socket.assigns.patch_url_type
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

  def handle_event("paged_table_selection_change", %{"id" => _selected_objective_id}, socket) do
    {:noreply, socket}
  end

  def handle_event("toggle_objective_details", %{"objective_id" => objective_id}, socket) do
    collapsing? = MapSet.member?(socket.assigns.expanded_objectives, objective_id)

    expanded_objectives =
      if collapsing?,
        do: MapSet.delete(socket.assigns.expanded_objectives, objective_id),
        else: MapSet.put(socket.assigns.expanded_objectives, objective_id)

    # Tracked so a later sort or page change does not reopen what the user just closed.
    manually_collapsed_rows =
      if collapsing?,
        do: MapSet.put(socket.assigns.manually_collapsed_rows, objective_id),
        else: MapSet.delete(socket.assigns.manually_collapsed_rows, objective_id)

    updated_table_model =
      Map.update!(socket.assigns.table_model, :data, fn data ->
        Map.put(data, :expanded_rows, expanded_objectives)
      end)

    {:noreply,
     socket
     |> assign(expanded_objectives: expanded_objectives)
     |> assign(manually_collapsed_rows: manually_collapsed_rows)
     |> assign(table_model: updated_table_model)}
  end

  defp do_toggle_selection(
         socket,
         selected_id,
         options_key,
         selected_options_key,
         selected_ids_key
       ) do
    options = Map.fetch!(socket.assigns, options_key)

    updated_options =
      Enum.map(options, fn option ->
        if option.id == selected_id, do: %{option | selected: !option.selected}, else: option
      end)

    {selected_options, selected_ids} =
      Enum.reduce(updated_options, {%{}, []}, fn option, {values, acc_ids} ->
        if option.selected,
          do: {Map.put(values, option.id, option.name), [option.id | acc_ids]},
          else: {values, acc_ids}
      end)

    {:noreply,
     assign(socket, %{
       selected_options_key => selected_options,
       options_key => updated_options,
       selected_ids_key => selected_ids
     })}
  end

  defp apply_selection_filter(socket, ids_key) do
    selected_ids = Map.fetch!(socket.assigns, ids_key)

    {:noreply,
     push_patch(socket,
       to:
         route_for(
           socket,
           %{ids_key => Jason.encode!(selected_ids)},
           socket.assigns.patch_url_type
         )
     )}
  end

  defp update_options(selected_ids, options) do
    Enum.map(options, fn option ->
      if option.id in selected_ids,
        do: %{option | selected: true},
        else: option
    end)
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
            :objective,
            :objective_instructor_dashboard,
            :subobjective,
            :student_proficiency_obj,
            :student_proficiency_subobj,
            :confidence,
            :related_activities_count
          ],
          @default_params.sort_by
        ),
      text_search:
        params
        |> Params.get_param("text_search", @default_params.text_search)
        |> trim_text_search(),
      filter_by: Params.get_int_param(params, "filter_by", @default_params.filter_by),
      selected_proficiency_ids:
        Params.get_list_param(
          params,
          "selected_proficiency_ids",
          @default_params.selected_proficiency_ids
        ),
      selected_confidence_ids:
        Params.get_list_param(
          params,
          "selected_confidence_ids",
          @default_params.selected_confidence_ids
        ),
      selected_card_value:
        Params.get_atom_param(
          params,
          "selected_card_value",
          [:low_proficiency_outcomes, :low_proficiency_skills],
          @default_params.selected_card_value
        ),
      navigation_source:
        Params.get_param(params, "navigation_source", @default_params.navigation_source),
      objective_id: Params.get_int_param(params, "objective_id", @default_params.objective_id),
      subobjective_id:
        Params.get_int_param(params, "subobjective_id", @default_params.subobjective_id)
    }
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

  defp trim_text_search(text_search) when is_binary(text_search) do
    case String.trim(text_search) do
      "" -> nil
      text_search -> text_search
    end
  end

  defp trim_text_search(_text_search), do: nil

  defp encode_params_for_url(params) do
    params
    |> encode_list_param_for_url(:selected_proficiency_ids)
    |> encode_list_param_for_url(:selected_confidence_ids)
  end

  defp encode_list_param_for_url(params, key) do
    case Map.fetch(params, key) do
      {:ok, ids} when is_list(ids) ->
        Map.put(params, key, Jason.encode!(ids))

      _ ->
        params
    end
  end

  defp apply_filters(scoped_objectives, params, patch_url_type) do
    {filtered_objectives, search_expanded_parent_ids} =
      case patch_url_type do
        :instructor_dashboard -> instructor_dashboard_filter(scoped_objectives, params)
        _ -> {filtered_objectives(scoped_objectives, params), MapSet.new()}
      end

    sorted_objectives = sort_by(filtered_objectives, params.sort_by, params.sort_order)

    {length(sorted_objectives),
     sorted_objectives |> Enum.drop(params.offset) |> Enum.take(params.limit),
     search_expanded_parent_ids}
  end

  defp maybe_adjust_params_for_navigation(
         scoped_objectives,
         %{navigation_source: "challenging_objectives_tile"} = params,
         :instructor_dashboard
       ) do
    case resolve_deep_link_parent_id(scoped_objectives, params) do
      nil ->
        params

      parent_id ->
        sorted_objectives =
          scoped_objectives
          |> instructor_dashboard_filter(params)
          |> elem(0)
          |> sort_by(params.sort_by, params.sort_order)

        adjust_offset_to_index(
          params,
          Enum.find_index(sorted_objectives, &(&1.resource_id == parent_id))
        )
    end
  end

  defp maybe_adjust_params_for_navigation(
         scoped_objectives,
         %{navigation_source: "challenging_objectives_tile"} = params,
         _patch_url_type
       ) do
    sorted_objectives =
      scoped_objectives
      |> filtered_objectives(params)
      |> sort_by(params.sort_by, params.sort_order)

    adjust_offset_to_index(params, navigation_target_index(sorted_objectives, params))
  end

  defp maybe_adjust_params_for_navigation(_objectives, params, _patch_url_type), do: params

  defp adjust_offset_to_index(params, index) do
    case index do
      nil ->
        params

      index ->
        if index in params.offset..(params.offset + max(params.limit - 1, 0)) do
          params
        else
          %{params | offset: div(index, params.limit) * params.limit}
        end
    end
  end

  defp navigation_target_index(objectives, %{subobjective_id: subobjective_id})
       when is_integer(subobjective_id) do
    Enum.find_index(objectives, &(&1.resource_id == subobjective_id and subobjective?(&1)))
  end

  defp navigation_target_index(objectives, %{objective_id: objective_id})
       when is_integer(objective_id) do
    Enum.find_index(objectives, &(&1.resource_id == objective_id and top_level_objective?(&1)))
  end

  defp navigation_target_index(_objectives, _params), do: nil

  @doc false
  def filtered_objectives(objectives, params) do
    objectives
    |> maybe_filter_by_text(params.text_search)
    |> maybe_filter_by_proficiency(params.selected_proficiency_ids)
    |> maybe_filter_by_confidence(Map.get(params, :selected_confidence_ids, []))
    |> maybe_filter_by_card(params.selected_card_value)
  end

  defp instructor_dashboard_filter(objectives, %{text_search: text_search} = params)
       when is_binary(text_search) and text_search != "" do
    search_term = String.downcase(text_search)

    search_matches =
      objectives
      |> searchable_objectives()
      |> maybe_filter_by_text(text_search)

    search_expanded_parent_ids =
      for match <- search_matches,
          text_matches?(match.subobjective, search_term),
          into: MapSet.new(),
          do: match.objective_resource_id

    {instructor_dashboard_parent_objectives(search_matches, objectives, params),
     search_expanded_parent_ids}
  end

  defp instructor_dashboard_filter(objectives, params),
    do: {instructor_dashboard_parent_objectives(objectives, objectives, params), MapSet.new()}

  @doc false
  def initial_expanded_rows(scoped_objectives, params) do
    case resolve_deep_link_parent_id(scoped_objectives, params) do
      nil -> MapSet.new()
      parent_id -> MapSet.new(["row_#{parent_id}"])
    end
  end

  defp scoped_objectives(objectives, %{filter_by: filter_by}, :instructor_dashboard) do
    objectives = maybe_filter_by_option(objectives, filter_by)
    {parent_rows, child_rows} = Enum.split_with(objectives, &top_level_objective?/1)

    # All includes inferred parents so their proficiency rollups remain available. Nest a
    # sub-objective when one of its parents has objective tags in the selected scope.
    tagged_parent_ids =
      parent_rows
      |> Enum.reject(&(&1.container_ids == []))
      |> MapSet.new(& &1.resource_id)

    {nested_rows, other_children} =
      Enum.split_with(child_rows, &MapSet.member?(tagged_parent_ids, &1.objective_resource_id))

    nested_child_ids = MapSet.new(nested_rows, & &1.resource_id)

    # A shared sub-objective is shown once on its own when none of its parents is in scope.
    standalone_rows =
      other_children
      |> Enum.reject(&MapSet.member?(nested_child_ids, &1.resource_id))
      |> Enum.uniq_by(& &1.resource_id)
      |> Enum.map(&standalone_subobjective_row/1)

    parent_rows ++ nested_rows ++ standalone_rows
  end

  defp scoped_objectives(objectives, params, _patch_url_type),
    do: maybe_filter_by_option(objectives, params.filter_by)

  defp standalone_subobjective_row(row) do
    Map.merge(row, %{
      standalone_subobjective?: true,
      objective: row.subobjective,
      objective_resource_id: row.resource_id,
      student_proficiency_obj: row.student_proficiency_subobj,
      student_proficiency_obj_dist: row.student_proficiency_subobj_dist,
      confidence_obj: row.confidence_subobj,
      subobjective: nil,
      subobjective_resource_id: nil,
      student_proficiency_subobj: nil,
      student_proficiency_subobj_dist: nil,
      confidence_subobj: nil
    })
  end

  @proficiency_rank ["High", "Medium", "Low", "Not enough data"]
                    |> Enum.with_index()
                    |> Enum.into(%{})

  @proficiency_rank_desc [nil, "High", "Medium", "Low", "Not enough data"]
                         |> Enum.with_index()
                         |> Enum.into(%{})

  defp sort_by(objectives, :student_proficiency_obj, sort_order) do
    Enum.sort_by(
      objectives,
      fn objective ->
        proficiency_rank =
          case Map.get(objective, :subobjective) do
            nil -> @proficiency_rank[objective.student_proficiency_obj]
            _ -> @proficiency_rank[objective.student_proficiency_subobj]
          end

        {proficiency_rank, normalized_title(objective)}
      end,
      sort_order
    )
  end

  defp sort_by(objectives, :objective, sort_order) do
    Enum.sort_by(objectives, &{&1.title}, sort_order)
  end

  defp sort_by(objectives, :objective_instructor_dashboard, sort_order) do
    Enum.sort_by(objectives, &{&1.title}, sort_order)
  end

  defp sort_by(objectives, :student_proficiency_subobj, sort_order) do
    case sort_order do
      :desc ->
        Enum.sort_by(
          objectives,
          fn objective ->
            {@proficiency_rank_desc[objective.student_proficiency_subobj],
             normalized_title(objective)}
          end,
          sort_order
        )

      :asc ->
        Enum.sort_by(
          objectives,
          fn objective ->
            {@proficiency_rank[objective.student_proficiency_subobj], normalized_title(objective)}
          end,
          sort_order
        )
    end
  end

  @confidence_rank ["High", "Medium", "Low", nil]
                   |> Enum.with_index()
                   |> Enum.into(%{})

  defp sort_by(objectives, :confidence, sort_order) do
    Enum.sort_by(
      objectives,
      fn objective ->
        confidence =
          if top_level_objective?(objective),
            do: Map.get(objective, :confidence_obj),
            else: Map.get(objective, :confidence_subobj)

        {@confidence_rank[confidence], normalized_title(objective)}
      end,
      sort_order
    )
  end

  defp sort_by(objectives, :related_activities_count, sort_order) do
    Enum.sort_by(
      objectives,
      fn objective ->
        {Map.get(objective, :related_activities_count, 0), normalized_title(objective)}
      end,
      sort_order
    )
  end

  defp sort_by(objectives, sort_by, sort_order) do
    Enum.sort_by(objectives, fn obj -> obj[sort_by] end, sort_order)
  end

  defp normalized_title(objective) do
    objective
    |> Map.get(:title, "")
    |> String.downcase()
  end

  defp maybe_filter_by_option(objectives, "root"), do: objectives

  defp maybe_filter_by_option(objectives, container_id) do
    Enum.filter(objectives, &(container_id in &1.container_ids))
  end

  defp maybe_filter_by_text(objectives, nil), do: objectives
  defp maybe_filter_by_text(objectives, ""), do: objectives

  defp maybe_filter_by_text(objectives, text_search) do
    search_term = String.downcase(text_search)

    Enum.filter(
      objectives,
      &(text_matches?(&1.objective, search_term) or text_matches?(&1.subobjective, search_term))
    )
  end

  defp text_matches?(nil, _search_term), do: false

  defp text_matches?(text, search_term),
    do: String.contains?(String.downcase(text), search_term)

  defp maybe_filter_by_proficiency(objectives, []), do: objectives

  defp maybe_filter_by_proficiency(objectives, selected_proficiency_ids) do
    do_filter_by_proficiency(objectives, selected_proficiency_ids)
  end

  defp do_filter_by_proficiency(objectives, selected_proficiency_ids) do
    mapper_ids = level_mapper_ids(selected_proficiency_ids, "Not enough data")

    if mapper_ids == [] do
      objectives
    else
      Enum.filter(objectives, fn objective ->
        proficiency =
          if top_level_objective?(objective),
            do: objective.student_proficiency_obj,
            else: objective.student_proficiency_subobj

        proficiency in mapper_ids
      end)
    end
  end

  defp maybe_filter_by_proficiency_own_value(objectives, []), do: objectives

  defp maybe_filter_by_proficiency_own_value(objectives, selected_proficiency_ids) do
    filter_by_own_value(
      objectives,
      selected_proficiency_ids,
      :student_proficiency_obj,
      "Not enough data"
    )
  end

  defp maybe_filter_by_confidence(objectives, []), do: objectives

  defp maybe_filter_by_confidence(objectives, selected_confidence_ids) do
    # Confidence has no "Not Enough Data" filter option (@confidence_options only has
    # Low/Medium/High) and its missing-data state is the atom nil, not a label string,
    # so option id 4 must not resolve to anything here.
    filter_by_own_value(objectives, selected_confidence_ids, :confidence_obj)
  end

  # The instructor-dashboard table only ever displays each family's top-level row, so
  # (unlike do_filter_by_proficiency, used by the flat parent+sub-objective table where
  # each row shows its own sub-objective value) this must match only the value actually
  # shown on that row — the same, parent-level aggregate every row in a family carries.
  # Checking a sub-objective's own value here would let a differently-valued child
  # incorrectly promote its parent into view.
  defp filter_by_own_value(objectives, selected_ids, field, id_4_label \\ nil) do
    mapper_ids = level_mapper_ids(selected_ids, id_4_label)

    if mapper_ids == [] do
      objectives
    else
      Enum.filter(objectives, fn objective -> Map.get(objective, field) in mapper_ids end)
    end
  end

  defp level_mapper_ids(selected_ids, id_4_label) do
    Enum.reduce(selected_ids, [], fn id, acc ->
      case id do
        1 -> ["Low" | acc]
        2 -> ["Medium" | acc]
        3 -> ["High" | acc]
        4 -> if id_4_label, do: [id_4_label | acc], else: acc
        _ -> acc
      end
    end)
  end

  defp maybe_filter_by_card(objectives, :low_proficiency_outcomes),
    do: Enum.filter(objectives, &low_proficiency_outcome?/1)

  defp maybe_filter_by_card(objectives, :low_proficiency_skills),
    do: Enum.filter(objectives, &low_proficiency_skill?/1)

  defp maybe_filter_by_card(objectives, _), do: objectives

  defp parent_resource_id(%{subobjective: nil, resource_id: resource_id}), do: resource_id
  defp parent_resource_id(objective), do: objective[:objective_resource_id]

  defp searchable_objectives(objectives),
    do: searchable_child_objectives(missing_child_parent_pairs(objectives)) ++ objectives

  defp missing_child_parent_pairs(objectives) do
    existing_ids = MapSet.new(objectives, & &1.resource_id)

    for objective <- objectives,
        top_level_objective?(objective),
        child_id <- Map.get(objective, :children, []),
        not MapSet.member?(existing_ids, child_id),
        do: {child_id, objective}
  end

  defp searchable_child_objectives(child_parent_pairs) do
    case Enum.find_value(child_parent_pairs, fn {_child_id, parent} -> parent[:section_id] end) do
      nil ->
        []

      section_id ->
        children_by_id =
          section_id
          |> SectionResourceDepot.get_resources_by_ids(
            for({child_id, _parent} <- child_parent_pairs, uniq: true, do: child_id)
          )
          |> Map.new(&{&1.resource_id, &1})

        for {child_id, parent} <- child_parent_pairs,
            section_resource <- List.wrap(children_by_id[child_id]) do
          %{
            resource_id: section_resource.resource_id,
            objective: parent.objective,
            objective_resource_id: parent.resource_id,
            subobjective: section_resource.title,
            student_proficiency_obj: parent.student_proficiency_obj,
            student_proficiency_subobj: nil
          }
        end
    end
  end

  defp instructor_dashboard_parent_objectives(candidates, objectives, params) do
    matching_parent_ids =
      candidates
      |> maybe_filter_by_proficiency_own_value(params.selected_proficiency_ids)
      |> maybe_filter_by_confidence(Map.get(params, :selected_confidence_ids, []))
      |> maybe_filter_by_card(params.selected_card_value)
      |> MapSet.new(&parent_resource_id/1)

    Enum.filter(objectives, fn objective ->
      top_level_objective?(objective) and
        MapSet.member?(matching_parent_ids, objective.resource_id)
    end)
  end

  defp search_expanded_rows(search_expanded_parent_ids, rows) do
    for row <- rows,
        MapSet.member?(search_expanded_parent_ids, row.resource_id),
        into: MapSet.new(),
        do: "row_#{row.resource_id}"
  end

  defp route_for(socket, new_params, :instructor_dashboard) do
    base_params =
      Map.drop(socket.assigns.params, [
        "objective_id",
        "subobjective_id",
        "navigation_source",
        "target_row"
      ])

    Routes.live_path(
      socket,
      OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
      socket.assigns.section_slug,
      socket.assigns.view,
      :learning_objectives,
      update_params(base_params, new_params) |> encode_params_for_url()
    )
  end

  defp route_for(socket, new_params, :student_dashboard) do
    base_params =
      Map.drop(socket.assigns.params, [
        "objective_id",
        "subobjective_id",
        "navigation_source",
        "target_row"
      ])

    Routes.live_path(
      socket,
      OliWeb.Delivery.StudentDashboard.StudentDashboardLive,
      socket.assigns.section_slug,
      socket.assigns.student_id,
      :learning_objectives,
      update_params(base_params, new_params) |> encode_params_for_url()
    )
  end

  @doc false
  def objectives_count(objectives) do
    in_scope_parent_ids = in_scope_parent_ids(objectives)

    %{
      low_proficiency_outcomes:
        Enum.count(objectives, &(top_level_objective?(&1) and low_proficiency_outcome?(&1))),
      low_proficiency_skills:
        objectives
        |> Enum.filter(fn obj ->
          low_proficiency_skill?(obj) and
            (standalone_subobjective?(obj) or
               subobjective_with_in_scope_parent?(obj, in_scope_parent_ids))
        end)
        |> MapSet.new(& &1.resource_id)
        |> MapSet.size()
    }
  end

  defp low_proficiency_outcome?(objective),
    do: objective.student_proficiency_obj == "Low" and not standalone_subobjective?(objective)

  defp low_proficiency_skill?(%{standalone_subobjective?: true} = objective),
    do: objective.student_proficiency_obj == "Low"

  defp low_proficiency_skill?(objective), do: objective.student_proficiency_subobj == "Low"

  defp standalone_subobjective?(objective),
    do: Map.get(objective, :standalone_subobjective?, false)

  defp subobjective?(objective), do: not is_nil(objective.subobjective)
  defp top_level_objective?(objective), do: is_nil(objective.subobjective)

  defp in_scope_parent_ids(objectives) do
    objectives
    |> Enum.filter(&top_level_objective?/1)
    |> Enum.map(& &1.resource_id)
    |> MapSet.new()
  end

  defp subobjective_with_in_scope_parent?(objective, in_scope_parent_ids) do
    case Map.get(objective, :objective_resource_id) do
      nil -> false
      parent_id -> subobjective?(objective) and MapSet.member?(in_scope_parent_ids, parent_id)
    end
  end

  # Returns true if the filter by module feature is disabled for the section.
  # This happens when the contained objectives for the section were not yet created.
  defp filter_by_module_disabled?(v25_migration)
  defp filter_by_module_disabled?(:done), do: false
  defp filter_by_module_disabled?(_), do: true

  defp build_navigator_items(navigator_items) do
    [
      %{
        resource_id: "root",
        title: "All",
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("container"),
        numbering_level: 0,
        numbering_index: -1
      }
    ] ++ navigator_items
  end

  @doc false
  def starting_expanded_objectives(_socket, %{navigation_source: "challenging_objectives_tile"}) do
    MapSet.new()
  end

  def starting_expanded_objectives(socket, _params) do
    socket.assigns[:expanded_objectives] || MapSet.new()
  end

  defp maybe_handle_tile_navigation(
         socket,
         scoped_objectives,
         %{navigation_source: "challenging_objectives_tile"} = params
       ) do
    signature = navigation_signature(params)

    if socket.assigns[:challenging_objectives_navigation_signature] == signature do
      socket
    else
      :telemetry.execute(
        [:oli, :instructor_dashboard, :challenging_objectives, :navigation],
        %{count: 1},
        %{
          source: params.navigation_source,
          target: navigation_target(params),
          filter_by: params.filter_by
        }
      )

      socket
      |> assign(:challenging_objectives_navigation_signature, signature)
      |> maybe_push_scroll_to_navigation_target(scoped_objectives, params)
    end
  end

  defp maybe_handle_tile_navigation(socket, _scoped_objectives, _params), do: socket

  defp navigation_signature(params) do
    Enum.join(
      [
        params.navigation_source,
        params.selected_card_value,
        params.filter_by,
        params.objective_id,
        params.subobjective_id
      ]
      |> Enum.map(&to_string/1),
      ":"
    )
  end

  defp navigation_target(%{subobjective_id: subobjective_id}) when is_integer(subobjective_id),
    do: "subobjective"

  defp navigation_target(%{objective_id: objective_id}) when is_integer(objective_id),
    do: "objective"

  defp navigation_target(_params), do: "view_all"

  defp resolve_deep_link_parent_id(scoped_objectives, %{
         objective_id: objective_id,
         subobjective_id: nil
       }) do
    case Enum.find(
           scoped_objectives,
           &(&1.resource_id == objective_id and top_level_objective?(&1))
         ) do
      nil -> nil
      objective -> objective.resource_id
    end
  end

  defp resolve_deep_link_parent_id(scoped_objectives, %{subobjective_id: subobjective_id}) do
    case Enum.find(scoped_objectives, fn objective ->
           objective.resource_id == subobjective_id and
             (subobjective?(objective) or standalone_subobjective?(objective))
         end) do
      nil ->
        nil

      subobjective ->
        subobjective.objective_resource_id
    end
  end

  # Only the instructor dashboard highlights matches, so it is the only view with something to
  # scroll to. The first highlight in document order is the first match, whether it is an
  # objective row or a subobjective inside an expanded panel; the selector is scoped to the
  # table so highlights rendered elsewhere on the page cannot win.
  defp maybe_scroll_to_first_search_match(
         socket,
         %{text_search: text_search},
         true,
         :instructor_dashboard
       )
       when is_binary(text_search) do
    push_event(socket, "learning-objectives-scroll", %{
      selector: "#objectives-table .search-highlight"
    })
  end

  defp maybe_scroll_to_first_search_match(socket, _params, _new_search_with_results?, _type),
    do: socket

  defp maybe_push_scroll_to_navigation_target(socket, scoped_objectives, params) do
    case resolve_deep_link_parent_id(scoped_objectives, params) do
      nil ->
        socket

      parent_id ->
        push_event(
          socket,
          "learning-objectives-scroll",
          deep_link_scroll_target(params, parent_id)
        )
    end
  end

  # A subobjective deep link scrolls to the subobjective inside the expanded panel. That panel
  # loads asynchronously, so the parent row travels along as a fallback for the client to use if
  # the subobjective never renders.
  defp deep_link_scroll_target(%{subobjective_id: id}, id), do: %{id: "row_#{id}"}

  defp deep_link_scroll_target(%{subobjective_id: subobjective_id}, parent_id)
       when is_integer(subobjective_id),
       do: %{id: "subobj-#{subobjective_id}", fallback_id: "row_#{parent_id}"}

  defp deep_link_scroll_target(_params, parent_id), do: %{id: "row_#{parent_id}"}
end
