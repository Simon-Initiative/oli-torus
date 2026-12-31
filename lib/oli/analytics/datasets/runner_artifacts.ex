defmodule Oli.Analytics.Datasets.RunnerArtifacts do
  @moduledoc false

  alias ExAws.S3
  alias Oli.Analytics.Datasets.{DatasetJob, Settings}

  # Match the Dataset Runner manifest verifier.
  @max_bytes 2 * 1024 * 1024
  @max_chunks 4096
  @expires_in 15 * 60

  @doc "Fetches a successful Runner job's manifest and returns its validated result keys."
  def manifest_keys(%DatasetJob{job_id: output_id, status: :success} = job) do
    with %{results_bucket: bucket, manifest_endpoint: endpoint} <- Settings.runner(),
         {:ok, storage} <- Settings.runner_s3_config(:storage),
         {:ok, json} <- read_manifest(storage, bucket, output_id) do
      result_keys(json, job, bucket, endpoint)
    else
      nil -> {:error, :storage_unavailable}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Returns the lookup key when a saved run ID confirms staging and storage is configured."
  def lookup_key(%DatasetJob{job_id: output_id, job_run_id: run_id}) when is_binary(run_id) do
    if Settings.runner(), do: "contexts/#{output_id}.json"
  end

  def lookup_key(%DatasetJob{}), do: nil

  @doc "Signs a trusted Runner artifact key for 15 minutes."
  def sign_download(key) do
    with %{results_bucket: bucket} <- Settings.runner(),
         {:ok, signer} <- Settings.runner_s3_config(:download) do
      S3.presigned_url(signer, :get, bucket, key, expires_in: @expires_in)
    else
      nil -> {:error, :storage_unavailable}
      {:error, _reason} = error -> error
    end
  end

  defp read_manifest(storage, bucket, output_id) do
    # Request one extra byte to detect oversize objects. Cap the HTTP body as well.
    limits = [max_body: @max_bytes + 1, follow_redirect: false]
    storage = Map.update(storage, :http_opts, limits, &Keyword.merge(&1, limits))

    case bucket
         |> S3.get_object("#{output_id}/manifest.json", range: "bytes=0-#{@max_bytes}")
         |> ExAws.Operation.perform(storage) do
      {:ok, %{body: body}} when is_binary(body) and byte_size(body) > @max_bytes ->
        {:error, :manifest_too_large}

      {:ok, %{status_code: 200, body: body}} when is_binary(body) ->
        {:ok, body}

      {:ok, %{status_code: 206, body: body, headers: headers}}
      when is_binary(body) and byte_size(body) > 0 ->
        size = byte_size(body)
        full_range = "bytes 0-#{size - 1}/#{size}"

        if Enum.any?(headers, fn {name, value} ->
             String.downcase(name) == "content-range" and value == full_range
           end) do
          {:ok, body}
        else
          {:error, :incomplete_manifest}
        end

      _ ->
        {:error, :manifest_unavailable}
    end
  end

  defp result_keys(body, job, bucket, endpoint) do
    output_id = job.job_id
    {action, extension} = action_and_extension(job)

    with {:ok,
          %{
            "context" => %{
              "job_id" => ^output_id,
              "results_bucket_name" => ^bucket,
              "action" => ^action
            },
            "chunks" => chunks
          }}
         when is_list(chunks) and length(chunks) <= @max_chunks <- Jason.decode(body) do
      bases = ["https://#{bucket}.s3.us-east-1.amazonaws.com/"]
      bases = if endpoint, do: ["#{endpoint}/#{bucket}/" | bases], else: bases

      keys =
        chunks
        |> Enum.with_index()
        |> Enum.reduce_while([], fn {reference, index}, keys ->
          key = "#{output_id}/chunk_#{index}.#{extension}"

          if Enum.any?(bases, &(reference == &1 <> key)),
            do: {:cont, [key | keys]},
            else: {:halt, :invalid}
        end)

      case keys do
        :invalid -> {:error, :invalid_chunk_reference}
        keys -> {:ok, Enum.reverse(keys)}
      end
    else
      _ -> {:error, :invalid_manifest}
    end
  end

  defp action_and_extension(%DatasetJob{job_type: :datashop}), do: {"datashop", "xml"}
  defp action_and_extension(%DatasetJob{configuration: config}), do: {config.event_type, "csv"}
end
