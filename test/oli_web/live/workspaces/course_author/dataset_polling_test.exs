defmodule OliWeb.Workspaces.CourseAuthor.DatasetPollingTest do
  use OliWeb.ConnCase, async: false
  use Oban.Testing, repo: Oli.Repo

  import Ecto.Query
  import Mox
  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Oli.Analytics.Datasets.{DatasetJob, JobConfig}
  alias Oli.Mailer.SendEmailWorker
  alias Oli.Repo
  alias Oli.Test.MockHTTP
  alias OliWeb.DatasetStatusPoller

  @run_id "0123456789abcdef0123456789abcdef"
  @runner_url "https://runner.example/jobs"

  setup :verify_on_exit!

  setup do
    previous = Application.fetch_env!(:oli, :dataset_generation)
    on_exit(fn -> Application.put_env(:oli, :dataset_generation, previous) end)

    Application.put_env(
      :oli,
      :dataset_generation,
      Keyword.merge(previous,
        enabled: false,
        provider: :oli_dataset_runner,
        runner: %{api_url: "https://runner.example", api_token: "test-token"}
      )
    )

    author = insert(:author)
    project = insert(:project, authors: [author])

    job =
      Repo.insert!(%DatasetJob{
        project_id: project.id,
        initiated_by_id: author.id,
        job_id: Ecto.UUID.generate(),
        job_run_id: @run_id,
        configuration: %JobConfig{event_type: "datashop"},
        status: :queued,
        notify_emails: ["notify@example.com", "NOTIFY@example.com", author.email]
      })

    %{job: job, author: author, project: project}
  end

  test "polls while admission is disabled and shows status and finish time in history and details",
       %{
         conn: conn,
         job: job,
         author: author,
         project: project
       } do
    conn = log_in_author(conn, author)
    history_path = ~p"/workspaces/course_author/#{project.slug}/datasets"
    details_path = ~p"/workspaces/course_author/#{project.slug}/datasets/details/#{job.id}"

    {:ok, history, _} = live(conn, history_path)
    assert has_element?(history, "tbody td", "queued")

    expect_status(job, "running")
    assert :ok = poll()
    assert %{status: :running, finished_on: nil} = Repo.get!(DatasetJob, job.id)
    assert [] == all_enqueued(worker: SendEmailWorker)

    {:ok, _, html} = live(conn, details_path)
    assert html =~ "<strong>Status:</strong> running"

    expect_status(job, "failed", %{"updated_at" => "2026-12-11T19:25:40.250Z"})
    assert :ok = poll()

    assert %{status: :failed, finished_on: ~U[2026-12-11 19:25:40Z]} =
             Repo.get!(DatasetJob, job.id)

    {:ok, history, history_html} = live(conn, history_path)
    {:ok, _, details_html} = live(conn, details_path)
    assert has_element?(history, "tbody td", "failed")
    assert details_html =~ "<strong>Status:</strong> failed"

    for html <- [history_html, details_html] do
      assert html =~ "2026-12-11T19:25:40Z"
    end

    render_change(history, "filter_status", %{"filter_status" => "running"})
    refute has_element?(history, "tbody td", "failed")

    render_change(history, "filter_status", %{"filter_status" => "failed"})
    assert has_element?(history, "tbody td", "failed")

    emails = for oban_job <- all_enqueued(worker: SendEmailWorker), do: oban_job.args["email"]

    assert Enum.sort(for email <- emails, recipient <- email["to"], do: recipient["email"]) ==
             Enum.sort([author.email, "notify@example.com"])

    assert Enum.all?(emails, fn email ->
             email["subject"] == "Dataset job completion" and
               email["html_body"] =~ details_path
           end)

    # A terminal job no longer calls the provider or queues more mail.
    assert :ok = poll()
    assert length(all_enqueued(worker: SendEmailWorker)) == 2
  end

  @tag capture_log: true
  test "keeps the last state after outages, invalid snapshots, and stale queued responses", %{
    job: job
  } do
    expect_status(job, "running")
    assert :ok = poll()
    running = Repo.get!(DatasetJob, job.id)
    assert running.status == :running

    expect(MockHTTP, :get, fn _, _ -> {:error, :timeout} end)
    assert :ok = poll()

    expect(MockHTTP, :get, fn _, _ -> {:ok, %HTTPoison.Response{status_code: 200, body: "{"}} end)
    assert :ok = poll()

    expect_status(job, "unknown")
    assert :ok = poll()

    expect_status(job, "succeeded", %{"output_id" => "wrong-output"})
    assert :ok = poll()

    expect_status(job, "succeeded", %{"id" => String.duplicate("a", 32)})
    assert :ok = poll()

    expect_status(job, "queued")
    assert :ok = poll()
    assert Repo.get!(DatasetJob, job.id) == running
    assert [] == all_enqueued(worker: SendEmailWorker)

    before = DateTime.utc_now(:second)
    expect_status(job, "succeeded")
    assert :ok = poll()
    assert %{status: :success, finished_on: finished} = Repo.get!(DatasetJob, job.id)
    assert DateTime.compare(finished, before) in [:eq, :gt]
    assert DateTime.compare(finished, DateTime.utc_now()) in [:eq, :lt]
  end

  test "skips legacy EMR rows and preserves a terminal change applied during the request", %{
    job: job
  } do
    emr =
      Repo.insert!(%DatasetJob{
        project_id: job.project_id,
        initiated_by_id: job.initiated_by_id,
        application_id: "emr-app",
        job_id: "emr-output",
        job_run_id: @run_id,
        configuration: job.configuration,
        status: :running
      })

    expect(MockHTTP, :get, fn "#{@runner_url}/" <> @run_id, _ ->
      Repo.update_all(from(j in DatasetJob, where: j.id == ^job.id),
        set: [status: :failed, finished_on: ~U[2026-12-11 19:00:00Z]]
      )

      snapshot(job, "succeeded")
    end)

    assert :ok = poll()

    assert %{status: :failed, finished_on: ~U[2026-12-11 19:00:00Z]} =
             Repo.get!(DatasetJob, job.id)

    assert Repo.get!(DatasetJob, emr.id) == emr
    assert [] == all_enqueued(worker: SendEmailWorker)
  end

  @tag capture_log: true
  test "polls another active Runner job while a request is blocked", %{job: slow_job} do
    other_job =
      Repo.insert!(%DatasetJob{
        project_id: slow_job.project_id,
        initiated_by_id: slow_job.initiated_by_id,
        job_id: Ecto.UUID.generate(),
        job_run_id: String.duplicate("b", 32),
        configuration: slow_job.configuration,
        status: :queued
      })

    parent = self()
    slow_url = @runner_url <> "/" <> slow_job.job_run_id
    other_url = @runner_url <> "/" <> other_job.job_run_id

    expect(MockHTTP, :get, 2, fn
      ^slow_url, _headers ->
        send(parent, {:slow_poll_started, self()})

        receive do
          :release_poll -> {:error, :timeout}
        after
          5_000 -> {:error, :timeout}
        end

      ^other_url, _headers ->
        send(parent, :other_job_polled)
        snapshot(other_job, "running", %{"id" => other_job.job_run_id})
    end)

    task = Task.async(&poll/0)
    assert_receive {:slow_poll_started, slow_pid}, 2_000
    assert_receive :other_job_polled, 2_000
    send(slow_pid, :release_poll)

    assert :ok = Task.await(task)
    assert Repo.get!(DatasetJob, slow_job.id).status == :queued
    assert Repo.get!(DatasetJob, other_job.id).status == :running
  end

  defp expect_status(job, status, fields \\ %{}) do
    expect(MockHTTP, :get, fn "#{@runner_url}/" <> @run_id, headers ->
      assert {"authorization", "Bearer test-token"} in headers
      snapshot(job, status, fields)
    end)
  end

  defp snapshot(job, status, fields \\ %{}) do
    body = Map.merge(%{"id" => @run_id, "output_id" => job.job_id, "state" => status}, fields)
    {:ok, %HTTPoison.Response{status_code: 200, body: Jason.encode!(body)}}
  end

  defp poll, do: DatasetStatusPoller.perform(%Oban.Job{})
end
