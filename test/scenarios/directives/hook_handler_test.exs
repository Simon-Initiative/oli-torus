defmodule Oli.Scenarios.Directives.HookHandlerTest do
  use Oli.DataCase

  alias Oli.Scenarios.DirectiveParser
  alias Oli.Scenarios.Engine
  alias Oli.Scenarios.DirectiveTypes.ExecutionState

  describe "hook directive" do
    test "executes a simple hook function that modifies state" do
      yaml = """
      - project:
          name: "test_project"
          title: "Test Project"
          root:
            children:
              - page: "Page 1"

      - hook:
          function: "Oli.Scenarios.Hooks.set_test_flag/1"
      """

      directives = DirectiveParser.parse_yaml!(yaml)
      result = Engine.execute(directives)

      assert result.errors == []
      assert Map.get(result.state, :test_flags, %{}) == %{hook_executed: true}
    end

    test "hook can log state without modifying it" do
      yaml = """
      - project:
          name: "test_project"
          title: "Test Project"
          root:
            children:
              - page: "Page 1"

      - section:
          name: "test_section"
          title: "Test Section"
          from: "test_project"

      - hook:
          function: "Oli.Scenarios.Hooks.log_state/1"
      """

      directives = DirectiveParser.parse_yaml!(yaml)
      result = Engine.execute(directives)

      assert result.errors == []
      assert map_size(result.state.projects) == 1
      assert map_size(result.state.sections) == 1
    end

    test "bulk_create_enroll_users directive creates and enrolls stable user references" do
      yaml = """
      - project:
          name: bulk_project
          title: Bulk Project
          root:
            children:
              - page: Page 1
      - section:
          name: bulk_section
          title: Bulk Section
          from: bulk_project
      - bulk_create_enroll_users:
          section: bulk_section
          prefix: test_bulk
          instructors: 1
          learners: 4
      - bulk_create_enroll_users:
          section: bulk_section
          prefix: test_bulk
          instructors: 1
          learners: 4
      """

      directives = DirectiveParser.parse_yaml!(yaml)
      result = Engine.execute(directives)

      assert result.errors == []

      bulk_create_enroll_users =
        result.state.users
        |> Map.keys()
        |> Enum.filter(&String.starts_with?(&1, "test_bulk_"))

      assert length(bulk_create_enroll_users) == 5

      assert result.state.scenario_results.bulk_create_enroll_users == %{
               created: 0,
               enrolled: 5,
               reused: 5
             }

      # Setup enrolls each user once; the second run changes no enrollment and records nothing
      section = Engine.get_section(result.state, "bulk_section")

      # learners record enrollment changes and the instructor instructor access
      enrolled =
        for event <- [:enrollment_changed, :instructor_access_changed],
            recorded <-
              audit_events(event,
                section_id: section.id,
                actor: {:system, :playwright_setup},
                source: :scenario
              ),
            do: recorded.affected_user_id

      assert Enum.sort(enrolled) ==
               bulk_create_enroll_users
               |> Enum.map(&result.state.users[&1].id)
               |> Enum.sort()

      assert length(audit_events(:instructor_access_changed, section_id: section.id)) == 1
    end

    test "hook can create bulk users" do
      yaml = """
      - hook:
          function: "Oli.Scenarios.Hooks.create_bulk_users/1"
      """

      directives = DirectiveParser.parse_yaml!(yaml)
      result = Engine.execute(directives)

      assert result.errors == []

      bulk_users =
        result.state.users
        |> Map.keys()
        |> Enum.filter(&String.starts_with?(&1, "bulk_user_"))

      assert length(bulk_users) == 5
    end

    test "hook can clear activities from state" do
      yaml = """
      - project:
          name: "test_project"
          title: "Test Project"
          root:
            children:
              - page: "Page 1"

      - create_activity:
          project: "test_project"
          title: "Activity 1"
          type: "oli_multiple_choice"
          content: |
            stem_md: "Test question"
            choices:
              - id: "1"
                body_md: "Choice A"
              - id: "2"
                body_md: "Choice B"
            authoring:
              parts:
                - id: "1"
                  responses:
                    - rule: "input like {1}"
                      score: 1
                      feedback: "Correct!"
                    - rule: "input like {2}"
                      score: 0
                      feedback: "Incorrect"

      - hook:
          function: "Oli.Scenarios.Hooks.clear_activities/1"
      """

      directives = DirectiveParser.parse_yaml!(yaml)
      result = Engine.execute(directives)

      assert result.errors == []
      assert map_size(result.state.activities) == 0
      assert map_size(result.state.activity_virtual_ids) == 0
    end

    test "hook can inject error conditions" do
      yaml = """
      - hook:
          function: "Oli.Scenarios.Hooks.inject_error/1"
      """

      directives = DirectiveParser.parse_yaml!(yaml)
      result = Engine.execute(directives)

      assert result.errors == []
      error_info = Map.get(result.state, :error_injected)
      assert error_info != nil
      assert error_info.type == :test_error
      assert error_info.message == "Intentional error injected for testing"
    end

    test "hook with invalid function specification fails" do
      yaml = """
      - hook:
          function: "InvalidModule.nonexistent/1"
      """

      directives = DirectiveParser.parse_yaml!(yaml)
      result = Engine.execute(directives)

      assert length(result.errors) == 1
      [{_directive, error_msg}] = result.errors
      assert error_msg =~ "Hook module must be in Oli.Scenarios namespace"
    end

    test "hook with wrong arity fails" do
      yaml = """
      - hook:
          function: "Oli.Scenarios.Hooks.log_state/2"
      """

      directives = DirectiveParser.parse_yaml!(yaml)
      result = Engine.execute(directives)

      assert length(result.errors) == 1
      [{_directive, error_msg}] = result.errors
      assert error_msg =~ "Hook function must have arity 1"
    end

    test "hook with invalid format fails" do
      yaml = """
      - hook:
          function: "not_a_valid_function_spec"
      """

      directives = DirectiveParser.parse_yaml!(yaml)
      result = Engine.execute(directives)

      assert length(result.errors) == 1
      [{_directive, error_msg}] = result.errors
      assert error_msg =~ "Invalid function specification format"
    end

    test "hook directive validates attributes" do
      yaml = """
      - hook:
          function: "Oli.Scenarios.Hooks.log_state/1"
          extra_field: "should fail"
      """

      assert_raise RuntimeError,
                   ~r/Unknown attributes in 'hook' directive: \["extra_field"\]/,
                   fn ->
                     DirectiveParser.parse_yaml!(yaml)
                   end
    end

    test "hook can be used multiple times in sequence" do
      yaml = """
      - hook:
          function: "Oli.Scenarios.Hooks.set_test_flag/1"

      - project:
          name: "test_project"
          title: "Test Project"
          root:
            children:
              - page: "Page 1"

      - hook:
          function: "Oli.Scenarios.Hooks.log_state/1"

      - hook:
          function: "Oli.Scenarios.Hooks.inject_error/1"
      """

      directives = DirectiveParser.parse_yaml!(yaml)
      result = Engine.execute(directives)

      assert result.errors == []
      assert Map.get(result.state, :test_flags, %{}) == %{hook_executed: true}
      assert Map.get(result.state, :error_injected) != nil
      assert map_size(result.state.projects) == 1
    end

    test "hook reloads a scenarios module when a newly added function is missing from the loaded version" do
      yaml = """
      - hook:
          function: "Oli.Scenarios.StudentPayment.Hooks.create_payment_code/1"
      """

      directives = DirectiveParser.parse_yaml!(yaml)

      result =
        Engine.execute(directives,
          params: %{
            "payment_code_product_name" => "missing_product_for_reload_check"
          }
        )

      assert length(result.errors) == 1
      [{_directive, error_msg}] = result.errors

      refute error_msg =~
               "Function Elixir.Oli.Scenarios.StudentPayment.Hooks.create_payment_code/1 not found"
    end
  end

  describe "custom hook module" do
    # Define a test module with hook functions
    defmodule TestHooks do
      def custom_operation(%ExecutionState{} = state) do
        Map.put(state, :custom_flag, :executed)
      end

      def transform_state(%ExecutionState{} = state) do
        # Add a transformation marker
        Map.put(state, :transformed, true)
      end

      def assert_params(%ExecutionState{} = state) do
        if state.params["project_slug"] != "playwright-project" do
          raise "Expected project_slug param"
        end

        state
      end
    end

    test "can call functions from custom modules" do
      yaml = """
      - hook:
          function: "Oli.Scenarios.Directives.HookHandlerTest.TestHooks.custom_operation/1"

      - hook:
          function: "Oli.Scenarios.Directives.HookHandlerTest.TestHooks.transform_state/1"
      """

      directives = DirectiveParser.parse_yaml!(yaml)
      result = Engine.execute(directives)

      assert result.errors == []
      assert Map.get(result.state, :custom_flag) == :executed
      assert Map.get(result.state, :transformed) == true
    end

    test "scenario params are available to hooks" do
      yaml = """
      - hook:
          function: "Oli.Scenarios.Directives.HookHandlerTest.TestHooks.assert_params/1"
      """

      directives = DirectiveParser.parse_yaml!(yaml)
      result = Engine.execute(directives, params: %{"project_slug" => "playwright-project"})

      assert result.errors == []
      assert result.state.params["project_slug"] == "playwright-project"
    end
  end
end
