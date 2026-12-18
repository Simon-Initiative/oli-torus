defmodule OliWeb.Workspaces.CourseAuthor.CreateJobLiveTest do
  use OliWeb.ConnCase, async: false

  import Mox
  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Oli.Accounts.SystemRole
  alias Oli.Analytics.Datasets.{DatasetJob, Settings}
  alias Oli.Authoring.Authors.AuthorProject
  alias Oli.Repo
  alias Oli.Test.{MockAws, MockHTTP}

  setup :set_mox_global
  setup :verify_on_exit!

  setup do
    previous = Application.fetch_env!(:oli, :dataset_generation)
    on_exit(fn -> Application.put_env(:oli, :dataset_generation, previous) end)

    Application.put_env(
      :oli,
      :dataset_generation,
      Keyword.merge(previous, enabled: true, provider: :aws_emr)
    )

    :ok
  end

  test "rechecks the submission flag after the author opens the form", %{conn: conn} do
    {view, _project, section, _author} = open_form(conn, :author)
    select_section(view, section)

    config = Application.fetch_env!(:oli, :dataset_generation)
    Application.put_env(:oli, :dataset_generation, Keyword.put(config, :enabled, false))

    render_click(view, "create_job")
    assert render_async(view) =~ "Dataset submission is disabled"
    refute Repo.exists?(DatasetJob)
  end

  test "rechecks project access after it is revoked", %{conn: conn} do
    {view, project, section, author} = open_form(conn, :author)
    select_section(view, section)

    Repo.get_by!(AuthorProject, project_id: project.id, author_id: author.id) |> Repo.delete!()

    render_click(view, "create_job")
    assert render_async(view) =~ "You do not have access to this project"
    refute Repo.exists?(DatasetJob)
  end

  test "rejects a required-survey submission with no eligible survey", %{conn: conn} do
    {view, _project, section, _author} = open_form(conn, :author)
    select_section(view, section)

    render_change(view, "job_type", %{"job_type" => "required_survey"})

    assert has_element?(view, "button[phx-click=create_job][disabled]")
    render_click(view, "create_job")
    assert render_async(view) =~ "Select a course section with a required survey"
    refute Repo.exists?(DatasetJob)
  end

  test "persists validated admin notification recipients through the current EMR create path", %{
    conn: conn
  } do
    {view, project, section, author} = open_form(conn, :content_admin)
    select_section(view, section)
    render_click(view, "toggle_anonymize")

    render_change(view, "change", %{
      "id" => "emails",
      "value" => " admin-notify@example.com, ADMIN-NOTIFY@example.com, #{author.email}"
    })

    expect(MockAws, :request, fn operation ->
      assert operation.bucket == Settings.context_bucket()
      assert "contexts/" <> _ = operation.path
      assert Map.has_key?(Jason.decode!(operation.body), "users")
      {:ok, %{}}
    end)

    expect(MockHTTP, :get, fn _, _ ->
      applications = [%{"name" => Settings.emr_application_name(), "id" => "emr-app"}]

      {:ok,
       %HTTPoison.Response{status_code: 200, body: Jason.encode!(%{applications: applications})}}
    end)

    expect(MockHTTP, :post, fn _, body, _ ->
      assert %{"applicationId" => "emr-app", "clientToken" => token} = Jason.decode!(body)
      assert is_binary(token)
      refute Repo.exists?(DatasetJob)
      {:ok, %HTTPoison.Response{status_code: 200, body: ~s({"jobRunId":"emr-run"})}}
    end)

    render_click(view, "create_job")
    assert_redirect(view, ~p"/workspaces/course_author/#{project.slug}/datasets")

    job = Repo.get_by!(DatasetJob, project_id: project.id)
    assert job.notify_emails == ["admin-notify@example.com"]
    refute job.configuration.anonymize
  end

  defp open_form(conn, role) do
    author = insert(:author, system_role_id: SystemRole.role_id()[role])
    project = insert(:project, authors: [author])
    section = insert(:section, type: :enrollable, base_project: project)
    path = ~p"/workspaces/course_author/#{project.slug}/datasets/create"

    {:ok, view, _html} = conn |> log_in_author(author) |> live(path)
    {view, project, section, author}
  end

  defp select_section(view, section),
    do: render_click(view, "section_selected", %{"id" => to_string(section.id)})
end
