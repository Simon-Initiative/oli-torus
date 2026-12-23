defmodule Oli.Analytics.Datasets.Settings do
  @moduledoc "Deployment settings for dataset export admission, providers, and storage."

  @doc "Loads the admission flag and validates settings for the selected provider at startup."
  def load_from_env!(get_env \\ &System.get_env/1) do
    enabled = get_env.("DATASET_ENABLED") == "true"

    case get_env.("DATASET_PROVIDER") do
      provider when provider in [nil, "AWS_EMR"] ->
        [enabled: enabled, provider: :aws_emr, runner: nil]

      "OLI_DATASET_RUNNER" ->
        [enabled: enabled, provider: :oli_dataset_runner, runner: load_runner!(get_env)]

      _ ->
        raise ArgumentError, "DATASET_PROVIDER must be AWS_EMR or OLI_DATASET_RUNNER"
    end
  end

  @doc "Returns the execution provider selected for this deployment."
  def provider, do: Application.fetch_env!(:oli, :dataset_generation)[:provider]

  @doc "Returns validated Runner settings when that provider is selected."
  def runner, do: Application.fetch_env!(:oli, :dataset_generation)[:runner]

  @doc "Builds a path-style ExAws configuration for one Runner storage operation."
  def runner_s3_config(endpoint) when endpoint in [:storage, :download] do
    case runner() do
      nil ->
        {:error, "Runner storage requires DATASET_PROVIDER=OLI_DATASET_RUNNER"}

      %{s3_overrides: storage, download_overrides: download} ->
        overrides = if endpoint == :storage, do: storage, else: download
        # ExAws signs the session-token header whenever the key is present.
        {:ok, :s3 |> ExAws.Config.new(overrides) |> Map.delete(:security_token)}
    end
  end

  def emr_application_name do
    Application.get_env(:oli, :dataset_generation)[:emr_application_name]
  end

  def execution_role do
    Application.get_env(:oli, :dataset_generation)[:execution_role]
  end

  def entry_point do
    Application.get_env(:oli, :dataset_generation)[:entry_point]
  end

  def log_uri do
    Application.get_env(:oli, :dataset_generation)[:log_uri]
  end

  def source_bucket do
    Application.get_env(:oli, :dataset_generation)[:source_bucket]
  end

  def context_bucket do
    Application.get_env(:oli, :dataset_generation)[:context_bucket]
  end

  def spark_submit_parameters do
    Application.get_env(:oli, :dataset_generation)[:spark_submit_parameters]
  end

  def region() do
    ExAws.Config.new(:s3).region
  end

  @doc "Returns whether this deployment admits new exports."
  def enabled? do
    Application.fetch_env!(:oli, :dataset_generation)[:enabled] == true
  end

  defp load_runner!(get_env) do
    storage_endpoint = endpoint!(get_env, "DATASET_RUNNER_S3_ENDPOINT", path: false)

    download_endpoint =
      endpoint!(get_env, "DATASET_RUNNER_DOWNLOAD_ENDPOINT", https: true, path: false)

    manifest_endpoint =
      case get_env.("DATASET_RUNNER_MANIFEST_ENDPOINT") do
        nil -> nil
        _ -> endpoint!(get_env, "DATASET_RUNNER_MANIFEST_ENDPOINT", path: false)
      end

    credentials = [
      region: required!(get_env, "DATASET_RUNNER_S3_REGION", ~r/\A[A-Za-z0-9_-]+\z/),
      access_key_id: required!(get_env, "DATASET_RUNNER_S3_ACCESS_KEY_ID", ~r/\A[!-~]+\z/),
      secret_access_key:
        required!(get_env, "DATASET_RUNNER_S3_SECRET_ACCESS_KEY", ~r/\A[!-~]+\z/),
      security_token: nil,
      virtual_host: false,
      debug_requests: false
    ]

    %{
      api_url: runner_api_url!(get_env),
      api_token:
        required!(
          get_env,
          "DATASET_RUNNER_API_TOKEN",
          ~r/\A[!-~]{32,256}\z/,
          "must contain 32–256 printable non-whitespace ASCII characters"
        ),
      source_bucket: bucket!(get_env, "DATASET_RUNNER_SOURCE_BUCKET"),
      results_bucket: bucket!(get_env, "DATASET_RUNNER_RESULTS_BUCKET"),
      chunk_ceiling: chunk_ceiling!(get_env),
      manifest_endpoint: manifest_endpoint,
      s3_overrides: endpoint_overrides(storage_endpoint) ++ credentials,
      download_overrides: endpoint_overrides(download_endpoint) ++ credentials
    }
  end

  defp runner_api_url!(get_env) do
    url = endpoint!(get_env, "DATASET_RUNNER_API_URL")
    %URI{scheme: scheme, host: host} = URI.parse(url)

    # Control Plane encrypts traffic to workload.gvc.cpln.local through its service mesh.
    if scheme == "https" or Regex.match?(~r/\A[a-z0-9-]+\.[a-z0-9-]+\.cpln\.local\z/i, host) do
      url
    else
      raise ArgumentError,
            "DATASET_RUNNER_API_URL must use HTTPS or a Control Plane internal mutual-TLS endpoint"
    end
  end

  defp endpoint_overrides(endpoint) do
    uri = URI.parse(endpoint)
    [scheme: uri.scheme <> "://", host: uri.host, port: uri.port]
  end

  defp endpoint!(get_env, key, opts \\ []) do
    schemes = if opts[:https], do: ["https"], else: ["http", "https"]

    with value when is_binary(value) <- get_env.(key),
         {:ok, %URI{scheme: scheme, host: host, port: port} = uri} <- URI.new(value),
         true <- scheme in schemes and is_binary(host) and host != "" and port in 1..65_535,
         %URI{userinfo: nil, query: nil, fragment: nil} <- uri,
         true <- Keyword.get(opts, :path, true) or uri.path in [nil, "/"] do
      String.trim_trailing(value, "/")
    else
      _ ->
        details = if opts[:path] == false, do: " and no path prefix", else: ""

        raise ArgumentError,
              "#{key} must be a #{Enum.join(schemes, " or ")} URL with a host#{details} and without credentials, query, or fragment"
    end
  end

  defp bucket!(get_env, key) do
    required!(get_env, key, ~r/\A(?!.*-\.)[a-z0-9](?:[a-z0-9-]|\.(?=[a-z0-9])){1,61}[a-z0-9]\z/)
  end

  defp chunk_ceiling!(get_env) do
    with value when is_binary(value) <- get_env.("DATASET_RUNNER_CHUNK_CEILING"),
         {ceiling, ""} when ceiling > 0 <- Integer.parse(value) do
      ceiling
    else
      _ -> raise ArgumentError, "DATASET_RUNNER_CHUNK_CEILING must be a positive integer"
    end
  end

  defp required!(
         get_env,
         key,
         pattern,
         message \\ "must be set to a valid value for OLI_DATASET_RUNNER"
       ) do
    with value when is_binary(value) <- get_env.(key), true <- Regex.match?(pattern, value) do
      value
    else
      _ -> raise ArgumentError, "#{key} #{message}"
    end
  end
end
