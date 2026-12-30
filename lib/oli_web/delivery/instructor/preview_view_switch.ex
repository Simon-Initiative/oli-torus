defmodule OliWeb.Delivery.Instructor.PreviewViewSwitch do
  @moduledoc """
  Maps a delivery URL to the same resource in the other preview perspective.

  Instructor View lives under `/sections/:section_slug/instructor/...` and Student Preview uses the
  ordinary delivery routes, so switching views keeps the current resource and only changes the
  route family. Local back navigation (`request_path`) is dropped because it points into the
  previous perspective, while the original Return destination is carried as `return_to`.
  """

  alias Oli.Accounts
  alias Oli.Accounts.User
  alias Oli.Delivery.Sections

  @doc """
  Returns the preview perspective for the given socket or conn assigns: `:instructor`, `:student`
  or `nil`.

  Instructor View routes (`instructor_view: true`) were already authorized by
  `AuthorizeSectionPreview`, which also redirects Full Course Preview sections to ordinary
  delivery, so they never reach this function with `instructor_view: true`. On ordinary routes,
  Student Preview requires a section instructor, or an admin whose tab has a preview context
  (without one, the tab runs as the real user logged in to the browser), and is never granted
  inside a template preview or a Full Course Preview, which stays student-only even for admins
  enrolled as instructors. Callers have already checked the enrollment (`RequireEnrollment` or
  the controller action), so only the instructor role is queried, and only when the admin rule
  does not apply.
  """
  def preview_view(%{instructor_view: true}), do: :instructor
  def preview_view(%{template_preview_mode: true}), do: nil
  def preview_view(%{section: %{type: :preview}}), do: nil

  def preview_view(%{section: %{slug: section_slug}} = assigns) do
    case (Accounts.is_admin?(assigns[:current_author]) and not is_nil(assigns[:preview_context])) or
           instructor_role?(assigns[:current_user], section_slug) do
      true -> :student
      false -> nil
    end
  end

  def preview_view(_assigns), do: nil

  defp instructor_role?(%User{} = user, section_slug),
    do: Sections.has_instructor_role?(user, section_slug)

  defp instructor_role?(_user, _section_slug), do: false

  @doc """
  Returns the path that shows the current page in the other view, or `nil` when the page has no
  equivalent in that view.

  `current_view` is the view the given URL belongs to (`:instructor` or `:student`) and
  `preview_return` is the resolved return context (`%{path: path}`) or `nil`.
  """
  def path(url, section_slug, current_view, preview_return)

  def path(url, section_slug, current_view, preview_return)
      when is_binary(url) and is_binary(section_slug) and current_view in [:instructor, :student] do
    %URI{path: path, query: query} = URI.parse(url)
    section_prefix = "/sections/#{section_slug}"

    case strip_prefix(path || "", section_prefix) do
      {:ok, rest} ->
        case target_rest(current_view, rest) do
          nil -> nil
          target_rest -> section_prefix <> target_rest <> query_suffix(query, preview_return)
        end

      :error ->
        nil
    end
  end

  def path(_url, _section_slug, _current_view, _preview_return), do: nil

  @shell_pages [
    "",
    "/learn",
    "/discussions",
    "/assignments",
    "/student_schedule",
    "/explorations",
    "/practice"
  ]

  defp target_rest(:instructor, "/instructor" <> rest) do
    case {rest, String.split(rest, "/", trim: true)} do
      {rest, _} when rest in @shell_pages -> rest
      {_, ["lesson", slug]} -> "/lesson/#{slug}"
      {_, ["container", slug]} -> "/container/#{slug}"
      {_, ["page", slug]} -> "/lesson/#{slug}"
      # The student lesson has no page-number route, so it opens at the start of the lesson.
      {_, ["page", slug, "page", _page]} -> "/lesson/#{slug}"
      _ -> nil
    end
  end

  defp target_rest(:instructor, _rest), do: nil

  defp target_rest(:student, "/instructor" <> _rest), do: nil

  defp target_rest(:student, rest) do
    case {rest, String.split(rest, "/", trim: true)} do
      {rest, _} when rest in @shell_pages -> "/instructor" <> rest
      {_, ["lesson", slug | _]} -> "/instructor/lesson/#{slug}"
      {_, ["prologue", slug]} -> "/instructor/lesson/#{slug}"
      {_, ["container", slug]} -> "/instructor/container/#{slug}"
      {_, ["page", slug | _]} -> "/instructor/page/#{slug}"
      {_, ["page_fullscreen", slug]} -> "/instructor/page/#{slug}"
      {_, ["adaptive_lesson", slug | _]} -> "/instructor/page/#{slug}"
      _ -> nil
    end
  end

  defp strip_prefix(path, prefix) do
    cond do
      path == prefix -> {:ok, ""}
      String.starts_with?(path, prefix <> "/") -> {:ok, String.replace_prefix(path, prefix, "")}
      true -> :error
    end
  end

  defp query_suffix(query, preview_return) do
    query
    |> decode_query()
    |> Map.drop(["request_path", "instructor_view", "return_to"])
    |> put_return_to(preview_return)
    |> case do
      params when map_size(params) == 0 -> ""
      params -> "?" <> URI.encode_query(params)
    end
  end

  defp decode_query(nil), do: %{}
  defp decode_query(query), do: URI.decode_query(query)

  defp put_return_to(params, %{path: return_to}) when is_binary(return_to) and return_to != "",
    do: Map.put(params, "return_to", return_to)

  defp put_return_to(params, _preview_return), do: params
end
