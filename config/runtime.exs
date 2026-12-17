# In this file, we load production configuration and secrets
# from environment variables at runtime
import Config

# The release shape is fixed when the artifact is compiled. Do not allow a
# mutable runtime environment variable to select a different configuration.
runtime_env = config_env()

moodle_roster_config =
  if runtime_env == :dev do
    path = Path.expand("../priv/ssl/moodle-local/roster-sync.json", __DIR__)

    case File.read(path) do
      {:ok, json} -> Jason.decode!(json)
      {:error, :enoent} -> %{}
      {:error, reason} -> raise File.Error, reason: reason, action: "read", path: path
    end
  else
    %{}
  end

roster_sync_scopes =
  case System.fetch_env("ROSTER_SYNC_SCOPES") do
    {:ok, json} -> Jason.decode!(json)
    :error -> Map.get(moodle_roster_config, "scopes", %{})
  end

config :oli, :roster_sync_scopes, roster_sync_scopes

config :oli, :analytics, Oli.Analytics.Config.load_from_env!()

get_env_as_string = fn key, default ->
  System.get_env(key, default)
  |> String.trim()
  |> String.downcase()
end

get_env_as_boolean = fn key, default ->
  System.get_env(key, default)
  |> String.downcase()
  |> String.trim()
  |> case do
    "true" -> true
    _ -> false
  end
end

config :oli, :supports_secure_delivery, get_env_as_boolean.("SUPPORTS_SECURE_DELIVERY", "false")

get_env_as_integer = fn key, default ->
  System.get_env(key, default)
  |> String.to_integer()
end

if runtime_env == :dev do
  case System.get_env("LTI_NRPS_LOCAL_ORIGIN", moodle_roster_config["origin"]) do
    nil ->
      :ok

    origin ->
      case URI.new(origin) do
        {:ok,
         %URI{
           scheme: "https",
           host: host,
           port: port,
           path: path,
           userinfo: nil,
           query: nil,
           fragment: nil
         }}
        when is_binary(host) and host != "" and port in 1..65_535 and path in [nil, "/"] ->
          config :oli, Oli.Lti.NRPS.Transport, %{
            local_origin: {host, port},
            ca_cert_path: Path.expand(System.fetch_env!("LTI_CA_CERT_PATH"))
          }

        _ ->
          raise "LTI_NRPS_LOCAL_ORIGIN must be an HTTPS origin"
      end
  end
end

# These capabilities are selected by the build, never by runtime flags. Keep
# secrets out of compile configuration so they can rotate without rebuilding.
if runtime_env == :playwright do
  required_token = fn name ->
    case System.get_env(name) do
      value when is_binary(value) and byte_size(value) > 0 -> value
      _ -> raise "#{name} must be set and nonempty for the Playwright environment"
    end
  end

  config :oli,
    playwright_scenario_token: required_token.("PLAYWRIGHT_SCENARIO_TOKEN"),
    playwright_captcha_token: required_token.("PLAYWRIGHT_CAPTCHA_TOKEN"),
    playwright_assets_bucket: System.get_env("PLAYWRIGHT_ASSETS_BUCKET")
end

# Read model overrides at release startup, including PROFICIENCY_CONFIDENCE_MIDPOINT
# (default 5.0), PROFICIENCY_CONFIDENCE_STEEPNESS (default 3.0), and the
# LKT_AOA_LOW_MEDIUM_CUTOFF / LKT_AOA_MEDIUM_HIGH_CUTOFF percentages (40 / 70).
{lkt_aoa_config, lkt_aoa_sources} = Oli.LearningModel.Config.load_from_env!()
Oli.LearningModel.Config.log_effective(lkt_aoa_config, lkt_aoa_sources)
config :oli, :lkt_aoa, Oli.LearningModel.Config.to_keyword(lkt_aoa_config)

# Resolve the xAPI actor account home page at runtime so releases can configure it
# without recompilation. XAPI_HOST_NAME may differ from the web endpoint hostname;
# otherwise use HOST and retain localhost for development/test environments where
# neither variable is present.
config :oli,
       :xapi_host_name,
       System.get_env("XAPI_HOST_NAME") || System.get_env("HOST") || "localhost"

# Appsignal client key is required for appsignal integration
config :appsignal, :client_key, System.get_env("APPSIGNAL_PUSH_API_KEY", nil)

# Configure runtime log level if LOG_LEVEL is set
case System.get_env("LOG_LEVEL", nil) do
  nil ->
    nil

  log_level ->
    config :logger, level: String.to_existing_atom(log_level)
end

