defmodule OliWeb.LiveSessionPlugs.SetSection do
  use OliWeb, :verified_routes

  import Phoenix.LiveView,
    only: [push_navigate: 2, redirect: 2, put_flash: 3, attach_hook: 4, connected?: 1]

  import Phoenix.Component, only: [assign: 2]

  alias Oli.Delivery.Sections

  def on_mount(:default, %{"section_slug" => section_slug}, _session, socket) do
    case Sections.get_section_by_slug_with_base_project(section_slug) do
      nil ->
        {:halt,
         socket
         |> put_flash(:error, "Section not found")
         |> push_navigate(to: ~p"/workspaces/student")}

      section ->
        section =
          case section.required_survey_resource_id do
            nil -> Map.put(section, :required_survey, nil)
            _ -> Map.put(section, :required_survey, Sections.get_survey(section_slug))
          end

        socket =
          assign(socket,
            section: section,
            license: get_license_from_section(section),
            ctx: update_ctx_section(socket.assigns[:ctx], section)
          )

        guard_membership(socket, section)
    end
  end

  def on_mount(:default, _params, _session, socket) do
    {:cont, assign(socket, section: nil, ctx: update_ctx_section(socket.assigns[:ctx], nil))}
  end

  defp guard_membership(
         %{assigns: %{current_user: %{id: id}}} = socket,
         %{type: :enrollable, open_and_free: false} = section
       ) do
    if Oli.Accounts.is_admin?(socket.assigns[:current_author]) do
      {:cont, socket}
    else
      mounted = Sections.access_membership(section.id, id)

      check = fn socket, current ->
        cond do
          match?([{:unenrolled, _} | _], current) and
              not Sections.platform_admin_for_section?(socket.assigns.current_user, section.slug) ->
            {:halt, redirect(socket, to: ~p"/workspaces/student")}

          current != mounted ->
            # Re-enter through delivery authorization with the newly assigned roles.
            {:halt, redirect(socket, to: ~p"/sections/#{section.slug}")}

          true ->
            {:cont, socket}
        end
      end

      recheck = fn socket -> check.(socket, Sections.access_membership(section.id, id)) end

      with {:cont, socket} <- check.(socket, mounted) do
        if connected?(socket) do
          Phoenix.PubSub.subscribe(Oli.PubSub, "roster_access:#{section.id}")
          Process.send_after(self(), :recheck_roster_membership, 60_000)
        end

        socket =
          socket
          |> attach_hook(:active_roster_event, :handle_event, fn _, _, socket ->
            recheck.(socket)
          end)
          |> attach_hook(:active_roster_read, :handle_info, fn
            :recheck_roster_membership, socket ->
              Process.send_after(self(), :recheck_roster_membership, 60_000)
              {_, checked} = recheck.(socket)
              {:halt, checked}

            {:roster_access_changed, changed_users}, socket ->
              if MapSet.member?(changed_users, id) do
                {_, checked} = recheck.(socket)
                {:halt, checked}
              else
                {:halt, socket}
              end

            :roster_access_changed, socket ->
              {_, checked} = recheck.(socket)
              {:halt, checked}

            _, socket ->
              {:cont, socket}
          end)

        {:cont, socket}
      end
    end
  end

  defp guard_membership(socket, _), do: {:cont, socket}

  defp update_ctx_section(nil, _section), do: nil
  defp update_ctx_section(ctx, section), do: %{ctx | section: section}

  defp get_license_from_section(%{base_project: %{attributes: %{license: license}}})
       when is_map(license) and license.license_type not in [nil, :none] do
    Map.from_struct(license)
  end

  defp get_license_from_section(_), do: nil
end
