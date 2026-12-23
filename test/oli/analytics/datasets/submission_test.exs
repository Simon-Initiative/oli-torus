Mox.defmock(Oli.Test.DatasetRunnerStorageHTTP, for: ExAws.Request.HttpClient)

defmodule Oli.Analytics.Datasets.SubmissionTest do
  use Oli.DataCase

  import Mox
  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.SystemRole
  alias Oli.Analytics.Datasets
  alias Oli.Analytics.Datasets.DatasetJob
  alias Oli.Delivery.Sections
  alias Oli.Test.MockHTTP

  setup :verify_on_exit!

  setup do
    previous = Application.fetch_env!(:oli, :dataset_generation)
    storage_config = Application.get_env(:ex_aws, :s3, [])

    on_exit(fn ->
      Application.put_env(:oli, :dataset_generation, previous)
      Application.put_env(:ex_aws, :s3, storage_config)
    end)

    Application.put_env(
      :ex_aws,
      :s3,
      Keyword.put(storage_config, :http_client, Oli.Test.DatasetRunnerStorageHTTP)
    )

    configure(
      enabled: true,
      provider: :oli_dataset_runner,
      runner: %{
        api_url: "https://runner.example",
        api_token: "runner-test-token",
        source_bucket: "runner-source",
        results_bucket: "runner-results",
        chunk_ceiling: 750,
        s3_overrides: [
          scheme: "http://",
          host: "minio.internal",
          port: 9000,
          region: "us-east-1",
          access_key_id: "example-key",
          secret_access_key: "example-secret",
          security_token: nil,
          virtual_host: false
        ],
        download_overrides: []
      }
    )

    :ok
  end

  test "stages all six presets and saves their matching Runner runs after submission" do
    {admin, project, section} = export_fixture(admin: true)
    survey = insert(:resource)

    section =
      section |> Ecto.Changeset.change(required_survey_resource_id: survey.id) |> Repo.update!()

    attempt_types = [
      "part_attempt_evaluated",
      "activity_attempt_evaluated",
      "page_attempt_evaluated"
    ]

    expected = [
      {:datashop, "datashop", 500, %{}},
      {:attempts_simple, "csv", 750,
       csv("attempt_evaluated", attempt_types, [], ["feedback", "response", "hints"])},
      {:attempts_extended, "csv", 750, csv("attempt_evaluated", attempt_types, [], [])},
      {:video, "csv", 750, csv("video", ["played", "paused", "seeked", "completed"], [], [])},
      {:page_viewed, "csv", 750, csv("page_viewed", ["page_viewed"], [], [])},
      {:required_survey, "csv", 750,
       csv("attempt_evaluated", ["part_attempt_evaluated"], [survey.id], ["feedback", "hints"])}
    ]

    for {preset, format, size, fields} <- expected do
      stub_successful_submission()

      assert {:ok, job} =
               Datasets.create_job_from_preset(preset, project.id, admin.id, [section.id])

      assert_receive {:staged, storage_path, lookup}
      assert_receive {:submitted, request, run_id}
      assert job.status == :queued
      assert is_nil(job.application_id)
      assert Repo.get!(DatasetJob, job.id).job_run_id == run_id
      assert storage_path == "/runner-results/contexts/#{job.job_id}.json"
      assert {:ok, _} = Ecto.UUID.cast(job.job_id)
      assert {:ok, _} = Ecto.UUID.cast(request["request_id"])
      refute request["request_id"] == job.job_id

      common = %{
        "request_id" => request["request_id"],
        "output_id" => job.job_id,
        "format" => format,
        "source_bucket" => "runner-source",
        "results_bucket" => "runner-results",
        "section_ids" => [section.id],
        "project_id" => project.id,
        "ignored_student_ids" => [],
        "anonymize" => true,
        "chunk_size" => size
      }

      assert request == Map.merge(common, fields)
      assert lookup["dataset_name"] =~ project.slug <> "-"

      assert lookup["sections"] ==
               %{"#{section.id}" => %{"title" => section.title, "slug" => section.slug}}

      refute Map.has_key?(lookup, "users")
    end
  end

  test "rejects disabled admission for both providers without reserving rows" do
    {author, project, section} = export_fixture()

    for provider <- [:aws_emr, :oli_dataset_runner] do
      configure(enabled: false, provider: provider)

      assert {:error, reason} =
               Datasets.create_job_from_preset(:datashop, project.id, author.id, [section.id])

      assert reason =~ "disabled"
    end

    refute Repo.exists?(DatasetJob)
  end

  test "revalidates author access, project status, section type and ownership, and the section cap" do
    {author, project, section} = export_fixture()
    unattached_author = insert(:author)
    other_section = insert(:section, type: :enrollable)
    template = insert(:section, type: :blueprint, base_project: project)

    assert {:error, "You do not have access to this project"} =
             Datasets.create_job_from_preset(:datashop, project.id, unattached_author.id, [
               section.id
             ])

    for sections <- [[], [-1], [section.id, other_section.id], [template.id]] do
      assert {:error, reason} =
               Datasets.create_job_from_preset(:datashop, project.id, author.id, sections)

      assert reason =~ "Select valid course sections"
    end

    sections = insert_list(6, :section, type: :enrollable, base_project: project)
    ids = Enum.map(sections, & &1.id)

    assert {:error, "Select at most 5 course sections"} =
             Datasets.create_job_from_preset(:datashop, project.id, author.id, ids)

    project |> Ecto.Changeset.change(status: :deleted) |> Repo.update!()

    assert {:error, "You do not have access to this project"} =
             Datasets.create_job_from_preset(:datashop, project.id, author.id, [section.id])

    refute Repo.exists?(DatasetJob)
  end

  test "required survey depends on the selected sections, even when another section has a survey" do
    {author, project, section} = export_fixture()
    survey = insert(:resource)

    insert(:section,
      type: :enrollable,
      base_project: project,
      required_survey_resource_id: survey.id
    )

    assert {:error, "Select a course section with a required survey"} =
             Datasets.create_job_from_preset(:required_survey, project.id, author.id, [section.id])

    refute Repo.exists?(DatasetJob)
  end

  test "only admins can include the eligible user map and extra recipients" do
    {author, project, section} = export_fixture()
    admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)

    student = enroll(section, false, :context_learner)
    opted_out = enroll(section, true, :context_learner)
    instructor = enroll(section, false, :context_instructor)

    assert {:error, "Only content admins can add notification recipients"} =
             Datasets.create_job_from_preset(:datashop, project.id, author.id, [section.id],
               notify_emails: ["valid@example.com"]
             )

    assert {:error, _} =
             Datasets.create_job_from_preset(:datashop, project.id, author.id, [section.id],
               anonymize: false
             )

    assert {:error, "Enter valid notification email addresses"} =
             Datasets.create_job_from_preset(:datashop, project.id, admin.id, [section.id],
               notify_emails: ["bad-address"]
             )

    stub_successful_submission()

    assert {:ok, _} =
             Datasets.create_job_from_preset(:datashop, project.id, author.id, [section.id])

    assert_receive {:staged, _, anonymous_lookup}
    refute Map.has_key?(anonymous_lookup, "users")
    assert_receive {:submitted, anonymous, _}
    assert anonymous["ignored_student_ids"] == Enum.sort([opted_out.id, instructor.id])

    assert {:error, "You already have an active dataset job for this project"} =
             Datasets.create_job_from_preset(:datashop, project.id, author.id, [section.id])

    stub_successful_submission()

    assert {:ok, identified} =
             Datasets.create_job_from_preset(:datashop, project.id, admin.id, [section.id],
               anonymize: false,
               notify_emails: [" Example@example.com ", "example@example.com", admin.email]
             )

    assert Repo.get!(DatasetJob, identified.id).notify_emails == ["Example@example.com"]
    assert_receive {:submitted, request, _}
    refute request["anonymize"]
    assert_receive {:staged, _, lookup}
    assert lookup["users"] == %{"#{student.id}" => %{"email" => student.email}}
  end

  @tag capture_log: true
  test "a lookup failure prevents Runner POST" do
    {author, project, section} = export_fixture()

    expect(Oli.Test.DatasetRunnerStorageHTTP, :request, fn :put, _, _, _, _ ->
      {:ok, %{status_code: 403, headers: [], body: ""}}
    end)

    assert {:error, "Could not stage the Dataset Runner lookup"} =
             Datasets.create_job_from_preset(:datashop, project.id, author.id, [section.id])

    assert %DatasetJob{status: :failed, job_run_id: nil} = Repo.one!(DatasetJob)
  end

  @tag capture_log: true
  test "an unconfirmed submission records an error and a new attempt stages fresh identities" do
    {author, project, section} = export_fixture()

    expect_staging()

    expect(MockHTTP, :post, fn _, body, _ ->
      send(self(), {:first_request, Jason.decode!(body)})
      {:error, %HTTPoison.Error{reason: :timeout}}
    end)

    assert {:error, "Could not confirm submission to Dataset Runner"} =
             Datasets.create_job_from_preset(:datashop, project.id, author.id, [section.id])

    assert_receive {:first_request, first}
    assert %DatasetJob{status: :failed, job_run_id: nil} = Repo.one!(DatasetJob)

    stub_successful_submission(200)

    assert {:ok, job} =
             Datasets.create_job_from_preset(:datashop, project.id, author.id, [section.id])

    assert_receive {:submitted, second, run_id}
    assert job.job_run_id == run_id
    refute first["output_id"] == second["output_id"]
    refute first["request_id"] == second["request_id"]
  end

  @tag capture_log: true
  test "a mismatched receipt cannot save another output's run ID" do
    {author, project, section} = export_fixture()
    expect_staging()

    expect(MockHTTP, :post, fn _, _, _ ->
      receipt = %{"id" => String.duplicate("a", 32), "output_id" => "other", "state" => "queued"}
      {:ok, %{status_code: 202, body: Jason.encode!(receipt)}}
    end)

    assert {:error, "Dataset Runner returned an invalid submission receipt"} =
             Datasets.create_job_from_preset(:datashop, project.id, author.id, [section.id])

    assert %DatasetJob{status: :failed, job_run_id: nil} = Repo.one!(DatasetJob)
  end

  test "a failed job insert after acceptance makes no second remote submission" do
    {author, project, section} = export_fixture()
    Repo.query!("ALTER TABLE dataset_jobs ADD CHECK (job_run_id IS NULL) NOT VALID")
    stub_successful_submission()

    assert_raise Ecto.ConstraintError, fn ->
      Datasets.create_job_from_preset(:datashop, project.id, author.id, [section.id])
    end

    assert_receive {:staged, _, _}
    assert_receive {:submitted, _, _}
  end

  defp stub_successful_submission(status \\ 202) do
    expect_staging()

    expect(MockHTTP, :post, fn "https://runner.example/jobs", body, headers ->
      assert {"authorization", "Bearer runner-test-token"} in headers
      request = Jason.decode!(body)
      path = "/runner-results/contexts/#{request["output_id"]}.json"
      assert_received {:staged, ^path, lookup}
      send(self(), {:staged, path, lookup})
      refute Repo.get_by(DatasetJob, job_id: request["output_id"])
      run_id = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
      send(self(), {:submitted, request, run_id})
      receipt = %{"id" => run_id, "output_id" => request["output_id"], "state" => "queued"}
      {:ok, %{status_code: status, body: Jason.encode!(receipt)}}
    end)
  end

  defp expect_staging do
    expect(Oli.Test.DatasetRunnerStorageHTTP, :request, fn :put, url, body, _headers, _opts ->
      assert %URI{host: "minio.internal", port: 9000, path: path} = URI.parse(url)
      refute Repo.get_by(DatasetJob, job_id: Path.basename(path, ".json"))
      send(self(), {:staged, path, Jason.decode!(body)})
      {:ok, %{status_code: 200, headers: [], body: ""}}
    end)
  end

  defp configure(overrides) do
    config = Application.fetch_env!(:oli, :dataset_generation)
    Application.put_env(:oli, :dataset_generation, Keyword.merge(config, overrides))
  end

  defp export_fixture(opts \\ []) do
    role = if opts[:admin], do: :content_admin, else: :author
    author = insert(:author, system_role_id: SystemRole.role_id()[role])
    project = insert(:project, authors: [author])
    section = insert(:section, type: :enrollable, base_project: project)
    {author, project, section}
  end

  defp enroll(section, opt_out, role) do
    user = insert(:user, research_opt_out: opt_out)
    Sections.enroll(user.id, section.id, [ContextRoles.get_role(role)])
    user
  end

  defp csv(event_type, sub_types, page_ids, exclude_fields) do
    %{
      "event_type" => event_type,
      "sub_types" => sub_types,
      "page_ids" => page_ids,
      "exclude_fields" => exclude_fields
    }
  end
end
