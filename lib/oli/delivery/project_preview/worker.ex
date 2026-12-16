defmodule Oli.Delivery.ProjectPreview.Worker do
  @moduledoc """
  Brings a project's Full Course Preview section to the project's latest publication.

  An `"ensure"` creates a missing section. Each `"sync"` targets its own publication
  and a `"reset"` targets the failed section the author requested to replace. A job
  whose target is superseded leaves the current preview alone. A job that finds another
  run for the project in progress snoozes without holding a slot in the shared queue.
  """

  use Oban.Worker,
    queue: :updates,
    max_attempts: 3,
    unique: [
      keys: [:project_id, :mode, :publication_id, :section_id],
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
  def perform(%Oban.Job{args: %{"project_id" => project_id} = args}) do
    with {:ok, mode} <- mode_from_args(args),
         {:ok, _outcome} <- ProjectPreview.bring_up_to_date(project_id, mode) do
      :ok
    else
      {:error, :locked} -> {:snooze, @snooze_seconds}
      {:cancel, reason} -> {:cancel, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp mode_from_args(%{"mode" => "ensure"}), do: {:ok, :create}

  defp mode_from_args(%{"mode" => "sync", "publication_id" => id}) when is_integer(id),
    do: {:ok, {:sync, id}}

  defp mode_from_args(%{"mode" => "reset", "section_id" => id}) when is_integer(id),
    do: {:ok, {:reset, id}}

  # Modes added later (for example by a newer node during a deploy) are not retried here.
  defp mode_from_args(_args), do: {:cancel, :unknown_mode}
end
