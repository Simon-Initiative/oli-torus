defmodule OliWeb.Admin.AuditLog.EventTextTest do
  use ExUnit.Case, async: true

  alias Oli.Auditing.LogEvent
  alias OliWeb.Admin.AuditLog.{EventText, TableModel}

  @empty %{users: %{}, authors: %{}, projects: %{}, sections: %{}, resource_titles: %{}}

  describe "actor/2" do
    test "names a live account from the event's snapshot, with a link and a filter" do
      event = %LogEvent{
        user_id: 7,
        actor_snapshot: %{"name" => "Jane Then", "email" => "j@x.edu"}
      }

      display = %{@empty | users: %{7 => %{name: "Jane Now", email: "j@x.edu"}}}

      assert %{
               kind: :user,
               name: "Jane Then",
               email: "j@x.edu",
               link: "/admin/users/7",
               deleted?: false,
               filter: "user:7"
             } = EventText.actor(event, display)
    end

    test "marks a deleted account and keeps its filter, without a link" do
      event = %LogEvent{author_id: 3, actor_snapshot: %{}}

      assert %{name: "Author #3", link: nil, deleted?: true, filter: "author:3"} =
               EventText.actor(event, @empty)
    end

    test "names system actors by their catalog label and migrated rows without one as Unknown" do
      system = %LogEvent{actor_type: :system, actor_key: "dev_seeds", actor_snapshot: %{}}

      assert %{kind: :system, name: "Development seeds", filter: nil} =
               EventText.actor(system, @empty)

      other = %LogEvent{actor_type: :system, actor_key: "new_job", actor_snapshot: %{}}
      assert EventText.actor(other, @empty).name == "New job"

      assert %{kind: :unknown, name: "Unknown"} =
               EventText.actor(%LogEvent{actor_type: :unknown}, @empty)
    end

    test "uses the acting admin a migrated role change keeps in its details" do
      event = %LogEvent{
        author_id: 4,
        actor_snapshot: %{},
        details: %{"actor_name" => "Old Admin"}
      }

      assert EventText.actor(event, @empty).name == "Old Admin"
    end
  end

  describe "affected/2" do
    test "names the account an account event is about from its entity snapshot" do
      event = %LogEvent{
        affected_user_id: 9,
        entity_type: :user,
        entity_id: "9",
        entity_snapshot: %{"name" => "Gone Student", "email" => "gone@x.edu"}
      }

      assert %{name: "Gone Student", email: "gone@x.edu", deleted?: true, filter: "user:9"} =
               EventText.affected(event, @empty)
    end

    test "is nil without an affected account, except for names migrated rows keep" do
      assert EventText.affected(%LogEvent{}, @empty) == nil

      assert %{name: "Former Author", filter: nil} =
               EventText.affected(%LogEvent{details: %{"author_name" => "Former Author"}}, @empty)
    end
  end

  describe "scope/2 and resource/2" do
    test "a live section links to its dashboard; a deleted one keeps the label it had" do
      live = %{@empty | sections: %{5 => %{title: "Biology", slug: "bio"}}}

      assert %{name: "Biology", link: "/sections/bio/instructor_dashboard/overview"} =
               EventText.scope(%LogEvent{section_id: 5}, live)

      gone = %LogEvent{
        section_id: 6,
        refs: [%{"role" => "source", "type" => "section", "id" => 6, "label" => "Old Bio"}]
      }

      assert %{name: "Old Bio", link: nil, deleted?: true, filter: {"section", "6"}} =
               EventText.scope(gone, @empty)

      assert EventText.scope(%LogEvent{project_id: 8}, @empty).name == "Project #8"
      assert EventText.scope(%LogEvent{}, @empty) == nil
    end

    test "a section or project marked deleted shows deleted, without a link, and keeps its filter" do
      display = %{
        @empty
        | sections: %{5 => %{title: "Biology", slug: "bio", status: :deleted}},
          projects: %{8 => %{title: "Chemistry", slug: "chem", status: :deleted}}
      }

      assert %{name: "Biology", link: nil, deleted?: true, filter: {"section", "5"}} =
               EventText.scope(%LogEvent{section_id: 5}, display)

      assert %{name: "Chemistry", link: nil, deleted?: true, filter: {"project", "8"}} =
               EventText.scope(%LogEvent{project_id: 8}, display)
    end

    test "resource titles come from the event, then the display, then the ID" do
      carried = %LogEvent{
        section_id: 5,
        resource_id: 1,
        entity_type: :resource,
        entity_id: "1",
        entity_snapshot: %{"title" => "Quiz 1"}
      }

      looked_up = %LogEvent{section_id: 5, resource_id: 2}
      display = %{@empty | resource_titles: %{{5, 2} => "Quiz 2"}}

      assert EventText.resource(carried, display) == "Quiz 1"
      assert EventText.resource(looked_up, display) == "Quiz 2"

      assert EventText.resource(%LogEvent{section_id: 5, resource_id: 3}, display) ==
               "Resource #3"

      assert EventText.resource(%LogEvent{}, display) == nil
    end
  end

  describe "summary/1" do
    test "shows two changes and how many more, sorted by field" do
      event = %LogEvent{
        event_type: :student_exception_updated,
        changes: %{
          "end_date" => %{"operation" => "set", "before" => "2027-01-01", "after" => "2027-01-08"},
          "max_attempts" => %{"operation" => "set", "before" => 1, "after" => 3},
          "time_limit" => %{
            "operation" => "set",
            "before" => 30,
            "after" => 45,
            "unit" => "minutes"
          }
        }
      }

      assert EventText.summary(event) ==
               "End date (Due date) 2027-01-01 → 2027-01-08; Max attempts (# Attempts) 1 → 3; +1 more"
    end

    test "never shows secret values" do
      event = %LogEvent{
        event_type: :account_updated,
        changes: %{"password" => %{"operation" => "set", "redacted" => true, "changed" => true}}
      }

      assert EventText.summary(event) == "Password changed (hidden)"
      assert [%{hidden?: true, before: nil, after: nil}] = EventText.change_rows(event)
    end

    test "hides a secret field stored as a bare value" do
      event = %LogEvent{event_type: :account_updated, changes: %{"password" => "plain"}}

      assert EventText.summary(event) == "Password changed (hidden)"
      assert [%{hidden?: true, after: nil}] = EventText.change_rows(event)
    end

    test "describes resets, additions, removals, and qualified values" do
      rows =
        EventText.change_rows(%LogEvent{
          changes: %{
            "a" => %{"operation" => "reset", "before" => 5, "effective_after" => 3},
            "b" => %{"operation" => "added", "after" => ["x", "y"]},
            "c" => %{"operation" => "removed", "before" => "z"},
            "d" => %{"operation" => "set", "before" => 10, "after" => 20, "currency" => "USD"}
          }
        })

      assert Enum.map(rows, & &1.note) == ["reset; now inherits 3", nil, nil, nil]
      assert Enum.at(rows, 1).after == "x, y"
      assert Enum.at(rows, 3).after == "20 USD"
    end

    test "a missing value reads as a dash, not as a stored none" do
      [row] =
        EventText.change_rows(%LogEvent{
          changes: %{"description" => %{"operation" => "set", "before" => nil, "after" => "New"}}
        })

      assert {row.before, row.after} == {"—", "New"}
    end

    test "without changes, shows the role transition, the first listed detail, or the label" do
      assert EventText.summary(%LogEvent{
               event_type: :author_role_changed,
               details: %{"previous_role" => "author", "new_role" => "account_admin"}
             }) == "Author → Account admin"

      assert EventText.summary(%LogEvent{
               event_type: :user_deleted,
               details: %{"name" => "Gone Student", "email" => "gone@x.edu"}
             }) == "Email: gone@x.edu"

      assert EventText.summary(%LogEvent{event_type: :user_deleted, details: %{}}) ==
               "User deleted"
    end

    test "names roles in a role change, keeping their stored case, instead of role IDs" do
      event = %LogEvent{
        event_type: :author_role_changed,
        changes: %{"system_role_id" => %{"operation" => "set", "before" => 1, "after" => 3}},
        details: %{"previous_role" => "Author", "new_role" => "Content Admin"}
      }

      assert EventText.summary(event) == "Author → Content Admin"
    end

    test "cuts long values" do
      long = String.duplicate("a", 200)
      event = %LogEvent{changes: %{"note" => %{"operation" => "set", "after" => long}}}

      assert String.length(EventText.summary(event)) < 100
      assert [%{after: ^long}] = EventText.change_rows(event)
    end

    test "notes the values in effect around a reset and where the new one comes from" do
      [row] =
        EventText.change_rows(%LogEvent{
          changes: %{
            "max_attempts" => %{
              "operation" => "reset",
              "before" => 5,
              "after" => nil,
              "effective_before" => 5,
              "effective_after" => 3,
              "result_source" => "section_default"
            }
          }
        })

      assert row.note == "reset; was in effect 5; now inherits 3; from section default"
    end
  end

  test "source/1 says what the source means, telling the web app from external API clients" do
    assert EventText.source(%LogEvent{source: :api, actor_type: :author}) ==
             "api (Web app, through API)"

    assert EventText.source(%LogEvent{source: :api, actor_type: :system}) ==
             "api (External API client)"

    assert EventText.source(%LogEvent{source: :ui, actor_type: :user}) == "ui (Web page)"
    assert EventText.source(%LogEvent{source: nil}) == nil
  end

  describe "screen names in changes" do
    test "adds the screen's names, or shows only the formatted value when that is all they change" do
      rows =
        EventText.change_rows(%LogEvent{
          event_type: :assessment_settings_changed,
          changes: %{
            "assessment_mode" => %{"before" => "one_at_a_time", "after" => "traditional"},
            "batch_scoring" => %{"before" => true, "after" => false},
            "time_limit" => %{"before" => 10, "after" => 20}
          }
        })

      assert Enum.map(rows, &{&1.field, &1.before, &1.after}) == [
               {"Assessment mode (Presentation)", "One at a time", "Traditional"},
               {"Batch scoring (Scoring mode)", "Yes (Score at the end)", "No (Score as you go)"},
               {"Time limit", "10", "20"}
             ]

      [authoring] =
        EventText.change_rows(%LogEvent{
          event_type: :authoring_settings_changed,
          changes: %{
            "assessment_mode" => %{"before" => "traditional", "after" => "one_at_a_time"}
          }
        })

      assert authoring.after == "one_at_a_time (One at a Time: Show one question at a time)"

      assert "Assessment mode (Presentation)" in TableModel.event_help(
               :assessment_settings_changed
             ).changes
    end
  end

  describe "IDs in changes" do
    test "fields whose names hide that they hold IDs say so" do
      rows =
        EventText.change_rows(%LogEvent{
          changes: %{
            "children" => %{"before" => [1, 2], "after" => [2, 1]},
            "objectives" => %{"before" => [], "after" => [7]},
            "parent" => %{"before" => 3, "after" => 4},
            "publisher_id" => %{"before" => 1, "after" => 2}
          }
        })

      assert Enum.map(rows, & &1.field) == [
               "Children (resource IDs)",
               "Objectives (objective IDs)",
               "Parent (resource ID)",
               "Publisher id"
             ]

      assert "Children (resource IDs)" in TableModel.event_help(:curriculum_changed).changes
    end

    test "IDs of fixed system values keep the ID and add their name" do
      [role, strategy] =
        EventText.change_rows(%LogEvent{
          changes: %{
            "scoring_strategy_id" => %{
              "operation" => "reset",
              "before" => 2,
              "after" => nil,
              "effective_after" => 3
            },
            "system_role_id" => %{"before" => 1, "after" => 4}
          }
        })
        |> Enum.sort_by(& &1.field, :desc)

      assert {role.before, role.after} == {"1 (Author)", "4 (Content Admin)"}
      assert strategy.before == "2 (Best)"
      assert strategy.note == "reset; now inherits 3 (Most recent)"

      # An ID outside the known values shows as stored.
      [unknown] =
        EventText.change_rows(%LogEvent{
          changes: %{"scoring_strategy_id" => %{"before" => 1, "after" => 99}}
        })

      assert {unknown.before, unknown.after} == {"1 (Average)", "99"}
    end
  end

  test "outcome/1 shows only results other than success" do
    assert EventText.outcome(%LogEvent{outcome: :succeeded}) == nil
    assert EventText.outcome(%LogEvent{outcome: nil}) == nil
    assert EventText.outcome(%LogEvent{outcome: :failed}) == {"Failed", :danger}
  end

  describe "TableModel.event_help/1" do
    test "explains an event from its contract" do
      help = TableModel.event_help(:user_deleted)

      assert help.label == "User deleted"
      assert help.family == "Account"
      assert help.actors == "Users or authors"
      assert help.affected == "The account the event is about"
      assert help.details == ["Email", "Name", "Deleted by"]
      assert help.outcomes == "Succeeded"
      refute help.historical?
    end

    test "marks secret fields hidden and the scope a contract requires" do
      assert "Password (hidden)" in TableModel.event_help(:account_updated).changes

      assert TableModel.event_help(:student_exception_updated).scope ==
               "Always a section and resource"
    end

    test "marks historical names and explains unknown ones" do
      assert TableModel.event_help(:assessment_setting_changed).historical?

      assert %{label: "Retired thing", description: "No description available", family: nil} =
               TableModel.event_help(:retired_thing)
    end
  end
end
