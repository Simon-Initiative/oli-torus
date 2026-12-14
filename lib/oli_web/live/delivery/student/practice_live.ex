defmodule OliWeb.Delivery.Student.PracticeLive do
  use OliWeb, :live_view

  alias Oli.Delivery.Sections
  alias OliWeb.Components.Delivery.DeliberatePractice

  def mount(_params, _session, socket) do
    practices_by_container =
      Sections.get_practice_pages_by_containers(socket.assigns.section)

    {:ok,
     assign(socket,
       active_tab: :practice,
       practices_by_container: practices_by_container,
       hidden_container_ids: MapSet.new(socket.assigns.section.unnumbered_unit_ids || [])
     )}
  end

  def handle_params(_params, _uri, socket) do
    {:noreply, socket}
  end

  def render(assigns) do
    ~H"""
    <.hero_banner class="bg-practice">
      <h1 class="text-4xl md:text-6xl mb-8 text-Text-text-white">Your Practice Pages</h1>
    </.hero_banner>
    <div class="overflow-x-scroll md:overflow-x-auto container mx-auto flex flex-col mt-6 px-3 md:px-16">
      <div :if={Enum.count(@practices_by_container) == 0} class="text-center" role="alert">
        <h6>There are no practice pages available</h6>
      </div>

      <%= for %{container_id: container_id, container_name: container_name, practices: practices} <- @practices_by_container do %>
        <h2
          :if={
            container_id != :default and @section.display_curriculum_item_numbering and
              not MapSet.member?(@hidden_container_ids, container_id)
          }
          class="text-sm font-bold my-6 uppercase text-Text-text-high"
        >
          {container_name}
        </h2>

        <DeliberatePractice.practice_card
          :for={practice <- practices}
          practice={practice}
          section_slug={@section.slug}
          instructor_view={@instructor_view}
          instructor_preview_return={assigns[:instructor_preview_return]}
        />
      <% end %>
    </div>
    """
  end
end
