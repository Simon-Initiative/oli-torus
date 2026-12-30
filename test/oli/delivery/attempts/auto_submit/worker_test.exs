defmodule Oli.Delivery.Attempts.AutoSubmit.WorkerTest do
  use Oli.DataCase
  use Oban.Testing, repo: Oli.Repo

  alias Oli.Delivery.Attempts.AutoSubmit.Worker
  alias Oli.Delivery.Attempts.Core.ResourceAttempt
  alias Oli.Delivery.Settings.Combined
  alias Oli.Activities.Model.Part
  alias Oli.Experiments.Schemas.{AcceptedReward, PolicyState}
  alias Oli.Test.ExperimentRewardSetup

  @automatic_content %{
    "stem" => "1",
    "authoring" => %{
      "parts" => [
        %{
          "id" => "1",
          "responses" => [],
          "scoringStrategy" => "best",
          "evaluationStrategy" => "regex",
          "gradingApproach" => "automatic"
        }
      ]
    }
  }

  describe "perform/1" do
    setup do
      context =
        Seeder.base_project_with_resource2()
        |> Seeder.create_section()
        |> Seeder.add_user(%{}, :user1)
        |> Seeder.add_activity(
          %{title: "auto-submit activity"},
          :publication,
          :project,
          :author,
          :activity_a
        )
        |> Seeder.create_section_resources()
        |> Seeder.create_resource_attempt(
          %{attempt_number: 1},
          :user1,
          :page2,
          :revision2,
          :attempt1
        )
        |> add_automatic_activity(:attempt1, :activity_a, :attempt_1a)

      Oli.Resources.update_revision(context.revision2, %{graded: true})

      reward_context =
        ExperimentRewardSetup.create(context.project, context.section, context.attempt1)

      args = %{
        "attempt_guid" => context.attempt1.attempt_guid,
        "section_slug" => context.section.slug,
        "datashop_session_id" => UUID.uuid4()
      }

      job = Worker.new(args) |> Oban.insert!()
      attempt = Repo.update!(Ecto.Changeset.change(context.attempt1, auto_submit_job_id: job.id))

      sr =
        Oli.Delivery.Sections.get_section_resource(
          context.section.id,
          context.revision2.resource_id
        )

      {:ok, sr} =
        put_section_resource_fields(sr, %{
          late_submit: :disallow,
          scheduling_type: :due_by,
          end_date: DateTime.add(DateTime.utc_now(), -5, :minute)
        })

      %{attempt1: attempt, reward_context: reward_context, sr: sr, job: job}
    end

    test "an obsolete job cannot submit or replace the current job even after expiry", %{
      job: job,
      attempt1: attempt
    } do
      assert {:ok, :ok} = Worker.perform(%{job | id: job.id + 1})
      assert %{lifecycle_state: :active, auto_submit_job_id: id} = Repo.reload!(attempt)
      assert id == job.id
    end

    test "an early linked job schedules the extended deadline with slack", %{
      job: job,
      attempt1: attempt,
      sr: sr
    } do
      deadline = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(30, :minute)
      {:ok, _} = put_section_resource_fields(sr, %{end_date: deadline})
      assert {:ok, :ok} = Worker.perform(job)
      assert %{lifecycle_state: :active, auto_submit_job_id: id} = Repo.reload!(attempt)
      refute id == job.id
      assert DateTime.diff(Repo.get!(Oban.Job, id).scheduled_at, deadline) == 60
    end

    test "an unlinked attempt gets a replacement even when overdue", %{
      job: job,
      attempt1: attempt
    } do
      Repo.update!(Ecto.Changeset.change(attempt, auto_submit_job_id: nil))
      assert {:ok, :ok} = Worker.perform(job)
      assert %{lifecycle_state: :active, auto_submit_job_id: id} = Repo.reload!(attempt)
      assert is_integer(id) and id != job.id
    end

    test "allowing late submission clears the link without submitting", %{
      job: job,
      attempt1: attempt,
      sr: sr
    } do
      {:ok, _} = put_section_resource_fields(sr, %{late_submit: :allow})
      assert {:ok, :ok} = Worker.perform(job)
      assert %{lifecycle_state: :active, auto_submit_job_id: nil} = Repo.reload!(attempt)
    end

    test "leaves grade passback to the grade job", %{job: job, sr: sr} do
      section = Oli.Repo.get!(Oli.Delivery.Sections.Section, sr.section_id)
      Repo.update!(Ecto.Changeset.change(section, grade_passback_enabled: true))

      assert {:ok, :ok} = Worker.perform(job)

      assert_enqueued(
        worker: Oli.Delivery.Attempts.PageLifecycle.GradeUpdateWorker,
        args: %{section_id: sr.section_id, type: :inline}
      )
    end

    test "applies the reward in the evaluated auto-submit transaction", %{
      job: job,
      attempt1: attempt,
      reward_context: reward_context
    } do
      assert {:ok, :ok} = Worker.perform(job)

      resource_attempt = Oli.Repo.reload!(attempt)
      assert resource_attempt.lifecycle_state == :evaluated

      assert Oli.Repo.aggregate(AcceptedReward, :count) == 1

      policy_state = Oli.Repo.get!(PolicyState, reward_context.policy_state.id)
      assert policy_state.reward_success_count + policy_state.reward_failure_count == 1

      posterior = policy_state.state["condition-a"]
      assert posterior["posterior_alpha"] + posterior["posterior_beta"] == 3.0
    end
  end

  describe "maybe_schedule_auto_submit/4" do
    test "schedules a job when there is a due_by deadline" do
      attempt = %ResourceAttempt{
        attempt_guid: "attempt-guid",
        inserted_at: DateTime.utc_now()
      }

      settings = %Combined{
        scheduling_type: :due_by,
        end_date: DateTime.add(DateTime.utc_now(), 3600, :second),
        time_limit: 0,
        grace_period: 0,
        late_submit: :disallow
      }

      assert {:ok, job_id} =
               Worker.maybe_schedule_auto_submit(settings, "section-slug", attempt, "datashop")

      assert job_id

      assert_enqueued(
        worker: Worker,
        args: %{
          "attempt_guid" => attempt.attempt_guid,
          "section_slug" => "section-slug",
          "datashop_session_id" => "datashop"
        }
      )
    end

    test "does not schedule when there is no due date and no time limit" do
      attempt = %ResourceAttempt{
        attempt_guid: "attempt-guid",
        inserted_at: DateTime.utc_now()
      }

      settings = %Combined{
        scheduling_type: :read_by,
        end_date: nil,
        time_limit: 0,
        late_submit: :disallow
      }

      assert {:ok, :not_scheduled} =
               Worker.maybe_schedule_auto_submit(settings, "section-slug", attempt, "datashop")

      refute_enqueued(worker: Worker, args: %{"attempt_guid" => attempt.attempt_guid})
    end

    test "does not schedule for suggested dates even when late policy disallows start" do
      attempt = %ResourceAttempt{
        attempt_guid: "attempt-guid",
        inserted_at: DateTime.utc_now()
      }

      settings = %Combined{
        scheduling_type: :read_by,
        end_date: DateTime.add(DateTime.utc_now(), 3600, :second),
        time_limit: 0,
        late_start: :disallow,
        late_submit: :disallow
      }

      assert {:ok, :not_scheduled} =
               Worker.maybe_schedule_auto_submit(settings, "section-slug", attempt, "datashop")

      refute_enqueued(worker: Worker, args: %{"attempt_guid" => attempt.attempt_guid})
    end

    test "does not schedule when the deadline is already in the past" do
      attempt = %ResourceAttempt{
        attempt_guid: "attempt-guid",
        inserted_at: DateTime.utc_now()
      }

      settings = %Combined{
        scheduling_type: :due_by,
        end_date: DateTime.add(DateTime.utc_now(), -3600, :second),
        time_limit: 0,
        grace_period: 0,
        late_submit: :disallow
      }

      assert {:ok, :not_scheduled} =
               Worker.maybe_schedule_auto_submit(settings, "section-slug", attempt, "datashop")

      refute_enqueued(worker: Worker, args: %{"attempt_guid" => attempt.attempt_guid})
    end
  end

  defp add_automatic_activity(map, resource_attempt_tag, activity_tag, activity_attempt_tag) do
    map
    |> Seeder.create_activity_attempt(
      %{attempt_number: 1, transformed_model: @automatic_content, lifecycle_state: :active},
      activity_tag,
      resource_attempt_tag,
      activity_attempt_tag
    )
    |> Seeder.create_part_attempt(
      %{
        attempt_number: 1,
        grading_approach: :automatic,
        lifecycle_state: :active,
        part_id: "1"
      },
      %Part{id: "1", responses: [], hints: [], grading_approach: :automatic},
      activity_attempt_tag
    )
  end
end
