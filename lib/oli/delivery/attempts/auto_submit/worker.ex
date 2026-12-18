defmodule Oli.Delivery.Attempts.AutoSubmit.Worker do
  use Oban.Worker, queue: :auto_submit, max_attempts: 5

  alias Oli.Delivery.Attempts.AutoSubmit.Worker
  alias Oli.Delivery.Attempts.Core
  alias Oli.Delivery.Attempts.Core.ResourceAttempt
  alias Oli.Repo
  alias Oli.Delivery.Attempts.PageLifecycle.{FinalizationSummary, FinalizationContext}
  alias Oli.Delivery.Experiments.RewardHandoff
  alias Oli.Delivery.Settings
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Attempts.PageLifecycle.Graded

  require Logger

  @moduledoc """
  Schedules and performs automatic submission of graded page attempts.

  A job may already be running when an instructor extends an assessment.
  If the attempt now points to a replacement job, the old job exits without
  touching the new schedule. Only the linked job can submit once the cutoff
  has passed.

  If the attempt has no linked job or the job ran early, check the current
  cutoff under lock. Schedule a replacement if submission is still mandatory.
  If the instructor now allows late work, leave the attempt open without a job.
  """

  @impl Oban.Worker
  def perform(%Oban.Job{
        id: id,
        args:
          %{"attempt_guid" => guid, "section_slug" => slug, "datashop_session_id" => session_id} =
            args
      }) do
    Repo.transaction(fn ->
      context = FinalizationContext.lock(slug, guid, session_id)
      attempt = context.resource_attempt

      cond do
        attempt.lifecycle_state != :active or not attempt.revision.graded ->
          :ok

        attempt.auto_submit_job_id not in [nil, id] ->
          :ok

        true ->
          case Settings.InProgressDeadlines.check_expiry(attempt, context.effective_settings) do
            {:expired, _} when not is_nil(attempt.auto_submit_job_id) ->
              # The executing job must not cancel itself during Graded.finalize/1.
              {:ok, detached} = Core.update_resource_attempt(attempt, %{auto_submit_job_id: nil})
              finalize(%{context | resource_attempt: detached})

            {:expired, cutoff} ->
              replace_job(attempt, args, cutoff)

            {:continue, timing, _now} ->
              replace_job(attempt, args, timing.cutoff)
          end
      end
    end)
  end

  defp replace_job(attempt, args, cutoff) do
    id =
      case cutoff do
        nil ->
          nil

        date ->
          Worker.new(args, scheduled_at: add_slack(date)) |> Oban.insert!() |> Map.fetch!(:id)
      end

    {:ok, _} = Core.update_resource_attempt(attempt, %{auto_submit_job_id: id})
    :ok
  end

  defp finalize(
         %FinalizationContext{resource_attempt: resource_attempt, section_slug: section_slug} =
           context
       ) do
    resource_attempt_guid = resource_attempt.attempt_guid

    case Graded.finalize(context) do
      {:ok,
       %FinalizationSummary{
         resource_access: resource_access,
         part_attempt_guids: part_attempt_guids,
         lifecycle_state: :evaluated
       }} ->
        Logger.info(
          "Auto submit: finalized as :evaluated for guid #{resource_attempt_guid} and section slug #{section_slug}"
        )

        section = Sections.get_section_by(slug: section_slug)
        user = Oli.Accounts.get_user!(resource_access.user_id)

        case RewardHandoff.record_if_active_thompson(
               resource_attempt.id,
               resource_access.section_id
             ) do
          :ok ->
            :ok

          {:error, reason} ->
            Oli.Repo.rollback({:reward_processing_failed, reason})
        end

        Oli.Delivery.Snapshots.Worker.perform_now(part_attempt_guids, section_slug)

        Logger.info(
          "Auto submit: snapshots created for guid #{resource_attempt_guid} and section slug #{section_slug}"
        )

        if section.grade_passback_enabled do
          Logger.info(
            "Auto submit: gradepassback STARTED for guid #{resource_attempt_guid} and section slug #{section_slug}"
          )

          result =
            Oli.Grading.send_score_to_lms(
              section,
              user,
              resource_access,
              Oli.Delivery.Attempts.PageLifecycle.GradeUpdateWorker.access_token_provider(section)
            )

          Logger.info(
            "Auto submit: gradepassback FINISHED for guid #{resource_attempt_guid} and section slug #{section_slug}"
          )

          result
        else
          Logger.info(
            "Auto submit: gradepassback NOT ENABLED for guid #{resource_attempt_guid} and section slug #{section_slug}"
          )

          :ok
        end

      {:ok, _} ->
        Logger.info(
          "Auto submit: finalized not as :evaluated for guid #{resource_attempt_guid} and section slug #{section_slug}"
        )

        :ok

      {:error, error} ->
        Logger.info(
          "Auto submit: error #{inspect(error)} during finalization for guid #{resource_attempt_guid} and section slug #{section_slug}"
        )

        Oli.Repo.rollback(error)
    end
  end

  @doc """
  Schedules a backup submission one minute after the effective deadline and
  returns `{:ok, job_id}`. The extra minute gives the browser time to submit
  and cancel the job. It does not extend the student's cutoff.

  Returns `{:ok, :not_scheduled}` if the deadline has passed, there is no
  deadline, or late submissions are allowed.
  """
  def maybe_schedule_auto_submit(
        effective_settings,
        section_slug,
        resource_attempt,
        datashop_session_id
      ) do
    if needs_job?(effective_settings) do
      # calculate the deadline, taking into account the grace period
      deadline = Settings.determine_effective_deadline(resource_attempt, effective_settings)

      # ensure that we only schedule for deadlines in the future
      if DateTime.compare(deadline, DateTime.utc_now()) == :lt do
        {:ok, :not_scheduled}
      else
        deadline_with_slack = add_slack(deadline)

        {:ok, job} =
          %{
            attempt_guid: resource_attempt.attempt_guid,
            section_slug: section_slug,
            datashop_session_id: datashop_session_id
          }
          |> Worker.new(scheduled_at: deadline_with_slack)
          |> Oban.insert()

        {:ok, job.id}
      end
    else
      {:ok, :not_scheduled}
    end
  end

  def add_slack(deadline) do
    DateTime.add(deadline, 1, :minute)
  end

  def cancel_auto_submit(%ResourceAttempt{auto_submit_job_id: id}), do: Oban.cancel_job(id)

  # We only need an auto submit job when there is a deadline and the late_submit policy
  # is :disallow. If the late_submit policy is :allow, then we don't need to schedule.
  defp needs_job?(es) do
    has_deadline?(es) and es.late_submit == :disallow
  end

  defp has_deadline?(effective_settings) do
    has_due_by_deadline =
      effective_settings.scheduling_type == :due_by and not is_nil(effective_settings.end_date)

    has_due_by_deadline or effective_settings.time_limit > 0
  end
end
