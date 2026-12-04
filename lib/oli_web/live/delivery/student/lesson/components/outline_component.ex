defmodule OliWeb.Delivery.Student.Lesson.Components.OutlineComponent do
  use OliWeb, :live_component

  alias Oli.Resources.ResourceType
  alias OliWeb.Icons
  alias OliWeb.Delivery.Student.Utils
  alias Oli.Delivery.{Hierarchy, Metrics}
  alias OliWeb.Components.Common
  alias Phoenix.LiveView.JS

  def mount(socket) do
    {:ok,
     socket
     |> assign(expanded_items: [])}
  end

  def update(assigns, socket) do
    item_with_progress =
      if Map.get(assigns, :show_progress, true) do
        case Hierarchy.find_top_level_ancestor(assigns.hierarchy, assigns.page_resource_id) do
          nil ->
            # It is a top level page
            page_progress =
              Metrics.progress_for_page(
                assigns.section_id,
                assigns.user_id,
                assigns.page_resource_id
              )
              |> parse_progress()

            %{progress: page_progress, resource_id: assigns.page_resource_id}

          container ->
            container_progress =
              Metrics.progress_for(assigns.section_id, assigns.user_id, container["resource_id"])
              |> parse_progress()

            %{progress: container_progress, resource_id: container["resource_id"]}
        end
      else
        %{progress: nil, resource_id: nil}
      end

    {:ok,
     socket
     |> assign(:hierarchy, assigns.hierarchy)
     |> assign(:section_slug, assigns.section_slug)
     |> assign(:selected_view, assigns.selected_view)
     |> assign(:route_builder, Map.get(assigns, :route_builder))
     |> assign(:return_to, Map.get(assigns, :return_to))
     |> assign(:show_progress, Map.get(assigns, :show_progress, true))
     |> assign(
       :display_curriculum_item_numbering,
       Map.get(assigns, :display_curriculum_item_numbering, true)
     )
     |> assign(:item_with_progress, item_with_progress)}
  end

  def handle_event("expand_item", %{"item_id" => item_id}, socket) do
    expanded_items =
      if item_id in socket.assigns.expanded_items do
        List.delete(socket.assigns.expanded_items, item_id)
      else
        [item_id | socket.assigns.expanded_items]
      end

    {:noreply, assign(socket, expanded_items: expanded_items)}
  end

  attr :hierarchy, :map, required: true
  attr :section_slug, :string, required: true
  attr :selected_view, :atom, required: true
  attr :item_with_progress, :map, required: true
  attr :expanded_items, :list, default: []
  attr :display_curriculum_item_numbering, :boolean, required: true
  attr :route_builder, :any, default: nil
  attr :show_progress, :boolean, default: true
  attr :return_to, :string, default: nil, doc: "Student Preview Return destination kept by links."

  def render(assigns) do
    ~H"""
    <div
      id="outline_panel_container"
      role="complementary"
      aria-labelledby="outline_panel_title"
      phx-mounted={JS.focus(to: "#outline_panel_close_button")}
      phx-remove={JS.pop_focus()}
      phx-window-keydown="toggle_outline_sidebar"
      phx-key="escape"
    >
      <div
        id="outline_panel"
        class="flex flex-col max-h-[calc(100vh-176px)] sm:w-[360px] sm:max-h-[75vh] lg:max-h-[80vh] px-2 py-4 bg-Surface-surface-background text-[#353740] dark:text-[#eeebf5] mx-3 sm:mx-2 rounded-t-2xl sm:rounded-2xl gap-6"
      >
        <button
          id="outline_panel_close_button"
          phx-click="toggle_outline_sidebar"
          aria-label="Close outline panel"
          class="hidden sm:inline-flex self-stretch px-2 justify-end items-center gap-2.5 hover:cursor-pointer"
        >
          <i class="fa-solid fa-xmark hover:scale-110"></i>
        </button>
        <div class="self-stretch h-12 px-2 flex-col justify-start items-start gap-4 flex">
          <div class="self-stretch py-2 justify-start items-center inline-flex">
            <h2 id="outline_panel_title" tabindex="-1" class="text-base font-bold leading-none">
              Course Content
            </h2>
          </div>
          <div class="self-stretch h-0 flex-col justify-center items-center flex border-b border-Border-border-subtle">
          </div>
        </div>
        <div class="flex flex-1 flex-col overflow-hidden pl-2 justify-start items-start gap-2">
          <div class="flex flex-1 flex-col scrollbar overflow-y-scroll px-2 sm:py-1 justify-start items-center gap-4 w-full">
            <.outline_item
              :for={node <- @hierarchy["children"]}
              item={node}
              is_container?={node["resource_type_id"] == ResourceType.id_for_container()}
              expanded_items={@expanded_items}
              target={@myself}
              section_slug={@section_slug}
              selected_view={@selected_view}
              route_builder={@route_builder}
              return_to={@return_to}
              display_curriculum_item_numbering={@display_curriculum_item_numbering}
              progress={
                if @item_with_progress.resource_id == node["resource_id"],
                  do: @item_with_progress.progress
              }
            />
          </div>
        </div>
      </div>
      <div class="flex items-center justify-center sm:hidden bg-Surface-surface-background h-16 mx-3 p-4 border-t border-Border-border-default">
        <button
          phx-click="toggle_outline_sidebar"
          aria-label="Close outline panel"
          class="text-Specially-Tokens-Text-text-button-secondary font-semibold text-sm leading-4 px-8 py-3 border border-Border-border-bold h-10 rounded-lg w-full"
        >
          Close
        </button>
      </div>
    </div>
    """
  end

  attr :item, :map, required: true
  attr :is_container?, :boolean, required: true
  attr :expanded_items, :list, required: true
  attr :target, :any, required: true
  attr :section_slug, :string, required: true
  attr :selected_view, :atom, required: true
  attr :progress, :float, default: nil
  attr :display_curriculum_item_numbering, :boolean, required: true
  attr :route_builder, :any, default: nil
  attr :return_to, :string, default: nil

  def outline_item(%{item: %{"numbering" => %{"level" => level}}}) when level > 3, do: nil

  def outline_item(%{is_container?: false} = assigns) do
    ~H"""
    <.link
      id={"outline_item_#{@item["id"]}"}
      href={page_path(assigns)}
      class="w-full text-[#353740] dark:text-[#eeebf5] hover:text-[#353740] dark:hover:text-[#eeebf5] hover:cursor-pointer hover:no-underline"
    >
      <div class={[
        "justify-start items-start flex py-1 rounded-lg hover:bg-[#f2f8ff] dark:hover:bg-[#2e2b33]",
        left_indentation(@item["numbering"]["level"]),
        if(@progress, do: "bg-Specially-Tokens-Fill-fill-nav-hover")
      ]}>
        <div class="grow p-2 justify-start items-start gap-5 flex">
          <div class="py-0.5 justify-start items-center gap-5 flex">
            <div class="justify-start items-center flex" data-role="page-icon">
              <div class="w-5 h-5 relative">
                <.page_icon graded={@item["graded"]} purpose={@item["section_resource"].purpose} />
              </div>
            </div>
            <div class="justify-start items-center flex" data-role="index">
              <div class="grow shrink basis-0 text-right text-sm leading-none">
                {page_index(@item)}
              </div>
            </div>
          </div>
          <div class="grow flex-col justify-start items-start gap-2 flex">
            <div class="justify-start items-start gap-5 flex" data-role="title">
              <div class="grow justify-start items-center flex">
                <div class={[
                  "grow text-base leading-normal",
                  if(@item["graded"], do: "font-semibold")
                ]}>
                  {@item["title"]}
                </div>
              </div>
            </div>
            <Common.progress_bar
              :if={@progress}
              percent={@progress}
              width="200px"
              on_going_colour="bg-[#0CAF61]"
              completed_colour="bg-[#0CAF61]"
              data-role="progress bar"
              aria_label={"#{@item["title"]} progress"}
            />
          </div>
        </div>
      </div>
    </.link>
    """
  end

  def outline_item(assigns) do
    ~H"""
    <% expanded? = Integer.to_string(@item["id"]) in @expanded_items %>
    <% children_id = "outline_children_#{@item["id"]}" %>
    <div
      id={"outline_item_#{@item["id"]}"}
      class={[
        "self-stretch flex-col justify-start items-start gap-2 inline-flex",
        left_indentation(@item["numbering"]["level"])
      ]}
    >
      <button
        type="button"
        phx-click="expand_item"
        phx-value-item_id={@item["id"]}
        phx-target={@target}
        aria-expanded={to_string(expanded?)}
        aria-controls={children_id}
        class={[
          "w-full grow shrink basis-0 p-2 flex-col justify-start items-start gap-1 inline-flex rounded-lg hover:bg-[#f2f8ff] dark:hover:bg-[#2e2b33] hover:cursor-pointer text-left",
          if(@progress, do: "bg-Specially-Tokens-Fill-fill-nav-hover")
        ]}
      >
        <div class="text-[#353740] dark:text-[#eeebf5] self-stretch justify-start items-start gap-1 inline-flex">
          <div aria-hidden="true">
            <%= if expanded? do %>
              <Icons.chevron_down width="20" height="20" />
            <% else %>
              <Icons.chevron_right width="20" height="20" />
            <% end %>
          </div>

          <div class="grow shrink basis-0 text-base font-bold leading-normal">
            {resource_label(@item, @display_curriculum_item_numbering)}
            {@item["title"]}
          </div>
        </div>
        <Common.progress_bar
          :if={@progress}
          percent={@progress}
          width="200px"
          on_going_colour="bg-[#0CAF61]"
          completed_colour="bg-[#0CAF61]"
          data-role="progress bar"
          aria_label={"#{@item["title"]} progress"}
        />
      </button>
      <div
        :if={expanded?}
        id={children_id}
        class="grow shrink basis-0 py-1 flex-col justify-start items-start gap-1 inline-flex"
      >
        <.outline_item
          :for={node <- @item["children"]}
          item={node}
          expanded_items={@expanded_items}
          is_container?={node["resource_type_id"] == ResourceType.id_for_container()}
          target={@target}
          section_slug={@section_slug}
          selected_view={@selected_view}
          route_builder={@route_builder}
          return_to={@return_to}
          display_curriculum_item_numbering={@display_curriculum_item_numbering}
        />
      </div>
    </div>
    """
  end

  defp page_path(%{route_builder: route_builder, item: item}) when is_function(route_builder, 1),
    do: route_builder.(item["slug"])

  defp page_path(
         %{section_slug: section_slug, item: item, selected_view: selected_view} = assigns
       ) do
    return_params = return_params(assigns[:return_to])

    Utils.lesson_live_path(
      section_slug,
      item["slug"],
      [
        request_path:
          Utils.learn_live_path(
            section_slug,
            [target_resource_id: item["resource_id"], selected_view: selected_view] ++
              return_params
          ),
        selected_view: selected_view
      ] ++ return_params
    )
  end

  defp return_params(return_to) when is_binary(return_to) and return_to != "",
    do: [return_to: return_to]

  defp return_params(_return_to), do: []

  attr :is_active, :boolean, required: true
  slot :inner_block, required: true

  def toggle_outline_button(assigns) do
    ~H"""
    <button
      id="toggle_outline_button"
      data-role="toggle-outline-button"
      data-view="desktop"
      aria-label="Toggle Course Content panel"
      aria-pressed={to_string(@is_active || false)}
      class={[
        "flex flex-col items-center rounded-lg bg-Surface-surface-background hover:bg-[#deecff] dark:hover:bg-white/10 text-[#0d70ff] text-xl group",
        if(@is_active,
          do:
            "!text-white bg-[#0080ff] dark:bg-[#0062f2] hover:bg-[#0080ff]/75 hover:dark:bg-[#0062f2]/75"
        )
      ]}
      phx-click={JS.push_focus() |> JS.push("toggle_outline_sidebar")}
    >
      <div class="p-1.5 rounded justify-start items-center gap-2.5 inline-flex">
        {render_slot(@inner_block)}
      </div>
    </button>
    """
  end

  def outline_icon(assigns) do
    # Generate a unique ID for this SVG instance to avoid duplicate IDs
    assigns = assign(assigns, :unique_id, "clip0_#{:erlang.unique_integer([:positive])}")

    ~H"""
    <svg
      width="32"
      height="32"
      viewBox="0 0 32 32"
      fill="currentColor"
      xmlns="http://www.w3.org/2000/svg"
    >
      <g clip-path={"url(##{@unique_id})"}>
        <path
          d="M13.0833 11H22.25M13.0833 15.9958H22.25M13.0833 20.9917H22.25M9.75 11V11.0083M9.75 15.9958V16.0042M9.75 20.9917V21"
          stroke="currentColor"
          stroke-width="1.5"
          stroke-linecap="round"
          stroke-linejoin="round"
        />
      </g>
      <defs>
        <clipPath id={@unique_id}>
          <rect width="20" height="20" fill="white" transform="translate(6 6)" />
        </clipPath>
      </defs>
    </svg>
    """
  end

  defp resource_label(
         %{"resource_type_id" => resource_type_id} = resource,
         display_curriculum_item_numbering
       ) do
    container_id = ResourceType.id_for_container()

    if resource_type_id == container_id and display_curriculum_item_numbering do
      case display_numbering_or_numbering(resource) do
        nil ->
          nil

        numbering ->
          get_numbering_label(numbering["labels"], numbering["level"]) <>
            " #{numbering["index"]}" <>
            ": "
      end
    end
  end

  defp page_index(%{"resource_type_id" => resource_type_id} = item) do
    index = get_in(item, ["display_numbering", "index"]) || get_in(item, ["numbering", "index"])

    if resource_type_id == ResourceType.id_for_page(), do: index
  end

  defp page_index(_item), do: nil

  defp display_numbering_or_numbering(%{"display_numbering" => display_numbering}),
    do: display_numbering

  defp display_numbering_or_numbering(%{"numbering" => numbering}), do: numbering

  defp get_numbering_label(labels, level) do
    case level do
      1 -> labels[:unit] || "Unit"
      2 -> labels[:module] || "Module"
      _ -> labels[:section] || "Section"
    end
  end

  defp left_indentation(numbering_level) do
    case numbering_level do
      2 -> "ml-[20px]"
      3 -> "ml-[40px]"
      _ -> "ml-0"
    end
  end

  attr(:graded, :boolean, required: true)
  attr(:purpose, :atom, required: true)

  defp page_icon(assigns) do
    ~H"""
    <div class="w-fit shrink-0">
      <%= cond do %>
        <% @purpose == :application -> %>
          <div class="text-exploration dark:text-exploration-dark">
            <Icons.world />
          </div>
        <% @graded -> %>
          <div class="text-checkpoint dark:text-checkpoint-dark">
            <Icons.flag />
          </div>
        <% true -> %>
          <div
            data-role="no-icon"
            aria-hidden="true"
            class="flex justify-center items-center w-[22px] h-[22px] shrink-0"
          >
          </div>
      <% end %>
    </div>
    """
  end

  defp parse_progress(progress) do
    progress
    |> Kernel.*(100)
    |> round()
    |> trunc()
  end
end
