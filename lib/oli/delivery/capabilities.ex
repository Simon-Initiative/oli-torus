defmodule Oli.Delivery.Capabilities do
  @moduledoc "Delivery grants by effective role. Unknown roles and actions have no grants."

  @dashboard ~w(read_dashboard read_student_details read_recommendations inspect_practice_item)a
  @reading ~w(enter_section read_curriculum read_discussions read_graded_prologue)a
  @participation ~w(make_payment start_attempt resume_attempt submit_attempt review_own_attempt read_activity
                    post_discussion delete_own_post read_section_state)a
  @management ~w(manage_section manage_schedule manage_assessment_settings manage_gating
                 manage_student_exceptions customize_content remix_section manage_source_materials
                 manage_enrollments send_emails moderate_discussions export_dashboard
                 manage_grades manage_student_support manage_recommendations
                 bypass_paywall designate_section_role configure_section_lti_tools)a
  @teaching ~w(preview_instructor_content preview_activity_bank read_instructor_content
               review_student_attempt export_gradebook export_enrollments bypass_onboarding
               bypass_required_survey read_remix_sources give_recommendation_feedback)a
  @sync ~w(read_roster_sync request_roster_sync approve_roster_sync)a
  @teaching_staff @reading ++ @participation ++ @dashboard ++ @management ++ @teaching
  @admin @dashboard ++ @management ++ ~w(bypass_enrollment bypass_onboarding bypass_gating
            preview_instructor_content read_instructor_content export_enrollments export_gradebook
            manage_payment transfer_enrollment read_curriculum administer_section bypass_research_consent
            preview_activity_bank review_student_attempt)a

  @grants %{
    # An active enrollment may not have context roles yet.
    enrolled: [:make_payment],
    facilitator: @reading ++ @dashboard,
    student: [:participate_as_student] ++ @reading ++ @participation,
    instructor: [:manage_lti_section] ++ @teaching_staff ++ @sync,
    content_developer: @teaching_staff,
    section_admin:
      [:bypass_enrollment, :manage_lti_section] ++
        @dashboard ++
        @management ++ @sync ++ [:approve_high_impact_roster_sync, :manage_failed_sync],
    content_admin: @admin,
    system_admin:
      @admin ++
        @sync ++
        [
          :delete_resource_attempt,
          :approve_high_impact_roster_sync,
          :manage_failed_sync
        ]
  }

  @doc "Returns the actions granted to a role."
  def actions(role), do: Map.get(@grants, role, [])

  @doc "Checks a single named operation without database access."
  def allows?(role, action), do: action in actions(role)
end
