defmodule Oli.Delivery.Enrollments do
  @moduledoc "Material enrollment changes and their history, shared by local and LMS writers."
  import Ecto.Query
  alias Oli.Accounts.{Author, User}
  alias Oli.Delivery.Sections.{Enrollment, Section}
  alias Oli.Repo

  @doc "Serializes a membership command with sync and records only the facts it actually changes."
  def track(section_id, users, mechanism, actor, operation) do
    Repo.transact(fn ->
      Repo.one!(from s in Section, where: s.id == ^section_id, select: s.id, lock: "FOR UPDATE")

      query =
        from e in Enrollment,
          where: e.section_id == ^section_id and e.user_id in ^users,
          select:
            struct(e, [:id, :status, :managed_by, :lms_membership_status, :role_overridden]),
          preload: :context_roles

      before = Map.new(Repo.all(query), &{&1.id, facts(&1)})

      with {:ok, result} <- operation.() do
        rows =
          for e <- Repo.all(query),
              after_state = facts(e),
              after_state != Map.get(before, e.id) do
            transition(e.id, before[e.id], after_state, mechanism, actor)
          end

        Enum.chunk_every(rows, 500) |> Enum.each(&Repo.insert_all("enrollment_transitions", &1))
        {:ok, result}
      end
    end)
  end

  @doc """
  Classifies one page of legacy Direct Delivery enrollments with independent accounts.
  Call with the returned cursor until `:done`. Ambiguous LMS memberships are left for review.
  """
  def backfill_local_ownership(after_id \\ 0, limit \\ 500)
      when is_integer(after_id) and after_id >= 0 and limit in 1..1000 do
    proven =
      from e in Enrollment,
        join: s in assoc(e, :section),
        join: u in assoc(e, :user),
        where: e.managed_by == :unclassified and s.open_and_free and u.independent_learner

    rows =
      Repo.all(
        from [e] in proven,
          where: e.id > ^after_id,
          order_by: e.id,
          limit: ^limit,
          select: {e.id, e.section_id, e.user_id}
      )

    Enum.each(Enum.group_by(rows, &elem(&1, 1)), fn {section_id, matches} ->
      users = Enum.map(matches, &elem(&1, 2))
      ids = Enum.map(matches, &elem(&1, 0))

      {:ok, _} =
        track(section_id, users, "ownership_backfill", nil, fn ->
          {count, _} =
            Repo.update_all(from([e] in proven, where: e.id in ^ids), set: [managed_by: :torus])

          {:ok, count}
        end)
    end)

    case List.last(rows) do
      nil -> :done
      {id, _, _} -> {:ok, id}
    end
  end

  @doc "Records a single change within an existing section-locked transaction."
  def record(before, enrollment, mechanism, actor) do
    previous = if before, do: facts(before)
    current = facts(enrollment)

    if previous != current,
      do:
        Repo.insert_all("enrollment_transitions", [
          transition(enrollment.id, previous, current, mechanism, actor)
        ])

    :ok
  end

  defp transition(id, before, next, mechanism, actor) do
    outcome =
      cond do
        is_nil(before) -> "new"
        before["status"] != "enrolled" and next["status"] == "enrolled" -> "reactivated"
        true -> "updated"
      end

    %{
      enrollment_id: id,
      before: before,
      after: next,
      outcome: outcome,
      mechanism: mechanism,
      reason: next["status"],
      actor: actor_key(actor),
      inserted_at: DateTime.utc_now()
    }
  end

  @doc "Identifies an authenticated actor for a durable command."
  def actor_key(%Author{id: id}), do: %{"author" => id}
  def actor_key(%User{id: id}), do: %{"user" => id}
  def actor_key(%Oli.Auditing.Context{actor_type: :user, user_id: id}), do: %{"user" => id}
  def actor_key(%Oli.Auditing.Context{actor_type: :author, author_id: id}), do: %{"author" => id}

  def actor_key(%Oli.Auditing.Context{actor_type: :system, system_key: key}),
    do: %{"system" => key}

  def actor_key(nil), do: nil

  @doc "Resolves the verified account shared by a delivery user and a linked author."
  def principal(%{"user" => id}) do
    case Repo.one(from u in User, where: u.id == ^id, select: u.author_id) do
      nil -> %{"user" => id}
      author_id -> %{"author" => author_id}
    end
  end

  def principal(%{"author" => id}), do: %{"author" => id}

  @doc "Records verified linked accounts at request time for independent roster approval."
  def requester_key(actor) do
    key = actor_key(actor)

    case principal(key) do
      %{"author" => id} ->
        users =
          Repo.all(
            from u in User,
              where: u.author_id == ^id and not u.hidden and not u.is_preview,
              select: u.id
          )

        Map.merge(key, %{"linked_author_id" => id, "linked_user_ids" => users})

      _ ->
        key
    end
  end

  @doc "Checks both the request-time and current account links for the two reviewers."
  def independent_reviewer?(actor, requester) do
    key = actor_key(actor)
    current = principal(key)

    Map.take(requester, ["user", "author"]) != key and
      current != principal(requester) and
      (is_nil(requester["linked_author_id"]) or
         current != %{"author" => requester["linked_author_id"]}) and
      key["user"] not in (requester["linked_user_ids"] || [])
  end

  @doc "Returns the lifecycle and assigned-role facts included in a reconciliation or audit row."
  def facts(e) do
    %{
      "status" => to_string(e.status),
      "owner" => to_string(e.managed_by),
      "observation" => to_string(e.lms_membership_status),
      "roles" => Enum.sort(Enum.map(e.context_roles, & &1.id)),
      "override" => e.role_overridden
    }
  end
end
