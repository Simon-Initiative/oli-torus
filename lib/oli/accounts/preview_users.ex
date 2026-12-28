defmodule Oli.Accounts.PreviewUsers do
  @moduledoc """
  Manages author preview users: generated delivery users that let an author view and use
  course content without affecting their real accounts.

  Each author has at most one current preview user, created lazily on first use. Preview
  users are marked with `is_preview`, owned through `preview_owner_author_id`, and are never
  linked through `author_id` nor logged in.

  A reset (`Oli.Accounts.Audited.reset_preview_user/2`) supersedes the current preview user
  (`preview_superseded_at` is set) and creates a new one; superseded users keep their
  enrollments, attempts and progress.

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
  `enrollment_changed` in the same transaction, with `context` as actor. `context` must be an
  author context of `author` itself (for example `Context.for_actor(author, source: :ui)`);
  any other context returns `{:error, :invalid_request}` and writes nothing.

  Returns `{:ok, %User{}}` with the preview user, or `{:error, reason}` (for example,
  `{:error, :section_not_found}` when the section no longer exists). The caller is responsible
  for authorizing the author's access to the section.
  """
  @spec enroll_preview_user(Context.t(), %Author{}, %Section{}) ::
          {:ok, %User{}} | {:error, term()}
  def enroll_preview_user(
        %Context{actor_type: :author, author_id: author_id} = context,
        %Author{id: author_id},
        %Section{id: section_id}
      )
      when is_integer(author_id) do
    Repo.transaction(fn ->
      with {:ok, author} <- lock_author(author_id),
           {:ok, section} <- lock_section(section_id),
           {:ok, user} <- current_or_new_preview_user(author_id),
           {:ok, _enrollment_id} <-
             Audited.ensure_preview_enrollment(
               context,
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

  def enroll_preview_user(_context, _author, _section), do: {:error, :invalid_request}

  @doc """
  Looks up the author's current preview user without creating one. Callers using this lookup
  to change its enrollments must hold the author lock so a reset cannot supersede the user.
  """
  @spec current_preview_user(pos_integer()) :: User.t() | nil
  def current_preview_user(author_id),
    do: author_id |> current_preview_user_query() |> Repo.one()

  @doc """
  Returns the query of the author's current preview user (at most one, by a unique index).
  """
  @spec current_preview_user_query(pos_integer()) :: Ecto.Query.t()
  def current_preview_user_query(author_id) do
    from u in User,
      where:
        u.is_preview and u.preview_owner_author_id == ^author_id and
          is_nil(u.preview_superseded_at)
  end

  @doc """
  Locks the author row (`FOR NO KEY UPDATE`), which serializes the preview user operations of
  that author. Must run inside a transaction. Returns `{:ok, %Author{}}`, or
  `{:error, :author_not_found}`.
  """
  @spec lock_author(pos_integer()) :: {:ok, %Author{}} | {:error, :author_not_found}
  def lock_author(author_id) do
    case Repo.one(from a in Author, where: a.id == ^author_id, lock: "FOR NO KEY UPDATE") do
      nil -> {:error, :author_not_found}
      author -> {:ok, author}
    end
  end

  @doc """
  Returns the insert changeset of a new current preview user owned by the author. It writes
  nothing; the caller inserts it while holding the author lock (`lock_author/1`).
  """
  @spec new_preview_user_changeset(pos_integer()) :: Ecto.Changeset.t()
  def new_preview_user_changeset(author_id) do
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

  defp insert_preview_user(author_id),
    do: author_id |> new_preview_user_changeset() |> Repo.insert()
end
