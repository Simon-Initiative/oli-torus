defmodule OliWeb.Components.Delivery.LearningObjectives.ComponentTest do
  use OliWeb.ConnCase, async: true

  import LiveComponentTests
  import Phoenix.LiveViewTest

  alias OliWeb.Components.Delivery.LearningObjectives
  alias OliWeb.Components.Delivery.Students.StudentSelection

  describe "LearningObjectives component" do
    test "renders the Draft Email modal outside the objectives table when a payload is set", %{
      conn: conn
    } do
      objectives = [
        %{
          resource_id: 1,
          title: "Objective 1",
          objective: "Objective 1",
          subobjective: nil,
          student_proficiency_obj: "Low",
          student_proficiency_subobj: nil,
          student_proficiency_obj_dist: %{},
          container_ids: [],
          related_activities_count: 0
        }
      ]

      payload = %{
        students:
          StudentSelection.recipients(
            [
              %{id: 4, full_name: "Davis, Emma", email: "emma@test.com", proficiency_range: "Low"}
            ],
            [4],
            &Map.get(&1, :full_name)
          ),
        section_id: 1,
        section_title: "Test Section",
        section_slug: "test-section",
        instructor_email: "instructor@example.edu",
        instructor_name: "Instructor Example",
        situation_key: :low_proficiency_objectives,
        scope_label: "Objective 1 (Low proficiency)",
        objective: %{title: "Objective 1", proficiency_label: "Low"}
      }

      {:ok, view, html} =
        live_component_isolated(conn, LearningObjectives, %{
          id: "learning-objectives-test",
          objectives_tab: %{objectives: objectives, navigator_items: []},
          params: %{},
          section_slug: "test-section",
          section_id: 1,
          section_title: "Test Section",
          current_user: %{email: "instructor@example.edu"},
          patch_url_type: :instructor_dashboard,
          student_id: nil,
          view: :insights,
          v25_migration: :done,
          email_modal_payload: payload
        })

      # Modal renders with the cohort recipient...
      assert has_element?(view, "#draft_email_modal_objectives_test-section_wrapper")
      assert html =~ "Draft Email"
      assert html =~ "emma@test.com"
      assert has_element?(view, "[data-role='low-proficiency-warning'][aria-hidden='true']")

      assert has_element?(view, "div.whitespace-nowrap", "Low")

      # ...and it is NOT nested inside the objectives table, so it escapes the table's
      # sticky-header stacking context (the regression this fix addresses).
      refute has_element?(
               view,
               "#objectives-table #draft_email_modal_objectives_test-section_wrapper"
             )
    end

    test "renders parent objectives in the instructor table and counts respect subobjective filters",
         %{
           conn: conn
         } do
      objectives = [
        %{
          resource_id: 1,
          title: "LO.02",
          objective: "LO.02",
          subobjective: nil,
          student_proficiency_obj: "Low",
          student_proficiency_subobj: nil,
          student_proficiency_obj_dist: %{},
          container_ids: [10],
          related_activities_count: 0
        },
        %{
          resource_id: 2,
          title: "Sub.LO.2a",
          objective: "LO.02",
          objective_resource_id: 1,
          subobjective: "Sub.LO.2a",
          student_proficiency_obj: "Low",
          student_proficiency_subobj: "Low",
          student_proficiency_obj_dist: %{},
          student_proficiency_subobj_dist: %{},
          container_ids: [10],
          related_activities_count: 0
        },
        %{
          resource_id: 3,
          title: "Sub.LO.2b",
          objective: "LO.02",
          objective_resource_id: 1,
          subobjective: "Sub.LO.2b",
          student_proficiency_obj: "Low",
          student_proficiency_subobj: "Medium",
          student_proficiency_obj_dist: %{},
          student_proficiency_subobj_dist: %{},
          container_ids: [10],
          related_activities_count: 0
        },
        %{
          resource_id: 4,
          title: "Sub.LO.2c",
          objective: "LO.02",
          objective_resource_id: 1,
          subobjective: "Sub.LO.2c",
          student_proficiency_obj: "Low",
          student_proficiency_subobj: "High",
          student_proficiency_obj_dist: %{},
          student_proficiency_subobj_dist: %{},
          container_ids: [10],
          related_activities_count: 0
        },
        %{
          resource_id: 5,
          title: "LO.99",
          objective: "LO.99",
          subobjective: nil,
          student_proficiency_obj: "Low",
          student_proficiency_subobj: nil,
          student_proficiency_obj_dist: %{},
          container_ids: [99],
          related_activities_count: 0
        },
        %{
          resource_id: 6,
          title: "Sub.LO.99a",
          objective: "LO.99",
          objective_resource_id: 5,
          subobjective: "Sub.LO.99a",
          student_proficiency_obj: "Low",
          student_proficiency_subobj: "Low",
          student_proficiency_obj_dist: %{},
          student_proficiency_subobj_dist: %{},
          container_ids: [99],
          related_activities_count: 0
        }
      ]

      params = %{
        "selected_card_value" => "low_proficiency_outcomes",
        "filter_by" => "10",
        "sort_by" => "objective_instructor_dashboard"
      }

      {:ok, view, _html} =
        live_component_isolated(conn, LearningObjectives, %{
          id: "learning-objectives-test",
          objectives_tab: %{objectives: objectives, navigator_items: []},
          params: params,
          section_slug: "test-section",
          section_id: 1,
          section_title: "Test Section",
          current_user: %{email: "instructor@example.edu"},
          patch_url_type: :instructor_dashboard,
          student_id: nil,
          view: :insights,
          v25_migration: :done
        })

      html = render(view)
      page_text = html |> Floki.parse_document!() |> Floki.text() |> String.replace(~r/\s+/, " ")

      assert page_text =~
               "Look at student proficiency by learning objective to identify where to focus instruction and support students."

      assert html =~ "Low Proficiency Learning Objectives"
      assert html =~ "Low Proficiency Sub-Objectives"
      assert html =~ "LO.02"
      refute html =~ "Sub.LO.2a"
      refute html =~ "Sub.LO.2b"
      refute html =~ "Sub.LO.2c"

      assert card_text(html, "low_proficiency_outcomes") =~ "1"
      assert card_text(html, "low_proficiency_outcomes") =~ "Learning objective"
      assert card_text(html, "low_proficiency_skills") =~ "1"
      assert card_text(html, "low_proficiency_skills") =~ "Sub-objective"

      assert has_element?(
               view,
               ~s(button[phx-value-selected="low_proficiency_outcomes"][aria-pressed="true"]),
               "Low Proficiency Learning Objectives"
             )
    end

    test "renders zero counts in low proficiency summary filters", %{conn: conn} do
      objectives = [
        %{
          resource_id: 1,
          title: "LO.01",
          objective: "LO.01",
          subobjective: nil,
          student_proficiency_obj: "High",
          student_proficiency_subobj: nil,
          student_proficiency_obj_dist: %{},
          container_ids: [10],
          related_activities_count: 0
        },
        %{
          resource_id: 2,
          title: "Sub.LO.1a",
          objective: "LO.01",
          objective_resource_id: 1,
          subobjective: "Sub.LO.1a",
          student_proficiency_obj: "High",
          student_proficiency_subobj: "Medium",
          student_proficiency_obj_dist: %{},
          student_proficiency_subobj_dist: %{},
          container_ids: [10],
          related_activities_count: 0
        }
      ]

      {:ok, _view, html} =
        live_component_isolated(conn, LearningObjectives, %{
          id: "learning-objectives-zero-counts-test",
          objectives_tab: %{objectives: objectives, navigator_items: []},
          params: %{},
          section_slug: "test-section",
          section_id: 1,
          section_title: "Test Section",
          current_user: %{email: "instructor@example.edu"},
          patch_url_type: :instructor_dashboard,
          student_id: nil,
          view: :insights,
          v25_migration: :done
        })

      assert card_text(html, "low_proficiency_outcomes") =~ "0"
      assert card_text(html, "low_proficiency_outcomes") =~ "Learning objectives"
      assert card_text(html, "low_proficiency_skills") =~ "0"
      assert card_text(html, "low_proficiency_skills") =~ "Sub-objectives"
    end

    test "module scope includes every parent of tagged children and counts each low child once" do
      [parent, child] = objectives_with_subobjective()

      other_parent = %{
        parent
        | resource_id: 3,
          title: "LO.03",
          objective: "LO.03",
          student_proficiency_obj: "High",
          container_ids: [99]
      }

      shared_child = %{
        child
        | objective: other_parent.objective,
          objective_resource_id: other_parent.resource_id,
          student_proficiency_obj: "High"
      }

      unmeasured_parent = %{
        parent
        | resource_id: 4,
          title: "LO.04",
          objective: "LO.04",
          student_proficiency_obj: "Not enough data",
          container_ids: []
      }

      unmeasured_child = %{
        child
        | resource_id: 5,
          objective: unmeasured_parent.objective,
          objective_resource_id: unmeasured_parent.resource_id,
          student_proficiency_obj: "Not enough data",
          student_proficiency_subobj: "Not enough data"
      }

      objectives = [
        %{parent | container_ids: []},
        child,
        other_parent,
        shared_child,
        unmeasured_parent,
        unmeasured_child,
        %{child | resource_id: 6, container_ids: [99]},
        %{parent | resource_id: 7, container_ids: [99]},
        %{parent | resource_id: 8, title: "LO.08", objective: "LO.08", container_ids: [10]}
      ]

      socket = %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, myself: %Phoenix.LiveComponent.CID{cid: 1}}
      }

      assigns = %{
        id: "learning-objectives-inferred-parent-test",
        objectives_tab: %{objectives: objectives, navigator_items: []},
        params: %{"filter_by" => "10"},
        section_slug: "test-section",
        section_id: 1,
        section_title: "Test Section",
        current_user: %{email: "instructor@example.edu"},
        patch_url_type: :instructor_dashboard,
        student_id: nil,
        view: :insights,
        v25_migration: :done
      }

      assert {:ok, updated_socket} = LearningObjectives.update(assigns, socket)
      assert Enum.map(updated_socket.assigns.table_model.rows, & &1.resource_id) == [1, 3, 4, 8]

      assert Enum.map(updated_socket.assigns.card_props, &{&1.value, &1.count}) == [
               low_proficiency_outcomes: 2,
               low_proficiency_skills: 1
             ]

      for {params, expected_ids} <- [
            {%{"selected_card_value" => "low_proficiency_skills"}, [1, 3]},
            {%{"selected_card_value" => "low_proficiency_outcomes"}, [1, 8]},
            {%{"selected_proficiency_ids" => "[4]"}, [4]},
            {%{"selected_proficiency_ids" => "[1]"}, [1, 8]},
            {%{"text_search" => "Sub.LO.01a", "selected_card_value" => "low_proficiency_skills"},
             [1, 3]}
          ] do
        assert {:ok, updated_socket} =
                 LearningObjectives.update(
                   %{assigns | params: Map.merge(assigns.params, params)},
                   socket
                 )

        assert Enum.map(updated_socket.assigns.table_model.rows, & &1.resource_id) ==
                 expected_ids
      end

      assert {:ok, updated_socket} =
               LearningObjectives.update(%{assigns | patch_url_type: :student_dashboard}, socket)

      assert Enum.sort(Enum.map(updated_socket.assigns.table_model.rows, & &1.resource_id)) ==
               [1, 2, 2, 3, 4, 5, 8]

      assert Enum.map(updated_socket.assigns.card_props, &{&1.value, &1.count}) == [
               low_proficiency_outcomes: 2,
               low_proficiency_skills: 1
             ]

      assert {:ok, updated_socket} =
               LearningObjectives.update(
                 %{
                   assigns
                   | patch_url_type: :student_dashboard,
                     params:
                       Map.put(assigns.params, "selected_card_value", "low_proficiency_outcomes")
                 },
                 socket
               )

      assert Enum.sort(Enum.map(updated_socket.assigns.table_model.rows, & &1.resource_id)) ==
               [1, 2, 8]

      assert {:ok, updated_socket} =
               LearningObjectives.update(
                 %{
                   assigns
                   | patch_url_type: :student_dashboard,
                     params:
                       Map.put(assigns.params, "selected_card_value", "low_proficiency_skills")
                 },
                 socket
               )

      assert Enum.map(updated_socket.assigns.table_model.rows, & &1.resource_id) == [2, 2]
    end

    test "keeps the targeted parent objective visible for tile deep-link context", %{conn: conn} do
      objectives = [
        %{
          resource_id: 1,
          title: "Objective 1",
          objective: "Objective 1",
          subobjective: nil,
          student_proficiency_obj: "Medium",
          student_proficiency_subobj: nil,
          student_proficiency_obj_dist: %{},
          container_ids: [10],
          related_activities_count: 0
        },
        %{
          resource_id: 2,
          title: "Sub-Objective 1.3",
          objective: "Objective 1",
          objective_resource_id: 1,
          subobjective: "Sub-Objective 1.3",
          student_proficiency_obj: "Medium",
          student_proficiency_subobj: "Low",
          student_proficiency_obj_dist: %{},
          student_proficiency_subobj_dist: %{},
          container_ids: [10],
          related_activities_count: 0
        }
      ]

      {:ok, view, _html} =
        live_component_isolated(conn, LearningObjectives, %{
          id: "learning-objectives-deep-link-parent",
          objectives_tab: %{objectives: objectives, navigator_items: []},
          params: %{
            "filter_by" => "10",
            "objective_id" => "1",
            "navigation_source" => "challenging_objectives_tile"
          },
          section_slug: "test-section",
          section_id: 1,
          section_title: "Test Section",
          current_user: %{email: "instructor@example.edu"},
          patch_url_type: :instructor_dashboard,
          student_id: nil,
          view: :insights,
          v25_migration: :done
        })

      assert render(view) =~ "Objective 1"
    end

    test "update seeds expanded rows for tile navigation handoff" do
      objectives = objectives_with_subobjective()

      socket =
        %Phoenix.LiveView.Socket{
          assigns: %{
            __changed__: %{},
            myself: %Phoenix.LiveComponent.CID{cid: 1}
          }
        }

      assigns = %{
        id: "learning-objectives-update-test",
        objectives_tab: %{objectives: objectives, navigator_items: []},
        params: %{
          "filter_by" => "10",
          "objective_id" => "1",
          "navigation_source" => "challenging_objectives_tile"
        },
        section_slug: "test-section",
        section_id: 1,
        section_title: "Test Section",
        current_user: %{email: "instructor@example.edu"},
        patch_url_type: :instructor_dashboard,
        student_id: nil,
        view: :insights,
        v25_migration: :done
      }

      assert {:ok, updated_socket} = LearningObjectives.update(assigns, socket)
      assert updated_socket.assigns.expanded_objectives == MapSet.new(["row_1"])

      assert updated_socket.assigns.table_model.data.expanded_rows ==
               MapSet.new(["row_1"])
    end

    test "initial_expanded_rows expands the targeted parent objective" do
      scoped_objectives = objectives_with_subobjective()

      assert LearningObjectives.initial_expanded_rows(scoped_objectives, %{
               objective_id: 1,
               subobjective_id: nil
             }) == MapSet.new(["row_1"])
    end

    test "initial_expanded_rows expands the parent row for a subobjective deep link" do
      scoped_objectives = objectives_with_subobjective()

      assert LearningObjectives.initial_expanded_rows(scoped_objectives, %{
               objective_id: 1,
               subobjective_id: 2
             }) == MapSet.new(["row_1"])
    end

    test "update seeds expanded rows for subobjective tile navigation handoff" do
      objectives = objectives_with_subobjective()

      socket =
        %Phoenix.LiveView.Socket{
          assigns: %{
            __changed__: %{},
            myself: %Phoenix.LiveComponent.CID{cid: 1}
          }
        }

      assigns = %{
        id: "learning-objectives-update-subobjective-test",
        objectives_tab: %{objectives: objectives, navigator_items: []},
        params: %{
          "filter_by" => "10",
          "objective_id" => "1",
          "subobjective_id" => "2",
          "navigation_source" => "challenging_objectives_tile"
        },
        section_slug: "test-section",
        section_id: 1,
        section_title: "Test Section",
        current_user: %{email: "instructor@example.edu"},
        patch_url_type: :instructor_dashboard,
        student_id: nil,
        view: :insights,
        v25_migration: :done
      }

      assert {:ok, updated_socket} = LearningObjectives.update(assigns, socket)
      assert updated_socket.assigns.expanded_objectives == MapSet.new(["row_1"])

      assert updated_socket.assigns.table_model.data.expanded_rows ==
               MapSet.new(["row_1"])
    end

    test "tile navigation adjusts pagination so the targeted objective is present" do
      objectives = paginated_objectives_fixture()

      socket =
        %Phoenix.LiveView.Socket{
          assigns: %{
            __changed__: %{},
            myself: %Phoenix.LiveComponent.CID{cid: 1}
          }
        }

      assigns = %{
        id: "learning-objectives-update-paginated-objective-test",
        objectives_tab: %{objectives: objectives, navigator_items: []},
        params: %{
          "limit" => "1",
          "offset" => "0",
          "objective_id" => "3",
          "navigation_source" => "challenging_objectives_tile"
        },
        section_slug: "test-section",
        section_id: 1,
        section_title: "Test Section",
        current_user: %{email: "instructor@example.edu"},
        patch_url_type: :instructor_dashboard,
        student_id: nil,
        view: :insights,
        v25_migration: :done
      }

      assert {:ok, updated_socket} = LearningObjectives.update(assigns, socket)
      assert updated_socket.assigns.params.offset == 2
      assert Enum.map(updated_socket.assigns.table_model.rows, & &1.resource_id) == [3]
      assert updated_socket.assigns.expanded_objectives == MapSet.new(["row_3"])
    end

    test "tile navigation adjusts pagination so the targeted subobjective is present" do
      objectives = paginated_objectives_fixture()

      socket =
        %Phoenix.LiveView.Socket{
          assigns: %{
            __changed__: %{},
            myself: %Phoenix.LiveComponent.CID{cid: 1}
          }
        }

      assigns = %{
        id: "learning-objectives-update-paginated-subobjective-test",
        objectives_tab: %{objectives: objectives, navigator_items: []},
        params: %{
          "limit" => "1",
          "offset" => "0",
          "objective_id" => "1",
          "subobjective_id" => "4",
          "navigation_source" => "challenging_objectives_tile"
        },
        section_slug: "test-section",
        section_id: 1,
        section_title: "Test Section",
        current_user: %{email: "instructor@example.edu"},
        patch_url_type: :instructor_dashboard,
        student_id: nil,
        view: :insights,
        v25_migration: :done
      }

      assert {:ok, updated_socket} = LearningObjectives.update(assigns, socket)
      assert updated_socket.assigns.params.offset == 2
      assert Enum.map(updated_socket.assigns.table_model.rows, & &1.resource_id) == [3]
      assert updated_socket.assigns.expanded_objectives == MapSet.new(["row_3"])
    end

    test "tile navigation paginates subobjective links using rendered parent rows" do
      objectives = objectives_with_prior_subobjective_row()

      socket =
        %Phoenix.LiveView.Socket{
          assigns: %{
            __changed__: %{},
            myself: %Phoenix.LiveComponent.CID{cid: 1}
          }
        }

      assigns = %{
        id: "learning-objectives-update-parent-only-pagination-test",
        objectives_tab: %{objectives: objectives, navigator_items: []},
        params: %{
          "limit" => "1",
          "offset" => "0",
          "objective_id" => "3",
          "subobjective_id" => "4",
          "navigation_source" => "challenging_objectives_tile"
        },
        section_slug: "test-section",
        section_id: 1,
        section_title: "Test Section",
        current_user: %{email: "instructor@example.edu"},
        patch_url_type: :instructor_dashboard,
        student_id: nil,
        view: :insights,
        v25_migration: :done
      }

      assert {:ok, updated_socket} = LearningObjectives.update(assigns, socket)
      assert updated_socket.assigns.params.offset == 1
      assert Enum.map(updated_socket.assigns.table_model.rows, & &1.resource_id) == [3]
      assert updated_socket.assigns.expanded_objectives == MapSet.new(["row_3"])
    end

    test "search expands only rows matched by subobjective text" do
      socket =
        %Phoenix.LiveView.Socket{
          assigns: %{
            __changed__: %{},
            myself: %Phoenix.LiveComponent.CID{cid: 1}
          }
        }

      assigns = %{
        id: "learning-objectives-search-expansion-test",
        objectives_tab: %{
          objectives: objectives_with_prior_subobjective_row(),
          navigator_items: []
        },
        params: %{"text_search" => "Parent 3"},
        section_slug: "test-section",
        section_id: 1,
        section_title: "Test Section",
        current_user: %{email: "instructor@example.edu"},
        patch_url_type: :instructor_dashboard,
        student_id: nil,
        view: :insights,
        v25_migration: :done
      }

      assert {:ok, updated_socket} = LearningObjectives.update(assigns, socket)
      assert Enum.map(updated_socket.assigns.table_model.rows, & &1.resource_id) == [3]
      assert updated_socket.assigns.expanded_objectives == MapSet.new()

      assert {:ok, updated_socket} =
               LearningObjectives.update(
                 put_in(assigns.params["text_search"], "Child 3.1"),
                 socket
               )

      assert Enum.map(updated_socket.assigns.table_model.rows, & &1.resource_id) == [3]
      assert updated_socket.assigns.expanded_objectives == MapSet.new(["row_3"])
    end

    test "ignores malformed text search params" do
      socket =
        %Phoenix.LiveView.Socket{
          assigns: %{
            __changed__: %{},
            myself: %Phoenix.LiveComponent.CID{cid: 1}
          }
        }

      assigns = %{
        id: "learning-objectives-malformed-search-test",
        objectives_tab: %{
          objectives: objectives_with_prior_subobjective_row(),
          navigator_items: []
        },
        params: %{"text_search" => ["Parent 3"]},
        section_slug: "test-section",
        section_id: 1,
        section_title: "Test Section",
        current_user: %{email: "instructor@example.edu"},
        patch_url_type: :instructor_dashboard,
        student_id: nil,
        view: :insights,
        v25_migration: :done
      }

      assert {:ok, updated_socket} = LearningObjectives.update(assigns, socket)
      assert Enum.map(updated_socket.assigns.table_model.rows, & &1.resource_id) == [1, 3]
      assert updated_socket.assigns.params.text_search == nil
    end

    test "initial_expanded_rows ignores unresolved deep-link ids" do
      scoped_objectives = objectives_with_subobjective()

      assert LearningObjectives.initial_expanded_rows(scoped_objectives, %{
               objective_id: 99,
               subobjective_id: 999
             }) == MapSet.new()
    end

    test "starting_expanded_objectives resets prior expansion state for tile navigation" do
      socket = %Phoenix.LiveView.Socket{assigns: %{expanded_objectives: MapSet.new(["row_1"])}}

      assert LearningObjectives.starting_expanded_objectives(socket, %{
               navigation_source: "challenging_objectives_tile"
             }) == MapSet.new()
    end

    test "starting_expanded_objectives preserves prior expansion state outside tile navigation" do
      existing = MapSet.new(["row_1"])
      socket = %Phoenix.LiveView.Socket{assigns: %{expanded_objectives: existing}}

      assert LearningObjectives.starting_expanded_objectives(socket, %{}) == existing
    end

    test "emits navigation telemetry when arriving from challenging objectives tile", %{
      conn: conn
    } do
      handler_id = "challenging-objectives-nav-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler_id,
        [:oli, :instructor_dashboard, :challenging_objectives, :navigation],
        fn event, measurements, metadata, pid ->
          send(pid, {:telemetry_event, event, measurements, metadata})
        end,
        self()
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      {:ok, _view, _html} =
        live_component_isolated(conn, LearningObjectives, %{
          id: "learning-objectives-telemetry-test",
          objectives_tab: %{objectives: objectives_with_subobjective(), navigator_items: []},
          params: %{
            "navigation_source" => "challenging_objectives_tile",
            "objective_id" => "1",
            "selected_card_value" => "low_proficiency_outcomes",
            "filter_by" => "10"
          },
          section_slug: "test-section",
          section_id: 1,
          section_title: "Test Section",
          current_user: %{email: "instructor@example.edu"},
          patch_url_type: :instructor_dashboard,
          student_id: nil,
          view: :insights,
          v25_migration: :done
        })

      assert_receive {:telemetry_event,
                      [:oli, :instructor_dashboard, :challenging_objectives, :navigation],
                      %{count: 1},
                      %{
                        source: "challenging_objectives_tile",
                        target: "objective",
                        filter_by: 10
                      }}
    end
  end

  defp card_text(html, value) do
    {:ok, document} = Floki.parse_document(html)
    [card] = Floki.find(document, ~s(button[phx-value-selected="#{value}"]))
    Floki.text(card)
  end

  defp objectives_with_subobjective do
    [
      %{
        resource_id: 1,
        title: "LO.01",
        objective: "LO.01",
        subobjective: nil,
        student_proficiency_obj: "Low",
        student_proficiency_subobj: nil,
        student_proficiency_obj_dist: %{},
        container_ids: [10],
        related_activities_count: 0
      },
      %{
        resource_id: 2,
        title: "Sub.LO.01a",
        objective: "LO.01",
        objective_resource_id: 1,
        subobjective: "Sub.LO.01a",
        student_proficiency_obj: "Low",
        student_proficiency_subobj: "Low",
        student_proficiency_obj_dist: %{},
        student_proficiency_subobj_dist: %{},
        container_ids: [10],
        related_activities_count: 0
      }
    ]
  end

  defp paginated_objectives_fixture do
    [
      %{
        resource_id: 1,
        title: "Objective 1",
        objective: "Objective 1",
        subobjective: nil,
        student_proficiency_obj: "Low",
        student_proficiency_subobj: nil,
        student_proficiency_obj_dist: %{},
        container_ids: [10],
        related_activities_count: 0
      },
      %{
        resource_id: 2,
        title: "Objective 2",
        objective: "Objective 2",
        subobjective: nil,
        student_proficiency_obj: "Low",
        student_proficiency_subobj: nil,
        student_proficiency_obj_dist: %{},
        container_ids: [10],
        related_activities_count: 0
      },
      %{
        resource_id: 3,
        title: "Objective 3",
        objective: "Objective 3",
        subobjective: nil,
        student_proficiency_obj: "Low",
        student_proficiency_subobj: nil,
        student_proficiency_obj_dist: %{},
        container_ids: [10],
        related_activities_count: 0
      },
      %{
        resource_id: 4,
        title: "Sub-Objective 3.1",
        objective: "Objective 3",
        objective_resource_id: 3,
        subobjective: "Sub-Objective 3.1",
        student_proficiency_obj: "Low",
        student_proficiency_subobj: "Low",
        student_proficiency_obj_dist: %{},
        student_proficiency_subobj_dist: %{},
        container_ids: [10],
        related_activities_count: 0
      }
    ]
  end

  defp objectives_with_prior_subobjective_row do
    [
      %{
        resource_id: 1,
        title: "Objective 1",
        objective: "Objective 1",
        subobjective: nil,
        student_proficiency_obj: "Low",
        student_proficiency_subobj: nil,
        student_proficiency_obj_dist: %{},
        container_ids: [10],
        related_activities_count: 0
      },
      %{
        resource_id: 2,
        title: "Sub-Objective 1.1",
        objective: "Objective 1",
        objective_resource_id: 1,
        subobjective: "Sub-Objective 1.1",
        student_proficiency_obj: "Low",
        student_proficiency_subobj: "Low",
        student_proficiency_obj_dist: %{},
        student_proficiency_subobj_dist: %{},
        container_ids: [10],
        related_activities_count: 0
      },
      %{
        resource_id: 3,
        title: "Parent 3",
        objective: "Parent 3",
        subobjective: nil,
        student_proficiency_obj: "Low",
        student_proficiency_subobj: nil,
        student_proficiency_obj_dist: %{},
        container_ids: [10],
        related_activities_count: 0
      },
      %{
        resource_id: 4,
        title: "Child 3.1",
        objective: "Parent 3",
        objective_resource_id: 3,
        subobjective: "Child 3.1",
        student_proficiency_obj: "Low",
        student_proficiency_subobj: "Low",
        student_proficiency_obj_dist: %{},
        student_proficiency_subobj_dist: %{},
        container_ids: [10],
        related_activities_count: 0
      }
    ]
  end
end
