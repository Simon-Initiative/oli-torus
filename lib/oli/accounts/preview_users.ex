defmodule Oli.Accounts.PreviewUsers do
  @moduledoc """
  Manages author preview users: generated delivery users that let an author view and use
  course content without affecting their real accounts.

  Each author has at most one current preview user, created lazily on first use. Preview
  users are marked with `is_preview`, owned through `preview_owner_author_id`, and are never
  linked through `author_id` nor logged in.
  """

  import Ecto.Query, warn: false

  alias Oli.Accounts.{Author, User}
  alias Oli.Repo

  @doc """
  Returns the current preview user of the given author, creating it if it does not exist.

  Returns `{:ok, %User{}}`, or `{:error, reason}` if the preview user cannot be resolved
  (for example, `{:error, :author_not_found}` when the author no longer exists). It never
  falls back to another user.
  """
  def resolve_preview_user(%Author{id: author_id}) do
    Repo.transaction(fn ->
      with :ok <- lock_author(author_id),
           {:ok, user} <- current_or_new_preview_user(author_id) do
        user
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # Serializes preview user operations for the same author.
  defp lock_author(author_id) do
    case Repo.one(from a in Author, where: a.id == ^author_id, select: a.id, lock: "FOR UPDATE") do
      nil -> {:error, :author_not_found}
      _id -> :ok
    end
  end

  defp current_or_new_preview_user(author_id) do
    case current_preview_user(author_id) do
      nil -> insert_preview_user(author_id)
      user -> {:ok, user}
    end
  end

  defp current_preview_user(author_id) do
    Repo.one(
      from u in User,
        where:
          u.is_preview and u.preview_owner_author_id == ^author_id and
            is_nil(u.preview_superseded_at)
    )
  end

  defp insert_preview_user(author_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    %User{
      is_preview: true,
      preview_owner_author_id: author_id,
      sub: UUID.uuid4(),
      name: "Preview User",
      given_name: "Preview",
      family_name: "User",
      research_opt_out: true,
      email_confirmed_at: now,
      email_verified: true,
      age_verified: true
    }
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint(:preview_owner_author_id,
      name: :users_current_preview_user_per_author_index
    )
    |> Ecto.Changeset.check_constraint(:preview_owner_author_id,
      name: :preview_owner_requires_is_preview
    )
    |> Repo.insert()
  end
end
