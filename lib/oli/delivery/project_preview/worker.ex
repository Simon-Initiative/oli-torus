defmodule Oli.Delivery.ProjectPreview.Worker do
  @moduledoc """
  Brings a project's Full Course Preview section to the project's latest publication.

  Jobs identify the project and a mode (`"ensure"` creates a missing section, `"sync"`
  only updates an existing one); the publication to apply is resolved when the job runs,
  so retries and out-of-order jobs are harmless. Waiting or retrying `ensure` jobs for the
  same project are deduplicated. A `sync` also carries the publication that enqueued it,
  so each Publish gets its own job. A job that finds another run for the project in
  progress snoozes instead of waiting, so it does not hold a slot in the shared queue.
  """

  use Oban.Worker,
    queue: :updates,
    max_attempts: 3,
    unique: [
      keys: [:project_id, :mode, :publication_id],
      states: [:available, :scheduled, :retryable],
      period: :infinity
    ]

  alias Oli.Delivery.ProjectPreview

  @timeout_minutes 30
  @snooze_seconds 30

  @doc """
  Minutes a single run may take before Oban stops it.
  """
  @spec timeout_minutes() :: pos_integer()
  def timeout_minutes, do: @timeout_minutes

  @impl Oban.Worker
  def timeout(_job), do: :timer.minutes(@timeout_minutes)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_id" => project_id, "mode" => mode}}) do
    with {:ok, mode} <- mode_from_arg(mode),
         {:ok, _outcome} <- ProjectPreview.bring_up_to_date(project_id, mode) do
      :ok
    else
      {:error, :locked} -> {:snooze, @snooze_seconds}
      {:cancel, reason} -> {:cancel, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp mode_from_arg("ensure"), do: {:ok, :ensure}
  defp mode_from_arg("sync"), do: {:ok, :sync}
  # Modes added later (for example by a newer node during a deploy) are not retried here.
  defp mode_from_arg(_mode), do: {:cancel, :unknown_mode}
end
