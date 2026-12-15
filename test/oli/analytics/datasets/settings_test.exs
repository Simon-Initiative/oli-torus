defmodule Oli.Analytics.Datasets.SettingsTest do
  use ExUnit.Case, async: false

  alias Oli.Analytics.Datasets
  alias Oli.Analytics.Datasets.{JobConfig, Settings}

  @runner_env %{
    "DATASET_PROVIDER" => "OLI_DATASET_RUNNER",
    "DATASET_RUNNER_API_URL" => "https://runner.internal/",
    "DATASET_RUNNER_API_TOKEN" => String.duplicate("runner-token", 3),
    "DATASET_RUNNER_SOURCE_BUCKET" => "xapi-source",
    "DATASET_RUNNER_RESULTS_BUCKET" => "private-results",
    "DATASET_RUNNER_CHUNK_CEILING" => "5000",
    "DATASET_RUNNER_S3_ENDPOINT" => "http://minio.internal:9000",
    "DATASET_RUNNER_S3_REGION" => "test-region",
    "DATASET_RUNNER_S3_ACCESS_KEY_ID" => "minio-key",
    "DATASET_RUNNER_S3_SECRET_ACCESS_KEY" => "minio-secret",
    "DATASET_RUNNER_DOWNLOAD_ENDPOINT" => "https://datasets.example.com"
  }

  setup do
    previous = Application.fetch_env!(:oli, :dataset_generation)
    on_exit(fn -> Application.put_env(:oli, :dataset_generation, previous) end)
    %{previous: previous}
  end

  test "defaults to disabled AWS EMR with the existing AWS bucket settings", %{previous: defaults} do
    configure(%{}, defaults)

    assert Settings.provider() == :aws_emr
    refute Settings.enabled?()
    assert Settings.runner() == nil

    assert Settings.context_bucket() ==
             System.get_env("EMR_DATASET_CONTEXT_BUCKET", "torus-datasets-prod")

    assert Settings.source_bucket() ==
             System.get_env("EMR_DATASET_SOURCE_BUCKET", "torus-xapi-prod")

    assert {:error, _} = Settings.runner_s3_config(:storage)
  end

  test "only the new flag opens admission for either selected provider", %{previous: defaults} do
    for env <- [%{"DATASET_PROVIDER" => "AWS_EMR"}, @runner_env] do
      configure(Map.put(env, "EMR_DATASET_ENABLED", "true"), defaults)
      refute Settings.enabled?()

      assert Datasets.create_job(:custom, 1, 1, %JobConfig{}) ==
               {:error, "Dataset submission is disabled (DATASET_ENABLED)"}

      configure(Map.put(env, "DATASET_ENABLED", "true"), defaults)
      assert Settings.enabled?()
    end
  end

  test "rejects missing Runner settings even while admission is disabled" do
    for key <- Map.keys(@runner_env) -- ["DATASET_PROVIDER"] do
      assert_raise ArgumentError, ~r/#{key}/, fn ->
        load(Map.delete(@runner_env, key))
      end
    end
  end

  test "rejects incompatible storage settings and invalid provider configuration" do
    for {key, value} <- [
          {"DATASET_PROVIDER", "RUNNER"},
          {"DATASET_RUNNER_API_TOKEN", "short-token"},
          {"DATASET_RUNNER_RESULTS_BUCKET", "s3://private-results"},
          {"DATASET_RUNNER_CHUNK_CEILING", "0"},
          {"DATASET_RUNNER_S3_ENDPOINT", "http://minio.internal:9000/other-results"},
          {"DATASET_RUNNER_DOWNLOAD_ENDPOINT", "http://datasets.example.com"},
          {"DATASET_RUNNER_MANIFEST_ENDPOINT", "https://internal.example.com?token=secret"}
        ] do
      error =
        assert_raise ArgumentError, ~r/#{key}/, fn -> load(Map.put(@runner_env, key, value)) end

      refute error.message =~ "token=secret"
    end
  end

  test "isolates path-style MinIO storage and browser signing from shared AWS settings", %{
    previous: defaults
  } do
    aws_config = Application.fetch_env(:ex_aws, :s3)

    on_exit(fn ->
      case aws_config do
        {:ok, config} -> Application.put_env(:ex_aws, :s3, config)
        :error -> Application.delete_env(:ex_aws, :s3)
      end
    end)

    Application.put_env(:ex_aws, :s3,
      host: "shared-aws.example.com",
      region: "us-west-2",
      access_key_id: "shared-key",
      secret_access_key: "shared-secret",
      security_token: "shared-aws-session",
      virtual_host: true,
      debug_requests: true
    )

    shared = ExAws.Config.new(:s3)
    configure(@runner_env, defaults)

    assert %{source_bucket: "xapi-source", results_bucket: bucket, chunk_ceiling: 5000} =
             Settings.runner()

    assert {:ok, storage} = Settings.runner_s3_config(:storage)
    assert storage.host == "minio.internal"
    assert storage.port == 9000
    assert storage.scheme == "http://"
    assert storage.region == "test-region"
    assert storage.access_key_id == "minio-key"
    refute storage.debug_requests
    refute storage.virtual_host
    refute Map.has_key?(storage, :security_token)

    assert {:ok, download} = Settings.runner_s3_config(:download)
    assert {:ok, url} = ExAws.S3.presigned_url(download, :get, bucket, "contexts/output.json", [])

    assert %URI{scheme: "https", host: "datasets.example.com", path: path, query: query} =
             URI.parse(url)

    assert path == "/private-results/contexts/output.json"
    params = URI.decode_query(query)
    assert params["X-Amz-Credential"] =~ "minio-key/"
    refute params["X-Amz-Security-Token"]
    assert ExAws.Config.new(:s3) == shared
  end

  test "requires HTTPS for the Runner API unless using Control Plane's internal service mesh" do
    endpoint = "http://dataset-runner.rw-rise-staging.cpln.local:8080"

    assert load(Map.put(@runner_env, "DATASET_RUNNER_API_URL", endpoint))[:runner].api_url ==
             endpoint

    for url <- ["http://runner.internal", "http://runner.staging.cpln.local.example.com"] do
      assert_raise ArgumentError, ~r/DATASET_RUNNER_API_URL must use HTTPS/, fn ->
        load(Map.put(@runner_env, "DATASET_RUNNER_API_URL", url))
      end
    end
  end

  defp load(env), do: Settings.load_from_env!(&Map.get(env, &1))

  defp configure(env, defaults) do
    Application.put_env(:oli, :dataset_generation, Keyword.merge(defaults, load(env)))
  end
end
