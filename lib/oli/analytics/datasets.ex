defmodule Oli.Analytics.Datasets do
  @moduledoc """
  Provides functionality for creating and managing dataset creation jobs
  in the system. This module provides a single, high level API encapsulating
  both the internal and external operations required for the dataset job lifecycle.

  Submissions use AWS EMR Serverless or Dataset Runner, depending on the deployment setting.

  The primary operations and the functions that are exposed are:

  * `create_job/4` - Submits a new dataset creation job
  * `update_job_statuses/0` - Updates the status of all active jobs in the system
  * `browse_jobs/3` - Browse jobs in the system, with optional filtering and sorting
  * `send_notification_emails/2` - Sends notification emails to the users who initiated the jobs

  The create flow stages the lookup, submits the export, and then saves a DatasetJob record.
  `update_job_statuses/0` periodically polls EMR and updates the status of
  all active jobs in the system.  When a job reaches a terminal state, the users who initiated
  the job are notified by email.

  Jobs can be browsed in the UI using `browse_jobs/3`, which supports pagination, filtering
  and sorting by project, initiator, job type, and status.  The results are returned as a list of
  %DatasetJob{} records, which can be used to display a list of jobs in the UI - particularly in
  tabular form.

  Jobs executing in the current EMR serverless environment generate and store result files
  in an S3 bucket.  These result sets typically are comprised of several files.  A manifest file
  in JSON format is generated for each job, which contains metadata about the job and the URL locations
  of all of the result files. This manifest file can be fetched from S3 and decoded into a map
  by `fetch_manifest/1`.

  """

  require Logger

  alias Oli.Analytics.Datasets.{
    BrowseJobOptions,
    DatasetJob,
    EmrServerless,
    JobConfig,
    JobShortcuts,
    Runner,
    RunnerRequest,
    Settings,
    Utils
  }

  alias Oli.{Accounts, Email, Mailer}
  alias Oli.Accounts.Author
  alias Oli.Authoring.Course.Project
  alias Oli.Delivery.Sections.Section

  alias Oli.Repo.{Paging, Sorting}
  alias ExAws.S3
  alias ExAws
  alias Oli.Repo
  import Ecto.Query
  require Logger

  @terminal_emr_states ["SUCCESS", "FAILED", "CANCELLED"]
  @terminal_states [:success, :failed, :cancelled]
  @author_section_limit 5

  @doc "Returns the maximum number of sections for a non-admin author export."
  def author_section_limit, do: @author_section_limit

  @doc """
  Retrieves a job by its id ensuring that it belongs to the asserted
  project.  If the job does not exist, or does not belong to the project,
  we return nil.
  """
  def get_job(id, project_slug) do
    query =
      from(j in DatasetJob,
        join: p in Oli.Authoring.Course.Project,
        on: j.project_id == p.id,
        join: u in Oli.Accounts.Author,
        on: j.initiated_by_id == u.id,
        where: j.id == ^id and p.slug == ^project_slug,
        select_merge: %{
          project_title: p.title,
          project_slug: p.slug,
          initiator_email: u.email
        }
      )

    Repo.one(query)
  end

  @doc """
  For a succesfully completed job, fetches the JSON manifest file from S3
  and decodes it into a map.
  """
  def fetch_manifest(%DatasetJob{job_id: job_id, status: :success}) do
    file_path = "#{job_id}/manifest.json"

    Logger.info("Fetching manifest for job #{job_id}")

    case S3.get_object(Settings.context_bucket(), file_path)
         |> ExAws.request() do
      {:ok, result} ->
        Logger.debug("Manifest fetched for job #{job_id}")
        {:ok, Poison.decode!(result.body)}

      {:error, e} ->
        Logger.error("Failed to fetch manifest for job #{job_id}: #{format_error(e)}")
        {:error, e}
    end
  end

  @doc """
  Returns the full URL for the dataset job's lookup JSON file in S3.
  """
  def lookup_url(%DatasetJob{job_id: job_id}) do
    file_path = "contexts/#{job_id}.json"

    {:ok, url} =
      :s3
      |> ExAws.Config.new([])
      |> ExAws.S3.presigned_url(:get, Settings.context_bucket(), file_path, [])

    # Now parse off the query string, as we don't want to expose the signed URL
    case String.split(url, "?") do
      [url | _rest] -> url
      _ -> url
    end
  end

  @doc """
  Submits a new dataset job to the configured provider, AWS EMR Serverless or Dataset Runner,
  when dataset admission is enabled and the author can export the selected sections.

  1. Initialize the job with the provided configuration and generate a unique output ID.
     EMR uses the output ID as its client token. Dataset Runner gets a separate request ID.
  2. Preprocess the configuration for the job type, including which students to exclude and
     how many records to put in each chunk. Validate the Dataset Runner request before staging.
  3. Stage the lookup JSON at `contexts/<output_id>.json` in the provider's configured bucket.
  4. Submit the job to the selected provider and obtain its run ID.
  5. Save the job record with the provider's run ID and initial status.

  Admission, authorization, and request validation errors return before staging. If staging
  or submission fails, Torus logs the error, attempts to save a failed job record, and returns
  an error. A failed staging write prevents submission. If Torus loses the submission response
  or cannot save an accepted job, the staged lookup or remote run may be left behind. Torus does
  not automatically retry interrupted submissions. A new submission generates fresh IDs and
  stages a new lookup object.

  ## Examples

      iex> Datasets.create_job(:datashop, 1, 2, %JobConfig{section_ids: [3], chunk_size: 500})
      {:ok, %DatasetJob{...}}

      iex> Datasets.create_job(:custom, 1, 2, %JobConfig{
      ...>   section_ids: [3],
      ...>   event_type: "attempt_evaluated",
      ...>   event_sub_types: ["part_attempt_evaluated"],
      ...>   excluded_fields: ["response"]
      ...> })
      {:ok, %DatasetJob{...}}
  """
  def create_job(job_type, project_id, author_id, %JobConfig{} = config) do
    create_job(job_type, project_id, author_id, config, [], false)
  end

  @doc "Validates an export preset and submits it through the selected provider."
  def create_job_from_preset(preset, project_id, author_id, section_ids, opts \\ []) do
    with {:ok, {type, config, emails}} <- preset_config(preset, section_ids, opts) do
      create_job(type, project_id, author_id, config, emails, preset == :required_survey)
    end
  end

  defp create_job(type, project_id, author_id, config, emails, required_survey?) do
    with :ok <- check_admission(),
         {:ok, author} <- authorize_export(project_id, author_id),
         admin? = Accounts.at_least_content_admin?(author),
         :ok <- check_active_jobs(admin?, project_id, author_id),
         {:ok, config} <- validate_selection(config, project_id, admin?),
         {:ok, config} <- resolve_survey(config, required_survey?),
         {:ok, emails} <- validate_recipients(emails, author, admin?) do
      provider = Settings.provider()

      init(type, project_id, author_id, config, provider)
      |> preprocess()
      |> Map.put(:notify_emails, emails)
      |> submit_export(provider)
    end
  end

  defp preset_config(preset, section_ids, opts) do
    case JobShortcuts.get(preset) do
      nil ->
        {:error, "Select a valid dataset type"}

      _ ->
        {type, config} = JobShortcuts.configure(preset, section_ids)
        config = %{config | anonymize: Keyword.get(opts, :anonymize, true)}
        {:ok, {type, config, Keyword.get(opts, :notify_emails, [])}}
    end
  end

  defp check_admission do
    case Settings.enabled?() do
      true -> :ok
      false -> {:error, "Dataset submission is disabled (DATASET_ENABLED)"}
    end
  end

  defp authorize_export(project_id, author_id) do
    with %Author{} = author <- Accounts.get_author(author_id),
         %Project{status: :active} = project <- Repo.get(Project, project_id),
         true <- Accounts.can_access?(author, project) do
      {:ok, author}
    else
      _ -> {:error, "You do not have access to this project"}
    end
  end

  defp check_active_jobs(true, _project_id, _author_id), do: :ok

  defp check_active_jobs(false, project_id, author_id) do
    case has_active_job?(author_id, project_id) do
      true -> {:error, "You already have an active dataset job for this project"}
      false -> :ok
    end
  end

  defp validate_selection(
         %JobConfig{section_ids: ids, anonymize: anonymize} = config,
         project_id,
         admin?
       ) do
    with true <- is_boolean(anonymize) and (anonymize or admin?),
         true <- is_list(ids) and Enum.all?(ids, &RunnerRequest.valid_id?/1),
         [_ | _] = section_ids <- Enum.uniq(ids),
         :ok <- check_section_limit(section_ids, admin?),
         true <- sections_in_project?(section_ids, project_id) do
      {:ok, %{config | section_ids: section_ids}}
    else
      {:error, _} = error -> error
      _ -> {:error, "Select valid course sections in this project and permitted export options"}
    end
  end

  defp check_section_limit(section_ids, false) when length(section_ids) > @author_section_limit,
    do: {:error, "Select at most #{@author_section_limit} course sections"}

  defp check_section_limit(_section_ids, _admin?), do: :ok

  defp sections_in_project?(section_ids, project_id) do
    query =
      from s in Section,
        where: s.id in ^section_ids and s.type == :enrollable and s.base_project_id == ^project_id

    Repo.aggregate(query, :count) == length(section_ids)
  end

  defp resolve_survey(config, false), do: {:ok, config}

  defp resolve_survey(config, true) do
    case fetch_required_survey_ids(config.section_ids) do
      [] -> {:error, "Select a course section with a required survey"}
      ids -> {:ok, %{config | page_ids: ids}}
    end
  end

  defp validate_recipients([], _author, _admin?), do: {:ok, []}

  defp validate_recipients(emails, author, true) when is_list(emails) do
    with true <- Enum.all?(emails, &is_binary/1),
         trimmed = Enum.map(emails, &String.trim/1),
         true <- Enum.all?(trimmed, &Oli.Utils.validate_email/1) do
      author_email = String.downcase(author.email)

      {:ok,
       trimmed
       |> Enum.uniq_by(&String.downcase/1)
       |> Enum.reject(&(String.downcase(&1) == author_email))}
    else
      _ -> {:error, "Enter valid notification email addresses"}
    end
  end

  defp validate_recipients(_emails, _author, _admin?),
    do: {:error, "Only content admins can add notification recipients"}

  defp submit_export(job, provider) do
    with {:ok, request} <- prepare_request(job, provider),
         {:ok, job} <- step(job, &stage_lookup_data(&1, provider, request), :stage_lookup_data),
         {:ok, job} <- step(job, &submit(&1, provider, request), :submit),
         {:ok, job} <- persist(job) do
      {:ok, job}
    else
      {:error, {job, error, stage}} ->
        handle_create_job_failure(job, error, stage)

      {:error, reason} when is_binary(reason) ->
        {:error, reason}

      {:error, _reason} ->
        {:error, "Could not save the dataset job"}
    end
  end

  defp prepare_request(_job, :aws_emr), do: {:ok, nil}

  defp prepare_request(job, :oli_dataset_runner) do
    RunnerRequest.build(job, Ecto.UUID.generate(), Settings.runner())
  end

  def is_terminal_state?(status) do
    status in @terminal_states
  end

  @doc """
  Sends notification emails to the users who initiated the jobs, and any additional
  emails that have been specified in the job configuration.  The notification email
  contains a link to the job details page, where the user can view the status of the
  job and download the results.
  """
  def send_notification_emails(to_notify, url_builder_fn) do
    Logger.info("Sending notification emails for #{Enum.count(to_notify)} jobs")

    # Get the database ids of the jobs to notify
    {job_ids, _new_status} = Enum.unzip(to_notify)

    jobs =
      from(j in DatasetJob,
        join: u in Oli.Accounts.Author,
        on: j.initiated_by_id == u.id,
        join: p in Oli.Authoring.Course.Project,
        on: j.project_id == p.id,
        where: j.id in ^job_ids,
        select: %{
          id: j.id,
          job_id: j.job_id,
          email: u.email,
          project_slug: p.slug,
          notify_emails: j.notify_emails
        }
      )
      |> Repo.all()
      |> Enum.reduce(%{}, fn job, all -> Map.put(all, job.id, job) end)

    Enum.each(to_notify, fn {job_id, _new_status} ->
      job = Map.get(jobs, job_id)

      case job do
        nil ->
          Logger.error("Job #{job_id} not found")

        _ ->
          emails = job.notify_emails ++ [job.email]

          Enum.each(emails, fn email ->
            # Send the notification email
            Logger.debug(
              "Sending dataset notification email to #{email} for job id #{job.job_id}"
            )

            deliver_completion_email(email, url_builder_fn.(job.project_slug, job.id))
          end)
      end
    end)
  end

  defp send_email(email, subject, view, assigns) do
    Email.create_email(
      email,
      subject,
      view,
      assigns
    )
    |> Mailer.deliver_later()
  end

  @doc """
  Deliver instructions to confirm account.
  """
  def deliver_completion_email(email, url) do
    send_email(
      email,
      "Dataset job completion",
      :dataset,
      %{
        url: url
      }
    )
  end

  @doc """
  Browse jobs in the system, with optional filtering and sorting.  This function
  is used to display a list of jobs in the UI, and supports pagination, filtering by
  initiated_by_id, project_id, job_type, and status, and sorting by project_title and
  initiator_email.
  """
  def browse_jobs(
        %Paging{limit: limit, offset: offset},
        %Sorting{direction: direction, field: field},
        %BrowseJobOptions{} = options
      ) do
    filter_by_initiated_by_id =
      if options.initiated_by_id,
        do: dynamic([j, _, _], j.initiated_by_id == ^options.initiated_by_id),
        else: true

    filter_by_project_id =
      if options.project_id,
        do: dynamic([j, _, _], j.project_id == ^options.project_id),
        else: true

    filter_by_job_type =
      if options.job_type,
        do: dynamic([j, _, _], j.job_type == ^options.job_type),
        else: true

    filter_by_statuses =
      case options.statuses do
        nil -> true
        [] -> true
        statuses -> dynamic([j, _, _], j.status in ^statuses)
      end

    query =
      DatasetJob
      |> join(:left, [j], u in Oli.Accounts.Author, on: j.initiated_by_id == u.id)
      |> join(:left, [j, _], proj in Oli.Authoring.Course.Project, on: j.project_id == proj.id)
      |> where(^filter_by_initiated_by_id)
      |> where(^filter_by_project_id)
      |> where(^filter_by_job_type)
      |> where(^filter_by_statuses)
      |> limit(^limit)
      |> offset(^offset)
      |> select_merge([_j, u, p], %{
        total_count: fragment("count(*) OVER()"),
        project_title: p.title,
        project_slug: p.slug,
        initiator_email: u.email
      })

    # sorting
    query =
      case field do
        :project_title ->
          order_by(query, [_, _, p], {^direction, p.title})

        :project_slug ->
          order_by(query, [_, _, p], {^direction, p.slug})

        :initiator_email ->
          order_by(query, [_, u, _], {^direction, u.email})

        _ ->
          order_by(query, [j, _, _], {^direction, field(j, ^field)})
      end

    # ensure there is always a stable sort order based on id, in addition to the specified sort order
    query = order_by(query, [j, _, _], j.id)

    Repo.all(query)
  end

  @doc """
  Returns true if the user has at least one active job being tracked
  in the system, false otherwise.
  """
  def has_active_job?(user_id, project_id) do
    terminal_states =
      @terminal_emr_states
      |> Enum.map(fn status -> String.downcase(status) end)

    DatasetJob
    |> where(
      [j],
      j.project_id == ^project_id and j.initiated_by_id == ^user_id and
        j.status not in ^terminal_states
    )
    |> Repo.exists?()
  end

  @doc """
  Returns the values for the project filter (the distinct set of projects that have
  jobs in the system)
  """
  def get_project_values() do
    query =
      DatasetJob
      |> join(:left, [j], proj in Oli.Authoring.Course.Project, on: j.project_id == proj.id)
      |> distinct(true)
      |> select([_j, proj], %{id: proj.id, title: proj.title})

    Repo.all(query)
  end

  @doc """
  Returns the values for the initiator filter (the distinct set of initiators that have
  jobs in the system)
  """
  def get_initiator_values(project_id \\ nil) do
    filter_by_project_id =
      if project_id,
        do: dynamic([j, _], j.project_id == ^project_id),
        else: true

    query =
      DatasetJob
      |> join(:left, [j], u in Oli.Accounts.Author, on: j.initiated_by_id == u.id)
      |> distinct(true)
      |> where(^filter_by_project_id)
      |> select([_j, u], %{id: u.id, email: u.email})

    Repo.all(query)
  end

  @doc """
  Updates the status of all active jobs in the database by querying the EMR serverless
  environment and checking on their ground truth statuses.  This is multi step process:

  1. Fetch the application and job run ids from the DB for all jobs that are not in a terminal state,
  grouped by application id.

  2. Fetch the job statuses in bulk by using the application id from the EMR serverless environment.
  We also have to consider that over time the application id may change, so we need to fetch job
  statuses for more than one application id.

  3. We then determine which statuses have changed, and then issue a bulk update to the database.

  This function guarantees that we do 1 DB read and 1 DB write.  We cannot put an upper bound on the
  number of API calls to the EMR serverless environment, as this is dependent on the number of active
  jobs in the system (and the fact that we can only fetch 50 jobs statuses at a time) and the number
  of applications tied to these jobs.  We expect low volume of jobs, so this should result in a
  at most 1 or 2 API calls to the EMR serverless environment.

  This function returns {:ok, []} if there are no jobs to update, or {:ok, [{db_id, new_status}]}
  for all of the jobs that have been updated.

  ## Examples

      iex> Datasets.update_job_statuses()
      {:ok, []}

      iex> Datasets.update_job_statuses()
      {:ok, [{1, :success}, {2, :failed}]}
  """
  def update_job_statuses() do
    # Get the application and job run ids for all jobs that are not in a terminal state
    active_jobs_by_id = fetch_app_job_ids()

    Logger.debug("Fetched #{Enum.count(active_jobs_by_id)} active jobs from DB")

    Enum.each(active_jobs_by_id, fn {_app_id, jobs} ->
      Enum.each(jobs, fn job ->
        Logger.debug("Job #{job.job_id} is run_id #{job.job_run_id} is #{job.status}")
      end)
    end)

    statuses_by_id =
      Enum.map(active_jobs_by_id, fn {app_id, [earliest | _rest]} ->
        twelve_hours_earlier = DateTime.add(earliest.inserted_at, -12, :hour)
        EmrServerless.get_jobs(app_id, twelve_hours_earlier)
      end)
      |> Enum.reduce([], fn result, all ->
        case result do
          {:ok, jobs} ->
            jobs ++ all

          {:error, reason} ->
            Logger.warning("Failed to fetch job statuses: #{format_error(reason)}")
            all
        end
      end)
      |> Enum.reduce(%{}, fn job, all -> Map.put(all, job["id"], job) end)

    Logger.debug("Fetched #{Enum.count(statuses_by_id)} job statuses from EMR")

    Enum.each(statuses_by_id, fn {job_id, status} ->
      Logger.debug("Job #{job_id} is [#{Jason.encode!(status)}]")
    end)

    # Pair up the jobs and their statuses, filtering to those whose have changed
    to_update =
      Enum.reduce(active_jobs_by_id, [], fn {_, jobs}, all -> jobs ++ all end)
      |> Enum.map(fn job -> {job, Map.get(statuses_by_id, job.job_run_id, nil)} end)
      |> Enum.filter(fn {job, status_job} ->
        status_job != nil and job.status != status_job["state"] |> from_emr_status()
      end)

    # Update the job status in the database
    case to_update do
      [] ->
        {:ok, []}

      _ ->
        case bulk_update_statuses(to_update) do
          {:ok, _} ->
            # we want to return back a list of {db_id, new_status} tuples
            to_update =
              Enum.map(to_update, fn {db_job, status_job} ->
                {db_job.id, status_job["state"] |> from_emr_status()}
              end)

            {:ok, to_update}

          e ->
            e
        end
    end
  end

  @doc """
  Fetches the required survey ids for a given set of section ids.  This is used to determine
  which surveys are required for a given set of sections, so that we can generate the required
  survey dataset.
  """
  def fetch_required_survey_ids(section_ids) do
    query =
      Section
      |> where([s], s.id in ^section_ids and not is_nil(s.required_survey_resource_id))
      |> distinct(true)
      |> order_by([s], s.required_survey_resource_id)
      |> select([s], s.required_survey_resource_id)

    Repo.all(query)
  end

  defp init(job_type, project_id, author_id, config, provider) do
    %DatasetJob{
      project_id: project_id,
      initiated_by_id: author_id,
      job_id: output_id(provider),
      job_type: job_type,
      configuration: config
    }
  end

  defp output_id(:oli_dataset_runner), do: Ecto.UUID.generate()

  defp output_id(:aws_emr) do
    readable_timestamp =
      String.replace("#{DateTime.utc_now()}", " ", "_")
      |> String.replace(":", "-")

    "#{readable_timestamp}-#{UUID.uuid4()}"
  end

  defp preprocess(%DatasetJob{job_type: job_type, configuration: config} = job) do
    ignored_student_ids =
      config.section_ids |> Utils.determine_ignored_student_ids() |> Enum.sort()

    chunk_size =
      case job_type do
        :custom -> Utils.determine_chunk_size(config.excluded_fields)
        :datashop -> config.chunk_size
      end

    %{
      job
      | configuration: %{
          config
          | ignored_student_ids: ignored_student_ids,
            chunk_size: chunk_size
        }
    }
  end

  defp stage_lookup_data(job, provider, request) do
    with {:ok, bytes} <- encode_lookup(job),
         {:ok, _} <- upload_lookup(job, bytes, provider, request) do
      {:ok, job}
    end
  end

  defp upload_lookup(job, bytes, :aws_emr, _request) do
    Settings.context_bucket()
    |> S3.put_object("contexts/#{job.job_id}.json", bytes)
    |> Oli.HTTP.aws().request()
  end

  defp upload_lookup(job, bytes, :oli_dataset_runner, request) do
    with {:ok, config} <- Settings.runner_s3_config(:storage) do
      request["results_bucket"]
      |> S3.put_object("contexts/#{job.job_id}.json", bytes, content_type: "application/json")
      |> ExAws.Operation.perform(config)
      |> case do
        {:ok, _} = success -> success
        {:error, _} -> {:error, "Could not stage the Dataset Runner lookup"}
      end
    end
  end

  defp encode_lookup(%DatasetJob{project_id: project_id, configuration: config}) do
    include_users? = not config.anonymize
    params = [project_id, config.section_ids]
    params = if include_users?, do: params ++ [config.ignored_student_ids], else: params

    with {:ok, %Postgrex.Result{rows: [[context]]}} <-
           Repo.query(Utils.context_sql(include_users?), params, log: false),
         {:ok, bytes} <- Poison.encode(context) do
      {:ok, bytes}
    else
      _ -> {:error, "Could not prepare the dataset lookup"}
    end
  end

  defp submit(job, :oli_dataset_runner, request), do: Runner.submit(job, request)

  defp submit(%DatasetJob{} = job, :aws_emr, _request) do
    Logger.debug("About to submit job #{job.job_id}")

    case determine_application_id() do
      {:ok, application_id} ->
        Logger.debug("Submitting job #{job.job_id} to application #{application_id}")

        %DatasetJob{job | application_id: application_id}
        |> EmrServerless.submit_job()

      {:error, e} ->
        Logger.error("Failed to submit job #{job.job_id}: #{format_error(e)}")
        {:error, e}
    end
  end

  # Find the application id that matches the configured application name
  defp determine_application_id() do
    case EmrServerless.list_applications() do
      {:ok, json} ->
        # Parse and find the appliction whose name matches the configured application name
        emr_application_name = Settings.emr_application_name()

        case Enum.filter(json["applications"], fn app -> app["name"] == emr_application_name end) do
          [app] ->
            {:ok, app["id"]}

          [] ->
            Logger.warning("Dataset application not found: #{emr_application_name}")
            {:error, "Application not found"}
        end

      e ->
        Logger.error("Failed to list applications: #{format_error(e)}")
        e
    end
  end

  # Updates the status of a collection of jobs whose statuses have changed, based on
  # the statuses fetched from the EMR serverless environment.  Conditionally, when
  # the status changes to a terminal state, the finished_on field is updated.
  defp bulk_update_statuses(to_update) do
    {values, params, _} =
      Enum.reduce(to_update, {[], [], 0}, fn {_db_job, status_job}, {values, params, i} ->
        {
          values ++ ["($#{i + 1}, $#{i + 2}::timestamp, $#{i + 3})"],
          params ++
            [
              status_job["state"] |> String.downcase(),
              if status_job["state"] in @terminal_emr_states do
                DateTime.utc_now()
              else
                nil
              end,
              status_job["id"]
            ],
          i + 3
        }
      end)

    values = Enum.join(values, ",")

    sql = """
      UPDATE dataset_jobs
      SET
        status = batch_values.status,
        finished_on = batch_values.finished_on,
        updated_at = NOW()
      FROM (
          VALUES
          #{values}
      ) AS batch_values (status, finished_on, job_run_id)
      WHERE dataset_jobs.job_run_id = batch_values.job_run_id
    """

    Ecto.Adapters.SQL.query(Oli.Repo, sql, params)
  end

  defp from_emr_status(status_str) do
    String.downcase(status_str) |> String.to_existing_atom()
  end

  defp persist(job) do
    Repo.insert(job)
  end

  defp step(job, fun, step) do
    case fun.(job) do
      {:ok, %DatasetJob{} = job} ->
        {:ok, job}

      {:error, error} ->
        {:error, {job, error, step}}

      other ->
        {:error, {job, other, step}}
    end
  end

  defp handle_create_job_failure(%DatasetJob{} = job, error, step) do
    Logger.error("Failed to create dataset job #{job.job_id} at #{step}: #{format_error(error)}")

    failed_job = %DatasetJob{
      job
      | status: :failed,
        finished_on: DateTime.truncate(DateTime.utc_now(), :second)
    }

    case persist(failed_job) do
      {:ok, _job} ->
        {:error, if(is_binary(error), do: error, else: format_error(error))}

      {:error, persist_error} ->
        Logger.error(
          "Failed to persist failed dataset job #{job.job_id}: #{format_error(persist_error)}"
        )

        {:error, format_error(persist_error)}

      other ->
        Logger.error("Failed to persist failed dataset job #{job.job_id}: #{format_error(other)}")

        {:error, format_error(other)}
    end
  end

  defp format_error(error) do
    error |> inspect(pretty: true, limit: 5, printable_limit: 2_000)
  end

  defp fetch_app_job_ids() do
    # Get the application and job run ids for all jobs that are not in a terminal state
    query =
      from(j in DatasetJob,
        where: j.status in [:submitted, :pending, :scheduled, :running, :cancelling, :queued]
      )

    Repo.all(query)
    |> Enum.group_by(fn job -> job.application_id end)
    # now sort each DatasetJob struct  by earliest inserted_at
    |> Enum.map(fn {app_id, jobs} -> {app_id, Enum.sort_by(jobs, & &1.inserted_at)} end)
  end
end
