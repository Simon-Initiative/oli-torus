defmodule Oli.Delivery.Attempts.Audited.AttemptDeletion do
  @moduledoc false
  # Deletion of a learner's latest assessment attempt for `Oli.Delivery.Attempts.Audited`.
  # Moved here from `Oli.Delivery.Attempts.Core.delete_resource_attempt/3` with its helpers
  # (`resolve_scoring_strategy_id`, `update_resource_access_after_delete`,
  # `update_resource_access_score`, `ensure_valid_grade`). The system admin check that lived
  # in the moved function still runs; the `resource_attempt_deleted` event, captured after
  # the commit through `Oli.Auditing.LegacyAdapter` before, is now recorded in the transaction.

  import Ecto.Query, only: [from: 2, select: 3]

  alias Oli.Accounts
  alias Oli.Accounts.Author
  alias Oli.Auditing.Context
  alias Oli.Delivery.Attempts.Audited.Support
  alias Oli.Delivery.Attempts.Core.{ActivityAttempt, ResourceAccess, ResourceAttempt}
  alias Oli.Delivery.Attempts.Scoring
  alias Oli.Delivery.CustomLogs.CustomActivityLog
  alias Oli.Delivery.Sections.Section
  alias Oli.Delivery.Settings
  alias Oli.Experiments.Schemas.AcceptedReward
  alias Oli.Repo
  alias Oli.Resources.Revision

  def delete(%Context{} = context, %Section{} = section, target, scoring_strategy_id) do
    %{user_id: user_id, resource_id: resource_id, attempt_guid: attempt_guid} = target

    with :ok <- authorize(context) do
      Support.transaction(fn ->
        with {:ok, access} <- Support.lock_access(section, user_id, resource_id),
             {:ok, attempt} <- fetch_attempt(access, attempt_guid),
             :ok <- latest(access, attempt) do
          scoring_strategy_id = resolve_scoring_strategy_id(attempt, access, scoring_strategy_id)
          attempt_count = count_attempts(access)

          delete_dependents(attempt)

          case Repo.delete(attempt) do
            {:ok, _} ->
              access =
                update_resource_access_after_delete(access, attempt_count, scoring_strategy_id)

              with :ok <- record(context, section, access, attempt) do
                {:ok, access}
              end

            {:error, changeset} ->
              {:error, changeset}
          end
        end
      end)
    end
  end

  # Only a system admin may delete an attempt
  defp authorize(%Context{actor_type: :author, author_id: author_id}) do
    case Accounts.is_system_admin?(Repo.get(Author, author_id)) do
      true -> :ok
      false -> {:error, :unauthorized}
    end
  end

  defp authorize(%Context{}), do: {:error, :unauthorized}

  # The attempt with `attempt_guid` of `access`, the learner and resource the caller shows
  defp fetch_attempt(access, attempt_guid) do
    from(ra in ResourceAttempt,
      where: ra.attempt_guid == ^attempt_guid and ra.resource_access_id == ^access.id,
      preload: [:revision]
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      attempt -> {:ok, attempt}
    end
  end

  defp latest(access, attempt) do
    latest =
      Repo.one(
        from(ra in ResourceAttempt,
          where: ra.resource_access_id == ^access.id,
          order_by: [desc: ra.attempt_number, desc: ra.id],
          limit: 1
        )
      )

    case latest.id == attempt.id do
      true -> :ok
      false -> {:error, :not_latest}
    end
  end

  defp count_attempts(access) do
    Repo.aggregate(
      from(ra in ResourceAttempt, where: ra.resource_access_id == ^access.id),
      :count,
      :id
    )
  end

  defp delete_dependents(attempt) do
    Repo.delete_all(
      from(log in CustomActivityLog,
        where:
          log.activity_attempt_id in subquery(
            from(aa in ActivityAttempt,
              where: aa.resource_attempt_id == ^attempt.id,
              select: aa.id
            )
          )
      )
    )

    Repo.delete_all(
      from(reward in AcceptedReward, where: reward.resource_attempt_id == ^attempt.id)
    )
  end

  defp resolve_scoring_strategy_id(_attempt, _access, scoring_strategy_id)
       when not is_nil(scoring_strategy_id),
       do: scoring_strategy_id

  defp resolve_scoring_strategy_id(attempt, access, nil),
    do: Settings.get_combined_settings(%{attempt | resource_access: access}).scoring_strategy_id

  defp update_resource_access_after_delete(resource_access, 1, _scoring_strategy_id),
    do: update_resource_access_score(resource_access, %{score: nil, out_of: nil})

  defp update_resource_access_after_delete(resource_access, _attempt_count, scoring_strategy_id) do
    graded_attempts =
      from(ra in ResourceAttempt,
        join: revision in Revision,
        on: revision.id == ra.revision_id,
        where:
          ra.resource_access_id == ^resource_access.id and
            ra.lifecycle_state == :evaluated and revision.graded == true,
        order_by: [desc: ra.attempt_number, desc: ra.id]
      )
      |> select([ra, _revision], %{
        score: ra.score,
        out_of: ra.out_of,
        date_evaluated: ra.date_evaluated
      })
      |> Repo.all()

    case graded_attempts do
      [] ->
        update_resource_access_score(resource_access, %{score: nil, out_of: nil})

      _ ->
        {score, out_of} =
          Scoring.calculate_score(scoring_strategy_id, graded_attempts) |> ensure_valid_grade()

        update_resource_access_score(resource_access, %{score: score, out_of: out_of})
    end
  end

  defp update_resource_access_score(resource_access, attrs) do
    case resource_access
         |> ResourceAccess.changeset(attrs)
         |> Repo.update() do
      {:ok, resource_access} -> resource_access
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp ensure_valid_grade({score, out_of}) do
    out_of = max(out_of, 1.0)
    {max(score, 0.0) |> min(out_of), out_of}
  end

  defp ensure_valid_grade(%{score: score, out_of: out_of}),
    do: ensure_valid_grade({score, out_of})

  defp record(context, section, access, attempt) do
    Support.record(context, %{
      event_type: :resource_attempt_deleted,
      entity: {:resource_attempt, attempt.attempt_guid, %{}},
      scope: Support.scope(section, access.resource_id),
      affected: {:user, access.user_id},
      event_key: "attempt:#{key_segment(attempt.attempt_guid)}:deleted",
      details: %{
        "attempt_guid" => attempt.attempt_guid,
        "attempt_number" => attempt.attempt_number,
        "resource_access_id" => access.id,
        "resource_id" => access.resource_id,
        "user_id" => access.user_id,
        "section_id" => access.section_id,
        "grade_sync_triggered" => false
      }
    })
  end

  # Event key segments only allow lowercase letters, digits, underscores, and hyphens
  defp key_segment(value),
    do: value |> to_string() |> String.downcase() |> String.replace(~r/[^a-z0-9_\-]/, "_")
end
