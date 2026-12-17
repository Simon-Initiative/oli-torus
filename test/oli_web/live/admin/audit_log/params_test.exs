defmodule OliWeb.Admin.AuditLog.ParamsTest do
  use ExUnit.Case, async: true

  alias Oli.Auditing.BrowseOptions
  alias Oli.Repo.Paging
  alias OliWeb.Admin.AuditLog.Params

  doctest Params

  test "round-trips every filter" do
    options = %BrowseOptions{
      text_search: "jane doe",
      families: [:account, :project],
      event_type: :user_deleted,
      actor_type: :system,
      date_from: ~D[2027-01-01],
      date_to: ~D[2027-06-30],
      project_id: 4,
      section_id: 5,
      actor: {:user, 6},
      affected: {:author, 7},
      operation_id: "b51ca07c-558c-4b5d-b71a-903b57c828e9",
      direction: :asc
    }

    paging = %Paging{offset: 40, limit: 50}

    assert options |> Params.to_params(paging) |> Params.parse() == {options, paging}
  end

  test "the default page has no parameters" do
    assert Params.parse(%{}) == {%BrowseOptions{}, %Paging{offset: 0, limit: 20}}
    assert Params.to_params(%BrowseOptions{}, %Paging{offset: 0, limit: 20}) == %{}
  end

  test "drops invalid values without creating atoms" do
    {options, paging} =
      Params.parse(%{
        "q" => "   ",
        "family" => "account,no_such_family,account",
        "event" => "no_such_event_#{System.unique_integer([:positive])}",
        "actor_type" => "robot",
        "from" => "2027-02-30",
        "to" => "yesterday",
        "project" => "0",
        "section" => "99999999999",
        "actor" => "user:abc",
        "affected" => "admin:3",
        "operation" => "not-a-uuid",
        "sort" => "sideways",
        "offset" => "10001",
        "limit" => "1000"
      })

    assert options == %BrowseOptions{families: [:account]}
    assert paging == %Paging{offset: 0, limit: 20}
  end

  test "keeps at most 200 characters of search text" do
    {options, _paging} = Params.parse(%{"q" => String.duplicate("a", 300)})
    assert String.length(options.text_search) == 200
  end
end
