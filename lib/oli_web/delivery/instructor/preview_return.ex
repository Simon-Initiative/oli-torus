defmodule OliWeb.Delivery.Instructor.PreviewReturn do
  use OliWeb, :verified_routes

  @moduledoc """
  Resolves the instructor preview return context from a `return_to` URL.

  This module owns the preview-shell contract for:

  - validating that `return_to` stays within the current section
  - mapping safe paths to one of the supported instructor entry points
  - falling back to the Instructor Dashboard when there is no known origin (the path is missing or
    unsafe, as when an instructor opens a lesson directly from an LMS link)

  Supported origins are Customize Content, Assessment Settings, Course Content, Overview, and
  Manage.
  """

  @preview_return_origins [
    %{key: :customize_content, label: "Return to Customize Content"},
    %{key: :assessment_settings, label: "Return to Assessment Settings"},
    %{key: :course_content, label: "Return to Course Content"},
    %{key: :overview, label: "Return to Overview"},
    %{key: :manage, label: "Return to Manage"},
    %{key: :instructor_dashboard, label: "Exit to Instructor Dashboard"}
  ]

  @doc """
  Resolves a `return_to` path into the preview return context (`%{label: label, path: path}`).
  Missing or unsafe paths resolve to the Instructor Dashboard, and the label names the instructor
  page the path points to.
  """
  def resolve(section_slug, return_to) do
    safe_path = sanitize_return_to(return_to, section_slug)
    origin = infer_origin(safe_path, section_slug)

    %{
      label: label_for(origin),
      path: safe_path
    }
  end

  @doc """
  Returns the query params that carry a resolved return context (`%{"return_to" => path}`), or an
  empty map when there is none, so preview navigation keeps the original Return destination.
  """
  def return_to_params(%{path: path}) when is_binary(path) and path != "",
    do: %{"return_to" => path}

  def return_to_params(_preview_return), do: %{}

  @doc """
  Adds `return_to` to atom-keyed navigation params (a map or a keyword list) when the resolved return
  context has a destination, and returns `params` unchanged otherwise. Every preview link uses it so
  navigation keeps the original Return destination.
  """
  def put_return_to(params, %{path: path})
      when is_list(params) and is_binary(path) and path != "",
      do: params ++ [return_to: path]

  def put_return_to(params, %{path: path})
      when is_map(params) and is_binary(path) and path != "",
      do: Map.put(params, :return_to, path)

  def put_return_to(params, _preview_return), do: params

  @doc """
  Returns `path` unchanged when it is a local path inside this section (or its product remix), and
  the Instructor Dashboard fallback path otherwise.
  """
  def sanitize_return_to(path, section_slug)

  def sanitize_return_to("/" <> _ = path, section_slug) do
    prefix = "/sections/#{section_slug}"
    product_remix_prefix = "/authoring/products/#{section_slug}/remix"

    cond do
      String.starts_with?(path, "//") -> fallback_path(section_slug)
      safe_path_prefix?(path, prefix) -> path
      safe_path_prefix?(path, product_remix_prefix) -> path
      workspace_product_remix_path?(path, section_slug) -> path
      true -> fallback_path(section_slug)
    end
  end

  def sanitize_return_to(_path, section_slug), do: fallback_path(section_slug)

  @doc "Returns the return context used when there is no known origin: the Instructor Dashboard."
  def fallback_context(section_slug), do: resolve(section_slug, fallback_path(section_slug))

  @doc "Returns the section's Insights Dashboard path, the destination when there is no known origin."
  def fallback_path(section_slug),
    do: ~p"/sections/#{section_slug}/instructor_dashboard/insights/dashboard"

  defp safe_path_prefix?(path, prefix) do
    path == prefix or String.starts_with?(path, prefix <> "/") or
      String.starts_with?(path, prefix <> "?")
  end

  defp workspace_product_remix_path?(path, section_slug) do
    case URI.parse(path) do
      %URI{scheme: nil, host: nil, path: parsed_path} when is_binary(parsed_path) ->
        case String.split(parsed_path, "/", trim: true) do
          ["workspaces", "course_author", _project_slug, "products", ^section_slug, "remix"] ->
            true

          ["workspaces", "course_author", _project_slug, "products", ^section_slug, "remix" | _] ->
            true

          _ ->
            false
        end

      _ ->
        false
    end
  end

  defp infer_origin(path, section_slug) do
    path = URI.parse(path).path || ""

    cond do
      customize_content_return_path?(path, section_slug) -> :customize_content
      assessment_settings_return_path?(path, section_slug) -> :assessment_settings
      course_content_return_path?(path, section_slug) -> :course_content
      overview_return_path?(path, section_slug) -> :overview
      manage_return_path?(path, section_slug) -> :manage
      instructor_dashboard_return_path?(path, section_slug) -> :instructor_dashboard
      true -> :customize_content
    end
  end

  defp label_for(origin) do
    Enum.find_value(@preview_return_origins, "Return to Customize Content", fn
      %{key: ^origin, label: label} -> label
      _ -> nil
    end)
  end

  defp customize_content_return_path?(path, section_slug) do
    base_path = "/sections/#{section_slug}/remix"
    product_base_path = "/authoring/products/#{section_slug}/remix"

    path == base_path or String.starts_with?(path, base_path <> "/") or
      path == product_base_path or String.starts_with?(path, product_base_path <> "/") or
      workspace_product_remix_path?(path, section_slug)
  end

  defp assessment_settings_return_path?(path, section_slug) do
    settings_base_path = "/sections/#{section_slug}/assessment_settings/settings"

    student_exceptions_base_path =
      "/sections/#{section_slug}/assessment_settings/student_exceptions"

    path == settings_base_path <> "/all" or
      path == student_exceptions_base_path <> "/all" or
      String.starts_with?(path, settings_base_path <> "/") or
      String.starts_with?(path, student_exceptions_base_path <> "/")
  end

  defp course_content_return_path?(path, section_slug) do
    base_path = "/sections/#{section_slug}/instructor_dashboard"

    path in [
      base_path <> "/overview/course_content",
      base_path <> "/preview/overview/course_content"
    ]
  end

  defp manage_return_path?(path, section_slug), do: path == "/sections/#{section_slug}/manage"

  defp instructor_dashboard_return_path?(path, section_slug),
    do: path == fallback_path(section_slug)

  defp overview_return_path?(path, section_slug) do
    base_path = "/sections/#{section_slug}"

    path == base_path or
      String.starts_with?(path, base_path <> "/instructor_dashboard/overview") or
      String.starts_with?(path, base_path <> "/instructor_dashboard/preview/overview")
  end
end
