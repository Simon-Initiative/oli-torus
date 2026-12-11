defmodule Oli.Analytics.Datasets.Runner do
  @moduledoc false

  alias Oli.Analytics.Datasets.{DatasetJob, Settings}

  @states %{
    "queued" => :queued,
    "running" => :running,
    "succeeded" => :success,
    "failed" => :failed
  }

  @doc "Submits a prepared export and returns the provider identity and initial state."
  def submit(%DatasetJob{} = job, request) do
    %{api_url: url, api_token: token} = Settings.runner()

    headers = [
      {"authorization", "Bearer " <> token},
      {"content-type", "application/json"}
    ]

    case Oli.HTTP.http().post(url <> "/jobs", Jason.encode!(request), headers) do
      {:ok, %{status_code: status, body: body}} when status in [200, 202] ->
        receipt(job, body)

      {:ok, %{status_code: status}} when status in [400, 401, 403, 409, 413] ->
        {:error, "Dataset Runner rejected the submission (HTTP #{status})"}

      _ ->
        {:error, "Could not confirm submission to Dataset Runner"}
    end
  end

  defp receipt(job, body) do
    with {:ok, %{"id" => id, "output_id" => output, "state" => state} = receipt} <-
           Jason.decode(body),
         true <- is_binary(id) and Regex.match?(~r/\A[0-9a-f]{32}\z/, id),
         true <- output == job.job_id,
         {:ok, status} <- Map.fetch(@states, state) do
      {:ok, %{job | job_run_id: id, status: status, finished_on: finish_time(status, receipt)}}
    else
      _ -> {:error, "Dataset Runner returned an invalid submission receipt"}
    end
  end

  defp finish_time(status, receipt) when status in [:success, :failed] do
    with timestamp when is_binary(timestamp) <- receipt["updated_at"],
         {:ok, datetime, _} <- DateTime.from_iso8601(timestamp) do
      DateTime.truncate(datetime, :second)
    else
      _ -> DateTime.utc_now(:second)
    end
  end

  defp finish_time(_status, _receipt), do: nil
end
