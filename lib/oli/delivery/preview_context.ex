defmodule Oli.Delivery.PreviewContext do
  @moduledoc """
  Establishes and validates an author's preview context: the author, the author's current
  preview user (see `Oli.Accounts.PreviewUsers`) and, when known, the section being
  previewed.

  The context never falls back to another user. Any failure is returned as an error atom:

    * `:unauthorized` - the author may not preview the section.
    * `:author_mismatch` - the user is not a preview user owned by the author.
    * `:stale_preview_user` - the user was superseded by a reset.
    * `:provisioning_failed` - the preview user or its enrollment could not be created.
  """

  import Ecto.Query, only: [from: 2]

  alias Oli.Accounts
  alias Oli.Accounts.{Author, PreviewUsers, User}
  alias Oli.Auditing.Context
  alias Oli.Delivery.Attempts.Core.{ActivityAttempt, ResourceAccess, ResourceAttempt}
  alias Oli.Delivery.Sections.{Blueprint, Enrollment, Section}
  alias Oli.Repo

  @enforce_keys [:author, :preview_user]
  defstruct [:author, :preview_user, :section]

  @type t :: %__MODULE__{
          author: Author.t(),
          preview_user: User.t(),
          section: Section.t() | nil
        }

  @type error :: :unauthorized | :author_mismatch | :stale_preview_user | :provisioning_failed

  @doc """
  Authorizes the author for the section, then resolves the author's current preview user
  and enrolls it in the section (see `Oli.Accounts.PreviewUsers.enroll_preview_user/3`).

  Returns `{:ok, %PreviewContext{}}`, or `{:error, :unauthorized | :provisioning_failed}`.
  """
  @spec establish(Author.t() | nil, Section.t()) ::
          {:ok, t()} | {:error, :unauthorized | :provisioning_failed}
  def establish(author, %Section{} = section) do
    with :ok <- authorize(author, section),
         {:ok, preview_user} <- enroll(author, section) do
      {:ok, %__MODULE__{author: author, preview_user: preview_user, section: section}}
    end
  end

  @doc """
  Validates that `preview_user_id` is the author's current preview user and, when a section
  is given, that the author may still preview it. A missing enrollment in the section is
  created, so a context stays usable when it reaches a new section by navigation.

  With `section = nil` only the ownership of the preview user is checked.

  Returns `{:ok, %PreviewContext{}}` or `{:error, reason}` (see the module doc).
  """
  @spec validate(Author.t() | nil, pos_integer(), Section.t() | nil) ::
          {:ok, t()} | {:error, error()}
  def validate(nil, _preview_user_id, _section), do: {:error, :unauthorized}

  def validate(%Author{} = author, preview_user_id, section) do
    with {:ok, preview_user} <- owned_preview_user(author, preview_user_id),
         :ok <- authorize_and_enroll(author, preview_user, section) do
      {:ok, %__MODULE__{author: author, preview_user: preview_user, section: section}}
    end
  end

  @doc """
  Authorizes the author to preview the section:

    * blueprint (template) section: an admin, or an author of the blueprint's base project;
    * any other section: an admin (see `Oli.Accounts.is_admin?/1`).

  An enrollment in the section does not grant access. Returns `:ok` or
  `{:error, :unauthorized}`.
  """
  @spec authorize(Author.t() | nil, Section.t()) :: :ok | {:error, :unauthorized}
  def authorize(%Author{} = author, %Section{type: :blueprint} = section) do
    case Accounts.is_admin?(author) or Blueprint.is_author_of_blueprint?(section.slug, author.id) do
      true -> :ok
      false -> {:error, :unauthorized}
    end
  end

  def authorize(%Author{} = author, %Section{}) do
    case Accounts.is_admin?(author) do
      true -> :ok
      false -> {:error, :unauthorized}
    end
  end

  def authorize(_author, _section), do: {:error, :unauthorized}

  @doc """
  Returns the ids of the preview users that own the given activity (`:activity`) or resource
  (`:resource`) attempts. Attempts of other users, and unknown guids, are ignored.
  """
  @spec preview_attempt_owner_ids(:activity | :resource, [String.t()]) :: [pos_integer()]
  def preview_attempt_owner_ids(_kind, []), do: []

  def preview_attempt_owner_ids(:activity, guids) do
    Repo.all(
      from(aa in ActivityAttempt,
        join: ra in ResourceAttempt,
        on: ra.id == aa.resource_attempt_id,
        join: access in ResourceAccess,
        on: access.id == ra.resource_access_id,
        join: u in User,
        on: u.id == access.user_id,
        where: aa.attempt_guid in ^guids and u.is_preview,
        distinct: true,
        select: u.id
      )
    )
  end

  def preview_attempt_owner_ids(:resource, guids) do
    Repo.all(
      from(ra in ResourceAttempt,
        join: access in ResourceAccess,
        on: access.id == ra.resource_access_id,
        join: u in User,
        on: u.id == access.user_id,
        where: ra.attempt_guid in ^guids and u.is_preview,
        distinct: true,
        select: u.id
      )
    )
  end

  defp owned_preview_user(%Author{id: author_id}, preview_user_id) do
    case Repo.get(User, preview_user_id) do
      %User{is_preview: true, preview_owner_author_id: ^author_id, preview_superseded_at: nil} =
          user ->
        {:ok, user}

      %User{is_preview: true, preview_owner_author_id: ^author_id} ->
        {:error, :stale_preview_user}

      _ ->
        {:error, :author_mismatch}
    end
  end

  defp authorize_and_enroll(_author, _preview_user, nil), do: :ok

  defp authorize_and_enroll(author, preview_user, %Section{} = section) do
    with :ok <- authorize(author, section) do
      # Looked up by section id with no section status filter, so archived sections do not
      # re-run the enrollment on every request.
      case Repo.get_by(Enrollment,
             user_id: preview_user.id,
             section_id: section.id,
             status: :enrolled
           ) do
        nil -> enroll_same_user(author, preview_user, section)
        _enrollment -> :ok
      end
    end
  end

  # A reset between the ownership check and the enrollment makes `enroll_preview_user/3`
  # enroll the replacement user; the context must not switch to it.
  defp enroll_same_user(author, %User{id: preview_user_id}, section) do
    case enroll(author, section) do
      {:ok, %User{id: ^preview_user_id}} -> :ok
      {:ok, %User{}} -> {:error, :stale_preview_user}
      error -> error
    end
  end

  # Previews are entered from the delivery UI; the enrollment is audited as the author.
  defp enroll(author, section) do
    case PreviewUsers.enroll_preview_user(Context.for_actor(author, source: :ui), author, section) do
      {:ok, user} -> {:ok, user}
      {:error, _reason} -> {:error, :provisioning_failed}
    end
  end
end
