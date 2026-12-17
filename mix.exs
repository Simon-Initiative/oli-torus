defmodule Oli.MixProject do
  use Mix.Project

  @app :oli
  @gleam_app "oli"
  @gleam_erlang_build_root "gleam/build/dev/erlang"
  @gleam_runtime_erl_path "#{@gleam_erlang_build_root}/#{@gleam_app}/_mix_runtime_erl"

  def project do
    [
      app: @app,
      version: "0.37.0",
      elixir: "~> 1.19",
      elixirc_paths: elixirc_paths(Mix.env()),
      elixirc_options: elixirc_options(Mix.env()),
      compilers: [:boundary, :phoenix_live_view, :gleam, :gleam_runtime] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader],
      archives: [mix_gleam: "~> 0.6"],
      erlc_paths: [
        @gleam_runtime_erl_path
      ],
      erlc_include_path: "#{@gleam_erlang_build_root}/#{@gleam_app}/include",
      prune_code_paths: false,
      start_permanent: Mix.env() in [:prod, :preview, :playwright],
      aliases: aliases(),
      deps: deps(),
      test_coverage: [tool: ExCoveralls],
      test_ignore_filters: [
        ~r{^test/config/},
        ~r{^test/scenarios/.+(?:_hooks|/hooks)\.ex$},
        "test/run_single_scenario.exs"
      ],

      # Docs
      name: "OLI Torus",
      source_url: "https://github.com/Simon-Initiative/oli-torus",
      homepage_url: "http://oli.cmu.edu",
      docs: docs(),
      releases: [
        oli: [
          include_executables_for: [:unix],
          strip_beams: false,
          steps: [:assemble, &remove_non_preview_seed/1, &remove_stale_gleam_release_build/1]
        ]
      ],
      default_release: :oli
    ]
  end

  def cli do
    [
      preferred_envs: [
        test: :test,
        "test.ecto.reset": :test,
        scenarios: :test,
        "scenarios.nightly": :test,
        "scenarios.coverage": :test,
        coveralls: :test,
        "coveralls.detail": :test,
        "coveralls.post": :test,
        "coveralls.html": :test,
        "coveralls.xml": :test
      ]
    ]
  end

  defp docs do
    [
      main: "developer",
      assets: "doc_assets",
      logo: "assets/static/branding/dev/oli_torus_icon.png",
      extra_section: "GUIDES",
      extras: extras(),
      groups_for_extras: groups_for_extras(),
      filter_modules: "ThisModuleDoesNotExist"
    ]
  end

  defp extras do
    [
      "guides/starting/end-user.md",
      "guides/starting/developer.md",
      "guides/starting/self-hosted.md",
      "guides/process/client-coding.md",
      "guides/process/server-coding.md",
      "guides/process/pr-template.md",
      "guides/process/changelog-pr.md",
      "guides/process/coding-agents.md",
      "guides/process/development.md",
      "guides/process/deployment.md",
      "guides/process/building.md",
      "guides/process/testing.md",
      "guides/activities/overview.md",
      "guides/lti/implementing.md",
      "guides/lti/config.md",
      "guides/ingest/overview.md",
      "guides/ingest/media.md",
      "guides/upgrade/dev-env.md",
      "assets/typedocs/modules.md"
    ] ++ list_typedoc_files()
  end

  defp list_typedoc_files() do
    Path.wildcard("assets/typedocs/interfaces/*.md") ++
      Path.wildcard("assets/typedocs/enums/*.md") ++
      Path.wildcard("assets/typedocs/classes/*.md")
  end

  defp groups_for_extras do
    [
      "Getting started": ~r/guides\/starting\/.?/,
      Releases: ~r/guides\/releases\/.?/,
      Process: ~r/guides\/process\/.?/,
      "Activity SDK": ~r/guides\/activities\/.?/,
      "LTI 1.3": ~r/guides\/lti\/.?/,
      "Content ingestion": ~r/guides\/ingest\/.?/,
      "Upgrade integration": ~r/guides\/upgrade\/.?/,
      "Client Side API": ~r/assets\/typedocs\/modules.md/,
      Interfaces: ~r/assets\/typedocs\/interfaces\/.?/,
      Enums: ~r/assets\/typedocs\/enums\/.?/,
      Classes: ~r/assets\/typedocs\/classes\/.?/
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Oli.Application, []},
      extra_applications: [:logger, :crypto, :public_key, :runtime_tools, :os_mon]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:dev), do: ["lib", "seeding/lib"]
  defp elixirc_paths(:preview), do: ["lib", "seeding/lib"]
  defp elixirc_paths(:test), do: ["lib", "seeding/lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp elixirc_options(:dev), do: []
  defp elixirc_options(:test), do: []

  # defp elixirc_options(_), do: [warnings_as_errors: true]
  defp elixirc_options(_), do: []

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:anthropix, "~> 0.6"},
      {:anubis_mcp, "~> 0.14.1"},
      {:appsignal_phoenix, "~> 2.7"},
      {:assent, "~> 0.2.9"},
      {:base32_crockford, "~> 1.0.0"},
      {:bcrypt_elixir, "~> 3.0"},
      {:boundary, "~> 0.12.0", runtime: false},
      {:briefly, "~> 0.5.0"},
      {:broadway, "~> 1.0.7"},
      {:broadway_dashboard, "~> 0.4.0"},
      {:cachex, "~> 3.5"},
      # Minimum CA bundle with the eMudhra distrust update.
      {:castore, "~> 1.0.22"},
      {:cloak_ecto, "~> 1.2.0"},
      {:credo, "~> 1.6", only: [:dev, :test], runtime: false},
      {:csv, "~> 3.0.5"},
      {:decimal, "~> 2.0"},
      {:dialyxir, "~> 1.4", only: [:dev], runtime: true},
      {:earmark, "~> 1.4"},
      {:ecto_sql, "~> 3.10"},
      {:eflame, "~> 1.0"},
      {:ecto_psql_extras, "~> 0.2"},
      {:ex_aws, "~> 2.5"},
      {:ex_aws_s3, "~> 2.3"},
      {:ex_aws_lambda, "~> 2.0"},
      {:ex_cldr, "~> 2.42"},
      {:ex_cldr_plugs, "~> 1.3"},
      {:ex_cldr_calendars, "~> 1.26"},
      {:ex_cldr_dates_times, "~> 2.20"},
      {:jsv, "~> 0.27.0"},
      {:ex_machina, "~> 2.7.0", only: [:test]},
      {:ex_money, "~> 5.17"},
      {:ex_money_sql, "~> 1.7"},
      {:excoveralls, "~> 0.14.4", only: [:test]},
      {:ex_doc, "~> 0.28", only: :dev, runtime: false},
      {:floki, ">= 0.30.0"},
      {:gen_smtp, "~> 1.2"},
      {:gettext, "~> 0.11"},
      {:gleam_stdlib, "~> 1.0"},
      {:gleeunit, "~> 1.0", only: [:dev, :test], runtime: false},
      {:hackney, "~> 1.17"},
      {:html_entities, "~> 0.5.2"},
      {:html_sanitize_ex, "~> 1.4"},
      {:httpoison, "~> 2.0"},
      {:jason, "~> 1.3"},
      {:joken, "~> 2.2.0"},
      {:jose, "~> 1.10"},
      {:lazy_html, ">= 0.0.0", only: :test},
      {:lti_1p3, "~> 0.10"},
      {:lti_1p3_ecto_provider, "~> 0.10"},
      {:libcluster, "~> 3.3"},
      {:libcluster_ec2, "~> 0.6"},
      {:logger_backends, "~> 1.0"},
      {:mime, "~> 2.0"},
      {:mix_test_watch, "~> 1.0", only: :dev, runtime: false},
      {:monocle, "~> 0.0.1"},
      {:mox, "~> 0.5", only: [:test]},
      {:nimble_csv, "~> 1.1"},
      {:nimble_parsec, "~> 1.2"},
      {:nodejs, "~> 2.0"},
      {:mint, "~> 1.0"},
      {:oban, "~> 2.17.2"},
      {:open_api_spex, "~> 3.9"},
      {:openai, "~> 0.5.4"},
      {:pgvector, "~> 0.2.0"},
      {:phoenix, "~> 1.8"},
      {:phoenix_ecto, "~> 4.5"},
      {:phoenix_html, "~> 3.3"},
      {:phoenix_live_dashboard, "~> 0.8.4"},
      {:phoenix_live_react, "~> 0.4.0"},
      {:phoenix_live_reload, "~> 1.6.1", only: :dev},
      {:phoenix_live_view, "~> 1.1"},
      {:phoenix_pubsub, "~> 2.0"},
      {:phoenix_swoosh, "~> 1.2"},
      {:phoenix_view, "~> 2.0"},
      {:cowlib, "~> 2.16"},
      {:plug_cowboy, "~> 2.1"},
      {:poison, "~> 5.0"},
      {:postgrex, ">= 0.0.0"},
      {:react_phoenix, "~> 1.3"},
      {:certifi, "~> 2.7"},
      {:ssl_verify_fun, "~> 1.1"},
      {:swoosh, "~> 1.17"},
      {:premailex, "~> 0.3.0"},
      {:sched_ex, "~> 1.1"},
      {:shortuuid, "~> 2.1"},
      {:sweet_xml, "~> 0.7.1"},
      {:tailwind, "~> 0.2"},
      {:telemetry, "~> 1.2"},
      {:telemetry_poller, "~> 0.4"},
      {:telemetry_metrics, "~> 0.4"},
      {:tidewave, "~> 0.5", only: :dev},
      {:timex, "~> 3.5"},
      {:tzdata, "~> 1.1.2"},
      {:uuid, "~> 1.1"},
      {:xml_builder, "~> 2.3.0"},
      {:vega_lite, "~> 0.1.9"},
      {:odgn_json_pointer, "~> 3.0.1"},
      {:idna, "~> 6.1.1"},
      {:yaml_elixir, "~> 2.9"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to create, migrate and run the seeds file at once:
  #
  #     $ mix ecto.setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      "deps.get": ["deps.get", "gleam.deps.get"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],

      # resets the database
      "ecto.reset": ["ecto.drop", "ecto.setup"],

      # resets the database in the :test env
      "test.ecto.reset": ["ecto.reset"],

      # resets the database and runs the test suite
      test: [
        "ecto.drop --quiet",
        "ecto.create --quiet",
        "ecto.migrate --quiet",
        "run priv/repo/seeds.exs",
        "test"
      ],

      # runs the test suite and watches for changes
      "test.watch": ["test.watch --seed 0 --max-failures 1 --include pending --trace"],

      # deploy tailwind assets
      "assets.deploy": ["tailwind default --minify", "phx.digest"]
    ]
  end

  defp remove_stale_gleam_release_build(%Mix.Release{} = release) do
    release.path
    |> Path.join("gleam")
    |> File.rm_rf!()

    release
  end

  defp remove_non_preview_seed(%Mix.Release{} = release) do
    case Mix.env() do
      :preview -> :ok
      _ -> release.path |> Path.join("bin/seed") |> File.rm()
    end

    release
  end
