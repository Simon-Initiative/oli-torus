defmodule Oli.Analytics.Datasets.RunnerRequest do
  @moduledoc false

  alias Oli.Analytics.Datasets.DatasetJob

  # Match the Dataset Runner job decoder and HTTP body limit.
  @max_id 9_223_372_036_854_775_807
  @max_ids 1000
  @max_sub_types 32
  @max_request_bytes 65_536

  @doc "Checks that an ID is positive and fits in a signed 64-bit integer."
  def valid_id?(id), do: is_integer(id) and id in 1..@max_id

  @doc "Builds and validates the typed Runner request from an authorized Torus export preset."
  def build(%DatasetJob{} = job, request_id, settings) do
    config = job.configuration

    request =
      %{
        "request_id" => request_id,
        "output_id" => job.job_id,
        "source_bucket" => settings.source_bucket,
        "results_bucket" => settings.results_bucket,
        "project_id" => job.project_id,
        "section_ids" => config.section_ids,
        "ignored_student_ids" => config.ignored_student_ids,
        "chunk_size" => min(config.chunk_size, settings.chunk_ceiling),
        "anonymize" => config.anonymize
      }
      |> put_format(job)

    with :ok <- validate_ids("section_ids", config.section_ids),
         :ok <- validate_ids("ignored_student_ids", config.ignored_student_ids),
         :ok <- validate_ids("page_ids", Map.get(request, "page_ids", [])),
         :ok <- validate_sub_types(Map.get(request, "sub_types", [])),
         :ok <- validate_size(request) do
      {:ok, request}
    end
  end

  defp put_format(request, %DatasetJob{job_type: :datashop}),
    do: Map.put(request, "format", "datashop")

  defp put_format(request, %DatasetJob{job_type: :custom, configuration: config}) do
    Map.merge(request, %{
      "format" => "csv",
      "event_type" => config.event_type,
      "sub_types" => config.event_sub_types,
      "page_ids" => config.page_ids,
      "exclude_fields" => config.excluded_fields
    })
  end

  defp validate_ids(field, ids) do
    case length(ids) <= @max_ids and Enum.all?(ids, &valid_id?/1) do
      true -> :ok
      false -> {:error, "Runner #{field} must contain at most #{@max_ids} valid IDs"}
    end
  end

  defp validate_sub_types(sub_types) do
    case length(sub_types) <= @max_sub_types do
      true -> :ok
      false -> {:error, "Runner requests allow at most #{@max_sub_types} event subtypes"}
    end
  end

  defp validate_size(request) do
    case Jason.encode(request) do
      {:ok, bytes} when byte_size(bytes) <= @max_request_bytes -> :ok
      _ -> {:error, "Runner request exceeds #{@max_request_bytes} bytes"}
    end
  end
end
