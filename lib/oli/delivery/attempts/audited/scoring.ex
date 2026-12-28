defmodule Oli.Delivery.Attempts.Audited.Scoring do
  @moduledoc false
  # Instructor and admin changes to a learner's scores for `Oli.Delivery.Attempts.Audited`.
  # Moved here:
  #   * `ManualGrading.apply_manual_scoring/3` and `resolve_stale_attempt/2` with their helpers
  #     (`to_client_evaluations`, `restore_original_responses`,
  #     `maybe_finalize_resource_attempt`, `maybe_initiate_grade_passback`,
  #     `wrap_in_paragraphs`); the errors they ignored now roll the scoring back;
  #   * the score override of `OliWeb.Progress.StudentResourceView`, which wrote client
  #     parameters through `CertificationEligibility.update_resource_access_and_verify_qualification/2`;
  #     only the score and `out_of` are written now;
  #   * the instructor's finalization of a learner's open attempt, which the same view ran
  #     through `PageLifecycle.finalize/3`.

  import Ecto.Query, only: [from: 2]

  alias Oli.Auditing.{Changes, Context}
  alias Oli.Auditing.EventCatalog.Fields
  alias Oli.CertificationEligibility
  alias Oli.Delivery.Attempts.ActivityLifecycle
  alias Oli.Delivery.Attempts.ActivityLifecycle.{ApplyClientEvaluation, RollUp}
  alias Oli.Delivery.Attempts.Audited.Support
  alias Oli.Delivery.Attempts.Core
  alias Oli.Delivery.Attempts.Core.{ActivityAttempt, ClientEvaluation, ResourceAccess}
  alias Oli.Delivery.Attempts.Core.ResourceAttempt
  alias Oli.Delivery.Attempts.ManualGrading
  alias Oli.Delivery.Attempts.PageLifecycle
  alias Oli.Delivery.Attempts.PageLifecycle.{Graded, GradeUpdateWorker}
  alias Oli.Delivery.Experiments.RewardHandoff
  alias Oli.Delivery.Sections.Section
  alias Oli.Delivery.Settings
  alias Oli.Repo

  ## Score override

  def override_score(%Context{} = context, %Section{} = section, user_id, resource_id, attrs) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    Support.transaction(fn ->
      with {:ok, access} <- Support.lock_access(section, user_id, resource_id),
           {:ok, updated} <-
             access
             |> ResourceAccess.changeset(Map.take(attrs, ~w(score out_of)))
             |> Repo.update(),
           :ok <- Support.record_many(context, [override_proposal(section, access, updated)]) do
        {:ok, updated}
      end
    end)
    |> case do
      {:ok, access} ->
        CertificationEligibility.verify_qualification(access)
        {:ok, access}

      error ->
        error
    end
  end

  defp override_proposal(section, before, updated) do
    %{
      event_type: :learner_score_overridden,
      entity: {:resource_access, before.id, %{}},
      scope: Support.scope(section, before.resource_id),
      affected: {:user, before.user_id},
      event_key: "access:#{before.id}:score_overridden",
      changes: score_changes(before, updated)
    }
  end

  ## Manual scoring

  def apply_manual_scoring(%Context{} = context, %Section{} = section, attempt, score_feedbacks) do
    Support.transaction(fn ->
      with {:ok, owner} <- lock_submitted(section, attempt),
           {:ok, part_attempts} <- scorable_part_attempts(attempt) do
        manual_part_attempts =
          Enum.filter(
            part_attempts,
            &(&1.grading_approach == :manual and &1.lifecycle_state == :submitted)
          )

        mocked_part_attempts =
          Enum.map(part_attempts, &Map.put(&1, :grading_approach, :automatic))

        with {:ok, _} <-
               ApplyClientEvaluation.apply(
                 section.slug,
                 attempt.attempt_guid,
                 to_client_evaluations(part_attempts, score_feedbacks),
                 hd(part_attempts).datashop_session_id,
                 enforce_client_side_eval: false,
                 part_attempts_input: mocked_part_attempts
               ),
             :ok <- restore_original_responses(part_attempts),
             :ok <- roll_up(attempt.attempt_guid),
             {:ok, grade_update} <-
               finalize_resource_attempt(section, attempt.graded, attempt.resource_attempt_guid),
             :ok <- record_part_scores(context, section, owner, attempt, manual_part_attempts) do
          {:ok, {Enum.map(manual_part_attempts, & &1.attempt_guid), grade_update}}
        end
      end
    end)
    |> broadcast_grade_update()
  end

  # Locks the activity attempt and checks that it belongs to `section` and still awaits
  # scoring; returns the learner and page it belongs to.
  defp lock_submitted(section, attempt) do
    from(aa in ActivityAttempt,
      join: ra in ResourceAttempt,
      on: ra.id == aa.resource_attempt_id,
      join: access in ResourceAccess,
      on: access.id == ra.resource_access_id,
      where:
        aa.id == ^attempt.id and aa.attempt_guid == ^attempt.attempt_guid and
          access.section_id == ^section.id,
      select: %{
        lifecycle_state: aa.lifecycle_state,
        user_id: access.user_id,
        resource_id: access.resource_id,
        resource_access_id: access.id
      },
      lock: "FOR UPDATE OF a0"
    )
    |> Repo.one()
    |> case do
      %{lifecycle_state: :submitted} = owner -> {:ok, owner}
      _ -> {:error, :not_pending}
    end
  end

  defp scorable_part_attempts(attempt) do
    attempt.attempt_guid
    |> Core.get_latest_part_attempts()
    |> ManualGrading.filter_part_attempts_for_manual_grading(attempt)
    |> case do
      [] -> {:error, :no_scorable_part_attempts}
      part_attempts -> {:ok, part_attempts}
    end
  end

  # This function takes a list of part attempts and a map of score feedbacks from the UI
  # and converts them to a list of client evaluations that can be used to
  # to evaluate these part attempts via ApplyClientEvaluation.apply/5
  defp to_client_evaluations(part_attempts, score_feedbacks_map) do
    Enum.filter(part_attempts, fn pa ->
      pa.grading_approach == :manual and pa.lifecycle_state == :submitted
    end)
    |> Enum.map(fn pa ->
      case Map.get(score_feedbacks_map, pa.attempt_guid) do
        %{score: score, out_of: out_of, feedback: feedback} ->
          input =
            case Map.get(pa, :response) do
              %{input: input} -> input
              _ -> %{}
            end

          %{
            attempt_guid: pa.attempt_guid,
            client_evaluation: %ClientEvaluation{
              input: input,
              feedback: %{content: wrap_in_paragraphs(feedback)},
              score: score,
              out_of: out_of
            }
          }

        _ ->
          nil
      end
    end)
    |> Enum.filter(fn client_eval -> client_eval != nil end)
  end

  # Restores the original response structure for part attempts after manual scoring
  defp restore_original_responses(original_part_attempts) do
    part_inputs =
      Enum.map(original_part_attempts, fn part_attempt ->
        %{attempt_guid: part_attempt.attempt_guid, response: part_attempt.response}
      end)

    case ActivityLifecycle.save_student_input(part_inputs) do
      {:ok, _} -> :ok
      {:error, error} -> {:error, {:restore_responses_failed, error}}
    end
  end

  defp record_part_scores(context, section, owner, attempt, manual_part_attempts) do
    scored = Map.new(Core.get_latest_part_attempts(attempt.attempt_guid), &{&1.attempt_guid, &1})

    proposals =
      Enum.map(manual_part_attempts, fn before ->
        %{
          event_type: :manual_scoring_applied,
          entity: {:part_attempt, before.attempt_guid, %{}},
          scope: Support.scope(section, owner.resource_id),
          affected: {:user, owner.user_id},
          event_key: "part_attempt:#{key_segment(before.attempt_guid)}:manual_scoring_applied",
          changes: score_changes(before, Map.get(scored, before.attempt_guid, before)),
          details: %{
            "attempt_guid" => attempt.resource_attempt_guid,
            "resource_access_id" => owner.resource_access_id
          }
        }
      end)

    Support.record_many(context, proposals)
  end

  ## Stale attempts and submissions on a learner's behalf

  def resolve_stale_attempt(%Context{} = context, %Section{} = section, attempt) do
    Support.transaction(fn ->
      with {:ok, owner} <- lock_attempt(section, attempt),
           before <- attempt_state(owner.resource_access_id, attempt.resource_attempt_guid),
           :ok <- roll_up(attempt.attempt_guid),
           {:ok, grade_update} <-
             finalize_resource_attempt(section, attempt.graded, attempt.resource_attempt_guid),
           :ok <-
             record_finalization(
               context,
               :stale_attempt_resolved,
               section,
               owner,
               attempt.resource_attempt_guid,
               before
             ) do
        {:ok, {Repo.get(ResourceAccess, owner.resource_access_id), grade_update}}
      end
    end)
    |> broadcast_grade_update()
  end

  # Locks the activity attempt of `section` and returns the learner and page it belongs to
  defp lock_attempt(section, attempt) do
    from(aa in ActivityAttempt,
      join: ra in ResourceAttempt,
      on: ra.id == aa.resource_attempt_id,
      join: access in ResourceAccess,
      on: access.id == ra.resource_access_id,
      where:
        aa.id == ^attempt.id and aa.attempt_guid == ^attempt.attempt_guid and
          ra.attempt_guid == ^attempt.resource_attempt_guid and access.section_id == ^section.id,
      select: %{
        user_id: access.user_id,
        resource_id: access.resource_id,
        resource_access_id: access.id
      },
      lock: "FOR UPDATE OF a0"
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      owner -> {:ok, owner}
    end
  end

  def submit_attempt_for_learner(
        %Context{} = context,
        %Section{} = section,
        %{user_id: user_id, resource_id: resource_id, attempt_guid: attempt_guid},
        datashop_session_id
      ) do
    Support.transaction(fn ->
      with {:ok, access} <- Support.lock_access(section, user_id, resource_id),
           {:ok, _attempt} <- fetch_resource_attempt(access, attempt_guid),
           before <- attempt_state(access.id, attempt_guid),
           {:ok, summary} <- finalize(section, attempt_guid, datashop_session_id),
           owner <- %{user_id: user_id, resource_id: resource_id, resource_access_id: access.id},
           :ok <-
             record_finalization(
               context,
               :attempt_submitted_for_learner,
               section,
               owner,
               attempt_guid,
               before
             ) do
        {:ok, summary}
      end
    end)
  end

  defp fetch_resource_attempt(access, attempt_guid) do
    case Repo.get_by(ResourceAttempt, attempt_guid: attempt_guid, resource_access_id: access.id) do
      nil -> {:error, :not_found}
      attempt -> {:ok, attempt}
    end
  end

  defp finalize(section, attempt_guid, datashop_session_id) do
    case PageLifecycle.finalize(section.slug, attempt_guid, datashop_session_id) do
      {:ok, summary} -> {:ok, summary}
      {:error, reason} -> {:error, reason}
      other -> {:error, other}
    end
  end

  # The resource score and the attempt's state a finalization may change
  defp attempt_state(resource_access_id, resource_attempt_guid) do
    access = Repo.get(ResourceAccess, resource_access_id)
    attempt = Repo.get_by(ResourceAttempt, attempt_guid: resource_attempt_guid)

    %{
      score: access.score,
      out_of: access.out_of,
      lifecycle_state: attempt && attempt.lifecycle_state,
      attempt_number: attempt && attempt.attempt_number
    }
  end

  defp record_finalization(context, event_type, section, owner, resource_attempt_guid, before) do
    after_state = attempt_state(owner.resource_access_id, resource_attempt_guid)

    Support.record(context, %{
      event_type: event_type,
      entity: {:resource_attempt, resource_attempt_guid, %{}},
      scope: Support.scope(section, owner.resource_id),
      affected: {:user, owner.user_id},
      event_key: "attempt:#{key_segment(resource_attempt_guid)}:#{event_type}",
      changes:
        Changes.diff(
          Map.take(before, [:score, :out_of, :lifecycle_state]),
          Map.take(after_state, [:score, :out_of, :lifecycle_state]),
          Fields.learner_record()
        ),
      details: %{
        "attempt_guid" => resource_attempt_guid,
        "attempt_number" => before.attempt_number,
        "resource_access_id" => owner.resource_access_id
      }
    })
  end

  ## Roll-up and finalization

  defp roll_up(activity_attempt_guid) do
    case RollUp.rollup_evaluated(activity_attempt_guid) do
      :ok -> :ok
      :error -> {:error, :rollup_failed}
    end
  end

  # Returns the grade update job the finalization queued, if any, so that its `:queued`
  # broadcast runs after the transaction commits
  defp finalize_resource_attempt(section, graded, resource_attempt_guid) do
    case maybe_finalize_resource_attempt(section, graded, resource_attempt_guid) do
      {:ok, {:grade_update, _section_id, _resource_access_id, _job} = grade_update} ->
        {:ok, grade_update}

      {:ok, _} ->
        {:ok, nil}

      :ok ->
        {:ok, nil}

      {:error, reason} ->
        {:error, reason}

      other ->
        {:error, other}
    end
  end

  defp broadcast_grade_update({:ok, {result, nil}}), do: {:ok, result}

  defp broadcast_grade_update({:ok, {result, {:grade_update, section_id, access_id, job}}}) do
    GradeUpdateWorker.broadcast_queued(section_id, access_id, job)
    {:ok, result}
  end

  defp broadcast_grade_update(error), do: error

  defp maybe_finalize_resource_attempt(section, false, resource_attempt_guid) do
    resource_attempt =
      Core.get_resource_attempt(attempt_guid: resource_attempt_guid)
      |> Repo.preload(:revision)

    case resource_attempt do
      %ResourceAttempt{lifecycle_state: :submitted, resource_access_id: resource_access_id} ->
        resource_access = Repo.get(ResourceAccess, resource_access_id)

        effective_settings =
          Settings.get_combined_settings(
            resource_attempt.revision,
            section.id,
            resource_access.user_id
          )

        case Graded.roll_up_activities_to_resource_attempt(resource_attempt, effective_settings) do
          {:ok, _resource_attempt} -> {:ok, resource_attempt_guid}
          other -> other
        end

      _ ->
        {:ok, resource_attempt_guid}
    end
  end

  defp maybe_finalize_resource_attempt(section, true, resource_attempt_guid) do
    resource_attempt =
      Core.get_resource_attempt(attempt_guid: resource_attempt_guid)
      |> Repo.preload(:revision)

    resource_access = Repo.get(ResourceAccess, resource_attempt.resource_access_id)

    effective_settings =
      Settings.get_combined_settings(
        resource_attempt.revision,
        section.id,
        resource_access.user_id
      )

    case Graded.roll_up_activities_to_resource_attempt(resource_attempt, effective_settings) do
      {:ok,
       %ResourceAttempt{
         id: resource_attempt_id,
         lifecycle_state: :evaluated,
         revision: revision,
         resource_access_id: resource_access_id,
         was_late: was_late
       }} ->
        case RewardHandoff.record_if_active_thompson(resource_attempt_id, section.id) do
          :ok -> :ok
          {:error, reason} -> Repo.rollback({:reward_processing_failed, reason})
        end

        resource_access = Repo.get(ResourceAccess, resource_access_id)

        effective_settings =
          Settings.get_combined_settings(revision, section.id, resource_access.user_id)

        Graded.roll_up_resource_attempts_to_access(
          effective_settings,
          section.slug,
          resource_access_id,
          was_late
        )
        |> maybe_initiate_grade_passback(section)

      e ->
        e
    end
  end

  defp maybe_initiate_grade_passback({:ok, %ResourceAccess{id: resource_access_id}}, %Section{
         id: section_id,
         grade_passback_enabled: true
       }) do
    case GradeUpdateWorker.enqueue(section_id, resource_access_id, :inline) do
      {:ok, job} -> {:ok, {:grade_update, section_id, resource_access_id, job}}
      error -> error
    end
  end

  defp maybe_initiate_grade_passback(other, _), do: other

  defp wrap_in_paragraphs(text) do
    String.split(text, "\n")
    |> Enum.map(fn text -> %{type: "p", children: [%{text: text}]} end)
  end

  ## Helpers

  defp score_changes(before, after_state) do
    Changes.diff(
      %{score: before.score, out_of: before.out_of},
      %{score: after_state.score, out_of: after_state.out_of},
      Fields.learner_record()
    )
  end

  # Event key segments only allow lowercase letters, digits, underscores, and hyphens
  defp key_segment(value),
    do: value |> to_string() |> String.downcase() |> String.replace(~r/[^a-z0-9_\-]/, "_")
end
