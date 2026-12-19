defmodule OliWeb.Components.Delivery.PageAccessConditionsBanner do
  @moduledoc """
  Instructor View banner for pages restricted by gating conditions.

  It tells the instructor that the page, or one of its containers, has gating conditions and
  links to where they are managed. It is a static note: it never takes focus and only its links
  are focusable.
  """

  use Phoenix.Component
  use OliWeb, :verified_routes

  alias Oli.Delivery.Sections.Section
  alias OliWeb.Components.Delivery.InstructorPreviewNote

  @doc """
  Returns true when the page or one of its containers has gating conditions in the section.

  Uses the section's `resource_gating_index`, so it runs no query.
  """
  def gated?(%Section{resource_gating_index: resource_gating_index}, resource_id)
      when is_map(resource_gating_index) and is_integer(resource_id),
      do: Map.has_key?(resource_gating_index, Integer.to_string(resource_id))

  def gated?(_section, _resource_id), do: false

  attr :section_slug, :string, required: true
  attr :class, :string, default: nil, doc: "Extra classes for placement, e.g. outer spacing."

  @doc """
  Renders the banner with links to the assessment settings and the advanced gating tool.
  """
  def banner(assigns) do
    assigns =
      assign(
        assigns,
        :link_class,
        "font-bold text-Text-text-button hover:text-Text-text-button-hover"
      )

    ~H"""
    <InstructorPreviewNote.note
      id="page-access-conditions-banner"
      title="Page Access Conditions"
      preview_label={false}
      class={@class}
    >
      <:message_content>
        <%!-- phx-no-format keeps the link text free of whitespace, so the focus ring fits it --%>
        <span class="leading-[19px]" phx-no-format>There are gating conditions applied to this page. View condition details in the <.link href={~p"/sections/#{@section_slug}/assessment_settings/settings/all"} class={@link_class}>assessment settings</.link> or <.link href={~p"/sections/#{@section_slug}/gating_and_scheduling"} class={@link_class}>advanced gating tool</.link>.</span>
      </:message_content>
    </InstructorPreviewNote.note>
    """
  end
end
