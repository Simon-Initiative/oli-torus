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
      when is_binary(selection_id) and is_list(elements) do
    elements
    |> Enum.find_value(&find_bank_selection(&1, selection_id))
    |> selection_points()
  end

  def bank_average_points(_, _, _), do: nil

  @doc "Returns the selection ID for a scoreable bank activity using Average."
  def bank_average_selection_id(%ActivityAttempt{
        selection_id: selection_id,
        scoreable: true,
        revision: %{scoring_strategy_id: @average_strategy_id}
      })
      when is_binary(selection_id),
      do: selection_id

  def bank_average_selection_id(_), do: nil

  @doc "Indexes the pinned page's bank points when bulk grading has eligible activities."
  def bank_average_points_by_selection(activity_attempts, %{content: %{"model" => elements}})
      when is_list(elements) do
    case Enum.any?(activity_attempts, &bank_average_selection_id/1) do
      true -> Enum.reduce(elements, %{}, &index_bank_selection/2)
      false -> %{}
    end
  end

  def bank_average_points_by_selection(_, _), do: %{}

  defp selection_points(%{"pointsPerActivity" => points}) when is_number(points) and points >= 0,
    do: points

  defp selection_points(%{"pointsPerActivity" => _invalid}), do: nil
  defp selection_points(%{}), do: 1
  defp selection_points(nil), do: nil

  defp find_bank_selection(%{"type" => "selection", "id" => id} = selection, id), do: selection

  defp find_bank_selection(element, id) do
    Enum.find_value(bank_selection_children(element), &find_bank_selection(&1, id))
  end

  defp index_bank_selection(%{"type" => "selection", "id" => id} = selection, points_by_id)
       when is_binary(id),
       do: Map.put_new(points_by_id, id, selection_points(selection))

  defp index_bank_selection(element, points_by_id),
    do: Enum.reduce(bank_selection_children(element), points_by_id, &index_bank_selection/2)

  defp bank_selection_children(%{"type" => _, "children" => children} = element)
       when is_list(children) do
    case PageContent.is_resource_group?(element) do
      true -> children
      false -> []
    end
  end

  defp bank_selection_children(_), do: []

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

  @doc """
  Evaluates activity parts. Bulk finalization can supply already-resolved bank points.
  """
  def do_evaluate_submissions(
        activity_attempt,
        part_inputs,
        part_attempts,
        effective_settings \\ nil,
        bank_points \\ :lookup
      )

  def do_evaluate_submissions(activity_attempt, part_inputs, part_attempts, nil, bank_points) do
    effective_settings =
      Oli.Delivery.Settings.get_combined_settings(activity_attempt.resource_attempt)

    do_evaluate_submissions(
      activity_attempt,
      part_inputs,
      part_attempts,
      effective_settings,
      bank_points
    )
  end

  def do_evaluate_submissions(
        %ActivityAttempt{
          resource_attempt: resource_attempt,
          attempt_number: attempt_number,
          out_of: activity_out_of
        } = activity_attempt,
        part_inputs,
        part_attempts,
        effective_settings,
        bank_points
      ) do
    activity_model = select_model(activity_attempt)

    evaluations =
      case Model.parse(activity_model) do
        {:ok, %Model{parts: parts, rules: []}} ->
          # We need to tie the attempt_guid from the part_inputs to the attempt_guid
          # from the %PartAttempt, and then the part id from the %PartAttempt to the
          # part id in the parsed model.
          part_map = Enum.reduce(parts, %{}, fn p, m -> Map.put(m, p.id, p) end)

          bank_points = bank_points_for_evaluation(activity_attempt, parts, bank_points)
          {scale_factor, part_maxima} = scoring_scale(parts, activity_out_of, bank_points)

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
            |> set_average_bank_part_maximum(part_maxima, scale_factor)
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
         [_, _ | _],
         :lookup
       )
       when is_binary(selection_id) do
    resource_attempt = Repo.preload(resource_attempt, :revision)
    bank_average_points(selection_id, @average_strategy_id, resource_attempt.revision.content)
  end

  defp bank_points_for_evaluation(_, [_, _ | _], bank_points) when is_number(bank_points),
    do: bank_points

  defp bank_points_for_evaluation(_, _, _), do: nil

  defp part_maximum(part) do
    Enum.reduce(part.responses, max(part.out_of || 0, 0), fn response, maximum ->
      max(maximum, response.score)
    end)
  end

  defp scoring_scale(parts, activity_out_of, nil) do
    total = Enum.reduce(parts, 0, fn part, total -> total + part_maximum(part) end)
    {scale_factor(activity_out_of, total), nil}
  end

  # Average rolls up using the largest part maximum. Applying one factor to
  # all parts preserves their percentages while scaling that maximum to the
  # selector's points.
  defp scoring_scale(parts, _activity_out_of, bank_points) do
    part_maxima = Map.new(parts, fn part -> {part.id, part_maximum(part)} end)
    {scale_factor(bank_points, Enum.max(Map.values(part_maxima))), part_maxima}
  end

  defp scale_factor(points, maximum) when is_number(points) and maximum > 0,
    do: points / maximum

  defp scale_factor(_, _), do: 1.0

  # Some evaluation outcomes report only the response-score maximum. Preserve
  # the fraction earned when reporting it out of the scaled authored maximum.
  defp set_average_bank_part_maximum({:ok, %FeedbackAction{} = action}, part_maxima, scale_factor)
       when is_map(part_maxima) do
    part_maximum = Map.fetch!(part_maxima, action.part_id) * scale_factor
    {:ok, rescale_score(action, part_maximum)}
  end

  defp set_average_bank_part_maximum(result, _, _), do: result
end