# Admin-enabled global debug logging is automatically reverted after a timeout
config :oli,
       :debug_log_level_revert,
       Oli.RuntimeLogOverrides.DebugRevertConfig.from_env!()

if get_env_as_boolean.("APPSIGNAL_ENABLE_LOGGING", "false") do
  config :oli, :appsignal_logger_backend, group: "phoenix"
end

config :oli, :author_auth_providers,
  google:
    (case System.get_env("GOOGLE_CLIENT_ID") do
       nil ->
         nil

       client_id ->
         [
           client_id: client_id,
           client_secret: System.get_env("GOOGLE_CLIENT_SECRET"),
           strategy: Assent.Strategy.Google
         ]
     end),
  github:
    (case System.get_env("AUTHOR_GITHUB_CLIENT_ID") do
       nil ->
         nil

       client_id ->
         [
           client_id: client_id,
           client_secret: System.get_env("AUTHOR_GITHUB_CLIENT_SECRET"),
           strategy: Assent.Strategy.Github
         ]
     end)

config :oli, :user_auth_providers,
  google:
    (case System.get_env("GOOGLE_CLIENT_ID") do
       nil ->
         nil

       client_id ->
         [
           client_id: client_id,
           client_secret: System.get_env("GOOGLE_CLIENT_SECRET"),
           strategy: Assent.Strategy.Google
         ]
     end)

config :oli, :certificates,
  generate_pdf_lambda: System.get_env("CERTIFICATES_GENERATE_PDF_LAMBDA", "generate-certificate"),
  s3_pdf_bucket: System.get_env("CERTIFICATES_S3_PDF_URL", "torus-pdf-certificates")

inventory_manifest_bucket = System.get_env("CLICKHOUSE_INVENTORY_MANIFEST_BUCKET")
inventory_manifest_prefix = System.get_env("CLICKHOUSE_INVENTORY_MANIFEST_PREFIX")

default_inventory_chunk_size = 1000

inventory_chunk_size =
  case System.get_env("CLICKHOUSE_INVENTORY_BATCH_CHUNK_SIZE") do
    nil ->
      default_inventory_chunk_size

    value ->
      case Integer.parse(value) do
        {int, _} when int > 0 -> int
        _ -> default_inventory_chunk_size
      end
  end

inventory_max_simultaneous =
  case System.get_env("CLICKHOUSE_INVENTORY_MAX_SIMULTANEOUS_BATCHES") do
    nil ->
      nil

    value ->
      case Integer.parse(value) do
        {int, _} when int > 0 -> int
        _ -> nil
      end
  end

inventory_max_retries =
  case System.get_env("CLICKHOUSE_INVENTORY_MAX_BATCH_RETRIES") do
    nil ->
      nil

    value ->
      case Integer.parse(value) do
        {int, _} when int > 0 -> int
        _ -> nil
      end
  end

inventory_http_timeout_ms =
  case System.get_env("CLICKHOUSE_INVENTORY_HTTP_TIMEOUT_MS") do
    nil ->
      nil

    value ->
      case Integer.parse(value) do
        {int, _} when int > 0 -> int
        _ -> nil
      end
  end

inventory_http_recv_timeout_ms =
  case System.get_env("CLICKHOUSE_INVENTORY_HTTP_RECV_TIMEOUT_MS") do
    nil ->
      nil

    value ->
      case Integer.parse(value) do
        {int, _} when int > 0 -> int
        _ -> nil
      end
  end

inventory_manifest_host =
  case System.get_env("CLICKHOUSE_INVENTORY_MANIFEST_HOST") do
    nil ->
      nil

    value ->
      value
      |> String.trim()
      |> case do
        "" -> nil
        trimmed -> trimmed
      end
  end

inventory_manifest_scheme =
  case System.get_env("CLICKHOUSE_INVENTORY_MANIFEST_SCHEME") do
    nil ->
      nil

    value ->
      value
      |> String.trim()
      |> case do
        "" -> nil
        trimmed -> trimmed
      end
  end

inventory_manifest_port =
  case System.get_env("CLICKHOUSE_INVENTORY_MANIFEST_PORT") do
    nil ->
      nil

    value ->
      case Integer.parse(value) do
        {int, _} when int > 0 -> int
        _ -> nil
      end
  end

inventory_manifest_page_size =
  case System.get_env("CLICKHOUSE_INVENTORY_MANIFEST_PAGE_SIZE") do
    nil ->
      nil

    value ->
      case Integer.parse(value) do
        {int, _} when int > 0 -> int
        _ -> nil
      end
  end

