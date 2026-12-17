defmodule Oli.Delivery.RosterSyncTest do
  use OliWeb.ConnCase
  import Ecto.Query
  alias Oli.Repo
  import Oli.Factory
  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.{SystemRole, User}
  alias Oli.Delivery.{RosterSync, Sections}
  alias Oli.Delivery.RosterSync.{Maintenance, Run, Worker}
  alias Oli.Delivery.Sections.{Enrollment, RoleDesignation}

  @url "https://lms.example.edu/course/roster"
  @learner ContextRoles.get_role(:context_learner)
  @instructor ContextRoles.get_role(:context_instructor)

  import Oli.Test.RosterSyncLMS, only: [page: 2, page: 3]

  setup do
    section =
      insert(:section, type: :enrollable, nrps_enabled: true, nrps_context_memberships_url: @url)

    :ok = Oli.Test.RosterSyncLMS.configure(section)
    %{section: section, admin: insert(:author, system_role_id: SystemRole.role_id().system_admin)}
  end

  defp signed_launch(section, subject) do
    registration = section.lti_1p3_deployment.registration
    jwk = jwk_fixture()
    {_, public} = jwk.pem |> JOSE.JWK.from_pem() |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()

    public =
      Map.merge(public, %{"kid" => jwk.kid, "alg" => jwk.alg, "use" => "sig", "typ" => jwk.typ})

    Oli.Lti.KeysetCache.put_keyset(registration.key_set_url, [public], 3600)

    claims =
      Oli.Lti.TestHelpers.all_default_claims()
      |> Map.drop(["iss", "aud"])
      |> Map.put("sub", subject)
      |> Map.put(
        "https://purl.imsglobal.org/spec/lti/claim/deployment_id",
        section.lti_1p3_deployment.deployment_id
      )
      |> Map.put("https://purl.imsglobal.org/spec/lti/claim/roles", [@learner.uri])
      |> put_in(["https://purl.imsglobal.org/spec/lti/claim/context", "id"], section.context_id)
      |> put_in(
        [
          "https://purl.imsglobal.org/spec/lti-nrps/claim/namesroleservice",
          "context_memberships_url"
        ],
        @url
      )

    {:ok, claims} =
      Joken.generate_claims(
        Joken.Config.default_claims(iss: registration.issuer, aud: registration.client_id),
        claims
      )

    signer = Joken.Signer.create("RS256", %{"pem" => jwk.pem}, %{"kid" => jwk.kid})
    {:ok, token, _} = Joken.encode_and_sign(claims, signer)
    state = UUID.uuid4()
    conn = build_conn() |> Plug.Test.init_test_session(state: state)
    post(conn, Routes.lti_path(conn, :launch, %{state: state, id_token: token}))
  end

  defp member(id, role \\ @learner), do: %{"user_id" => id, "roles" => [role.uri]}

  defp job(run, step, ref \\ nil) do
    Worker.perform(%Oban.Job{
      args: %{
        "id" => run.id,
        "section_id" => run.section_id,
        "step" => step,
        "ref" => ref,
        "generation" => Repo.get!(Run, run.id).job_generation
      },
      attempt: 1,
      max_attempts: 4
    })
  end

  defp preview(actor, section) do
    {:ok, run} = RosterSync.request(actor, section.id)
    assert {:ok, %{id: id}} = RosterSync.request(actor, section.id)
    assert id == run.id
    assert :ok = job(run, "retrieve")
    {:ok, view} = RosterSync.get_run(actor, section.id, run.id)
    view
  end

  defp apply_preview(actor, section, run) do
    approval = %{run_id: run.id, preview_ref: run.preview_ref}
    assert {:ok, _} = RosterSync.confirm(actor, section.id, approval)
    assert :ok = job(run, "apply", run.preview_ref)
    assert {:ok, %{status: :completed}} = RosterSync.confirm(actor, section.id, approval)
    assert :ok = job(run, "apply", run.preview_ref)
  end

  test "Moodle's short membership roles assign and update course roles", %{
    section: s,
    admin: admin
  } do
    instructor = %{
      "user_id" => "teacher",
      "roles" => ["Instructor", "http://purl.imsglobal.org/vocab/lis/v2/person#Administrator"]
    }

    learner = %{"user_id" => "student", "roles" => ["Learner", @learner.uri]}
    Process.put(:lms_pages, %{@url => page(s, [instructor, learner])})

    initial = preview(admin, s)
    assert initial.counts["active_lms_instructors"] == 1
    assert initial.counts["unmapped"] == 0
    apply_preview(admin, s, initial)

    assert Repo.get_by!(Oli.Auditing.LogEvent,
             event_type: :roster_sync_applied,
             section_id: s.id,
             author_id: admin.id,
             source: :job
           ).details["run_id"] == initial.id

    refute Repo.exists?(from p in "roster_sync_preview_rows", where: p.run_id == ^initial.id)

    teacher = Repo.get_by!(User, sub: "teacher", lti_institution_id: s.institution_id)
    student = Repo.get_by!(User, sub: "student", lti_institution_id: s.institution_id)
    assert [%{id: id}] = Lti_1p3.Roles.Lti_1p3_User.get_context_roles(teacher, s.slug)
    assert id == @instructor.id
    assert [%{id: id}] = Lti_1p3.Roles.Lti_1p3_User.get_context_roles(student, s.slug)
    assert id == @learner.id

    Process.put(:lms_pages, %{
      @url => page(s, [instructor, %{learner | "roles" => ["Instructor"]}])
    })

    updated = preview(admin, s)
    assert updated.counts["role_changes"] == 1
    assert updated.counts["active_lms_instructors"] == 2
    apply_preview(admin, s, updated)

    assert [%{id: id}] = Lti_1p3.Roles.Lti_1p3_User.get_context_roles(student, s.slug)
    assert id == @instructor.id
  end

  test "complete roster, add/drop, idempotent replay and launch reactivation", %{
    section: s,
    admin: admin
  } do
    first = Enum.map(~w(A B C D E), &member/1)

    Process.put(:lms_pages, %{
      @url => page(s, Enum.take(first, 2), [{"link", "<?page=2>; rel=\"next\""}]),
      (@url <> "?page=2") => page(s, Enum.drop(first, 2))
    })

    initial = preview(admin, s)
    assert initial.status == :awaiting_confirmation
    assert initial.pages == 2
    assert initial.counts["new"] == 5
    refute Repo.exists?(from e in Enrollment, where: e.section_id == ^s.id)
    refute Repo.exists?(from u in User, where: u.sub == "A")

    assert {:ok, [%{id: 1, outcome: "new", cursor: cursor}]} =
             RosterSync.list_changes(admin, s.id, initial.id, limit: 1)

    assert {:ok, [%{id: 2, previous_cursor: previous}]} =
             RosterSync.list_changes(admin, s.id, initial.id, limit: 1, cursor: cursor)

    assert {:ok, [%{id: 1}]} =
             RosterSync.list_changes(admin, s.id, initial.id, limit: 1, cursor: previous)

    assert {:error, :invalid_page} = RosterSync.list_runs(admin, s.id, cursor: cursor)
    apply_preview(admin, s, initial)

    user = Repo.get_by!(User, sub: "E", lti_institution_id: s.institution_id)
    enrollment = Sections.get_enrollment(s.slug, user.id)
    access = insert(:resource_access, user: user, section: s, score: 0.5, progress: 0.75)
    attempt = insert(:resource_attempt, resource_access: access)
    activity = insert(:activity_attempt, resource_attempt: attempt)
    assert {:ok, _} = RoleDesignation.change_role(admin, s.id, user.id, @instructor.id)
    # Keep an independent instructor in this section so that withdrawing E is safe.
    local = insert(:user)
    Sections.enroll(local.id, s.id, [@instructor])
    Process.put(:lms_pages, %{@url => page(s, Enum.map(~w(A B C D F), &member/1))})
    run = preview(admin, s)
    assert run.counts["unenrolled"] == 1
    assert run.counts["new"] == 1
    assert {:ok, [%{id: latest, cursor: next}]} = RosterSync.list_runs(admin, s.id, limit: 1)
    assert latest == run.id

    assert {:ok, [%{id: previous_id, previous_cursor: back}]} =
             RosterSync.list_runs(admin, s.id, limit: 1, cursor: next)

    assert previous_id == initial.id
    assert {:ok, [%{id: ^latest}]} = RosterSync.list_runs(admin, s.id, limit: 1, cursor: back)
    apply_preview(admin, s, run)
    assert %{status: :unenrolled, role_overridden: true} = Repo.reload!(enrollment)
    refute Sections.lms_grade_eligible?(s.id, user.id)
    refute Sections.is_enrolled?(user.id, s.slug)

    assert {:error, :not_enrolled} =
             Oli.Delivery.Attempts.PageLifecycle.visit(nil, s.slug, nil, user, nil, nil)

    assert {:ok, :not_synced} =
             Oli.Grading.send_score_to_lms(
               %{s | grade_passback_enabled: true},
               user,
               access,
               fn ->
                 flunk(
                   "withdrawing a learner must suppress passback before requesting credentials"
                 )
               end
             )

    assert {:error, :ineligible_enrollment} =
             Oli.Delivery.Attempts.PageLifecycle.GradeUpdateWorker.create(
               s.id,
               access.id,
               :inline
             )

    assert [] == Lti_1p3.Roles.Lti_1p3_User.get_context_roles(user, s.slug)

    assert Enum.any?(
             Sections.enrolled_students(s.slug, [:context_instructor], :unenrolled),
             &(&1.id == user.id)
           )

    assert {:ok, rows} = RosterSync.list_changes(admin, s.id, run.id, [])
    assert Enum.sort(Enum.map(rows, & &1.outcome)) == ["new", "unenrolled"]
    assert %{status: :completed, counts: %{"unchanged" => 7}} = preview(admin, s)

    f = Repo.get_by!(User, sub: "F", lti_institution_id: s.institution_id)
    first_enrollment = Sections.get_enrollment(s.slug, f.id)
    assert redirected_to(signed_launch(s, "F")) == "/sections/#{s.slug}"
    assert Sections.get_enrollment(s.slug, f.id).id == first_enrollment.id

    for _ <- 1..2 do
      assert redirected_to(signed_launch(s, "E")) == "/sections/#{s.slug}/manage"
      restored = Repo.reload!(enrollment) |> Repo.preload(:context_roles)
      assert restored.status == :enrolled
      assert Enum.map(restored.context_roles, & &1.id) == [@instructor.id]
    end

    assert %{score: 0.5, progress: 0.75} = Repo.reload!(access)
    assert Repo.reload!(attempt).resource_access_id == access.id
    assert Repo.reload!(activity).resource_attempt_id == attempt.id

    assert Repo.aggregate(
             from(t in "enrollment_transitions",
               where: t.enrollment_id == ^enrollment.id and t.mechanism == "lti_launch"
             ),
             :count
           ) == 1
  end

  test "empty roster with withdrawals requires a separate administrator", %{
    section: s,
    admin: admin
  } do
    Process.put(:lms_pages, %{@url => page(s, [member("only-student")])})
    apply_preview(admin, s, preview(admin, s))
    Process.put(:lms_pages, %{@url => page(s, [])})
    run = preview(admin, s)
    assert run.reason == "empty_roster"

    assert {:error, :independent_admin_required} =
             RosterSync.confirm(admin, s.id, %{run_id: run.id, preview_ref: run.preview_ref})

    second = insert(:author, system_role_id: SystemRole.role_id().system_admin)
    apply_preview(second, s, run)
    assert %{active: 0, unenrolled: 1} = elem(RosterSync.summary(second, s.id), 1)
  end

  test "linked accounts cannot provide independent approval", %{section: s, admin: admin} do
    linked = insert(:user, author: admin)
    {:ok, _} = Sections.enroll(linked.id, s.id, [@instructor])
    Process.put(:lms_pages, %{@url => page(s, [member("withdraw-me")])})
    apply_preview(admin, s, preview(admin, s))
    Process.put(:lms_pages, %{@url => page(s, [])})
    run = preview(linked, s)
    assert run.reason == "empty_roster"

    assert {:error, :independent_admin_required} =
             RosterSync.confirm(admin, s.id, %{run_id: run.id, preview_ref: run.preview_ref})

    {:ok, _} = linked |> Ecto.Changeset.change(author_id: nil) |> Repo.update()

    assert {:error, :independent_admin_required} =
             RosterSync.confirm(admin, s.id, %{run_id: run.id, preview_ref: run.preview_ref})
  end

  test "locking the approver stops a queued apply", %{section: s, admin: admin} do
    Process.put(:lms_pages, %{@url => page(s, [member("locked-review")])})
    run = preview(admin, s)
    reviewer = insert(:author, system_role_id: SystemRole.role_id().system_admin)
    {:ok, _} = RosterSync.confirm(reviewer, s.id, %{run_id: run.id, preview_ref: run.preview_ref})

    {:ok, _} =
      reviewer
      |> Ecto.Changeset.change(locked_at: DateTime.utc_now() |> DateTime.truncate(:second))
      |> Repo.update()

    assert {:error, :unauthorized} = RosterSync.get_run(reviewer, s.id, run.id)
    assert :ok = job(run, "apply", run.preview_ref)

    assert {:ok, %{status: :failed, reason: "unauthorized", committed_changes: 0}} =
             RosterSync.get_run(admin, s.id, run.id)
  end

  test "a new identity from another section invalidates a displayed preview and can be refreshed",
       %{section: s, admin: admin} do
    Process.put(:lms_pages, %{@url => page(s, [member("cross-course")])})
    run = preview(admin, s)

    user =
      insert(:user,
        sub: "cross-course",
        independent_learner: false,
        lti_institution_id: s.institution_id
      )

    Repo.insert!(%Oli.Lti.LmsIdentity{
      user_id: user.id,
      registration_id: s.lti_1p3_deployment.registration.id,
      subject: user.sub
    })

    assert {:error, :stale_preview} =
             RosterSync.list_changes(admin, s.id, run.id, preview_ref: run.preview_ref)

    assert {:ok, %{can_refresh?: true, can_confirm?: false}} =
             RosterSync.get_run(admin, s.id, run.id)

    assert {:ok, %{status: :queued}} =
             RosterSync.refresh_preview(admin, s.id, %{
               run_id: run.id,
               preview_ref: run.preview_ref
             })

    assert :ok = job(run, "retrieve")
    assert {:ok, [%{user_id: resolved}]} = RosterSync.list_changes(admin, s.id, run.id)
    assert resolved == user.id
  end

  test "rejects unsafe or incomplete rosters, including a broken next link", %{
    section: s,
    admin: admin
  } do
    cases = [
      {page(s, [member("dup"), member("dup", @instructor)]), "conflicting_member"},
      {page(s, [Map.put(member("x"), "status", "Deleted")]), "invalid_member"},
      {page(s, [], [{"link", "<?page=1>; rel=prev"}]), "invalid_pagination"},
      {page(s, [], [{"link", "<?page=3>; rel=last"}]), "invalid_pagination"},
      {page(s, [], [{"link", "<?role=Learner>; rel=next"}]), "invalid_pagination"},
      {page(s, [], [{"link", "<https://other.example.edu/roster>; rel=next"}]),
       "invalid_pagination"},
      {page(s, [], [{"link", "<#{@url}>; rel=next"}]), "invalid_roster"},
      {page(%{s | context_id: "other"}, []), "invalid_roster"}
    ]

    for {response, reason} <- cases do
      Process.put(:lms_pages, %{@url => response})
      assert %{status: :failed, reason: ^reason} = preview(admin, s)
    end

    refute Repo.exists?(from e in Enrollment, where: e.section_id == ^s.id)
  end

  test "retries rate limits from page one and a failed apply rolls back", %{
    section: s,
    admin: admin
  } do
    Process.put(:lms_pages, %{@url => {:ok, 429, [{"retry-after", "5"}], ""}})
    {:ok, run} = RosterSync.request(admin, s.id)
    assert {:snooze, 5} = job(run, "retrieve")
    Process.put(:lms_pages, %{@url => page(s, [member("a"), member("b")])})
    assert :ok = job(run, "retrieve")
    {:ok, view} = RosterSync.get_run(admin, s.id, run.id)
    {:ok, _} = RosterSync.confirm(admin, s.id, %{run_id: run.id, preview_ref: view.preview_ref})
    # Inject a database failure after users and enrollments would have been written.
    Repo.query!(
      "ALTER TABLE enrollment_transitions ADD CONSTRAINT test_block_nrps CHECK (mechanism <> 'nrps')"
    )

    assert :ok = job(run, "apply", view.preview_ref)

    assert {:ok, %{status: :failed, reason: "database_failure"}} =
             RosterSync.get_run(admin, s.id, run.id)

    refute Repo.exists?(
             from u in User,
               where: u.sub in ["a", "b"] and u.lti_institution_id == ^s.institution_id
           )

    Repo.query!("ALTER TABLE enrollment_transitions DROP CONSTRAINT test_block_nrps")
    assert :ok = job(run, "apply", view.preview_ref)
    assert {:ok, %{status: :failed}} = RosterSync.get_run(admin, s.id, run.id)
    apply_preview(admin, s, preview(admin, s))
  end

  test "invalid second page fails without applying a valid first page", %{
    section: s,
    admin: admin
  } do
    Process.put(:lms_pages, %{
      @url => page(s, [member("abc")], [{"link", "<?page=2>; rel=next"}]),
      (@url <> "?page=2") => page(s, [%{"roles" => []}])
    })

    run = preview(admin, s)
    assert run.status == :failed and run.reason == "invalid_member"
    refute Repo.exists?(from u in User, where: u.sub == "abc")
    assert {:ok, []} = RosterSync.list_changes(admin, s.id, run.id, [])
  end

  test "an intervening manual change invalidates approval, and reads are section scoped", %{
    section: s,
    admin: admin
  } do
    local = insert(:user)
    Sections.enroll(local.id, s.id, [@learner])
    Process.put(:lms_pages, %{@url => page(s, [member("new")])})
    run = preview(admin, s)
    assert {:ok, _} = RoleDesignation.change_role(admin, s.id, local.id, @instructor.id)

    assert {:error, :stale_preview} =
             RosterSync.confirm(admin, s.id, %{run_id: run.id, preview_ref: run.preview_ref})

    refute Repo.exists?(from u in User, where: u.sub == "new")
    assert {:error, :unauthorized} = RosterSync.get_run(insert(:user), s.id, run.id)

    assert {:error, :not_found} =
             RosterSync.get_run(admin, insert(:section, type: :enrollable).id, run.id)
  end

  test "refreshing a stale preview queues one retrieval and requires a new approval", %{
    section: s,
    admin: admin
  } do
    instructor = insert(:user, name: "Course Instructor")
    {:ok, _} = Sections.enroll(instructor.id, s.id, [@instructor])
    Process.put(:lms_pages, %{@url => page(s, [member("refresh-student")])})
    run = preview(instructor, s)
    old = %{run_id: run.id, preview_ref: run.preview_ref}
    assert {:error, :not_stale} = RosterSync.refresh_preview(admin, s.id, old)
    {:ok, _} = Sections.enroll(insert(:user).id, s.id, [@learner])

    assert {:ok, %{can_refresh?: true, can_confirm?: false}} =
             RosterSync.get_run(admin, s.id, run.id)

    assert {:error, :unauthorized} = RosterSync.refresh_preview(insert(:user), s.id, old)

    assert {:ok, %{status: :queued, approver: nil, pages: 0, retrieved: 0, retry_at: nil}} =
             RosterSync.refresh_preview(instructor, s.id, old)

    assert {:error, :stale_preview} = RosterSync.refresh_preview(admin, s.id, old)
    assert :ok = job(run, "retrieve")
    {:ok, fresh} = RosterSync.get_run(admin, s.id, run.id)
    refute fresh.preview_ref == old.preview_ref
    assert {:error, :stale_preview} = RosterSync.confirm(admin, s.id, old)

    assert {:ok, _} =
             RosterSync.confirm(admin, s.id, %{run_id: run.id, preview_ref: fresh.preview_ref})

    assert {:ok, [entry]} = RosterSync.list_runs(admin, s.id)
    assert entry.requester_label == "Course Instructor"
    assert entry.approver == %{"author" => admin.id}
    assert entry.approver_label == admin.name

    assert {:ok, %{open: %{requester_label: "Course Instructor"}}} =
             RosterSync.summary(admin, s.id)
  end

  test "a reviewed snapshot cannot apply after the reviewer's permissions are revoked", %{
    section: s,
    admin: admin
  } do
    instructor = insert(:user)
    {:ok, _} = Sections.enroll(instructor.id, s.id, [@instructor])
    Process.put(:lms_pages, %{@url => page(s, [member("new")])})
    run = preview(admin, s)

    {:ok, _} =
      RosterSync.confirm(instructor, s.id, %{run_id: run.id, preview_ref: run.preview_ref})

    {:ok, _} = RoleDesignation.change_role(admin, s.id, instructor.id, @learner.id)
    assert :ok = job(run, "apply", run.preview_ref)

    assert {:ok, %{status: :failed, reason: "unauthorized"}} =
             RosterSync.get_run(admin, s.id, run.id)

    refute Repo.exists?(
             from u in User, where: u.sub == "new" and u.lti_institution_id == ^s.institution_id
           )
  end

  test "history survives a missing endpoint and a verified scope cannot adopt another course", %{
    section: s,
    admin: admin
  } do
    Process.put(:lms_pages, %{@url => page(s, [member("original")])})
    run = preview(admin, s)
    apply_preview(admin, s, run)
    {:ok, _} = Sections.sync_lti_services(s, %{nrps_enabled: false})

    assert {:ok, %{capability: {:error, :unavailable}, latest_success: %{id: id}}} =
             RosterSync.summary(admin, s.id)

    assert id == run.id

    {:ok, _} =
      Oli.TestHelpers.put_section_fields(Repo.reload!(s), %{
        nrps_enabled: true,
        context_id: "rebound"
      })

    policies = Application.fetch_env!(:oli, :roster_sync_scopes)

    Application.put_env(
      :oli,
      :roster_sync_scopes,
      put_in(policies, [to_string(s.id), "context_id"], "rebound")
    )

    assert {:error, :scope_changed} = RosterSync.request(admin, s.id)
    assert {:ok, [_]} = RosterSync.list_runs(admin, s.id)
  end

  test "expired staging is purged and a stranded retrieval is requeued", %{
    section: s,
    admin: admin
  } do
    Process.put(:lms_pages, %{@url => page(s, [member("pending")])})
    run = preview(admin, s)
    expired = DateTime.add(DateTime.utc_now(), -1)
    query = from r in Run, where: r.id == ^run.id
    Repo.update_all(query, set: [expires_at: expired])
    assert :ok = Maintenance.perform(%{})

    assert {:ok, %{status: :failed, reason: "preview_expired"}} =
             RosterSync.get_run(admin, s.id, run.id)

    refute Repo.exists?(from m in "roster_sync_members", where: m.run_id == ^run.id)
    {:ok, next} = RosterSync.request(admin, s.id)
    [original_job] = Oban.Testing.all_enqueued(Repo, worker: Worker, args: %{id: next.id})
    old = DateTime.add(DateTime.utc_now(), -650)

    Repo.update_all(from(r in Run, where: r.id == ^next.id),
      set: [status: :running, attempt: 1, updated_at: old]
    )

    assert :ok = Worker.perform(original_job)
    assert %{status: :running, attempt: 1} = Repo.reload!(next)

    assert :ok = Maintenance.perform(%{})
    assert :ok = Worker.perform(original_job)
    assert %{status: :queued, attempt: 1, job_generation: 1} = Repo.reload!(next)

    [replacement] =
      Oban.Testing.all_enqueued(Repo, worker: Worker, args: %{id: next.id, generation: 1})

    assert :ok = Worker.perform(%{replacement | attempt: 1})

    assert {:ok, %{attempt: 2, status: :awaiting_confirmation}} =
             RosterSync.get_run(admin, s.id, next.id)
  end

  test "backfill can resume and leaves ambiguous legacy LMS enrollments protected", %{
    section: lti
  } do
    direct = insert(:section, open_and_free: true)
    independent = insert(:user, independent_learner: true)
    dd = insert(:enrollment, section: direct, user: independent, managed_by: :unclassified)
    ambiguous = insert(:enrollment, section: lti, managed_by: :unclassified)
    assert {:ok, last} = Oli.Delivery.Enrollments.backfill_local_ownership(dd.id - 1, 1)
    assert last == dd.id
    assert :done = Oli.Delivery.Enrollments.backfill_local_ownership(last, 1)
    assert Repo.reload!(dd).managed_by == :torus
    assert Repo.reload!(ambiguous).managed_by == :unclassified
  end

  test "only effective instructors and scoped administrators can request, inspect or approve", %{
    section: s,
    admin: admin
  } do
    {:ok, s} = Sections.update_section_details(s, %{"uses_facilitator" => true}, admin)
    actor = insert(:user)

    for roles <- [
          [@learner],
          [ContextRoles.get_role(:context_content_developer)],
          [@instructor, ContextRoles.get_role(:context_mentor)]
        ] do
      {:ok, _} = Sections.enroll(actor.id, s.id, roles)
      assert {:error, :unauthorized} = RosterSync.request(actor, s.id)
      assert {:error, :unauthorized} = RosterSync.list_runs(actor, s.id)
    end

    other = insert(:user, lti_institution_id: insert(:institution).id, independent_learner: false)

    {:ok, other} =
      Oli.TestHelpers.put_platform_roles_fixture(other, [
        Lti_1p3.Roles.PlatformRoles.get_role(:institution_administrator)
      ])

    assert {:error, :unauthorized} = RosterSync.subscribe(other, s.id)
    {:ok, _} = Sections.enroll(actor.id, s.id, [@instructor])
    assert {:ok, %{can_request?: true, capability: :ok}} = RosterSync.summary(actor, s.id)
    Process.put(:lms_pages, %{@url => page(s, [member("new-student")])})
    run = preview(actor, s)

    assert {:error, :unauthorized} =
             RosterSync.confirm(other, s.id, %{run_id: run.id, preview_ref: run.preview_ref})

    assert {:error, :unauthorized} = RosterSync.get_run(other, s.id, run.id)
    apply_preview(actor, s, run)
  end

  test "a legacy mode value does not prevent approval of a verified roster", %{
    section: s,
    admin: admin
  } do
    policies = Application.fetch_env!(:oli, :roster_sync_scopes)

    Application.put_env(
      :oli,
      :roster_sync_scopes,
      put_in(policies, [to_string(s.id), "mode"], "preview")
    )

    Process.put(:lms_pages, %{@url => page(s, [member("new-student")])})
    run = preview(admin, s)
    assert run.can_confirm?
    apply_preview(admin, s, run)
  end

  test "Oban drains a shared run after its requester exits and publishes its committed result", %{
    section: s,
    admin: actor
  } do
    assert :ok = RosterSync.subscribe(actor, s.id)
    {:ok, run} = Task.async(fn -> RosterSync.request(actor, s.id) end) |> Task.await()
    section_id = s.id
    run_id = run.id
    assert_receive {:roster_sync_updated, ^section_id, ^run_id}
    Process.put(:lms_pages, %{@url => page(s, [member("new"), member("new")])})
    assert %{success: 1} = Oban.drain_queue(queue: :roster_sync)

    assert {:ok, %{status: :awaiting_confirmation, counts: %{"duplicates" => 1}} = preview} =
             RosterSync.get_run(actor, s.id, run.id)

    assert {:ok, _} =
             RosterSync.confirm(actor, s.id, %{run_id: run.id, preview_ref: preview.preview_ref})

    assert %{success: 1} = Oban.drain_queue(queue: :roster_sync)
    assert {:ok, %{latest_success: %{committed_changes: 1}}} = RosterSync.summary(actor, s.id)
  end

  test "conflicting registration evidence blocks identity reuse and every roster write", %{
    section: s,
    admin: actor
  } do
    candidate =
      insert(:user,
        independent_learner: false,
        sub: "ambiguous",
        lti_institution_id: s.institution_id
      )

    other = insert(:lti_registration)

    Repo.insert!(%Oli.Lti.LmsIdentity{
      user_id: candidate.id,
      registration_id: other.id,
      subject: candidate.sub
    })

    Process.put(:lms_pages, %{@url => page(s, [member("ambiguous"), member("new")])})

    assert %{status: :failed, reason: "ambiguous_identity", committed_changes: 0} =
             preview(actor, s)

    refute Repo.exists?(from e in Enrollment, where: e.section_id == ^s.id)
  end

  for size <- [100, 1_000, 10_000] do
    @tag :nightly
    @tag timeout: 120_000
    test "bulk apply, withdrawal and replay for #{size} memberships", %{section: s, admin: admin} do
      roster = for id <- 1..unquote(size), do: member("scale-#{id}")
      pages = Enum.chunk_every(roster, 250)

      responses =
        for {members, i} <- Enum.with_index(pages), into: %{} do
          uri = if i == 0, do: @url, else: @url <> "?page=#{i}"

          links =
            if i + 1 == length(pages), do: [], else: [{"link", "<?page=#{i + 1}>; rel=next"}]

          {uri, page(s, members, links)}
        end

      Process.put(:lms_pages, responses)
      run = preview(admin, s)
      assert run.counts["new"] == unquote(size)
      apply_preview(admin, s, run)
      assert %{status: :completed, counts: %{"unchanged" => unquote(size)}} = preview(admin, s)
      Process.put(:lms_pages, %{@url => page(s, [])})
      drop = preview(admin, s)
      reviewer = insert(:author, system_role_id: SystemRole.role_id().system_admin)
      apply_preview(reviewer, s, drop)
      assert {:ok, %{unenrolled: unquote(size), active: 0}} = RosterSync.summary(reviewer, s.id)
    end
  end
end
