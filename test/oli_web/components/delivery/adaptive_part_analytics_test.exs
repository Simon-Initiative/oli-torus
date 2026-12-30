defmodule OliWeb.Delivery.AdaptivePartAnalyticsTest do
  use Oli.DataCase

  import Oli.Factory

  alias Oli.Activities
  alias Oli.Analytics.Summary
  alias OliWeb.Delivery.ActivityHelpers

  test "adaptive part analytics leave out the attempts of hidden and preview users" do
    adaptive = Activities.get_registration_by_slug("oli_adaptive")

    map =
      Seeder.base_project_with_resource2()
      |> Seeder.create_section()
      |> Seeder.add_user(%{}, :learner)
      |> Seeder.add_activity(
        %{
          title: "Adaptive",
          activity_type_id: adaptive.id,
          content: %{
            "partsLayout" => [
              %{
                "id" => "input",
                "type" => "janus-mcq",
                "custom" => %{
                  "mcqItems" => [
                    %{"nodes" => [%{"text" => "Option 1"}]},
                    %{"nodes" => [%{"text" => "Option 2"}]}
                  ]
                }
              }
            ]
          }
        },
        :activity
      )

    Seeder.ensure_published(map.publication.id)
    map = Seeder.create_section_resources(map)

    hidden = insert(:user, hidden: true)
    preview = insert(:user, is_preview: true, author: nil)

    for user <- [map.learner, hidden, preview], do: insert_attempt(map, user)

    # A different total shows that the analytics come from the attempts.
    summary_attrs = %{
      project_id: -1,
      section_id: map.section.id,
      user_id: -1,
      resource_id: map.activity.resource.id,
      part_id: "input",
      resource_type_id: Oli.Resources.ResourceType.id_for_activity(),
      num_correct: 1,
      num_attempts: 5,
      num_hints: 0,
      num_first_attempts: 1,
      num_first_attempts_correct: 1
    }

    {:ok, _} = Summary.create_resource_summary(summary_attrs)

    # Rebuilds the response summaries from the attempts above.
    {:ok, _} = Summary.rebuild_adaptive_response_summaries_for_activity(map.activity.resource.id)

    [activity] =
      ActivityHelpers.summarize_activity_performance(
        map.section,
        map.revision1,
        %{adaptive.id => adaptive},
        [map.learner],
        [map.activity.resource.id]
      )

    assert [%{attempt_count: 1}] = activity.adaptive_input_summaries
  end

  defp insert_attempt(map, user) do
    access =
      insert(:resource_access, section: map.section, user: user, resource: map.page1)

    resource_attempt =
      insert(:resource_attempt, resource_access: access, revision: map.revision1)

    activity_attempt =
      insert(:activity_attempt,
        resource_attempt: resource_attempt,
        resource: map.activity.resource,
        revision: map.activity.revision,
        lifecycle_state: :evaluated
      )

    insert(:part_attempt,
      activity_attempt: activity_attempt,
      part_id: "input",
      lifecycle_state: :evaluated,
      score: 1.0,
      out_of: 1.0,
      response: %{
        "selectedChoice" => %{"path" => "a|stage.input.selectedChoice", "value" => 1},
        "selectedChoiceText" => %{
          "path" => "a|stage.input.selectedChoiceText",
          "value" => "Option 1"
        }
      }
    )
  end
end
