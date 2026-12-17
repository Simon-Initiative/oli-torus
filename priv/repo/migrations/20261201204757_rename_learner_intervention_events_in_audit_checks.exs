defmodule Oli.Repo.Migrations.RenameLearnerInterventionEventsInAuditChecks do
  @moduledoc """
  Replaces the event names in the two checks of `audit_log_events` that name learner
  intervention events: `audit_events_v2_learner_check`, which requires a section, resource, and
  affected user, and `audit_events_v2_progress_restore_check`, which requires a section and
  affected user.

  The learner intervention events were renamed before any of them was written: the score
  override records `learner_score_overridden`, manual scoring `manual_scoring_applied`, the
  stale attempt resolution `stale_attempt_resolved`, the submission on a learner's behalf
  `attempt_submitted_for_learner`, and the progress restoration `learner_progress_merged`.
  `manual_grade_changed`, `learner_regraded`, `learner_attempt_reset`, and
  `learner_progress_restored` left the catalog, so the checks no longer name them.

  This migration owns its SQL and calls no application module. No row uses the new names
  before `up/0`, and no row uses the removed names, so neither direction rejects existing
  rows. Adding a check validates every version 2 row of every partition. Each direction is
  one transaction.
  """

  use Ecto.Migration

  @learner_check "audit_events_v2_learner_check"
  @progress_check "audit_events_v2_progress_restore_check"

  @learner_events ~w(student_exception_created student_exception_updated
    student_exception_deleted resource_attempt_deleted learner_score_overridden
    manual_scoring_applied stale_attempt_resolved attempt_submitted_for_learner)

  @previous_learner_events ~w(student_exception_created student_exception_updated
    student_exception_deleted resource_attempt_deleted learner_attempt_reset
    manual_grade_changed learner_regraded)

  def up do
    replace_learner_check(@learner_events)
    replace_progress_check("learner_progress_merged")
  end

  def down do
    replace_progress_check("learner_progress_restored")
    replace_learner_check(@previous_learner_events)
  end

  defp replace_learner_check(events) do
    names = Enum.map_join(events, ", ", &"'#{&1}'")

    execute("ALTER TABLE audit_log_events DROP CONSTRAINT #{@learner_check}")

    execute("""
    ALTER TABLE audit_log_events ADD CONSTRAINT #{@learner_check} CHECK (schema_version = 1
      OR event_type NOT IN (#{names})
      OR COALESCE(section_id IS NOT NULL AND resource_id IS NOT NULL
        AND affected_user_id IS NOT NULL, false))
    """)
  end

  defp replace_progress_check(event) do
    execute("ALTER TABLE audit_log_events DROP CONSTRAINT #{@progress_check}")

    execute("""
    ALTER TABLE audit_log_events ADD CONSTRAINT #{@progress_check} CHECK (schema_version = 1
      OR event_type <> '#{event}'
      OR COALESCE(section_id IS NOT NULL AND affected_user_id IS NOT NULL, false))
    """)
  end
end
