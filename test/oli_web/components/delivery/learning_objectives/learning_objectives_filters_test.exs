defmodule OliWeb.Components.Delivery.LearningObjectives.FiltersTest do
  use ExUnit.Case, async: true

  alias OliWeb.Components.Delivery.LearningObjectives

  describe "filtered_objectives/2 and objectives_count/1" do
    test "counts distinct low objectives and sub-objectives represented in the scoped rows" do
      objectives = [
        %{
          resource_id: 1,
          title: "LO.02",
          objective: "LO.02",
          subobjective: nil,
          student_proficiency_obj: "Low",
          student_proficiency_subobj: nil,
          container_ids: [10]
        },
        %{
          resource_id: 2,
          title: "Sub.LO.2a",
          objective: "LO.02",
          objective_resource_id: 1,
          subobjective: "Sub.LO.2a",
          student_proficiency_obj: "Low",
          student_proficiency_subobj: "Low",
          container_ids: [10]
        },
        %{
          resource_id: 3,
          title: "Sub.LO.2b",
          objective: "LO.02",
          objective_resource_id: 1,
          subobjective: "Sub.LO.2b",
          student_proficiency_obj: "Low",
          student_proficiency_subobj: "Medium",
          container_ids: [10]
        },
        %{
          resource_id: 4,
          title: "Sub.LO.2c",
          objective: "LO.02",
          objective_resource_id: 1,
          subobjective: "Sub.LO.2c",
          student_proficiency_obj: "Low",
          student_proficiency_subobj: "High",
          container_ids: [10]
        },
        %{
          resource_id: 5,
          title: "LO.99",
          objective: "LO.99",
          subobjective: nil,
          student_proficiency_obj: "Low",
          student_proficiency_subobj: nil,
          container_ids: [99]
        },
        %{
          resource_id: 6,
          title: "Sub.LO.99a",
          objective: "LO.99",
          objective_resource_id: 5,
          subobjective: "Sub.LO.99a",
          student_proficiency_obj: "Low",
          student_proficiency_subobj: "Low",
          container_ids: [99]
        }
      ]

      params = %{
        text_search: nil,
        filter_by: 10,
        selected_proficiency_ids: [],
        selected_card_value: :low_proficiency_outcomes,
        sort_by: :objective_instructor_dashboard,
        sort_order: :asc
      }

      scoped = Enum.filter(objectives, &Enum.member?(&1.container_ids, 10))
      filtered = LearningObjectives.filtered_objectives(scoped, params)
      counts = LearningObjectives.objectives_count(filtered)

      assert length(filtered) == 4
      assert counts.low_proficiency_outcomes == 1
      assert counts.low_proficiency_skills == 1

      children = Enum.reject(filtered, &is_nil(&1.subobjective))

      assert LearningObjectives.objectives_count(children) == %{
               low_proficiency_outcomes: 1,
               low_proficiency_skills: 1
             }

      low_child = Enum.find(children, &(&1.student_proficiency_subobj == "Low"))
      shared_child = %{low_child | objective_resource_id: 5, objective: "LO.99"}

      assert LearningObjectives.objectives_count([shared_child | children]) == %{
               low_proficiency_outcomes: 2,
               low_proficiency_skills: 1
             }
    end

    test "module scope keeps parent rows when only subobjectives match" do
      objectives = [
        %{
          resource_id: 1,
          title: "LO.02",
          objective: "LO.02",
          subobjective: nil,
          student_proficiency_obj: "High",
          student_proficiency_subobj: nil,
          container_ids: [10]
        },
        %{
          resource_id: 2,
          title: "Sub.LO.2a",
          objective: "LO.02",
          objective_resource_id: 1,
          subobjective: "Sub.LO.2a",
          student_proficiency_obj: "High",
          student_proficiency_subobj: "Low",
          container_ids: [10]
        },
        %{
          resource_id: 3,
          title: "LO.99",
          objective: "LO.99",
          subobjective: nil,
          student_proficiency_obj: "Low",
          student_proficiency_subobj: nil,
          container_ids: [99]
        },
        %{
          resource_id: 4,
          title: "Sub.LO.99a",
          objective: "LO.99",
          objective_resource_id: 3,
          subobjective: "Sub.LO.99a",
          student_proficiency_obj: "Low",
          student_proficiency_subobj: "Low",
          container_ids: [99]
        }
      ]

      params = %{
        text_search: "Sub.LO.2a",
        filter_by: 10,
        selected_proficiency_ids: [],
        selected_card_value: nil,
        sort_by: :objective_instructor_dashboard,
        sort_order: :asc
      }

      scoped = Enum.filter(objectives, &Enum.member?(&1.container_ids, 10))
      filtered = LearningObjectives.filtered_objectives(scoped, params)

      assert Enum.any?(filtered, &(&1.subobjective == "Sub.LO.2a"))
      refute Enum.any?(filtered, &(&1.objective == "LO.99"))
    end

    test "filters by the Not Enough Data proficiency option (id 4)" do
      objectives = [
        %{
          resource_id: 1,
          title: "LO.02",
          objective: "LO.02",
          subobjective: nil,
          student_proficiency_obj: "Not enough data",
          student_proficiency_subobj: nil,
          container_ids: [10]
        },
        %{
          resource_id: 2,
          title: "LO.99",
          objective: "LO.99",
          subobjective: nil,
          student_proficiency_obj: "High",
          student_proficiency_subobj: nil,
          container_ids: [10]
        }
      ]

      params = %{
        text_search: nil,
        filter_by: 10,
        selected_proficiency_ids: [4],
        selected_card_value: nil,
        sort_by: :objective_instructor_dashboard,
        sort_order: :asc
      }

      scoped = Enum.filter(objectives, &Enum.member?(&1.container_ids, 10))
      filtered = LearningObjectives.filtered_objectives(scoped, params)

      assert Enum.any?(filtered, &(&1.objective == "LO.02"))
      refute Enum.any?(filtered, &(&1.objective == "LO.99"))
    end

    test "filters by the Confidence option (id 3, High)" do
      objectives = [
        %{
          resource_id: 1,
          title: "LO.02",
          objective: "LO.02",
          subobjective: nil,
          student_proficiency_obj: "High",
          student_proficiency_subobj: nil,
          confidence_obj: "High",
          confidence_subobj: nil,
          container_ids: [10]
        },
        %{
          resource_id: 2,
          title: "LO.99",
          objective: "LO.99",
          subobjective: nil,
          student_proficiency_obj: "High",
          student_proficiency_subobj: nil,
          confidence_obj: "Low",
          confidence_subobj: nil,
          container_ids: [10]
        }
      ]

      params = %{
        text_search: nil,
        filter_by: 10,
        selected_proficiency_ids: [],
        selected_confidence_ids: [3],
        selected_card_value: nil,
        sort_by: :objective_instructor_dashboard,
        sort_order: :asc
      }

      scoped = Enum.filter(objectives, &Enum.member?(&1.container_ids, 10))
      filtered = LearningObjectives.filtered_objectives(scoped, params)

      assert Enum.any?(filtered, &(&1.objective == "LO.02"))
      refute Enum.any?(filtered, &(&1.objective == "LO.99"))
    end

    # Regression test: Confidence has no "Not Enough Data" option (unlike Proficiency,
    # which has id 4), and its missing-data state is nil rather than a label string.
    # Option id 4 must be ignored for Confidence, not silently match nothing.
    test "ignores option id 4 for Confidence instead of matching nothing" do
      objectives = [
        %{
          resource_id: 1,
          title: "LO.02",
          objective: "LO.02",
          subobjective: nil,
          student_proficiency_obj: "High",
          student_proficiency_subobj: nil,
          confidence_obj: "High",
          confidence_subobj: nil,
          container_ids: [10]
        },
        %{
          resource_id: 2,
          title: "LO.99",
          objective: "LO.99",
          subobjective: nil,
          student_proficiency_obj: "High",
          student_proficiency_subobj: nil,
          confidence_obj: "Low",
          confidence_subobj: nil,
          container_ids: [10]
        }
      ]

      params = %{
        text_search: nil,
        filter_by: 10,
        selected_proficiency_ids: [],
        selected_confidence_ids: [4],
        selected_card_value: nil,
        sort_by: :objective_instructor_dashboard,
        sort_order: :asc
      }

      scoped = Enum.filter(objectives, &Enum.member?(&1.container_ids, 10))
      filtered = LearningObjectives.filtered_objectives(scoped, params)

      assert Enum.any?(filtered, &(&1.objective == "LO.02"))
      assert Enum.any?(filtered, &(&1.objective == "LO.99"))
    end
  end
end
