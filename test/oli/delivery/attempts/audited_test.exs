defmodule Oli.Delivery.Attempts.AuditedTest do
  use Oli.DataCase

  import Oli.Factory

  alias Oli.Auditing.Context
  alias Oli.Delivery.Attempts.Audited
  alias Oli.Delivery.Attempts.Core.{ActivityAttempt, PartAttempt, ResourceAccess, ResourceAttempt}
  alias Oli.Delivery.CustomLogs.CustomActivityLog
  alias Oli.Repo
  alias Oli.Resources.ScoringStrategy

  describe "delete_attempt/4" do
    setup do
      admin_author =
        insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)

      user = insert(:user)
      section = insert(:section)
      resource = insert(:resource)

      revision =
        insert(:revision,
          resource: resource,
          graded: true,
          scoring_strategy_id: ScoringStrategy.get_id_by_type("average")
        )

      resource_access =
        insert(:resource_access,
          user: user,
          section: section,
          resource: resource,
          score: 4.0,
          out_of: 5.0
        )

      resource_attempt =
        insert(:resource_attempt,
          resource_access: resource_access,
          revision: revision,
          attempt_number: 1
        )

      activity_attempt =
        insert(:activity_attempt,
          resource_attempt: resource_attempt,
          resource: resource,
          revision: revision
        )

      part_attempt = insert(:part_attempt, activity_attempt: activity_attempt)

      %{
        admin_author: admin_author,
        section: section,
        user: user,
        resource_access: resource_access,
        revision: revision,
        resource_attempt: resource_attempt,
        activity_attempt: activity_attempt,
        part_attempt: part_attempt
      }
    end

    test "deletes the attempt hierarchy and clears the sole attempt score", ctx do
      assert {:ok, %ResourceAccess{score: nil, out_of: nil}} =
               delete(ctx, ctx.resource_attempt.attempt_guid, nil, ctx.admin_author)

      refute Repo.get(ResourceAttempt, ctx.resource_attempt.id)
      refute Repo.get(ActivityAttempt, ctx.activity_attempt.id)
      refute Repo.get(PartAttempt, ctx.part_attempt.id)

      assert %{score: nil, out_of: nil} = Repo.get!(ResourceAccess, ctx.resource_access.id)
    end

    test "rejects deletion from a non-system-admin actor", ctx do
      assert {:error, :unauthorized} =
               delete(ctx, ctx.resource_attempt.attempt_guid, nil, ctx.user)

      assert Repo.get(ResourceAttempt, ctx.resource_attempt.id)
    end

    test "returns not found for a missing attempt", ctx do
      assert {:error, :not_found} =
               delete(ctx, "missing-attempt-guid", nil, ctx.admin_author)
    end

    test "deletes custom activity logs associated with the attempt", ctx do
      log =
        %CustomActivityLog{}
        |> CustomActivityLog.changeset(%{
          resource_id: ctx.resource_access.resource_id,
          user_id: ctx.resource_access.user_id,
          section_id: ctx.resource_access.section_id,
          activity_attempt_id: ctx.activity_attempt.id,
          revision_id: ctx.revision.id,
          activity_type: "test",
          attempt_number: 1,
          action: "test",
          info: "test"
        })
        |> Repo.insert!()

      assert {:ok, _} =
               delete(ctx, ctx.resource_attempt.attempt_guid, nil, ctx.admin_author)

      refute Repo.get(CustomActivityLog, log.id)
    end

    test "recalculates the resource access score when the latest attempt is deleted", ctx do
      first_attempt =
        Repo.update!(
          ResourceAttempt.changeset(ctx.resource_attempt, %{
            lifecycle_state: :evaluated,
            score: 2.0,
            out_of: 5.0
          })
        )

      second_attempt =
        insert(:resource_attempt,
          resource_access: ctx.resource_access,
          revision: ctx.revision,
          attempt_number: 2,
          lifecycle_state: :evaluated,
          score: 4.0,
          out_of: 5.0
        )

      assert {:ok, %ResourceAccess{score: 2.0, out_of: 5.0}} =
               delete(ctx, second_attempt.attempt_guid, nil, ctx.admin_author)

      assert Repo.get(ResourceAttempt, first_attempt.id)
      refute Repo.get(ResourceAttempt, second_attempt.id)
      assert %{score: 2.0, out_of: 5.0} = Repo.get!(ResourceAccess, ctx.resource_access.id)
    end

    test "rejects deleting an intermediate attempt", ctx do
      first_attempt =
        Repo.update!(
          ResourceAttempt.changeset(ctx.resource_attempt, %{
            lifecycle_state: :evaluated,
            score: 1.0,
            out_of: 5.0
          })
        )

      intermediate_attempt =
        insert(:resource_attempt,
          resource_access: ctx.resource_access,
          revision: ctx.revision,
          attempt_number: 2,
          lifecycle_state: :evaluated,
          score: 2.5,
          out_of: 5.0
        )

      latest_attempt =
        insert(:resource_attempt,
          resource_access: ctx.resource_access,
          revision: ctx.revision,
          attempt_number: 3,
          lifecycle_state: :evaluated,
          score: 5.0,
          out_of: 5.0
        )

      assert {:error, :not_latest} =
               delete(ctx, intermediate_attempt.attempt_guid, nil, ctx.admin_author)

      assert Repo.get(ResourceAttempt, first_attempt.id)
      assert Repo.get(ResourceAttempt, intermediate_attempt.id)
      assert Repo.get(ResourceAttempt, latest_attempt.id)
    end

    test "recalculates average scoring from the remaining evaluated attempts", ctx do
      first_attempt =
        Repo.update!(
          ResourceAttempt.changeset(ctx.resource_attempt, %{
            lifecycle_state: :evaluated,
            score: 1.0,
            out_of: 5.0
          })
        )

      insert(:resource_attempt,
        resource_access: ctx.resource_access,
        revision: ctx.revision,
        attempt_number: 2,
        lifecycle_state: :evaluated,
        score: 2.5,
        out_of: 5.0
      )

      latest_attempt =
        insert(:resource_attempt,
          resource_access: ctx.resource_access,
          revision: ctx.revision,
          attempt_number: 3,
          lifecycle_state: :evaluated,
          score: 5.0,
          out_of: 5.0
        )

      assert {:ok, %ResourceAccess{score: 1.75, out_of: 5.0}} =
               delete(ctx, latest_attempt.attempt_guid, nil, ctx.admin_author)

      assert %{score: 1.75, out_of: 5.0} = Repo.get!(ResourceAccess, ctx.resource_access.id)
      assert Repo.get(ResourceAttempt, first_attempt.id)
    end

    test "recalculates most recent scoring from the remaining evaluated attempts", ctx do
      first_evaluated_at = ~U[2025-01-01 00:00:00Z]
      second_evaluated_at = ~U[2025-01-02 00:00:00Z]
      latest_evaluated_at = ~U[2025-01-03 00:00:00Z]

      Repo.update!(
        ResourceAttempt.changeset(ctx.resource_attempt, %{
          lifecycle_state: :evaluated,
          score: 1.0,
          out_of: 5.0,
          date_evaluated: first_evaluated_at
        })
      )

      insert(:resource_attempt,
        resource_access: ctx.resource_access,
        revision: ctx.revision,
        attempt_number: 2,
        lifecycle_state: :evaluated,
        score: 2.5,
        out_of: 5.0,
        date_evaluated: second_evaluated_at
      )

      latest_attempt =
        insert(:resource_attempt,
          resource_access: ctx.resource_access,
          revision: ctx.revision,
          attempt_number: 3,
          lifecycle_state: :evaluated,
          score: 5.0,
          out_of: 5.0,
          date_evaluated: latest_evaluated_at
        )

      most_recent_strategy_id = ScoringStrategy.get_id_by_type("most_recent")

      assert {:ok, %ResourceAccess{score: 2.5, out_of: 5.0}} =
               delete(ctx, latest_attempt.attempt_guid, most_recent_strategy_id, ctx.admin_author)
    end

    test "records the deletion for the admin, with the learner as the affected user", ctx do
      assert {:ok, _} = delete(ctx, ctx.resource_attempt.attempt_guid, nil, ctx.admin_author)

      event =
        assert_audited(:resource_attempt_deleted,
          section_id: ctx.section.id,
          resource_id: ctx.resource_access.resource_id,
          entity_id: ctx.resource_attempt.attempt_guid,
          affected_user_id: ctx.user.id,
          actor: ctx.admin_author,
          source: :ui
        )

      assert event.details["attempt_number"] == 1
      assert event.details["resource_access_id"] == ctx.resource_access.id
    end

    test "an attempt of another learner, resource, or section is not found", ctx do
      other_access = insert(:resource_access, section: ctx.section)
      other_attempt = insert(:resource_attempt, resource_access: other_access)
      context = Context.for_actor(ctx.admin_author, source: :ui)

      target = %{
        user_id: ctx.user.id,
        resource_id: ctx.resource_access.resource_id,
        attempt_guid: other_attempt.attempt_guid
      }

      assert {:error, :not_found} = Audited.delete_attempt(context, ctx.section, target)

      assert {:error, :not_found} =
               Audited.delete_attempt(context, insert(:section), %{
                 target
                 | attempt_guid: ctx.resource_attempt.attempt_guid
               })

      assert Repo.get(ResourceAttempt, other_attempt.id)
      assert Repo.get(ResourceAttempt, ctx.resource_attempt.id)
      assert audit_events(:resource_attempt_deleted, section_id: ctx.section.id) == []
    end

    test "nothing is deleted when the event cannot be recorded", ctx do
      reject_audit_inserts()

      assert {:error, %Oli.Auditing.Error{code: :insert_failed}} =
               capture_log_result(fn ->
                 delete(ctx, ctx.resource_attempt.attempt_guid, nil, ctx.admin_author)
               end)

      assert Repo.get(ResourceAttempt, ctx.resource_attempt.id)
      assert %{score: 4.0} = Repo.get!(ResourceAccess, ctx.resource_access.id)
    end

    test "nothing is deleted with an invalid context", ctx do
      context = invalid_audit_context(Context.for_actor(ctx.admin_author, source: :ui))

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.delete_attempt(context, ctx.section, %{
                 user_id: ctx.user.id,
                 resource_id: ctx.resource_access.resource_id,
                 attempt_guid: ctx.resource_attempt.attempt_guid
               })

      assert Repo.get(ResourceAttempt, ctx.resource_attempt.id)
    end
  end

  defp delete(ctx, attempt_guid, scoring_strategy_id, actor) do
    Audited.delete_attempt(
      Context.for_actor(actor, source: :ui),
      ctx.section,
      %{
        user_id: ctx.user.id,
        resource_id: ctx.resource_access.resource_id,
        attempt_guid: attempt_guid
      },
      scoring_strategy_id
    )
  end

  defp capture_log_result(fun) do
    {result, _log} = ExUnit.CaptureLog.with_log(fun)
    result
  end
end
