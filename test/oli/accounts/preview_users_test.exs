defmodule Oli.Accounts.PreviewUsersTest do
  use Oli.DataCase

  import Ecto.Query, warn: false
  import Oli.Factory

  alias Oli.Accounts.{PreviewUsers, User, UserToken}
  alias Oli.Repo

  describe "resolve_preview_user/1" do
    test "creates a preview user owned by the author on first use" do
      author = insert(:author)

      assert {:ok, %User{} = user} = PreviewUsers.resolve_preview_user(author)

      assert user.is_preview
      assert user.preview_owner_author_id == author.id
      assert is_nil(user.preview_superseded_at)
      assert is_nil(user.author_id)
      assert is_nil(user.email)
      refute user.hidden
      assert user.research_opt_out
      assert user.name == "Preview User"
    end

    test "reuses the current preview user on later uses" do
      author = insert(:author)

      {:ok, first} = PreviewUsers.resolve_preview_user(author)
      {:ok, second} = PreviewUsers.resolve_preview_user(author)

      assert first.id == second.id
      assert preview_user_count(author) == 1
    end

    test "gives distinct authors distinct preview users" do
      author = insert(:author)
      other_author = insert(:author)

      {:ok, user} = PreviewUsers.resolve_preview_user(author)
      {:ok, other_user} = PreviewUsers.resolve_preview_user(other_author)

      refute user.id == other_user.id
      assert other_user.preview_owner_author_id == other_author.id
    end

    test "does not use or modify the author's linked learner account" do
      author = insert(:author)
      linked_user = insert(:user, author: author)

      {:ok, preview_user} = PreviewUsers.resolve_preview_user(author)

      refute preview_user.id == linked_user.id
      reloaded = Repo.reload!(linked_user)
      assert reloaded.author_id == author.id
      assert reloaded.updated_at == linked_user.updated_at
      refute reloaded.is_preview
      assert is_nil(reloaded.preview_owner_author_id)
    end

    test "does not create a session token for the preview user" do
      author = insert(:author)

      {:ok, user} = PreviewUsers.resolve_preview_user(author)

      refute Repo.exists?(from t in UserToken, where: t.user_id == ^user.id)
    end

    test "returns an error without falling back when the author does not exist" do
      author = insert(:author)
      Repo.delete!(author)

      assert {:error, :author_not_found} = PreviewUsers.resolve_preview_user(author)
      refute Repo.exists?(from u in User, where: u.is_preview)
    end
  end

  describe "database constraints" do
    test "allow at most one current preview user per author" do
      author = insert(:author)
      {:ok, _user} = PreviewUsers.resolve_preview_user(author)

      assert_raise Ecto.ConstraintError, ~r/users_current_preview_user_per_author_index/, fn ->
        Repo.insert!(%User{
          sub: UUID.uuid4(),
          is_preview: true,
          preview_owner_author_id: author.id
        })
      end
    end

    test "require is_preview when a preview owner is set" do
      author = insert(:author)

      assert_raise Ecto.ConstraintError, ~r/preview_owner_requires_is_preview/, fn ->
        Repo.insert!(%User{
          sub: UUID.uuid4(),
          is_preview: false,
          preview_owner_author_id: author.id
        })
      end
    end

    test "keep the preview user, marked as preview, when the owning author is deleted" do
      author = insert(:author)
      {:ok, user} = PreviewUsers.resolve_preview_user(author)

      Repo.delete!(author)

      user = Repo.reload!(user)
      assert user.is_preview
      assert is_nil(user.preview_owner_author_id)
    end
  end

  defp preview_user_count(author) do
    Repo.aggregate(
      from(u in User, where: u.preview_owner_author_id == ^author.id),
      :count
    )
  end
end
