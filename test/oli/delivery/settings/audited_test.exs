defmodule Oli.Delivery.Settings.AuditedTest do
  use Oli.DataCase

  import Oli.Factory

  alias Oli.Auditing.{Changes, Context}
  alias Oli.Delivery.Attempts.AutoSubmit.Worker
  alias Oli.Delivery.Attempts.Core.{ResourceAccess, ResourceAttempt}
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Audited, as: SectionsAudited
  alias Oli.Delivery.Sections.SectionResource
  alias Oli.Delivery.Settings.AssessmentSettings
  alias Oli.Delivery.Settings.Audited
  alias Oli.Delivery.Settings.{AssessmentSettings, InProgressDeadlines, StudentException}
  alias Oli.Utils.Seeder

  setup do
    author = insert(:author)

    seeds =
      Seeder.Project.create_sample_project(%{}, author,
        project_tag: :project,
        publication_tag: :publication
      )

    Seeder.Project.ensure_published(seeds, seeds.publication)
    publication = Oli.Publishing.get_latest_published_publication_by_slug(seeds.project.slug)

    {:ok, section} =
      SectionsAudited.create_section_from_publication(
        audit_context(),
        publication,
        %{
          title: "Settings",
          type: :enrollable,
          base_project_id: seeds.project.id,
          context_id: UUID.uuid4()
        },
        rebuild: true
      )

    [assessment] = AssessmentSettings.get_assessments(section, [])
    instructor = insert(:user)

    {:ok, _} =
      Sections.enroll(instructor.id, section.id, [
        Lti_1p3.Roles.ContextRoles.get_role(:context_instructor)
      ])

    %{
      section: section,
      resource_id: assessment.resource_id,
      instructor: instructor,
      context: Context.for_actor(instructor, source: :ui)
    }
  end

  describe "open assessment deadlines" do
    setup %{section: section, resource_id: id, context: context} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      save = fn attrs ->
        assert {:ok, result} = Audited.update_assessment_settings(context, section, id, attrs)
        result
      end

      save.(%{
        end_date: DateTime.add(now, 1, :day),
        grace_period: 10,
        time_limit: 0,
        late_submit: :disallow
      })

      revision = Oli.Publishing.DeliveryResolver.from_resource_id(section.slug, id)

      access =
        insert(:resource_access,
          section: section,
          resource: Repo.get!(Oli.Resources.Resource, id)
        )

      attempt =
        insert(:resource_attempt, resource_access: access, revision: revision, inserted_at: now)

      %{save: save, now: now, attempt: attempt}
    end

    for minutes <- [120, 2880] do
      test "scheduler moves an open attempt's due date to #{minutes} minutes from start", c do
        # Both moves give the student more time than the current due date
        set_timing(c, %{end_date: DateTime.add(c.now, 60, :minute)})
        schedule(c)
        guid = c.attempt.attempt_guid
        InProgressDeadlines.subscribe(guid)
        resource = Sections.get_section_resource(c.section.id, c.resource_id)
        due = DateTime.add(c.now, unquote(minutes), :minute)

        update = %{
          id: resource.id,
          scheduling_type: "due_by",
          start_date: Calendar.strftime(DateTime.add(due, -1, :day), "%Y-%m-%d %H:%M:%S"),
          end_date: Calendar.strftime(due, "%Y-%m-%d %H:%M:%S"),
          manually_scheduled: true,
          removed_from_schedule: false
        }

        assert {:ok, 1} =
                 SectionsAudited.update_schedule(c.context, c.section, [update], "Etc/UTC")

        assert_job(c, DateTime.add(due, 11, :minute))
        deadline = DateTime.add(due, 10, :minute)
        assert_received {:deadline_changed, %{attempt_guid: ^guid, deadline: ^deadline}}

        event =
          List.last(audit_events(:curriculum_schedule_changed, resource_id: c.resource_id))

        assert event.details == impact_details(1, 0, 0)
      end
    end

    test "clearing a schedule cancels the job when no time limit remains", c do
      schedule(c)
      job = Repo.reload!(c.attempt).auto_submit_job_id
      InProgressDeadlines.subscribe(c.attempt.attempt_guid)
      assert {:ok, _} = SectionsAudited.clear_schedule(c.context, c.section)
      assert is_nil(Repo.reload!(c.attempt).auto_submit_job_id)
      assert Repo.get!(Oban.Job, job).state == "cancelled"
      assert_received {:deadline_changed, %{deadline: nil}}

      event = List.last(audit_events(:curriculum_schedule_changed, resource_id: c.resource_id))
      assert event.details == impact_details(1, 0, 0)
    end

    test "creating and editing an exception updates only its owner's open attempt", c do
      set_timing(c, %{time_limit: 5})
      schedule(c)
      user = c.attempt.resource_access.user_id

      other =
        insert(:resource_attempt,
          resource_access:
            insert(:resource_access,
              section: c.section,
              resource: c.attempt.resource_access.resource
            ),
          revision: c.attempt.revision
        )

      guid = c.attempt.attempt_guid
      InProgressDeadlines.subscribe(guid)
      InProgressDeadlines.subscribe(other.attempt_guid)

      for limit <- [30, 60] do
        assert {:ok, _} =
                 Audited.set_student_exception(c.context, c.section, c.resource_id, user, %{
                   time_limit: limit
                 })

        assert_job(c, DateTime.add(c.now, limit + 11, :minute))
        assert_received {:deadline_changed, %{attempt_guid: ^guid}}
        assert is_nil(Repo.reload!(other).auto_submit_job_id)
        refute_received {:deadline_changed, _}
      end

      # The section allows 5 minutes. Cutoffs include the 10-minute grace period.
      [created] = audit_events(:student_exception_created, resource_id: c.resource_id)
      [updated] = audit_events(:student_exception_updated, resource_id: c.resource_id)
      assert_effect(created, "extended", minutes_after(c, 15), minutes_after(c, 40))
      assert_effect(updated, "extended", minutes_after(c, 40), minutes_after(c, 70))

      # A student without an open attempt gets no effect in the event
      idle = insert(:user)

      assert {:ok, _} =
               Audited.set_student_exception(c.context, c.section, c.resource_id, idle.id, %{
                 time_limit: 30
               })

      [_, idle_event] = audit_events(:student_exception_created, resource_id: c.resource_id)
      assert idle_event.details == %{}
    end

    test "deleting exceptions restores the section cutoff for each affected student", c do
      other =
        insert(:resource_attempt,
          resource_access:
            insert(:resource_access,
              section: c.section,
              resource: c.attempt.resource_access.resource
            ),
          revision: c.attempt.revision,
          inserted_at: c.now
        )

      attempts = [c.attempt, other]

      users =
        for attempt <- attempts do
          user = attempt.resource_access.user_id

          Repo.insert!(%StudentException{
            section_id: c.section.id,
            resource_id: c.resource_id,
            user_id: user,
            time_limit: 5
          })

          InProgressDeadlines.subscribe(attempt.attempt_guid)
          user
        end

      assert {:ok, 2} =
               Audited.remove_student_exceptions(c.context, c.section, c.resource_id, users)

      for attempt <- attempts do
        assert_job(%{attempt: attempt}, DateTime.add(c.now, 1451, :minute))
        guid = attempt.attempt_guid
        assert_received {:deadline_changed, %{attempt_guid: ^guid, auto_submit: true}}
      end

      events = audit_events(:student_exception_deleted, resource_id: c.resource_id)
      assert length(events) == 2

      Enum.each(
        events,
        &assert_effect(&1, "extended", minutes_after(c, 15), minutes_after(c, 1450))
      )
    end

    test "audits only the aggregate cutoff impact of each timing change", %{
      save: save,
      resource_id: id,
      attempt: attempt,
      section: section
    } do
      access =
        insert(:resource_access, section: section, resource: attempt.resource_access.resource)

      insert(:resource_attempt, resource_access: access, revision: attempt.revision)

      Repo.insert!(%StudentException{
        section_id: section.id,
        resource_id: id,
        user_id: access.user_id,
        late_submit: :allow,
        time_limit: 90
      })

      {:ok, _} =
        put_section_resource_fields(Sections.get_section_resource(section.id, id), %{
          time_limit: 30
        })

      save.(%{time_limit: 60})
      save.(%{max_attempts: 7})

      [initial, extended, unrelated] =
        audit_events(:assessment_settings_changed, resource_id: id)

      assert initial.details == impact_details(0, 0, 0)
      assert extended.details == impact_details(1, 0, 1)
      assert extended.changes["time_limit"]["after"] == 60
      assert unrelated.details == %{}
    end

    test "moving the due date retains grace", %{save: save, now: now} = ctx do
      schedule(ctx)
      save.(%{end_date: DateTime.add(now, 2, :day)})
      assert_job(ctx, DateTime.add(now, 2891, :minute))
    end

    test "a settings change keeps the time an attempt was extended by",
         %{save: save, now: now, attempt: attempt} = ctx do
      Repo.update!(Ecto.Changeset.change(attempt, extended_minutes: 20))
      schedule(ctx)
      save.(%{end_date: DateTime.add(now, 2, :day)})
      assert_job(ctx, DateTime.add(now, 2911, :minute))
    end

    test "moving the due date respects a binding time limit", %{save: save, now: now} = ctx do
      set_timing(ctx, %{time_limit: 30, end_date: DateTime.add(now, 20, :minute)})
      schedule(ctx)
      save.(%{end_date: DateTime.add(now, 60, :minute)})
      assert_job(ctx, DateTime.add(now, 41, :minute))
    end

    test "a time limit alone can move and remove the cutoff",
         %{save: save, now: now, attempt: attempt} = ctx do
      set_timing(ctx, %{end_date: nil, time_limit: 20})
      schedule(ctx)
      assert_job(ctx, DateTime.add(now, 31, :minute))
      assert %{deadline_impact: %{extended: 1}} = save.(%{grace_period: 12})
      assert_job(ctx, DateTime.add(now, 33, :minute))
      assert %{deadline_impact: %{extended: 1}} = save.(%{time_limit: 30})
      assert_job(ctx, DateTime.add(now, 43, :minute))
      previous_id = Repo.reload!(attempt).auto_submit_job_id
      save.(%{time_limit: 0})
      assert is_nil(Repo.reload!(attempt).auto_submit_job_id)
      assert Repo.get!(Oban.Job, previous_id).state == "cancelled"
    end

    test "changes while late submission is allowed still publish display deadlines",
         %{save: save, attempt: attempt, now: now} = ctx do
      set_timing(ctx, %{time_limit: 5})
      schedule(ctx)
      guid = attempt.attempt_guid
      InProgressDeadlines.subscribe(guid)
      save.(%{late_submit: :allow})
      assert is_nil(Repo.reload!(attempt).auto_submit_job_id)

      assert_receive {:deadline_changed,
                      %{attempt_guid: ^guid, auto_submit: false, version: first}}

      assert %{deadline_impact: %{extended: 1, attempts: [%{cutoff: nil}]}} =
               save.(%{time_limit: 15})

      expected = DateTime.add(now, 25, :minute)

      assert_receive {:deadline_changed,
                      %{deadline: ^expected, auto_submit: false, version: second}}

      assert second > first
    end

    test "an elapsed cutoff keeps the actual deadline plus slack",
         %{now: now, save: save} = ctx do
      set_timing(ctx, %{end_date: DateTime.add(now, -60, :minute)})
      save.(%{end_date: DateTime.add(now, -30, :minute)})
      assert_job(ctx, DateTime.add(now, -19, :minute))
    end

    test "repairs missing and cancelled jobs even when the binding cap stays put",
         %{now: now, save: save, attempt: attempt} = ctx do
      Repo.update!(Ecto.Changeset.change(attempt, auto_submit_job_id: -1))
      set_timing(ctx, %{time_limit: 5})
      save.(%{time_limit: 15})
      assert_job(ctx, DateTime.add(now, 26, :minute))
      id = Repo.reload!(attempt).auto_submit_job_id
      Oban.cancel_job(id)
      assert %{deadline_impact: %{unchanged: 1}} = save.(%{end_date: DateTime.add(now, 2, :day)})
      refute Repo.reload!(attempt).auto_submit_job_id == id
      assert_job(ctx, DateTime.add(now, 26, :minute))
    end

    test "a student override takes precedence for each deadline field",
         %{now: now, save: save, attempt: attempt, section: section, resource_id: id} = ctx do
      exception =
        Repo.insert!(%StudentException{
          section_id: section.id,
          resource_id: id,
          user_id: attempt.resource_access.user_id,
          end_date: DateTime.add(now, 40, :minute),
          time_limit: 50,
          grace_period: 3,
          late_submit: :disallow
        })

      InProgressDeadlines.subscribe(attempt.attempt_guid)

      assert %{deadline_impact: %{unchanged: 1}} =
               save.(%{
                 end_date: DateTime.add(now, 20, :minute),
                 time_limit: 5,
                 grace_period: 1,
                 late_submit: :allow
               })

      assert_job(ctx, DateTime.add(now, 44, :minute))
      refute_received {:deadline_changed, _}
      Repo.update!(Ecto.Changeset.change(exception, time_limit: 10))
      save.(%{time_limit: 6})
      assert_job(ctx, DateTime.add(now, 14, :minute))
    end

    test "changing only the schedule type removes the due-date cap and cannot restore it mid-exam",
         %{save: save, attempt: attempt, section: section, resource_id: id, context: context} =
           ctx do
      schedule(ctx)
      InProgressDeadlines.subscribe(attempt.attempt_guid)
      assert %{deadline_impact: %{extended: 1}} = save.(%{scheduling_type: :read_by})
      assert_receive {:deadline_changed, %{deadline: nil, auto_submit: true}}
      assert is_nil(Repo.reload!(attempt).auto_submit_job_id)

      assert {:error, {:shortens_in_progress, _}} =
               Audited.update_assessment_settings(context, section, id, %{
                 scheduling_type: :due_by
               })

      assert is_nil(Repo.reload!(attempt).auto_submit_job_id)
    end

    test "an unrelated job linked by mistake is never cancelled",
         %{save: save, now: now, attempt: attempt, section: section} = ctx do
      other =
        Oli.Delivery.Attempts.AutoSubmit.Worker.new(
          %{attempt_guid: UUID.uuid4(), section_slug: section.slug, datashop_session_id: "other"},
          scheduled_at: DateTime.add(now, 1, :day)
        )
        |> Oban.insert!()

      Repo.update!(Ecto.Changeset.change(attempt, auto_submit_job_id: other.id))
      set_timing(ctx, %{time_limit: 5})
      save.(%{time_limit: 15})
      assert_job(ctx, DateTime.add(now, 26, :minute))
      assert Repo.reload!(other).state == "scheduled"
    end

    test "closed attempts are excluded", %{save: save, attempt: attempt} do
      Repo.update!(Ecto.Changeset.change(attempt, lifecycle_state: :submitted))
      assert %{deadline_impact: %{attempts: []}} = save.(%{time_limit: 10})
      assert is_nil(Repo.reload!(attempt).auto_submit_job_id)
    end
  end

  describe "time reductions for open attempts" do
    setup %{section: section, resource_id: id, context: context} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      save = fn attrs ->
        Audited.update_assessment_settings(context, section, id, attrs)
      end

      {:ok, _} =
        save.(%{
          end_date: DateTime.add(now, 1, :day),
          grace_period: 10,
          time_limit: 60,
          late_submit: :disallow
        })

      revision = Oli.Publishing.DeliveryResolver.from_resource_id(section.slug, id)

      access =
        insert(:resource_access,
          section: section,
          resource: Repo.get!(Oli.Resources.Resource, id)
        )

      attempt =
        insert(:resource_attempt, resource_access: access, revision: revision, inserted_at: now)

      schedule(%{attempt: attempt, section: section})

      %{
        save: save,
        now: now,
        attempt: Repo.reload!(attempt),
        user_id: access.user_id
      }
    end

    for {change, attrs} <- [
          {"a lower time limit", %{time_limit: 30}},
          {"a lower grace period", %{grace_period: 0}}
        ] do
      test "blocks #{change} and saves nothing", c do
        before = Sections.get_section_resource(c.section.id, c.resource_id)
        events = audit_events(:assessment_settings_changed, resource_id: c.resource_id)

        assert {:error, {:shortens_in_progress, [conflict]}} =
                 c.save.(unquote(Macro.escape(attrs)))

        assert conflict == conflict(c, cut_off: [c.user_id])
        assert Sections.get_section_resource(c.section.id, c.resource_id) == before
        assert_job(c, minutes_after(c, 71))
        assert audit_events(:assessment_settings_changed, resource_id: c.resource_id) == events
      end
    end

    test "blocks an earlier due date that would cut the student off", c do
      assert {:error, {:shortens_in_progress, [conflict]}} =
               c.save.(%{end_date: minutes_after(c, 20)})

      assert conflict == conflict(c, cut_off: [c.user_id])
    end

    test "blocks an earlier due date that would mark the work late", c do
      {:ok, _} = c.save.(%{late_submit: :allow})

      assert {:error, {:shortens_in_progress, [conflict]}} =
               c.save.(%{end_date: minutes_after(c, 20)})

      assert conflict == conflict(c, marked_late: [c.user_id])
    end

    test "blocks disallowing late submissions", c do
      {:ok, _} = c.save.(%{late_submit: :allow})

      assert {:error, {:shortens_in_progress, [conflict]}} =
               c.save.(%{late_submit: :disallow})

      assert conflict == conflict(c, cut_off: [c.user_id])
    end

    test "with late submissions, allows a deadline where there was none", c do
      {:ok, _} = c.save.(%{late_submit: :allow})
      {:ok, _} = c.save.(%{end_date: nil})
      {:ok, _} = c.save.(%{time_limit: 0})

      assert {:ok, _} = c.save.(%{end_date: minutes_after(c, 20)})
    end

    test "without late submissions, blocks a time limit where there was none", c do
      # No limit and no due date first: each step gives the student more time
      {:ok, _} = c.save.(%{end_date: nil})
      {:ok, _} = c.save.(%{time_limit: 0})

      assert {:error, {:shortens_in_progress, [conflict]}} = c.save.(%{time_limit: 30})
      assert conflict == conflict(c, cut_off: [c.user_id])
    end

    test "ignores a deadline that already passed", c do
      {:ok, _} = c.save.(%{late_submit: :allow})
      Repo.update!(Ecto.Changeset.change(c.attempt, inserted_at: minutes_after(c, -120)))

      assert {:ok, _} = c.save.(%{time_limit: 30})
    end

    test "allows a change the student's exception shields them from", c do
      Repo.insert!(%StudentException{
        section_id: c.section.id,
        resource_id: c.resource_id,
        user_id: c.user_id,
        time_limit: 90
      })

      assert {:ok, _} = c.save.(%{time_limit: 30})
    end

    test "allows a reduction once the student has submitted", c do
      Repo.update!(Ecto.Changeset.change(c.attempt, lifecycle_state: :evaluated))

      assert {:ok, _} = c.save.(%{time_limit: 30})
    end

    test "blocks creating or editing an exception that takes time away", c do
      set = fn attrs ->
        Audited.set_student_exception(c.context, c.section, c.resource_id, c.user_id, attrs)
      end

      assert {:error, {:shortens_in_progress, [conflict]}} = set.(%{time_limit: 30})
      assert conflict == conflict(c, cut_off: [c.user_id])
      assert Repo.all(StudentException) == []

      assert {:ok, _} = set.(%{time_limit: 90})
      assert {:error, {:shortens_in_progress, _}} = set.(%{time_limit: 75})
      assert [%{time_limit: 90}] = Repo.all(StudentException)
    end

    test "blocks deleting an exception that gave more time", c do
      {:ok, _} =
        Audited.set_student_exception(c.context, c.section, c.resource_id, c.user_id, %{
          time_limit: 90
        })

      assert {:error, {:shortens_in_progress, [conflict]}} =
               Audited.remove_student_exceptions(c.context, c.section, c.resource_id, [c.user_id])

      assert conflict == conflict(c, cut_off: [c.user_id])
      assert [_] = Repo.all(StudentException)
    end

    test "blocks a schedule update that takes time away", c do
      resource = Sections.get_section_resource(c.section.id, c.resource_id)
      due = minutes_after(c, 20)

      update = %{
        id: resource.id,
        scheduling_type: "due_by",
        start_date: Calendar.strftime(DateTime.add(due, -1, :day), "%Y-%m-%d %H:%M:%S"),
        end_date: Calendar.strftime(due, "%Y-%m-%d %H:%M:%S"),
        manually_scheduled: true,
        removed_from_schedule: false
      }

      assert {:error, {:shortens_in_progress, [conflict]}} =
               SectionsAudited.update_schedule(c.context, c.section, [update], "Etc/UTC")

      assert conflict == conflict(c, cut_off: [c.user_id])
      assert Sections.get_section_resource(c.section.id, c.resource_id) == resource
    end
  end

  defp conflict(c, students) do
    Map.merge(%{resource_id: c.resource_id, cut_off: [], marked_late: []}, Map.new(students))
  end

  describe "extend in-progress time" do
    setup %{section: section, resource_id: id, context: context} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      {:ok, _} =
        Audited.update_assessment_settings(context, section, id, %{
          end_date: DateTime.add(now, 1, :day),
          grace_period: 10,
          time_limit: 60,
          late_submit: :disallow
        })

      revision = Oli.Publishing.DeliveryResolver.from_resource_id(section.slug, id)

      access =
        insert(:resource_access,
          section: section,
          resource: Repo.get!(Oli.Resources.Resource, id)
        )

      attempt =
        insert(:resource_attempt, resource_access: access, revision: revision, inserted_at: now)

      schedule(%{attempt: attempt, section: section})

      extend = fn minutes ->
        Audited.extend_in_progress_time(context, section, id, minutes)
      end

      %{now: now, attempt: attempt, revision: revision, extend: extend}
    end

    test "adds the minutes to every open attempt and accumulates them", c do
      # 60 minutes, 10 of grace and one of slack: the job starts at 71 minutes
      assert {:ok, 1} = c.extend.(10)
      assert_job(c, minutes_after(c, 81))
      assert {:ok, 1} = c.extend.(5)
      assert_job(c, minutes_after(c, 86))
      assert Repo.reload!(c.attempt).extended_minutes == 15
    end

    test "moves a due-date-bound student past the due date", c do
      set_timing(c, %{end_date: minutes_after(c, 30)})

      assert {:ok, 1} = c.extend.(20)
      assert_job(c, minutes_after(c, 61))
    end

    test "gives time back to an attempt whose cutoff passed before it was submitted", c do
      started = DateTime.add(c.now, -80, :minute)
      Repo.update!(Ecto.Changeset.change(c.attempt, inserted_at: started))

      assert {:ok, 1} = c.extend.(30)
      # Started 80 minutes ago: 60 + 10 of grace + 30 leaves 20 minutes, plus one of slack
      assert_job(c, minutes_after(c, 21))
    end

    test "publishes the new deadline only after it is saved", c do
      InProgressDeadlines.subscribe(c.attempt.attempt_guid)
      expected = minutes_after(c, 85)

      assert {:ok, 1} = c.extend.(15)
      assert_receive {:deadline_changed, %{deadline: ^expected, auto_submit: true}}
    end

    test "records the minutes and how many attempts were extended", c do
      assert {:ok, 1} = c.extend.(15)

      assert [event] = audit_events(:in_progress_time_extended, resource_id: c.resource_id)
      assert event.section_id == c.section.id

      assert event.details == %{
               "minutes" => 15,
               "in_progress_attempts" => %{"extended" => 1, "shortened" => 0, "unchanged" => 0}
             }
    end

    test "gives nothing to an attempt without a countdown", c do
      set_timing(c, %{time_limit: 0, end_date: nil})
      section_id = c.section.id

      assert AssessmentSettings.in_progress_summaries(section_id, [c.resource_id]) == %{}
      assert {:ok, 0} = c.extend.(15)
      assert Repo.reload!(c.attempt).extended_minutes == 0
      assert audit_events(:in_progress_time_extended, resource_id: c.resource_id) == []
    end

    test "offers late work a countdown only while its deadline is ahead", c do
      set_timing(c, %{late_submit: :allow})

      summaries = fn ->
        AssessmentSettings.in_progress_summaries(c.section.id, [c.resource_id])
      end

      assert %{count: 1} = summaries.()[c.resource_id]

      started = DateTime.add(c.now, -80, :minute)
      Repo.update!(Ecto.Changeset.change(c.attempt, inserted_at: started))

      assert summaries.() == %{}
      assert {:ok, 0} = c.extend.(30)
      assert Repo.reload!(c.attempt).extended_minutes == 0
    end

    test "leaves submitted attempts alone", c do
      Repo.update!(Ecto.Changeset.change(c.attempt, lifecycle_state: :evaluated))

      assert {:ok, 0} = c.extend.(15)
      assert Repo.reload!(c.attempt).extended_minutes == 0
      assert audit_events(:in_progress_time_extended, resource_id: c.resource_id) == []
    end

    test "rejects minutes outside 1 to 1440 without writing", c do
      for minutes <- [0, -5, 1441, 2.5, "15"] do
        assert {:error, :invalid_request} = c.extend.(minutes)
      end

      assert Repo.reload!(c.attempt).extended_minutes == 0
    end

    test "nothing is written when the event cannot be recorded", c do
      reject_audit_inserts()

      assert {:error, %Oli.Auditing.Error{code: :insert_failed}} =
               capture_log_result(fn -> c.extend.(15) end)

      assert Repo.reload!(c.attempt).extended_minutes == 0
      assert_job(c, minutes_after(c, 71))
    end
  end

  defp minutes_after(c, minutes), do: DateTime.add(c.now, minutes, :minute)

  # Writes the settings a test starts from, without the checks of the settings commands
  defp set_timing(c, attrs) do
    section_resource =
      Sections.get_section_resource(c.attempt.resource_access.section_id, c.resource_id)

    {:ok, _} = put_section_resource_fields(section_resource, attrs)
  end

  defp assert_effect(event, change, previous_cutoff, cutoff) do
    assert %{"in_progress_attempt" => effect} = event.details
    assert effect["change"] == change
    assert parse_instant(effect["previous_cutoff"]) == previous_cutoff
    assert parse_instant(effect["cutoff"]) == cutoff
  end

  defp parse_instant(nil), do: nil

  defp parse_instant(value) do
    {:ok, instant, 0} = DateTime.from_iso8601(value)
    DateTime.truncate(instant, :second)
  end

  defp impact_details(extended, shortened, unchanged) do
    %{
      "in_progress_attempts" => %{
        "extended" => extended,
        "shortened" => shortened,
        "unchanged" => unchanged
      }
    }
  end

  defp insert_open_attempts(section, id, count, now) do
    revision = Oli.Publishing.DeliveryResolver.from_resource_id(section.slug, id)

    users =
      for _ <- 1..count do
        %{
          sub: UUID.uuid4(),
          email: "#{UUID.uuid4()}@example.org",
          inserted_at: now,
          updated_at: now
        }
      end

    {^count, users} = Repo.insert_all(Oli.Accounts.User, users, returning: [:id])

    accesses =
      for user <- users do
        %{
          section_id: section.id,
          resource_id: id,
          user_id: user.id,
          access_count: 1,
          inserted_at: now,
          updated_at: now
        }
      end

    {^count, accesses} = Repo.insert_all(ResourceAccess, accesses, returning: [:id])

    attempts =
      for access <- accesses do
        %{
          resource_access_id: access.id,
          revision_id: revision.id,
          attempt_number: 1,
          attempt_guid: UUID.uuid4(),
          lifecycle_state: :active,
          inserted_at: now,
          updated_at: now
        }
      end

    {^count, _} = Repo.insert_all(ResourceAttempt, attempts)
  end

  defp scheduled_attempt(section, id, student, minutes, now) do
    {:ok, _} =
      put_section_resource_fields(
        Sections.get_section_resource(section.id, id),
        %{time_limit: minutes, grace_period: 0, late_submit: :disallow}
      )

    revision = Oli.Publishing.DeliveryResolver.from_resource_id(section.slug, id)

    access =
      insert(:resource_access,
        section: section,
        resource: Repo.get!(Oli.Resources.Resource, id),
        user: student
      )

    attempt =
      insert(:resource_attempt, resource_access: access, revision: revision, inserted_at: now)

    schedule(%{attempt: attempt, section: section})
    InProgressDeadlines.subscribe(attempt.attempt_guid)
    Repo.reload!(attempt)
  end

  defp schedule(%{attempt: attempt, section: section}) do
    current = Repo.reload!(attempt)

    unless current.auto_submit_job_id do
      settings = Oli.Delivery.Settings.get_combined_settings(current)

      {:ok, id} =
        Oli.Delivery.Attempts.AutoSubmit.Worker.maybe_schedule_auto_submit(
          settings,
          section.slug,
          current,
          "session"
        )

      Repo.update!(Ecto.Changeset.change(current, auto_submit_job_id: id))
    end
  end

  defp assert_job(%{attempt: attempt}, expected) do
    assert id = Repo.reload!(attempt).auto_submit_job_id
    job = Repo.get!(Oban.Job, id)
    assert DateTime.compare(job.scheduled_at, expected) == :eq
  end

  describe "assessment settings" do
    test "a new start date that moves the end date is recorded in one event", %{
      section: section,
      resource_id: resource_id,
      context: context,
      instructor: instructor
    } do
      # After the due date, so the due date moves to keep the distance
      start = ~U[2030-02-01 10:00:00Z]

      {:ok, _} =
        Audited.update_assessment_settings(context, section, resource_id, %{
          start_date: ~U[2030-01-01 10:00:00Z],
          end_date: ~U[2030-01-08 10:00:00Z]
        })

      assert {:ok, %{applied_changes: applied}} =
               Audited.update_assessment_settings(context, section, resource_id, %{
                 start_date: start
               })

      assert Map.has_key?(applied, :end_date)

      [_first, moved] = audit_events(:assessment_settings_changed, resource_id: resource_id)

      assert moved.changes["start_date"]["after"] == DateTime.to_iso8601(start)
      assert Map.has_key?(moved.changes, "end_date")
      assert {moved.user_id, moved.entity_type} == {instructor.id, :resource}
    end

    test "a change to the current value records nothing", %{
      section: section,
      resource_id: resource_id,
      context: context
    } do
      current = Sections.get_section_resource(section.id, resource_id).max_attempts

      assert {:ok, _} =
               Audited.update_assessment_settings(context, section, resource_id, %{
                 max_attempts: current
               })

      assert audit_events(:assessment_settings_changed, resource_id: resource_id) == []
    end

    test "a page that is not an assessment of the section is not found", %{
      section: section,
      context: context
    } do
      assert {:error, {:assessment_not_found, 0}} =
               Audited.update_assessment_settings(context, section, 0, %{max_attempts: 2})
    end

    test "an assessment change inside another transaction is refused", %{
      section: section,
      resource_id: resource_id,
      context: context
    } do
      assert {:ok, {:error, :nested_transaction}} =
               Repo.transaction(fn ->
                 Audited.update_assessment_settings(context, section, resource_id, %{
                   max_attempts: 7
                 })
               end)
    end

    test "the generic section resource writer refuses assessment settings", %{
      section: section,
      resource_id: resource_id
    } do
      section_resource = Sections.get_section_resource(section.id, resource_id)

      for attrs <- [%{max_attempts: 9}, %{"password" => "x"}, %{end_date: DateTime.utc_now()}] do
        assert {:error, :protected} = Sections.update_section_resource(section_resource, attrs)
      end
    end

    test "nothing is written when the event cannot be recorded", %{
      section: section,
      resource_id: resource_id,
      context: context
    } do
      before = Repo.get_by!(SectionResource, section_id: section.id, resource_id: resource_id)
      reject_audit_inserts()

      assert {:error, %Oli.Auditing.Error{code: :insert_failed}} =
               capture_log_result(fn ->
                 Audited.update_assessment_settings(context, section, resource_id, %{
                   max_attempts: (before.max_attempts || 0) + 5
                 })
               end)

      assert Repo.get!(SectionResource, before.id).max_attempts == before.max_attempts
    end

    test "nothing is written when the event fails validation before any SQL", %{
      section: section,
      resource_id: resource_id,
      context: context
    } do
      before = Repo.get_by!(SectionResource, section_id: section.id, resource_id: resource_id)

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.update_assessment_settings(
                 invalid_audit_context(context),
                 section,
                 resource_id,
                 %{max_attempts: (before.max_attempts || 0) + 5}
               )

      assert Repo.get!(SectionResource, before.id).max_attempts == before.max_attempts
    end
  end

  describe "bulk apply" do
    setup do
      author = insert(:author)
      project = insert(:project, authors: [author])

      pages =
        for n <- 1..3 do
          insert(:revision,
            resource_type_id: Oli.Resources.ResourceType.id_for_page(),
            title: "Quiz #{n}",
            graded: true
          )
        end

      root =
        insert(:revision,
          resource_type_id: Oli.Resources.ResourceType.id_for_container(),
          title: "Root",
          children: Enum.map(pages, & &1.resource_id)
        )

      publication = insert(:publication, project: project, root_resource_id: root.resource_id)

      for revision <- [root | pages] do
        insert(:published_resource,
          publication: publication,
          resource: revision.resource,
          revision: revision,
          author: author
        )
      end

      section = insert(:section, base_project: project)
      {:ok, section} = Sections.create_section_resources(section, publication)
      [base, same, other] = Enum.map(pages, & &1.resource_id)

      # The base and one target already share their settings; the other differs
      for resource_id <- [base, same] do
        put_section_resource_fields(
          Sections.get_section_resource(section.id, resource_id),
          %{max_attempts: 4}
        )
      end

      %{section: section, base: base, same: same, other: other}
    end

    test "skips the time settings of an assessment where they would take time away", c do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      student = insert(:user)
      scheduled_attempt(c.section, c.base, student, 30, now)
      shorter = scheduled_attempt(c.section, c.same, student, 15, now)
      longer = scheduled_attempt(c.section, c.other, student, 45, now)

      # The base allows late starts; the skipped assessment must keep its whole late policy
      put_section_resource_fields(
        Sections.get_section_resource(c.section.id, c.other),
        %{late_start: :disallow}
      )

      assert {:ok, 2, [skipped]} =
               Audited.bulk_apply_assessment_settings(c.context, c.section, c.base)

      assert skipped == %{resource_id: c.other, cut_off: [student.id], marked_late: []}

      assert %{time_limit: 45, late_start: :disallow, late_submit: :disallow, max_attempts: 4} =
               Sections.get_section_resource(c.section.id, c.other)

      assert %{time_limit: 30} = Sections.get_section_resource(c.section.id, c.same)
      assert_job(%{attempt: longer}, DateTime.add(now, 46, :minute))
      assert_job(%{attempt: shorter}, DateTime.add(now, 31, :minute))
    end

    test "previews more time for students who may submit late, only while it is still ahead", c do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      working = insert(:user)
      scheduled_attempt(c.section, c.base, insert(:user), 60, now)
      scheduled_attempt(c.section, c.other, working, 30, now)
      # Opened days ago and never submitted: both its old and new deadlines have passed
      abandoned = scheduled_attempt(c.section, c.other, insert(:user), 30, now)
      Repo.update!(Ecto.Changeset.change(abandoned, inserted_at: DateTime.add(now, -2, :day)))

      for id <- [c.base, c.other] do
        put_section_resource_fields(
          Sections.get_section_resource(c.section.id, id),
          %{late_submit: :allow}
        )
      end

      assert {:ok, %{extended: extended, skipped: []}} =
               Audited.preview_bulk_apply(c.section, c.base)

      assert extended == [%{resource_id: c.other, user_ids: [working.id]}]

      # Changing that one assessment asks the instructor to confirm the same extension
      assert {:error, {:confirm_extension, 1}} =
               Audited.update_assessment_settings(
                 c.context,
                 c.section,
                 c.other,
                 %{time_limit: 60},
                 %{confirm_extensions: true}
               )
    end

    test "previews without locking the attempts students are working on", c do
      scheduled_attempt(c.section, c.other, insert(:user), 45, DateTime.utc_now(:second))
      handler = "preview-queries-#{System.unique_integer()}"

      :telemetry.attach(
        handler,
        [:oli, :repo, :query],
        fn _, _, %{query: query}, pid -> send(pid, {:query, query}) end,
        self()
      )

      on_exit(fn -> :telemetry.detach(handler) end)

      assert {:ok, _preview} = Audited.preview_bulk_apply(c.section, c.base)

      {:messages, messages} = Process.info(self(), :messages)
      queries = for {:query, query} <- messages, do: query
      assert Enum.any?(queries, &(&1 =~ ~s("resource_attempts")))
      refute Enum.any?(queries, &(&1 =~ "FOR NO KEY UPDATE"))
    end

    test "reconciles each target and publishes only committed changes", c do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      student = insert(:user)
      base = scheduled_attempt(c.section, c.base, student, 30, now)
      shorter = scheduled_attempt(c.section, c.same, student, 15, now)
      longer = scheduled_attempt(c.section, c.other, student, 20, now)

      assert {:error, _} =
               Audited.bulk_apply_assessment_settings(
                 invalid_audit_context(c.context),
                 c.section,
                 c.base
               )

      for attempt <- [shorter, longer] do
        assert Repo.reload!(attempt).auto_submit_job_id == attempt.auto_submit_job_id
        assert Repo.get!(Oban.Job, attempt.auto_submit_job_id).state == "scheduled"
      end

      refute_received {:deadline_changed, _}

      assert {:ok, 2} = Audited.bulk_apply_assessment_settings(c.context, c.section, c.base)
      deadline = DateTime.add(now, 30, :minute)

      for {attempt, id, details} <- [
            {shorter, c.same, impact_details(1, 0, 0)},
            {longer, c.other, impact_details(1, 0, 0)}
          ] do
        assert Repo.get!(Oban.Job, attempt.auto_submit_job_id).state == "cancelled"

        assert_job(
          %{attempt: attempt},
          Oli.Delivery.Attempts.AutoSubmit.Worker.add_slack(deadline)
        )

        guid = attempt.attempt_guid

        assert_received {:deadline_changed,
                         %{attempt_guid: ^guid, deadline: ^deadline, auto_submit: true}}

        event = assert_audited(:assessment_settings_changed, resource_id: id)
        assert event.details == details
      end

      assert Repo.reload!(base).auto_submit_job_id == base.auto_submit_job_id
      assert {:ok, 0} = Audited.bulk_apply_assessment_settings(c.context, c.section, c.base)
      refute_received {:deadline_changed, _}
    end

    test "removing the cutoff respects the same student's per-assessment exception", c do
      student = insert(:user)

      {:ok, _} =
        put_section_resource_fields(
          Sections.get_section_resource(c.section.id, c.base),
          %{time_limit: 30, grace_period: 0, late_submit: :allow}
        )

      Repo.insert!(%StudentException{
        section_id: c.section.id,
        resource_id: c.same,
        user_id: student.id,
        late_submit: :disallow
      })

      now = DateTime.utc_now() |> DateTime.truncate(:second)
      protected = scheduled_attempt(c.section, c.same, student, 30, now)
      affected = scheduled_attempt(c.section, c.other, student, 30, now)

      assert {:ok, 2} = Audited.bulk_apply_assessment_settings(c.context, c.section, c.base)
      assert Repo.get!(Oban.Job, protected.auto_submit_job_id).state == "scheduled"
      assert Repo.reload!(protected).auto_submit_job_id == protected.auto_submit_job_id
      assert Repo.get!(Oban.Job, affected.auto_submit_job_id).state == "cancelled"
      assert is_nil(Repo.reload!(affected).auto_submit_job_id)
      guid = affected.attempt_guid
      assert_received {:deadline_changed, %{attempt_guid: ^guid, auto_submit: false}}
      refute_received {:deadline_changed, _}
      event = assert_audited(:assessment_settings_changed, resource_id: c.same)
      assert event.details == impact_details(0, 0, 1)

      event = assert_audited(:assessment_settings_changed, resource_id: c.other)
      assert event.details == impact_details(1, 0, 0)
    end

    test "bulk apply replaces jobs across a mixed batch and a partial final batch", c do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      # Attempts are locked by ID. The first 500 include 300 from one target
      # and 200 from the other, leaving 50 for the second batch.
      insert_open_attempts(c.section, c.same, 300, now)
      insert_open_attempts(c.section, c.other, 250, now)

      jobs =
        from a in ResourceAttempt,
          join: access in assoc(a, :resource_access),
          join: job in Oban.Job,
          on: job.id == a.auto_submit_job_id,
          where: access.section_id == ^c.section.id and job.state == "scheduled",
          select: {a.attempt_guid, job.id, job.args, job.scheduled_at}

      for id <- [c.same, c.other] do
        {:ok, _} =
          put_section_resource_fields(
            Sections.get_section_resource(c.section.id, id),
            %{time_limit: 15, grace_period: 0, late_submit: :disallow}
          )
      end

      apply_limit = fn minutes ->
        {:ok, _} =
          put_section_resource_fields(
            Sections.get_section_resource(c.section.id, c.base),
            %{time_limit: minutes, grace_period: 0, late_submit: :disallow}
          )

        assert {:ok, 2} = Audited.bulk_apply_assessment_settings(c.context, c.section, c.base)
        scheduled = Repo.all(jobs)
        assert length(scheduled) == 550
        expected = Worker.add_slack(DateTime.add(now, minutes, :minute))

        for {guid, job_id, args, at} <- scheduled do
          assert args["attempt_guid"] == guid
          assert DateTime.compare(at, expected) == :eq
          job_id
        end
      end

      original_ids = apply_limit.(30)
      apply_limit.(45)

      assert Repo.aggregate(
               from(j in Oban.Job, where: j.id in ^original_ids and j.state == "cancelled"),
               :count
             ) == 550

      for {id, count} <- [{c.same, 300}, {c.other, 250}] do
        events = audit_events(:assessment_settings_changed, resource_id: id)
        assert Enum.any?(events, &(&1.details == impact_details(count, 0, 0)))
      end
    end

    test "records zero impact for a timing change on a target without open attempts", c do
      for {id, minutes} <- [{c.base, 60}, {c.other, 20}] do
        {:ok, _} =
          put_section_resource_fields(
            Sections.get_section_resource(c.section.id, id),
            %{time_limit: minutes, late_submit: :disallow}
          )
      end

      now = DateTime.utc_now() |> DateTime.truncate(:second)
      scheduled_attempt(c.section, c.same, insert(:user), 30, now)

      assert {:ok, 2} = Audited.bulk_apply_assessment_settings(c.context, c.section, c.base)
      event = assert_audited(:assessment_settings_changed, resource_id: c.other)
      assert event.changes["time_limit"]["before"] == 20
      assert event.changes["time_limit"]["after"] == 60
      assert event.details == impact_details(0, 0, 0)
    end

    test "records one event per assessment that changed and returns their count", %{
      section: section,
      base: base,
      same: same,
      other: other,
      context: context
    } do
      assert {:ok, 1} = Audited.bulk_apply_assessment_settings(context, section, base)

      changed = assert_audited(:assessment_settings_changed, resource_id: other)
      assert changed.changes["max_attempts"]["after"] == 4
      assert audit_events(:assessment_settings_changed, resource_id: same) == []
      assert audit_events(:assessment_settings_changed, resource_id: base) == []
      assert Sections.get_section_resource(section.id, other).max_attempts == 4
    end

    test "nothing is written when the events cannot be recorded", %{
      section: section,
      base: base,
      other: other,
      context: context
    } do
      before = Sections.get_section_resource(section.id, other).max_attempts
      reject_audit_inserts()

      assert {:error, %Oli.Auditing.Error{code: :insert_failed}} =
               capture_log_result(fn ->
                 Audited.bulk_apply_assessment_settings(context, section, base)
               end)

      assert Sections.get_section_resource(section.id, other).max_attempts == before
    end
  end

  describe "student exceptions" do
    test "creation records the overrides set, an update only what changed", %{
      section: section,
      resource_id: resource_id,
      context: context,
      instructor: instructor
    } do
      student = insert(:user)

      assert {:ok, _} =
               Audited.set_student_exception(context, section, resource_id, student.id, %{
                 "max_attempts" => 3,
                 "password" => "secret"
               })

      created =
        assert_audited(:student_exception_created,
          resource_id: resource_id,
          affected_user_id: student.id,
          actor: instructor
        )

      assert created.changes == %{
               "max_attempts" => %{"operation" => "set", "after" => 3},
               "password" => Changes.secret_record()
             }

      assert {:ok, _} =
               Audited.set_student_exception(context, section, resource_id, student.id, %{
                 max_attempts: 3,
                 late_policy: :disallow_late_start_and_late_submit
               })

      updated = assert_audited(:student_exception_updated, affected_user_id: student.id)
      assert Map.keys(updated.changes) == ["late_start", "late_submit"]

      # Setting the same values again records nothing
      assert {:ok, _} =
               Audited.set_student_exception(context, section, resource_id, student.id, %{
                 max_attempts: 3
               })

      assert length(audit_events(:student_exception_updated, affected_user_id: student.id)) == 1
    end

    test "a missing required field writes and records nothing", %{
      section: section,
      resource_id: resource_id,
      context: context
    } do
      student = insert(:user)

      assert {:error, %Ecto.Changeset{}} =
               Audited.set_student_exception(
                 context,
                 section,
                 resource_id,
                 student.id,
                 %{feedback_mode: :scheduled},
                 required: [:feedback_scheduled_date]
               )

      refute Repo.get_by(StudentException, user_id: student.id)
      assert audit_events(:student_exception_created, affected_user_id: student.id) == []
    end

    test "removal records one event per removed exception and skips students without one", %{
      section: section,
      resource_id: resource_id,
      context: context
    } do
      [first, second, without] = insert_list(3, :user)

      for student <- [first, second] do
        {:ok, _} =
          Audited.set_student_exception(context, section, resource_id, student.id, %{
            max_attempts: 2
          })
      end

      assert {:ok, 2} =
               Audited.remove_student_exceptions(context, section, resource_id, [
                 first.id,
                 second.id,
                 without.id
               ])

      for student <- [first, second] do
        deleted = assert_audited(:student_exception_deleted, affected_user_id: student.id)
        assert deleted.changes["max_attempts"] == %{"operation" => "set", "before" => 2}
      end

      assert audit_events(:student_exception_deleted, affected_user_id: without.id) == []
    end
  end

  defp capture_log_result(fun) do
    {result, _log} = ExUnit.CaptureLog.with_log(fun)
    result
  end
end
