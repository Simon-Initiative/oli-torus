defmodule OliWeb.Components.Delivery.PreviewLimitation do
  @moduledoc """
  Information trigger that explains a known author Page Preview limitation.

  Renders a keyboard-focusable info button and a non-interactive tooltip, built on
  `OliWeb.Components.Tooltip`. Author Page Preview is controller-rendered, so the
  `[data-preview-limitation]` wrapper lets `assets/src/phoenix/app.ts` mount the
  tooltip behavior without a LiveView socket.

  `assets/src/components/activities/common/delivery/PreviewLimitationNotice.tsx`
  renders the same markup for React activities.
  """

  use Phoenix.Component

  alias OliWeb.Components.Tooltip
  alias OliWeb.Icons

  attr :id, :string, required: true, doc: "Stable, page-unique id."
  attr :content_type, :string, required: true, doc: "Name of the affected content type."
  attr :message, :string, required: true, doc: "Plain-language description of the limitation."

  @doc """
  Renders the info trigger and its tooltip. The trigger's accessible name is
  "Preview limitation: <content_type>" and the tooltip describes it.
  """
  def info(assigns) do
    ~H"""
    <div data-preview-limitation="server" class="inline-flex shrink-0">
      <Tooltip.render
        id={@id}
        label={"Preview limitation: #{@content_type}"}
        position="bottom"
        offset={0}
        class="min-w-[210px] max-w-[260px] px-4 py-2 text-left text-sm font-normal normal-case leading-6 text-Text-text-high bg-Surface-surface-background border-[0.5px] border-Border-border-default rounded-md shadow-[0px_2px_4px_0px_rgba(0,52,99,0.10)]"
        trigger_class="inline-flex h-6 w-6 items-center justify-center rounded-full text-Text-text-high focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-Fill-Buttons-fill-primary"
      >
        <:trigger>
          <span aria-hidden="true" class="inline-flex">
            <Icons.support variant="figma_20" width="20" height="20" view_box="0 0 20 20" />
          </span>
        </:trigger>
        <:content>{@message}</:content>
      </Tooltip.render>
    </div>
    """
  end

  @doc """
  Renders `info/1` as iodata for the string-based `Oli.Rendering` HTML writers.
  """
  def info_html(id, content_type, message) do
    %{id: id, content_type: content_type, message: message, __changed__: nil}
    |> info()
    |> Phoenix.HTML.Safe.to_iodata()
  end
end
