defmodule Oli.Accounts.SyntheticUsersTest do
  use Oli.DataCase

  import Oli.Factory

  alias Oli.Accounts.SyntheticUsers
  alias Oli.Analytics.Summary.ResourceSummary

  setup do
    {
      :ok,
      # `hidden` is nullable
      real: insert(:user),
      real_without_hidden: insert(:user, hidden: nil),
      hidden: insert(:user, hidden: true),
      preview: insert(:user, is_preview: true, author: nil)
    }
  end

  test "synthetic?/1 tells generated users apart from real ones, by struct and by id", ctx do
    for user <- [ctx.hidden, ctx.preview] do
      assert SyntheticUsers.synthetic?(user)
      assert SyntheticUsers.synthetic?(user.id)
    end

    for user <- [ctx.real, ctx.real_without_hidden] do
      refute SyntheticUsers.synthetic?(user)
      refute SyntheticUsers.synthetic?(user.id)
    end

    refute SyntheticUsers.synthetic?(nil)
  end

  test "exclude_synthetic/1 keeps the rows of real users and the rows without a user", ctx do
    resource = insert(:resource)

    for user_id <- [
          ctx.real.id,
          ctx.real_without_hidden.id,
          ctx.hidden.id,
          ctx.preview.id,
          -1
        ] do
      insert(:resource_summary,
        project_id: -1,
        section_id: 1,
        user_id: user_id,
        resource_id: resource.id,
        resource_type_id: 1
      )
    end

    user_ids =
      ResourceSummary
      |> SyntheticUsers.exclude_synthetic()
      |> Repo.all()
      |> Enum.map(& &1.user_id)

    assert Enum.sort(user_ids) == Enum.sort([-1, ctx.real.id, ctx.real_without_hidden.id])
  end
end
