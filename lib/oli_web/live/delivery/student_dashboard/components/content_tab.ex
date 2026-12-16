defmodule OliWeb.Delivery.StudentDashboard.Components.ContentTab do
  use Phoenix.LiveComponent

  def render(assigns) do
    ~H"""
    <div class="container mx-auto">
      <.live_component
        id="content_table"
        read_only={assigns[:read_only] || false}
        module={OliWeb.Components.Delivery.Content}
        params={@params}
        section_slug={@section_slug}
        containers={@containers}
        student_id={@student_id}
        patch_url_type={:student_dashboard}
      />
    </div>
    """
  end
end
