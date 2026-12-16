defmodule OliWeb.Plugs.RequireEnrollment do
  use OliWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Oli.Delivery.{AuthorizationPolicy, Sections}

  @suspended_message "This enrollment has been suspended. Please contact your instructor or technical support for further details or to reinstate the enrollment."
  @lti_only_message "This course is only available through your LMS."

  def init(opts), do: opts

  def call(conn, _opts) do
    user = conn.assigns[:current_user]
    section = conn.assigns[:section]

    is_admin =
      AuthorizationPolicy.access(
        conn.assigns[:current_author],
        :bypass_enrollment,
        section
      )

    enrollment =
      case section.status do
        :active -> AuthorizationPolicy.user_permissions(conn.assigns, section)
        _ -> Sections.get_enrollment(section.slug, user.id, filter_by_status: false)
      end

    cond do
      is_admin ->
        conn

      enrolled?(enrollment, section) ->
        conn

      match?(%{status: :unenrolled}, enrollment) ->
        conn |> redirect(to: ~p"/workspaces/student") |> halt()

      !section.requires_enrollment ->
        # if section does not require enrollment this plug should do nothing
        conn

      section.registration_open && suspended?(enrollment) ->
        if user.independent_learner do
          conn
          |> put_flash(:error, @suspended_message)
          |> redirect(to: ~p"/users/log_in?request_path=%2Fsections%2F#{section.slug}")
          |> halt()
        else
          request_path = build_request_path(conn)

          conn
          |> redirect(
            to:
              ~p"/lms_user_instructions?#{[section_title: section.title, request_path: request_path, section_slug: section.slug]}"
          )
          |> halt()
        end

      section.registration_open &&
          match?(
            {:error, :independent_learner_not_allowed},
            Sections.ensure_enrollment_allowed(user, section)
          ) ->
        conn
        |> put_flash(:error, @lti_only_message)
        |> redirect(to: ~p"/workspaces/student")
        |> halt()

      section.registration_open &&
          match?(
            {:error, :non_independent_user},
            Sections.ensure_enrollment_allowed(user, section)
          ) ->
        request_path = build_request_path(conn)

        conn
        |> redirect(
          to:
            ~p"/lms_user_instructions?#{[section_title: section.title, request_path: request_path, section_slug: section.slug]}"
        )
        |> halt()

      section.registration_open ->
        conn
        |> redirect(to: ~p"/sections/#{section.slug}/enroll")
        |> halt()

      true ->
        conn
        |> put_view(OliWeb.PageDeliveryView)
        |> render("not_authorized.html")
        |> halt()
    end
  end

  defp enrolled?(%{status: :enrolled}, %{status: :active}), do: true
  defp enrolled?(_, _), do: false

  defp suspended?(%{status: :suspended}), do: true
  defp suspended?(_), do: false

  defp build_request_path(%{request_path: nil}), do: nil
  defp build_request_path(conn), do: conn.request_path
end
