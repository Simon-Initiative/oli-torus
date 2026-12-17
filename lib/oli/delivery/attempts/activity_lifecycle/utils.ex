defmodule Oli.Delivery.Attempts.ActivityLifecycle.Utils do
  alias Oli.Delivery.Attempts.Core.{ActivityAttempt}
  alias Oli.Activities.Model
  alias Oli.Delivery.Evaluation.{EvaluationContext, Standard}
  alias Oli.Delivery.Evaluation.Actions.FeedbackAction
  alias Oli.Delivery.Evaluation.ExplanationContext
  alias Oli.Delivery.Evaluation.Explanation
  alias Oli.Repo
  alias Oli.Resources.{PageContent, ScoringStrategy}

  import Oli.Delivery.Attempts.Core

  @average_strategy_id ScoringStrategy.get_id_by_type("average")

  @doc """
  Returns the selector's configured points for an Average-scored bank activity.

  The page revision belongs to the resource attempt so the lookup remains stable
  across retries, even when grading has already overwritten the activity's out_of.
  """
  def bank_average_points(
        selection_id,
        @average_strategy_id,
        %{"model" => elements}
      )
      when is_binary(selection_id) do
    case Enum.find_value(elements, &find_bank_selection(&1, selection_id)) do
      %{"pointsPerActivity" => points} when is_number(points) and points >= 0 -> points
      %{"pointsPerActivity" => _invalid} -> nil
      %{} -> 1
      nil -> nil
    end
  end

  def bank_average_points(_, _, _), do: nil

  defp find_bank_selection(%{"type" => "selection", "id" => id} = selection, id), do: selection

  defp find_bank_selection(%{"children" => children} = element, id) when is_list(children) do
    if PageContent.is_resource_group?(element),
      do: Enum.find_value(children, &find_bank_selection(&1, id))
  end

  defp find_bank_selection(_, _), do: nil

  @doc """
  Reports an existing score out of a new maximum while preserving the fraction earned.
  A nil maximum leaves the result on its existing scale.
  """
  def rescale_score(result, nil), do: result

  def rescale_score(%{out_of: maximum} = result, maximum), do: result

  def rescale_score(%{score: score, out_of: out_of} = result, maximum)
      when is_number(score) and is_number(out_of) and out_of > 0 do
    %{result | score: score / out_of * maximum, out_of: maximum}
  end

  def rescale_score(result, maximum), do: %{result | score: 0.0, out_of: maximum}

  # Filters out part_inputs whose attempts have already been evaluated.  This step
  # simply lowers the burden on an activity client for having to manage this - as
  # they now can instead just choose to always submit for evaluation all parts.
  def filter_already_evaluated(part_inputs, part_attempts) do
    already_evaluated =
      Enum.filter(part_attempts, fn p -> p.lifecycle_state == :evaluated end)
      |> Enum.map(fn e -> e.attempt_guid end)
      |> MapSet.new()

    Enum.filter(part_inputs, fn %{attempt_guid: attempt_guid} ->
      !MapSet.member?(already_evaluated, attempt_guid)
    end)
  end

  def do_evaluate_submissions(
        activity_attempt,
        part_inputs,
        part_attempts,
        effective_settings \\ nil
      )

  def do_evaluate_submissions(activity_attempt, part_inputs, part_attempts, nil) do
    effective_settings =
      Oli.Delivery.Settings.get_combined_settings(activity_attempt.resource_attempt)

    do_evaluate_submissions(activity_attempt, part_inputs, part_attempts, effective_settings)
  end

  def do_evaluate_submissions(
        %ActivityAttempt{
          resource_attempt: resource_attempt,
          attempt_number: attempt_number,
          out_of: activity_out_of
        } = activity_attempt,
        part_inputs,
        part_attempts,
        effective_settings
      ) do
    activity_model = select_model(activity_attempt)

    evaluations =
      case Model.parse(activity_model) do
        {:ok, %Model{parts: parts, rules: []}} ->
          # We need to tie the attempt_guid from the part_inputs to the attempt_guid
          # from the %PartAttempt, and then the part id from the %PartAttempt to the
          # part id in the parsed model.
          part_map = Enum.reduce(parts, %{}, fn p, m -> Map.put(m, p.id, p) end)

          bank_points = bank_points_for_evaluation(activity_attempt, parts)
          part_maxima = Map.new(parts, fn part -> {part.id, part_maximum(part)} end)

          scale_factor =
            determine_scale_factor(Map.values(part_maxima), activity_out_of, bank_points)

          attempt_map =
            Enum.reduce(part_attempts, %{}, fn p, m -> Map.put(m, p.attempt_guid, p) end)

          # flat map the results since the results may contain an additional explanation action
          part_inputs
          |> Enum.filter(fn %{attempt_guid: attempt_guid} ->
            Map.has_key?(attempt_map, attempt_guid)
          end)
          |> Enum.map(fn %{attempt_guid: attempt_guid, input: input} ->
            attempt = Map.get(attempt_map, attempt_guid)
            part = Map.get(part_map, attempt.part_id)

            context = %EvaluationContext{
              resource_attempt_number: resource_attempt.attempt_number,
              activity_attempt_number: attempt_number,
              activity_attempt_guid: activity_attempt.attempt_guid,
              part_attempt_number: attempt.attempt_number,
              part_attempt_guid: attempt.attempt_guid,
              page_id: effective_settings.resource_id,
              input: input.input
            }

            Standard.perform(attempt_guid, context, part, scale_factor)
            |> set_average_bank_part_maximum(bank_points, part_maxima[part.id] * scale_factor)
            |> Explanation.maybe_set_feedback_action_explanation(%ExplanationContext{
              part: part,
              part_attempt: attempt,
              activity_attempt: activity_attempt,
              resource_attempt: resource_attempt,
              resource_revision: resource_attempt.revision,
              effective_settings: effective_settings
            })
          end)

        _ ->
          []
      end

    {:ok, evaluations}
  end

  defp bank_points_for_evaluation(
         %ActivityAttempt{
           selection_id: selection_id,
           revision: %{scoring_strategy_id: @average_strategy_id},
           resource_attempt: resource_attempt
         },
         [_, _ | _]
       )
       when is_binary(selection_id) do
    resource_attempt = Repo.preload(resource_attempt, :revision)
    bank_average_points(selection_id, @average_strategy_id, resource_attempt.revision.content)
  end

  defp bank_points_for_evaluation(_, _), do: nil

  defp part_maximum(part) do
    Enum.reduce(part.responses, max(part.out_of || 0, 0), fn response, maximum ->
      max(maximum, response.score)
    end)
  end

  # Average rolls up using the largest part maximum. Applying one factor to
  # all parts preserves their percentages while scaling that maximum to the
  # selector's points.
  defp determine_scale_factor(part_maxima, activity_out_of, nil),
    do: scale_factor(activity_out_of, Enum.sum(part_maxima))

  defp determine_scale_factor(part_maxima, _activity_out_of, bank_points),
    do: scale_factor(bank_points, Enum.max(part_maxima))

  defp scale_factor(points, maximum) when is_number(points) and maximum > 0,
    do: points / maximum

  defp scale_factor(_, _), do: 1.0

  # Some evaluation outcomes report only the response-score maximum. Preserve
  # the fraction earned when reporting it out of the scaled authored maximum.
  defp set_average_bank_part_maximum({:ok, %FeedbackAction{} = action}, bank_points, part_maximum)
       when is_number(bank_points),
       do: {:ok, rescale_score(action, part_maximum)}

  defp set_average_bank_part_maximum(result, _, _), do: result
end
