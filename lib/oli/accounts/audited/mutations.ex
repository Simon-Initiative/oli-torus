defmodule Oli.Accounts.Audited.Mutations do
  @moduledoc false

  # Raw account writes for `Oli.Accounts.Audited`. They perform no authorization, auditing, or
  # transaction handling; only the audited coordinator may call them.

  import Ecto.Query, only: [from: 2]

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.{Author, AuthorToken, PreviewUsers, User, UserToken}
  alias Oli.Delivery.Sections.{Enrollment, EnrollmentContextRole}
  alias Oli.Repo

  # A row that still references the account through a restrictive foreign key blocks the
  # deletion. Postgres has already marked the transaction as failed, so the caller must return
  # an error and let it roll back; no further queries can run in it.
  @spec delete_account(%User{} | %Author{}) ::
          {:ok, %User{} | %Author{}} | {:error, Ecto.Changeset.t() | :referenced}
  def delete_account(%schema{} = account) when schema in [User, Author] do
    Repo.delete(account)
  rescue
    error in Ecto.ConstraintError ->
      case error.type do
        :foreign_key -> {:error, :referenced}
        _ -> reraise error, __STACKTRACE__
      end
  end

  @spec update_account(Ecto.Changeset.t()) ::
          {:ok, %User{} | %Author{}} | {:error, Ecto.Changeset.t()}
  def update_account(%Ecto.Changeset{data: %schema{}} = changeset) when schema in [User, Author],
    do: Repo.update(changeset)

  @spec update_invitation_enrollment(Enrollment.t(), :enrolled | :rejected, DateTime.t()) ::
          {:ok, Enrollment.t()} | {:error, Ecto.Changeset.t()}
  def update_invitation_enrollment(%Enrollment{} = enrollment, status, now) do
    enrollment
    |> Ecto.Changeset.change(status: status, updated_at: now)
    |> Repo.update()
  end

  @doc """
  Replaces the roles of a preview user's enrollments with instructor and returns the IDs whose
  roles changed, in order. The caller holds the author lock and owns the audit transaction.
  """
  @spec upgrade_preview_enrollments(pos_integer()) :: [pos_integer()]
  def upgrade_preview_enrollments(user_id) do
    instructor_role_id = ContextRoles.get_role(:context_instructor).id

    locked_ids =
      from(e in Enrollment,
        where: e.user_id == ^user_id,
        order_by: e.id,
        lock: "FOR NO KEY UPDATE",
        select: e.id
      )
      |> Repo.all()

    # Postgres refuses a row lock with GROUP BY, so the roles are compared in a second query
    # that returns only the IDs whose roles are not exactly instructor.
    changed_ids =
      from(e in Enrollment,
        left_join: r in EnrollmentContextRole,
        on: r.enrollment_id == e.id,
        where: e.id in ^locked_ids,
        group_by: e.id,
        having:
          count(r.context_role_id) != 1 or
            coalesce(max(r.context_role_id), 0) != ^instructor_role_id,
        order_by: e.id,
        select: e.id
      )
      |> Repo.all()

    case changed_ids do
      [] ->
        []

      ids ->
        Repo.delete_all(from r in EnrollmentContextRole, where: r.enrollment_id in ^ids)

        Repo.insert_all(
          EnrollmentContextRole,
          from(e in Enrollment,
            where: e.id in ^ids,
            select: %{enrollment_id: e.id, context_role_id: ^instructor_role_id}
          )
        )

        ids
    end
  end

  @doc """
  Marks the author's current preview user as superseded and returns its ID, or `nil` when the
  author had none, in one statement. The caller holds the author lock.
  """
  @spec supersede_preview_user(pos_integer()) :: {:ok, pos_integer() | nil}
  def supersede_preview_user(author_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    query = from(u in PreviewUsers.current_preview_user_query(author_id), select: u.id)

    case Repo.update_all(query, set: [preview_superseded_at: now, updated_at: now]) do
      {0, []} -> {:ok, nil}
      {1, [id]} -> {:ok, id}
    end
  end

  @spec insert_account(Ecto.Changeset.t()) ::
          {:ok, %User{} | %Author{}} | {:error, Ecto.Changeset.t()}
  def insert_account(%Ecto.Changeset{data: %schema{}} = changeset) when schema in [User, Author],
    do: Repo.insert(changeset)

  @spec invited_user_row(String.t()) :: map()
  def invited_user_row(email) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    %{changes: changes} = User.invite_changeset(%User{}, %{email: email})
    # insert_all skips schema defaults, so state must be set explicitly.
    Enum.into(changes, %{state: %{}, inserted_at: now, updated_at: now})
  end

  # One statement for every row, as invitation forms and bulk Scenario setup submit them together.
  @spec insert_user_rows([map()]) :: {:ok, {non_neg_integer(), [%User{}]}}
  def insert_user_rows(rows), do: {:ok, Repo.insert_all(User, rows, returning: true)}

  # Deletes every token of the account and returns how many were session tokens.
  @spec delete_all_tokens(:user | :author, %User{} | %Author{}) :: {:ok, non_neg_integer()}
  def delete_all_tokens(kind, %{id: id}) do
    {:ok, sessions} = delete_tokens(kind, id, ["session"])
    {_count, _} = Repo.delete_all(tokens(kind, id))
    {:ok, sessions}
  end

  @spec delete_tokens(:user | :author, pos_integer(), [String.t()]) :: {:ok, non_neg_integer()}
  def delete_tokens(kind, id, contexts) do
    {count, _} = Repo.delete_all(from(t in tokens(kind, id), where: t.context in ^contexts))
    {:ok, count}
  end

  # Inserts a one-time email token and returns its encoded value.
  @spec insert_email_token(:user | :author, %User{} | %Author{}, String.t()) ::
          {:ok, String.t()} | {:error, Ecto.Changeset.t()}
  def insert_email_token(:user, %User{} = user, context) do
    {encoded, token} = UserToken.build_email_token(user, context)
    with {:ok, _token} <- Repo.insert(token), do: {:ok, encoded}
  end

  def insert_email_token(:author, %Author{} = author, context) do
    {encoded, token} = AuthorToken.build_email_token(author, context)
    with {:ok, _token} <- Repo.insert(token), do: {:ok, encoded}
  end

  defp tokens(:user, id), do: from(t in UserToken, where: t.user_id == ^id)
  defp tokens(:author, id), do: from(t in AuthorToken, where: t.author_id == ^id)

  # Inserts a login-provider identity; only the provider and its account uid are taken.
  @spec insert_identity(%User{} | %Author{}, map()) ::
          {:ok, struct()} | {:error, Ecto.Changeset.t()}
  def insert_identity(%User{} = user, params) do
    user
    |> Ecto.build_assoc(:user_identities)
    |> Oli.AssentAuth.UserIdentity.changeset(Map.take(params, ["uid", "provider"]))
    |> Repo.insert()
  end

  def insert_identity(%Author{} = author, params) do
    author
    |> Ecto.build_assoc(:user_identities)
    |> Oli.AssentAuth.AuthorIdentity.changeset(Map.take(params, ["uid", "provider"]))
    |> Repo.insert()
  end

  # Returns the providers of the rows actually deleted, so events name only those.
  @spec delete_identities(:user | :author, pos_integer(), [pos_integer()]) ::
          {:ok, {non_neg_integer(), [String.t()]}}
  def delete_identities(:user, user_id, ids) do
    {:ok,
     Repo.delete_all(
       from(i in Oli.AssentAuth.UserIdentity,
         where: i.user_id == ^user_id and i.id in ^ids,
         select: i.provider
       )
     )}
  end

  def delete_identities(:author, author_id, ids) do
    {:ok,
     Repo.delete_all(
       from(i in Oli.AssentAuth.AuthorIdentity,
         where: i.user_id == ^author_id and i.id in ^ids,
         select: i.provider
       )
     )}
  end

  # Inserts a session token, optionally scoped to one secure assessment, and returns the token
  # with its row ID.
  @spec insert_session_token(%User{} | %Author{}, struct() | nil) ::
          {:ok, %{token: binary(), token_id: pos_integer()}} | {:error, Ecto.Changeset.t()}
  def insert_session_token(%User{} = user, scope) do
    {token, record} = UserToken.build_session_token(user, scope)

    record
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.foreign_key_constraint(:user_id)
    |> Ecto.Changeset.foreign_key_constraint(:secure_section_id)
    |> Ecto.Changeset.foreign_key_constraint(:secure_resource_id)
    |> Repo.insert()
    |> session_result(token)
  end

  def insert_session_token(%Author{} = author, nil) do
    {token, record} = AuthorToken.build_session_token(author)

    record
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.foreign_key_constraint(:author_id)
    |> Repo.insert()
    |> session_result(token)
  end

  defp session_result({:ok, %{id: id}}, token), do: {:ok, %{token: token, token_id: id}}
  defp session_result({:error, changeset}, _token), do: {:error, changeset}

  # Deletes one session token and returns its row ID with its owner, or nil when it is gone.
  @spec delete_session_token(:user | :author, binary()) ::
          {:ok, {pos_integer(), %User{} | %Author{}} | nil}
  def delete_session_token(kind, token) do
    {schema, owner, owner_key} =
      case kind do
        :user -> {UserToken, User, :user_id}
        :author -> {AuthorToken, Author, :author_id}
      end

    query =
      from(t in schema,
        where: t.token == ^token and t.context == "session",
        select: {t.id, field(t, ^owner_key)}
      )

    case Repo.delete_all(query) do
      {0, _} -> {:ok, nil}
      {_count, [{id, owner_id} | _]} -> {:ok, {id, Repo.get!(owner, owner_id)}}
    end
  end

  # The stored value of the cookie that holds the consent choices, or nil.
  @spec consent_choices(pos_integer()) :: String.t() | nil
  def consent_choices(user_id) do
    Repo.one(
      from(c in Oli.Consent.CookiesConsent,
        where: c.user_id == ^user_id and c.name == "_cky_opt_choices",
        select: c.value
      )
    )
  end

  # `roles` are platform role rows that already exist; `put_assoc` only rewrites the join rows.
  @spec put_platform_roles(%User{}, [struct()]) :: {:ok, %User{}} | {:error, Ecto.Changeset.t()}
  def put_platform_roles(%User{} = user, roles) do
    user
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_assoc(:platform_roles, roles)
    |> Repo.update()
  end
end
