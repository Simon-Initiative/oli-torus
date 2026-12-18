defmodule OliWeb.Sections.LtiSettings do
  use OliWeb, :html

  alias OliWeb.Common.Properties.{Group, ReadOnly}
  import OliWeb.Common.Properties.Utils

  attr :section, :any, required: true

  attr :form, :any, required: true
  attr :can_edit_facilitator, :boolean, required: true

  def render(assigns) do
    ~H"""
    <Group.render
      label="LTI Settings"
      description="Settings defined in the LMS that is launching students and instructors into this course section"
    >
      <div :if={@can_edit_facilitator}>
        <.input
          type="checkbox"
          field={@form[:uses_facilitator]}
          label={gettext("Enable Facilitators")}
        />
        <button class="btn btn-primary mt-3" type="submit">{gettext("Save")}</button>
      </div>
      <ReadOnly.render label="Context ID" value={@section.context_id} />
      <ReadOnly.render
        label="Grade Passback Enabled"
        value={boolean(@section.grade_passback_enabled)}
      />
      <ReadOnly.render label="Line Items Service URL" value={@section.line_items_service_url} />
      <ReadOnly.render
        label="Names and Role Provisioning Service Enabled"
        value={boolean(@section.nrps_enabled)}
      />
      <ReadOnly.render
        label="Names and Role Provisioning Service URL"
        value={@section.nrps_context_memberships_url}
      />
    </Group.render>
    """
  end
end
