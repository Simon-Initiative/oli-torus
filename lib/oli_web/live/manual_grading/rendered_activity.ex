defmodule OliWeb.ManualGrading.RenderedActivity do
  use OliWeb, :html

  attr :rendered_activity, :any, required: true
  attr :id, :string, default: nil
  attr :preserve_dom, :boolean, default: false

  @doc """
  Renders activity HTML. With an ID and `preserve_dom`, LiveView keeps the client-rendered
  content until the activity HTML changes.
  """
  def render(%{rendered_activity: nil} = assigns) do
    ~H"""
    <div />
    """
  end

  def render(assigns) do
    {id, phx_update} = preview_dom_options(assigns)

    assigns =
      assign(assigns,
        id: id,
        phx_update: phx_update,
        rendered_activity: namespace_inner_ids(assigns.rendered_activity, id)
      )

    ~H"""
    <div
      class="mt-5 rendered-activity"
      id={@id}
      phx-hook="RenderedActivityIframeState"
      phx-update={@phx_update}
    >
      {raw(@rendered_activity)}
    </div>
    """
  end

  defp preview_dom_options(%{preserve_dom: true, id: id, rendered_activity: html})
       when is_binary(id) do
    # The preview HTML includes response data. A new ID remounts it when that data changes.
    version = :crypto.hash(:sha256, html) |> Base.url_encode64(padding: false)
    {"#{id}-#{version}", "ignore"}
  end

  defp preview_dom_options(%{id: id}), do: {id, nil}

  # Two copies of one rendered activity on a page would repeat its own ids; each copy prefixes
  # them with its component id. `Html.activity` returns iodata, adaptive previews a string.
  defp namespace_inner_ids(rendered_activity, id)
       when is_binary(id) and (is_binary(rendered_activity) or is_list(rendered_activity)) do
    id = String.replace(id, ~r/[^A-Za-z0-9_-]/, "-")

    Enum.reduce(
      ["jump-question-", "adaptive-screen-preview-"],
      IO.iodata_to_binary(rendered_activity),
      &String.replace(&2, ~s(id="#{&1}), ~s(id="#{id}-#{&1}))
    )
  end

  defp namespace_inner_ids(rendered_activity, _id), do: rendered_activity
end
