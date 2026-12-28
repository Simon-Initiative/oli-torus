defmodule OliWeb.AttemptControllerTest do
  use OliWeb.ConnCase

  alias Oli.Seeder
  alias Oli.Activities.Model.Part
  alias Oli.Delivery.Attempts.Core
  alias Oli.Resources

  describe "bulk activity attempt request" do
    setup [:setup_session]

    test "can fetch many activity attempts", %{
      conn: conn,
      map: map
    } do
      activity_attempt_guids = [
        map.activity_attempt1.attempt_guid,
        map.activity_attempt2.attempt_guid
      ]

      conn =
        post(
          conn,
          Routes.attempt_path(conn, :bulk_retrieve, map.section.slug),
          %{"attemptGuids" => activity_attempt_guids}
        )

      assert %{"result" => "success", "activityAttempts" => attempts} = json_response(conn, 200)

      first_activity_attempt =
        Enum.find(attempts, fn a -> a["attemptGuid"] == map.activity_attempt1.attempt_guid end)

      assert length(first_activity_attempt["partAttempts"]) == 1
      refute first_activity_attempt["hasPotentialLLMFeedback"]

      second_activity_attempt =
        Enum.find(attempts, fn a -> a["attemptGuid"] == map.activity_attempt2.attempt_guid end)

      part_attempts = second_activity_attempt["partAttempts"]
      assert length(part_attempts) == 3

      # Verify that the parts that had multiple attempts that the endpoint correctly
      # returns only the latest part attempt for those parts
      part1_attempt = Enum.find(part_attempts, fn p -> p["partId"] == "1" end)
      assert part1_attempt["attemptNumber"] == 3

      part3_attempt = Enum.find(part_attempts, fn p -> p["partId"] == "3" end)
      assert part3_attempt["attemptNumber"] == 2
    end

    test "includes a safe LLM feedback availability flag without exposing authoring rules", %{
      conn: conn,
      map: map
    } do
      rules = [
        %{
          "id" => "rule-llm-feedback",
          "event" => %{
            "params" => %{
              "actions" => [
                %{
                  "type" => "activationPoint",
                  "params" => %{
                    "kind" => "feedback",
                    "prompt" => "Guide the student without revealing the answer."
                  }
                }
              ]
            }
          }
        }
      ]

      content =
        (map.adaptive_activity.revision.content || %{})
        |> Map.put("authoring", %{"rules" => rules})

      {:ok, _revision} =
        Resources.update_revision(map.adaptive_activity.revision, %{content: content})

      conn =
        post(
          conn,
          Routes.attempt_path(conn, :bulk_retrieve, map.section.slug),
          %{"attemptGuids" => [map.adaptive_activity_attempt1.attempt_guid]}
        )

      assert %{"result" => "success", "activityAttempts" => [attempt]} = json_response(conn, 200)
      assert attempt["hasPotentialLLMFeedback"]
      refute Map.has_key?(attempt["model"], "authoring")
    end
  end

  describe "reset activity attempt" do
    setup [:setup_session]

    test "use reset button sets survey_id field correctly", %{
      conn: conn,
      map: map
    } do
      # Simulate the user clicking the reset button
      conn =
        post(
          conn,
          Routes.attempt_path(
            conn,
            :new_activity,
            map.section.slug,
            map.activity_attempt1.attempt_guid
          ),
          %{survey_id: "1010"}
        )

      # Verify that the response is successful
      assert %{"type" => "success", "attemptState" => attempt_state, "model" => _model} =
               json_response(conn, 200)

      # Verify that the survey_id was set correctly
      assert Core.get_activity_attempt_by(attempt_guid: attempt_state["attemptGuid"]).survey_id ==
               "1010"
    end
  end

  describe "activity and attempt already submitted" do
    setup [:setup_session]

    test "can change an active input in a basic graded page", %{
      conn: conn,
      map: map
    } do
      part_attempt =
        Core.get_latest_part_attempts(map.activity_attempt1.attempt_guid)
        |> hd

      # Save active activity attempt endpoint
      conn =
        patch(
          conn,
          ~p"/api/v1/state/course/#{map.section.slug}/activity_attempt/#{map.activity_attempt1.attempt_guid}/active",
          %{
            "activity_attempt_guid" => map.activity_attempt1.attempt_guid,
            "partInputs" => [
              %{
                "attemptGuid" => part_attempt.attempt_guid,
                "response" => %{"input" => "Hello World"}
              }
            ]
          }
        )

      assert %{"type" => "success"} = json_response(conn, 200)
    end

    test "cannot change an already input submitted in a graded page", %{
      conn: conn,
      map: map
    } do
      # Mark part attempt as submitted
      {:ok, part_attempt} =
        Core.get_latest_part_attempts(map.activity_attempt1.attempt_guid)
        |> hd
        |> Core.update_part_attempt(%{
          lifecycle_state: "submitted",
          date_submitted: DateTime.utc_now()
        })

      # Save active activity attempt endpoint
      conn =
        patch(
          conn,
          ~p"/api/v1/state/course/#{map.section.slug}/activity_attempt/#{map.activity_attempt1.attempt_guid}/active",
          %{
            "activity_attempt_guid" => map.activity_attempt1.attempt_guid,
            "partInputs" => [
              %{
                "attemptGuid" => part_attempt.attempt_guid,
                "response" => %{"input" => "Hello World"}
              }
            ]
          }
        )

      assert %{
               "message" =>
                 "These changes could not be saved as this attempt may have already been submitted",
               "error" => true
             } =
               json_response(conn, 403)
    end

    test "can save an active part attempt in a graded page", %{
      conn: conn,
      map: map
    } do
      part_attempt =
        Core.get_latest_part_attempts(map.activity_attempt1.attempt_guid)
        |> hd

      # Save active part attempt endpoint
      conn =
        patch(
          conn,
          ~p"/api/v1/state/course/#{map.section.slug}/activity_attempt/#{map.activity_attempt1.attempt_guid}/part_attempt/#{part_attempt.attempt_guid}/active",
          %{
            "activity_attempt_guid" => map.activity_attempt1.attempt_guid,
            "part_attempt_guid" => part_attempt.attempt_guid,
            "response" => "Hello World"
          }
        )

      assert %{"type" => "success"} = json_response(conn, 200)
    end

    test "cannot save an already part attempt submitted in a graded page", %{
      conn: conn,
      map: map
    } do
      # Mark part attempt as submitted
      {:ok, part_attempt} =
        Core.get_latest_part_attempts(map.activity_attempt1.attempt_guid)
        |> hd
        |> Core.update_part_attempt(%{
          lifecycle_state: "submitted",
          date_submitted: DateTime.utc_now()
        })

      # Save active part attempt endpoint
      conn =
        patch(
          conn,
          ~p"/api/v1/state/course/#{map.section.slug}/activity_attempt/#{map.activity_attempt1.attempt_guid}/part_attempt/#{part_attempt.attempt_guid}/active",
          %{
            "activity_attempt_guid" => map.activity_attempt1.attempt_guid,
            "part_attempt_guid" => part_attempt.attempt_guid,
            "response" => "Hello World"
          }
        )

      assert %{
               "message" =>
                 "These changes could not be saved as this attempt may have already been submitted",
               "error" => true
             } =
               json_response(conn, 403)
    end
  end

  describe "part attempt guid scoped to the activity attempt in the request" do
    setup [:setup_session, :setup_part_attempts]

    test "save_part only writes part attempts of the activity attempt", %{
      conn: conn,
      map: map,
      own_part: own_part,
      other_part: other_part
    } do
      activity_attempt_guid = map.activity_attempt1.attempt_guid

      for part <- [own_part, other_part] do
        conn
        |> patch(
          ~p"/api/v1/state/course/#{map.section.slug}/activity_attempt/#{activity_attempt_guid}/part_attempt/#{part.attempt_guid}",
          %{"response" => %{"input" => "Hello World"}}
        )
        |> json_response(200)
      end

      assert response_of(own_part) == %{"input" => "Hello World"}
      assert response_of(other_part) == other_part.response
    end

    test "save_active_part only writes part attempts of the activity attempt", %{
      conn: conn,
      map: map,
      own_part: own_part,
      other_part: other_part
    } do
      path =
        &~p"/api/v1/state/course/#{map.section.slug}/activity_attempt/#{map.activity_attempt1.attempt_guid}/part_attempt/#{&1.attempt_guid}/active"

      body = %{"response" => %{"input" => "Hello World"}}

      assert %{"type" => "success"} = conn |> patch(path.(own_part), body) |> json_response(200)
      assert %{"error" => true} = conn |> patch(path.(other_part), body) |> json_response(403)

      assert response_of(own_part) == %{"input" => "Hello World"}
      assert response_of(other_part) == other_part.response
    end

    test "save_activity only writes part attempts of the activity attempt", %{
      conn: conn,
      map: map,
      own_part: own_part,
      other_part: other_part
    } do
      conn
      |> patch(
        ~p"/api/v1/state/course/#{map.section.slug}/activity_attempt/#{map.activity_attempt1.attempt_guid}",
        %{
          "partInputs" => [
            %{"attemptGuid" => own_part.attempt_guid, "response" => %{"input" => "Hello World"}},
            %{"attemptGuid" => other_part.attempt_guid, "response" => %{"input" => "Hello World"}}
          ]
        }
      )
      |> json_response(200)

      assert response_of(own_part) == %{"input" => "Hello World"}
      assert response_of(other_part) == other_part.response
    end

    test "save_active_activity only writes part attempts of the activity attempt", %{
      conn: conn,
      map: map,
      own_part: own_part,
      other_part: other_part
    } do
      path =
        ~p"/api/v1/state/course/#{map.section.slug}/activity_attempt/#{map.activity_attempt1.attempt_guid}/active"

      body = fn part ->
        %{
          "partInputs" => [
            %{"attemptGuid" => part.attempt_guid, "response" => %{"input" => "Hello World"}}
          ]
        }
      end

      assert %{"type" => "success"} = conn |> patch(path, body.(own_part)) |> json_response(200)
      assert %{"error" => true} = conn |> patch(path, body.(other_part)) |> json_response(403)

      assert response_of(own_part) == %{"input" => "Hello World"}
      assert response_of(other_part) == other_part.response
    end

    test "get_hint only returns hints for part attempts of the activity attempt", %{
      conn: conn,
      map: map,
      own_part: own_part,
      other_part: other_part
    } do
      {:ok, _} =
        Core.update_activity_attempt(map.activity_attempt1, %{
          transformed_model: %{
            "authoring" => %{
              "parts" => [
                %{
                  "id" => "1",
                  "responses" => [],
                  "hints" => [
                    %{
                      "id" => "h1",
                      "content" => [%{"type" => "p", "children" => [%{"text" => "hint one"}]}]
                    }
                  ],
                  "scoringStrategy" => "best",
                  "evaluationStrategy" => "regex"
                }
              ]
            }
          }
        })

      path =
        &~p"/api/v1/state/course/#{map.section.slug}/activity_attempt/#{map.activity_attempt1.attempt_guid}/part_attempt/#{&1.attempt_guid}/hint"

      assert %{"type" => "success", "hint" => %{"id" => "h1"}} =
               conn |> get(path.(own_part)) |> json_response(200)

      assert conn |> get(path.(other_part)) |> response(404)

      assert Core.get_part_attempt_by(attempt_guid: own_part.attempt_guid).hints == ["h1"]
      assert Core.get_part_attempt_by(attempt_guid: other_part.attempt_guid).hints == []
    end
  end

  defp setup_part_attempts(%{map: map}) do
    [own_part] = Core.get_latest_part_attempts(map.activity_attempt1.attempt_guid)

    other_part =
      map.activity_attempt2.attempt_guid
      |> Core.get_latest_part_attempts()
      |> Enum.find(&(&1.part_id == own_part.part_id))

    {:ok, own_part: own_part, other_part: other_part}
  end

  defp response_of(part_attempt),
    do: Core.get_part_attempt_by(attempt_guid: part_attempt.attempt_guid).response

  defp setup_session(%{conn: conn}) do
    map =
      Seeder.base_project_with_resource2()
      |> Seeder.create_section()
      |> Seeder.add_user(%{}, :user1)
      |> Seeder.add_activity(%{}, :publication, :project, :author, :activity_a)
      |> Seeder.add_activity(%{}, :publication, :project, :author, :adaptive_activity)
      |> Seeder.add_page(%{graded: true}, :graded_page)
      |> Seeder.add_adaptive_page(:adaptive_page)
      |> Seeder.create_section_resources()
      |> Seeder.create_resource_attempt(
        %{attempt_number: 1},
        :user1,
        :page1,
        :revision1,
        :attempt1
      )
      |> Seeder.create_activity_attempt(
        %{attempt_number: 1, transformed_model: nil},
        :activity_a,
        :attempt1,
        :activity_attempt1
      )
      |> Seeder.create_part_attempt(
        %{attempt_number: 1},
        %Part{id: "1", responses: [], hints: []},
        :activity_attempt1,
        :part1_attempt1
      )
      |> Seeder.create_resource_attempt(
        %{attempt_number: 2},
        :user1,
        :page1,
        :revision1,
        :attempt2
      )
      |> Seeder.create_activity_attempt(
        %{attempt_number: 1, transformed_model: nil},
        :activity_a,
        :attempt2,
        :activity_attempt2
      )
      |> Seeder.create_part_attempt(
        %{attempt_number: 1},
        %Part{id: "1", responses: [], hints: []},
        :activity_attempt2,
        :part1_attempt1
      )
      |> Seeder.create_part_attempt(
        %{attempt_number: 2},
        %Part{id: "1", responses: [], hints: []},
        :activity_attempt2,
        :part1_attempt2
      )
      |> Seeder.create_part_attempt(
        %{attempt_number: 3},
        %Part{id: "1", responses: [], hints: []},
        :activity_attempt2,
        :part1_attempt3
      )
      |> Seeder.create_part_attempt(
        %{attempt_number: 1},
        %Part{id: "2", responses: [], hints: []},
        :activity_attempt2,
        :part2_attempt1
      )
      |> Seeder.create_part_attempt(
        %{attempt_number: 1},
        %Part{id: "3", responses: [], hints: []},
        :activity_attempt2,
        :part3_attempt1
      )
      |> Seeder.create_part_attempt(
        %{attempt_number: 2},
        %Part{id: "3", responses: [], hints: []},
        :activity_attempt2,
        :part3_attempt2
      )
      |> Seeder.create_resource_attempt(
        %{attempt_number: 1},
        :user1,
        :adaptive_page,
        :adaptive_page_revision,
        :adaptive_attempt1
      )
      |> Seeder.create_activity_attempt(
        %{attempt_number: 1, transformed_model: nil},
        :adaptive_activity,
        :adaptive_attempt1,
        :adaptive_activity_attempt1
      )
      |> Seeder.create_part_attempt(
        %{attempt_number: 1},
        %Part{id: "1", responses: [], hints: []},
        :adaptive_activity_attempt1,
        :adaptive_part1_attempt1
      )

    user = map.user1

    Oli.Lti.TestHelpers.all_default_claims()
    |> put_in(["https://purl.imsglobal.org/spec/lti/claim/context", "id"], map.section.slug)
    |> cache_lti_params(user.id)

    conn =
      Plug.Test.init_test_session(conn, lti_session: nil)
      |> log_in_author(map.author)
      |> log_in_user(user)

    {:ok, conn: conn, map: map}
  end
end
