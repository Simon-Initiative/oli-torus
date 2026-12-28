defmodule Oli.Plugs.ForceRequiredSurvey do
  import Plug.Conn
  import Phoenix.Controller

  alias Oli.Delivery.Sections
  alias Oli.Delivery.SecureAssessments.Scope
  alias OliWeb.Router.Helpers, as: Routes

  @completed_surveys_key "completed_section_surveys"

  @spec init(any) :: any
  def init(opts), do: opts

  @doc "Defers course surveys during a scoped assessment without marking them complete."
  def call(
        %{assigns: %{user_session: %{scope: %Scope{section_id: id}}, section: %{id: id}}} = conn,
        _opts
      ),
      do: conn

  def call(conn, _opts) do
    if has_required_survey?(conn) do
      if has_completed_survey?(conn) do
        conn
      else
        maybe_redirect_to_survey(conn)
      end
    else
      conn
    end
  end

  defp maybe_redirect_to_survey(conn) do
    section_slug = conn.assigns.section.slug
    user = conn.assigns[:current_user]

    # Just in time, make sure the section resource record exists
    survey_id = conn.assigns.section.required_survey_resource_id
    Oli.Delivery.Sections.Updates.ensure_section_resource_exists(section_slug, survey_id)

    has_completed_survey =
      Oli.Delivery.has_completed_survey?(section_slug, user.id) or
        Sections.is_instructor?(user, section_slug)

    if !has_completed_survey do
      %{slug: survey_slug} = Sections.get_survey(section_slug)

      # If the user is trying to access the survey, let them through
      if Map.get(conn.path_params, "revision_slug") == survey_slug do
        conn
      else
        redirect(conn,
          to: Routes.page_delivery_path(OliWeb.Endpoint, :page, section_slug, survey_slug)
        )
        |> Plug.Conn.halt()
      end
    else
      completed_surveys =
        Map.get(get_session(conn), @completed_surveys_key, %{})
        |> Map.put(section_slug, user.id)

      put_session(conn, @completed_surveys_key, completed_surveys)
    end
  end

  def has_required_survey?(conn) do
    with true <- !is_nil(conn.assigns[:section]),
         true <- !is_nil(conn.assigns.section.required_survey_resource_id) do
      true
    else
      _ -> false
    end
  end

  # The browser session is shared by every user logged in to it (a learner and an admin's
  # preview), so the cache records which user completed the section's survey.
  defp has_completed_survey?(conn) do
    section_slug = conn.assigns.section.slug

    case {get_session(conn, @completed_surveys_key), conn.assigns[:current_user]} do
      {%{^section_slug => user_id}, %{id: user_id}} -> true
      _ -> false
    end
  end
end
