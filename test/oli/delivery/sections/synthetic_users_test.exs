defmodule Oli.Delivery.Sections.SyntheticUsersTest do
  use Oli.DataCase
  use Oban.Testing, repo: Oli.Repo

  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.Attempts.Core
  alias Oli.Delivery.Attempts.Core.GradeUpdateBrowseOptions
  alias Oli.Delivery.{Certificates, GrantedCertificates, RecommendedActions, Sections}
  alias Oli.Delivery.Sections.{Browse, BrowseOptions}
  alias Oli.Delivery.Sections.Certificates.Workers.Mailer
  alias Oli.InstructorDashboard.Oracles.Helpers
  alias Oli.Repo.{Paging, Sorting}

  setup do
    institution = insert(:institution)
    project = insert(:project)

    section =
      insert(:section, type: :enrollable, institution: institution, base_project: project)

    # The synthetic users are enrolled first, so they would be picked as section creators.
    [hidden_instructor, preview_instructor, instructor] =
      enroll(section, :context_instructor, "Instructor")

    [hidden_learner, preview_learner, learner] = enroll(section, :context_learner, "Learner")

    {:ok,
     project: project,
     institution: institution,
     section: section,
     instructor: instructor,
     learner: learner,
     synthetic_ids:
       Enum.map(
         [hidden_instructor, preview_instructor, hidden_learner, preview_learner],
         & &1.id
       )}
  end

  test "student rosters only have real users", ctx do
    %{section: section, learner: %{id: learner_id}} = ctx

    assert [%{id: ^learner_id}] = Sections.fetch_students(section.slug)
    assert [^learner_id] = Sections.enrolled_student_ids(section.slug)
    assert [^learner_id] = Helpers.enrolled_learner_ids(section.id)

    assert [%{id: ^learner_id}] =
             Sections.get_students_for_section_with_enrollment_date(section.id)

    assert Enum.sort(Enum.map(Sections.enrolled_students(section.slug), & &1.id)) ==
             Enum.sort([learner_id, ctx.instructor.id])

    assert Enum.sort(Enum.map(Sections.list_enrollments(section.slug), & &1.user_id)) ==
             Enum.sort([learner_id, ctx.instructor.id])
  end

  test "course progress only aggregates real learners", ctx do
    inputs = Sections.progress_aggregation_inputs(ctx.section.id)

    assert inputs.included_user_ids == [ctx.learner.id]
    assert inputs.included_user_count == 1

    assert Enum.sort(inputs.excluded_user_ids) ==
             Enum.sort([ctx.instructor.id | ctx.synthetic_ids])
  end

  test "instructor lists only have real users", ctx do
    %{section: section, instructor: %{id: instructor_id}} = ctx

    assert [%{id: ^instructor_id}] = Sections.fetch_instructors(section.slug)
    assert [%{id: ^instructor_id}] = Sections.get_instructors_for_section(section.id)
    assert [^instructor_id] = Sections.get_instructors_for_section(section.id, ids_only: true)

    assert %{} = by_section = Sections.instructors_per_section([section.id])
    assert length(by_section[section.id]) == 1
  end

  test "section listings show real instructors and creators", ctx do
    project = ctx.project

    insert(:section_project_publication,
      section: ctx.section,
      project: project,
      publication: insert(:publication, project: project)
    )

    ctx.section
    |> Ecto.Changeset.change(end_date: DateTime.add(DateTime.utc_now(:second), 1, :day))
    |> Repo.update!()

    assert [section] = Sections.get_active_sections_by_project(project.id)
    assert section.creator =~ "Real|Instructor"
    assert [name] = section.instructors
    assert name =~ "Real|Instructor"

    assert [%{creator: %{name: "Real Instructor"}}] =
             Browse.browse_project_sections(
               project.id,
               %Paging{offset: 0, limit: 10},
               %Sorting{field: :title, direction: :asc}
             )

    assert [section] =
             Browse.browse_sections(
               %Paging{offset: 0, limit: 10},
               %Sorting{field: :title, direction: :asc},
               %BrowseOptions{
                 institution_id: ctx.institution.id,
                 blueprint_id: nil,
                 project_id: nil,
                 text_search: "",
                 active_today: false,
                 filter_status: nil,
                 filter_type: nil
               }
             )

    assert section.instructor_name == ctx.instructor.name
  end

  test "submissions waiting for a score only count real users", ctx do
    submit_activity(ctx.section, ctx.learner, :submitted)

    for user_id <- ctx.synthetic_ids do
      submit_activity(ctx.section, Repo.get!(Oli.Accounts.User, user_id), :submitted)
    end

    assert RecommendedActions.section_scoring_pending_activities_count(ctx.section.id) == 1
  end

  test "certificates of synthetic users are not listed", ctx do
    certificate =
      insert(:certificate, section: ctx.section, requires_instructor_approval: true)

    for user_id <- [ctx.learner.id | ctx.synthetic_ids] do
      insert(:granted_certificate,
        user: Repo.get!(Oli.Accounts.User, user_id),
        certificate: certificate,
        state: :earned
      )
    end

    learner_id = ctx.learner.id

    assert [%{recipient: %{id: ^learner_id}}] =
             Certificates.get_granted_certificates_by_section_id(ctx.section.id)

    assert [%{recipient: %{id: ^learner_id}, total_count: 1}] =
             Certificates.browse_granted_certificates(
               %Paging{offset: 0, limit: 10},
               %Sorting{field: :issued_at, direction: :asc},
               nil,
               ctx.section
             )
  end

  test "certificate emails are only about real users", ctx do
    certificate =
      insert(:certificate, section: ctx.section, requires_instructor_approval: true)

    request_approval = fn user_id ->
      {:ok, granted_certificate} =
        insert(:granted_certificate,
          user: Repo.get!(Oli.Accounts.User, user_id),
          certificate: certificate,
          state: :pending
        )
        |> GrantedCertificates.update_granted_certificate_with_distinction(true)

      granted_certificate
    end

    synthetic = Enum.map(ctx.synthetic_ids, request_approval)
    refute_enqueued(worker: Mailer)

    real = request_approval.(ctx.learner.id)
    assert [%{args: %{"to" => to}}] = all_enqueued(worker: Mailer)
    assert to == ctx.instructor.email

    for granted_certificate <- [real | synthetic] do
      {:ok, _} = GrantedCertificates.update(granted_certificate, %{state: :earned})
    end

    assert GrantedCertificates.certificate_pending_email_notification_count(ctx.section.slug) == 1

    GrantedCertificates.bulk_send_certificate_status_email(
      ctx.section.slug,
      ctx.instructor.email
    )

    assert [%{args: %{"to" => to}}] =
             all_enqueued(worker: Mailer)
             |> Enum.filter(&(&1.args["template"] == "student_approval"))

    assert to == ctx.learner.email
  end

  test "LMS grade updates only list real users", ctx do
    for user_id <- [ctx.learner.id | ctx.synthetic_ids] do
      access =
        insert(:resource_access,
          section: ctx.section,
          user: Repo.get!(Oli.Accounts.User, user_id),
          resource: insert(:resource)
        )

      insert(:lms_grade_update, resource_access: access, result: :not_synced)
    end

    assert [%{user_email: email, total_count: 1}] =
             Core.browse_lms_grade_updates(
               %Paging{offset: 0, limit: 10},
               %Sorting{field: :user_email, direction: :asc},
               %GradeUpdateBrowseOptions{
                 section_id: ctx.section.id,
                 user_id: nil,
                 text_search: nil
               }
             )

    assert email == ctx.learner.email
  end

  defp submit_activity(section, user, lifecycle_state) do
    page = insert(:resource)
    access = insert(:resource_access, section: section, user: user, resource: page)

    insert(:activity_attempt,
      resource_attempt: insert(:resource_attempt, resource_access: access),
      resource: page,
      revision: insert(:revision, resource: page),
      lifecycle_state: lifecycle_state
    )
  end

  defp enroll(section, role, label) do
    users = [
      insert(:user, given_name: "Hidden", family_name: label, hidden: true),
      insert(:user, given_name: "Preview", family_name: label, is_preview: true, author: nil),
      insert(:user, given_name: "Real", family_name: label)
    ]

    for {user, index} <- Enum.with_index(users) do
      {:ok, enrollment} =
        Sections.enroll(user.id, section.id, [ContextRoles.get_role(role)])

      enrollment
      |> Ecto.Changeset.change(inserted_at: DateTime.add(~U[2026-01-01 00:00:00Z], index, :day))
      |> Repo.update!()
    end

    users
  end
end
