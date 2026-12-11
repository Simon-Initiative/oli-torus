defmodule Oli.Repo.Migrations.AddDatasetJobSubmissionFields do
  use Ecto.Migration

  def up do
    alter table(:dataset_jobs) do
      add :request_id, :string
      add :submission_inputs, :map
      add :lookup_snapshot, :binary
      add :lookup_digest, :string
      add :context_staged_at, :utc_datetime
      add :submission_attempts, :integer, default: 0, null: false
      add :first_submission_attempt_at, :utc_datetime
      add :next_submission_attempt_at, :utc_datetime
      add :reconciliation_required_at, :utc_datetime
      add :submission_error, :string
    end
  end

  def down do
    alter table(:dataset_jobs) do
      remove :submission_error
      remove :reconciliation_required_at
      remove :next_submission_attempt_at
      remove :first_submission_attempt_at
      remove :submission_attempts
      remove :context_staged_at
      remove :lookup_digest
      remove :lookup_snapshot
      remove :submission_inputs
      remove :request_id
    end
  end
end
