defmodule Oli.Delivery.Attempts.TargetedActivityTest do
  use Oli.DataCase

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Activities
  alias Oli.Delivery.Attempts.ActivityLifecycle
  alias Oli.Delivery.Attempts.ActivityLifecycle.Evaluate
  alias Oli.Delivery.Attempts.Core
  alias Oli.Delivery.Attempts.Core.ActivityAttempt
  alias Oli.Delivery.Attempts.Core.StudentInput
  alias Oli.Delivery.Attempts.PageLifecycle
  alias Oli.Delivery.Attempts.PageLifecycle.FinalizationSummary
  alias Oli.Delivery.Sections
  alias Oli.Repo
  alias Oli.Resources.ScoringStrategy

  defp load_targeted_activity_content do
    __DIR__
    |> Path.join("targeted_activity.json")
    |> File.read!()
    |> Jason.decode!()
  end

  defp setup_targeted_activity(tags) do
    activity_type_id = Activities.get_registration_by_slug("oli_multi_input").id
    content = load_targeted_activity_content()

    content =
      case tags do
        %{first_part_maximum: maximum} ->
          update_in(content, ["authoring", "parts", Access.at(0), "outOf"], fn _ -> maximum end)

        _ ->
          content
      end

    map =
      Seeder.base_project_with_resource2()
      |> Seeder.create_section()
      |> Seeder.add_user(%{}, :user1)
      |> Seeder.add_activity(
        %{
          title: "targeted activity",
          content: content,
          scope: Map.get(tags, :activity_scope, "banked"),
          activity_type_id: activity_type_id,
          scoring_strategy_id: ScoringStrategy.get_id_by_type(Map.get(tags, :strategy, "total"))
        },
        :targeted_activity
      )

    map =
      case tags do
        %{embedded_sibling: true} ->
          Seeder.add_activity(
            map,
            %{
              title: "embedded sibling",
              content: content,
              scope: "embedded",
              activity_type_id: activity_type_id,
              scoring_strategy_id: ScoringStrategy.get_id_by_type("total")
            },
            :embedded_sibling
          )

        _ ->
          map
      end

    Seeder.ensure_published(map.publication.id)

    selection = %{
      "type" => "selection",
      "id" => "bank-selection-1",
      "count" => 1,
      "logic" => %{"conditions" => nil}
    }

    selection =
      case Map.get(tags, :points, 8) do
        nil -> selection
        points -> Map.put(selection, "pointsPerActivity", points)
      end

    elements =
      case tags do
        %{embedded_sibling: true} ->
          [
            selection,
            %{
              "type" => "activity-reference",
              "activity_id" => map.embedded_sibling.revision.resource_id
            }
          ]

        %{activity_scope: "embedded"} ->
          [
            %{
              "type" => "activity-reference",
              "activity_id" => map.targeted_activity.revision.resource_id
            }
          ]

        %{nested_selection: true} ->
          inner = %{"type" => "group", "id" => "inner-group", "children" => [selection]}
          [%{"type" => "group", "id" => "outer-group", "children" => [inner]}]

        _ ->
          [selection]
      end

    map =
      Seeder.add_page(
        map,
        %{
          title: "graded bank selection page",
          graded: true,
          batch_scoring: Map.get(tags, :batch_scoring, true),
          content: %{"model" => elements}
        },
        :container,
        :graded_page
      )
      |> Seeder.create_section_resources()

    {:ok, map}
  end

  defp start_attempt(%{
         graded_page: %{revision: revision},
         section: section,
         user1: user,
         targeted_activity: targeted_activity
       }) do
    Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])

    effective_settings =
      Oli.Delivery.Settings.get_combined_settings(revision, section.id, user.id)

    activity_provider = &Oli.Delivery.ActivityProvider.provide/6
    datashop_session_id = UUID.uuid4()

    Core.track_access(revision.resource_id, section.id, user.id)

    {:ok,
     %PageLifecycle.AttemptState{
       resource_attempt: resource_attempt,
       attempt_hierarchy: attempt_hierarchy
     }} =
      PageLifecycle.start(
        revision.slug,
        section.slug,
        datashop_session_id,
        user,
        effective_settings,
        activity_provider
      )

    {activity_attempt, part_attempts} =
      attempt_hierarchy
      |> Map.values()
      |> Enum.find(fn {attempt, _} ->
        attempt.resource_id == targeted_activity.revision.resource_id
      end)

    {resource_attempt, activity_attempt, part_attempts, datashop_session_id}
  end

  describe "bank selection grading" do
    setup [:setup_tags, :setup_targeted_activity]

    @tag isolation: "serializable"
    test "finalize evaluates bank-selected activity using pointsPerActivity",
         %{section: section, targeted_activity: targeted_activity} = context do
      {resource_attempt, activity_attempt, part_attempts, datashop_session_id} =
        start_attempt(context)

      assert activity_attempt.resource_id == targeted_activity.revision.resource_id

      part1_attempt = Map.fetch!(part_attempts, "1")
      part2_attempt = Map.fetch!(part_attempts, "3677703835")

      {:ok, _} =
        ActivityLifecycle.save_student_input([
          %{
            attempt_guid: part1_attempt.attempt_guid,
            response: %{input: "1s^2 2s^2 2p^3"}
          }
        ])

      # Answer part 2 in a way that trips the first response, the non-targeted one, whose
      # score is 1.  Originally, this part would have scored 1 out of 4, but new logic
      # should award full points to account for a bad model (where a "correct" targeted response
      # has a higher score than the correct, non-targeted response).
      {:ok, _} =
        ActivityLifecycle.save_student_input([
          %{
            attempt_guid: part2_attempt.attempt_guid,
            response: %{input: "1s^2 2s^2 2p^6 3s^2 3p^1"}
          }
        ])

      {:ok, %FinalizationSummary{resource_access: access}} =
        PageLifecycle.finalize(section.slug, resource_attempt.attempt_guid, datashop_session_id)

      updated_activity_attempt =
        Repo.get_by!(ActivityAttempt, attempt_guid: activity_attempt.attempt_guid)

      assert updated_activity_attempt.lifecycle_state == :evaluated
      assert updated_activity_attempt.out_of == 8.0
      assert updated_activity_attempt.score == 8.0
      assert access.out_of == 8.0
      assert access.score == 8.0
    end

    @tag isolation: "serializable", strategy: "average", points: 2
    test "finalize retains the bank value and scales part scores under Average",
         %{section: section} = context do
      {resource_attempt, activity_attempt, part_attempts, datashop_session_id} =
        start_attempt(context)

      page_revision = context.graded_page.revision
      {:ok, model} = activity_attempt |> Core.select_model() |> Activities.Model.parse()

      assert %{partScoringStrategyId: 1, bankAveragePoints: 2} =
               Activities.State.ActivityState.from_attempt(
                 activity_attempt,
                 Map.values(part_attempts),
                 model,
                 resource_attempt,
                 page_revision,
                 %Oli.Delivery.Settings.Combined{}
               )

      assert %{partScoringStrategyId: 1, bankAveragePoints: 2} =
               Activities.State.from_attempts(
                 %{activity_attempt.resource_id => {activity_attempt, part_attempts}},
                 resource_attempt,
                 page_revision,
                 %Oli.Delivery.Settings.Combined{}
               )[activity_attempt.resource_id]

      {:ok, _} =
        ActivityLifecycle.save_student_input([
          %{
            attempt_guid: part_attempts["3677703835"].attempt_guid,
            response: %{input: "1s^2 2s^2 2p^6 3s^2 3p^1"}
          }
        ])

      {:ok, %FinalizationSummary{resource_access: access}} =
        PageLifecycle.finalize(section.slug, resource_attempt.attempt_guid, datashop_session_id)

      parts = Core.get_latest_part_attempts(activity_attempt.attempt_guid)
      assert %{score: 2.0, out_of: 2.0} = Enum.find(parts, &(&1.part_id == "3677703835"))
      assert %{score: +0.0, out_of: 2.0} = Enum.find(parts, &(&1.part_id == "1"))
      assert %{score: 1.0, out_of: 2.0} = Core.get_activity_attempt_by(id: activity_attempt.id)
      assert %{score: 1.0, out_of: 2.0} = access
    end

    @tag isolation: "serializable", strategy: "average", points: 2, first_part_maximum: 2
    test "finalize retains the bank value when a part was scored before the fix",
         %{section: section} = context do
      {resource_attempt, activity_attempt, part_attempts, datashop_session_id} =
        start_attempt(context)

      # The old divisor was 2 + 4, so a fully correct four-point part scored 4/3.
      part_attempts["3677703835"]
      |> Ecto.Changeset.change(score: 4 / 3, out_of: 4 / 3, lifecycle_state: :evaluated)
      |> Repo.update!()

      {:ok, %FinalizationSummary{resource_access: access}} =
        PageLifecycle.finalize(section.slug, resource_attempt.attempt_guid, datashop_session_id)

      assert %{score: 1.0, out_of: 2.0} = Core.get_activity_attempt_by(id: activity_attempt.id)
      assert %{score: 1.0, out_of: 2.0} = access
    end

    @tag isolation: "serializable", strategy: "average", points: 2, nested_selection: true
    test "finalize restores bank points for a question graded before the fix",
         %{section: section} = context do
      {resource_attempt, activity_attempt, _, datashop_session_id} = start_attempt(context)
      now = DateTime.utc_now(:second)

      activity_attempt
      |> Ecto.Changeset.change(
        score: 0.25,
        out_of: 1.0,
        lifecycle_state: :evaluated,
        date_evaluated: now,
        date_submitted: now
      )
      |> Repo.update!()

      {:ok, %FinalizationSummary{resource_access: access}} =
        PageLifecycle.finalize(section.slug, resource_attempt.attempt_guid, datashop_session_id)

      assert %{score: 0.5, out_of: 2.0} = access
      assert %{score: 0.5, out_of: 2.0} = Repo.reload!(activity_attempt)
    end

    @tag isolation: "serializable",
         strategy: "average",
         points: 2,
         batch_scoring: false,
         embedded_sibling: true
    test "score-as-you-go restores an older bank aggregate when another question is submitted",
         %{section: section, embedded_sibling: sibling} = context do
      {resource_attempt, bank_attempt, _, datashop_session_id} = start_attempt(context)
      now = DateTime.utc_now(:second)

      bank_attempt
      |> Ecto.Changeset.change(
        score: 1.0,
        out_of: 1.0,
        aggregate_score: 0.25,
        aggregate_out_of: 1.0,
        lifecycle_state: :evaluated,
        date_evaluated: now,
        date_submitted: now
      )
      |> Repo.update!()

      sibling_attempt =
        resource_attempt.id
        |> Core.get_latest_activity_attempts()
        |> Enum.find(&(&1.resource_id == sibling.revision.resource_id))

      inputs =
        sibling_attempt.attempt_guid
        |> Core.get_latest_part_attempts()
        |> Enum.map(fn part ->
          input = if part.part_id == "1", do: "1s^2 2s^2 2p^3", else: "1s^2 2s^2 2p^6 3s^2 3p^1"
          %{attempt_guid: part.attempt_guid, input: %StudentInput{input: input}}
        end)

      assert {:ok, _} =
               Evaluate.evaluate_from_input(
                 section.slug,
                 sibling_attempt.attempt_guid,
                 inputs,
                 datashop_session_id
               )

      scored_sibling = Repo.reload!(sibling_attempt)
      assert scored_sibling.score == scored_sibling.out_of
      assert scored_sibling.score > 0

      expected_score = scored_sibling.score + 0.5
      expected_points = scored_sibling.out_of + 2.0

      assert %{score: ^expected_score, out_of: ^expected_points} = Repo.reload!(resource_attempt)

      assert %{score: ^expected_score, out_of: ^expected_points} =
               Repo.reload!(resource_attempt)
               |> Repo.preload(:resource_access)
               |> Map.fetch!(:resource_access)
    end

    for {label, points, expected_points} <- [{"configured", 2, 2.0}, {"default", nil, 1.0}] do
      @tag isolation: "serializable",
           strategy: "average",
           nested_selection: true,
           batch_scoring: false
      @tag points: points, expected_points: expected_points
      test "score-as-you-go retry retains the #{label} nested bank value when an older Best attempt wins",
           %{section: section, expected_points: expected_points} = context do
        {resource_attempt, activity_attempt, _, datashop_session_id} = start_attempt(context)

        # Simulate an attempt evaluated before strategy-aware bank scaling.
        old_maximum = expected_points / 2

        activity_attempt
        |> Ecto.Changeset.change(
          score: old_maximum,
          out_of: old_maximum,
          lifecycle_state: :evaluated
        )
        |> Repo.update!()

        {:ok, {retry, _model}} =
          ActivityLifecycle.reset_activity(
            section.slug,
            activity_attempt.attempt_guid,
            datashop_session_id
          )

        assert %{out_of: ^expected_points} =
                 Core.get_activity_attempt_by(attempt_guid: retry.attemptGuid)

        inputs =
          retry.attemptGuid
          |> Core.get_latest_part_attempts()
          |> Enum.map(fn part ->
            input = if part.part_id == "1", do: "1s^2 2s^2 2p^3", else: "incorrect"
            %{attempt_guid: part.attempt_guid, input: %StudentInput{input: input}}
          end)

        assert {:ok, _} =
                 Evaluate.evaluate_from_input(
                   section.slug,
                   retry.attemptGuid,
                   inputs,
                   datashop_session_id
                 )

        assert %{
                 score: ^old_maximum,
                 out_of: ^expected_points,
                 aggregate_score: ^expected_points,
                 aggregate_out_of: ^expected_points
               } =
                 Core.get_activity_attempt_by(attempt_guid: retry.attemptGuid)

        assert %{score: ^expected_points, out_of: ^expected_points} =
                 Repo.reload!(resource_attempt)
      end
    end
  end

  describe "individual multipart submission" do
    setup [:setup_tags, :setup_targeted_activity]

    for {scope, strategy} <- [{"embedded", "total"}, {"banked", "average"}] do
      @tag isolation: "serializable", activity_scope: scope, strategy: strategy, points: 2
      test "evaluates a multipart #{scope} question without a preloaded page revision",
           %{graded_page: %{revision: page}, section: section, user1: user, activity_scope: scope} =
             context do
        {_, activity_attempt, part_attempts, datashop_session_id} = start_attempt(context)
        part = part_attempts["3677703835"]

        assert {:ok, _} =
                 ActivityLifecycle.save_student_input([
                   %{
                     attempt_guid: part.attempt_guid,
                     response: %{input: "1s^2 2s^2 2p^6 3s^2 3p^1"}
                   }
                 ])

        # Match the associations loaded by the one-at-a-time Submit Response handler.
        attempt =
          Core.get_activity_attempt_by(attempt_guid: activity_attempt.attempt_guid)
          |> Repo.preload([:resource_attempt, :part_attempts, :revision])

        refute Ecto.assoc_loaded?(attempt.resource_attempt.revision)
        settings = Oli.Delivery.Settings.get_combined_settings(page, section.id, user.id)

        assert {:ok, _} =
                 Evaluate.update_part_attempts_for_activity(
                   attempt,
                   datashop_session_id,
                   settings
                 )

        scored_part = Core.get_part_attempt_by(attempt_guid: part.attempt_guid)
        assert scored_part.lifecycle_state == :evaluated
        assert scored_part.score == scored_part.out_of
        assert scored_part.score > 0

        if scope == "banked", do: assert(scored_part.out_of == 2.0)
      end
    end
  end
end