inventory_manifest_access_key_id =
  case System.get_env("CLICKHOUSE_INVENTORY_MANIFEST_ACCESS_KEY_ID") do
    nil ->
      nil

    value ->
      value
      |> String.trim()
      |> case do
        "" -> nil
        trimmed -> trimmed
      end
  end

inventory_manifest_secret_access_key =
  case System.get_env("CLICKHOUSE_INVENTORY_MANIFEST_SECRET_ACCESS_KEY") do
    nil ->
      nil

    value ->
      value
      |> String.trim()
      |> case do
        "" -> nil
        trimmed -> trimmed
      end
  end

inventory_manifest_session_token =
  case System.get_env("CLICKHOUSE_INVENTORY_MANIFEST_SESSION_TOKEN") do
    nil ->
      nil

    value ->
      value
      |> String.trim()
      |> case do
        "" -> nil
        trimmed -> trimmed
      end
  end

inventory_overrides =
  [
    {:manifest_bucket, inventory_manifest_bucket},
    {:manifest_prefix, inventory_manifest_prefix},
    {:manifest_suffix, System.get_env("CLICKHOUSE_INVENTORY_MANIFEST_SUFFIX")},
    {:directory_time_suffix, System.get_env("CLICKHOUSE_INVENTORY_DIRECTORY_SUFFIX")},
    {:manifest_host, inventory_manifest_host},
    {:manifest_scheme, inventory_manifest_scheme},
    {:manifest_port, inventory_manifest_port},
    {:manifest_page_size, inventory_manifest_page_size},
    {:manifest_access_key_id, inventory_manifest_access_key_id},
    {:manifest_secret_access_key, inventory_manifest_secret_access_key},
    {:manifest_session_token, inventory_manifest_session_token},
    {:manifest_base_url, System.get_env("CLICKHOUSE_INVENTORY_MANIFEST_BASE_URL")},
    {:batch_chunk_size, inventory_chunk_size},
    {:max_simultaneous_batches, inventory_max_simultaneous},
    {:max_batch_retries, inventory_max_retries},
    {:http_timeout_ms, inventory_http_timeout_ms},
    {:http_recv_timeout_ms, inventory_http_recv_timeout_ms}
  ]
  |> Enum.reject(fn
    {_key, nil} -> true
    _ -> false
  end)

existing_inventory_config = Application.get_env(:oli, :clickhouse_inventory, [])

clickhouse_olap_enabled = get_env_as_boolean.("CLICKHOUSE_OLAP_ENABLED", "false")

config :oli, :clickhouse_olap_enabled?, clickhouse_olap_enabled

if clickhouse_olap_enabled do
  config :oli,
         :clickhouse_inventory,
         Keyword.merge(existing_inventory_config, inventory_overrides)

  # ClickHouse configuration for XAPI analytics
  config :oli, :clickhouse,
    host: System.get_env("CLICKHOUSE_HOST", "localhost"),
    http_port: String.to_integer(System.get_env("CLICKHOUSE_HTTP_PORT", "8123")),
    native_port: String.to_integer(System.get_env("CLICKHOUSE_NATIVE_PORT", "9000")),
    query_user: System.get_env("CLICKHOUSE_QUERY_USER"),
    query_password: System.get_env("CLICKHOUSE_QUERY_PASSWORD"),
    admin_user: System.get_env("CLICKHOUSE_ADMIN_USER"),
    admin_password: System.get_env("CLICKHOUSE_ADMIN_PASSWORD"),
    database: System.get_env("CLICKHOUSE_DATABASE", "default")
end

if runtime_env != :test do
  config :ex_aws, :s3,
    region: [{:system, "AWS_S3_REGION"}, {:system, "AWS_REGION"}, "us-east-1"],
    access_key_id: [{:system, "AWS_S3_ACCESS_KEY_ID"}, {:system, "AWS_ACCESS_KEY_ID"}],
    secret_access_key: [{:system, "AWS_S3_SECRET_ACCESS_KEY"}, {:system, "AWS_SECRET_ACCESS_KEY"}],
    scheme: System.get_env("AWS_S3_SCHEME", "https") <> "://",
    port: System.get_env("AWS_S3_PORT", "443") |> String.to_integer(),
    host: System.get_env("AWS_S3_HOST", "s3.amazonaws.com")
end

force_ssl_default = if runtime_env in [:prod, :preview, :playwright], do: "true", else: "false"
config :oli, :force_ssl_redirect?, get_env_as_boolean.("FORCE_SSL", force_ssl_default)

# Opt-in measurement only. See guides/deployment/transport-and-headers.md before
# configuring a reporting destination or promoting any directive to enforcement.
csp_report_only = System.get_env("CSP_REPORT_ONLY")

