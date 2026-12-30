defmodule OliWeb.LiveSessionPlugs.SetSection do
  use OliWeb, :verified_routes

  import Phoenix.LiveView, only: [attach_hook: 4, push_navigate: 2, put_flash: 3]
  import Phoenix.Component, only: [assign: 2]

  alias Oli.Delivery.{PreviewContext, Sections}
  alias Oli.Delivery.Sections.Section

  def on_mount(:default, %{"section_slug" => section_slug}, _session, socket) do
    case Sections.get_section_by_slug_with_base_project(section_slug) do
      nil ->
        {:halt, section_unavailable(socket, "Section not found")}

      %Section{type: :preview, status: status} when status != :active ->
        {:halt, section_unavailable(socket, "Reopen the preview from the project to continue.")}

      # A project preview only runs as an author's preview user. `SetPreviewContext` does not
      # look up the section for people without a token, so they are refused here.
      %Section{type: :preview}
      when not is_map_key(socket.assigns, :preview_context) or
             is_nil(socket.assigns.preview_context) ->
        {:halt, section_unavailable(socket, "Reopen the preview from the project to continue.")}

      section ->
        section =
          case section.required_survey_resource_id do
            nil -> Map.put(section, :required_survey, nil)
            _ -> Map.put(section, :required_survey, Sections.get_survey(section_slug))
          end

        {:cont,
         socket
         |> assign(
           section: section,
           license: get_license_from_section(section),
           ctx: update_ctx_section(socket.assigns[:ctx], section)
         )
         |> guard_open_preview(section)}
    end
  end

  def on_mount(:default, _params, _session, socket) do
    {:cont, assign(socket, section: nil, ctx: update_ctx_section(socket.assigns[:ctx], nil))}
  end

  # An open project preview checks its whole context before every event: the section may be
  # retired, the preview user reset or the author's access lost after the mount. Events of live
  # components do not run these hooks; a component that writes data checks it by itself.
  defp guard_open_preview(socket, %Section{type: :preview} = section) do
    guard = fn _arg1, _arg2, socket ->
      %{author: author, preview_user: preview_user} = socket.assigns.preview_context

      case PreviewContext.revalidate(author, preview_user, section) do
        {:ok, _context} ->
          {:cont, socket}

        {:error, _reason} ->
          {:halt, section_unavailable(socket, "Reopen the preview from the project to continue.")}
      end
    end

    socket
    |> attach_hook(:active_project_preview, :handle_params, guard)
    |> attach_hook(:active_project_preview, :handle_event, guard)
  end

  defp guard_open_preview(socket, _section), do: socket

  defp section_unavailable(socket, message) do
    socket
    |> put_flash(:error, message)
    |> push_navigate(to: ~p"/workspaces/student")
  end

  defp update_ctx_section(nil, _section), do: nil
  defp update_ctx_section(ctx, section), do: %{ctx | section: section}

  defp get_license_from_section(%{base_project: %{attributes: %{license: license}}})
       when is_map(license) and license.license_type not in [nil, :none] do
    Map.from_struct(license)
  end

  defp get_license_from_section(_), do: nil
end
