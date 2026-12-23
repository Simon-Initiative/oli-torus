Mox.defmock(Oli.Test.DatasetArtifactStorageHTTP, for: ExAws.Request.HttpClient)

defmodule OliWeb.Workspaces.CourseAuthor.DatasetDetailsLiveTest do
  use OliWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Mox
  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Oli.Accounts.SystemRole
  alias Oli.Analytics.Datasets
  alias Oli.Analytics.Datasets.{DatasetJob, JobConfig, Settings}
  alias Oli.Authoring.Authors.AuthorProject
  alias Oli.Repo
  alias Oli.Test.DatasetArtifactStorageHTTP

  @bucket "runner-results"
  @manifest_endpoint "http://exporter.example:9000"
  @download_endpoint "https://downloads.example:9443"

  setup :set_mox_global
  setup :verify_on_exit!

  setup %{conn: conn} do
    previous = Application.fetch_env!(:oli, :dataset_generation)
    s3 = Application.fetch_env!(:ex_aws, :s3)

    on_exit(fn ->
      Application.put_env(:oli, :dataset_generation, previous)
      Application.put_env(:ex_aws, :s3, s3)
    end)

    Application.put_env(
      :ex_aws,
      :s3,
      Keyword.put(s3, :http_client, DatasetArtifactStorageHTTP)
    )

    env = %{
      "DATASET_PROVIDER" => "OLI_DATASET_RUNNER",
      "DATASET_RUNNER_API_URL" => "https://runner.example",
      "DATASET_RUNNER_API_TOKEN" => String.duplicate("t", 32),
      "DATASET_RUNNER_SOURCE_BUCKET" => "runner-source",
      "DATASET_RUNNER_RESULTS_BUCKET" => @bucket,
      "DATASET_RUNNER_CHUNK_CEILING" => "500",
      "DATASET_RUNNER_S3_ENDPOINT" => "http://minio.internal:9000",
      "DATASET_RUNNER_S3_REGION" => "us-east-1",
      "DATASET_RUNNER_S3_ACCESS_KEY_ID" => "runner-test-key",
      "DATASET_RUNNER_S3_SECRET_ACCESS_KEY" => "runner-test-secret",
      "DATASET_RUNNER_MANIFEST_ENDPOINT" => @manifest_endpoint,
      "DATASET_RUNNER_DOWNLOAD_ENDPOINT" => @download_endpoint
    }

    Application.put_env(
      :oli,
      :dataset_generation,
      Keyword.merge(previous, Settings.load_from_env!(&env[&1]))
    )

    author = insert(:author)
    project = insert(:project, authors: [author])

    job =
      Repo.insert!(%DatasetJob{
        project_id: project.id,
        initiated_by_id: author.id,
        job_id: Ecto.UUID.generate(),
        job_run_id: String.duplicate("a", 32),
        configuration: %JobConfig{event_type: "video"},
        status: :success
      })

    %{conn: log_in_author(conn, author), author: author, project: project, job: job}
  end

  test "signs only the requested Runner file and renews its link on demand", ctx do
    job = ctx.job

    chunks = [
      "#{@manifest_endpoint}/#{@bucket}/#{job.job_id}/chunk_0.csv",
      "https://#{@bucket}.s3.us-east-1.amazonaws.com/#{job.job_id}/chunk_1.csv"
    ]

    body = Jason.encode!(manifest(job, chunks))
    size = byte_size(body)

    expect_manifest(
      job,
      storage_response(body, 206, [{"Content-Range", "bytes 0-#{size - 1}/#{size}"}])
    )

    {:ok, view, _} = live(ctx.conn, details_path(ctx.project, job))
    html = render_async(view)
    assert html =~ "2 files total"
    refute html =~ @manifest_endpoint

    refute html =~ "X-Amz-Signature"

    forged = render_click(view, "generate_download", %{"file" => "../foreign/chunk_0.csv"})
    refute forged =~ "X-Amz-Signature"

    html = generate_link(view, "chunk_0.csv")
    first = assert_link(html, "chunk_0.csv", "#{job.job_id}/chunk_0.csv")
    assert html =~ ~s(aria-label="Generate new link for chunk_0.csv")
    assert has_element?(view, "[role=status]", "Download link for chunk_0.csv is ready.")
    refute has_element?(view, "a", "chunk_1.csv")
    refute has_element?(view, "a", "#{job.job_id}.json")

    assert_link(generate_link(view, "chunk_1.csv"), "chunk_1.csv", "#{job.job_id}/chunk_1.csv")

    assert_link(
      generate_link(view, "#{job.job_id}.json"),
      "#{job.job_id}.json",
      "contexts/#{job.job_id}.json"
    )

    # SigV4 uses whole seconds for the signing timestamp.
    Process.sleep(1050)

    renewed =
      assert_link(generate_link(view, "chunk_0.csv"), "chunk_0.csv", "#{job.job_id}/chunk_0.csv")

    assert renewed["X-Amz-Date"] > first["X-Amz-Date"]
    refute renewed["X-Amz-Signature"] == first["X-Amz-Signature"]

    expect_manifest(job, storage_response(body))
    {:ok, reloaded, _} = live(ctx.conn, details_path(ctx.project, job))
    refute render_async(reloaded) =~ "X-Amz-Signature"
  end

  test "signs Datashop XML and renders valid empty manifests", ctx do
    job = ctx.job |> Ecto.Changeset.change(job_type: :datashop) |> Repo.update!()
    xml = "#{@manifest_endpoint}/#{@bucket}/#{job.job_id}/chunk_0.xml"

    expect_manifest(job, storage_response(Jason.encode!(manifest(job, [xml], "datashop"))))
    {:ok, view, _} = live(ctx.conn, details_path(ctx.project, job))
    assert render_async(view) =~ "1 file total"
    refute render(view) =~ "X-Amz-Signature"
    assert_link(generate_link(view, "chunk_0.xml"), "chunk_0.xml", "#{job.job_id}/chunk_0.xml")

    expect_manifest(job, storage_response(Jason.encode!(manifest(job, [], "datashop"))))
    {:ok, view, _} = live(ctx.conn, details_path(ctx.project, job))
    assert render_async(view) =~ "No files were generated by this job."
  end

  @tag capture_log: true
  test "rejects malformed, oversized, incomplete, or unavailable manifests", %{job: job} do
    prefix = "#{@manifest_endpoint}/#{@bucket}/#{job.job_id}"
    valid_chunk = "#{prefix}/chunk_0.csv"

    cases = [
      {storage_response("{"), :invalid_manifest},
      {storage_response(String.duplicate(" ", 2 * 1024 * 1024 + 1)), :manifest_too_large},
      {storage_response("{}", 206, [{"content-range", "bytes 0-1/42"}]), :incomplete_manifest},
      {storage_response("private-payload", 404), :manifest_unavailable},
      {storage_response(Jason.encode!(manifest(job, List.duplicate(valid_chunk, 4097)))),
       :invalid_manifest}
    ]

    for {storage_response, error} <- cases do
      expect_manifest(job, storage_response)
      assert {:error, ^error} = Datasets.fetch_result_files(job)
    end
  end

  @tag capture_log: true
  test "rejects foreign or malformed chunk references and mismatched manifest context", %{
    job: job
  } do
    prefix = "#{@manifest_endpoint}/#{@bucket}/#{job.job_id}"
    valid = "#{prefix}/chunk_0.csv"

    for chunk <- [
          "https://other.example/#{@bucket}/#{job.job_id}/chunk_0.csv",
          "#{@manifest_endpoint}/foreign-bucket/#{job.job_id}/chunk_0.csv",
          "#{@manifest_endpoint}/#{@bucket}/other-output/chunk_0.csv",
          "#{prefix}/%63hunk_0.csv",
          "#{prefix}/chunk_1.csv",
          "#{prefix}/chunk_0.xml",
          "#{valid}?key=query",
          123
        ] do
      expect_manifest(job, storage_response(Jason.encode!(manifest(job, [chunk]))))
      assert {:error, :invalid_chunk_reference} = Datasets.fetch_result_files(job)
    end

    for field <- ["job_id", "results_bucket_name", "action"] do
      body = manifest(job, [valid]) |> put_in(["context", field], "mismatch") |> Jason.encode!()
      expect_manifest(job, storage_response(body))
      assert {:error, :invalid_manifest} = Datasets.fetch_result_files(job)
    end
  end

  test "keeps lookup access when results are unavailable and logs only a bounded error", ctx do
    job = ctx.job

    log =
      capture_log(fn ->
        expect_manifest(job, storage_response("private-payload", 404))
        {:ok, view, _} = live(ctx.conn, details_path(ctx.project, job))
        html = render_async(view)

        assert html =~ "Please try again later."

        assert has_element?(
                 view,
                 "[role=alert]",
                 "A problem occurred while fetching the job results."
               )

        assert_link(
          generate_link(view, "#{job.job_id}.json"),
          "#{job.job_id}.json",
          "contexts/#{job.job_id}.json"
        )
      end)

    assert log =~ "job #{job.id} (oli_dataset_runner, manifest): manifest_unavailable"
    refute log =~ "private-payload"
    refute log =~ "X-Amz-Signature"
    refute log =~ "runner-test-secret"
  end

  test "offers the lookup for active jobs with a receipt and hides it when submission failed",
       ctx do
    running = ctx.job |> Ecto.Changeset.change(status: :running) |> Repo.update!()
    {:ok, view, html} = live(ctx.conn, details_path(ctx.project, running))
    refute html =~ "Fetching the job results..."
    refute html =~ "X-Amz-Signature"

    assert_link(
      generate_link(view, "#{running.job_id}.json"),
      "#{running.job_id}.json",
      "contexts/#{running.job_id}.json"
    )

    failed =
      running |> Ecto.Changeset.change(status: :failed, job_run_id: nil) |> Repo.update!()

    {:ok, _, html} = live(ctx.conn, details_path(ctx.project, failed))
    assert html =~ "The lookup file is unavailable."
    refute html =~ "X-Amz-Signature"
  end

  test "denies access across projects before requesting artifacts", ctx do
    other_project = insert(:project, authors: [ctx.author])

    assert {:error, {:redirect, %{to: "/not_found"}}} =
             live(ctx.conn, details_path(other_project, ctx.job))

    unauthorized = log_in_author(build_conn(), insert(:author))

    assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} =
             live(unauthorized, details_path(ctx.project, ctx.job))
  end

  test "restricts non-anonymized Runner artifacts to current content admins", ctx do
    job =
      ctx.job
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.put_embed(
        :configuration,
        Ecto.Changeset.change(ctx.job.configuration, anonymize: false)
      )
      |> Repo.update!()

    filename = "#{job.job_id}.json"
    path = details_path(ctx.project, job)

    refute Datasets.can_download_artifacts?(Repo.get!(DatasetJob, job.id), ctx.author)
    {:ok, restricted, _} = live(ctx.conn, path)

    assert has_element?(
             restricted,
             "p",
             "A content administrator can download this non-anonymized export."
           )

    refute has_element?(restricted, "button[phx-click=generate_download]")

    refute render_click(restricted, "generate_download", %{"file" => filename}) =~
             "X-Amz-Signature"

    admin =
      ctx.author
      |> Ecto.Changeset.change(system_role_id: SystemRole.role_id()[:content_admin])
      |> Repo.update!()

    chunk = "#{@manifest_endpoint}/#{@bucket}/#{job.job_id}/chunk_0.csv"
    expect_manifest(job, storage_response(Jason.encode!(manifest(job, [chunk]))))

    {:ok, view, _} = live(log_in_author(build_conn(), admin), path)
    render_async(view)
    assert_link(generate_link(view, filename), filename, "contexts/#{filename}")

    admin
    |> Ecto.Changeset.change(system_role_id: ctx.author.system_role_id)
    |> Repo.update!()

    generate_link(view, filename)
    assert_redirect(view, ~p"/workspaces/course_author")
  end

  test "denies renewal after a collaborator loses project access", ctx do
    job = ctx.job |> Ecto.Changeset.change(status: :running) |> Repo.update!()
    {:ok, view, _} = live(ctx.conn, details_path(ctx.project, job))

    filename = "#{job.job_id}.json"
    assert_link(generate_link(view, filename), filename, "contexts/#{filename}")

    AuthorProject
    |> Repo.get_by!(author_id: ctx.author.id, project_id: ctx.project.id)
    |> Repo.delete!()

    generate_link(view, filename)
    assert_redirect(view, ~p"/workspaces/course_author")
  end

  @tag capture_log: true
  test "keeps older jobs visible when the configured provider changes", ctx do
    settings = Application.fetch_env!(:oli, :dataset_generation)

    Application.put_env(
      :oli,
      :dataset_generation,
      Keyword.merge(settings, provider: :aws_emr, runner: nil)
    )

    {:ok, view, _} = live(ctx.conn, details_path(ctx.project, ctx.job))
    html = render_async(view)
    assert html =~ "<strong>Status:</strong> success"
    assert html =~ "The lookup file is unavailable."
    assert html =~ "Please try again later."
    refute html =~ "X-Amz-Signature"
  end

  test "serves existing EMR result URLs and unsigned lookups from the EMR bucket", ctx do
    job =
      ctx.job
      |> Ecto.Changeset.change(application_id: "emr-app", job_id: "legacy-output")
      |> Repo.update!()

    bucket = Settings.context_bucket()
    url = "https://#{bucket}.s3.us-east-1.amazonaws.com/#{job.job_id}/chunk_0.csv"

    expect(DatasetArtifactStorageHTTP, :request, fn :get, request_url, "", _headers, _opts ->
      assert URI.parse(request_url).path == "/#{bucket}/#{job.job_id}/manifest.json"
      storage_response(Jason.encode!(%{"chunks" => [url]}))
    end)

    {:ok, view, _} = live(ctx.conn, details_path(ctx.project, job))
    html = render_async(view)
    assert html =~ ~s(href="#{url}">chunk_0.csv</a>)
    assert html =~ ~s(href="https://s3.amazonaws.com/#{bucket}/contexts/#{job.job_id}.json")
    refute html =~ "X-Amz-Signature"
    refute html =~ "Generate link"
  end

  defp generate_link(view, filename) do
    view |> element(~s(button[phx-value-file="#{filename}"])) |> render_click()
  end

  defp details_path(project, job),
    do: ~p"/workspaces/course_author/#{project.slug}/datasets/details/#{job.id}"

  defp manifest(job, chunks, action \\ "video") do
    %{
      "context" => %{"job_id" => job.job_id, "results_bucket_name" => @bucket, "action" => action},
      "chunks" => chunks
    }
  end

  defp storage_response(body, status \\ 200, headers \\ []) do
    {:ok, %{status_code: status, headers: headers, body: body}}
  end

  defp expect_manifest(job, result) do
    expect(DatasetArtifactStorageHTTP, :request, fn :get, url, "", headers, opts ->
      assert url == "http://minio.internal:9000/#{@bucket}/#{job.job_id}/manifest.json"
      assert {"range", "bytes=0-2097152"} in headers
      assert opts[:max_body] == 2_097_153
      assert opts[:follow_redirect] == false
      result
    end)
  end

  defp assert_link(html, filename, key) do
    assert [{_tag, attrs, [^filename]}] =
             html
             |> Floki.parse_fragment!()
             |> Floki.find("a")
             |> Enum.filter(fn
               {_, _, [^filename]} -> true
               _ -> false
             end)

    url = attrs |> List.keyfind("href", 0) |> elem(1) |> URI.parse()
    assert url.scheme == "https"
    assert url.host == "downloads.example"
    assert url.port == 9443
    assert url.path == "/#{@bucket}/#{key}"

    query = URI.decode_query(url.query)
    assert query["X-Amz-Algorithm"] == "AWS4-HMAC-SHA256"
    assert query["X-Amz-Expires"] == "900"
    assert query["X-Amz-Credential"] =~ "runner-test-key/"
    assert query["X-Amz-SignedHeaders"] == "host"
    assert byte_size(query["X-Amz-Signature"]) == 64
    query
  end
end
