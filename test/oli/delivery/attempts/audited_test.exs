defmodule Oli.Delivery.Attempts.AuditedTest do
  use Oli.DataCase

  import Oli.Factory

  alias Oli.Auditing.Context
  alias Oli.Delivery.Attempts.Audited
  alias Oli.Delivery.Attempts.Core.{ActivityAttempt, PartAttempt, ResourceAccess, ResourceAttempt}
  alias Oli.Delivery.Attempts.ProgressMergePlan
  alias Oli.Delivery.Paywall.Payment
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Enrollment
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

  describe "merge_progress/3" do
    setup do
      section = insert(:section)
      true_user = insert(:user, name: "Ana")
      other_user = insert(:user, name: "Ana (second account)")

      %{
        section: section,
        true_user: true_user,
        other_user: other_user,
        target: insert(:enrollment, user: true_user, section: section),
        source: insert(:enrollment, user: other_user, section: section)
      }
    end

    test "merges the other account's pages and records them in one event", ctx do
      practice = insert(:resource)
      practice_access = access(ctx.other_user, ctx.section, practice)

      graded = insert(:resource)
      insert(:revision, resource: graded, graded: true)
      true_graded = access(ctx.true_user, ctx.section, graded, score: nil, out_of: nil)
      scored = access(ctx.other_user, ctx.section, graded, score: 9.0, out_of: 10.0)
      attempt = insert(:resource_attempt, resource_access: scored)

      kept = insert(:resource)
      true_kept = access(ctx.true_user, ctx.section, kept)
      other_kept = access(ctx.other_user, ctx.section, kept)

      assert {:ok, 2} = merge(ctx)

      assert Repo.get!(ResourceAccess, practice_access.id).user_id == ctx.true_user.id
      assert %{score: 9.0, out_of: 10.0} = Repo.get!(ResourceAccess, true_graded.id)
      assert Repo.get!(ResourceAttempt, attempt.id).resource_access_id == true_graded.id
      assert Repo.get!(ResourceAccess, true_kept.id).user_id == ctx.true_user.id
      assert Repo.get!(ResourceAccess, other_kept.id).user_id == ctx.other_user.id

      event =
        assert_audited(:learner_progress_merged,
          entity_type: :enrollment,
          entity_id: "#{ctx.target.id}"
        )

      assert event.section_id == ctx.section.id
      assert event.affected_user_id == ctx.true_user.id
      assert event.event_key == "enrollment:#{ctx.target.id}:progress_merged:#{ctx.source.id}"

      assert event.refs == [
               %{
                 "role" => "source",
                 "type" => "user",
                 "id" => ctx.other_user.id,
                 "label" => "Ana (second account)"
               }
             ]

      assert event.details == %{
               "source_enrollment_id" => ctx.source.id,
               "page_count" => 2,
               "pages" => %{
                 "#{practice.id}" => %{
                   "action" => "reassigned",
                   "resource_access_id" => practice_access.id,
                   "score" => nil,
                   "out_of" => nil
                 },
                 "#{graded.id}" => %{
                   "action" => "score_copied",
                   "from_access_id" => scored.id,
                   "to_access_id" => true_graded.id,
                   "score_before" => nil,
                   "score_after" => 9.0,
                   "out_of" => 10.0,
                   "attempts_moved" => 1
                 }
               }
             }
    end

    test "attempts stay when the true account already has some", ctx do
      graded = insert(:resource)
      insert(:revision, resource: graded, graded: true)
      true_graded = access(ctx.true_user, ctx.section, graded, score: nil, out_of: nil)
      insert(:resource_attempt, resource_access: true_graded)
      scored = access(ctx.other_user, ctx.section, graded, score: 9.0, out_of: 10.0)
      attempt = insert(:resource_attempt, resource_access: scored)

      assert {:ok, 1} = merge(ctx)

      assert Repo.get!(ResourceAttempt, attempt.id).resource_access_id == scored.id

      assert %{"attempts_moved" => 0} =
               assert_audited(:learner_progress_merged).details["pages"]["#{graded.id}"]
    end

    test "a merge that moves nothing records nothing", ctx do
      assert {:ok, 0} = merge(ctx)
      assert audit_events(:learner_progress_merged) == []
    end

    test "a page the true account opened after the preview is left untouched", ctx do
      page = insert(:resource)
      other_access = access(ctx.other_user, ctx.section, page)

      assert [{:reassign, id}] = ProgressMergePlan.plan(ctx.target, ctx.source)
      assert id == other_access.id

      access(ctx.true_user, ctx.section, page)

      assert {:ok, 0} = merge(ctx)
      assert Repo.get!(ResourceAccess, other_access.id).user_id == ctx.other_user.id
      assert audit_events(:learner_progress_merged) == []
    end

    test "the event lists at most 80 pages and counts them all", ctx do
      for _ <- 1..81, do: access(ctx.other_user, ctx.section, insert(:resource))

      assert {:ok, 81} = merge(ctx)

      %{details: details} = assert_audited(:learner_progress_merged)
      assert details["page_count"] == 81
      assert map_size(details["pages"]) == 80
      assert details["pages_truncated"] == true
    end

    test "80 of the largest page entries fit the details of the event" do
      pages =
        Map.new(1..80, fn index ->
          {"#{9_000_000_000 + index}",
           %{
             "action" => "score_copied",
             "from_access_id" => 9_000_000_000 + index,
             "to_access_id" => 9_100_000_000 + index,
             "score_before" => nil,
             "score_after" => 123.456789,
             "out_of" => 1000.0,
             "attempts_moved" => 999
           }}
        end)

      assert {:ok, _changeset} =
               Oli.Auditing.build(audit_context(), %{
                 event_type: :learner_progress_merged,
                 entity: {:enrollment, 9_000_000_000, %{}},
                 scope: %{section_id: 1},
                 affected: {:user, 1},
                 event_key: "enrollment:9000000000:progress_merged:9000000001",
                 refs: [%{role: :source, type: :user, id: 2, label: String.duplicate("a", 255)}],
                 details: %{
                   "source_enrollment_id" => 9_000_000_001,
                   "page_count" => 1_000,
                   "pages" => pages,
                   "pages_truncated" => true
                 }
               })
    end

    test "enrollments of different sections are not found and change nothing", ctx do
      page = insert(:resource)
      other_access = access(ctx.other_user, ctx.section, page)
      elsewhere = insert(:enrollment, user: insert(:user), section: insert(:section))

      assert {:error, :not_found} =
               Audited.merge_progress(audit_context(), elsewhere.id, ctx.source.id)

      assert {:error, :invalid_request} =
               Audited.merge_progress(audit_context(), ctx.target.id, ctx.target.id)

      assert Repo.get!(ResourceAccess, other_access.id).user_id == ctx.other_user.id
    end

    test "nothing is merged with an invalid context", ctx do
      page = insert(:resource)
      other_access = access(ctx.other_user, ctx.section, page)

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.merge_progress(
                 invalid_audit_context(audit_context()),
                 ctx.target.id,
                 ctx.source.id
               )

      assert Repo.get!(ResourceAccess, other_access.id).user_id == ctx.other_user.id
    end
  end

  describe "transfer_enrollment/5" do
    setup [:sections_with_same_publications]

    setup %{section_1: section_1, section_2: section_2, user_1: user_1, user_2: user_2} do
      {:ok, source} = Sections.enroll(user_1.id, section_1.id, learner())
      {:ok, target} = Sections.enroll(user_2.id, section_2.id, learner())

      source =
        source |> Ecto.Changeset.change(state: %{"visited" => true}) |> Repo.update!()

      %{source: source, target: target}
    end

    test "moves the progress and payment and records it once", ctx do
      moved = Repo.all(accesses_query(ctx.section_1.id, ctx.user_1.id))
      assert moved != []
      replaced = access(ctx.user_2, ctx.section_2, insert(:resource))
      deleted = Repo.all(accesses_query(ctx.section_2.id, ctx.user_2.id))
      payment = payment(ctx.source)

      assert {:ok, %Enrollment{}} = transfer(ctx, ctx.section_2, ctx.user_2)

      assert Repo.all(accesses_query(ctx.section_1.id, ctx.user_1.id)) == []

      assert ids(Repo.all(accesses_query(ctx.section_2.id, ctx.user_2.id))) == ids(moved)
      refute Repo.get(ResourceAccess, replaced.id)
      assert %{enrollment_id: target_id} = Repo.get!(Payment, payment.id)
      assert target_id == ctx.target.id
      assert Repo.get!(Enrollment, ctx.target.id).state == %{"visited" => true}

      event =
        assert_audited(:enrollment_transferred,
          entity_type: :enrollment,
          entity_id: "#{ctx.target.id}"
        )

      assert event.section_id == ctx.section_2.id
      assert event.affected_user_id == ctx.user_2.id

      assert event.details == %{
               "moved_count" => length(moved),
               "deleted_count" => length(deleted),
               "payment_moved" => true
             }

      assert [
               %{"role" => "source", "type" => "user", "id" => user_id},
               %{"role" => "source", "type" => "section", "id" => section_id}
             ] = event.refs

      assert {user_id, section_id} == {ctx.user_1.id, ctx.section_1.id}
    end

    test "payments stay when the target has already paid", ctx do
      payment = payment(ctx.source)
      payment(ctx.target)

      assert {:ok, _} = transfer(ctx, ctx.section_2, ctx.user_2)

      assert Repo.get!(Payment, payment.id).enrollment_id == ctx.source.id
      assert assert_audited(:enrollment_transferred).details["payment_moved"] == false
    end

    test "a redeemed code moves to the target enrollment and stays in its batch", ctx do
      batch = insert(:payment_code_batch)

      code =
        insert(:payment,
          section: ctx.section_1,
          enrollment: ctx.source,
          payment_code_batch: batch,
          code: 123_456_789,
          application_date: DateTime.utc_now()
        )

      assert {:ok, _} = transfer(ctx, ctx.section_2, ctx.user_2)

      moved = Repo.get!(Payment, code.id)

      assert {moved.enrollment_id, moved.section_id, moved.payment_code_batch_id} ==
               {ctx.target.id, ctx.section_2.id, batch.id}
    end

    test "locks both enrollments in id order, without blocking foreign-key checks", ctx do
      handler = "transfer-locks-#{System.unique_integer([:positive])}"

      :telemetry.attach(
        handler,
        [:oli, :repo, :query],
        fn _, _, %{query: query, params: params}, owner ->
          case self() == owner and query =~ " FOR " do
            true -> send(owner, {:locking_query, query, params})
            false -> :ok
          end
        end,
        self()
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      assert {:ok, _} = transfer(ctx, ctx.section_2, ctx.user_2)

      assert_received {:locking_query, lock, _params}
      refute_received {:locking_query, _, _}

      assert lock =~ ~s(FROM "enrollments")
      assert lock =~ ~r/ORDER BY \w+\."id" FOR NO KEY UPDATE OF \w+$/
    end

    test "a section the source may not transfer to is not found and changes nothing", ctx do
      other = insert(:section)
      {:ok, _} = Sections.enroll(ctx.user_2.id, other.id, learner())
      before = Repo.all(accesses_query(ctx.section_1.id, ctx.user_1.id))

      assert {:error, :not_found} = transfer(ctx, other, ctx.user_2)
      assert {:error, :not_found} = transfer(ctx, ctx.section_1, ctx.user_1)

      assert ids(Repo.all(accesses_query(ctx.section_1.id, ctx.user_1.id))) == ids(before)
      assert audit_events(:enrollment_transferred) == []
    end

    test "a learner not enrolled in the target section is not found", ctx do
      assert {:error, :not_found} = transfer(ctx, ctx.section_2, insert(:user))
      assert audit_events(:enrollment_transferred) == []
    end

    test "a suspended enrollment is not found and changes nothing", ctx do
      for enrollment <- [ctx.target, ctx.source] do
        enrollment |> Ecto.Changeset.change(status: :suspended) |> Repo.update!()
        assert_transfer_not_found(ctx)
        enrollment |> Ecto.Changeset.change(status: :enrolled) |> Repo.update!()
      end
    end

    test "a section that is not active is not found and changes nothing", ctx do
      for section <- [ctx.section_2, ctx.section_1] do
        section |> Ecto.Changeset.change(status: :archived) |> Repo.update!()
        assert_transfer_not_found(ctx)
        section |> Ecto.Changeset.change(status: :active) |> Repo.update!()
      end
    end

    test "nothing is transferred with an invalid context", ctx do
      replaced = access(ctx.user_2, ctx.section_2, insert(:resource))

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.transfer_enrollment(
                 invalid_audit_context(audit_context()),
                 ctx.section_1,
                 ctx.user_1.id,
                 ctx.section_2,
                 ctx.user_2.id
               )

      assert Repo.get(ResourceAccess, replaced.id)
    end
  end

  defp access(user, section, resource, attrs \\ []) do
    insert(:resource_access, [user: user, section: section, resource: resource] ++ attrs)
  end

  defp merge(ctx), do: Audited.merge_progress(audit_context(), ctx.target.id, ctx.source.id)

  defp transfer(ctx, target_section, target_user) do
    Audited.transfer_enrollment(
      audit_context(),
      ctx.section_1,
      ctx.user_1.id,
      target_section,
      target_user.id
    )
  end

  defp assert_transfer_not_found(ctx) do
    kept = access(ctx.user_2, ctx.section_2, insert(:resource))
    before = Repo.all(accesses_query(ctx.section_1.id, ctx.user_1.id))

    assert {:error, :not_found} = transfer(ctx, ctx.section_2, ctx.user_2)

    assert Repo.get(ResourceAccess, kept.id)
    assert ids(Repo.all(accesses_query(ctx.section_1.id, ctx.user_1.id))) == ids(before)
    assert audit_events(:enrollment_transferred) == []
  end

  defp learner, do: [Lti_1p3.Roles.ContextRoles.get_role(:context_learner)]

  defp accesses_query(section_id, user_id),
    do: from(a in ResourceAccess, where: a.section_id == ^section_id and a.user_id == ^user_id)

  defp ids(records), do: records |> Enum.map(& &1.id) |> Enum.sort()

  defp payment(enrollment) do
    {:ok, payment} =
      Oli.Delivery.Paywall.create_payment(%{
        generation_date: DateTime.utc_now(),
        amount: Money.new(50, "USD"),
        section_id: enrollment.section_id,
        enrollment_id: enrollment.id
      })

    payment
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