case csp_report_only do
  policy when is_binary(policy) ->
    case byte_size(policy) <= 4096 and not String.contains?(policy, ["\r", "\n", <<0>>]) do
      true -> :ok
      false -> raise "CSP_REPORT_ONLY must be a single header value of at most 4096 bytes"
    end

  nil ->
    :ok
end

config :oli, :csp_report_only, csp_report_only

config :oli,
       :author_email_verification_required,
       get_env_as_boolean.("AUTHOR_EMAIL_VERIFICATION_REQUIRED", "true")

config :oli,
       :user_email_verification_required,
       get_env_as_boolean.("USER_EMAIL_VERIFICATION_REQUIRED", "true")

config :oli, :vendor_property,
  billing_descriptor: System.get_env("VENDOR_PROPERTY_BILLING_DESCRIPTOR", "CARNEGIE MELLON UNI")

######################## Release-only configurations #########################
## Note: These configurations are applied in production, preview and Playwright releases.
###############################################################################
if runtime_env in [:prod, :preview, :playwright] do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  db_timeout =
    case get_env_as_string.("DB_TIMEOUT", "600000") do
      "infinity" -> :infinity
      val -> String.to_integer(val)
    end

  config :oli, Oli.Repo,
    url: database_url,
    ssl: get_env_as_boolean.("DB_SSL", "false"),
    database: System.get_env("DB_NAME", "oli"),
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    timeout: db_timeout,
    queue_target: String.to_integer(System.get_env("DB_QUEUE_TARGET") || "50"),
    queue_interval: String.to_integer(System.get_env("DB_QUEUE_INTERVAL") || "1000"),
    ownership_timeout: 600_000,
    socket_options: maybe_ipv6

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  live_view_salt =
    System.get_env("LIVE_VIEW_SALT") ||
      raise """
      environment variable LIVE_VIEW_SALT is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host =
    System.get_env("HOST") ||
      raise """
      environment variable HOST is missing.
      For example: host.example.com
      """

  s3_media_bucket_name =
    System.get_env("S3_MEDIA_BUCKET_NAME") ||
      raise """
      environment variable S3_MEDIA_BUCKET_NAME is missing.
      For example: torus-media
      """

  s3_xapi_bucket_name =
    System.get_env("S3_XAPI_BUCKET_NAME") ||
      raise """
      environment variable S3_XAPI_BUCKET_NAME is missing.
      For example: torus-xapi
      """

  if System.get_env("PAYMENT_PROVIDER") == "stripe" &&
       (!System.get_env("STRIPE_PUBLIC_SECRET") || !System.get_env("STRIPE_PRIVATE_SECRET")) do
    raise """
    Stripe payment provider not configured correctly. Both STRIPE_PUBLIC_SECRET
    and STRIPE_PRIVATE_SECRET values must be set.
    """
  end

  if System.get_env("PAYMENT_PROVIDER") == "cashnet" &&
       (!System.get_env("CASHNET_STORE") || !System.get_env("CASHNET_CHECKOUT_URL") ||
          !System.get_env("CASHNET_CLIENT") || !System.get_env("CASHNET_GL_NUMBER")) do
    raise """
    Cashnet payment provider not configured correctly. CASHNET_STORE, CASHNET_CHECKOUT_URL,
    CASHNET_CLIENT and CASHNET_GL_NUMBER values must be set.
    """
  end

  media_url =
    System.get_env("MEDIA_URL") ||
      raise """
      environment variable MEDIA_URL is missing.
      For example: your_s3_media_bucket_url.s3.amazonaws.com
      """

  cloak_vault_key =
    System.get_env("CLOAK_VAULT_KEY") ||
      raise """
      environment variable CLOAK_VAULT_KEY is missing.
      For example: HXCdm5z61eNgUpnXObJRv94k3JnKSrnfwppyb60nz6w=
      """

  # General OLI app config
  config :oli,
    logger_truncation_enabled: get_env_as_boolean.("LOGGER_TRUNCATION_ENABLED", "true"),
    logger_truncation_length: get_env_as_integer.("LOGGER_TRUNCATION_LENGTH", "5000"),
    instructor_dashboard_details: get_env_as_boolean.("INSTRUCTOR_DASHBOARD_DETAILS", "true"),
    depot_warmer_days_lookback: System.get_env("DEPOT_WARMER_DAYS_LOOKBACK", "5"),
    depot_warmer_max_number_of_entries: System.get_env("DEPOT_WARMER_MAX_NUMBER_OF_ENTRIES", "0"),
    s3_media_bucket_name: s3_media_bucket_name,
    s3_xapi_bucket_name: s3_xapi_bucket_name,
    media_url: media_url,
    email_from_name: System.get_env("EMAIL_FROM_NAME", "OLI Torus"),
    email_from_address: System.get_env("EMAIL_FROM_ADDRESS", "admin@example.edu"),
    email_errors_to_address: System.get_env("EMAIL_ERRORS_TO_ADDRESS"),
    email_return_path_address: System.get_env("EMAIL_RETURN_PATH_ADDRESS"),
    cashnet_email_fallback: System.get_env("CASHNET_EMAIL_FALLBACK"),
    slack_webhook_url: System.get_env("SLACK_WEBHOOK_URL"),
    load_testing_mode: get_env_as_boolean.("LOAD_TESTING_MODE", "false"),
    payment_provider: System.get_env("PAYMENT_PROVIDER", "none"),
    blackboard_application_client_id: System.get_env("BLACKBOARD_APPLICATION_CLIENT_ID"),
    branding: [
      name: System.get_env("BRANDING_NAME", "OLI Torus"),
      logo: System.get_env("BRANDING_LOGO", "/images/oli_torus_logo.png"),
      logo_dark:
        System.get_env(
          "BRANDING_LOGO_DARK",
          System.get_env("BRANDING_LOGO", "/images/oli_torus_logo_dark.png")
        ),
      favicons: System.get_env("BRANDING_FAVICONS_DIR", "/favicons")
    ],
    node_js_pool_size: String.to_integer(System.get_env("NODE_JS_POOL_SIZE", "2")),
    genai_hackney_pool_max_size:
      String.to_integer(System.get_env("GENAI_HACKNEY_POOL_MAX_SIZE", "1000")),
    genai_hackney_fast_pool_size:
      String.to_integer(System.get_env("GENAI_FAST_POOL_SIZE", "100")),
    genai_hackney_slow_pool_size:
      String.to_integer(System.get_env("GENAI_SLOW_POOL_SIZE", "100")),
    screen_idle_timeout_in_seconds:
      String.to_integer(System.get_env("SCREEN_IDLE_TIMEOUT_IN_SECONDS", "1800")),
    log_incomplete_requests: get_env_as_boolean.("LOG_INCOMPLETE_REQUESTS", "true")

  config :oli, :blob_storage,
    bucket_name: System.get_env("BLOB_STORAGE_BUCKET_NAME", "torus-blob-prod"),
    use_deprecated_api: get_env_as_boolean.("BLOB_STORAGE_USE_DEPRECATED_API", "true")

  config :oli, :dataset_generation,
    enabled: System.get_env("EMR_DATASET_ENABLED", "false") == "true",
    emr_aplication_name: System.get_env("EMR_DATASET_APPLICATION_NAME", "csv_job"),
    execution_role:
      System.get_env(
        "EMR_DATASET_EXECUTION_ROLE",
        "arn:aws:iam::123456789012:role/service-role/EMR_DefaultRole"
      ),
    entry_point: System.get_env("EMR_DATASET_ENTRY_POINT", "s3://analyticsjobs/job.py"),
    log_uri: System.get_env("EMR_DATASET_LOG_URI", "s3://analyticsjobs/logs"),
    source_bucket: System.get_env("EMR_DATASET_SOURCE_BUCKET", "torus-xapi-prod"),
    context_bucket: System.get_env("EMR_DATASET_CONTEXT_BUCKET", "torus-datasets-prod"),
    spark_submit_parameters:
      System.get_env(
        "EMR_DATASET_SPARK_SUBMIT_PARAMETERS",
        "--conf spark.archives=s3://analyticsjobs/dataset.zip#dataset --py-files s3://analyticsjobs/dataset.zip --conf spark.executor.memory=2G --conf spark.executor.cores=2"
      )

  config :oli, :xapi_upload_pipeline,
    batcher_concurrency: get_env_as_integer.("XAPI_BATCHER_CONCURRENCY", "20"),
    batch_size: get_env_as_integer.("XAPI_BATCH_SIZE", "50"),
    batch_timeout: get_env_as_integer.("XAPI_BATCH_TIMEOUT", "5000"),
    processor_concurrency: get_env_as_integer.("XAPI_PROCESSOR_CONCURRENCY", "2")

  default_description = """
  The Open Learning Initiative enables research and experimentation with all aspects of the learning experience.
  As a leader in higher education's innovation of online learning, we're a growing research and production project exploring effective approaches since the early 2000s.
  """

  config :oli, :vendor_property,
    knowledgebase_url: System.get_env("KNOWLEDGEBASE_URL", "#"),
    workspace_logo:
      System.get_env("VENDOR_PROPERTY_WORKSPACE_LOGO", "/branding/prod/oli_torus_icon.png"),
    product_full_name:
      System.get_env("VENDOR_PROPERTY_PRODUCT_FULL_NAME", "Open Learning Initiative"),
    product_short_name: System.get_env("VENDOR_PROPERTY_PRODUCT_SHORT_NAME", "OLI Torus"),
    product_description:
      System.get_env(
        "VENDOR_PROPERTY_PRODUCT_DESCRIPTION",
        default_description
      ),
    product_learn_more_link:
      System.get_env("VENDOR_PROPERTY_PRODUCT_LEARN_MORE_LINK", "https://oli.cmu.edu"),
    company_name: System.get_env("VENDOR_PROPERTY_COMPANY_NAME", "Carnegie Mellon University"),
    company_address:
      System.get_env(
        "VENDOR_PROPERTY_COMPANY_ADDRESS",
        "5000 Forbes Ave, Pittsburgh, PA 15213 US"
      ),
    support_email: System.get_env("VENDOR_PROPERTY_SUPPORT_EMAIL"),
    faq_url:
      System.get_env(
        "VENDOR_PROPERTY_FAQ_URL",
        "https://olihelp.zohodesk.com/portal/en/kb/articles/frqu"
      )

  # optional emerald cloudlab configuration
  config :oli,
    ecl_username: System.get_env("ECL_USERNAME", ""),
    ecl_password: System.get_env("ECL_PASSWORD", "")

  config :oli, :stripe_provider,
    public_secret: System.get_env("STRIPE_PUBLIC_SECRET"),
    private_secret: System.get_env("STRIPE_PRIVATE_SECRET")

  config :oli, :cashnet_provider,
    cashnet_store: System.get_env("CASHNET_STORE"),
    cashnet_checkout_url: System.get_env("CASHNET_CHECKOUT_URL"),
    cashnet_client: System.get_env("CASHNET_CLIENT"),
    cashnet_gl_number: System.get_env("CASHNET_GL_NUMBER")

  # Configure reCAPTCHA
  config :oli, :recaptcha,
    verify_url: "https://www.google.com/recaptcha/api/siteverify",
    timeout: 5000,
    site_key: System.get_env("RECAPTCHA_SITE_KEY"),
    secret: System.get_env("RECAPTCHA_PRIVATE_KEY")

  rule_evaluator_provider =
    case System.get_env("RULE_EVALUATOR_PROVIDER") do
      nil -> Oli.Delivery.Attempts.ActivityLifecycle.NodeEvaluator
      provider -> Module.concat([Oli, Delivery, Attempts, ActivityLifecycle, provider])
    end

  config :oli, :rule_evaluator,
    dispatcher: rule_evaluator_provider,
    aws_fn_name: System.get_env("EVAL_LAMBDA_FN_NAME", "rules"),
    aws_region: System.get_env("EVAL_LAMBDA_REGION", "us-east-1")

  variable_substitution_provider =
    case System.get_env("VARIABLE_SUBSTITUTION_PROVIDER") do
      nil -> Oli.Activities.Transformers.VariableSubstitution.RestImpl
      provider -> Module.concat([Oli, Activities, Transformers, VariableSubstitution, provider])
    end

  config :oli, :variable_substitution,
    dispatcher: variable_substitution_provider,
    aws_fn_name: System.get_env("VARIABLE_SUBSTITUTION_LAMBDA_FN_NAME", "eval"),
    aws_region: System.get_env("VARIABLE_SUBSTITUTION_LAMBDA_REGION", "us-east-1"),
    rest_endpoint_url:
      System.get_env("VARIABLE_SUBSTITUTION_REST_ENDPOINT_URL", "http://localhost:8000/sandbox")

  # Configure help
  # HELP_PROVIDER env var must be a string representing an existing provider module, such as "FreshdeskHelp"
  help_provider =
    case System.get_env("HELP_PROVIDER") do
      nil -> Oli.Help.Providers.FreshdeskHelp
      provider -> Module.concat([Oli, Help, Providers, provider])
    end

  config :oli, :help, dispatcher: help_provider

  # Configurable http/https protocol options for cowboy
  # https://ninenines.eu/docs/en/cowboy/2.5/manual/cowboy_http/
  http_max_header_name_length =
    System.get_env("HTTP_MAX_HEADER_NAME_LENGTH", "64") |> String.to_integer()

  http_max_header_value_length =
    System.get_env("HTTP_MAX_HEADER_VALUE_LENGTH", "4096") |> String.to_integer()

  http_max_headers = System.get_env("HTTP_MAX_HEADERS", "100") |> String.to_integer()

  if System.get_env("PHX_SERVER") do
    config :oli, OliWeb.Endpoint, server: true
  end

  config :oli, OliWeb.Endpoint,
    http: [
      :inet6,
      port: String.to_integer(System.get_env("HTTP_PORT", "80")),
      protocol_options: [
        max_header_name_length: http_max_header_name_length,
        max_header_value_length: http_max_header_value_length,
        max_headers: http_max_headers
      ]
    ],
    url: [
      scheme: System.get_env("SCHEME", "https"),
      host: host,
      port: String.to_integer(System.get_env("PORT", "443"))
    ],
    secret_key_base: secret_key_base,
    live_view: [signing_salt: live_view_salt]

  if System.get_env("SSL_CERT_PATH") && System.get_env("SSL_KEY_PATH") do
    config :oli, OliWeb.Endpoint,
      https:
        OliWeb.TransportSecurity.https_options() ++
          [
            port: String.to_integer(System.get_env("HTTPS_PORT", "443")),
            otp_app: :oli,
            keyfile: System.fetch_env!("SSL_KEY_PATH"),
            certfile: System.fetch_env!("SSL_CERT_PATH"),
            protocol_options: [
              max_header_name_length: http_max_header_name_length,
              max_header_value_length: http_max_header_value_length,
              max_headers: http_max_headers
            ]
          ]
  end

  truncate =
    System.get_env("LOGGER_TRUNCATE", "8192")
    |> String.downcase()
    |> case do
      "infinity" ->
        :infinity

      val ->
        String.to_integer(val)
    end

  config :logger, truncate: truncate

  # Configure Privacy Policies link
  config :oli, :privacy_policies,
    url: System.get_env("PRIVACY_POLICIES_URL", "https://www.cmu.edu/legal/privacy-notice.html")

  # Configure footer text and links
  config :oli, :footer,
    text: System.get_env("FOOTER_TEXT", ""),
    link_1_location: System.get_env("FOOTER_LINK_1_LOCATION", ""),
    link_1_text: System.get_env("FOOTER_LINK_1_TEXT", ""),
    link_2_location: System.get_env("FOOTER_LINK_2_LOCATION", ""),
    link_2_text: System.get_env("FOOTER_LINK_2_TEXT", "")

  # Configure if age verification checkbox appears on learner account creation
  config :oli, :age_verification, is_enabled: System.get_env("IS_AGE_VERIFICATION_ENABLED", "")

  # Configure libcluster for horizontal scaling
  # Take into account that different strategies could use different config options
  config :libcluster,
    topologies: [
      oli:
        case System.get_env("LIBCLUSTER_STRATEGY", "Cluster.Strategy.Gossip") do
          "ClusterEC2.Strategy.Tags" = ec2_strategy ->
            [
              strategy: Module.concat([ec2_strategy]),
              config: [
                ec2_tagname: System.get_env("LIBCLUSTER_EC2_STRATEGY_TAG_NAME", ""),
                ec2_tagvalue: System.get_env("LIBCLUSTER_EC2_STRATEGY_TAG_VALUE", ""),
                app_prefix: System.get_env("LIBCLUSTER_EC2_STRATEGY_APP_PREFIX", "oli")
              ]
            ]

          strategy ->
            [
              strategy: Module.concat([strategy])
            ]
        end
    ]

  config :oli, :datashop,
    cache_limit: String.to_integer(System.get_env("DATASHOP_CACHE_LIMIT", "200"))

  config :oli, :student_sign_in,
    background_color: System.get_env("STUDENT_SIGNIN_BACKGROUND_COLOR", "#FF82E4")

  # Lambda ETL configuration for XAPI analytics
  config :oli, :xapi_lambda_etl,
    function_name: System.get_env("XAPI_LAMBDA_FUNCTION_NAME", "xapi-etl-processor"),
    aws_region: System.get_env("AWS_REGION", "us-east-1")

  # Configure xAPI upload pipeline based on ETL mode
  xapi_etl_mode = System.get_env("XAPI_ETL_MODE", "s3")

  uploader_module =
    case xapi_etl_mode do
      "file" -> Oli.Analytics.XAPI.FileUploader
      "clickhouse" -> Oli.Analytics.XAPI.ClickHouseUploader
      # Default S3 uploader
      _ -> Oli.Analytics.XAPI.S3Uploader
    end

  config :oli, :xapi_upload_pipeline,
    producer_module: Oli.Analytics.XAPI.QueueProducer,
    uploader_module: uploader_module

  config :oli, Oban,
    repo: Oli.Repo,
    plugins: [
      Oban.Plugins.Pruner,
      {
        Oban.Plugins.Cron,
        crontab: [
          {"*/5 * * * *", Oli.Delivery.RosterSync.Maintenance},
          {"*/2 * * * *", OliWeb.DatasetStatusPoller, queue: :default},
          {"0 8 1 * *", Oli.Auditing.PartitionMaintenanceWorker, queue: :default},
          {"*/30 * * * *", Oli.Lti.KeysetRefreshWorker,
           args: %{refresh_all: true}, queue: :default}
        ]
      }
    ],
    queues: [
      roster_sync: 2,
      default: String.to_integer(System.get_env("OBAN_QUEUE_SIZE_DEFAULT", "10")),
      snapshots: get_env_as_integer.("OBAN_QUEUE_SIZE_SNAPSHOTS", "4"),
      s3_uploader: String.to_integer(System.get_env("OBAN_QUEUE_SIZE_S3UPLOADER", "20")),
      selections: String.to_integer(System.get_env("OBAN_QUEUE_SIZE_SELECTIONS", "20")),
      updates: String.to_integer(System.get_env("OBAN_QUEUE_SIZE_UPDATES", "2")),
      grades: String.to_integer(System.get_env("OBAN_QUEUE_SIZE_GRADES", "30")),
      auto_submit: String.to_integer(System.get_env("OBAN_QUEUE_SIZE_AUTOSUBMIT", "3")),
      analytics_export: String.to_integer(System.get_env("OBAN_QUEUE_SIZE_ANALYTICS", "1")),
      clickhouse_backfill:
        String.to_integer(System.get_env("OBAN_QUEUE_SIZE_CLICKHOUSE_BACKFILL", "1")),
      clickhouse_inventory:
        String.to_integer(System.get_env("OBAN_QUEUE_SIZE_CLICKHOUSE_INVENTORY", "1")),
      clickhouse_inventory_batches:
        String.to_integer(System.get_env("OBAN_QUEUE_SIZE_CLICKHOUSE_INVENTORY_BATCHES", "2")),
      datashop_export: String.to_integer(System.get_env("OBAN_QUEUE_SIZE_DATASHOP", "1")),
      project_export: String.to_integer(System.get_env("OBAN_QUEUE_SIZE_PROJECT_EXPORT", "3")),
      objectives: String.to_integer(System.get_env("OBAN_QUEUE_SIZE_OBJECTIVES", "3")),
      mailer: String.to_integer(System.get_env("OBAN_QUEUE_SIZE_MAILER", "10")),
      certificate_eligibility:
        String.to_integer(System.get_env("OBAN_QUEUE_SIZE_CERTIFICATE_ELIGIBILITY", "10")),
      automation_teardown:
        String.to_integer(System.get_env("OBAN_QUEUE_SIZE_AUTOMATION_TEARDOWN", "1"))
    ]

  config :oli, Oli.Vault,
    json_library: Jason,
    ciphers: [
      default: {Cloak.Ciphers.AES.GCM, tag: "AES.GCM.V1", key: Base.decode64!(cloak_vault_key)}
    ]
end

# Independent Provider probes determine availability; request outcomes never mutate it.
genai_positive_env = fn name, default ->
  case Integer.parse(System.get_env(name, default)) do
    {value, ""} when value > 0 -> value
    _ -> raise "#{name} must be a positive integer"
  end
end

genai_boolean_env = fn name, default ->
  case System.get_env(name, default)
       |> String.trim()
       |> String.downcase() do
    value when value in ["false", "0", "off", "no"] -> false
    value when value in ["true", "1", "on", "yes"] -> true
    _ -> raise "#{name} must be a boolean"
  end
end

config :oli,
       :genai_routing_primary_only,
       genai_boolean_env.("GENAI_ROUTING_PRIMARY_ONLY", "false")

config :oli, :genai_health,
  enabled: genai_boolean_env.("GENAI_HEALTH_CHECKS_ENABLED", "true"),
  probe_interval_ms: genai_positive_env.("GENAI_PROBE_INTERVAL_MS", "180000"),
  probe_failure_interval_ms: genai_positive_env.("GENAI_PROBE_FAILURE_INTERVAL_MS", "30000"),
  probe_deadline_ms: genai_positive_env.("GENAI_PROBE_DEADLINE_MS", "10000"),
  failure_threshold: genai_positive_env.("GENAI_PROBE_FAILURE_THRESHOLD", "3"),
  recovery_threshold: genai_positive_env.("GENAI_PROBE_RECOVERY_THRESHOLD", "2"),
  max_probes: genai_positive_env.("GENAI_MAX_CONCURRENT_PROBES", "4")
