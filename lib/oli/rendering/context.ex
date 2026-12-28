defmodule Oli.Rendering.Context do
  @moduledoc """
  The context struct that is used by the renderers contains useful
  data that may change the way rendering occurs.
  """
  defstruct enrollment: nil,
            user: nil,
            activity_map: %{},
            instructor_preview_context: %{},
            render_opts: %{
              render_errors: true,
              render_point_markers: true
            },
            # Mode can be one of  [:delivery, :review, :author_preview, :instructor_preview]
            mode: :delivery,
            revision_slug: nil,
            activity_revision_id: nil,
            page_id: nil,
            institution_id: nil,
            project_id: nil,
            publication_id: nil,
            section_id: nil,
            section_slug: nil,
            project_slug: nil,
            activity_types_map: %{},
            resource_attempt: nil,
            extrinsic_state: nil,
            group_id: nil,
            survey_id: nil,
            report_id: nil,
            pagination_mode: "normal",
            bib_app_params: [],
            submitted_surveys: %{},
            resettable_surveys: %{},
            historical_attempts: nil,
            resource_summary_fn: nil,
            internal_link_url: nil,
            selection_preview_url: nil,
            alternatives_groups_fn: nil,
            alternative_groups_by_id: nil,
            alternatives_selector_fn: nil,
            experiment_decisions: %{},
            extrinsic_read_section_fn: nil,
            learning_language: nil,
            learning_objectives: nil,
            effective_settings: nil,
            is_liveview: false,
            is_annotation_level: true,
            assistant_available?: false,
            # True only in an authorized Student Preview; renders instructor preview notes
            show_instructor_preview_notes: false,
            page_link_params: [],
            student_responses: []
end
