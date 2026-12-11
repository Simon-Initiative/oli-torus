defmodule Oli.Accounts.PreviewUsers do
  @moduledoc """
  Manages author preview users: generated delivery users that let an author view and use
  course content without affecting their real accounts.

  Each author has at most one current preview user, created lazily on first use. Preview
  users are marked with `is_preview`, owned through `preview_owner_author_id`, and are never
  linked through `author_id` nor logged in.

  A reset supersedes the current preview user (`preview_superseded_at` is set) and creates a
  new one; superseded users keep their enrollments, attempts and progress.

  ## Contract for consumers

    * Resolve preview users only through this module, passing the authenticated author.
    * Authorize the author's access to the project or section before using the preview user;
      this module does not perform that authorization. Base instructor-level access on the
      author's current role, not on the preview user's enrollment role: enrollments created
      while the author was an admin keep the instructor role after a demotion.
    * Do not log the preview user in or create session tokens for it.
    * Exclude preview users (`is_preview`) from real-learner listings, rosters and analytics.
    * The legacy section hidden instructor (`hidden`) is a separate mechanism and is not a
      preview user.
  """

  import Ecto.Query, warn: false

  alias Oli.Accounts
  alias Oli.Accounts.{Author, User}
  alias Oli.Auditing.Context
  alias Oli.Delivery.Sections.{Audited, Section}
  alias Oli.Repo

  @doc """
  Returns the current preview user of the given author, creating it if it does not exist.

  Returns `{:ok, %User{}}`, or `{:error, reason}` if the preview user cannot be resolved
  (for example, `{:error, :author_not_found}` when the author no longer exists). It never
  falls back to another user.
  """
  def resolve_preview_user(%Author{id: author_id}) do
    Repo.transaction(fn ->
      with {:ok, _author} <- lock_author(author_id),
           {:ok, user} <- current_or_new_preview_user(author_id) do
        user
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc """
  Replaces the author's current preview user with a new one.

  The previous preview user is marked as superseded and keeps its enrollments, attempts and
  progress; it is no longer returned by `resolve_preview_user/1`. If the author has no
  current preview user, a new one is created. Both steps run in one transaction, so on
  failure the previous preview user stays current.

  Returns `{:ok, %User{}}` with the new preview user, or `{:error, reason}`.
  """
  def reset_preview_user(%Author{id: author_id}) do
    Repo.transaction(fn ->
      with {:ok, _author} <- lock_author(author_id),
           :ok <- supersede_current_preview_user(author_id),
           {:ok, user} <- insert_preview_user(author_id) do
        user
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc """
  Returns the context role the author's preview user gets when enrolled in a section:
  `:context_instructor` for admins (see `Oli.Accounts.is_admin?/1`), `:context_learner`
  otherwise. It does not grant any system role to the preview user.
  """
  def preview_enrollment_role(%Author{} = author) do
    case Accounts.is_admin?(author) do
      true -> :context_instructor
      false -> :context_learner
    end
  end

  @doc """
  Resolves the author's current preview user and enrolls it in the given section with the
  role from `preview_enrollment_role/1`, using the author's role as currently stored.

  If the preview user is already enrolled in the section, the existing enrollment and its
  roles are kept (an inactive enrollment is reactivated). Creation and reactivation record
  `enrollment_changed` in the same transaction, with the author as the UI actor.

  Returns `{:ok, %User{}}` with the preview user, or `{:error, reason}` (for example,
  `{:error, :section_not_found}` when the section no longer exists). The caller is responsible
  for authorizing the author's access to the section.
  """
  def enroll_preview_user(%Author{id: author_id}, %Section{id: section_id}) do
    Repo.transaction(fn ->
      with {:ok, author} <- lock_author(author_id),
           {:ok, section} <- lock_section(section_id),
           {:ok, user} <- current_or_new_preview_user(author_id),
           {:ok, _enrollment} <-
             Audited.ensure_preview_enrollment(
               Context.for_actor(author, source: :ui),
               section,
               user,
               preview_enrollment_role(author)
             ) do
        user
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc """
  Looks up the author's current preview user without creating one. Callers using this lookup
  to change its enrollments must hold the author lock so a reset cannot supersede the user.
  """
  @spec current_preview_user(pos_integer()) :: User.t() | nil
  def current_preview_user(author_id),
    do: author_id |> current_preview_user_query() |> Repo.one()

  # Serializes preview user operations for the same author.
  defp lock_author(author_id) do
    case Repo.one(from a in Author, where: a.id == ^author_id, lock: "FOR NO KEY UPDATE") do
      nil -> {:error, :author_not_found}
      author -> {:ok, author}
    end
  end

  # Keeps the section from being deleted until the enrollment is committed. `FOR KEY SHARE`
  # only conflicts with deletes and key updates, so regular section edits are not blocked.
  defp lock_section(section_id) do
    case Repo.one(
           from(s in Section,
             where: s.id == ^section_id,
             lock: "FOR KEY SHARE",
             select: struct(s, [:id, :base_project_id, :institution_id])
           )
         ) do
      nil -> {:error, :section_not_found}
      section -> {:ok, section}
    end
  end

  defp current_or_new_preview_user(author_id) do
    case current_preview_user(author_id) do
      nil -> insert_preview_user(author_id)
      user -> {:ok, user}
    end
  end

  defp current_preview_user_query(author_id) do
    from u in User,
      where:
        u.is_preview and u.preview_owner_author_id == ^author_id and
          is_nil(u.preview_superseded_at)
  end

  defp supersede_current_preview_user(author_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    author_id
    |> current_preview_user_query()
    |> Repo.update_all(set: [preview_superseded_at: now, updated_at: now])

    :ok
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
