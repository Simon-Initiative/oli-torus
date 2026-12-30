defmodule OliWeb.Plugs.SetTemplatePreview do
  use OliWeb, :verified_routes

  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    template_preview_mode =
      get_session(conn, :template_preview_mode) == true and
        get_session(conn, :template_preview_section_slug) == section_slug(conn)

    conn
    |> assign(:template_preview_mode, template_preview_mode)
    |> assign(:full_course_preview_mode, full_course_preview?(conn))
    |> assign(
      :template_preview_exit_path,
      if(template_preview_mode, do: ~p"/authoring/template_preview/exit", else: nil)
    )
  end

  # A project's managed preview section is shown as a Full Course Preview to everyone in it.
  defp full_course_preview?(%Plug.Conn{assigns: %{section: %{type: :preview}}}), do: true
  defp full_course_preview?(_conn), do: false

  defp section_slug(%Plug.Conn{assigns: %{section: %{slug: slug}}}), do: slug
  defp section_slug(_conn), do: nil
end
