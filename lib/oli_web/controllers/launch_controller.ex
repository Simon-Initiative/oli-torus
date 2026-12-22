defmodule OliWeb.LaunchController do
  use OliWeb, :controller
  use OliWeb, :verified_routes

  alias Oli.{Accounts, Repo}
  alias Oli.Accounts.User
  alias Oli.Auditing.Context
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Section
  alias Oli.Publishing.DeliveryResolver
  alias Lti_1p3.DataProviders.EctoProvider.Marshaler
  alias Lti_1p3.Roles.PlatformRoles
  alias OliWeb.Router.Helpers, as: Routes
  alias OliWeb.UserAuth

  def join(conn, %{"section_slug" => section_slug}) do
    section = conn.assigns.section
    current_user = conn.assigns.current_user

    case section do
      %Section{open_and_free: true, requires_enrollment: false} ->
        params = %{auto_enroll_as_guest: is_nil(current_user) || current_user.guest}

        conn
        |> redirect(to: ~p"/sections/#{section_slug}/enroll?#{params}")

      _ ->
        conn
        |> redirect(to: Routes.static_page_path(OliWeb.Endpoint, :unauthorized))
    end
  end

  @doc "Starts guest enrollment after captcha verification (or explicit load-testing mode)."
  def auto_enroll_as_guest(conn, params) do
    g_recaptcha_response = Map.get(params, "g-recaptcha-response", "")

    if Oli.Utils.LoadTesting.enabled?() or recaptcha_verified?(g_recaptcha_response) do
      with {:available, section} <- Sections.available?(conn.assigns.section),
           {:ok, user} <- current_or_guest_user(conn, section.requires_enrollment),
           :ok <- Sections.ensure_enrollment_allowed(user, section),
           user <- Repo.preload(user, [:platform_roles]) do
        first_page_slug = DeliveryResolver.get_first_page_slug(section.slug)
        first_page_url = ~p"/sections/#{section.slug}/page/#{first_page_slug}"

        if Sections.is_enrolled?(user.id, section.slug) do
          redirect(conn,
            to: first_page_url
          )
        else
          case Sections.Audited.self_enroll(Context.for_actor(user, source: :ui), section, user) do
            {:ok, _enrollment} ->
              Sections.mark_section_visited_for_student(section, user)

              Accounts.Audited.sync_platform_roles(
                Context.for_actor(user, source: :ui),
                user.id,
                Marshaler.from(user.platform_roles)
                |> MapSet.new()
                |> MapSet.put(PlatformRoles.get_role(:institution_learner))
                |> MapSet.to_list()
              )

              conn
              |> UserAuth.create_session(user)
              |> redirect(to: first_page_url)

            {:error, _reason} ->
              conn
              |> put_flash(:error, "We couldn't enroll you in this course. Please try again.")
              |> redirect(to: ~p"/sections/#{section.slug}/enroll")
          end
        end
      else
        {:error, :non_independent_user} ->
          redirect_to_lms_instructions(conn, conn.assigns.section)

        {:error, :independent_learner_not_allowed} ->
          conn
          |> put_flash(:error, "This course is only available through your LMS.")
          |> redirect(to: ~p"/workspaces/student")

        {:redirect, nil} ->
          # guest user cant access courses that require enrollment
          redirect_path =
            "/users/log_in?request_path=#{Routes.delivery_path(conn, :show_enroll, conn.assigns.section.slug)}"

          conn
          |> put_flash(
            :error,
            "Cannot enroll guest users in a course section that requires enrollment"
          )
          |> redirect(to: redirect_path)

        _error ->
          render_enroll(conn, params, "Something went wrong, please try again")
      end
    else
      render_enroll(conn, params, "ReCaptcha failed, please try again")
    end
  end

  defp recaptcha_verified?(g_recaptcha_response) do
    Oli.Recaptcha.verify(g_recaptcha_response) == {:success, true}
  end

  defp current_or_guest_user(conn, requires_enrollment) do
    case conn.assigns.current_user do
      nil ->
        if requires_enrollment, do: {:redirect, nil}, else: Accounts.create_guest_user()

      %User{guest: true} = guest ->
        if requires_enrollment, do: {:redirect, nil}, else: {:ok, guest}

      user ->
        {:ok, user}
    end
  end

  defp redirect_to_lms_instructions(conn, section) do
    request_path = build_request_path(conn)

    conn
    |> redirect(
      to:
        ~p"/lms_user_instructions?#{[section_title: section.title, request_path: request_path, section_slug: section.slug]}"
    )
  end

  defp render_enroll(conn, params, error) do
    conn
    |> put_view(OliWeb.DeliveryView)
    |> render("enroll.html",
      section: Repo.preload(conn.assigns.section, [:base_project]),
      from_invitation_link?: false,
      auto_enroll_as_guest: Map.get(params, "auto_enroll_as_guest", true),
      error: error
    )
  end

  defp build_request_path(%{request_path: nil}), do: nil

  defp build_request_path(conn) do
    case conn.query_string do
      nil -> conn.request_path
      "" -> conn.request_path
      query -> conn.request_path <> "?" <> query
    end
  end
end
