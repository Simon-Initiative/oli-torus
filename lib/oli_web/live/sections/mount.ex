defmodule OliWeb.Sections.Mount do
  alias OliWeb.Router.Helpers, as: Routes
  alias Phoenix.LiveView
  alias Oli.Delivery.{AuthorizationPolicy, Sections}

  @doc "Selects the signed-in roster reviewer, respecting delivery and template preview sessions."
  def roster_sync_actor(%{assigns: assigns}) do
    user = assigns[:current_user]
    author = assigns[:current_author]

    cond do
      assigns[:template_preview_mode] || assigns[:preview_mode] || (user && user.is_preview) ->
        nil

      AuthorizationPolicy.access(author, :read_roster_sync, assigns[:section]) ->
        author

      true ->
        user
    end
  end

  @doc "Checks the requested section operation and returns the authorized actor."
  def for(section_slug, socket, action \\ :manage_section) do
    current_author = socket.assigns[:current_author]
    current_user = socket.assigns[:current_user]

    section =
      case socket.assigns[:section] do
        %Sections.Section{slug: ^section_slug} = section -> section
        _ -> Sections.get_section_by_slug(section_slug)
      end

    case section do
      nil ->
        {:error, :not_found}

      %Oli.Delivery.Sections.Section{type: :blueprint} = section ->
        case ensure_author_of(section, current_author) do
          {:error, _} -> ensure_admin(section, current_author)
          result -> result
        end

      section ->
        cond do
          AuthorizationPolicy.access(current_author, action, section) ->
            {:admin, current_author, section}

          AuthorizationPolicy.allowed?(
            AuthorizationPolicy.user_permissions(socket.assigns, section),
            action
          ) ->
            {:user, current_user, section}

          true ->
            {:error, :unauthorized}
        end
    end
  end

  defp ensure_author_of(_, nil), do: {:error, :unauthorized}

  defp ensure_author_of(section, author) do
    case Oli.Delivery.Sections.Blueprint.is_author_of_blueprint?(section.slug, author.id) do
      true -> {:author, author, section}
      _ -> {:error, :unauthorized}
    end
  end

  defp ensure_admin(_, nil), do: {:error, :unauthorized}

  defp ensure_admin(section, author) do
    case AuthorizationPolicy.access(author, :manage_section, section) do
      true -> {:admin, author, section}
      _ -> {:error, :unauthorized}
    end
  end

  def is_lms_or_system_admin?(user, section) do
    AuthorizationPolicy.access(user, :manage_failed_sync, section)
  end

  def handle_error(socket, {:error, exact_error}) do
    {:ok, LiveView.redirect(socket, to: Routes.static_page_path(OliWeb.Endpoint, exact_error))}
  end
end
