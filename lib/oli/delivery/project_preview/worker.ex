defmodule Oli.Delivery.ProjectPreview.Worker do
  @moduledoc """
  Brings a project's Full Course Preview section to the project's latest publication.

  Jobs identify only the project and a mode (`"ensure"` creates a missing section,
  `"sync"` only updates an existing one); the publication to apply is resolved when the
  job runs, so retries and out-of-order jobs are harmless. Jobs waiting or retrying for the
  same project and mode are deduplicated.
  """

  use Oban.Worker,
    queue: :updates,
    max_attempts: 3,
    unique: [
      keys: [:project_id, :mode],
      states: [:available, :scheduled, :retryable],
      period: :infinity
    ]

  alias Oli.Delivery.ProjectPreview

  @timeout_minutes 30

  @doc """
  Minutes a single run may take before Oban stops it.
  """
  @spec timeout_minutes() :: pos_integer()
  def timeout_minutes, do: @timeout_minutes

  @impl Oban.Worker
  def timeout(_job), do: :timer.minutes(@timeout_minutes)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_id" => project_id, "mode" => mode}}) do
    case ProjectPreview.bring_up_to_date(project_id, mode_from_arg(mode)) do
      {:ok, _outcome} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp mode_from_arg("ensure"), do: :ensure
  defp mode_from_arg("sync"), do: :sync
end