end

defmodule Mix.Tasks.Compile.GleamRuntime do
  @moduledoc false

  use Mix.Task.Compiler

  @recursive true

  @gleam_app "oli"
  @gleam_erlang_build_root "gleam/build/dev/erlang"
  @project_artifacts "#{@gleam_erlang_build_root}/#{@gleam_app}/_gleam_artefacts"
  @runtime_erl_path "#{@gleam_erlang_build_root}/#{@gleam_app}/_mix_runtime_erl"

  # Gleam builds test modules into _gleam_artefacts, so Mix compiles from a
  # runtime-only staging directory instead of that whole generated tree.
  @runtime_dependency_modules %{
    "gleam_crypto" => ["gleam@crypto", "gleam_crypto_ffi"],
    "gleam_json" => ["gleam@json", "gleam_json_ffi"]
  }

  @impl true
  def run(_args) do
    case stage_runtime_sources!() do
      :changed -> {:ok, []}
      :noop -> {:noop, []}
    end
  end

  @impl true
  def clean do
    File.rm_rf!(@runtime_erl_path)
  end

  defp stage_runtime_sources! do
    runtime_sources = project_runtime_sources() ++ dependency_runtime_sources()

    missing_sources =
      Enum.reject(runtime_sources, fn {source, _target} -> File.regular?(source) end)

    if missing_sources != [] do
      missing =
        missing_sources
        |> Enum.map_join("\n", fn {source, _target} -> "  #{source}" end)

      Mix.raise("""
      Gleam Erlang runtime sources were not found:
      #{missing}

      Run `cd gleam && gleam build --target erlang` before compiling the Mix project.
      """)
    end

    File.mkdir_p!(@runtime_erl_path)

    target_paths =
      runtime_sources
      |> Enum.map(fn {_source, target} -> Path.join(@runtime_erl_path, target) end)
      |> MapSet.new()

    stale_paths =
      @runtime_erl_path
      |> Path.join("*.erl")
      |> Path.wildcard()
      |> Enum.reject(&MapSet.member?(target_paths, &1))

    Enum.each(stale_paths, &File.rm!/1)

    changed? = stale_paths != []

    changed? =
      Enum.reduce(runtime_sources, changed?, fn {source, target}, changed? ->
        target_path = Path.join(@runtime_erl_path, target)

        case same_file?(source, target_path) do
          true ->
            changed?

          false ->
            File.cp!(source, target_path)
            true
        end
      end)

    case changed? do
      true -> :changed
      false -> :noop
    end
  end

  defp same_file?(source, target) do
    File.regular?(target) and File.read!(source) == File.read!(target)
  end

  defp project_runtime_sources do
    "gleam/src/**/*.gleam"
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map(fn gleam_source ->
      module_name =
        gleam_source
        |> Path.relative_to("gleam/src")
        |> Path.rootname()
        |> Path.split()
        |> Enum.join("@")

      {Path.join(@project_artifacts, "#{module_name}.erl"), "#{module_name}.erl"}
    end)
  end

  defp dependency_runtime_sources do
    @runtime_dependency_modules
    |> Enum.sort_by(fn {package, _modules} -> package end)
    |> Enum.flat_map(fn {package, modules} ->
      Enum.map(modules, fn module ->
        source =
          Path.join([@gleam_erlang_build_root, package, "_gleam_artefacts", "#{module}.erl"])

        {source, "#{module}.erl"}
      end)
    end)
  end
end
