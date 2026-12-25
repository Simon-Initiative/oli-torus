defmodule OliWeb.LiveSessionPlugs.SetInstructorPreviewReturn do
  @moduledoc """
  Assigns the preview header context for delivery LiveViews.

  - `preview_view`: `:instructor` on Instructor View routes, `:student` on ordinary delivery
    routes for section instructors and admins (Student Preview), `nil` for everyone else.
  - `instructor_preview_return`: the original Return destination resolved from `return_to`.
  - `preview_switch_path`: the same page in the other view, refreshed on every `handle_params`.
  - `guidance_dismiss_path`: where to dismiss the selector's first-use guidance; `nil` hides it.

  Learners and template previews get no preview context, so they never see the preview header.
  """

  import Phoenix.Component, only: [assign: 2, assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4]

  alias OliWeb.Delivery.Instructor.{PreviewReturn, PreviewViewGuidance, PreviewViewSwitch}

  def on_mount(:default, :not_mounted_at_router, _session, socket) do
    {:cont, socket}
  end

  def on_mount(:default, params, _session, socket) do
    case {PreviewViewSwitch.preview_view(socket.assigns), socket.assigns[:section]} do
      {nil, _section} ->
        {:cont, assign(socket, preview_view: nil)}

      {preview_view, %{slug: section_slug}} ->
        {:cont,
         socket
         |> assign(
           preview_view: preview_view,
           guidance_dismiss_path: PreviewViewGuidance.dismiss_path(preview_view, socket.assigns)
         )
         |> maybe_assign_return(params, section_slug)
         |> assign(:preview_switch_path, nil)
         |> attach_hook(:preview_view_switch, :handle_params, fn _params, uri, socket ->
           {:cont,
            assign(
              socket,
              :preview_switch_path,
              PreviewViewSwitch.path(
                uri,
                section_slug,
                preview_view,
                socket.assigns[:instructor_preview_return]
              )
            )}
         end)}

      {_preview_view, _section} ->
        {:cont, assign(socket, preview_view: nil)}
    end
  end

  defp maybe_assign_return(socket, %{"return_to" => return_to}, section_slug)
       when is_binary(return_to) and return_to != "" do
    assign(socket, instructor_preview_return: PreviewReturn.resolve(section_slug, return_to))
  end

  defp maybe_assign_return(socket, _params, _section_slug), do: socket
end
