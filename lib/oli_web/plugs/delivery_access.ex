defmodule OliWeb.Plugs.DeliveryAccess do
  @moduledoc "Routes read-only section members before learner delivery can initialize attempts."
  import Plug.Conn
  import Phoenix.Controller
  alias Oli.Delivery.{AuthorizationPolicy, Sections}

  @doc false
  def init(opts), do: opts

  @doc false
  def call(conn, :attempt), do: check_attempt(conn, conn.assigns[:section])

  def call(conn, :invite) do
    case AuthorizationPolicy.access(
           conn.assigns,
           :manage_enrollments,
           conn.path_params["section_slug"]
         ) do
      true -> conn
      false -> forbidden(conn)
    end
  end

  def call(conn, _) do
    slug = conn.path_params["section_slug"]
    section = conn.assigns[:section] || (is_binary(slug) && Sections.get_section_by_slug(slug))
    user = conn.assigns[:current_user]

    cond do
      is_nil(user) ->
        conn

      !section ->
        conn

      AuthorizationPolicy.access(conn.assigns[:current_author], :bypass_enrollment, section) ->
        conn

      true ->
        permissions = AuthorizationPolicy.user_permissions(conn.assigns, section)
        conn = assign(conn, :delivery_permissions, permissions)

        case permissions.roles do
          [:facilitator] -> read_only(conn, section)
          _ -> conn
        end
    end
  end

  defp check_attempt(conn, section) do
    case OliWeb.Plugs.SecureAssessment.attempt_request(
           controller_module(conn),
           action_name(conn),
           conn.params
         ) do
      nil ->
        conn

      {kind, ids, operation} ->
        command = conn.params["action"]

        with {:ok, [first | _] = targets} <-
               Oli.Delivery.SecureAssessments.resolve_attempts(
                 kind,
                 ids,
                 operation in [:start, :save, :submit]
               ),
             owner when not is_nil(owner) <-
               section || Sections.get_section_by(id: first.section_id),
             true <- Map.get(conn.params, "section_slug", owner.slug) == owner.slug,
             true <- Enum.all?(targets, &(&1.section_id == owner.id)),
             true <-
               kind != :part or
                 first.activity_attempt_guid == conn.params["activity_attempt_guid"],
             :ok <- OliWeb.Plugs.SecureAssessment.check_parts(conn, operation, first),
             true <-
               AuthorizationPolicy.access(
                 conn.assigns,
                 attempt_action(operation, targets, conn.assigns.current_user),
                 owner
               ) do
          conn
        else
          {:error, :not_found} when command == "mark_completed" ->
            conn |> json(%{result: "success", commandResult: "failure", redirectTo: ""}) |> halt()

          _ ->
            forbidden(conn)
        end
    end
  end

  defp attempt_action(operation, targets, user) do
    cond do
      Enum.any?(targets, &(&1.user_id != user.id)) and operation in [:review, :dependency_read] ->
        :review_student_attempt

      Enum.any?(targets, &(&1.user_id != user.id)) ->
        :forbidden

      operation == :start ->
        :start_attempt

      operation == :submit ->
        :submit_attempt

      operation == :review ->
        :review_own_attempt

      true ->
        :resume_attempt
    end
  end

  defp read_only(%{method: "GET", path_info: ["sections", slug | path]} = conn, %{slug: slug}) do
    dashboard = "/sections/#{slug}/instructor_dashboard"

    case path do
      [] ->
        conn |> redirect(to: dashboard <> "/overview/students") |> halt()

      ["instructor_dashboard"] ->
        conn |> redirect(to: dashboard <> "/overview/students") |> halt()

      ["instructor_dashboard", "insights"] ->
        conn |> redirect(to: dashboard <> "/insights/content") |> halt()

      ["instructor_dashboard", view | _] when view in ["overview", "insights", "discussions"] ->
        conn

      ["student_dashboard", _, tab]
      when tab in ~w(content learning_objectives quizz_scores progress) ->
        conn

      ["learn"] ->
        conn |> redirect(to: dashboard <> "/overview/course_content") |> halt()

      ["discussions"] ->
        conn |> redirect(to: dashboard <> "/discussions") |> halt()

      [kind, revision] when kind in ~w(page lesson adaptive_lesson prologue page_fullscreen) ->
        conn
        |> redirect(
          to: dashboard <> "/overview/course_content?" <> URI.encode_query(page: revision)
        )
        |> halt()

      _ ->
        forbidden(conn)
    end
  end

  defp read_only(conn, _), do: forbidden(conn)

  defp forbidden(conn), do: conn |> send_resp(403, "Forbidden") |> halt()
end
