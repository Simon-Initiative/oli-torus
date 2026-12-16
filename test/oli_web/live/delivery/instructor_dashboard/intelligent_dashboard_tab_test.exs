defmodule OliWeb.Delivery.InstructorDashboard.IntelligentDashboardTabTest do
  use Oli.DataCase, async: false

  import ExUnit.CaptureLog
  import Oli.Factory

  alias Oli.Dashboard.LiveDataCoordinator
  alias Oli.Dashboard.Oracle.Result
  alias Oli.Delivery.Sections
  alias Oli.InstructorDashboard.SummaryRecommendationAdapter
  alias Oli.Resources.ResourceType
  alias OliWeb.Delivery.InstructorDashboard.IntelligentDashboardTab

  defmodule StubSummaryRecommendationAdapter do
    @behaviour SummaryRecommendationAdapter

    @impl true
    def request_regenerate(context, recommendation_id) do
      send(
        Application.fetch_env!(:oli, :summary_recommendation_test_pid),
        {:regenerate_requested, context, recommendation_id}
      )

      case Application.get_env(:oli, :summary_recommendation_regenerate_result, {:error, :boom}) do
        {:ok, recommendation} -> {:ok, %{recommendation: recommendation}}
        other -> other
      end
    end

    @impl true
    def submit_sentiment(context, recommendation_id, sentiment) do
      send(
        Application.fetch_env!(:oli, :summary_recommendation_test_pid),
        {:sentiment_submitted, context, recommendation_id, sentiment}
      )

      case Application.get_env(:oli, :summary_recommendation_sentiment_result, :ok) do
        {:ok, recommendation} -> {:ok, %{recommendation: recommendation}}
        other -> other
      end
    end

    @impl true
    def submit_additional_feedback(context, recommendation_id, feedback_text) do
      send(
        Application.fetch_env!(:oli, :summary_recommendation_test_pid),
        {:additional_feedback_submitted, context, recommendation_id, feedback_text}
      )

      case Application.get_env(:oli, :summary_recommendation_additional_feedback_result) do
        {:ok, feedback} -> {:ok, feedback}
        nil -> {:ok, %{id: 1, feedback_text: feedback_text}}
        other -> other
      end
    end
  end

  setup do
    original_adapter = Application.get_env(:oli, :summary_recommendation_adapter)
    original_test_pid = Application.get_env(:oli, :summary_recommendation_test_pid)
    original_regenerate = Application.get_env(:oli, :summary_recommendation_regenerate_result)
    original_sentiment = Application.get_env(:oli, :summary_recommendation_sentiment_result)

    original_additional_feedback =
      Application.get_env(:oli, :summary_recommendation_additional_feedback_result)

    Application.put_env(:oli, :summary_recommendation_adapter, StubSummaryRecommendationAdapter)
    Application.put_env(:oli, :summary_recommendation_test_pid, self())

    on_exit(fn ->
      restore_env(:summary_recommendation_adapter, original_adapter)
      restore_env(:summary_recommendation_test_pid, original_test_pid)
      restore_env(:summary_recommendation_regenerate_result, original_regenerate)
      restore_env(:summary_recommendation_sentiment_result, original_sentiment)

      restore_env(
        :summary_recommendation_additional_feedback_result,
        original_additional_feedback
      )
    end)

    :ok
  end

  describe "runtime oracle loading" do
    test "publishes each completed oracle without waiting for the remaining tiles" do
      test_pid = self()
      context = %{section_id: 123}

      load_result = fn oracle_key, received_context ->
        send(test_pid, {:oracle_started, oracle_key, self()})

        receive do
          {:release_oracle, ^oracle_key} ->
            %{oracle_key: oracle_key, context: received_context}
        end
      end

      stream =
        Task.async(fn ->
          IntelligentDashboardTab.stream_dashboard_runtime_results(
            [:progress, :support],
            7,
            context,
            test_pid,
            load_result
          )
        end)

      oracle_processes =
        for _ <- 1..2, into: %{} do
          assert_receive {:oracle_started, oracle_key, oracle_pid}
          {oracle_key, oracle_pid}
        end

      send(oracle_processes.progress, {:release_oracle, :progress})

      assert_receive {:dashboard_runtime_oracle_result, 7, ^context, :progress,
                      %{oracle_key: :progress}}

      refute_receive {:dashboard_runtime_oracle_result, 7, ^context, :support, _}
      refute Task.yield(stream, 0)

      send(oracle_processes.support, {:release_oracle, :support})

      assert_receive {:dashboard_runtime_oracle_result, 7, ^context, :support,
                      %{oracle_key: :support}}

      assert_receive {:dashboard_runtime_stream_complete, stream_pid, completion_ref}
      refute Task.yield(stream, 0)

      send(stream_pid, {:dashboard_runtime_stream_ack, completion_ref})
      assert Task.await(stream) == :ok
    end

    test "publishes a keyed error without preventing sibling oracle results" do
      test_pid = self()
      context = %{section_id: 123}

      load_result = fn
        :progress, _context -> raise "oracle failed"
        :support, received_context -> %{oracle_key: :support, context: received_context}
      end

      stream =
        Task.async(fn ->
          IntelligentDashboardTab.stream_dashboard_runtime_results(
            [:progress, :support],
            7,
            context,
            test_pid,
            load_result
          )
        end)

      assert_receive {:dashboard_runtime_oracle_result, 7, ^context, :progress,
                      %{
                        oracle_key: :progress,
                        status: :error,
                        reason: {:runtime_load_failed, :error}
                      }}

      assert_receive {:dashboard_runtime_oracle_result, 7, ^context, :support,
                      %{oracle_key: :support}}

      assert_receive {:dashboard_runtime_stream_complete, stream_pid, completion_ref}
      send(stream_pid, {:dashboard_runtime_stream_ack, completion_ref})
      assert Task.await(stream) == :ok
    end

    test "returns an error when the completion acknowledgement times out" do
      test_pid = self()

      stream =
        Task.async(fn ->
          IntelligentDashboardTab.stream_dashboard_runtime_results(
            [],
            7,
            %{section_id: 123},
            test_pid,
            fn _oracle_key, _context -> :unused end,
            10
          )
        end)

      assert_receive {:dashboard_runtime_stream_complete, stream_pid, _completion_ref}
      assert stream_pid == stream.pid
      assert Task.await(stream) == {:error, :request_timed_out}
    end

    test "a failed runtime load releases every oracle assigned to that task" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          dashboard_inflight_oracles: MapSet.new([:progress, :support, :unrelated])
        }
      }

      assert {:noreply, socket} =
               IntelligentDashboardTab.handle_dashboard_runtime_async(
                 socket,
                 [:progress, :support],
                 {:exit, :boom}
               )

      assert socket.assigns.dashboard_inflight_oracles == MapSet.new([:unrelated])
    end

    test "a scope change queued during rapid navigation loads with its own scope once promoted" do
      section = insert(:section)
      user = insert(:user)
      scope_a = %{container_type: :container, container_id: 101}
      scope_b = %{container_type: :course, container_id: nil}
      profile = %{required: [:oracle_instructor_scope_resources], optional: []}

      context_for = fn scope ->
        %{
          dashboard_context_type: :section,
          dashboard_context_id: section.id,
          user_id: user.id,
          scope: scope
        }
      end

      context_a = context_for.(scope_a)
      coordinator_opts = fn context -> [context: context, cache_opts: [inprocess_store: nil]] end

      # Scope A is in flight; a second change inside the scrub window queues scope B behind it.
      coordinator = LiveDataCoordinator.new_session(scrub_threshold: 2)

      {:ok, coordinator, _actions} =
        LiveDataCoordinator.request_scope_change(
          coordinator,
          scope_a,
          profile,
          coordinator_opts.(context_a)
        )

      {:ok, coordinator, _actions} =
        LiveDataCoordinator.request_scope_change(
          coordinator,
          scope_b,
          profile,
          coordinator_opts.(context_for.(scope_b))
        )

      assert LiveDataCoordinator.State.queued?(coordinator)

      socket =
        %Phoenix.LiveView.Socket{
          transport_pid: self(),
          assigns: %{
            __changed__: %{},
            section: section,
            current_user: user,
            dashboard_scope: IntelligentDashboardTab.scope_selector(scope_b),
            dashboard_request_token: 1,
            dashboard_coordinator_state: coordinator,
            dashboard_revisit_hydration: %{source: :skipped, revisit_hits: 0, revisit_misses: 0},
            dashboard: %{}
          }
        }
        |> IntelligentDashboardTab.ensure_initialized()

      # The result that completes scope A's request promotes the queued scope B request.
      {:noreply, _socket} =
        IntelligentDashboardTab.handle_dashboard_runtime_oracle_result(
          socket,
          1,
          context_a,
          :oracle_instructor_scope_resources,
          Result.ok(:oracle_instructor_scope_resources, %{items: []},
            version: 1,
            metadata: %{source: :runtime}
          )
        )

      # Scope B's runtime loads must run with scope B's context, not with scope A's.
      assert_receive {:dashboard_runtime_oracle_result, 2, %{scope: loaded_scope},
                      :oracle_instructor_scope_resources, _result},
                     5_000

      assert loaded_scope == scope_b

      # The other dashboard tiles share this test's database connection.
      assert_receive {:dashboard_runtime_stream_complete, task_pid, completion_ref}, 5_000
      send(task_pid, {:dashboard_runtime_stream_ack, completion_ref})
    end
  end

  describe "parse_scope/1" do
    test "parses the course scope" do
      assert IntelligentDashboardTab.parse_scope("course") == %{
               container_type: :course,
               container_id: nil
             }
    end

    test "parses a valid container scope" do
      assert IntelligentDashboardTab.parse_scope("container:123") == %{
               container_type: :container,
               container_id: 123
             }
    end

    test "falls back to the course scope for invalid values" do
      assert IntelligentDashboardTab.parse_scope(nil) == %{
               container_type: :course,
               container_id: nil
             }

      assert IntelligentDashboardTab.parse_scope("container:not-a-number") == %{
               container_type: :course,
               container_id: nil
             }

      assert IntelligentDashboardTab.parse_scope("container:-1") == %{
               container_type: :course,
               container_id: nil
             }

      assert IntelligentDashboardTab.parse_scope("wat") == %{
               container_type: :course,
               container_id: nil
             }
    end
  end

  describe "scope_selector/1" do
    test "builds the canonical selector string for a container scope" do
      assert IntelligentDashboardTab.scope_selector(%{
               container_type: :container,
               container_id: 456
             }) ==
               "container:456"
    end

    test "falls back to course for non-container scopes" do
      assert IntelligentDashboardTab.scope_selector(%{container_type: :course}) == "course"
      assert IntelligentDashboardTab.scope_selector(%{}) == "course"
    end
  end

  describe "path/2" do
    test "builds the canonical dashboard path and url-encodes the scope selector" do
      socket = %Phoenix.LiveView.Socket{assigns: %{section: %{slug: "elixir_30"}}}

      assert IntelligentDashboardTab.path(socket, "container:151334") ==
               "/sections/elixir_30/instructor_dashboard/insights/dashboard?dashboard_scope=container%3A151334"
    end
  end

  describe "default_summary_tile_state/0" do
    test "returns a neutral recommendation interaction state" do
      assert IntelligentDashboardTab.default_summary_tile_state() == %{
               scope_selector: nil,
               regenerate_in_flight?: false,
               submitted_sentiment: nil,
               last_recommendation_id: nil,
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }
    end
  end

  describe "parse_student_support_tile_state/1" do
    test "normalizes tile-local dashboard params" do
      assert IntelligentDashboardTab.parse_student_support_tile_state(%{
               "tile_support" => %{
                 "bucket" => "struggling",
                 "filter" => "inactive",
                 "page" => "2",
                 "q" => " ada "
               }
             }) == %{
               selected_bucket_id: "struggling",
               selected_activity_filter: :inactive,
               search_term: "ada",
               page: 2,
               visible_count: 40
             }
    end

    test "falls back safely when tile_support is not a map" do
      assert IntelligentDashboardTab.parse_student_support_tile_state(%{
               "tile_support" => "bad"
             }) == %{
               selected_bucket_id: nil,
               selected_activity_filter: :all,
               search_term: "",
               page: 1,
               visible_count: 20
             }
    end
  end

  describe "parse_assessments_tile_state/1" do
    test "normalizes tile-local dashboard params" do
      assert IntelligentDashboardTab.parse_assessments_tile_state(%{
               "tile_assessments" => %{"expanded" => "123"}
             }) == %{
               expanded_assessment_id: 123
             }
    end

    test "falls back safely when tile_assessments is not a map" do
      assert IntelligentDashboardTab.parse_assessments_tile_state(%{
               "tile_assessments" => "bad"
             }) == %{
               expanded_assessment_id: nil
             }
    end
  end

  describe "student_support_path/2" do
    test "preserves only dashboard and namespaced tile params" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          section: %{slug: "elixir_30"},
          dashboard_scope: "course",
          params: %{
            "view" => "insights",
            "active_tab" => "dashboard",
            "section_slug" => "elixir_30",
            "dashboard_scope" => "course",
            "tile_support" => %{"filter" => "inactive"}
          }
        }
      }

      assert IntelligentDashboardTab.student_support_path(socket, %{bucket: "on_track", page: 1}) ==
               "/sections/elixir_30/instructor_dashboard/insights/dashboard?dashboard_scope=course&tile_support[bucket]=on_track&tile_support[filter]=inactive"
    end
  end

  describe "assessments_path/2" do
    test "preserves only dashboard and namespaced tile params" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          section: %{slug: "elixir_30"},
          dashboard_scope: "course",
          params: %{
            "view" => "insights",
            "active_tab" => "dashboard",
            "section_slug" => "elixir_30",
            "dashboard_scope" => "course",
            "tile_support" => %{"filter" => "inactive"}
          }
        }
      }

      assert IntelligentDashboardTab.assessments_path(socket, %{expanded: 456}) ==
               "/sections/elixir_30/instructor_dashboard/insights/dashboard?dashboard_scope=course&tile_assessments[expanded]=456&tile_support[filter]=inactive"
    end
  end

  describe "parse_progress_tile_state/1" do
    test "normalizes progress tile params" do
      assert IntelligentDashboardTab.parse_progress_tile_state(%{
               "tile_progress" => %{"threshold" => "80", "mode" => "percent", "page" => "3"}
             }) == %{
               completion_threshold: 80,
               y_axis_mode: :percent,
               page: 3
             }
    end

    test "falls back safely when tile_progress is not a map" do
      assert IntelligentDashboardTab.parse_progress_tile_state(%{"tile_progress" => "bad"}) == %{
               completion_threshold: 100,
               y_axis_mode: :count,
               page: 1
             }
    end
  end

  describe "progress_tile_path/2" do
    test "preserves only dashboard and namespaced tile params" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          section: %{slug: "elixir_30"},
          dashboard_scope: "course",
          params: %{
            "view" => "insights",
            "active_tab" => "dashboard",
            "dashboard_scope" => "course",
            "tile_progress" => %{"mode" => "percent"}
          }
        }
      }

      assert IntelligentDashboardTab.progress_tile_path(socket, %{threshold: 80, page: 2}) ==
               "/sections/elixir_30/instructor_dashboard/insights/dashboard?dashboard_scope=course&tile_progress[mode]=percent&tile_progress[page]=2&tile_progress[threshold]=80"
    end

    test "preserves the current page when only threshold changes" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          section: %{slug: "elixir_30"},
          dashboard_scope: "course",
          params: %{
            "dashboard_scope" => "course",
            "tile_progress" => %{"mode" => "percent", "page" => "3", "threshold" => "60"}
          }
        }
      }

      assert IntelligentDashboardTab.progress_tile_path(socket, %{threshold: 80}) ==
               "/sections/elixir_30/instructor_dashboard/insights/dashboard?dashboard_scope=course&tile_progress[mode]=percent&tile_progress[page]=3&tile_progress[threshold]=80"
    end
  end

  describe "path/3" do
    test "resets tile_progress page when the dashboard scope changes" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          section: %{slug: "elixir_30"},
          dashboard_scope: "course",
          params: %{
            "dashboard_scope" => "course",
            "tile_progress" => %{"mode" => "percent", "threshold" => "80", "page" => "3"}
          }
        }
      }

      assert IntelligentDashboardTab.path(socket, "container:123") ==
               "/sections/elixir_30/instructor_dashboard/insights/dashboard?dashboard_scope=container%3A123&tile_progress[mode]=percent&tile_progress[threshold]=80"
    end
  end

  describe "validate_scope_selector/3" do
    test "accepts course scope" do
      assert IntelligentDashboardTab.validate_scope_selector(%{}, nil, "course") ==
               {:ok, "course"}
    end

    test "accepts a valid container from assigned containers" do
      section = %{slug: "example-section"}
      containers = {1, [%{id: 123}]}

      assert IntelligentDashboardTab.validate_scope_selector(section, containers, "container:123") ==
               {:ok, "container:123"}
    end

    test "rejects an invalid container from assigned containers" do
      section = %{slug: "example-section"}
      containers = {1, [%{id: 123}]}

      assert IntelligentDashboardTab.validate_scope_selector(section, containers, "container:999") ==
               :error
    end
  end

  describe "normalize_scope_selector/3" do
    test "falls back to course for an invalid container" do
      section = %{slug: "example-section"}
      containers = {1, [%{id: 123}]}

      assert IntelligentDashboardTab.normalize_scope_selector(
               section,
               containers,
               "container:999"
             ) ==
               "course"
    end

    test "returns the canonical selector for a valid container" do
      section = %{slug: "example-section"}
      containers = {1, [%{id: 123}]}

      assert IntelligentDashboardTab.normalize_scope_selector(
               section,
               containers,
               "container:123"
             ) ==
               "container:123"
    end
  end

  describe "navigator_items/1" do
    test "overlays suppression-aware numbering onto the dashboard scope navigator" do
      %{
        section: section,
        unit1_resource: unit1_resource,
        unit2_resource: unit2_resource
      } = Oli.Seeder.base_project_with_larger_hierarchy()

      {:ok, section} =
        Oli.Delivery.Sections.update_section(section, %{
          unnumbered_unit_ids: [unit1_resource.id]
        })

      {_count, items} = IntelligentDashboardTab.navigator_items(section)

      unit1_item = Enum.find(items, &(&1.resource_id == unit1_resource.id))
      unit2_item = Enum.find(items, &(&1.resource_id == unit2_resource.id))

      # Unit 1 is suppressed -- no display number -- while Unit 2 is renumbered to 1
      # since Unit 1 no longer consumes a numbering slot.
      assert unit1_item.numbering_index == nil
      assert unit1_item.numbering_level == 1
      assert unit2_item.numbering_index == 1
    end

    test "keeps a suppressed middle unit in its document position instead of sorting it by its nil numbering_index" do
      author = insert(:author)
      project = insert(:project, authors: [author])

      unit_a =
        insert(:revision, resource_type_id: ResourceType.id_for_container(), title: "Alpha")

      unit_b = insert(:revision, resource_type_id: ResourceType.id_for_container(), title: "Beta")

      unit_c =
        insert(:revision, resource_type_id: ResourceType.id_for_container(), title: "Gamma")

      container_revision =
        insert(:revision,
          resource_type_id: ResourceType.id_for_container(),
          children: [unit_a.resource_id, unit_b.resource_id, unit_c.resource_id],
          title: "Root Container"
        )

      all_revisions = [unit_a, unit_b, unit_c, container_revision]

      Enum.each(all_revisions, fn revision ->
        insert(:project_resource, project_id: project.id, resource_id: revision.resource_id)
      end)

      publication =
        insert(:publication, project: project, root_resource_id: container_revision.resource_id)

      Enum.each(all_revisions, fn revision ->
        insert(:published_resource,
          publication: publication,
          resource: revision.resource,
          revision: revision,
          author: author
        )
      end)

      section = insert(:section, base_project: project)
      {:ok, section} = Sections.create_section_resources(section, publication)

      {:ok, section} =
        Sections.update_section(section, %{unnumbered_unit_ids: [unit_b.resource_id]})

      {_count, items} = IntelligentDashboardTab.navigator_items(section)

      # "Entire Course" is always first; the 3 units must follow in their real document
      # order -- Beta (suppressed) between Alpha and Gamma -- not sorted to the end of the
      # list the way its nil numbering_index would put it.
      titles = Enum.map(items, & &1.title)
      assert titles == ["Entire Course", "Alpha", "Beta", "Gamma"]
    end
  end

  describe "handle_dashboard_request_timeout/2" do
    test "fails closed when no authenticated user id is available" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, section: %{id: 123}, dashboard_scope: "course"}
      }

      assert {:noreply, updated_socket} =
               IntelligentDashboardTab.handle_dashboard_request_timeout(socket, 1)

      assert updated_socket.assigns.dashboard.runtime_status_text =~ "missing_user_id"
    end
  end

  describe "handle_dashboard_summary_recommendation_result/4" do
    test "applies the active async recommendation result to the dashboard summary" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          dashboard: %{summary_recommendation: nil, summary_status: "Loading recommendation"},
          dashboard_request_token: 101,
          dashboard_scope: "course",
          dashboard_summary_recommendation_request: %{
            request_token: 101,
            scope_selector: "course",
            status: :started
          }
        }
      }

      recommendation = %{
        id: 77,
        state: :ready,
        generation_mode: :implicit,
        message: "Review Module 3 assessment performance."
      }

      assert {:noreply, socket} =
               IntelligentDashboardTab.handle_dashboard_summary_recommendation_result(
                 socket,
                 101,
                 "course",
                 {:ok, recommendation}
               )

      assert socket.assigns.dashboard.summary_recommendation == recommendation
      assert socket.assigns.dashboard.summary_status == "Showing latest recommendation"
    end

    test "shows the recommendation as unavailable instead of thinking when the request fails" do
      socket =
        recommendation_result_socket(%{
          status: :thinking,
          recommendation_id: nil,
          body: nil
        })

      assert {:noreply, socket} =
               IntelligentDashboardTab.handle_dashboard_summary_recommendation_result(
                 socket,
                 101,
                 "course",
                 {:error, :generation_failed}
               )

      assert socket.assigns.dashboard.summary_projection.recommendation.status == :unavailable
      assert socket.assigns.dashboard.summary_projection_status == %{status: :ready}
    end

    test "keeps a displayed recommendation when a later recommendation request fails" do
      displayed = %{
        status: :ready,
        recommendation_id: "77",
        body: "Review Module 3 assessment performance."
      }

      socket = recommendation_result_socket(displayed)

      assert {:noreply, socket} =
               IntelligentDashboardTab.handle_dashboard_summary_recommendation_result(
                 socket,
                 101,
                 "course",
                 {:error, :generation_failed}
               )

      assert socket.assigns.dashboard.summary_projection.recommendation == displayed
    end

    test "ignores stale async recommendation results from an older dashboard load token" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          dashboard: %{summary_recommendation: nil, summary_status: "Loading recommendation"},
          dashboard_request_token: 202,
          dashboard_scope: "container:22",
          dashboard_summary_recommendation_request: %{
            request_token: 202,
            scope_selector: "container:22",
            status: :started
          },
          dashboard_summary_recommendation_job_tokens: %{"container:22" => [202]}
        }
      }

      assert {:noreply, socket} =
               IntelligentDashboardTab.handle_dashboard_summary_recommendation_result(
                 socket,
                 201,
                 "container:22",
                 {:ok,
                  %{
                    id: 90,
                    state: :ready,
                    generation_mode: :implicit,
                    message: "This should be ignored."
                  }}
               )

      assert socket.assigns.dashboard.summary_recommendation == nil
      assert socket.assigns.dashboard.summary_status == "Loading recommendation"
    end

    test "applies a late ok result when scope matches after navigation cleared the request assign" do
      # Coordinator advances `dashboard_request_token` and clears
      # `dashboard_summary_recommendation_request` on scope change, but the async Task still
      # sends the original token. The UI must still accept the completion for the current scope
      # while that token remains registered as in-flight.
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          dashboard: %{
            summary_recommendation: %{state: :generating, message: nil},
            summary_status: "Regenerating recommendation"
          },
          dashboard_request_token: 999,
          dashboard_scope: "course",
          dashboard_summary_recommendation_request: nil,
          dashboard_summary_recommendation_job_tokens: %{"course" => [101]}
        }
      }

      recommendation = %{
        id: 55,
        state: :ready,
        generation_mode: :explicit_regen,
        message: "Updated after scope round-trip."
      }

      assert {:noreply, socket} =
               IntelligentDashboardTab.handle_dashboard_summary_recommendation_result(
                 socket,
                 101,
                 "course",
                 {:ok, recommendation}
               )

      assert socket.assigns.dashboard.summary_recommendation == recommendation
      assert socket.assigns.dashboard.summary_status == "Showing latest regeneration"
    end

    test "remote updated recommendation clears the regenerating tile state and replaces the visible summary" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          section: %{id: 42},
          dashboard_scope: "course",
          active_tab: :dashboard,
          view: :insights,
          dashboard: %{
            summary_projection: %{
              recommendation: %{
                recommendation_id: "rec-1",
                label: "AI Recommendation",
                state: :generating,
                generation_mode: :explicit_regen,
                body: nil,
                can_regenerate?: true,
                can_submit_sentiment?: false
              }
            },
            summary_status: "Regenerating recommendation"
          },
          summary_tile_state:
            summary_tile_state(%{
              scope_selector: "course",
              regenerate_in_flight?: true,
              submitted_sentiment: nil,
              last_recommendation_id: "rec-1"
            })
        }
      }

      recommendation = %{
        id: 55,
        state: :ready,
        generation_mode: :explicit_regen,
        message: "Updated after scope round-trip."
      }

      assert {:noreply, updated} =
               IntelligentDashboardTab.handle_remote_recommendation_updated(
                 socket,
                 42,
                 "course",
                 recommendation
               )

      assert get_in(updated.assigns, [
               :dashboard,
               :summary_projection,
               :recommendation,
               :recommendation_id
             ]) ==
               "55"

      assert updated.assigns.dashboard.summary_status == "Showing latest regeneration"

      assert updated.assigns.summary_tile_state == %{
               scope_selector: "course",
               regenerate_in_flight?: false,
               submitted_sentiment: nil,
               last_recommendation_id: "55",
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }
    end

    test "ignores a late ok result when the request assign is gone and the token is no longer registered" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          dashboard: %{
            summary_recommendation: %{
              id: 77,
              state: :ready,
              message: "Newest visible recommendation"
            },
            summary_status: "Showing latest recommendation"
          },
          dashboard_request_token: 999,
          dashboard_scope: "course",
          dashboard_summary_recommendation_request: nil,
          dashboard_summary_recommendation_job_tokens: %{}
        }
      }

      recommendation = %{
        id: 55,
        state: :ready,
        generation_mode: :explicit_regen,
        message: "Older late completion that should not overwrite."
      }

      assert {:noreply, socket} =
               IntelligentDashboardTab.handle_dashboard_summary_recommendation_result(
                 socket,
                 101,
                 "course",
                 {:ok, recommendation}
               )

      assert socket.assigns.dashboard.summary_recommendation == %{
               id: 77,
               state: :ready,
               message: "Newest visible recommendation"
             }

      assert socket.assigns.dashboard.summary_status == "Showing latest recommendation"
    end

    test "stashes ok result for another scope when completion arrives while viewing a different scope" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          dashboard: %{summary_recommendation: nil, summary_status: "Loading recommendation"},
          dashboard_request_token: 501,
          dashboard_scope: "container:9",
          dashboard_summary_recommendation_request: nil,
          dashboard_pending_summary_recommendations: %{},
          dashboard_summary_recommendation_job_tokens: %{"course" => [100]}
        }
      }

      recommendation = %{
        id: 42,
        state: :fallback,
        generation_mode: :explicit_regen,
        message: "Fallback after provider failure."
      }

      assert {:noreply, socket} =
               IntelligentDashboardTab.handle_dashboard_summary_recommendation_result(
                 socket,
                 100,
                 "course",
                 {:ok, recommendation}
               )

      assert socket.assigns.dashboard_pending_summary_recommendations["course"] ==
               {100, {:ok, recommendation}}

      assert socket.assigns.dashboard.summary_recommendation == nil
    end

    test "applies late regenerate completion when a newer request is already marked completed for the same scope" do
      # Regression: implicit summary can complete with token 3 while Regenerate (token 1) finishes
      # afterward; the older Task message must still apply if token 1 remains registered.
      recommendation = %{
        id: 86,
        state: :fallback,
        generation_mode: :explicit_regen,
        message: "There is no specific recommendation at this point in time."
      }

      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          dashboard: %{
            summary_recommendation: %{state: :generating},
            summary_status: "Generating recommendation"
          },
          dashboard_request_token: 3,
          dashboard_scope: "container:5177",
          dashboard_summary_recommendation_request: %{
            status: :completed,
            request_token: 3,
            scope_selector: "container:5177"
          },
          dashboard_summary_recommendation_job_tokens: %{"container:5177" => [1, 3]}
        }
      }

      assert {:noreply, socket} =
               IntelligentDashboardTab.handle_dashboard_summary_recommendation_result(
                 socket,
                 1,
                 "container:5177",
                 {:ok, recommendation}
               )

      assert socket.assigns.dashboard.summary_recommendation == recommendation
      assert socket.assigns.dashboard.summary_status == "Showing fallback recommendation"
    end

    test "apply_pending_summary_recommendation_for_scope/2 merges a stashed result for the active scope" do
      recommendation = %{
        id: 42,
        state: :fallback,
        generation_mode: :explicit_regen,
        message: "Fallback after provider failure."
      }

      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          dashboard: %{
            summary_recommendation: %{state: :generating},
            summary_status: "Generating recommendation"
          },
          dashboard_request_token: 777,
          dashboard_scope: "course",
          dashboard_summary_recommendation_request: nil,
          dashboard_pending_summary_recommendations: %{"course" => {100, {:ok, recommendation}}}
        }
      }

      updated =
        IntelligentDashboardTab.apply_pending_summary_recommendation_for_scope(socket, "course")

      assert updated.assigns.dashboard.summary_recommendation == recommendation
      assert updated.assigns.dashboard.summary_status == "Showing fallback recommendation"
      assert updated.assigns.dashboard_pending_summary_recommendations == %{}
    end
  end

  describe "handle_summary_recommendation_task_down/3" do
    test "clears busy state and surfaces an error for the active request when a task crashes" do
      ref = make_ref()

      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          dashboard_request_token: 111,
          dashboard_scope: "course",
          dashboard: %{
            summary_recommendation: %{state: :generating},
            summary_status: "Regenerating recommendation"
          },
          dashboard_summary_recommendation_request: %{
            request_token: 111,
            scope_selector: "course",
            status: :started_explicit
          },
          dashboard_summary_recommendation_job_tokens: %{"course" => [111]},
          dashboard_summary_recommendation_task_refs: %{
            ref => %{
              request_token: 111,
              scope_selector: "course",
              action: :regenerate,
              recommendation_id: "rec-1"
            }
          }
        }
      }

      assert {:noreply, updated} =
               IntelligentDashboardTab.handle_summary_recommendation_task_down(
                 socket,
                 ref,
                 :boom
               )

      assert updated.assigns.dashboard.summary_status == "Recommendation unavailable"
      assert updated.assigns.dashboard_summary_recommendation_request == nil
      assert updated.assigns.dashboard_summary_recommendation_job_tokens == %{}
      assert updated.assigns.dashboard_summary_recommendation_task_refs == %{}
    end

    test "shows the recommendation as unavailable instead of thinking when the load task crashes" do
      ref = make_ref()

      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          dashboard_request_token: 111,
          dashboard_scope: "course",
          dashboard: %{
            summary_projection: %{
              recommendation: %{status: :thinking, recommendation_id: nil, body: nil}
            },
            summary_projection_status: %{status: :loading}
          },
          dashboard_summary_recommendation_request: %{
            request_token: 111,
            scope_selector: "course",
            status: :started
          },
          dashboard_summary_recommendation_task_refs: %{
            ref => %{
              request_token: 111,
              scope_selector: "course",
              action: :load,
              recommendation_id: nil
            }
          }
        }
      }

      assert {:noreply, updated} =
               IntelligentDashboardTab.handle_summary_recommendation_task_down(
                 socket,
                 ref,
                 :boom
               )

      assert updated.assigns.dashboard.summary_projection.recommendation.status == :unavailable
      assert updated.assigns.dashboard.summary_projection_status == %{status: :ready}
    end

    test "stops regenerating and keeps the displayed recommendation when the regenerate task crashes" do
      ref = make_ref()
      displayed = %{status: :ready, recommendation_id: "77", body: "Review Module 3."}

      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          dashboard_request_token: 111,
          dashboard_scope: "course",
          dashboard: %{summary_projection: %{recommendation: displayed}},
          summary_tile_state:
            summary_tile_state(%{scope_selector: "course", regenerate_in_flight?: true}),
          dashboard_summary_recommendation_request: %{
            request_token: 111,
            scope_selector: "course",
            status: :started_explicit
          },
          dashboard_summary_recommendation_task_refs: %{
            ref => %{
              request_token: 111,
              scope_selector: "course",
              action: :regenerate,
              recommendation_id: "77"
            }
          }
        }
      }

      assert {:noreply, updated} =
               IntelligentDashboardTab.handle_summary_recommendation_task_down(
                 socket,
                 ref,
                 :boom
               )

      refute updated.assigns.summary_tile_state.regenerate_in_flight?
      assert updated.assigns.dashboard.summary_projection.recommendation == displayed
    end

    test "clears stale sentiment state when a sentiment task crashes for the active recommendation" do
      ref = make_ref()

      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          flash: %{},
          dashboard_scope: "course",
          dashboard: %{
            summary_projection: %{
              recommendation: %{recommendation_id: "rec-1"}
            }
          },
          summary_tile_state:
            summary_tile_state(%{
              scope_selector: "course",
              regenerate_in_flight?: false,
              submitted_sentiment: :up,
              last_recommendation_id: "rec-1"
            }),
          dashboard_summary_recommendation_task_refs: %{
            ref => %{
              request_token: 111,
              scope_selector: "course",
              action: :sentiment,
              recommendation_id: "rec-1"
            }
          }
        }
      }

      assert {:noreply, updated} =
               IntelligentDashboardTab.handle_summary_recommendation_task_down(
                 socket,
                 ref,
                 :boom
               )

      assert updated.assigns.summary_tile_state == %{
               scope_selector: "course",
               regenerate_in_flight?: false,
               submitted_sentiment: nil,
               last_recommendation_id: "rec-1",
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }

      assert updated.assigns.flash["error"] == "Could not submit recommendation feedback."
    end

    test "ignores down messages for unknown task refs" do
      ref = make_ref()

      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          dashboard_request_token: 111,
          dashboard_scope: "course",
          dashboard: %{summary_status: "Showing latest recommendation"},
          dashboard_summary_recommendation_task_refs: %{}
        }
      }

      assert {:noreply, ^socket} =
               IntelligentDashboardTab.handle_summary_recommendation_task_down(
                 socket,
                 ref,
                 :boom
               )
    end
  end

  describe "handle_dashboard_summary_recommendation_trigger/5" do
    test "ignores a trigger when the active request has already changed" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          dashboard_request_token: 303,
          dashboard_scope: "container:22",
          dashboard_summary_recommendation_request: %{
            request_token: 303,
            scope_selector: "container:22",
            status: :scheduled
          },
          dashboard_summary_recommendation_timer_ref: make_ref(),
          dashboard_store: self(),
          dashboard_revisit_cache: Oli.Dashboard.RevisitCache
        }
      }

      oracle_context = %Oli.Dashboard.OracleContext{
        dashboard_context_type: :section,
        dashboard_context_id: 1,
        user_id: 1,
        scope: %Oli.Dashboard.Scope{container_type: :container, container_id: 22}
      }

      assert {:noreply, socket} =
               IntelligentDashboardTab.handle_dashboard_summary_recommendation_trigger(
                 socket,
                 302,
                 "course",
                 oracle_context,
                 %{oracles: %{}}
               )

      assert socket.assigns.dashboard_summary_recommendation_request.status == :scheduled
    end
  end

  describe "remote recommendation PubSub handlers" do
    test "handle_remote_recommendation_generating merges summary when scope and section match" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          section: %{id: 42},
          dashboard_scope: "course",
          active_tab: :dashboard,
          view: :insights,
          dashboard: %{summary_recommendation: nil, summary_status: "Loading recommendation"}
        }
      }

      recommendation = %{state: :generating, message: nil, id: 99}

      assert {:noreply, updated} =
               IntelligentDashboardTab.handle_remote_recommendation_generating(
                 socket,
                 42,
                 "course",
                 recommendation
               )

      assert updated.assigns.dashboard.summary_recommendation == recommendation
      assert updated.assigns.dashboard.summary_status == "Generating recommendation"

      assert updated.assigns.summary_tile_state == %{
               scope_selector: "course",
               regenerate_in_flight?: false,
               submitted_sentiment: nil,
               last_recommendation_id: "99",
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }
    end

    test "handle_remote_recommendation_generating marks explicit regenerations as in flight" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          section: %{id: 42},
          dashboard_scope: "course",
          active_tab: :dashboard,
          view: :insights,
          dashboard: %{summary_recommendation: nil, summary_status: "Loading recommendation"}
        }
      }

      recommendation = %{state: :generating, generation_mode: :explicit_regen, id: 100}

      assert {:noreply, updated} =
               IntelligentDashboardTab.handle_remote_recommendation_generating(
                 socket,
                 42,
                 "course",
                 recommendation
               )

      assert updated.assigns.dashboard.summary_status == "Regenerating recommendation"

      assert updated.assigns.summary_tile_state == %{
               scope_selector: "course",
               regenerate_in_flight?: true,
               submitted_sentiment: nil,
               last_recommendation_id: "100",
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }
    end

    test "handle_remote_recommendation_generating preserves previous recommendation body while explicit regenerate is in flight" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          section: %{id: 42},
          dashboard_scope: "course",
          active_tab: :dashboard,
          view: :insights,
          dashboard: %{
            summary_recommendation: %{
              recommendation_id: "rec-1",
              state: :ready,
              message: "There is no specific recommendation at this point in time."
            },
            summary_projection: %{
              recommendation: %{
                recommendation_id: "rec-1",
                status: :ready,
                body: "There is no specific recommendation at this point in time."
              }
            },
            summary_status: "Showing latest recommendation"
          }
        }
      }

      recommendation = %{state: :generating, generation_mode: :explicit_regen, id: 101}

      assert {:noreply, updated} =
               IntelligentDashboardTab.handle_remote_recommendation_generating(
                 socket,
                 42,
                 "course",
                 recommendation
               )

      assert updated.assigns.dashboard.summary_recommendation.message ==
               "There is no specific recommendation at this point in time."

      assert updated.assigns.dashboard.summary_projection.recommendation.body ==
               "There is no specific recommendation at this point in time."

      assert updated.assigns.dashboard.summary_status == "Regenerating recommendation"
    end

    test "handle_remote_recommendation_generating ignores when section differs" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          section: %{id: 1},
          dashboard_scope: "course",
          active_tab: :dashboard,
          view: :insights,
          dashboard: %{}
        }
      }

      assert {:noreply, ^socket} =
               IntelligentDashboardTab.handle_remote_recommendation_generating(
                 socket,
                 2,
                 "course",
                 %{state: :generating, id: 1}
               )
    end

    test "handle_remote_recommendation_updated merges payload without DB when id is absent" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          section: %{id: 7},
          dashboard_scope: "container:3",
          active_tab: :dashboard,
          view: :insights,
          current_user: %{id: 100},
          dashboard: %{summary_recommendation: nil}
        }
      }

      recommendation = %{
        recommendation_id: "99",
        state: :ready,
        message: "Scoped text",
        feedback_summary: %{sentiment_submitted?: false}
      }

      assert {:noreply, updated} =
               IntelligentDashboardTab.handle_remote_recommendation_updated(
                 socket,
                 7,
                 "container:3",
                 recommendation
               )

      assert updated.assigns.dashboard.summary_projection.recommendation.feedback_summary == %{
               sentiment_submitted?: false,
               additional_feedback_submitted?: false
             }

      assert updated.assigns.dashboard.summary_status == "Showing latest recommendation"
    end
  end

  describe "summary recommendation interactions" do
    test "pending regenerate results clear the in-flight state when reapplied on return" do
      socket =
        summary_socket(%{
          summary_tile_state:
            summary_tile_state(%{
              scope_selector: "course",
              regenerate_in_flight?: true,
              submitted_sentiment: nil,
              last_recommendation_id: "rec-1"
            }),
          dashboard_pending_summary_recommendations: %{
            "course" => {111, {:ok, replacement_recommendation()}}
          }
        })

      updated =
        IntelligentDashboardTab.apply_pending_summary_recommendation_for_scope(socket, "course")

      assert get_in(updated.assigns, [
               :dashboard,
               :summary_projection,
               :recommendation,
               :recommendation_id
             ]) ==
               "rec-2"

      assert updated.assigns.dashboard.summary_status == "Showing latest recommendation"

      assert updated.assigns.summary_tile_state == %{
               scope_selector: "course",
               regenerate_in_flight?: false,
               submitted_sentiment: nil,
               last_recommendation_id: "rec-2",
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }
    end

    test "regenerate immediately marks the tile in flight and disables the button state" do
      socket =
        summary_socket(%{
          dashboard_request_token: 111,
          dashboard_bundle_state: %{
            context: %Oli.Dashboard.OracleContext{
              dashboard_context_type: :section,
              dashboard_context_id: 123,
              user_id: 42,
              scope: %Oli.Dashboard.Scope{container_type: :course, container_id: nil}
            },
            snapshot: %{cards: []},
            scope: %{container_type: :course},
            projection_statuses: %{
              progress: %{status: :ready},
              student_support: %{status: :ready},
              assessments: %{status: :ready}
            }
          },
          dashboard_store: self(),
          dashboard_revisit_cache: Oli.Dashboard.RevisitCache
        })

      assert {:ok, updated_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_regenerate(socket)

      assert updated_socket.assigns.summary_tile_state == %{
               scope_selector: "course",
               regenerate_in_flight?: true,
               submitted_sentiment: nil,
               last_recommendation_id: "rec-1",
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }

      assert updated_socket.assigns.dashboard.summary_status == "Regenerating recommendation"

      assert updated_socket.assigns.dashboard_summary_recommendation_request == %{
               request_token: 111,
               scope_selector: "course",
               status: :started_explicit
             }

      [{task_ref, _metadata}] =
        Map.to_list(updated_socket.assigns.dashboard_summary_recommendation_task_refs)

      assert_receive {:DOWN, ^task_ref, :process, _pid, _reason}
    end

    test "regenerate marks the tile in flight and preserves the current recommendation on failure" do
      Application.put_env(:oli, :summary_recommendation_regenerate_result, {:error, :unavailable})

      socket = summary_socket()

      assert {:ok, requested_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_regenerate_requested(
                 socket,
                 "rec-1"
               )

      assert requested_socket.assigns.summary_tile_state == %{
               scope_selector: "course",
               regenerate_in_flight?: true,
               submitted_sentiment: nil,
               last_recommendation_id: "rec-1",
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }

      assert_receive {:regenerate_requested, context, "rec-1"}, 100
      assert context.scope_selector == "course"

      assert {:noreply, completed_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_regenerate_completed(
                 requested_socket,
                 "course",
                 "rec-1",
                 {:error, :unavailable}
               )

      assert get_in(completed_socket.assigns, [
               :dashboard,
               :summary_projection,
               :recommendation,
               :body
             ]) ==
               "Focus on Unit 2 before the next quiz."

      assert completed_socket.assigns.summary_tile_state == %{
               scope_selector: "course",
               regenerate_in_flight?: false,
               submitted_sentiment: nil,
               last_recommendation_id: "rec-1",
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }
    end

    test "regenerate requests are rejected while a previous regenerate is in flight" do
      socket =
        summary_socket(%{
          summary_tile_state:
            summary_tile_state(%{
              scope_selector: "course",
              regenerate_in_flight?: true,
              submitted_sentiment: nil,
              last_recommendation_id: "rec-1"
            })
        })

      assert {:error, :not_allowed, rejected_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_regenerate_requested(
                 socket,
                 "rec-1"
               )

      assert rejected_socket.assigns.summary_tile_state == %{
               scope_selector: "course",
               regenerate_in_flight?: true,
               submitted_sentiment: nil,
               last_recommendation_id: "rec-1",
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }

      refute_received {:regenerate_requested, _, _}
    end

    test "sentiment submission records the selected sentiment on success" do
      Application.put_env(:oli, :summary_recommendation_sentiment_result, :ok)

      socket = summary_socket()

      assert {:ok, submitted_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_sentiment_submitted(
                 socket,
                 "rec-1",
                 "up"
               )

      assert submitted_socket.assigns.summary_tile_state == %{
               scope_selector: "course",
               regenerate_in_flight?: false,
               submitted_sentiment: :up,
               last_recommendation_id: "rec-1",
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }

      assert_receive {:sentiment_submitted, context, "rec-1", :up}, 100
      assert context.section_slug == "elixir_30"

      assert {:noreply, completed_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_sentiment_completed(
                 submitted_socket,
                 "course",
                 "rec-1",
                 :up,
                 :ok
               )

      assert completed_socket.assigns.summary_tile_state == %{
               scope_selector: "course",
               regenerate_in_flight?: false,
               submitted_sentiment: :up,
               last_recommendation_id: "rec-1",
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }
    end

    test "sentiment submission is rejected while regenerate is in flight" do
      socket =
        summary_socket(%{
          summary_tile_state:
            summary_tile_state(%{
              scope_selector: "course",
              regenerate_in_flight?: true,
              submitted_sentiment: nil,
              last_recommendation_id: "rec-1"
            })
        })

      assert {:error, :not_allowed, rejected_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_sentiment_submitted(
                 socket,
                 "rec-1",
                 "up"
               )

      assert rejected_socket.assigns.summary_tile_state == %{
               scope_selector: "course",
               regenerate_in_flight?: true,
               submitted_sentiment: nil,
               last_recommendation_id: "rec-1",
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }

      refute_received {:sentiment_submitted, _, _, _}
    end

    test "additional feedback opens, submits, and transitions to confirmation" do
      Application.put_env(
        :oli,
        :summary_recommendation_additional_feedback_result,
        {:ok, %{id: 7, feedback_text: "Needs more detail."}}
      )

      socket =
        summary_socket(%{
          summary_tile_state:
            summary_tile_state(%{
              scope_selector: "course",
              regenerate_in_flight?: false,
              submitted_sentiment: :up,
              last_recommendation_id: "rec-1",
              show_additional_feedback_modal?: false,
              additional_feedback_text: "",
              additional_feedback_submitting?: false,
              additional_feedback_submitted?: false
            })
        })

      assert {:ok, opened_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_additional_feedback_opened(
                 socket,
                 "rec-1"
               )

      assert opened_socket.assigns.summary_tile_state.show_additional_feedback_modal?

      assert {:ok, changed_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_additional_feedback_changed(
                 opened_socket,
                 %{"feedback_text" => "Needs more detail."}
               )

      assert changed_socket.assigns.summary_tile_state.additional_feedback_text ==
               "Needs more detail."

      assert {:ok, submitted_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_additional_feedback_submitted(
                 changed_socket,
                 "rec-1"
               )

      assert submitted_socket.assigns.summary_tile_state.additional_feedback_submitting?
      assert_receive {:additional_feedback_submitted, context, "rec-1", "Needs more detail."}, 100
      assert context.section_slug == "elixir_30"

      assert {:noreply, completed_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_additional_feedback_completed(
                 submitted_socket,
                 "course",
                 "rec-1",
                 {:ok, %{id: 7, feedback_text: "Needs more detail."}}
               )

      assert completed_socket.assigns.summary_tile_state.show_additional_feedback_modal?
      assert completed_socket.assigns.summary_tile_state.additional_feedback_submitted?
      assert completed_socket.assigns.summary_tile_state.additional_feedback_text == ""
      refute completed_socket.assigns.summary_tile_state.additional_feedback_submitting?

      assert get_in(completed_socket.assigns, [
               :dashboard,
               :summary_projection,
               :recommendation,
               :feedback_summary,
               :additional_feedback_submitted?
             ]) == true
    end

    test "additional feedback can be opened from persisted sentiment after navigation" do
      socket =
        summary_socket(%{
          dashboard: %{
            summary_projection: %{
              recommendation:
                Map.merge(current_recommendation(), %{
                  feedback_summary: %{
                    sentiment_submitted?: true,
                    additional_feedback_submitted?: false
                  }
                })
            },
            summary_projection_status: %{status: :ready}
          },
          summary_tile_state:
            summary_tile_state(%{
              scope_selector: "course",
              regenerate_in_flight?: false,
              submitted_sentiment: nil,
              last_recommendation_id: nil
            })
        })

      assert {:ok, opened_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_additional_feedback_opened(
                 socket,
                 "rec-1"
               )

      assert opened_socket.assigns.summary_tile_state.show_additional_feedback_modal?
      assert opened_socket.assigns.summary_tile_state.last_recommendation_id == "rec-1"
    end

    test "additional feedback completion does not reopen modal if user dismissed it while submitting" do
      socket =
        summary_socket(%{
          summary_tile_state:
            summary_tile_state(%{
              scope_selector: "course",
              regenerate_in_flight?: false,
              submitted_sentiment: :up,
              last_recommendation_id: "rec-1",
              show_additional_feedback_modal?: false,
              additional_feedback_text: "Needs more detail.",
              additional_feedback_submitting?: true,
              additional_feedback_submitted?: false
            })
        })

      assert {:noreply, completed_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_additional_feedback_completed(
                 socket,
                 "course",
                 "rec-1",
                 {:ok, %{id: 7, feedback_text: "Needs more detail."}}
               )

      refute completed_socket.assigns.summary_tile_state.show_additional_feedback_modal?
      assert completed_socket.assigns.summary_tile_state.additional_feedback_submitted?
      assert completed_socket.assigns.summary_tile_state.additional_feedback_text == ""
      refute completed_socket.assigns.summary_tile_state.additional_feedback_submitting?
    end

    test "additional feedback rejects blank submissions and can be cancelled" do
      socket =
        summary_socket(%{
          summary_tile_state:
            summary_tile_state(%{
              scope_selector: "course",
              regenerate_in_flight?: false,
              submitted_sentiment: :down,
              last_recommendation_id: "rec-1",
              show_additional_feedback_modal?: true,
              additional_feedback_text: "   ",
              additional_feedback_submitting?: false,
              additional_feedback_submitted?: false
            })
        })

      assert {:error, :not_allowed, rejected_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_additional_feedback_submitted(
                 socket,
                 "rec-1"
               )

      assert rejected_socket.assigns.summary_tile_state.show_additional_feedback_modal?

      assert {:ok, cancelled_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_additional_feedback_cancelled(
                 rejected_socket
               )

      refute cancelled_socket.assigns.summary_tile_state.show_additional_feedback_modal?
      assert cancelled_socket.assigns.summary_tile_state.additional_feedback_text == ""
      refute cancelled_socket.assigns.summary_tile_state.additional_feedback_submitted?
    end

    test "a new recommendation replaces the current one and resets tile state" do
      Application.put_env(
        :oli,
        :summary_recommendation_regenerate_result,
        {:ok, replacement_recommendation()}
      )

      socket =
        summary_socket(%{
          summary_tile_state:
            summary_tile_state(%{
              scope_selector: "course",
              regenerate_in_flight?: true,
              submitted_sentiment: :down,
              last_recommendation_id: "rec-1"
            })
        })

      assert {:noreply, completed_socket} =
               IntelligentDashboardTab.handle_summary_recommendation_regenerate_completed(
                 socket,
                 "course",
                 "rec-1",
                 {:ok, %{recommendation: replacement_recommendation()}}
               )

      assert get_in(completed_socket.assigns, [
               :dashboard,
               :summary_projection,
               :recommendation,
               :recommendation_id
             ]) ==
               "rec-2"

      assert get_in(completed_socket.assigns, [
               :dashboard,
               :summary_projection,
               :recommendation,
               :body
             ]) ==
               "Shift attention to Module 3."

      assert completed_socket.assigns.summary_tile_state == %{
               scope_selector: "course",
               regenerate_in_flight?: false,
               submitted_sentiment: nil,
               last_recommendation_id: "rec-2",
               show_additional_feedback_modal?: false,
               additional_feedback_text: "",
               additional_feedback_submitting?: false,
               additional_feedback_submitted?: false
             }
    end

    test "regenerate completion emits telemetry for success and failure outcomes" do
      socket = summary_socket()
      handler_id = "summary-recommendation-regenerate-telemetry"
      test_pid = self()

      :telemetry.attach_many(
        handler_id,
        [[:oli, :instructor_dashboard, :summary_recommendation, :interaction]],
        fn event, measurements, metadata, _config ->
          send(test_pid, {:telemetry_event, event, measurements, metadata})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      assert {:noreply, _socket} =
               IntelligentDashboardTab.handle_summary_recommendation_regenerate_completed(
                 socket,
                 "course",
                 "rec-1",
                 {:ok, %{recommendation: replacement_recommendation()}}
               )

      assert_receive {:telemetry_event,
                      [:oli, :instructor_dashboard, :summary_recommendation, :interaction],
                      %{count: 1},
                      %{
                        action: :regenerate,
                        outcome: :succeeded,
                        recommendation_id: "rec-1",
                        section_id: 123,
                        user_id: 42,
                        scope_selector: "course",
                        new_recommendation_id: "rec-2"
                      }}

      assert {:noreply, _socket} =
               IntelligentDashboardTab.handle_summary_recommendation_regenerate_completed(
                 socket,
                 "course",
                 "rec-1",
                 {:error, :unavailable}
               )

      assert_receive {:telemetry_event,
                      [:oli, :instructor_dashboard, :summary_recommendation, :interaction],
                      %{count: 1},
                      %{
                        action: :regenerate,
                        outcome: :failed,
                        recommendation_id: "rec-1",
                        section_id: 123,
                        user_id: 42,
                        scope_selector: "course",
                        reason: ":unavailable"
                      }}
    end

    test "sentiment failure logs a bounded warning and emits telemetry" do
      socket = summary_socket()
      handler_id = "summary-recommendation-sentiment-telemetry"
      test_pid = self()

      :telemetry.attach_many(
        handler_id,
        [[:oli, :instructor_dashboard, :summary_recommendation, :interaction]],
        fn event, measurements, metadata, _config ->
          send(test_pid, {:telemetry_event, event, measurements, metadata})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      log =
        capture_log(fn ->
          assert {:noreply, _socket} =
                   IntelligentDashboardTab.handle_summary_recommendation_sentiment_completed(
                     socket,
                     "course",
                     "rec-1",
                     :down,
                     {:error, :boom}
                   )
        end)

      assert log =~ "summary_recommendation.sentiment.failed"
      assert log =~ "recommendation_id=\"rec-1\""
      assert log =~ "reason=:boom"

      assert_receive {:telemetry_event,
                      [:oli, :instructor_dashboard, :summary_recommendation, :interaction],
                      %{count: 1},
                      %{
                        action: :sentiment,
                        outcome: :failed,
                        recommendation_id: "rec-1",
                        section_id: 123,
                        user_id: 42,
                        scope_selector: "course",
                        sentiment: :down,
                        reason: ":boom"
                      }}
    end
  end

  defp summary_socket(overrides \\ %{}) do
    base_assigns = %{
      __changed__: %{},
      current_user: %{id: 42},
      flash: %{},
      section: %{id: 123, slug: "elixir_30"},
      dashboard_scope: "course",
      dashboard: %{
        summary_projection: %{
          recommendation: current_recommendation()
        },
        summary_projection_status: %{status: :ready}
      },
      summary_tile_state: IntelligentDashboardTab.default_summary_tile_state()
    }

    %Phoenix.LiveView.Socket{assigns: Map.merge(base_assigns, overrides)}
  end

  defp current_recommendation do
    %{
      recommendation_id: "rec-1",
      label: "AI Recommendation",
      state: :ready,
      status: :ready,
      body: "Focus on Unit 2 before the next quiz.",
      feedback_summary: %{sentiment_submitted?: false, additional_feedback_submitted?: false},
      aria_label: "AI Recommendation",
      can_regenerate?: true,
      can_submit_sentiment?: true
    }
  end

  defp replacement_recommendation do
    %{
      recommendation_id: "rec-2",
      label: "AI Recommendation",
      state: :ready,
      status: :ready,
      body: "Shift attention to Module 3.",
      feedback_summary: %{sentiment_submitted?: false, additional_feedback_submitted?: false},
      aria_label: "AI Recommendation",
      can_regenerate?: true,
      can_submit_sentiment?: true
    }
  end

  defp summary_tile_state(overrides) do
    Map.merge(IntelligentDashboardTab.default_summary_tile_state(), overrides)
  end

  defp recommendation_result_socket(recommendation) do
    %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        dashboard: %{
          summary_recommendation: nil,
          summary_status: "Loading recommendation",
          summary_projection: %{recommendation: recommendation},
          summary_projection_status: %{status: :loading}
        },
        dashboard_request_token: 101,
        dashboard_scope: "course",
        dashboard_summary_recommendation_request: %{
          request_token: 101,
          scope_selector: "course",
          status: :started
        }
      }
    }
  end

  defp restore_env(key, nil), do: Application.delete_env(:oli, key)
  defp restore_env(key, value), do: Application.put_env(:oli, key, value)
end
