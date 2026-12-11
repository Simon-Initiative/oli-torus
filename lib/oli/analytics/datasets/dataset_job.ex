defmodule Oli.Analytics.Datasets.DatasetJob do
  use Ecto.Schema
  import Ecto.Changeset

  alias Oli.Analytics.Datasets.JobConfig

  @emr_statuses [
    :submitted,
    :pending,
    :scheduled,
    :running,
    :success,
    :failed,
    :cancelling,
    :cancelled,
    :queued
  ]

  schema "dataset_jobs" do
    belongs_to(:initiated_by, Oli.Accounts.Author)
    belongs_to(:project, Oli.Authoring.Course.Project)

    field(:application_id, :string)
    field(:job_id, :string)
    field(:job_run_id, :string)
    field(:job_type, Ecto.Enum, values: [:datashop, :custom], default: :custom)
    field(:output_type, Ecto.Enum, values: [:csv, :parquet], default: :csv)
    field(:notify_emails, {:array, :string}, default: [])

    # Historical jobs have no durable submission inputs. Retain the digest after clearing the bytes.
    field(:request_id, :string)
    field(:submission_inputs, :map, redact: true)
    field(:lookup_snapshot, :binary, redact: true, load_in_query: false)
    field(:lookup_digest, :string)
    field(:context_staged_at, :utc_datetime)
    field(:submission_attempts, :integer, default: 0)
    field(:first_submission_attempt_at, :utc_datetime)
    field(:next_submission_attempt_at, :utc_datetime)
    field(:reconciliation_required_at, :utc_datetime)
    field(:submission_error, :string)

    # Runtime status information
    field(:status, Ecto.Enum, values: @emr_statuses, default: :pending)
    field(:finished_on, :utc_datetime)

    # Embedded schema for job configuration
    embeds_one(:configuration, JobConfig, on_replace: :update)

    field(:project_title, :string, virtual: true)
    field(:project_slug, :string, virtual: true)
    field(:total_count, :integer, virtual: true)
    field(:initiator_email, :string, virtual: true)

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(dataset_job, attrs) do
    dataset_job
    |> cast(attrs, [
      :project_id,
      :initiated_by_id,
      :application_id,
      :job_id,
      :job_run_id,
      :request_id,
      :submission_inputs,
      :lookup_snapshot,
      :lookup_digest,
      :context_staged_at,
      :submission_attempts,
      :first_submission_attempt_at,
      :next_submission_attempt_at,
      :reconciliation_required_at,
      :submission_error,
      :job_type,
      :output_type,
      :notify_emails,
      :status,
      :finished_on
    ])
    |> cast_embed(:configuration, required: true)
    |> validate_required([
      :project_id,
      :initiated_by_id,
      :job_id,
      :job_type,
      :output_type
    ])
  end

  def statuses do
    @emr_statuses
  end
end
