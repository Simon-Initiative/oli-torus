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
    {jobs_url, headers} = connection()
    headers = [{"content-type", "application/json"} | headers]

    case Oli.HTTP.http().post(jobs_url, Jason.encode!(request), headers) do
      {:ok, %{status_code: status, body: body}} when status in [200, 202] ->
        case snapshot(job, body) do
          {:ok, snapshot} -> {:ok, snapshot}
          :error -> {:error, "Dataset Runner returned an invalid submission receipt"}
        end

      {:ok, %{status_code: status}} when status in [400, 401, 403, 409, 413] ->
        {:error, "Dataset Runner rejected the submission (HTTP #{status})"}

      _ ->
        {:error, "Could not confirm submission to Dataset Runner"}
    end
  end

  @doc "Fetches the current state and finish time of a submitted Runner job."
  def poll(%DatasetJob{job_run_id: run_id} = job) do
    {jobs_url, headers} = connection()

    with true <- valid_run_id?(run_id),
         {:ok, %{status_code: 200, body: body}} <-
           Oli.HTTP.http().get(jobs_url <> "/" <> run_id, headers) do
      case snapshot(job, body) do
        {:ok, %DatasetJob{job_run_id: ^run_id} = snapshot} -> {:ok, snapshot}
        _ -> {:error, :invalid_snapshot}
      end
    else
      false -> {:error, :invalid_run_id}
      _ -> {:error, :status_unavailable}
    end
  end

  defp connection do
    %{api_url: url, api_token: token} = Settings.runner()
    {url <> "/jobs", [{"authorization", "Bearer " <> token}]}
  end

  defp valid_run_id?(id), do: is_binary(id) and Regex.match?(~r/\A[0-9a-f]{32}\z/, id)

  defp snapshot(job, body) when is_binary(body) do
    with {:ok, %{"id" => id, "output_id" => output, "state" => state} = receipt} <-
           Jason.decode(body),
         true <- valid_run_id?(id),
         true <- output == job.job_id,
         {:ok, status} <- Map.fetch(@states, state) do
      {:ok, %{job | job_run_id: id, status: status, finished_on: finish_time(status, receipt)}}
    else
      _ -> :error
    end
  end

  defp snapshot(_job, _body), do: :error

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
