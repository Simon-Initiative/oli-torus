defmodule OliWeb.DatasetStatusPoller do
  require Logger

  use Oban.Worker,
    queue: :default,
    max_attempts: 2,
    unique: [period: 300, states: [:available, :scheduled, :executing, :retryable]]

  alias OliWeb.Router.Helpers, as: Routes
  alias Oli.Analytics.Datasets

  @impl Oban.Worker
  def perform(%Oban.Job{} = _job) do
    Logger.info("Dataset status polling initiated")

    case Datasets.update_job_statuses() do
      {:ok, to_notify} ->
        Logger.info(
          "Dataset polling update_job_statuses complete: #{Enum.count(to_notify)} jobs updated"
        )

        # Notify users of terminal state changes
        Enum.filter(to_notify, fn {_id, status} -> Datasets.is_terminal_state?(status) end)
        |> Datasets.send_notification_emails(fn project_slug, job_database_id ->
          Routes.live_url(
            OliWeb.Endpoint,
            OliWeb.Workspaces.CourseAuthor.DatasetDetailsLive,
            project_slug,
            job_database_id
          )
        end)

      {:error, _} ->
        Logger.error("Could not update dataset job statuses")
        :retry
    end
  end
end
