defmodule Oli.Delivery.RosterSync.ReconcilerTest do
  use ExUnit.Case, async: true

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.RosterSync.Reconciler
  @learner ContextRoles.get_role(:context_learner)
  @instructor ContextRoles.get_role(:context_instructor)
  @section %{uses_facilitator: true}

  defp row(owner, status, override, membership) do
    %{
      enrollment_id: 21,
      user_id: 31,
      subject: "subject",
      member: membership,
      before: %{
        "owner" => owner,
        "status" => status,
        "observation" => "active",
        "roles" => [@instructor.id],
        "override" => override
      }
    }
  end

  test "local authority, historical statuses and overrides survive all roster observations" do
    for owner <- ~w(lms torus unclassified),
        status <- ~w(enrolled unenrolled suspended rejected pending_confirmation),
        override <- [true, false],
        observation <- ["active", "inactive", nil] do
      member = if observation, do: %{status: observation, roles: [@learner.uri]}
      input = row(owner, status, override, member)
      result = Reconciler.plan([input], @section, %{"user" => 31})

      desired =
        case result.changes do
          [] -> input.before
          [change] -> change.after
        end

      assert desired["owner"] == owner
      assert desired["observation"] == if(observation == "active", do: "active", else: "inactive")

      expected_status =
        cond do
          owner != "lms" or status in ~w(suspended rejected pending_confirmation) -> status
          observation == "active" -> "enrolled"
          true -> "unenrolled"
        end

      assert desired["status"] == expected_status

      if override or owner != "lms" or status in ~w(suspended pending_confirmation rejected) or
           observation != "active" do
        assert desired["roles"] == [@instructor.id]
      else
        assert desired["roles"] == [@learner.id]
      end

      assert Reconciler.plan([%{input | before: desired}], @section, %{"user" => 31}).changes ==
               []
    end
  end

  test "last manager, self-demotion and an empty external roster receive distinct decisions" do
    self = row("lms", "enrolled", false, nil)
    other = %{row("torus", "enrolled", false, nil) | user_id: 9}
    assert Reconciler.plan([self], @section, %{"user" => 31}).reason == "last_manager"
    assert Reconciler.plan([self, other], @section, %{"user" => 31}).reason == "self_demotion"
    assert Reconciler.plan([self, other], @section, %{"author" => 1}).reason == "empty_roster"
  end

  test "an active member with unknown roles gets no additional privilege" do
    entry =
      row("lms", "enrolled", false, %{
        status: "active",
        roles: [
          "unknown",
          "Administrator",
          "http://purl.imsglobal.org/vocab/lis/v2/person#Administrator",
          "https://example.org/role#Instructor"
        ]
      })

    plan = Reconciler.plan([entry], @section, %{})
    assert [%{after: %{"roles" => []}}] = plan.changes
    assert plan.reason == "last_manager"
    overridden = put_in(entry, [:before, "override"], true)
    assert Reconciler.plan([overridden], @section, %{}).changes == []
    assert plan.counts["unmapped"] == 1

    assert [%{after: %{"roles" => []}}] =
             Reconciler.plan([%{entry | before: nil}], @section, %{}).changes
  end
end
