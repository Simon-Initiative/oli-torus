defmodule OliWeb.Admin.AuditLog.FilterChipsTest do
  use ExUnit.Case, async: true

  alias Oli.Auditing.BrowseOptions
  alias OliWeb.Admin.AuditLog.FilterChips

  @no_records %{users: %{}, authors: %{}, projects: %{}, sections: %{}}

  test "one chip per filter value, in the filter bar's order" do
    options = %BrowseOptions{
      text_search: "jane",
      families: [:account, :project],
      event_type: :user_deleted,
      actor_type: :author,
      date_from: ~D[2027-01-01],
      date_to: ~D[2027-01-31],
      project_id: 4,
      section_id: 5,
      actor: {:user, 6},
      affected: {:author, 7},
      operation_id: "b51ca07c-558c-4b5d-b71a-903b57c828e9"
    }

    records = %{
      users: %{6 => %{name: "Jane Doe", email: "jane@example.edu"}},
      authors: %{7 => %{name: nil, email: "author@example.edu"}},
      projects: %{4 => %{title: "Chemistry"}},
      sections: %{}
    }

    assert Enum.map(FilterChips.chips(options, records), &{&1.filter, &1.value, &1.label}) == [
             {"q", "", "Search: jane"},
             {"family", "account", "Family: Account"},
             {"family", "project", "Family: Project"},
             {"event", "", "Event: User deleted"},
             {"actor_type", "", "Actor type: Author"},
             {"from", "", "From: 2027-01-01"},
             {"to", "", "To: 2027-01-31"},
             {"project", "", "Project: Chemistry"},
             {"section", "", "Section: Section #5"},
             {"actor", "", "Actor: Jane Doe"},
             {"affected", "", "Affected: author@example.edu"},
             {"operation", "", "Operation: b51ca07c-558c-4b5d-b71a-903b57c828e9"}
           ]
  end

  test "no filters, no chips" do
    assert FilterChips.chips(%BrowseOptions{direction: :asc}, @no_records) == []
  end

  test "a deleted account shows its kind and ID" do
    [chip] = FilterChips.chips(%BrowseOptions{actor: {:user, 9}}, @no_records)
    assert chip.label == "Actor: User #9"
    assert chip.remove_label == "Remove filter Actor: User #9"
  end
end
