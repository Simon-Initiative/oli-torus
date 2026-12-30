defmodule OliWeb.Plugs.EnsureUserSectionVisit do
  use OliWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Oli.Delivery.Sections
  alias Oli.Delivery.SecureAssessments.Scope

  @visited_sections_key "visited_sections"

  def init(opts), do: opts

  @doc "Defers course onboarding during a scoped assessment without marking it complete."
  def call(
        %{assigns: %{user_session: %{scope: %Scope{section_id: id}}, section: %{id: id}}} = conn,
        _opts
      ),
      do: conn

  # A Full Course Preview opens the course directly, without the learner onboarding wizard.
  def call(%{assigns: %{section: %{type: :preview}}} = conn, _opts), do: conn

  def call(conn, _opts) do
    user = conn.assigns[:current_user]
    section = conn.assigns[:section]
    is_admin = conn.assigns[:is_admin]

    cond do
      is_admin ->
        # Bypass the onboarding wizard for admins
        conn

      !has_visited_section_key(conn) ->
        if Sections.has_instructor_role?(user, section.slug) do
          # Bypass the onboarding wizard for instructors by setting the section as visited
          visited_sections =
            Map.get(get_session(conn), @visited_sections_key, %{})
            |> Map.put(section.slug, user.id)

          put_session(conn, @visited_sections_key, visited_sections)
        else
          # If a student has already visited the section, update the visited sections map in the
          # session. Otherwise, redirect to the onboarding wizard.
          if Sections.has_visited_section(section, user) do
            visited_sections =
              Map.get(get_session(conn), @visited_sections_key, %{})
              |> Map.put(section.slug, user.id)

            put_session(conn, @visited_sections_key, visited_sections)
          else
            redirect(conn,
              to: ~p"/sections/#{section.slug}/welcome"
            )
            |> Plug.Conn.halt()
          end
        end

      true ->
        conn
    end
  end

  # The browser session is shared by every user logged in to it (a learner and an admin's
  # preview), so the cache records which user visited the section.
  defp has_visited_section_key(conn) do
    section_slug = conn.assigns.section.slug

    case {get_session(conn, @visited_sections_key), conn.assigns[:current_user]} do
      {%{^section_slug => user_id}, %{id: user_id}} -> true
      _ -> false
    end
  end
end
