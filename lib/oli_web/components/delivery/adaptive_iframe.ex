defmodule OliWeb.Components.Delivery.AdaptiveIFrame do
  alias OliWeb.Delivery.Student.GatingPreview
  alias OliWeb.PreviewContext
  alias OliWeb.Router.Helpers, as: Routes
  require URI
  @default_height 860
  @default_width 1100
  @chrome_height 175
  @chrome_width 150
  @insights_padding 16

  defp get_content_size(content) do
    custom_content = Map.get(content, "custom", %{})
    content_height = Map.get(custom_content, "defaultScreenHeight", @default_height)
    content_width = Map.get(custom_content, "defaultScreenWidth", @default_width)

    {content_width, content_height}
  end

  defp get_size(content) do
    {content_width, content_height} = get_content_size(content)

    {content_width + @chrome_width, content_height + @chrome_height}
  end

  def preview(project_slug, revision, opts \\ []) do
    size = get_size(revision.content)

    base_url =
      Routes.resource_path(OliWeb.Endpoint, :preview_fullscreen, project_slug, revision.slug)

    query_params =
      %{}
      |> maybe_put_query_param("preview_sequence_id", Keyword.get(opts, :preview_sequence_id))

    url =
      case map_size(query_params) do
        0 -> base_url
        _ -> base_url <> "?" <> URI.encode_query(query_params)
      end

    iframe(url, size)
  end

  # Backward-compatible alias for older insights callers/tests.
  def insights_preview(section_slug, page_revision, revision) do
    screen_preview(section_slug, page_revision, revision)
  end

  def screen_preview(section_slug, page_revision, revision, opts \\ []) do
    {width, height} = get_content_size(page_revision.content)
    iframe_width = width + @insights_padding * 2
    iframe_height = height + @insights_padding * 2

    base_url =
      Routes.page_delivery_path(
        OliWeb.Endpoint,
        :adaptive_screen_preview,
        section_slug,
        page_revision.slug,
        revision.slug
      )

    query_params =
      %{}
      |> maybe_put_query_param("attempt_guid", Keyword.get(opts, :attempt_guid))
      |> maybe_put_query_param("page_revision_id", Keyword.get(opts, :page_revision_id))
      |> maybe_put_query_param("screen_revision_id", Keyword.get(opts, :screen_revision_id))
      |> maybe_put_query_param(
        "preserve_capi_iframe_size",
        Keyword.get(opts, :preserve_capi_iframe_size)
      )

    url =
      case map_size(query_params) do
        0 -> base_url
        _ -> base_url <> "?" <> URI.encode_query(query_params)
      end

    hook_id =
      [
        "adaptive-screen-preview",
        section_slug,
        page_revision.slug,
        revision.slug,
        Keyword.get(opts, :attempt_guid),
        Keyword.get(opts, :page_revision_id),
        Keyword.get(opts, :screen_revision_id)
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&sanitize_id_segment/1)
      |> Enum.join("-")

    container_open =
      ~s(<div id="#{hook_id}" class="w-full overflow-x-auto p-4" phx-hook="IframeLoadState">)

    """
    #{container_open}
      <div
        class="flex items-center justify-center text-sm text-gray-500 min-h-[24px] mb-3"
        data-iframe-loading
      >
        Loading screen preview...
      </div>
      <iframe
        width="#{iframe_width}"
        height="#{iframe_height}"
        src="#{url}"
        class="bg-white border-0 block mx-auto"
        loading="eager"
      ></iframe>
    </div>
    """
  end

  defp maybe_put_query_param(params, _key, nil), do: params
  defp maybe_put_query_param(params, _key, ""), do: params
  defp maybe_put_query_param(params, key, value), do: Map.put(params, key, value)

  defp sanitize_id_segment(segment) do
    segment
    |> to_string()
    |> String.replace(~r/[^A-Za-z0-9_-]/, "-")
  end

  @doc """
  Renders the iframe of an adaptive page inside the attempt review page.

  It always asks for the revealed page, which the gating plug ignores for learners.
  `preview_token` is `nil` outside a preview tab.
  """
  def delivery(section_slug, page_revision, content, preview_token) do
    size = get_size(content)

    url =
      Routes.page_delivery_path(
        OliWeb.Endpoint,
        :page_fullscreen,
        section_slug,
        page_revision.slug
      )
      |> GatingPreview.revealed_path()
      |> PreviewContext.with_token(preview_token)

    iframe(url, size, title_attribute(page_revision.title))
  end

  # The iframe is built as a raw string, so the title has to be escaped here.
  defp title_attribute(title) do
    escaped_title = title |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

    " title=\"#{escaped_title}\""
  end

  defp iframe(url, size, attributes \\ "") do
    {width, height} = size

    "<iframe#{attributes} width=\"#{width}\" height=\"#{height}\" src=\"#{url}\" class=\"bg-white mx-auto mb-24\"></iframe>"
  end
end
