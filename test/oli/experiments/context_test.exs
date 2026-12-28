defmodule Oli.Experiments.ContextTest do
  use Oli.DataCase

  import Oli.Factory

  alias Oli.Experiments
  alias Oli.Experiments.Audited, as: ExperimentsAudited

  alias Oli.Experiments.{
    CreateExperimentRequest,
    ExperimentDefinition,
    ExperimentAuthoringView,
    ExperimentError,
    ExperimentSectionParticipation,
    LifecycleRequest,
    Scope,
    UpdateExperimentRequest
  }

  alias Oli.Experiments.Schemas.{Assignment, Condition, Intervention, PolicyState}
  alias Oli.Authoring.Course.Project
  alias Oli.Institutions.Institution
  alias Oli.Repo
  alias Oli.Resources.ResourceType

  describe "audited commands" do
    setup do
      scope = project_scope()
      author = Repo.get!(Oli.Accounts.Author, scope.author_id)

      %{
        scope: scope,
        author: author,
        context: Oli.Auditing.Context.for_actor(author, source: :ui)
      }
    end

    test "creation records the status, conditions, and settings of the new experiment", %{
      scope: scope,
      author: author,
      context: context
    } do
      alternatives = alternatives_revision(scope.project_id)

      assert {:ok, %ExperimentDefinition{} = definition} =
               Oli.Experiments.Audited.create_experiment(
                 context,
                 graph_request(scope, alternatives)
               )

      event =
        assert_audited(:project_settings_changed, project_id: scope.project_id, actor: author)

      assert event.details == %{"experiment_id" => definition.id}
      assert event.changes["experiment_status"] == %{"operation" => "set", "after" => "draft"}

      assert [%{"label" => "A", "active" => true}, %{"label" => "B"}] =
               event.changes["experiment_conditions"]["after"]

      settings = event.changes["experiment_definition"]["after"]
      refute Map.has_key?(event.changes["experiment_definition"], "before")
      assert settings["name"] == "A/B Test"
      assert settings["algorithm"] == "weighted_random"
      assert settings["alternatives_title"] == "Decision Point"
      assert settings["sections"] == []

      assert [%{"page_title" => "Experiment placement", "content_element_id" => "placement"}] =
               settings["interventions"]
    end

    test "an edit records only the definition settings that changed, and a repeat records nothing",
         %{scope: scope, context: context} do
      {:ok, definition} =
        Oli.Experiments.Audited.create_experiment(
          context,
          graph_request(scope, alternatives_revision(scope.project_id))
        )

      request = %UpdateExperimentRequest{
        scope: %Scope{author_id: scope.author_id, project_id: scope.project_id},
        name: "Video vs. text"
      }

      assert {:ok, _} = Oli.Experiments.Audited.update_experiment(context, definition.id, request)
      assert {:ok, _} = Oli.Experiments.Audited.update_experiment(context, definition.id, request)

      assert [_created, edited] =
               audit_events(:project_settings_changed, project_id: scope.project_id)

      assert Map.keys(edited.changes) == ["experiment_definition"]
      assert edited.changes["experiment_definition"]["before"]["name"] == "A/B Test"
      assert edited.changes["experiment_definition"]["after"]["name"] == "Video vs. text"
    end

    test "condition availability and lifecycle changes record their own keys", %{
      scope: scope,
      context: context
    } do
      {:ok, definition} =
        Oli.Experiments.Audited.create_experiment(
          context,
          graph_request(scope, alternatives_revision(scope.project_id))
        )

      condition = Repo.get_by!(Condition, experiment_id: definition.id, condition_code: "a")

      assert {:ok, _} =
               Oli.Experiments.Audited.update_condition_availabilities(
                 context,
                 definition.id,
                 [%{id: condition.id, active: true, weight: 3.0}],
                 scope
               )

      assert {:ok, %ExperimentDefinition{state: :active}} =
               Oli.Experiments.Audited.transition_experiment(
                 context,
                 definition.id,
                 :activate,
                 lifecycle(scope)
               )

      assert [_created, weighted, activated] =
               audit_events(:project_settings_changed, project_id: scope.project_id)

      assert Map.keys(weighted.changes) == ["experiment_conditions"]
      assert hd(weighted.changes["experiment_conditions"]["after"])["weight"] == 3.0

      assert activated.changes == %{
               "experiment_status" => %{
                 "operation" => "set",
                 "before" => "draft",
                 "after" => "active"
               }
             }
    end

    test "removing draft configuration records the conditions and definition that changed", %{
      scope: scope,
      context: context
    } do
      {:ok, definition} =
        Oli.Experiments.Audited.create_experiment(
          context,
          graph_request(scope, alternatives_revision(scope.project_id))
        )

      [intervention] = Repo.all(from i in Intervention, where: i.experiment_id == ^definition.id)
      condition = Repo.get_by!(Condition, experiment_id: definition.id, condition_code: "b")

      assert {:ok, _} =
               Oli.Experiments.Audited.remove_intervention(
                 context,
                 definition.id,
                 intervention.id,
                 scope
               )

      assert {:ok, _} =
               Oli.Experiments.Audited.remove_condition(
                 context,
                 definition.id,
                 condition.id,
                 scope
               )

      assert [_created, without_intervention, without_condition] =
               audit_events(:project_settings_changed, project_id: scope.project_id)

      assert Map.keys(without_intervention.changes) == ["experiment_definition"]

      assert [_] =
               without_intervention.changes["experiment_definition"]["before"]["interventions"]

      assert without_intervention.changes["experiment_definition"]["after"]["interventions"] == []

      assert Map.keys(without_condition.changes) == ["experiment_conditions"]
      assert [%{"label" => "A"}] = without_condition.changes["experiment_conditions"]["after"]
    end

    test "a rejected change keeps its error and records nothing", %{
      scope: scope,
      context: context
    } do
      {:ok, definition} =
        Oli.Experiments.Audited.create_experiment(
          context,
          graph_request(scope, alternatives_revision(scope.project_id))
        )

      assert {:error, %ExperimentError{}} =
               Oli.Experiments.Audited.update_experiment(
                 context,
                 definition.id,
                 %UpdateExperimentRequest{scope: scope, algorithm: :thompson_sampling}
               )

      assert [_created] = audit_events(:project_settings_changed, project_id: scope.project_id)
    end

    test "success telemetry is emitted once the change and its event committed", %{
      scope: scope,
      context: context
    } do
      attach_authoring_telemetry()

      {:ok, definition} =
        Oli.Experiments.Audited.create_experiment(
          context,
          graph_request(scope, alternatives_revision(scope.project_id))
        )

      definition_id = definition.id

      assert_received {:authoring_telemetry, [:oli, :experiments, :authoring, :create],
                       %{experiment_id: ^definition_id}}

      assert {:ok, _} =
               Oli.Experiments.Audited.transition_experiment(
                 context,
                 definition.id,
                 :activate,
                 lifecycle(scope)
               )

      assert_received {:authoring_telemetry, [:oli, :experiments, :lifecycle, :transition],
                       %{experiment_id: ^definition_id}}
    end

    test "a creation whose event fails validation is rolled back", %{
      scope: scope,
      context: context
    } do
      alternatives = alternatives_revision(scope.project_id)
      definitions = Repo.aggregate(Oli.Experiments.Schemas.ExperimentDefinition, :count)

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Oli.Experiments.Audited.create_experiment(
                 invalid_audit_context(context),
                 graph_request(scope, alternatives)
               )

      assert Repo.aggregate(Oli.Experiments.Schemas.ExperimentDefinition, :count) == definitions
    end

    test "a change the audit insert rolls back emits no success telemetry", %{
      scope: scope,
      context: context
    } do
      alternatives = alternatives_revision(scope.project_id)
      attach_authoring_telemetry()
      reject_audit_inserts()

      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, %Oli.Auditing.Error{code: :insert_failed}} =
                 Oli.Experiments.Audited.create_experiment(
                   context,
                   graph_request(scope, alternatives)
                 )
      end)

      refute_received {:authoring_telemetry, [:oli, :experiments, :authoring, :create], _}
    end
  end

  describe "create_experiment/1" do
    test "creates an experiment through the public context boundary" do
      scope = valid_scope()
      alternatives = alternatives_revision(scope.project_id)

      assert {:ok, %ExperimentDefinition{} = definition} =
               scope
               |> graph_request(alternatives)
               |> Map.put(:description, "An A/B test")
               |> then(&ExperimentsAudited.create_experiment(author_audit_context(), &1))

      assert definition.id
      assert definition.uuid
      assert definition.project_id == scope.project_id
      assert definition.section_ids == [scope.section_id]
      assert definition.state == :draft
      refute private_schema?(definition)
    end

    test "rejects invalid cross-project publication scope" do
      scope = valid_scope()
      other_publication = insert(:publication)

      assert {:error, %ExperimentError{type: :invalid_scope, message: message}} =
               ExperimentsAudited.create_experiment(
                 author_audit_context(),
                 %CreateExperimentRequest{
                   scope: %{scope | publication_id: other_publication.id},
                   slug: "ab-test",
                   name: "A/B Test",
                   algorithm: :weighted_random
                 }
               )

      assert message == "publication does not belong to project"
    end

    test "rejects invalid cross-section and cross-enrollment scope" do
      scope = valid_scope()
      other_section = insert(:section)

      assert {:error, %ExperimentError{type: :invalid_scope, message: message}} =
               ExperimentsAudited.create_experiment(
                 author_audit_context(),
                 %CreateExperimentRequest{
                   scope: %{scope | section_id: other_section.id},
                   slug: "ab-test",
                   name: "A/B Test",
                   algorithm: :weighted_random
                 }
               )

      assert message in [
               "section does not belong to institution",
               "section does not belong to project"
             ]

      other_enrollment = insert(:enrollment)

      assert {:error, %ExperimentError{type: :invalid_scope, message: message}} =
               ExperimentsAudited.create_experiment(
                 author_audit_context(),
                 %CreateExperimentRequest{
                   scope: %{scope | enrollment_id: other_enrollment.id},
                   slug: "ab-test",
                   name: "A/B Test",
                   algorithm: :weighted_random
                 }
               )

      assert message in [
               "enrollment does not belong to section",
               "enrollment does not belong to user"
             ]
    end

    test "normalizes persistence validation errors to public error structs" do
      scope = valid_scope()
      alternatives = alternatives_revision(scope.project_id)
      request = graph_request(scope, alternatives)

      assert {:error, %ExperimentError{type: :persistence_error, details: %{errors: errors}}} =
               request
               |> Map.put(:slug, "")
               |> Map.put(:name, "")
               |> then(&ExperimentsAudited.create_experiment(author_audit_context(), &1))

      assert %{
               slug: ["can't be blank"],
               name: ["can't be blank"]
             } =
               errors
    end
  end

  describe "authoring graph APIs" do
    test "rejects authoring graph and Alternatives discovery for non-collaborators" do
      scope = project_scope()
      alternatives = alternatives_revision(scope.project_id)

      {:ok, definition} =
        ExperimentsAudited.create_experiment(
          author_audit_context(),
          graph_request(scope, alternatives)
        )

      outsider = insert(:author)
      outsider_scope = %{scope | author_id: outsider.id}

      assert {:error, %ExperimentError{type: :invalid_scope}} =
               Experiments.get_experiment_authoring_view(definition.id, outsider_scope)

      assert {:error, %ExperimentError{type: :invalid_scope}} =
               Experiments.list_available_alternatives(outsider_scope)
    end

    test "creates, lists, reads, activates, and archives a weighted random experiment graph" do
      scope = project_scope()
      alternatives = alternatives_revision(scope.project_id)

      refute Experiments.project_has_experiments?(scope.project_id)

      assert {:ok, [candidate]} = Experiments.list_available_alternatives(scope)

      assert candidate.alternatives_resource_id == alternatives.resource_id
      assert candidate.option_labels == %{"alt-a" => "A", "alt-b" => "B"}

      request = %{graph_request(scope, alternatives) | interventions: []}

      assert {:ok, %ExperimentDefinition{} = definition} =
               ExperimentsAudited.create_experiment(author_audit_context(), request)

      assert Experiments.project_has_experiments?(scope.project_id)

      assert definition.section_ids == []

      assert {:ok, [%ExperimentDefinition{id: experiment_id}]} =
               Experiments.list_project_experiments(scope)

      assert experiment_id == definition.id

      assert {:ok, %ExperimentAuthoringView{} = view} =
               Experiments.get_experiment_authoring_view(definition.id, scope)

      assert view.definition.id == definition.id
      assert view.definition.alternatives_resource_id == alternatives.resource_id
      assert Enum.map(view.conditions, & &1.condition_code) == ["a", "b"]
      assert view.interventions == []
      assert view.assignment_counts == %{}

      assert {:ok, %ExperimentDefinition{state: :active}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 definition.id,
                 :activate,
                 lifecycle(scope)
               )

      assert {:ok, %ExperimentDefinition{state: :archived}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 definition.id,
                 :archive,
                 lifecycle(scope)
               )

      refute Experiments.project_has_experiments?(scope.project_id)
    end

    test "creates a section-scoped experiment graph" do
      scope = %{valid_scope() | user_id: nil, enrollment_id: nil}
      alternatives = alternatives_revision(scope.project_id)

      assert {:ok, %ExperimentDefinition{} = definition} =
               ExperimentsAudited.create_experiment(
                 author_audit_context(),
                 graph_request(scope, alternatives)
               )

      assert definition.section_ids == [scope.section_id]
    end

    test "project authoring lists and reads experiments regardless of selected section count" do
      scope = project_scope()
      delivery_scope = runtime_scope(scope)
      alternatives = alternatives_revision(scope.project_id)
      selected_alternatives = alternatives_revision(scope.project_id)

      {:ok, unselected} =
        ExperimentsAudited.create_experiment(
          author_audit_context(),
          graph_request(scope, alternatives)
        )

      {:ok, selected} =
        ExperimentsAudited.create_experiment(
          author_audit_context(),
          scope
          |> graph_request(selected_alternatives)
          |> Map.put(:section_ids, [delivery_scope.section_id])
        )

      assert {:ok, definitions} = Experiments.list_project_experiments(scope)
      assert Enum.map(definitions, & &1.id) == [selected.id, unselected.id]

      assert {:ok, %ExperimentAuthoringView{definition: %{id: id}}} =
               Experiments.get_experiment_authoring_view(selected.id, scope)

      assert id == selected.id

      assert {:ok, %ExperimentAuthoringView{definition: %{id: unselected_id}}} =
               Experiments.get_experiment_authoring_view(unselected.id, scope)

      assert unselected_id == unselected.id
    end

    test "creates an experiment associated with multiple sections" do
      scope = %{valid_scope() | user_id: nil, enrollment_id: nil}
      project = Repo.get!(Project, scope.project_id)
      institution = Repo.get!(Institution, scope.institution_id)
      other_section = insert(:section, institution: institution, base_project: project)
      publication = Repo.get!(Oli.Publishing.Publications.Publication, scope.publication_id)

      insert(:section_project_publication,
        section: other_section,
        project: project,
        publication: publication
      )

      alternatives = alternatives_revision(scope.project_id)

      request =
        scope
        |> graph_request(alternatives)
        |> Map.put(:section_ids, [scope.section_id, other_section.id])

      assert {:ok, %ExperimentDefinition{} = definition} =
               ExperimentsAudited.create_experiment(author_audit_context(), request)

      assert Enum.sort(definition.section_ids) ==
               Enum.sort([scope.section_id, other_section.id])

      assert {:ok, %ExperimentAuthoringView{definition: scoped_definition}} =
               Experiments.get_experiment_authoring_view(
                 definition.id,
                 %{scope | section_id: other_section.id}
               )

      assert Enum.sort(scoped_definition.section_ids) ==
               Enum.sort([scope.section_id, other_section.id])
    end

    test "rejects invalid weighted random conditions" do
      scope = project_scope()
      alternatives = alternatives_revision(scope.project_id)

      request =
        graph_request(scope, alternatives, [
          %{condition_code: "alt-a", option_id: "alt-a", label: "A", weight: 0.0, active: true},
          %{condition_code: "alt-b", option_id: "alt-b", label: "B", weight: 0.0, active: true}
        ])

      assert {:error, %ExperimentError{type: :invalid_condition, message: message}} =
               ExperimentsAudited.create_experiment(author_audit_context(), request)

      assert message == "active condition weights must have a positive total"
    end

    test "rejects changing the assignment policy after creation" do
      scope = project_scope()
      alternatives = alternatives_revision(scope.project_id)

      {:ok, definition} =
        ExperimentsAudited.create_experiment(
          author_audit_context(),
          graph_request(scope, alternatives)
        )

      assert {:error, %ExperimentError{type: :invalid_condition, message: message}} =
               ExperimentsAudited.update_experiment(
                 author_audit_context(),
                 definition.id,
                 %UpdateExperimentRequest{
                   scope: scope,
                   algorithm: :thompson_sampling
                 }
               )

      assert message == "assignment policy cannot be changed after experiment creation"
    end

    test "rejects learner preference alternatives as experiment decision points" do
      scope = project_scope()
      alternatives = learner_preference_alternatives_revision(scope.project_id)

      assert {:error, %ExperimentError{type: :invalid_condition, message: message}} =
               ExperimentsAudited.create_experiment(
                 author_audit_context(),
                 graph_request(scope, alternatives)
               )

      assert message == "selected Alternatives Group is not experiment-controlled"
    end

    test "creates and activates a Thompson Sampling experiment with normalized adaptive config" do
      scope = project_scope()
      alternatives = alternatives_revision(scope.project_id)
      assessment = graded_page_revision(scope.project_id)

      request =
        graph_request(scope, alternatives)
        |> Map.put(:algorithm, :thompson_sampling)
        |> Map.update!(:interventions, fn [intervention] ->
          [
            Map.put(intervention, :assessment_binding, %{
              assessment_page_resource_id: assessment.resource_id,
              reward_threshold: Decimal.new(1)
            })
          ]
        end)

      assert {:ok, %ExperimentDefinition{} = definition} =
               ExperimentsAudited.create_experiment(author_audit_context(), request)

      assert definition.algorithm == :thompson_sampling

      {:ok, authoring_view} = Experiments.get_experiment_authoring_view(definition.id, scope)
      assert authoring_view.definition.reward_source == "assessment_page:normalized_score"
      assert authoring_view.definition.prior_alpha == 1.0
      assert authoring_view.definition.prior_beta == 1.0

      policy_state = Repo.get_by!(PolicyState, experiment_id: definition.id)
      assert policy_state.algorithm == :thompson_sampling
      assert policy_state.algorithm_version == "thompson_sampling:v2"

      assert policy_state.state["a"]["posterior_alpha"] == 1.0
      assert policy_state.state["b"]["posterior_beta"] == 1.0

      assert {:ok, []} = Experiments.policy_snapshot(definition.id, scope)

      assert {:ok, %ExperimentDefinition{state: :active}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 definition.id,
                 :activate,
                 lifecycle(scope)
               )

      assert {:ok, snapshot} = Experiments.policy_snapshot(definition.id, scope)
      assert Enum.map(snapshot, & &1.condition_code) == ["a", "b"]
      assert Enum.all?(snapshot, &(&1.estimated_success_probability == 0.5))
      assert Enum.all?(snapshot, &(&1.assignment_count == 0 and &1.assignment_share == 0.0))
      assert Enum.all?(snapshot, &(&1.effective_mode == :thompson_sampling))
    end

    test "rejects invalid Thompson Sampling priors and guardrails" do
      scope = project_scope()
      alternatives = alternatives_revision(scope.project_id)
      assessment = graded_page_revision(scope.project_id)

      request =
        graph_request(scope, alternatives)
        |> Map.put(:algorithm, :thompson_sampling)
        |> Map.update!(:interventions, fn [intervention] ->
          [
            Map.put(intervention, :assessment_binding, %{
              assessment_page_resource_id: assessment.resource_id,
              reward_threshold: Decimal.new(1)
            })
          ]
        end)

      invalid_prior =
        request
        |> Map.put(:prior_alpha, 0.0)

      assert {:error, %ExperimentError{type: :invalid_condition, message: message}} =
               ExperimentsAudited.create_experiment(author_audit_context(), invalid_prior)

      assert message == "Thompson Sampling prior alpha must be between 0.0001 and 1000"

      invalid_guardrail =
        request
        |> Map.put(:max_condition_share, 2.0)

      assert {:error, %ExperimentError{type: :invalid_condition, message: message}} =
               ExperimentsAudited.create_experiment(author_audit_context(), invalid_guardrail)

      assert message ==
               "Thompson Sampling max condition share must be greater than 0 and at most 1"
    end

    test "allows condition availability changes after launch without invalidating assignments" do
      scope = project_scope()
      alternatives = alternatives_revision(scope.project_id)

      alternatives =
        alternatives
        |> Ecto.Changeset.change(
          content: %{
            "strategy" => "upgrade_decision_point",
            "options" => [
              %{"id" => "alt-a", "name" => "A"},
              %{"id" => "alt-b", "name" => "B"},
              %{"id" => "alt-c", "name" => "C"}
            ]
          }
        )
        |> Repo.update!()

      conditions = [
        %{condition_code: "alt-a", option_id: "alt-a", label: "A", weight: 1.0, active: true},
        %{condition_code: "alt-b", option_id: "alt-b", label: "B", weight: 1.0, active: true},
        %{condition_code: "alt-c", option_id: "alt-c", label: "C", weight: 1.0, active: true}
      ]

      {:ok, definition} =
        scope
        |> graph_request(alternatives, conditions)
        |> Map.put(:assignment_scope, :intervention)
        |> then(&ExperimentsAudited.create_experiment(author_audit_context(), &1))

      {:ok, _active} =
        ExperimentsAudited.transition_experiment(
          author_audit_context(),
          definition.id,
          :activate,
          lifecycle(scope)
        )

      condition = Repo.get_by!(Condition, experiment_id: definition.id, condition_code: "a")
      intervention = Repo.get_by!(Intervention, experiment_id: definition.id)
      runtime_scope = runtime_scope(scope)

      assert {:ok, _conditions} =
               ExperimentsAudited.update_condition_availabilities(
                 author_audit_context(),
                 definition.id,
                 [%{id: condition.id, active: true, weight: 3.0}],
                 scope
               )

      assert Repo.get!(Condition, condition.id).weight == 3.0

      %Assignment{}
      |> Assignment.changeset(%{
        experiment_id: definition.id,
        intervention_id: intervention.id,
        condition_id: condition.id,
        section_id: runtime_scope.section_id,
        enrollment_id: runtime_scope.enrollment_id,
        user_id: runtime_scope.user_id,
        assigned_by_policy: "weighted_random",
        policy_version: "weighted_random",
        assignment_key: "assigned-#{System.unique_integer([:positive])}",
        assigned_at: DateTime.utc_now() |> DateTime.truncate(:second)
      })
      |> Repo.insert!()

      assert {:ok, %{active: false}} =
               ExperimentsAudited.update_condition_availability(
                 author_audit_context(),
                 definition.id,
                 condition.id,
                 false,
                 scope
               )

      assert Repo.get!(Assignment, Repo.one!(Assignment).id).condition_id == condition.id

      second = Repo.get_by!(Condition, experiment_id: definition.id, condition_code: "b")

      assert {:ok, %{active: false}} =
               ExperimentsAudited.update_condition_availability(
                 author_audit_context(),
                 definition.id,
                 second.id,
                 false,
                 scope
               )

      third = Repo.get_by!(Condition, experiment_id: definition.id, condition_code: "c")

      assert {:error, %ExperimentError{type: :invalid_condition, message: message}} =
               ExperimentsAudited.update_condition_availability(
                 author_audit_context(),
                 definition.id,
                 third.id,
                 false,
                 scope
               )

      assert message == "experiments require at least one active condition"

      {:ok, _completed} =
        ExperimentsAudited.transition_experiment(
          author_audit_context(),
          definition.id,
          :complete,
          lifecycle(scope)
        )

      assert {:error, %ExperimentError{type: :invalid_state}} =
               ExperimentsAudited.update_condition_availability(
                 author_audit_context(),
                 definition.id,
                 condition.id,
                 true,
                 scope
               )
    end
  end

  describe "section participation eligibility" do
    test "includes active base and current-remix sections exactly once" do
      author = insert(:author)
      institution = insert(:institution)
      project = insert(:project)
      insert(:author_project, author_id: author.id, project_id: project.id)
      publication = insert(:publication, project: project)
      other_project = insert(:project)

      base =
        insert(:section,
          institution: institution,
          base_project: project,
          title: "Base section"
        )

      remix =
        insert(:section,
          institution: institution,
          base_project: other_project,
          title: "Remix section"
        )

      for section <- [base, remix] do
        insert(:section_project_publication,
          section: section,
          project: project,
          publication: publication
        )
      end

      scope = %Scope{
        author_id: author.id,
        institution_id: institution.id,
        project_id: project.id
      }

      assert {:ok, [%{id: base_id}, %{id: remix_id}]} =
               Experiments.list_eligible_sections(scope)

      assert [base_id, remix_id] == [base.id, remix.id]

      request =
        scope
        |> graph_request(alternatives_revision(project.id))
        |> Map.put(:section_ids, [remix.id])

      assert {:ok, %{section_ids: [^remix_id]}} =
               ExperimentsAudited.create_experiment(author_audit_context(), request)
    end

    test "excludes inactive, removed-remix, unrelated, and cross-institution sections" do
      author = insert(:author)
      institution = insert(:institution)
      other_institution = insert(:institution)
      project = insert(:project)
      insert(:author_project, author_id: author.id, project_id: project.id)
      publication = insert(:publication, project: project)
      other_project = insert(:project)

      eligible = insert(:section, institution: institution, base_project: project)

      inactive =
        insert(:section, institution: institution, base_project: project, status: :archived)

      removed_remix = insert(:section, institution: institution, base_project: other_project)
      _unrelated = insert(:section, institution: institution, base_project: other_project)
      cross_institution = insert(:section, institution: other_institution, base_project: project)

      for section <- [eligible, inactive, removed_remix, cross_institution] do
        insert(:section_project_publication,
          section: section,
          project: project,
          publication: publication
        )
      end

      assert {:ok, summaries_before_removal} =
               Experiments.list_eligible_sections(%Scope{
                 author_id: author.id,
                 institution_id: institution.id,
                 project_id: project.id
               })

      assert removed_remix.id in Enum.map(summaries_before_removal, & &1.id)

      Oli.Delivery.Sections.SectionsProjectsPublications
      |> Ecto.Query.where(
        [spp],
        spp.section_id == ^removed_remix.id and spp.project_id == ^project.id
      )
      |> Repo.delete_all()

      assert {:ok, [%{id: eligible_id}]} =
               Experiments.list_eligible_sections(%Scope{
                 author_id: author.id,
                 institution_id: institution.id,
                 project_id: project.id
               })

      assert eligible_id == eligible.id
    end

    test "rejects invalid project scope without leaking section metadata" do
      assert {:error, %ExperimentError{type: :invalid_scope}} =
               Experiments.list_eligible_sections(%Scope{project_id: -1})
    end

    test "rejects an author without accepted project access" do
      author = insert(:author)
      institution = insert(:institution)
      project = insert(:project)

      assert {:error, %ExperimentError{type: :invalid_scope}} =
               Experiments.list_eligible_sections(%Scope{
                 author_id: author.id,
                 institution_id: institution.id,
                 project_id: project.id
               })
    end
  end

  # Implementation proof: AC-001, AC-002, AC-003, AC-007
  describe "section participation APIs" do
    test "reads and atomically replaces independent selected section sets" do
      {scope, author} = authorized_project_scope()
      first_section = runtime_scope(scope)
      second_section = runtime_scope(scope)
      alternatives = alternatives_revision(scope.project_id)
      second_alternatives = alternatives_revision(scope.project_id)

      {:ok, first} =
        ExperimentsAudited.create_experiment(
          author_audit_context(),
          graph_request(scope, alternatives)
        )

      {:ok, second} =
        ExperimentsAudited.create_experiment(
          author_audit_context(),
          graph_request(scope, second_alternatives)
        )

      authoring_scope = %{scope | author_id: author.id}

      assert {:ok, %ExperimentSectionParticipation{selected_ids: []}} =
               Experiments.get_section_participation(first.id, authoring_scope)

      assert {:ok, %ExperimentSectionParticipation{selected_ids: selected_ids}} =
               ExperimentsAudited.update_section_participation(
                 author_audit_context(),
                 first.id,
                 authoring_scope,
                 [second_section.section_id, first_section.section_id, first_section.section_id]
               )

      assert selected_ids == Enum.sort([first_section.section_id, second_section.section_id])

      assert {:ok, %ExperimentSectionParticipation{selected_ids: []}} =
               Experiments.get_section_participation(second.id, authoring_scope)

      assert {:ok, %ExperimentSectionParticipation{selected_ids: []}} =
               ExperimentsAudited.update_section_participation(
                 author_audit_context(),
                 first.id,
                 authoring_scope,
                 []
               )
    end

    test "shows stale selections and rejects forged IDs without partial mutation" do
      {scope, author} = authorized_project_scope()
      delivery_scope = runtime_scope(scope)
      alternatives = alternatives_revision(scope.project_id)
      authoring_scope = %{scope | author_id: author.id}

      {:ok, definition} =
        ExperimentsAudited.create_experiment(
          author_audit_context(),
          scope
          |> graph_request(alternatives)
          |> Map.put(:section_ids, [delivery_scope.section_id])
        )

      section = Repo.get!(Oli.Delivery.Sections.Section, delivery_scope.section_id)
      section |> Ecto.Changeset.change(status: :archived) |> Repo.update!()

      assert {:ok,
              %ExperimentSectionParticipation{
                selected_ids: [],
                stale_sections: [%{id: stale_id}]
              }} = Experiments.get_section_participation(definition.id, authoring_scope)

      assert stale_id == delivery_scope.section_id

      assert {:error, %ExperimentError{type: :invalid_scope}} =
               ExperimentsAudited.update_section_participation(
                 author_audit_context(),
                 definition.id,
                 authoring_scope,
                 [delivery_scope.section_id, -1]
               )

      assert {:ok, %ExperimentSectionParticipation{stale_sections: [%{id: ^stale_id}]}} =
               Experiments.get_section_participation(definition.id, authoring_scope)

      assert {:ok, %ExperimentSectionParticipation{stale_sections: []}} =
               ExperimentsAudited.update_section_participation(
                 author_audit_context(),
                 definition.id,
                 authoring_scope,
                 []
               )
    end

    test "rejects completed and archived experiments" do
      {scope, author} = authorized_project_scope()
      alternatives = alternatives_revision(scope.project_id)
      authoring_scope = %{scope | author_id: author.id}

      {:ok, definition} =
        ExperimentsAudited.create_experiment(
          author_audit_context(),
          graph_request(scope, alternatives)
        )

      {:ok, active} =
        ExperimentsAudited.transition_experiment(
          author_audit_context(),
          definition.id,
          :activate,
          lifecycle(scope)
        )

      {:ok, completed} =
        ExperimentsAudited.transition_experiment(
          author_audit_context(),
          active.id,
          :complete,
          lifecycle(scope)
        )

      assert {:error, %ExperimentError{type: :invalid_state}} =
               ExperimentsAudited.update_section_participation(
                 author_audit_context(),
                 completed.id,
                 authoring_scope,
                 []
               )

      {:ok, archived} =
        ExperimentsAudited.transition_experiment(
          author_audit_context(),
          completed.id,
          :archive,
          lifecycle(scope)
        )

      assert {:error, %ExperimentError{type: :invalid_state}} =
               ExperimentsAudited.update_section_participation(
                 author_audit_context(),
                 archived.id,
                 authoring_scope,
                 []
               )
    end

    test "emits privacy-safe update and validation telemetry" do
      attach_participation_telemetry()
      {scope, author} = authorized_project_scope()
      section_scope = runtime_scope(scope)
      alternatives = alternatives_revision(scope.project_id)
      authoring_scope = %{scope | author_id: author.id}

      {:ok, definition} =
        ExperimentsAudited.create_experiment(
          author_audit_context(),
          graph_request(scope, alternatives)
        )

      assert {:ok, _} =
               ExperimentsAudited.update_section_participation(
                 author_audit_context(),
                 definition.id,
                 authoring_scope,
                 [section_scope.section_id]
               )

      assert_receive {:participation_telemetry, :updated, metadata}
      refute Map.has_key?(metadata, :section_titles)
      refute Map.has_key?(metadata, :user_id)

      assert {:error, _} =
               ExperimentsAudited.update_section_participation(
                 author_audit_context(),
                 definition.id,
                 authoring_scope,
                 [-1]
               )

      assert_receive {:participation_telemetry, :validation_failed, failed_metadata}
      assert failed_metadata.requested_count == 1
      refute Map.has_key?(failed_metadata, :section_ids)
    end

    test "serializes concurrent complete-set updates without duplicates" do
      {scope, author} = authorized_project_scope()
      first_section = runtime_scope(scope)
      second_section = runtime_scope(scope)
      alternatives = alternatives_revision(scope.project_id)
      authoring_scope = %{scope | author_id: author.id}

      {:ok, definition} =
        ExperimentsAudited.create_experiment(
          author_audit_context(),
          graph_request(scope, alternatives)
        )

      results =
        [[first_section.section_id], [second_section.section_id]]
        |> Enum.map(fn section_ids ->
          Task.async(fn ->
            ExperimentsAudited.update_section_participation(
              author_audit_context(),
              definition.id,
              authoring_scope,
              section_ids
            )
          end)
        end)
        |> Enum.map(&Task.await(&1, 5_000))

      assert Enum.all?(results, &match?({:ok, %ExperimentSectionParticipation{}}, &1))

      assert {:ok, %ExperimentSectionParticipation{selected_ids: [selected_id]}} =
               Experiments.get_section_participation(definition.id, authoring_scope)

      assert selected_id in [first_section.section_id, second_section.section_id]
    end
  end

  describe "update_experiment/2" do
    test "updates draft experiment fields and returns a public domain struct" do
      scope = valid_scope()
      definition = create_definition!(scope)

      assert {:ok, %ExperimentDefinition{} = updated} =
               ExperimentsAudited.update_experiment(
                 author_audit_context(),
                 definition.id,
                 %UpdateExperimentRequest{
                   scope: %Scope{author_id: scope.author_id, project_id: scope.project_id},
                   name: "Updated name",
                   description: "Updated description"
                 }
               )

      assert updated.name == "Updated name"
      assert updated.description == "Updated description"
      refute private_schema?(updated)
    end

    test "rejects updates outside the experiment scope" do
      scope = valid_scope()
      definition = create_definition!(scope)
      other_project = insert(:project)

      assert {:error, %ExperimentError{type: :invalid_scope, message: message}} =
               ExperimentsAudited.update_experiment(
                 author_audit_context(),
                 definition.id,
                 %UpdateExperimentRequest{
                   scope: %{scope | project_id: other_project.id},
                   name: "Bad"
                 }
               )

      assert message in [
               "publication does not belong to project",
               "section does not belong to project"
             ]
    end

    test "rejects updates once the experiment is active" do
      scope = valid_scope()
      definition = create_definition!(scope)

      assert {:ok, _active} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 definition.id,
                 :activate,
                 lifecycle(scope)
               )

      assert {:error, %ExperimentError{type: :invalid_state}} =
               ExperimentsAudited.update_experiment(
                 author_audit_context(),
                 definition.id,
                 %UpdateExperimentRequest{
                   scope: %Scope{author_id: scope.author_id, project_id: scope.project_id},
                   name: "Too late"
                 }
               )
    end
  end

  describe "lifecycle commands" do
    test "supports allowed lifecycle transitions with timestamps" do
      scope = valid_scope()
      definition = create_definition!(scope)

      assert {:ok, %ExperimentDefinition{state: :active, started_at: started_at} = active} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 definition.id,
                 :activate,
                 lifecycle(scope)
               )

      assert started_at

      assert {:ok, %ExperimentDefinition{state: :paused}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 active.id,
                 :pause,
                 lifecycle(scope)
               )

      assert {:ok, %ExperimentDefinition{state: :active}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 active.id,
                 :activate,
                 lifecycle(scope)
               )

      assert {:ok, %ExperimentDefinition{state: :completed, ended_at: ended_at} = completed} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 active.id,
                 :complete,
                 lifecycle(scope)
               )

      assert ended_at

      assert {:ok, %ExperimentDefinition{state: :archived}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 completed.id,
                 :archive,
                 lifecycle(scope)
               )
    end

    test "resumes a paused legacy experiment without revalidating immutable interventions" do
      scope = project_scope()
      alternatives = alternatives_revision(scope.project_id)

      {:ok, definition} =
        ExperimentsAudited.create_experiment(
          author_audit_context(),
          graph_request(scope, alternatives)
        )

      {:ok, active} =
        ExperimentsAudited.transition_experiment(
          author_audit_context(),
          definition.id,
          :activate,
          lifecycle(scope)
        )

      {:ok, paused} =
        ExperimentsAudited.transition_experiment(
          author_audit_context(),
          active.id,
          :pause,
          lifecycle(scope)
        )

      Repo.delete_all(Ecto.Query.where(Intervention, experiment_id: ^definition.id))

      assert {:ok, %ExperimentDefinition{state: :active}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 paused.id,
                 :activate,
                 lifecycle(scope)
               )
    end

    test "rejects invalid lifecycle transitions" do
      scope = valid_scope()
      definition = create_definition!(scope)

      assert {:error, %ExperimentError{type: :invalid_state, message: message}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 definition.id,
                 :pause,
                 lifecycle(scope)
               )

      assert message == "experiment cannot transition from draft to paused"
    end

    test "does not distinguish out-of-scope experiment IDs from missing IDs" do
      scope = project_scope()
      other_scope = project_scope()
      alternatives = alternatives_revision(other_scope.project_id)

      assert {:ok, foreign_experiment} =
               ExperimentsAudited.create_experiment(
                 author_audit_context(),
                 graph_request(other_scope, alternatives)
               )

      assert {:error, %ExperimentError{type: :not_found, message: foreign_message}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 foreign_experiment.id,
                 :activate,
                 lifecycle(scope)
               )

      assert {:error, %ExperimentError{type: :not_found, message: missing_message}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 -1,
                 :activate,
                 lifecycle(scope)
               )

      assert foreign_message == missing_message
    end

    test "allows only one active experiment per stable decision point" do
      scope = project_scope()
      first_section = runtime_scope(scope)
      alternatives = alternatives_revision(scope.project_id)
      other_alternatives = alternatives_revision(scope.project_id)

      request =
        scope
        |> graph_request(alternatives)
        |> Map.put(:section_ids, [first_section.section_id])

      assert {:ok, first} = ExperimentsAudited.create_experiment(author_audit_context(), request)

      second_request =
        Map.put(request, :slug, "second-draft-#{System.unique_integer([:positive])}")

      assert {:ok, second} =
               ExperimentsAudited.create_experiment(author_audit_context(), second_request)

      assert {:ok, different} =
               ExperimentsAudited.create_experiment(
                 author_audit_context(),
                 graph_request(scope, other_alternatives)
               )

      assert {:ok, %{state: :active}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 first.id,
                 :activate,
                 lifecycle(scope)
               )

      assert {:error,
              %ExperimentError{
                type: :conflict,
                message: "Decision Point is already used by an active experiment"
              }} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 second.id,
                 :activate,
                 lifecycle(scope)
               )

      assert {:ok, %{state: :active}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 different.id,
                 :activate,
                 lifecycle(scope)
               )

      assert {:ok, %{state: :paused}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 first.id,
                 :pause,
                 lifecycle(scope)
               )

      assert {:ok, %{state: :active}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 second.id,
                 :activate,
                 lifecycle(scope)
               )

      assert {:ok, %{state: :paused}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 second.id,
                 :pause,
                 lifecycle(scope)
               )

      assert {:ok, %{state: :active}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 first.id,
                 :activate,
                 lifecycle(scope)
               )
    end

    test "rejects competing activation requests for the same stable decision point" do
      scope = project_scope()
      section = runtime_scope(scope)
      alternatives = alternatives_revision(scope.project_id)

      experiments =
        1..2
        |> Enum.map(fn index ->
          request =
            scope
            |> graph_request(alternatives)
            |> Map.put(:slug, "competing-activation-#{index}")
            |> Map.put(:section_ids, [section.section_id])

          assert {:ok, experiment} =
                   ExperimentsAudited.create_experiment(author_audit_context(), request)

          experiment
        end)

      results =
        experiments
        |> Enum.map(fn experiment ->
          Task.async(fn ->
            ExperimentsAudited.transition_experiment(
              author_audit_context(),
              experiment.id,
              :activate,
              lifecycle(scope)
            )
          end)
        end)
        |> Enum.map(&Task.await(&1, 5_000))

      assert Enum.count(results, &match?({:ok, %{state: :active}}, &1)) == 1
      assert Enum.count(results, &match?({:error, %ExperimentError{type: :conflict}}, &1)) == 1
    end

    test "rejects activation when another project uses the same active decision point" do
      first_scope = project_scope()
      second_scope = project_scope()
      section = runtime_scope(first_scope)
      alternatives = alternatives_revision(first_scope.project_id)

      insert(:project_resource,
        project_id: second_scope.project_id,
        resource_id: alternatives.resource_id
      )

      attach_revision_to_project_publications(second_scope.project_id, alternatives)

      first_request =
        first_scope
        |> graph_request(alternatives)
        |> Map.put(:section_ids, [section.section_id])

      second_request =
        second_scope
        |> graph_request(alternatives)
        |> Map.put(:slug, "shared-resource-other-project")

      assert {:ok, first} =
               ExperimentsAudited.create_experiment(author_audit_context(), first_request)

      assert {:ok, second} =
               ExperimentsAudited.create_experiment(author_audit_context(), second_request)

      assert {:ok, %{state: :active}} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 first.id,
                 :activate,
                 lifecycle(first_scope)
               )

      assert {:error,
              %ExperimentError{
                type: :conflict,
                details: %{alternatives_resource_id: resource_id}
              }} =
               ExperimentsAudited.transition_experiment(
                 author_audit_context(),
                 second.id,
                 :activate,
                 lifecycle(second_scope)
               )

      assert resource_id == alternatives.resource_id
    end
  end

  describe "public response shapes" do
    test "public API functions do not return private Ecto schemas" do
      scope = valid_scope()
      definition = create_definition!(scope)

      {:ok, updated} =
        ExperimentsAudited.update_experiment(
          author_audit_context(),
          definition.id,
          %UpdateExperimentRequest{
            scope: %Scope{author_id: scope.author_id, project_id: scope.project_id},
            name: "Public response"
          }
        )

      {:ok, active} =
        ExperimentsAudited.transition_experiment(
          author_audit_context(),
          definition.id,
          :activate,
          lifecycle(scope)
        )

      refute private_schema?(definition)
      refute private_schema?(updated)
      refute private_schema?(active)
    end
  end

  defp valid_scope do
    institution = insert(:institution)
    project = insert(:project)
    author = insert(:author)
    insert(:author_project, author_id: author.id, project_id: project.id, status: :accepted)
    publication = insert(:publication, project: project)
    section = insert(:section, institution: institution, base_project: project)

    insert(:section_project_publication,
      section: section,
      project: project,
      publication: publication
    )

    user = insert(:user)
    enrollment = insert(:enrollment, section: section, user: user)

    %Scope{
      institution_id: institution.id,
      project_id: project.id,
      author_id: author.id,
      publication_id: publication.id,
      section_id: section.id,
      user_id: user.id,
      enrollment_id: enrollment.id
    }
  end

  defp project_scope do
    institution = insert(:institution)
    project = insert(:project)
    author = insert(:author)
    insert(:author_project, author_id: author.id, project_id: project.id, status: :accepted)

    %Scope{
      institution_id: institution.id,
      project_id: project.id,
      author_id: author.id
    }
  end

  defp authorized_project_scope do
    scope = project_scope()
    author = Repo.get!(Oli.Accounts.Author, scope.author_id)
    {scope, author}
  end

  defp runtime_scope(%Scope{} = project_scope) do
    project = Repo.get!(Project, project_scope.project_id)
    institution = Repo.get!(Institution, project_scope.institution_id)
    publication = insert(:publication, project: project)
    section = insert(:section, institution: institution, base_project: project)

    insert(:section_project_publication,
      section: section,
      project: project,
      publication: publication
    )

    user = insert(:user)
    enrollment = insert(:enrollment, section: section, user: user)

    %Scope{
      institution_id: project_scope.institution_id,
      project_id: project_scope.project_id,
      author_id: project_scope.author_id,
      publication_id: publication.id,
      section_id: section.id,
      user_id: user.id,
      enrollment_id: enrollment.id
    }
  end

  defp alternatives_revision(project_id) do
    resource = insert(:resource)
    insert(:project_resource, project_id: project_id, resource_id: resource.id)

    revision =
      insert(:revision, %{
        resource: resource,
        resource_type_id: ResourceType.id_for_alternatives(),
        title: "Decision Point",
        content: %{
          "strategy" => "upgrade_decision_point",
          "options" => [
            %{"id" => "alt-a", "name" => "A"},
            %{"id" => "alt-b", "name" => "B"}
          ]
        }
      })

    attach_revision_to_project_publications(project_id, revision)
    revision
  end

  defp learner_preference_alternatives_revision(project_id) do
    resource = insert(:resource)
    insert(:project_resource, project_id: project_id, resource_id: resource.id)

    revision =
      insert(:revision, %{
        resource: resource,
        resource_type_id: ResourceType.id_for_alternatives(),
        title: "Learner Preference",
        content: %{
          "strategy" => "user_section_preference",
          "options" => [
            %{"id" => "alt-a", "name" => "A"},
            %{"id" => "alt-b", "name" => "B"}
          ]
        }
      })

    attach_revision_to_project_publications(project_id, revision)
    revision
  end

  defp attach_revision_to_project_publications(project_id, revision) do
    project = Repo.get!(Project, project_id)

    publications =
      Oli.Publishing.Publications.Publication
      |> Ecto.Query.where([publication], publication.project_id == ^project_id)
      |> Repo.all()

    publications =
      case Enum.any?(publications, &is_nil(&1.published)) do
        true -> publications
        false -> [insert(:publication, project: project, published: nil) | publications]
      end

    Enum.each(publications, fn publication ->
      insert(:published_resource,
        publication: publication,
        resource: revision.resource,
        revision: revision
      )
    end)

    Oli.Delivery.Sections.SectionsProjectsPublications
    |> Ecto.Query.where([mapping], mapping.project_id == ^project_id)
    |> Repo.all()
    |> Enum.uniq_by(& &1.section_id)
    |> Enum.each(fn mapping ->
      section = Repo.get!(Oli.Delivery.Sections.Section, mapping.section_id)

      insert(:section_resource,
        project: project,
        section: section,
        resource_id: revision.resource_id
      )
    end)
  end

  defp graph_request(scope, alternatives, conditions \\ nil) do
    section_ids = if scope.section_id, do: [scope.section_id], else: []
    scope = %Scope{author_id: scope.author_id, project_id: scope.project_id}

    page =
      scope.project_id
      |> page_revision()
      |> Ecto.Changeset.change(
        content: %{
          "model" => [
            %{
              "type" => "alternatives",
              "id" => "placement",
              "alternatives_id" => alternatives.resource_id,
              "children" => []
            }
          ]
        }
      )
      |> Repo.update!()

    conditions =
      conditions ||
        [
          %{condition_code: "alt-a", option_id: "alt-a", label: "A", weight: 1.0, active: true},
          %{condition_code: "alt-b", option_id: "alt-b", label: "B", weight: 1.0, active: true}
        ]

    normalized_conditions =
      Enum.map(conditions, fn condition ->
        condition
        |> Map.put(:client_ref, condition.condition_code)
        |> Map.delete(:condition_code)
      end)

    %CreateExperimentRequest{
      scope: scope,
      slug: "ab-test-#{System.unique_integer([:positive])}",
      name: "A/B Test",
      algorithm: :weighted_random,
      section_ids: section_ids,
      alternatives_resource_id: alternatives.resource_id,
      conditions: normalized_conditions,
      interventions: [%{page_resource_id: page.resource_id, content_element_id: "placement"}]
    }
  end

  defp page_revision(project_id) do
    resource = insert(:resource)
    insert(:project_resource, project_id: project_id, resource_id: resource.id)

    revision =
      insert(:revision, %{
        resource: resource,
        resource_type_id: ResourceType.id_for_page(),
        title: "Experiment placement",
        content: %{"model" => []}
      })

    attach_revision_to_project_publications(project_id, revision)
    revision
  end

  defp graded_page_revision(project_id) do
    resource = insert(:resource)
    insert(:project_resource, project_id: project_id, resource_id: resource.id)

    revision =
      insert(:revision, %{
        resource: resource,
        resource_type_id: ResourceType.id_for_page(),
        title: "Experiment assessment",
        graded: true,
        content: %{"model" => []}
      })

    attach_revision_to_project_publications(project_id, revision)
    revision
  end

  defp create_definition!(scope) do
    alternatives = alternatives_revision(scope.project_id)
    authoring_scope = %Scope{author_id: scope.author_id, project_id: scope.project_id}

    request =
      authoring_scope
      |> graph_request(alternatives)
      |> Map.put(:section_ids, if(scope.section_id, do: [scope.section_id], else: []))

    assert {:ok, definition} =
             ExperimentsAudited.create_experiment(author_audit_context(), request)

    definition
  end

  defp lifecycle(scope), do: %LifecycleRequest{scope: scope}

  defp attach_authoring_telemetry do
    parent = self()
    handler_id = "authoring-context-test-#{System.unique_integer([:positive])}"

    :telemetry.attach_many(
      handler_id,
      [
        [:oli, :experiments, :authoring, :create],
        [:oli, :experiments, :lifecycle, :transition]
      ],
      fn event, _measurements, metadata, _config ->
        send(parent, {:authoring_telemetry, event, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)
  end

  defp attach_participation_telemetry do
    parent = self()
    handler_id = "participation-context-test-#{System.unique_integer([:positive])}"

    :telemetry.attach_many(
      handler_id,
      [
        [:oli, :experiments, :participation, :updated],
        [:oli, :experiments, :participation, :validation_failed]
      ],
      fn event, _measurements, metadata, _config ->
        send(parent, {:participation_telemetry, List.last(event), metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)
  end

  defp private_schema?(struct) do
    struct.__struct__
    |> Module.split()
    |> Enum.take(3)
    |> Kernel.==(["Oli", "Experiments", "Schemas"])
  end
end
