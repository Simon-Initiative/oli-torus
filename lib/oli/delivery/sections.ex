defmodule Oli.Delivery.Sections do
  @moduledoc """
  The Sections context.
  """
  import Ecto.Query, warn: false

  alias Oli.Delivery.Sections.MinimalHierarchy
  alias Oli.Delivery.Sections.EnrollmentContextRole
  alias Oli.Repo
  alias Oli.Repo.{Paging, Sorting}
  alias Oli.Utils.Database

  alias Oli.Delivery.{AuthorizationPolicy, Certificates}
  alias Oli.Delivery.Sections

  alias Oli.Delivery.Sections.{
    Section,
    SectionCache,
    RoleDesignation,
    ContainedPage,
    DisplayLabels,
    SectionResource,
    SectionResourceDepot,
    SectionResourceMigration,
    ContainedObjective,
    LinkedActivities,
    SectionsProjectsPublications,
    Enrollment,
    EnrollmentBrowseOptions,
    ObjectiveChildrenProjection,
    EnrollmentContextRole,
    Scheduling,
    MinimalHierarchy
  }

  alias Lti_1p3.Roles.ContextRole
  alias Lti_1p3.DataProviders.EctoProvider
  alias Oli.Lti.Tool.{Deployment, Registration}
  alias Oli.Lti.LaunchIdentity
  alias Oli.Lti.PlatformExternalTools
  alias Oli.Publishing
  alias Oli.Publishing.Publications.Publication
  alias Oli.Delivery.Paywall.Payment
  alias Oli.Resources.Numbering
  alias Oli.Authoring.Course.{Project, ProjectAttributes}
  alias Oli.Delivery.Hierarchy
  alias Oli.Delivery.Hierarchy.HierarchyNode
  alias Oli.Resources.ResourceType
  alias Oli.Publishing.DeliveryResolver
  alias Oli.Resources.Revision
  alias Oli.Publishing.PublishedResource
  alias Oli.Publishing.Publications.{PublicationDiff}
  alias Oli.Accounts.User
  alias Lti_1p3.Roles.ContextRoles
  alias Lti_1p3.Roles.PlatformRoles
  alias Oli.Delivery.Updates.Broadcaster
  alias Oli.Delivery.Sections.EnrollmentBrowseOptions
  alias Oli.Delivery.Sections.PostProcessing
  alias Oli.Utils.Slug
  alias OliWeb.Common.FormatDateTime
  alias Oli.Delivery.PreviousNextIndex
  alias Ecto.Multi
  alias Oli.Analytics.Summary.{ResourcePartResponse, ResourceSummary, StudentResponse}
  alias Oli.Delivery.Attempts.Core.{ResourceAccess, ResourceAttempt}

  alias Oli.Delivery.Metrics
  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Proficiency
  alias Oli.Delivery.Sections.PostProcessing
  alias Oli.Branding.CustomLabels

  require Logger

  @instructor_context_role_id ContextRoles.get_role(:context_instructor).id
  @student_role_id ContextRoles.get_role(:context_learner).id

  @instructor_roles [
    ContextRoles.get_role(:context_instructor),
    ContextRoles.get_role(:context_content_developer)
  ]

  @instructor_role_ids Enum.map(@instructor_roles, & &1.id)
  @context_administrator_role_id ContextRoles.get_role(:context_administrator).id
  @platform_admin_roles [
    PlatformRoles.get_role(:system_administrator),
    PlatformRoles.get_role(:institution_administrator)
  ]
  @platform_admin_role_ids Enum.map(@platform_admin_roles, & &1.id)

  @doc """
  Returns whether a section participates in at least one native experiment.

  This is intended as a cheap delivery-path guard before scheduling experiment work.
  """
  def has_experiment?(section_id) when is_integer(section_id) do
    Repo.exists?(
      from experiment_section in "experiment_sections",
        where: experiment_section.section_id == ^section_id
    )
  end

  def has_experiment?(_section_id), do: false

  @doc """
  Fetches the hidden instructor for a given section. If no hidden instructor exists,
  it creates one.  The "hidden" instructor is a special user account that is used to
  allow admins to access delivery routes.
  """
  def fetch_hidden_instructor(section_id) do
    case ensure_hidden_instructor(section_id) do
      {:ok, %{user: user, token: token}} -> {:ok, {user, token}}
      error -> error
    end
  end

  @doc """
  Ensures a section-scoped hidden instructor exists and returns whether it was created
  or reused. The hidden instructor is a singleton per section.
  """
  def ensure_hidden_instructor(section_id) do
    case from(e in Enrollment,
           join: ecr in EnrollmentContextRole,
           on: ecr.enrollment_id == e.id,
           join: u in assoc(e, :user),
           where:
             e.section_id == ^section_id and
               u.hidden == true and ecr.context_role_id == ^@instructor_context_role_id,
           select: u
         )
         |> Repo.all() do
      [] ->
        create_hidden_instructor(section_id)

      [user | _rest] ->
        user = ensure_hidden_user_research_opt_out(user)
        token = Oli.Accounts.generate_user_session_token(user)
        {:ok, %{user: user, token: token, outcome: :reused}}
    end
  end

  # Creates a hidden instructor account for a given section.
  defp create_hidden_instructor(section_id) do
    Repo.transaction(fn ->
      # Create a new user with the hidden flag set to true
      {:ok, user} =
        Repo.insert(%User{
          hidden: true,
          sub: UUID.uuid4(),
          name: "Admin",
          given_name: "Admin",
          family_name: "User",
          research_opt_out: true,
          email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second),
          email_verified: true,
          age_verified: true
        })

      # Create a new enrollment for the user in the section
      {:ok, _enrollment} =
        Oli.Delivery.Sections.enroll(
          user.id,
          section_id,
          [ContextRoles.get_role(:context_instructor)],
          :enrolled
        )

      token = Oli.Accounts.generate_user_session_token(user)

      # Return the created user and session token
      %{user: user, token: token, outcome: :created}
    end)
  end

  defp ensure_hidden_user_research_opt_out(%User{research_opt_out: true} = user), do: user

  defp ensure_hidden_user_research_opt_out(%User{} = user) do
    {:ok, user} =
      user
      |> Ecto.Changeset.change(research_opt_out: true)
      |> Repo.update()

    user
  end

  @doc "Whether this user currently has an active membership in the section."
  def active_member?(section_id, user_id) do
    Repo.exists?(
      from e in Enrollment,
        join: s in assoc(e, :section),
        where:
          e.section_id == ^section_id and e.user_id == ^user_id and e.status == :enrolled and
            s.status == :active
    )
  end

  @doc "Active enrollments eligible for LMS grade delivery. Unknown observations keep legacy passback working."
  def grade_passback_enrollments do
    from e in Enrollment, where: e.status == :enrolled and e.lms_membership_status != :inactive
  end

  @doc "Checks live LMS grade delivery eligibility immediately before dispatch."
  def lms_grade_eligible?(section_id, user_id) do
    Repo.exists?(
      from e in grade_passback_enrollments(),
        where: e.section_id == ^section_id and e.user_id == ^user_id
    )
  end

  @doc "Whether roster synchronization withdrew this user's current section membership."
  def roster_withdrawn?(section_id, user_id) do
    Repo.exists?(
      from e in Enrollment,
        where: e.section_id == ^section_id and e.user_id == ^user_id and e.status == :unenrolled
    )
  end

  @doc "Locks the enrollment for an attempt transaction so a concurrent withdrawal has a defined order."
  def lock_attempt_enrollment_status(slug, user_id) do
    Repo.one(
      from e in Enrollment,
        join: s in assoc(e, :section),
        where: s.slug == ^slug and e.user_id == ^user_id,
        select: e.status,
        lock: fragment("FOR NO KEY UPDATE OF ?", e)
    )
  end

  @valid_contexts ~w(context_administrator context_content_developer context_instructor context_learner context_mentor context_manager context_member context_officer)a
  @doc "Lists students for the existing roster or an explicit enrollment status, including :all."
  def enrolled_students(section_slug, context_roles \\ @valid_contexts, status \\ :current_roster)
      when is_list(context_roles) do
    section = get_section_by_slug(section_slug) |> Repo.preload(:lti_1p3_deployment)

    context_ids = Enum.map(context_roles, &Lti_1p3.Roles.ContextRoles.get_role(&1).id)

    filter =
      case status do
        :current_roster -> dynamic([e], e.status != :unenrolled)
        :all -> true
        selected -> dynamic([e], e.status == ^selected)
      end

    from(e in Enrollment,
      join: s in assoc(e, :section),
      join: ecr in assoc(e, :context_roles),
      join: u in assoc(e, :user),
      left_join: p in Payment,
      on: p.enrollment_id == e.id and not is_nil(p.application_date),
      where: s.slug == ^section_slug,
      where: ecr.id in ^context_ids,
      where: ^filter,
      select: {u, ecr.id, e, p},
      preload: [:context_roles, user: :platform_roles],
      distinct: u.id
    )
    |> Repo.all()
    |> Enum.map(fn {user, context_role_id, enrollment, payment} ->
      Map.merge(user, %{
        enrollment_status: enrollment.status,
        enrollment_date: enrollment.inserted_at,
        user_role_id: context_role_id,
        payment_status:
          Paywall.summarize_access(
            enrollment.user,
            section,
            context_role_id,
            enrollment,
            payment
          ).reason,
        payment_date: if(!is_nil(payment), do: payment.application_date, else: nil)
      })
    end)
  end

  def enrolled_student_ids(section_slug) do
    from(e in Enrollment,
      join: s in assoc(e, :section),
      join: ecr in assoc(e, :context_roles),
      join: u in assoc(e, :user),
      where: s.slug == ^section_slug and e.status == :enrolled and ecr.id == @student_role_id,
      select: u.id
    )
    |> Repo.all()
  end

  @doc """
  Returns user IDs that should be excluded from instructor-dashboard progress aggregation.

  Excluded users are:
  - non-learner context roles (`context_instructor`, `context_content_developer`, `context_administrator`)
  - learners whose enrollment status is not `:enrolled` (e.g. suspended)
  """
  def excluded_progress_user_ids(section_id) do
    %{excluded_user_ids: excluded_user_ids} = progress_aggregation_inputs(section_id)
    excluded_user_ids
  end

  @doc """
  Returns user IDs included in instructor-dashboard progress aggregation.

  Included users are enrolled learners that do not also carry non-learner
  context roles (`context_instructor`, `context_content_developer`,
  `context_administrator`) in the section.
  """
  def progress_user_ids(section_id) do
    %{included_user_ids: included_user_ids} = progress_aggregation_inputs(section_id)
    included_user_ids
  end

  @doc """
  Returns the count of active learner users included in instructor-dashboard
  progress aggregation.

  Included users are enrolled learners that do not also carry non-learner
  context roles (`context_instructor`, `context_content_developer`,
  `context_administrator`) in the section.
  """
  def count_progress_users(section_id) do
    %{included_user_count: included_user_count} = progress_aggregation_inputs(section_id)
    included_user_count
  end

  @doc """
  Returns inputs used by instructor-dashboard progress aggregation using a single
  enrollment-role query.
  """
  def progress_aggregation_inputs(section_id) do
    non_learner_role_ids = @instructor_role_ids ++ [@context_administrator_role_id]

    rows =
      from(e in Enrollment,
        join: learner_role in EnrollmentContextRole,
        on: learner_role.enrollment_id == e.id,
        where: e.section_id == ^section_id,
        group_by: [e.user_id, e.status],
        select: %{
          user_id: e.user_id,
          enrollment_status: e.status,
          has_learner_role:
            fragment("bool_or(? = ?)", learner_role.context_role_id, ^@student_role_id),
          has_non_learner_role:
            fragment("bool_or(? = ANY(?))", learner_role.context_role_id, ^non_learner_role_ids)
        }
      )
      |> Repo.all()

    Enum.reduce(
      rows,
      %{excluded_user_ids: [], included_user_ids: [], included_user_count: 0},
      fn row, acc ->
        included? =
          row.enrollment_status == :enrolled and row.has_learner_role and
            not row.has_non_learner_role

        excluded? =
          row.has_non_learner_role or
            (row.has_learner_role and row.enrollment_status != :enrolled)

        acc =
          if included? do
            %{
              acc
              | included_user_ids: [row.user_id | acc.included_user_ids],
                included_user_count: acc.included_user_count + 1
            }
          else
            acc
          end

        if excluded?,
          do: %{acc | excluded_user_ids: [row.user_id | acc.excluded_user_ids]},
          else: acc
      end
    )
  end

  @doc """
  Returns the enrollments for a given section and list of emails,
  limited to independent learner users.
  """
  def get_independent_enrollments_by_emails(section_slug, emails) do
    from(e in Enrollment,
      join: s in assoc(e, :section),
      join: u in assoc(e, :user),
      where: s.slug == ^section_slug and u.email in ^emails and u.independent_learner == true,
      preload: [:user]
    )
    |> Repo.all()
  end

  def browse_enrollments_query(
        %Section{id: section_id},
        %Paging{limit: limit, offset: offset},
        %Sorting{field: field, direction: direction},
        %EnrollmentBrowseOptions{} = options
      ) do
    filter_by_role =
      case options do
        %EnrollmentBrowseOptions{is_instructor: true, is_student: true} ->
          true

        %EnrollmentBrowseOptions{is_student: true} ->
          dynamic(
            [u, e],
            fragment(
              "(NOT EXISTS (SELECT 1 FROM enrollments_context_roles r WHERE r.enrollment_id = ? AND r.context_role_id = ANY(?)))",
              e.id,
              ^@instructor_role_ids
            )
          )

        %EnrollmentBrowseOptions{is_instructor: true} ->
          dynamic(
            [u, e],
            fragment(
              "(EXISTS (SELECT 1 FROM enrollments_context_roles r WHERE r.enrollment_id = ? AND r.context_role_id = ANY(?)))",
              e.id,
              ^@instructor_role_ids
            )
          )

        _ ->
          true
      end

    filter_by_text =
      if options.text_search == "" or is_nil(options.text_search) do
        true
      else
        dynamic(
          [s, _],
          ilike(s.name, ^"%#{options.text_search}%") or
            ilike(s.email, ^"%#{options.text_search}%") or
            ilike(s.given_name, ^"%#{options.text_search}%") or
            ilike(s.family_name, ^"%#{options.text_search}%") or
            ilike(s.name, ^"#{options.text_search}") or
            ilike(s.email, ^"#{options.text_search}") or
            ilike(s.given_name, ^"#{options.text_search}") or
            ilike(s.family_name, ^"#{options.text_search}")
        )
      end

    learner_filter =
      case options.require_learner do
        true ->
          dynamic(
            [_, e],
            exists(
              from r in EnrollmentContextRole,
                select: 1,
                where:
                  r.enrollment_id == parent_as(:enrollment).id and
                    r.context_role_id == ^@student_role_id
            )
          )

        _ ->
          true
      end

    membership_filter =
      case options.status do
        :all -> true
        nil -> dynamic([_, e], e.status != :unenrolled)
        status -> dynamic([_, e], e.status == ^status)
      end

    query =
      User
      |> join(:left, [u], e in Enrollment, as: :enrollment, on: u.id == e.user_id)
      |> join(:left, [_, e], p in Payment, on: p.enrollment_id == e.id)
      |> where(^filter_by_text)
      |> where(^filter_by_role)
      |> where(^membership_filter)
      |> where(^learner_filter)
      |> where([u, e], e.section_id == ^section_id)
      |> limit(^limit)
      |> offset(^offset)
      |> group_by([u, e, p], [e.id, u.id, p.id])
      |> select([u, _], u)
      |> select_merge([_, e, p], %{
        total_count: fragment("count(*) OVER()"),
        enrollment_date: e.inserted_at,
        payment_date: p.application_date,
        payment_id: p.id,
        enrollment_status: e.status
      })

    case field do
      :enrollment_date ->
        order_by(query, [_, e, _], {^direction, e.inserted_at})

      :payment_date ->
        order_by(query, [_, _, p], {^direction, p.application_date})

      :payment_id ->
        order_by(query, [_, _, p], {^direction, p.id})

      :name ->
        order_by(query, [u, _, _], [{^direction, u.family_name}, {^direction, u.given_name}])

      _ ->
        order_by(query, [u, _, _], {^direction, field(u, ^field)})
    end
  end

  def browse_enrollments(
        %Section{id: _section_id} = section,
        %Paging{limit: _limit, offset: _offset} = paging,
        %Sorting{field: _field, direction: _direction} = sorting,
        %EnrollmentBrowseOptions{} = options
      ) do
    browse_enrollments_query(
      section,
      paging,
      sorting,
      options
    )
    |> Repo.all()
  end

  def browse_enrollments_with_context_roles(
        %Section{id: _section_id} = section,
        %Paging{limit: _limit, offset: _offset} = paging,
        %Sorting{field: _field, direction: _direction} = sorting,
        %EnrollmentBrowseOptions{} = options
      ) do
    browse_enrollments_query(
      section,
      paging,
      sorting,
      options
    )
    |> where(
      ^case options.status do
        nil -> dynamic([_, e], e.status != :suspended)
        _ -> true
      end
    )
    |> join(:left, [_, e, p], ecr in EnrollmentContextRole, on: ecr.enrollment_id == e.id)
    |> group_by([_, _, _, ecr], [ecr.context_role_id])
    |> preload([u], :platform_roles)
    |> select_merge([u, e, p, ecr], %{
      context_role_id: ecr.context_role_id,
      payment: p,
      enrollment: e
    })
    |> Repo.all()
  end

  @doc """
  Determines the user roles (student / instructor) in a given section
  """
  def get_user_roles(%User{} = user, section_slug) do
    user |> AuthorizationPolicy.resolve(section_slug) |> get_user_roles()
  end

  @doc "Returns the delivery display flags for a resolved membership."
  def get_user_roles(%{roles: roles}) do
    %{
      is_instructor?: :instructor in roles or :content_developer in roles,
      is_student?: :student in roles
    }
  end

  @doc """
  Determines if a user is an instructor in a given section.
  """
  def is_instructor?(%User{id: id} = user, section_slug) do
    is_enrolled?(id, section_slug) && has_instructor_role?(user, section_slug)
  end

  def is_instructor?(_, _) do
    false
  end

  @doc """
  Determines if user has instructor role.
  Instructor roles are:
  - context_instructor
  - context_content_developer
  """
  def has_instructor_role?(%User{} = user, section_slug) do
    ContextRoles.has_roles?(user, section_slug, @instructor_roles, :any)
  end

  @doc """
    Get the user's role in a given section.
  """

  def get_user_role_from_enrollment(enrollment) do
    enrollment
    |> Repo.preload(:context_roles)
    |> Map.get(:context_roles)
    |> List.first()
    |> Map.get(:id)
  end

  @doc """
  Determines if a user is a platform (institution) instructor.
  """
  def is_institution_instructor?(%User{} = user) do
    PlatformRoles.has_roles?(
      user,
      [
        PlatformRoles.get_role(:institution_instructor)
      ],
      :any
    )
  end

  @doc """
  Can a user create independent, enrollable sections through OLI's LMS?
  """
  def is_independent_instructor?(%User{} = user) do
    user.can_create_sections
  end

  def is_independent_instructor?(_), do: false

  @doc """
  Checks for an LMS administrator of the section's deployment institution or a section context administrator.
  """
  def is_admin?(%User{} = user, section_slug) do
    platform_admin_for_section?(user, section_slug) ||
      ContextRoles.has_role?(user, section_slug, ContextRoles.get_role(:context_administrator))
  end

  def is_admin?(_, _) do
    false
  end

  @doc "Checks the user's current LMS administrator role and institution against the section's deployment."
  def platform_admin_for_section?(%User{id: user_id}, section_slug) do
    Repo.exists?(platform_admin_query(user_id, section_slug))
  end

  @doc "Institution-scoped LMS administrator check for standalone and embedded queries."
  def platform_admin_query(user_id, section_slug) do
    from section in Section,
      join: deployment in assoc(section, :lti_1p3_deployment),
      join: u in User,
      on: u.lti_institution_id == deployment.institution_id,
      join: role in assoc(u, :platform_roles),
      where:
        u.id == ^user_id and section.slug == ^section_slug and
          role.id in ^@platform_admin_role_ids,
      select: 1
  end

  @doc """
  Determines if a user is a platform (institution) administrator.
  """
  def is_institution_admin?(%User{} = user) do
    PlatformRoles.has_roles?(user, @platform_admin_roles, :any)
  end

  @doc """
  Ensures a user is permitted to enroll in a section based on section delivery mode.

  - Open-and-free sections only allow independent learners.
  - LTI (non open-and-free) sections only allow LMS users.
  """
  @spec ensure_enrollment_allowed(User.t(), Section.t()) ::
          :ok | {:error, :non_independent_user} | {:error, :independent_learner_not_allowed}
  def ensure_enrollment_allowed(%User{} = user, %Section{open_and_free: true}) do
    if user.independent_learner do
      :ok
    else
      {:error, :non_independent_user}
    end
  end

  def ensure_enrollment_allowed(%User{} = user, %Section{open_and_free: false}) do
    if user.independent_learner do
      {:error, :independent_learner_not_allowed}
    else
      :ok
    end
  end

  @doc """
  Validates a batch enrollment into a section based on delivery mode.

  When the section is open-and-free, every user in the list must be an independent learner.
  When the section is LTI (non open-and-free), no user in the list may be an independent learner.
  """
  @spec ensure_batch_enrollment_allowed(list(), Section.t()) ::
          :ok
          | {:error, {:non_independent_users, [integer()]}}
          | {:error, {:independent_learner_not_allowed, [integer()]}}
  def ensure_batch_enrollment_allowed(user_entries, %Section{open_and_free: true}) do
    user_entries
    |> normalize_user_ids()
    |> case do
      [] -> :ok
      user_ids -> validate_independent_users(user_ids)
    end
  end

  def ensure_batch_enrollment_allowed(user_entries, %Section{open_and_free: false}) do
    user_entries
    |> normalize_user_ids()
    |> case do
      [] -> :ok
      user_ids -> validate_non_independent_users(user_ids)
    end
  end

  defp validate_independent_users(user_ids) do
    non_independent_ids =
      from(u in User,
        where: u.id in ^user_ids and u.independent_learner == false,
        select: u.id
      )
      |> Repo.all()

    case non_independent_ids do
      [] -> :ok
      ids -> {:error, {:non_independent_users, ids}}
    end
  end

  defp validate_non_independent_users(user_ids) do
    independent_ids =
      from(u in User,
        where: u.id in ^user_ids and u.independent_learner == true,
        select: u.id
      )
      |> Repo.all()

    case independent_ids do
      [] -> :ok
      ids -> {:error, {:independent_learner_not_allowed, ids}}
    end
  end

  defp normalize_user_ids(user_entries) do
    user_entries
    |> List.wrap()
    |> Enum.map(fn
      %User{id: id} ->
        id

      %{id: id} ->
        id

      id when is_integer(id) ->
        id

      id when is_binary(id) ->
        case Integer.parse(id) do
          {value, ""} -> value
          _ -> nil
        end

      _ ->
        nil
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  @doc """
  Enrolls a user or users in a course section
  ## Examples
      iex> enroll(user_id, section_id, [%ContextRole{}])
      {:ok, %Enrollment{}} # Inserted or updated with success

      iex> enroll(user_id, section_id, :open_and_free)
      {:error, changeset} # Something went wrong
  """
  @spec enroll(list(number()), number(), [%ContextRole{}]) :: {:ok, list(%Enrollment{})}
  def enroll(user_ids, section_id, context_roles, status \\ :enrolled)

  def enroll(user_ids, section_id, context_roles, status) do
    Oli.Delivery.Enrollments.track(section_id, List.wrap(user_ids), "local_enrollment", nil, fn ->
      do_enroll(user_ids, section_id, context_roles, status)
    end)
  end

  defp do_enroll(user_ids, section_id, context_roles, status) when is_list(user_ids) do
    Repo.transaction(fn ->
      context_roles = EctoProvider.Marshaler.to(context_roles)
      date = DateTime.utc_now() |> DateTime.truncate(:second)

      # Insert all the enrollments at the same time
      enrollments =
        Enum.map(
          user_ids,
          &%{
            user_id: &1,
            section_id: section_id,
            inserted_at: date,
            updated_at: date,
            status: status,
            managed_by: :torus,
            state: %{}
          }
        )

      {_cont, enrollments} =
        Repo.insert_all(Enrollment, enrollments,
          returning: [:id],
          conflict_target: [:user_id, :section_id],
          on_conflict: {:replace, [:managed_by]}
        )

      # Insert the enrollment context roles at the same time based on the previously created enrollments
      enrollment_context_roles =
        Enum.reduce(context_roles, [], fn role, enrollment_context_roles ->
          Enum.map(enrollments, &%{enrollment_id: &1.id, context_role_id: role.id}) ++
            enrollment_context_roles
        end)

      Repo.insert_all(EnrollmentContextRole, enrollment_context_roles,
        on_conflict: :nothing,
        conflict_target: [:enrollment_id, :context_role_id]
      )

      {:ok, enrollments}
    end)
  end

  defp do_enroll(user_id, section_id, context_roles, status) do
    context_roles = EctoProvider.Marshaler.to(context_roles)

    case Repo.one(
           from(e in Enrollment,
             preload: [:context_roles],
             where: e.user_id == ^user_id and e.section_id == ^section_id,
             select: e
           )
         ) do
      # Enrollment doesn't exist, we are creating it
      nil -> %Enrollment{user_id: user_id, section_id: section_id, status: status}
      # Enrollment exists, we are potentially just updating it
      e -> e
    end
    |> Enrollment.changeset(%{section_id: section_id, status: status})
    |> Ecto.Changeset.put_change(:managed_by, :torus)
    |> Ecto.Changeset.put_assoc(:context_roles, context_roles)
    |> Repo.insert_or_update()
  end

  @doc """
  Ensures a user has an active learner enrollment in a section.

  The enrollment row and learner role mapping are created idempotently and the
  existing enrollment is reactivated when it is not currently `:enrolled`.
  """
  @spec ensure_student_enrollment(number(), number()) ::
          {:ok, %{enrollment: Enrollment.t(), outcome: :created | :reused}}
          | {:error, term()}
  def ensure_student_enrollment(user_id, section_id) do
    Oli.Delivery.Enrollments.track(section_id, [user_id], "learner_enrollment", nil, fn ->
      do_ensure_student_enrollment(user_id, section_id)
    end)
  end

  defp do_ensure_student_enrollment(user_id, section_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.transaction(fn ->
      {count, rows} =
        Repo.insert_all(
          Enrollment,
          [
            %{
              user_id: user_id,
              section_id: section_id,
              inserted_at: now,
              updated_at: now,
              status: :enrolled,
              managed_by: :torus,
              state: %{}
            }
          ],
          returning: [:id],
          on_conflict: :nothing,
          conflict_target: [:user_id, :section_id]
        )

      {enrollment_id, outcome} =
        case {count, rows} do
          {1, [%{id: id}]} ->
            {id, :created}

          _ ->
            enrollment =
              Repo.one!(
                from e in Enrollment,
                  where: e.user_id == ^user_id and e.section_id == ^section_id,
                  lock: "FOR UPDATE"
              )

            if enrollment.status != :enrolled do
              enrollment
              |> Enrollment.changeset(%{status: :enrolled})
              |> Repo.update!()
            end

            {enrollment.id, :reused}
        end

      Repo.insert_all(
        EnrollmentContextRole,
        [%{enrollment_id: enrollment_id, context_role_id: @student_role_id}],
        on_conflict: :nothing,
        conflict_target: [:enrollment_id, :context_role_id]
      )

      enrollment =
        Enrollment
        |> Repo.get!(enrollment_id)
        |> Repo.preload(:context_roles)

      {:ok, %{enrollment: enrollment, outcome: outcome}}
    end)
    |> case do
      {:ok, {:ok, result}} -> {:ok, result}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Unenrolls a user from a section by removing the provided context roles.
  If no context roles are provided, no change is made. If all context roles
  are removed from the user, the enrollment is marked as suspended.

  To unenroll a student, use unenroll_learner/2
  """
  def unenroll(user_id, section_id, context_roles) do
    Oli.Delivery.Enrollments.track(section_id, [user_id], "manual_unenroll", nil, fn ->
      do_unenroll(user_id, section_id, context_roles)
    end)
  end

  defp do_unenroll(user_id, section_id, context_roles) do
    from(e in Enrollment,
      preload: [:context_roles],
      where: e.user_id == ^user_id,
      where: e.section_id == ^section_id,
      select: e
    )
    |> Repo.one()
    |> case do
      nil ->
        # Enrollment not found
        {:error, nil}

      enrollment ->
        context_roles = EctoProvider.Marshaler.to(context_roles)

        MapSet.difference(MapSet.new(enrollment.context_roles), MapSet.new(context_roles))
        |> MapSet.to_list()
        |> case do
          [] ->
            enrollment
            |> Enrollment.changeset(%{status: :suspended})
            |> Repo.update()

          other_context_roles ->
            enrollment
            |> Enrollment.changeset(%{section_id: section_id})
            |> Ecto.Changeset.put_assoc(:context_roles, other_context_roles)
            |> Repo.update()
        end
    end
  end

  @doc """
  Unenrolls a student from a section by removing the :context_learner role. If this is their only context_role, the enrollment is marked as suspended.
  """
  def unenroll_learner(user_id, section_id) do
    unenroll(user_id, section_id, [ContextRoles.get_role(:context_learner)])
  end

  @doc """
  Re-enrolls a student in a section by marking the enrollment as enrolled again.
  """
  def re_enroll_learner(user_id, section_id) do
    Oli.Delivery.Enrollments.track(section_id, [user_id], "manual_reenroll", nil, fn ->
      do_re_enroll_learner(user_id, section_id)
    end)
  end

  @doc "Checks the current dashboard actor under the same section lock used by roster sync."
  def change_learner_status(actor, %Section{} = section, user_id, action)
      when action in [:unenroll, :reenroll] do
    {mechanism, status} =
      case action do
        :unenroll -> {"manual_unenroll", :enrolled}
        :reenroll -> {"manual_reenroll", :suspended}
      end

    Oli.Delivery.Enrollments.track(section.id, [user_id], mechanism, actor, fn ->
      with :ok <- AuthorizationPolicy.authorize_current(actor, :manage_enrollments, section),
           %Enrollment{} <- learner_enrollment(section.id, user_id, status) do
        case action do
          :unenroll -> do_unenroll(user_id, section.id, [ContextRoles.get_role(:context_learner)])
          :reenroll -> do_re_enroll_learner(user_id, section.id)
        end
      else
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  @doc "Finds a learner in the requested active section and enrollment state."
  def learner_enrollment(section_id, user_id, status) do
    Repo.one(
      from e in Enrollment,
        join: s in assoc(e, :section),
        join: role in assoc(e, :context_roles),
        where:
          s.id == ^section_id and s.status == :active and e.user_id == ^user_id and
            e.status == ^status and role.id == ^@student_role_id
    )
  end

  defp do_re_enroll_learner(user_id, section_id) do
    case Repo.get_by(Enrollment, user_id: user_id, section_id: section_id, status: :suspended) do
      nil ->
        # Enrollment not found
        {:error, :not_found}

      enrollment ->
        enrollment
        |> Enrollment.changeset(%{status: :enrolled})
        |> Repo.update()
    end
  end

  @doc """
  Determines if a particular user is enrolled in a section.

  """
  def is_enrolled?(user_id, section_slug) do
    query =
      from(
        e in Enrollment,
        join: s in Section,
        on: e.section_id == s.id,
        where:
          e.user_id == ^user_id and s.slug == ^section_slug and s.status == :active and
            e.status == :enrolled
      )

    case Repo.one(query) do
      nil -> false
      _ -> true
    end
  end

  @doc """
  Determines if a particular user has an enrollment record in a section.

  """
  def has_enrollment?(user_id, section_slug) do
    query =
      from(
        e in Enrollment,
        join: s in Section,
        on: e.section_id == s.id,
        where: e.user_id == ^user_id and s.slug == ^section_slug
      )

    case Repo.one(query) do
      nil -> false
      _ -> true
    end
  end

  @doc """
  Returns a listing of all enrollments for a given section.

  """
  def list_enrollments(section_slug) do
    query =
      from(
        e in Enrollment,
        join: s in Section,
        on: e.section_id == s.id,
        where: s.slug == ^section_slug and s.status == :active and e.status == :enrolled,
        preload: [:user, :context_roles],
        select: e
      )

    Repo.all(query)
  end

  @doc """
  Returns the count of enrollments for a given section.
  By default it returns the students count, but we can get more roles by providing
  a list of lt1_1p3_context_roles ids as a second argument
  """
  def count_enrollments(section_slug, role_ids \\ [4]) do
    query =
      from(
        e in Enrollment,
        join: s in Section,
        on: e.section_id == s.id,
        join: e_cr in EnrollmentContextRole,
        on: e.id == e_cr.enrollment_id,
        join: cr in Lti_1p3.DataProviders.EctoProvider.ContextRole,
        on: e_cr.context_role_id == cr.id,
        where:
          s.slug == ^section_slug and cr.id in ^role_ids and
            e.status == :enrolled,
        select: count(e.id, :distinct)
      )

    Repo.one(query)
  end

  @doc """
  Returns true if there is student data associated to the given section.
  """
  def has_student_data?(section_slug) do
    query =
      from(
        summary in Oli.Analytics.Summary.ResourceSummary,
        join: s in Section,
        on: summary.section_id == s.id,
        where: s.slug == ^section_slug,
        select: summary
      )

    Repo.aggregate(query, :count, :id) > 0
  end

  @doc """
  Returns the enrollment for a given section and user.
  The `filter_by_status` boolean option is used to filter the enrollment by status
  (enrollment status = :enrolled and section status = :active).
  """
  def get_enrollment(section_slug, user_id, opts \\ [filter_by_status: true]) do
    maybe_filter_by_status =
      if opts[:filter_by_status] do
        dynamic([e, s], e.status == :enrolled and s.status == :active)
      else
        true
      end

    query =
      from(
        e in Enrollment,
        join: s in Section,
        on: e.section_id == s.id,
        where: e.user_id == ^user_id and s.slug == ^section_slug,
        where: ^maybe_filter_by_status,
        select: e
      )

    Repo.one(query)
  end

  @doc """
  Returns the base project slug and active enrollment needed to render alternatives
  in a section.
  """
  def get_alternatives_render_context(section_id, nil) do
    from(
      section in Section,
      join: project in Project,
      on: project.id == section.base_project_id,
      where: section.id == ^section_id,
      select: {project.slug, nil}
    )
    |> Repo.one()
  end

  def get_alternatives_render_context(section_id, user_id) do
    enrollment_join =
      dynamic(
        [section, _project, enrollment],
        enrollment.section_id == section.id and enrollment.user_id == ^user_id and
          enrollment.status == :enrolled and section.status == :active
      )

    from(
      section in Section,
      join: project in Project,
      on: project.id == section.base_project_id,
      left_join: enrollment in Enrollment,
      on: ^enrollment_join,
      where: section.id == ^section_id,
      select: {project.slug, enrollment}
    )
    |> Repo.one()
  end

  @doc "Updates enrollment state, recording material status changes in the lifecycle history."
  def update_enrollment(%Enrollment{} = e, attrs)
      when is_map_key(attrs, :status) or is_map_key(attrs, "status") do
    Oli.Delivery.Enrollments.track(e.section_id, [e.user_id], "status_change", nil, fn ->
      Repo.get!(Enrollment, e.id) |> Enrollment.changeset(attrs) |> Repo.update()
    end)
  end

  def update_enrollment(%Enrollment{} = e, attrs),
    do: e |> Enrollment.changeset(attrs) |> Repo.update()

  @doc """
  Updates the status of the enrollments for a given section and a list of user emails.
  """
  def bulk_update_enrollment_status(section_slug, emails, new_status) do
    case get_section_by_slug(section_slug) do
      nil ->
        {0, nil}

      section ->
        ids = Repo.all(from u in User, where: u.email in ^emails, select: u.id)

        {:ok, result} =
          Oli.Delivery.Enrollments.track(section.id, ids, "bulk_status_change", nil, fn ->
            {:ok,
             Repo.update_all(
               from(e in Enrollment, where: e.section_id == ^section.id and e.user_id in ^ids),
               set: [status: new_status]
             )}
          end)

        result
    end
  end

  @doc """
  Returns a listing of all open and free sections for a given user,
  ordered by the most recently enrolled.
  """
  def list_user_open_and_free_sections(%{id: user_id} = _user) do
    query =
      from(
        s in Section,
        join: e in Enrollment,
        on: e.section_id == s.id,
        where:
          e.user_id == ^user_id and s.open_and_free == true and s.status == :active and
            e.status == :enrolled,
        order_by: [desc: e.inserted_at],
        select: s
      )

    Repo.all(query)
  end

  @doc """
  Returns a listing of all enrolled or suspended sections for a given user.
  """
  def list_user_enrolled_sections(%{id: user_id} = _user) do
    query =
      from(
        s in Section,
        join: e in Enrollment,
        on: e.section_id == s.id,
        where:
          e.user_id == ^user_id and s.status == :active and
            e.status in [:enrolled, :suspended],
        select: s
      )

    Repo.all(query)
  end

  @doc """
  Returns the titles of active LTI course sections that the given user is currently enrolled in.
  """
  @spec list_user_enrolled_lti_section_titles(%User{}) :: [String.t()]
  def list_user_enrolled_lti_section_titles(%User{id: user_id}) do
    from(
      s in Section,
      join: e in Enrollment,
      on: e.section_id == s.id,
      where:
        e.user_id == ^user_id and s.status == :active and e.status == :enrolled and
          not is_nil(s.lti_1p3_deployment_id),
      distinct: true,
      order_by: [asc: s.title],
      select: s.title
    )
    |> Repo.all()
  end

  @doc """
  Returns the list of sections.
  ## Examples
      iex> list_sections()
      [%Section{}, ...]
  """
  def list_sections do
    Repo.all(Section)
  end

  @doc """
  List all sections of type blueprint.
  """
  def list_blueprint_sections do
    list_by_type(:blueprint)
  end

  @doc """
  List all sections of type enrollable.
  """
  def list_enrollable_sections do
    list_by_type(:enrollable)
  end

  defp list_by_type(type) do
    Repo.all(
      from(
        s in Section,
        where: s.type == ^type,
        select: s
      )
    )
  end

  @doc """
  Returns the list of open and free sections.
  ## Examples
      iex> list_open_and_free_sections()
      [%Section{}, ...]
  """
  def list_open_and_free_sections() do
    Repo.all(
      from(
        s in Section,
        where: s.open_and_free == true and s.status == :active,
        select: s
      )
    )
  end

  @doc """
  Gets a single section.
  Raises `Ecto.NoResultsError` if the Section does not exist.
  ## Examples
      iex> get_section!(123)
      %Section{}
      iex> get_section!(456)
      ** (Ecto.NoResultsError)
  """
  def get_section!(id), do: Repo.get!(Section, id)

  @doc """
  Gets a single section with preloaded associations.
  Raises `Ecto.NoResultsError` if the Section does not exist.
  ## Examples
      iex> get_section_preloaded!(123)
      %Section{}
      iex> get_section_preloaded!(456)
      ** (Ecto.NoResultsError)
  """
  def get_section_preloaded!(id) do
    from(s in Section,
      left_join: b in assoc(s, :brand),
      where: s.id == ^id,
      preload: [brand: b]
    )
    |> Repo.one!()
  end

  @doc """
  Gets a single section by query parameter
  ## Examples
      iex> get_section_by(slug: "123")
      %Section{}
      iex> get_section_by(slug: "111")
      nil
  """
  def get_section_by(clauses) do
    Repo.get_by(Section, clauses)
  end

  @doc """
  Gets a single section by slug and preloads associations
  ## Examples
      iex> get_section_by_slug"123")
      %Section{}
      iex> get_section_by_slug("111")
      nil
  """
  def get_section_by_slug(slug) do
    from(s in Section,
      left_join: b in assoc(s, :brand),
      left_join: d in assoc(s, :lti_1p3_deployment),
      left_join: r in assoc(d, :registration),
      left_join: i in assoc(d, :institution),
      left_join: default_brand in assoc(i, :default_brand),
      left_join: blueprint in assoc(s, :blueprint),
      where: s.slug == ^slug,
      preload: [
        brand: b,
        lti_1p3_deployment: {d, institution: {i, default_brand: default_brand}},
        blueprint: blueprint
      ]
    )
    |> Repo.one()
  end

  @doc """
  Returns `{institution_id, research_consent}` for a section slug in a single
  query (joining its institution), or nil when the slug is unknown.

  `institution_id` is nil when the section has no associated institution. Used
  by research consent routing to resolve the authoritative setting without
  loading the full section.
  """
  def get_section_research_consent_by_slug(slug) do
    from(s in Section,
      left_join: i in Oli.Institutions.Institution,
      on: i.id == s.institution_id,
      where: s.slug == ^slug,
      select: {s.institution_id, i.research_consent}
    )
    |> Repo.one()
  end

  @doc """
  Gets a single section by slug with base_project preloaded.
  ## Examples
      iex> get_section_by_slug_with_base_project("123")
      %Section{}
      iex> get_section_by_slug_with_base_project("111")
      nil
  """
  def get_section_by_slug_with_base_project(slug) do
    from(s in Section,
      left_join: b in assoc(s, :brand),
      left_join: d in assoc(s, :lti_1p3_deployment),
      left_join: r in assoc(d, :registration),
      left_join: i in assoc(d, :institution),
      left_join: default_brand in assoc(i, :default_brand),
      left_join: blueprint in assoc(s, :blueprint),
      left_join: bp in assoc(s, :base_project),
      where: s.slug == ^slug,
      preload: [
        brand: b,
        lti_1p3_deployment: {d, institution: {i, default_brand: default_brand}},
        blueprint: blueprint,
        base_project: bp
      ]
    )
    |> Repo.one()
  end

  @doc """
  Gets a single section by id with `base_project` preloaded, in one query.

  Returns `nil` when no section matches.
  """
  def get_section_with_base_project(id) do
    from(s in Section,
      left_join: bp in assoc(s, :base_project),
      where: s.id == ^id,
      preload: [base_project: bp]
    )
    |> Repo.one()
  end

  @doc """
  Gets a section using the given LTI params

  ## Examples
      iex> get_section_from_lti_params(lti_params)
      %Section{}
      iex> get_section_from_lti_params(lti_params)
      nil
  """
  def get_section_from_lti_params(lti_params, opts \\ []) do
    case LaunchIdentity.from_claims(lti_params) do
      {:ok, identity} -> get_section_for_launch(identity, opts)
      :error -> nil
    end
  end

  @doc """
  Returns the active section of one launch identity.

  Every part of the identity is matched, deployment included: two deployments of the same
  registration can carry the same context id, and each owns its own section.
  """
  def get_section_for_launch(%LaunchIdentity{} = identity, opts \\ []) do
    query =
      from(s in Section,
        join: d in Deployment,
        on: s.lti_1p3_deployment_id == d.id,
        join: r in Registration,
        on: d.registration_id == r.id,
        where:
          s.context_id == ^identity.context_id and s.status == :active and
            r.issuer == ^identity.issuer and r.client_id == ^identity.client_id and
            d.deployment_id == ^identity.deployment_id,
        order_by: [asc: :id],
        limit: 1,
        select: s
      )

    # Keep the section ahead of the user and enrollment in the launch/apply lock order.
    case opts[:lock] do
      true -> Repo.one(lock(query, [s], fragment("FOR UPDATE OF ?", s)))
      _ -> Repo.one(query)
    end
  end

  @doc """
  Returns the active section for an LTI context within one deployment.

  Two deployments of the same registration can carry the same context id, and each owns
  its own section.
  """
  def get_section_for_lti_deployment(context_id, deployment_id)
      when is_binary(context_id) and is_integer(deployment_id) do
    Repo.one(
      from(s in Section,
        where:
          s.context_id == ^context_id and s.lti_1p3_deployment_id == ^deployment_id and
            s.status == :active,
        order_by: [asc: :id],
        limit: 1
      )
    )
  end

  def get_section_for_lti_deployment(_context_id, _deployment_id), do: nil

  @doc """
  Gets the associated deployment and registration from the given section

  ## Examples
      iex> get_deployment_registration_from_section(section)
      {%Deployment{}, %Registration{}}
      iex> get_deployment_registration_from_section(section)
      nil
  """
  def get_deployment_registration_from_section(%Section{
        lti_1p3_deployment_id: lti_1p3_deployment_id
      }) do
    Repo.one(
      from(d in Deployment,
        join: r in Registration,
        on: d.registration_id == r.id,
        where: ^lti_1p3_deployment_id == d.id,
        select: {d, r}
      )
    )
  end

  @doc """
  Gets all sections that use a particular publication

  ## Examples
      iex> get_sections_by_publication("123")
      [%Section{}, ...]

      iex> get_sections_by_publication("456")
      ** (Ecto.NoResultsError)
  """
  def get_sections_by_publication(publication) do
    from(s in Section,
      join: spp in SectionsProjectsPublications,
      on: s.id == spp.section_id,
      where: spp.publication_id == ^publication.id and s.status == :active
    )
    |> Repo.all()
  end

  @doc """
  Gets all sections that use a particular base project

  ## Examples
      iex> get_sections_by_base_project(project)
      [%Section{}, ...]

      iex> get_sections_by_base_project(invalid_project)
      ** (Ecto.NoResultsError)
  """
  def get_sections_by_base_project(project) do
    from(s in Section, where: s.base_project_id == ^project.id and s.status == :active)
    |> Repo.all()
  end

  @doc """
  Gets all sections that have any resource that belongs to a given project
  (The section could have been created using the given project as a base project,
  or have been created from another project and then adding resources of the given one by remixing the course)
  """
  def get_sections_containing_resources_of_given_project(project_id) do
    from(
      s in Section,
      join: spp in SectionsProjectsPublications,
      on: s.id == spp.section_id,
      where: spp.project_id == ^project_id and s.status == :active,
      distinct: [s],
      select: s
    )
    |> Repo.all()
  end

  @doc """
  Gets all sections that use a particular project when their 'end_date' attribute is not nil and is later than the current date.

  ## Examples
      iex> get_active_sections_by_project(project_id)
      [%Section{}, ...]

      iex> get_active_sections_by_project(invalid_project_id)
      []
  """
  def get_active_sections_by_project(project_id) do
    today = DateTime.utc_now()

    first_enrollment =
      from(u in User,
        join: e in assoc(u, :enrollments),
        where: e.section_id == parent_as(:section).id,
        order_by: [asc: e.inserted_at],
        limit: 1,
        select: fragment("concat(?, '|', ?, '|', ?)", u.name, u.given_name, u.family_name)
      )

    instructors =
      from(u in User,
        join: e in assoc(u, :enrollments),
        join: ecr in EnrollmentContextRole,
        on: ecr.enrollment_id == e.id,
        where: e.section_id == parent_as(:section).id,
        where: ecr.context_role_id in ^@instructor_role_ids,
        group_by: e.section_id,
        select:
          fragment("array_agg(concat(?, '|', ?, '|', ?))", u.name, u.given_name, u.family_name)
      )

    from(
      s in Section,
      as: :section,
      join: spp in assoc(s, :section_project_publications),
      where: spp.project_id == ^project_id,
      where: not is_nil(s.end_date),
      where: s.end_date >= ^today,
      preload: [section_project_publications: [:publication]],
      select: %{s | creator: subquery(first_enrollment), instructors: subquery(instructors)}
    )
    |> Repo.all()
  end

  @doc """
  Returns the id of the user who created the section.
  This will in most cases match the instructor id.
  """
  @spec get_section_creator_id(number()) :: number()
  def get_section_creator_id(section_id) do
    from(u in User,
      join: e in assoc(u, :enrollments),
      where: e.section_id == ^section_id,
      order_by: [asc: e.inserted_at],
      limit: 1,
      select: u.id
    )
    |> Repo.one()
  end

  @doc """
  Gets all sections and products that will be affected by forcing the publication update.

  ## Examples
      iex> get_push_force_affected_sections(project_id, previous_publication_id)
      %{product_count: 1, section_count: 1}
  """
  def get_push_force_affected_sections(project_id, previous_publication_id, opts \\ []) do
    today = DateTime.utc_now()
    constrain_to_latest = Keyword.get(opts, :constrain_to_latest, true)

    from(
      section in Section,
      join: spp in SectionsProjectsPublications,
      on: section.id == spp.section_id,
      where:
        spp.project_id == ^project_id and section.status == :active and
          (is_nil(section.end_date) or section.end_date >= ^today),
      select: %{
        product_count: fragment("count(case when ? = 'blueprint' then 1 end)", section.type),
        section_count: fragment("count(case when ? = 'enrollable' then 1 end)", section.type)
      }
    )
    |> maybe_constrain_to_latest_publication(constrain_to_latest, previous_publication_id)
    |> Repo.one()
  end

  defp maybe_constrain_to_latest_publication(query, true, previous_publication_id),
    do: where(query, [_section, spp], spp.publication_id == ^previous_publication_id)

  defp maybe_constrain_to_latest_publication(query, _, _previous_publication_id), do: query

  @doc """
  For a section resource record, map its children SR records to resource ids,
  of course preserving the order of the children list.

  ## Examples
      iex> map_section_resource_children_to_resource_ids(root_resource)
      [1, 2, 3, 4]
  """
  def map_section_resource_children_to_resource_ids(root_section_resource) do
    srs =
      from(s in SectionResource,
        where: s.id in ^root_section_resource.children
      )
      |> Repo.all()
      |> Enum.reduce(%{}, fn sr, map -> Map.put(map, sr.id, sr.resource_id) end)

    Enum.map(root_section_resource.children, fn sr_id -> Map.get(srs, sr_id) end)
  end

  @doc """
  Creates a section resource.
  ## Examples
      iex> create_section_resource(%{field: value})
      {:ok, %SectionResource{}}
      iex> create_section_resource(%{field: bad_value})
      {:error, %Ecto.Changeset{}}
  """
  def create_section_resource(attrs \\ %{}) do
    %SectionResource{}
    |> SectionResource.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Creates multiple section resources.
  ## Examples
      iex> bulk_create_section_resource([%{slug: slug_value_1, ...}, %{slug: slug_value_2, ...}])
      {2, [%SectionResource{}, %SectionResource{}]}
  """
  def bulk_create_section_resource(_section_resource_rows, _opts \\ [])

  def bulk_create_section_resource([], _opts), do: {0, []}

  def bulk_create_section_resource(section_resource_rows, opts) do
    Database.batch_insert_all(SectionResource, section_resource_rows,
      returning: opts[:returning] || true
    )
  end

  @doc """
  Updates a section resource.
  ## Examples
      iex> update_section_resource(section, %{field: new_value})
      {:ok, %SectionResource{}}
      iex> update_section_resource(section, %{field: bad_value})
      {:error, %Ecto.Changeset{}}
  """
  def update_section_resource(%SectionResource{} = section, attrs) do
    section
    |> SectionResource.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Updates multiple section resources.
  ## Examples
      iex> bulk_update_section_resource(section, %{field: new_value})
      {2, [%SectionResource{}, %SectionResource{}]}
  """
  def bulk_update_section_resource(_section_resource_rows, _opts \\ [])

  def bulk_update_section_resource([], _), do: {0, []}

  def bulk_update_section_resource(section_resource_rows, opts) do
    Database.batch_insert_all(SectionResource, section_resource_rows,
      returning: opts[:returning] || true,
      on_conflict: {:replace, [:children]},
      conflict_target: [:id]
    )
  end

  @doc """
  Creates a section projects publication record.
  ## Examples
      iex> create_section_project_publication(%{field: value})
      {:ok, %SectionsProjectsPublications{}}
      iex> create_section_project_publication(%{field: bad_value})
      {:error, %Ecto.Changeset{}}
  """
  def create_section_project_publication(attrs \\ %{}) do
    %SectionsProjectsPublications{}
    |> SectionsProjectsPublications.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Creates a section.
  ## Examples
      iex> create_section(%{field: value})
      {:ok, %Section{}}
      iex> create_section(%{field: bad_value})
      {:error, %Ecto.Changeset{}}
  """
  def create_section(attrs \\ %{}) do
    attrs = normalize_unnumbered_unit_ids_param(attrs)

    %Section{}
    |> Section.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Creates a Section whose learning-model selection is copied from a trusted Project or Section.

  The persisted source value takes precedence over any value present in `attrs`.
  """
  def create_section_from_source(attrs, %Project{} = source),
    do: create_section_from_trusted_source(attrs, source.learning_model_version)

  def create_section_from_source(attrs, %Section{} = source),
    do: create_section_from_trusted_source(attrs, source.learning_model_version)

  defp create_section_from_trusted_source(attrs, learning_model_version) do
    attrs = normalize_unnumbered_unit_ids_param(attrs)

    %Section{}
    |> Section.changeset(attrs)
    |> Section.trusted_learning_model_changeset(%{
      learning_model_version: learning_model_version
    })
    |> Repo.insert()
  end

  @doc "Builds the section details form, excluding ownership fields managed by LTI."
  def change_section_details(section, attrs) do
    attrs = Map.drop(attrs, [:lti_1p3_deployment_id, "lti_1p3_deployment_id"])

    attrs =
      case section.lti_1p3_deployment_id do
        nil -> attrs
        _ -> Map.drop(attrs, [:institution_id, "institution_id"])
      end

    section
    |> change_section(attrs)
    |> Ecto.Changeset.cast(attrs, [:uses_facilitator])
    |> Ecto.Changeset.validate_required(:uses_facilitator)
  end

  @doc "Saves section details using the deployment's institution and checks for stale Facilitator changes."
  def update_section_details(section, attrs, actor) do
    Repo.transact(fn ->
      current = Repo.one!(from s in Section, where: s.id == ^section.id, lock: "FOR UPDATE")

      current
      |> change_section_details(attrs)
      |> put_deployment_institution(current.lti_1p3_deployment_id)
      |> validate_facilitator_update(actor, section.uses_facilitator)
      |> persist_section_update()
    end)
  end

  defp put_deployment_institution(changeset, nil), do: changeset

  defp put_deployment_institution(changeset, deployment_id) do
    institution_id =
      Repo.one!(from d in Deployment, where: d.id == ^deployment_id, select: d.institution_id)

    Ecto.Changeset.put_change(changeset, :institution_id, institution_id)
  end

  defp validate_facilitator_update(
         %{params: %{"uses_facilitator" => _}} = changeset,
         actor,
         original_value
       ) do
    current = changeset.data
    facilitator_change = Ecto.Changeset.fetch_change(changeset, :uses_facilitator)

    cond do
      !RoleDesignation.can_manage?(actor, current) ->
        Ecto.Changeset.add_error(changeset, :uses_facilitator, "You cannot change this setting.")

      facilitator_change != :error and current.uses_facilitator != original_value ->
        Ecto.Changeset.add_error(
          changeset,
          :uses_facilitator,
          "The Facilitator setting has changed. Reload the page before saving."
        )

      facilitator_change == {:ok, false} and RoleDesignation.mentor_only_enrollment?(current.id) ->
        Ecto.Changeset.add_error(
          changeset,
          :uses_facilitator,
          "Assign another role to every enrolled Facilitator before disabling this setting."
        )

      true ->
        changeset
    end
  end

  defp validate_facilitator_update(changeset, _actor, _original_value), do: changeset

  @doc """
  Updates a section.
  ## Examples
      iex> update_section(section, %{field: new_value})
      {:ok, %Section{}}
      iex> update_section(section, %{field: bad_value})
      {:error, %Ecto.Changeset{}}
  """
  def update_section(%Section{} = section, attrs) do
    section |> change_section(attrs) |> persist_section_update()
  end

  defp persist_section_update(changeset) do
    changeset
    |> validate_unnumbered_unit_ids()
    |> Repo.update()
    |> case do
      {:ok, updated_section} = result ->
        SectionCache.clear(updated_section.slug, [:ordered_container_labels])
        result

      error ->
        error
    end
  end

  def update_section!(%Section{} = section, attrs) do
    attrs = normalize_unnumbered_unit_ids_param(attrs)

    updated_section =
      section
      |> Section.changeset(attrs)
      |> validate_unnumbered_unit_ids()
      |> Repo.update!()

    SectionCache.clear(updated_section.slug, [:ordered_container_labels])
    updated_section
  end

  def get_top_level_unit_resources(section_id) do
    container_id = ResourceType.id_for_container()
    section = get_section!(section_id)

    if is_nil(section.root_section_resource_id) do
      []
    else
      case Repo.get(SectionResource, section.root_section_resource_id) do
        nil ->
          []

        %SectionResource{children: child_ids} ->
          from(
            [sr, _s, _spp, _pr, rev] in DeliveryResolver.section_resource_revisions(section.slug),
            where: sr.id in ^child_ids and rev.resource_type_id == ^container_id,
            order_by: [asc: sr.numbering_index],
            select: %{sr | title: rev.title}
          )
          |> Repo.all()
      end
    end
  end

  @doc """
  Deletes a section by marking the record as deleted.
  ## Examples
      iex> soft_delete_section(section)
      {:ok, %Section{}}
      iex> soft_delete_section(section)
      {:error, %Ecto.Changeset{}}
  """
  def soft_delete_section(%Section{} = section) do
    update_section(section, %{status: :deleted})
  end

  @doc """
  Deletes a section.
  ## Examples
      iex> delete_section(section)
      {:ok, %Section{}}
      iex> delete_section(section)
      {:error, %Ecto.Changeset{}}
  """
  def delete_section(%Section{} = section) do
    Repo.delete(section)
  end

  defp validate_unnumbered_unit_ids(%Ecto.Changeset{} = changeset) do
    case Ecto.Changeset.get_change(changeset, :unnumbered_unit_ids) do
      nil ->
        changeset

      unit_ids when is_list(unit_ids) ->
        normalized_ids =
          unit_ids
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq()

        changeset = Ecto.Changeset.put_change(changeset, :unnumbered_unit_ids, normalized_ids)

        case normalized_ids do
          [] ->
            changeset

          _ ->
            validate_selected_top_level_units(changeset, normalized_ids)
        end
    end
  end

  defp validate_selected_top_level_units(%Ecto.Changeset{} = changeset, normalized_ids) do
    case changeset.data do
      %Section{id: nil} ->
        Ecto.Changeset.add_error(
          changeset,
          :unnumbered_unit_ids,
          "can only be set after section resources are created"
        )

      %Section{id: section_id} ->
        valid_ids =
          section_id
          |> get_top_level_unit_resources()
          |> MapSet.new(& &1.resource_id)

        invalid_ids =
          Enum.reject(normalized_ids, fn resource_id -> MapSet.member?(valid_ids, resource_id) end)

        case invalid_ids do
          [] ->
            changeset

          _ ->
            Ecto.Changeset.add_error(
              changeset,
              :unnumbered_unit_ids,
              "must contain only top-level units in this course"
            )
        end
    end
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking section changes.
  ## Examples
      iex> change_section(section)
      %Ecto.Changeset{source: %Section{}}
  """
  def change_section(%Section{} = section, attrs \\ %{}) do
    attrs
    |> normalize_unnumbered_unit_ids_param()
    |> then(&Section.changeset(section, &1))
  end

  defp normalize_unnumbered_unit_ids_param(%{} = attrs) do
    case Map.fetch(attrs, :unnumbered_unit_ids) do
      {:ok, unit_ids} ->
        Map.put(attrs, :unnumbered_unit_ids, normalize_unit_ids(unit_ids))

      :error ->
        case Map.fetch(attrs, "unnumbered_unit_ids") do
          {:ok, unit_ids} -> Map.put(attrs, "unnumbered_unit_ids", normalize_unit_ids(unit_ids))
          :error -> attrs
        end
    end
  end

  defp normalize_unnumbered_unit_ids_param(attrs), do: attrs

  defp normalize_unit_ids(unit_ids) when is_list(unit_ids) do
    Enum.reject(unit_ids, &(&1 in [nil, ""]))
  end

  defp normalize_unit_ids(unit_ids), do: unit_ids

  def change_independent_learner_section(%Section{} = section, attrs \\ %{}) do
    change_section(Map.merge(section, %{open_and_free: true, requires_enrollment: true}), attrs)
  end

  def change_open_and_free_section(%Section{} = section, attrs \\ %{}) do
    change_section(Map.merge(section, %{open_and_free: true}), attrs)
  end

  @doc """
  Returns the set of all students with :context_learner role in the given section.
  """
  def fetch_students(section_slug) do
    list_enrollments(section_slug)
    |> Enum.filter(fn e ->
      ContextRoles.contains_role?(e.context_roles, ContextRoles.get_role(:context_learner))
    end)
    |> Enum.map(fn e -> Map.put(e.user, :enrollment_status, e.status) end)
  end

  @doc """
  Returns the set of all instructors with :context_instructor or :context_content_developer role in the given section.
  """
  def fetch_instructors(section_slug) do
    list_enrollments(section_slug)
    |> Enum.filter(fn e ->
      contains_instructor_role?(e.context_roles)
    end)
    |> Enum.map(fn e -> e.user end)
  end

  @doc """
  Returns the names of all instructors with :context_instructor or :context_content_developer role for the given section ids.

  %{
    section_id_1: [inst_1, inst_2],
    ...
    section_id_n: [inst_3]
  }
  """

  def instructors_per_section(section_ids) do
    query =
      from(
        e in Enrollment,
        join: s in Section,
        on: e.section_id == s.id,
        join: ecr in EnrollmentContextRole,
        on: e.id == ecr.enrollment_id,
        where:
          s.id in ^section_ids and e.status == :enrolled and
            ecr.context_role_id in ^@instructor_role_ids,
        preload: [:user],
        select: {s.id, e}
      )

    Repo.all(query)
    |> Enum.group_by(fn {section_id, _} -> section_id end, fn {_, enrollment} ->
      OliWeb.Components.Delivery.Utils.user_name(enrollment.user)
    end)
  end

  @doc """
  Returns all scored pages for the given section.
  """
  def fetch_scored_pages(section_slug, order_by \\ :resource_id),
    do: fetch_all_pages(section_slug, true, order_by)

  @doc """
  Returns all unscored pages for the given section.
  """
  def fetch_unscored_pages(section_slug), do: fetch_all_pages(section_slug, false)

  @doc """
  Returns all pages for the given section.
  """
  def fetch_all_pages(section_slug, graded \\ nil, order_by \\ :resource_id) do
    order_by =
      case order_by do
        :resource_id -> [asc: dynamic([_, _, _, _, rev], rev.resource_id)]
        :numbering_index -> [asc: dynamic([sr, _, _, _, _], sr.numbering_index)]
      end

    maybe_filter_by_graded =
      case graded do
        nil -> true
        graded -> dynamic([_, _, _, _, rev], rev.graded == ^graded)
      end

    SectionResource
    |> join(:inner, [sr], s in Section, on: sr.section_id == s.id)
    |> join(:inner, [sr, s], spp in SectionsProjectsPublications,
      on: spp.section_id == s.id and spp.project_id == sr.project_id
    )
    |> join(:inner, [sr, _, spp], pr in PublishedResource,
      on: pr.publication_id == spp.publication_id and pr.resource_id == sr.resource_id
    )
    |> join(:inner, [sr, _, _, pr], rev in Revision, on: rev.id == pr.revision_id)
    |> where(
      [sr, s, _, _, rev],
      s.slug == ^section_slug and
        rev.deleted == false and
        rev.resource_type_id == ^ResourceType.id_for_page()
    )
    |> where(^maybe_filter_by_graded)
    |> order_by(^order_by)
    |> select([_, _, _, _, rev], rev)
    |> Repo.all()
  end

  @doc """
  Returns per-page progress rows for a student in a section, including
  score/access/attempt metadata and timestamps.
  """
  def student_progress_rows(%Section{} = section, student_id) do
    resource_accesses =
      Oli.Delivery.Attempts.Core.get_resource_accesses(section.slug, student_id)
      |> Enum.reduce(%{}, fn r, m ->
        resource_access =
          case r.score do
            nil -> r
            _ -> Map.put(r, :score, round_score(r.score))
          end

        Map.put(m, r.resource_id, resource_access)
      end)

    page_nodes =
      section
      |> SectionResourceDepot.get_delivery_resolver_full_hierarchy()
      |> Hierarchy.flatten()
      |> Enum.filter(&(&1.revision.resource_type_id == ResourceType.id_for_page()))

    ordered_ids = MapSet.new(page_nodes, & &1.revision.resource_id)

    ordered_rows =
      Enum.with_index(page_nodes, fn node, index ->
        resource_id = node.revision.resource_id
        ra = Map.get(resource_accesses, resource_id)

        %{
          resource_id: resource_id,
          node: node,
          index: index + 1,
          title: node.revision.title,
          type: if(node.revision.graded, do: "Scored", else: "Practice"),
          was_late: if(is_nil(ra), do: false, else: ra.was_late),
          score: if(is_nil(ra), do: nil, else: ra.score),
          out_of: if(is_nil(ra), do: nil, else: ra.out_of),
          number_attempts: if(is_nil(ra), do: 0, else: ra.resource_attempts_count),
          number_accesses: if(is_nil(ra), do: 0, else: ra.access_count),
          updated_at: if(is_nil(ra), do: nil, else: ra.updated_at),
          inserted_at: if(is_nil(ra), do: nil, else: ra.inserted_at)
        }
      end)

    unordered_rows =
      section.id
      |> SectionResourceDepot.retrieve_schedule(:pages)
      |> Enum.sort_by(& &1.resource_id)
      |> Enum.reject(&MapSet.member?(ordered_ids, &1.resource_id))
      |> Enum.map(fn section_resource ->
        ra = Map.get(resource_accesses, section_resource.resource_id)

        %{
          resource_id: section_resource.resource_id,
          node: %{ancestors: [], revision: %{title: section_resource.title}, numbering: %{}},
          index: nil,
          title: section_resource.title,
          type: if(section_resource.graded, do: "Scored", else: "Practice"),
          was_late: if(is_nil(ra), do: false, else: ra.was_late),
          score: if(is_nil(ra), do: nil, else: ra.score),
          out_of: if(is_nil(ra), do: nil, else: ra.out_of),
          number_attempts: if(is_nil(ra), do: 0, else: ra.resource_attempts_count),
          number_accesses: if(is_nil(ra), do: 0, else: ra.access_count),
          updated_at: if(is_nil(ra), do: nil, else: ra.updated_at),
          inserted_at: if(is_nil(ra), do: nil, else: ra.inserted_at)
        }
      end)

    ordered_rows ++ unordered_rows
  end

  defp round_score(score) when is_float(score), do: Float.round(score, 2)
  defp round_score(score), do: score

  @doc """
  Fetches all non-deleted modules for a given section.

  ## Parameters
    - `section_slug`: The slug of the section for which revisions are fetched.

  ## Returns
    - A list of revisions, or an empty list if no matching revisions are found.

  ## Examples
      iex> fetch_all_modules("advanced-physics")
      [%Revision{id: 1, title: "Module 1"}, %Revision{id: 2, title: "Module 2"}]
  """
  @spec fetch_all_modules(String.t()) :: [%Revision{}]
  def fetch_all_modules(section_slug) do
    resource_type_id = Oli.Resources.ResourceType.get_id_by_type("container")

    from([s: s, sr: sr, rev: rev] in DeliveryResolver.section_resource_revisions(section_slug),
      where:
        rev.resource_type_id == ^resource_type_id and rev.deleted == false and
          sr.numbering_level == 2,
      select: rev
    )
    |> Repo.all()
  end

  # Creates a 'hierarchy definition' strictly from a a project and the recursive
  # definition of containers starting with the root revision container.  This hierarchy
  # definition is a map of resource ids to a list of the child resource ids, effectively
  # the definition of the hierarchy.
  defp create_hierarchy_definition_from_project(
         published_resources_by_resource_id,
         revision,
         definition
       ) do
    # we filter the children to only those that are published in this publication. This is
    # an important robustness measure to be able to handle cases where there is bad data in the project
    child_revisions =
      Enum.filter(revision.children, fn id ->
        Map.has_key?(published_resources_by_resource_id, id)
      end)
      |> Enum.map(fn id -> published_resources_by_resource_id[id].revision end)

    Enum.reduce(
      child_revisions,
      Map.put(
        definition,
        revision.resource_id,
        Enum.map(child_revisions, fn r -> r.resource_id end)
      ),
      fn revision, definition ->
        create_hierarchy_definition_from_project(
          published_resources_by_resource_id,
          revision,
          definition
        )
      end
    )
  end

  # Adds objective hierarchies to the hierarchy definition for objectives that are not in the structural hierarchy
  defp add_objective_hierarchies_to_definition(
         hierarchy_definition,
         published_resources_by_resource_id,
         processed_structural_ids
       ) do
    objective_type_id = ResourceType.id_for_objective()
    processed_structural_set = MapSet.new(processed_structural_ids)

    # Find objectives that are not in the structural hierarchy but have children
    objective_hierarchies =
      published_resources_by_resource_id
      |> Enum.filter(fn {resource_id, %PublishedResource{revision: revision}} ->
        revision.resource_type_id == objective_type_id &&
          !MapSet.member?(processed_structural_set, resource_id) &&
          revision.children != nil &&
          length(revision.children) > 0
      end)
      |> Enum.reduce(%{}, fn {resource_id, %PublishedResource{revision: revision}}, acc ->
        # Only include children that are also objectives and published in this publication
        objective_children =
          revision.children
          |> Enum.filter(fn child_resource_id ->
            case published_resources_by_resource_id[child_resource_id] do
              %PublishedResource{revision: child_revision} ->
                child_revision.resource_type_id == objective_type_id

              _ ->
                false
            end
          end)

        if length(objective_children) > 0 do
          Map.put(acc, resource_id, objective_children)
        else
          acc
        end
      end)

    # Merge objective hierarchies with existing hierarchy definition
    Map.merge(hierarchy_definition, objective_hierarchies)
  end

  # For a given section id and the list of resource ids that exist in its hierarchy,
  # determine and return the list of page resource ids that are not reachable from that
  # hierarchy, taking into account links from pages to other pages and the 'relates_to'
  # relationship between pages.
  def determine_unreachable_pages(publication_ids, hierarchy_ids, all_links \\ nil) do
    # Start with all pages
    unreachable =
      Oli.Publishing.all_page_resource_ids(publication_ids)
      |> MapSet.new()

    # create a map of page resource ids to a list of target resource ids that they link to. We
    # do this both for resource-to-page links and for page to activity links (aka activity-references).
    # We do this because we want to treat these links the same way when we traverse the graph, and
    # we want to be able to handle cases where a page from the hierarchy embeds an activity which
    # links to a page outside the hierarchy.
    all_links =
      case all_links do
        nil ->
          [
            get_all_page_links(publication_ids),
            get_activity_references(publication_ids),
            get_relates_to(publication_ids)
          ]
          |> Enum.reduce(MapSet.new(), fn links, acc -> MapSet.union(links, acc) end)
          |> MapSet.to_list()

        _ ->
          all_links
      end

    link_map =
      Enum.reduce(all_links, %{}, fn {source, target}, map ->
        case Map.get(map, source) do
          nil -> Map.put(map, source, [target])
          targets -> Map.put(map, source, [target | targets])
        end
      end)

    # Now traverse the pages in the hierarchy, and follow (recursively) the links that
    # they have to other pages.
    {unreachable, _} = traverse_links(link_map, hierarchy_ids, unreachable, MapSet.new())

    MapSet.to_list(unreachable)
  end

  # Traverse the graph structure of the links to determine which pages are reachable
  # from the pages in the hierarchy, removing them from the candidate set of unreachable pages
  # This also tracks seen pages to avoid infinite recursion, in cases where pages create a
  # a circular link structure.
  def traverse_links(link_map, hierarchy_ids, unreachable, seen) do
    unreachable = MapSet.difference(unreachable, MapSet.new(hierarchy_ids))
    seen = MapSet.union(seen, MapSet.new(hierarchy_ids))

    Enum.reduce(hierarchy_ids, {unreachable, seen}, fn id, {unreachable, seen} ->
      case Map.get(link_map, id) do
        nil ->
          {unreachable, seen}

        targets ->
          not_already_seen =
            MapSet.new(targets)
            |> MapSet.difference(seen)
            |> MapSet.to_list()

          traverse_links(link_map, not_already_seen, unreachable, seen)
      end
    end)
  end

  # Returns a mapset of two element tuples of the form {source_resource_id, target_resource_id}
  # representing all of the links between pages in the section
  def get_all_page_links(publication_ids) do
    joined_publication_ids = Enum.join(publication_ids, ",")

    item_types =
      ["page_link", "a"]
      |> Enum.map(&~s|@.type == "#{&1}"|)
      |> Enum.join(" || ")

    sql = """
    select
      rev.resource_id,
      jsonb_path_query(content, '$.** ? (#{item_types})')
    from published_resources as mapping
    join revisions as rev
    on mapping.revision_id = rev.id
    where mapping.publication_id IN (#{joined_publication_ids})
    """

    {:ok, %{rows: results}} = Ecto.Adapters.SQL.query(Oli.Repo, sql, [])

    slug_lookup =
      Oli.Publishing.distinct_slugs(publication_ids)
      |> Enum.reduce(%{}, fn {id, slug}, acc -> Map.put(acc, slug, id) end)

    Enum.reduce(results, MapSet.new(), fn [source_id, content], links ->
      case content["type"] do
        "a" ->
          case content["href"] do
            "/course/link/" <> slug -> MapSet.put(links, {source_id, Map.get(slug_lookup, slug)})
            _ -> links
          end

        "page_link" ->
          MapSet.put(links, {source_id, content["idref"]})
      end
    end)
  end

  # Returns a mapset of two element tuples of the form {source_resource_id, target_resource_id}
  # representing the links of pages to activities
  def get_activity_references(publication_ids) do
    joined_publication_ids = Enum.join(publication_ids, ",")

    sql = """
    select
      rev.resource_id,
      jsonb_path_query(content, '$.** ? (@.type == "activity-reference")')
    from published_resources as mapping
    join revisions as rev
    on mapping.revision_id = rev.id
    where mapping.publication_id IN (#{joined_publication_ids})
    """

    {:ok, %{rows: results}} = Ecto.Adapters.SQL.query(Oli.Repo, sql, [])

    Enum.reduce(results, MapSet.new(), fn [source_id, content], links ->
      MapSet.put(links, {source_id, content["activity_id"]})
    end)
  end

  # Returns a mapset of two element tuples of the form {source_resource_id, target_resource_id}
  # representing the relates_to relationship between pages.
  def get_relates_to(publication_ids) do
    joined_publication_ids = Enum.join(publication_ids, ",")
    page_type_id = Oli.Resources.ResourceType.id_for_page()

    sql = """
    select
      rev.resource_id, rev.relates_to
    from published_resources as mapping
    join revisions as rev
    on mapping.revision_id = rev.id
    where rev.resource_type_id = #{page_type_id} and array_length(rev.relates_to, 1) > 0 and mapping.publication_id IN (#{joined_publication_ids})
    """

    {:ok, %{rows: results}} = Ecto.Adapters.SQL.query(Oli.Repo, sql, [])

    Enum.reduce(results, MapSet.new(), fn [source_id, relates_to], links ->
      # The relates_to field is an array of resource ids, to be future proof
      # to how relates_to is used, we will follow these 'links' in both directions
      Enum.reduce(relates_to, links, fn target_id, links ->
        MapSet.put(links, {source_id, target_id}) |> MapSet.put({target_id, source_id})
      end)
    end)
  end

  @doc """
  Builds a map of all page links in a given section. Returns a map of resource ids to a list of
  resource ids of the pages that they are linked from. Typically this will be a single
  resource id, but in cases where a page is linked from multiple pages it can be more than one.

  ## Examples
      iex> build_resource_link_map(publication_ids)
      %{1 => [], 2 => [], 3 => [1, 2], 4 => [4]}
  """
  def build_resource_link_map(publication_ids) do
    # Returns a MapSet of two element tuples of the form {source_resource_id, target_resource_id}
    # representing all of the links between resources
    all_page_links =
      [
        get_all_page_links(publication_ids),
        get_hierarchical_parent_links(publication_ids)
      ]
      |> Enum.reduce(MapSet.new(), fn links, acc -> MapSet.union(links, acc) end)

    # For each page, find the set of pages that link to it and add those links to the map
    all_resource_ids(publication_ids)
    |> Enum.reduce(%{}, fn id, acc ->
      Enum.reduce(all_page_links, acc, fn {source, target}, acc ->
        if target == id do
          Map.update(acc, id, [source], fn links ->
            [source | links]
          end)
        else
          acc
        end
      end)
    end)
  end

  defp get_hierarchical_parent_links(publication_ids) do
    container_type_id = Oli.Resources.ResourceType.get_id_by_type("container")

    from(pr in PublishedResource,
      join: rev in Revision,
      on: pr.revision_id == rev.id,
      where: rev.resource_type_id == ^container_type_id and pr.publication_id in ^publication_ids,
      select: %{id: rev.resource_id, children: rev.children},
      distinct: true
    )
    |> Repo.all()
    |> Enum.reduce(MapSet.new(), fn %{id: resource_id, children: children}, links ->
      Enum.reduce(children, links, fn child_id, links ->
        MapSet.put(links, {resource_id, child_id})
      end)
    end)
  end

  @doc """
  Returns the resource_to_container map for the given section,
  that maps all resources ids to their parent container id.
  If the section does not have a precomputed page_to_container_map, one will be generated.

  ## Examples
      iex> get_page_to_container_map(section_slug)
      %{
        "21" => 39,
        "22" => 40,
        "23" => 42,
        "24" => 42,
        "25" => 42,
        "26" => 42,
        "27" => 42,
        "28" => 43,
      }
  """
  def get_page_to_container_map(section_slug) do
    SectionCache.get_or_compute(section_slug, :page_to_container_map, fn ->
      build_page_to_container_map(section_slug)
    end)
  end

  defp build_page_to_container_map(section_slug) do
    publication_ids = section_publication_ids(section_slug)
    resource_link_map = build_resource_link_map(publication_ids)

    all_pages = fetch_all_pages(section_slug)

    all_containers =
      DeliveryResolver.revisions_of_type(
        section_slug,
        Oli.Resources.ResourceType.get_id_by_type("container")
      )

    container_ids = Enum.map(all_containers, fn c -> c.resource_id end)

    # build a map of all pages to their first hierarchical container resource id
    all_pages
    |> Enum.reduce(%{}, fn page, acc ->
      {container_id, _seen} =
        find_parent_container(
          page.resource_id,
          resource_link_map,
          MapSet.new(container_ids),
          MapSet.new()
        )

      Map.put(acc, Integer.to_string(page.resource_id), container_id)
    end)
  end

  @doc """
  Assembles containers per page, grouping them by page ID, and orders the containers by their numbering level within each page for a given section.

  ## Parameters
    - `section`: The section for which container data is fetched.

  ## Returns
    - A list of maps containing page IDs and their associated containers, with containers sorted by numbering level.

  ## Examples
      iex> get_ordered_containers_per_page(section)
      [%{page_id: 1, containers: [%{id: 10, title: "Introduction", numbering_level: 1}]}]
  """
  def get_ordered_containers_per_page(section, page_ids \\ []) do
    section =
      case section.previous_next_index do
        nil ->
          {:ok, section} = Oli.Delivery.PreviousNextIndex.rebuild(section)
          section

        _ ->
          section
      end

    child_to_parent =
      Map.values(section.previous_next_index)
      |> Enum.reduce(%{}, fn item, map ->
        Map.get(item, "children")
        |> Enum.reduce(map, fn child, map ->
          Map.put(map, child, Map.get(item, "id"))
        end)
      end)

    all_pages =
      Map.values(section.previous_next_index)
      |> Enum.filter(fn item -> Map.get(item, "type") == "page" end)
      |> Enum.map(fn item ->
        page_id = Map.get(item, "id")
        ancestors = build_ancestors(page_id, [], child_to_parent)

        %{
          page_id: String.to_integer(page_id),
          containers:
            Enum.map(ancestors, fn ancestor_id ->
              a = Map.get(section.previous_next_index, ancestor_id)

              %{
                "id" => String.to_integer(ancestor_id),
                "title" => a["title"],
                "numbering_level" => a["level"] |> String.to_integer()
              }
            end)
        }
      end)

    case page_ids do
      [] ->
        all_pages

      _ ->
        page_ids_mapset = MapSet.new(page_ids)
        Enum.filter(all_pages, fn page -> Enum.member?(page_ids_mapset, page.page_id) end)
    end
  end

  def build_ancestors(resource_id, entries, child_to_parent) do
    case Map.get(child_to_parent, resource_id) do
      nil -> entries
      parent_id -> build_ancestors(parent_id, [parent_id | entries], child_to_parent)
    end
  end

  defp section_publication_ids(section_slug) do
    from(s in Section,
      where: s.slug == ^section_slug,
      join: spp in SectionsProjectsPublications,
      on: s.id == spp.section_id,
      select: spp.publication_id
    )
    |> Repo.all()
  end

  defp all_resource_ids(publication_ids) do
    from(pr in PublishedResource,
      join: rev in Revision,
      on: pr.revision_id == rev.id,
      where: pr.publication_id in ^publication_ids,
      select: rev.resource_id,
      distinct: true
    )
    |> Repo.all()
  end

  @doc """
  Finds the first parent container for a given resource. If the resource_id given is a
  container, then it will be the resource_id returned
  """
  def find_parent_container(
        resource_id,
        resource_link_map,
        container_ids,
        seen
      ) do
    if MapSet.member?(seen, resource_id) do
      # we've already seen this page, so we've reached a cycle in the recursion so we should
      # treat it as not linked from any page in this part of the hierarchy
      {nil, seen}
    else
      if MapSet.member?(container_ids, resource_id) do
        # found the first hierarchical container for this page, so return it
        {resource_id, seen}
      else
        case Map.get(resource_link_map, resource_id) do
          nil ->
            # resource_link_map has no links for this resource, so we've reached the end of the
            # recursion and it is not linked from any page in the hierarchy
            {nil, seen}

          link_ids ->
            link_ids
            |> Enum.reduce({nil, seen}, fn id, acc ->
              case acc do
                {nil, seen} ->
                  find_parent_container(
                    id,
                    resource_link_map,
                    container_ids,
                    MapSet.put(seen, resource_id)
                  )

                _ ->
                  acc
              end
            end)
        end
      end
    end
  end

  @doc """
  Returns a map of all explorations in the section, grouped by their container. Each exploration
  returned as a tuple of the exploration and its status.

  ## Examples
      iex> get_explorations_by_containers(section)
      %{
        default: [
          {exploration, :not_started},
          {exploration, :started},
          ...
        ],
        "Unit 1: Acids and Bases" => [
          {exploration, :not_started},
          {exploration, :started},
          ...
        ]
      }
  """
  def get_explorations_by_containers(section, user) do
    page_to_container_map = get_page_to_container_map(section.slug)

    # get all explorations in the section and group them by their container title
    DeliveryResolver.get_by_purpose(section.slug, :application)
    |> Enum.reduce(%{}, fn exploration, acc ->
      container_id =
        Map.get(page_to_container_map, Integer.to_string(exploration.resource_id), :default)

      # group by container resource_id
      Map.update(acc, container_id, [exploration], fn explorations ->
        [exploration | explorations]
      end)
    end)
    |> label_and_sort_resources_by_hierarchy(section.slug)
    |> attach_statuses_for_user(section, user)
  end

  defp attach_statuses_for_user(explorations_groups, _section, nil),
    do:
      explorations_groups
      |> Enum.map(fn %{pages: explorations} = group ->
        group
        |> Map.delete(:pages)
        |> Map.put(
          :explorations,
          Enum.map(explorations, fn exploration -> {exploration, :not_started} end)
        )
      end)

  defp attach_statuses_for_user(explorations_groups, section, user) do
    started_explorations = fetch_started_explorations(section, user.id)

    explorations_groups
    |> Enum.map(fn %{pages: explorations} = group ->
      group
      |> Map.delete(:pages)
      |> Map.put(
        :explorations,
        Enum.map(explorations, fn exploration ->
          {exploration, Map.get(started_explorations, exploration.resource_id, :not_started)}
        end)
      )
    end)
  end

  defp fetch_started_explorations(section, user_id) do
    page_id = Oli.Resources.ResourceType.get_id_by_type("page")

    from([sr: sr, rev: rev] in DeliveryResolver.section_resource_revisions(section.slug),
      join: ra in ResourceAccess,
      on: ra.resource_id == rev.resource_id,
      join: resource_attempt in ResourceAttempt,
      on: resource_attempt.resource_access_id == ra.id,
      join: user in assoc(ra, :user),
      where:
        rev.purpose == :application and rev.deleted == false and
          rev.resource_type_id == ^page_id and user.id == ^user_id and
          ra.section_id == ^section.id,
      order_by: [asc: rev.resource_id],
      group_by: [rev.id, resource_attempt.id],
      select: rev.resource_id
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn id, acc -> Map.put(acc, id, :started) end)
  end

  defp label_and_sort_resources_by_hierarchy(resource_map, section_slug) do
    ordered_labels = get_ordered_container_labels(section_slug)

    {grouped, orphaned} =
      Enum.reduce(resource_map, {[], []}, fn
        {id, pages}, {acc, orphaned} when id in [nil, :default] -> {acc, orphaned ++ pages}
        {id, pages}, {acc, orphaned} -> {[{id, pages} | acc], orphaned}
      end)

    sorted_groups =
      ordered_labels
      |> Enum.reduce([], fn {id, title}, acc ->
        case List.keyfind(grouped, id, 0) do
          {_, pages} -> [%{container_id: id, container_name: title, pages: pages} | acc]
          nil -> acc
        end
      end)
      |> Enum.reverse()

    if orphaned == [] do
      sorted_groups
    else
      sorted_groups ++
        [%{container_id: :other_pages, container_name: "Other Pages", pages: orphaned}]
    end
  end

  def get_practice_pages_by_containers(section) do
    page_to_container_map = get_page_to_container_map(section.slug)

    # get all practice pages in the section and group them by their container title
    DeliveryResolver.get_by_purpose(section.slug, :deliberate_practice)
    |> Enum.reduce(%{}, fn practice, acc ->
      container_id =
        Map.get(page_to_container_map, Integer.to_string(practice.resource_id), :default)

      # group by container resource_id
      Map.update(acc, container_id, [practice], fn practice_pages ->
        [practice | practice_pages]
      end)
    end)
    |> label_and_sort_resources_by_hierarchy(section.slug)
    |> Enum.map(fn %{pages: practices} = group ->
      group
      |> Map.delete(:pages)
      |> Map.put(:practices, practices)
    end)
  end

  @doc """
  Returns a keyword list of all containers numbering index and title for the given section,
  ordered in the way they appear in the course, considering the customizations that
  could be configured to containers (ex, naming SubModules to Sections)

  ## Examples
      iex> get_ordered_container_labels(section_slug)
      [
        {4, "Section 1: Curriculum"},
        {39, "Module 1: Setup"},
        {40, "Module 2: Phoenix project"},
        {41, "Unit 1: Getting Started"},
        {42, "Module 3: Types"},
        {43, "Module 4: Enum"},
        {44, "Unit 2: Basics"},
        {45, "Module 5: OTP"},
        {46, "Module 6: GenServers"},
        {47, "Unit 3: Advanced"},
        {48, "Unit 4: Final}"
      ]
  """
  def get_ordered_container_labels(section_slug, opts \\ []) do
    case opts do
      [] ->
        SectionCache.get_or_compute(section_slug, :ordered_container_labels, fn ->
          fetch_ordered_container_labels(section_slug, opts)
        end)

      _ ->
        fetch_ordered_container_labels(section_slug, opts)
    end
  end

  def fetch_ordered_container_labels(section_slug, opts \\ []) do
    short_label = opts[:short_label] || false

    %Section{customizations: customizations} = get_section_by_slug(section_slug)
    full_hierarchy = MinimalHierarchy.full_hierarchy(section_slug)

    full_hierarchy
    |> Hierarchy.flatten_hierarchy()
    |> Enum.filter(&container_node?/1)
    |> Enum.map(fn %HierarchyNode{resource_id: resource_id, revision: rev} = node ->
      numbering =
        case node.display_numbering do
          :not_set -> node.numbering
          other -> other
        end

      {resource_id, DisplayLabels.label_for(numbering, rev.title, short_label, customizations)}
    end)
  end

  @doc """
  Builds a map of container resource_id => suppression-aware `%Oli.Resources.Numbering{}`
  for every container in the given section, honoring `section.unnumbered_unit_ids`.

  A container that is itself an unnumbered top-level unit, or a descendant of one, is
  absent from the returned map -- there is no "suppressed" value, only absence. Callers
  should treat a missing key the same way they treat "no parent container" today (title
  only, no numbering prefix), consistent with `DisplayLabels.label_for/4` and
  `name_with_container_label/3`.

  For a section with no `unnumbered_unit_ids` configured, every container in the section
  is present in the map with its canonical numbering, so this function is safe to call
  unconditionally rather than special-casing the no-suppression case.

  Sources the section hierarchy from `SectionResourceDepot`, so repeated calls for the
  same section reuse the cached section resource data rather than re-querying it.

  Expects `section` to have been through `create_section_resources/2` (true for every
  section created via the normal delivery flows, which populate section resources
  transactionally at creation time).

  ## Parameters
    - `section` - The section struct to compute container numbering for

  ## Returns
    A map where keys are container resource IDs and values are `%Oli.Resources.Numbering{}`
    structs reflecting the numbering the student Learn view would show for that container.

  ## Examples
      iex> decorated_numbering_map(section)
      %{
        10 => %Oli.Resources.Numbering{level: 1, index: 1},
        11 => %Oli.Resources.Numbering{level: 2, index: 1}
      }
  """
  @spec decorated_numbering_map(Section.t()) :: %{integer() => Numbering.t()}
  def decorated_numbering_map(%Section{} = section) do
    section
    |> SectionResourceDepot.get_delivery_resolver_full_hierarchy()
    |> Hierarchy.flatten_hierarchy()
    |> Enum.filter(&container_node?/1)
    |> Enum.reduce(%{}, fn %HierarchyNode{resource_id: resource_id} = node, acc ->
      case DisplayLabels.effective_numbering(node) do
        nil -> acc
        %Numbering{} = numbering -> Map.put(acc, resource_id, numbering)
      end
    end)
  end

  defp container_node?(%HierarchyNode{revision: revision}) do
    revision.resource_type_id == ResourceType.get_id_by_type("container")
  end

  @doc """
  Overlays suppression-aware `numbering_index` onto a list of `%SectionResource{}` containers
  (as returned by `SectionResourceDepot.containers/2`), using `decorated_numbering_map/1`.

  A suppressed container (an unnumbered top-level unit, or a descendant of one) gets
  `numbering_index: nil`. `numbering_level` is left untouched, since it reflects structural
  depth (unit vs. module vs. section), not a suppression-aware display index.
  """
  @spec overlay_suppression_aware_numbering([SectionResource.t()], Section.t()) :: [
          SectionResource.t()
        ]
  def overlay_suppression_aware_numbering(containers, %Section{} = section) do
    overlay_numbering_index(containers, section, & &1.resource_id)
  end

  @doc """
  Like `overlay_suppression_aware_numbering/2`, but also reorders the containers into
  document/tree order: root containers (e.g. units) first, in the order they actually
  appear in the course, each one immediately followed by its own descendants (e.g.
  modules), also in document order.

  This matters because a suppressed container's `numbering_index` becomes `nil` after the
  overlay, and `nil` is not a meaningful sort key -- sorting containers by their own
  (post-overlay) `numbering_index` pushes a suppressed container to one end of the list
  (last ascending, first descending) instead of leaving it where it structurally sits.
  This function sorts by each container's raw, never-suppressed index instead, captured
  before the overlay runs, so a suppressed container stays in its natural position -- the
  same guarantee `Sections.decorated_numbering_map/1` already gives for numbering itself.

  A container is treated as a "root" if it is not listed as a child of any other container
  in the given list -- so if `containers` is a partial list (e.g. only modules), every item
  in it is treated as a root and sorted by its own raw index, since none of its true parents
  are present to nest it under.
  """
  @spec overlay_and_order_containers_by_document_position([SectionResource.t()], Section.t()) ::
          [SectionResource.t()]
  def overlay_and_order_containers_by_document_position(containers, %Section{} = section) do
    document_order = Map.new(containers, &{&1.id, &1.numbering_index})

    containers
    |> overlay_suppression_aware_numbering(section)
    |> order_by_document_position(document_order)
  end

  defp order_by_document_position(containers, document_order) do
    containers_by_id = Map.new(containers, &{&1.id, &1})

    child_ids =
      containers
      |> Enum.flat_map(&Map.get(&1, :children, []))
      |> MapSet.new()

    containers
    |> Enum.reject(&MapSet.member?(child_ids, &1.id))
    |> Enum.sort_by(&Map.fetch!(document_order, &1.id))
    |> Enum.flat_map(&flatten_by_document_position(&1, containers_by_id))
  end

  defp flatten_by_document_position(container, containers_by_id) do
    children =
      container
      |> Map.get(:children, [])
      |> Enum.map(&Map.get(containers_by_id, &1))
      |> Enum.reject(&is_nil/1)
      |> Enum.flat_map(&flatten_by_document_position(&1, containers_by_id))

    [container | children]
  end

  # Shared by `overlay_suppression_aware_numbering/2` (operates on `%SectionResource{}`,
  # keyed by `resource_id`) and `get_units_and_modules_containers/1`'s private overlay
  # (operates on plain maps from a custom `select`, keyed by `id`) -- both need the same
  # nil-vs-`%Numbering{}` overlay logic against `decorated_numbering_map/1`, differing only
  # in which field identifies the container.
  defp overlay_numbering_index(containers, section, key_fun) do
    numbering_map = decorated_numbering_map(section)

    Enum.map(containers, fn container ->
      case Numbering.lookup(numbering_map, key_fun.(container)) do
        nil -> %{container | numbering_index: nil}
        %Numbering{index: index} -> %{container | numbering_index: index}
      end
    end)
  end

  @doc """
  Returns a structured schedule of all scheduled section resources for the given section, ordered by month,
  week, date range, and container module.
  Removed advisory dates are excluded, while operative deadlines, availability,
  and student exceptions remain visible.

  This function is being used for the v1 and v2 versions of the schedule.
  In the short term when all views use the v2 version, the version param will be removed and v2 will prevale.
  """
  def get_ordered_schedule(
        section,
        current_user_id,
        combined_settings_for_all_resources,
        version \\ :v1
      )

  def get_ordered_schedule(section, current_user_id, combined_settings_for_all_resources, :v1) do
    combined_settings_for_all_resources =
      case combined_settings_for_all_resources do
        nil ->
          Oli.Delivery.Settings.get_combined_settings_for_all_resources(
            section.id,
            current_user_id
          )

        _ ->
          combined_settings_for_all_resources
      end

    containers_data_map = build_containers_data_map(section)

    page_to_containers_map =
      get_ordered_containers_per_page(section)
      |> Enum.reduce(%{}, fn elem, acc ->
        Map.put(acc, elem[:page_id], elem[:containers])
      end)

    %{"container" => container_ids, "page" => page_ids} =
      Sections.get_resource_ids_group_by_resource_type(section)

    progress_per_container_id =
      Metrics.progress_across(section.id, container_ids, current_user_id)
      |> Enum.into(%{}, fn {container_id, progress} ->
        {container_id, progress || 0.0}
      end)

    progress_per_page_id =
      Metrics.progress_across_for_pages(section.id, page_ids, [current_user_id])

    progress_per_resource_id =
      Map.merge(progress_per_page_id, progress_per_container_id)
      |> Map.filter(fn {_, progress} -> progress not in [nil, 0.0] end)

    last_attempt_per_page_id =
      get_last_attempt_per_page_id(section.slug, current_user_id)
      |> Enum.into(%{})

    raw_avg_score_per_page_id =
      Metrics.raw_avg_score_across_for_pages(section, page_ids, [current_user_id])

    user_resource_attempt_counts =
      Metrics.get_all_user_resource_attempt_counts(section, current_user_id)

    #      {containers_data_map, page_to_containers_map, progress_per_resource_id,
    #     raw_avg_score_per_page_id, user_resource_attempt_counts, combined_settings_for_all_resources,
    #     last_attempt_per_page_id} = build_user_data_for_section_schedule(section, current_user_id)

    scheduled_section_resources =
      visible_scheduled_resources(section, combined_settings_for_all_resources)
      # group items by month and year, start date take precedence over end date
      |> group_and_sort_by_month_and_year()
      |> Enum.map(fn {{month, year}, section_resources} ->
        {{month, year},
         section_resources
         # group by week number
         |> group_and_sort_by_week_number(section)
         |> Enum.map(fn {week_number, section_resources} ->
           {week_number,
            section_resources
            # group by {start_date, end_date} and sort by start_date
            |> group_and_sort_by_date_range()
            |> Enum.map(fn {date_range, section_resources} ->
              {date_range,
               section_resources
               |> attach_section_resource_metadata(
                 page_to_containers_map,
                 progress_per_resource_id,
                 raw_avg_score_per_page_id,
                 user_resource_attempt_counts,
                 combined_settings_for_all_resources,
                 last_attempt_per_page_id
               )
               |> group_by_container_and_graded()
               |> attach_container_metadata(containers_data_map, progress_per_resource_id, :v1)}
            end)}
         end)}
      end)

    scheduled_section_resources
  end

  def get_ordered_schedule(section, current_user_id, combined_settings_for_all_resources, :v2) do
    {containers_data_map, page_to_containers_map, progress_per_resource_id,
     raw_avg_score_per_page_id, user_resource_attempt_counts, last_attempt_per_page_id} =
      build_user_data_for_section_schedule(section, current_user_id)

    combined_settings_for_all_resources =
      case combined_settings_for_all_resources do
        nil ->
          Oli.Delivery.Settings.get_combined_settings_for_all_resources(
            section.id,
            current_user_id
          )

        _ ->
          combined_settings_for_all_resources
      end

    scheduled_section_resources =
      visible_scheduled_resources(section, combined_settings_for_all_resources)
      # group items by month and year, start date take precedence over end date
      |> group_and_sort_by_month_and_year()
      |> Enum.map(fn {{month, year}, section_resources} ->
        {{month, year},
         section_resources
         # group by week number
         |> group_and_sort_by_week_number(section)
         |> Enum.map(fn {week_number, section_resources} ->
           {week_number,
            section_resources
            |> attach_section_resource_metadata(
              page_to_containers_map,
              progress_per_resource_id,
              raw_avg_score_per_page_id,
              user_resource_attempt_counts,
              combined_settings_for_all_resources,
              last_attempt_per_page_id
            )
            # group by {end_date, module_id} and sort by end_date
            |> group_by_container_and_end_date()
            |> attach_container_metadata(containers_data_map, progress_per_resource_id, :v2)}
         end)}
      end)

    scheduled_section_resources
  end

  @doc """
  This function is the equivalent to get_ordered_schedule/3 but without the scheduling information,
  and it is aimed to be used in sections that do not have a schedule yet.

  Returns a map of all section resources for the given section, grouped by container and sorted by numbering index.

  %{{nil, nil} => sorted_container_groups}

  * {nil, nil} is used as a key instead of {month, year}, since the section is not yet scheduled
  and we need to respect the same expected output format as get_ordered_schedule/3.
  """

  def get_not_scheduled_agenda(
        %Section{analytics_version: :v1} = section,
        combined_settings_for_all_resources,
        current_user_id
      ) do
    {containers_data_map, page_to_containers_map, progress_per_resource_id,
     raw_avg_score_per_page_id, user_resource_attempt_counts, last_attempt_per_page_id} =
      build_user_data_for_section_schedule(section, current_user_id)

    combined_settings_for_all_resources =
      case combined_settings_for_all_resources do
        nil ->
          Oli.Delivery.Settings.get_combined_settings_for_all_resources(
            section.id,
            current_user_id
          )

        _ ->
          combined_settings_for_all_resources
      end

    sorted_container_groups =
      Scheduling.retrieve(section, :pages)
      |> Enum.reject(& &1.hidden)
      |> attach_section_resource_metadata(
        page_to_containers_map,
        progress_per_resource_id,
        raw_avg_score_per_page_id,
        user_resource_attempt_counts,
        combined_settings_for_all_resources,
        last_attempt_per_page_id
      )
      |> group_by_container_and_graded()
      |> attach_container_metadata(
        containers_data_map,
        progress_per_resource_id,
        :v1,
        include_min_contained_numbering_index: true
      )
      |> Enum.sort_by(fn scg ->
        scg.min_contained_numbering_index
      end)

    # %{{month, year} => sorted_container_groups}
    # month and year are nil since the section is not yet scheduled
    %{{nil, nil} => sorted_container_groups}
  end

  def get_not_scheduled_agenda(
        %Section{analytics_version: :v2} = section,
        combined_settings_for_all_resources,
        current_user_id
      ) do
    {containers_data_map, page_to_containers_map, progress_per_resource_id,
     raw_avg_score_per_page_id, user_resource_attempt_counts, last_attempt_per_page_id} =
      build_user_data_for_section_schedule(section, current_user_id)

    sorted_container_groups =
      Scheduling.retrieve(section, :pages)
      |> Enum.reject(& &1.hidden)
      |> attach_section_resource_metadata(
        page_to_containers_map,
        progress_per_resource_id,
        raw_avg_score_per_page_id,
        user_resource_attempt_counts,
        combined_settings_for_all_resources,
        last_attempt_per_page_id
      )
      |> Enum.group_by(&{&1.end_date, {&1.module_id, &1.unit_id}})
      |> attach_container_metadata(
        containers_data_map,
        progress_per_resource_id,
        :v2,
        include_min_contained_numbering_index: true
      )
      |> Enum.sort_by(fn scg ->
        scg.min_contained_numbering_index
      end)

    # %{{month, year} => sorted_container_groups}
    # month and year are nil since the section is not yet scheduled
    %{{nil, nil} => sorted_container_groups}
  end

  defp visible_scheduled_resources(section, combined_settings) do
    Scheduling.retrieve(section, :pages)
    |> Stream.map(fn
      %{removed_from_schedule: true} = resource ->
        display =
          Scheduling.for_display(Map.get(combined_settings, resource.resource_id, resource))

        %{resource | start_date: display.start_date, end_date: display.end_date}

      resource ->
        resource
    end)
    |> Enum.reject(fn resource ->
      resource.hidden or (is_nil(resource.start_date) and is_nil(resource.end_date))
    end)
  end

  defp build_user_data_for_section_schedule(section, current_user_id) do
    containers_data_map = build_containers_data_map(section)

    page_to_containers_map =
      get_ordered_containers_per_page(section)
      |> Enum.reduce(%{}, fn elem, acc ->
        Map.put(acc, elem[:page_id], elem[:containers])
      end)

    %{"container" => container_ids, "page" => page_ids} =
      Sections.get_resource_ids_group_by_resource_type(section)

    progress_per_container_id =
      Metrics.progress_across(section.id, container_ids, current_user_id)
      |> Enum.into(%{}, fn {container_id, progress} ->
        {container_id, progress || 0.0}
      end)

    progress_per_page_id =
      Metrics.progress_across_for_pages(section.id, page_ids, [current_user_id])

    progress_per_resource_id =
      Map.merge(progress_per_page_id, progress_per_container_id)
      |> Map.filter(fn {_, progress} -> progress not in [nil, 0.0] end)

    last_attempt_per_page_id =
      get_last_attempt_per_page_id(section.slug, current_user_id)
      |> Enum.into(%{})

    raw_avg_score_per_page_id =
      Metrics.raw_avg_score_across_for_pages(section, page_ids, [current_user_id])

    user_resource_attempt_counts =
      Metrics.get_all_user_resource_attempt_counts(section, current_user_id)

    {containers_data_map, page_to_containers_map, progress_per_resource_id,
     raw_avg_score_per_page_id, user_resource_attempt_counts, last_attempt_per_page_id}
  end

  defp build_containers_data_map(section) do
    container_titles = container_titles(section)

    short_labels =
      fetch_ordered_container_labels(section.slug, short_label: true)
      |> Map.new()

    Map.new(short_labels, fn {container_id, label} ->
      {container_id, %{label: label, title: container_titles[container_id]}}
    end)
  end

  defp group_and_sort_by_month_and_year(section_resources) do
    section_resources
    |> Enum.group_by(fn sr ->
      case sr do
        %SectionResource{start_date: %DateTime{month: month, year: year}} -> {month, year}
        %SectionResource{end_date: %DateTime{month: month, year: year}} -> {month, year}
        _ -> {nil, nil}
      end
    end)
    # sort by month and year such that months are chronological
    |> Enum.sort(fn first, second ->
      {{month_1, year_1}, _} = first
      {{month_2, year_2}, _} = second

      if year_1 == year_2 do
        month_1 <= month_2
      else
        year_1 <= year_2
      end
    end)
  end

  defp group_and_sort_by_week_number(section_resources, section) do
    section_resources
    |> Enum.group_by(fn sr ->
      case sr do
        %SectionResource{start_date: nil, end_date: nil} ->
          nil

        %SectionResource{start_date: nil, end_date: end_date} ->
          OliWeb.Components.Delivery.Utils.week_number(section.start_date, end_date)

        %SectionResource{start_date: start_date} ->
          OliWeb.Components.Delivery.Utils.week_number(section.start_date, start_date)
      end
    end)
    |> Enum.sort(fn first, second ->
      {week_number_1, _} = first
      {week_number_2, _} = second

      week_number_1 <= week_number_2
    end)
  end

  defp group_and_sort_by_date_range(section_resources) do
    section_resources
    |> Enum.group_by(fn sr ->
      {sr.start_date, sr.end_date}
    end)
    |> Enum.sort(fn first, second ->
      {{start_date_1, end_date_1}, resources1} = first
      {{start_date_2, end_date_2}, resources2} = second

      cond do
        start_date_1 == nil ->
          true

        start_date_2 == nil ->
          false

        # When date ranges are identical, sort by minimum numbering_index (ordinal position)
        start_date_1 == start_date_2 and end_date_1 == end_date_2 ->
          min1 = Enum.min_by(resources1, & &1.resource.numbering_index).resource.numbering_index
          min2 = Enum.min_by(resources2, & &1.resource.numbering_index).resource.numbering_index
          min1 <= min2

        true ->
          start_date_1 < start_date_2
      end
    end)
  end

  defmodule ScheduledSectionResource do
    @enforce_keys [
      :resource,
      :module_id,
      :unit_id,
      :graded,
      :purpose,
      :progress,
      :raw_avg_score,
      :resource_attempt_count,
      :effective_settings,
      :end_date,
      :last_attempt,
      :duration_minutes
    ]
    defstruct [
      :resource,
      :module_id,
      :unit_id,
      :graded,
      :purpose,
      :progress,
      :raw_avg_score,
      :resource_attempt_count,
      :effective_settings,
      :end_date,
      :last_attempt,
      :duration_minutes
    ]
  end

  defp attach_section_resource_metadata(
         section_resources,
         page_to_containers_map,
         progress_per_resource_id,
         raw_avg_score_per_page_id,
         user_resource_attempt_counts,
         combined_settings_for_all_resources,
         last_attempt_per_page_id
       ) do
    section_resources
    |> Enum.map(fn sr ->
      resource_containers = Map.get(page_to_containers_map, sr.resource_id, [])

      unit = Enum.find(resource_containers, fn container -> container["numbering_level"] == 1 end)

      module =
        Enum.find(resource_containers, fn container -> container["numbering_level"] == 2 end)

      %ScheduledSectionResource{
        resource: sr,
        module_id: module["id"],
        unit_id: unit["id"],
        graded: sr.graded,
        purpose: sr.purpose,
        progress: progress_percentage(progress_per_resource_id[sr.resource_id]),
        raw_avg_score: raw_avg_score_per_page_id[sr.resource_id],
        resource_attempt_count: user_resource_attempt_counts[sr.resource_id] || 0,
        effective_settings:
          Scheduling.for_display(combined_settings_for_all_resources[sr.resource_id]),
        end_date: sr.end_date,
        last_attempt: last_attempt_per_page_id[sr.resource_id],
        duration_minutes: sr.duration_minutes
      }
    end)
  end

  defp group_by_container_and_end_date(section_resources) do
    section_resources
    |> Enum.group_by(&{&1.end_date, {&1.module_id, &1.unit_id}})
    |> Enum.sort(fn {{end_date1, {_, _}}, resources1}, {{end_date2, {_, _}}, resources2} ->
      cond do
        end_date1 == nil ->
          false

        end_date2 == nil ->
          true

        # When end dates are equal, sort by minimum numbering_index (ordinal position)
        DateTime.compare(end_date1, end_date2) == :eq ->
          min1 = Enum.min_by(resources1, & &1.resource.numbering_index).resource.numbering_index
          min2 = Enum.min_by(resources2, & &1.resource.numbering_index).resource.numbering_index
          min1 <= min2

        true ->
          DateTime.compare(end_date1, end_date2) == :lt
      end
    end)
  end

  defp group_by_container_and_graded(items) do
    items
    |> Enum.group_by(fn %ScheduledSectionResource{
                          module_id: module_id,
                          unit_id: unit_id,
                          graded: graded
                        } ->
      {{module_id, unit_id}, graded}
    end)
  end

  defmodule ScheduledContainerGroup do
    @enforce_keys [
      :id,
      :module_id,
      :unit_id,
      :module_label,
      :unit_label,
      :container_title,
      :progress,
      :resources
    ]
    defstruct [
      :id,
      :module_id,
      :unit_id,
      :module_label,
      :unit_label,
      :container_title,
      :progress,
      :resources,
      :graded,
      :min_contained_numbering_index
    ]
  end

  defp attach_container_metadata(
         container_groups,
         containers_data_map,
         progress_per_resource_id,
         analytics_version,
         opts \\ []
       )

  defp attach_container_metadata(
         container_groups,
         containers_data_map,
         progress_per_resource_id,
         :v2,
         opts
       ) do
    Enum.map(container_groups, fn {{_end_date, {module_id, unit_id}}, scheduled_resources} ->
      parent_id = module_id || unit_id

      %ScheduledContainerGroup{
        id: UUID.uuid4(),
        module_id: module_id,
        unit_id: unit_id,
        module_label: get_in(containers_data_map, [module_id, :label]),
        unit_label: get_in(containers_data_map, [unit_id, :label]),
        container_title: get_in(containers_data_map, [parent_id, :title]),
        progress: progress_percentage(progress_per_resource_id[parent_id]),
        # Always sort resources by numbering_index for consistent ordinal ordering
        resources: Enum.sort_by(scheduled_resources, & &1.resource.numbering_index),
        min_contained_numbering_index:
          if(opts[:include_min_contained_numbering_index],
            do:
              Enum.min_by(scheduled_resources, & &1.resource.numbering_index).resource.numbering_index
          )
      }
    end)
  end

  defp attach_container_metadata(
         container_groups,
         containers_data_map,
         progress_per_resource_id,
         :v1,
         opts
       ) do
    container_groups
    |> Enum.map(fn {{{module_id, unit_id}, graded}, scheduled_resources} ->
      parent_id = module_id || unit_id

      %ScheduledContainerGroup{
        id: UUID.uuid4(),
        module_id: module_id,
        unit_id: unit_id,
        module_label: get_in(containers_data_map, [module_id, :label]),
        unit_label: get_in(containers_data_map, [unit_id, :label]),
        container_title: get_in(containers_data_map, [parent_id, :title]),
        progress: progress_percentage(progress_per_resource_id[parent_id]),
        graded: graded,
        # Always sort resources by numbering_index for consistent ordinal ordering
        resources: Enum.sort_by(scheduled_resources, & &1.resource.numbering_index),
        min_contained_numbering_index:
          if(opts[:include_min_contained_numbering_index],
            do:
              Enum.min_by(scheduled_resources, & &1.resource.numbering_index).resource.numbering_index
          )
      }
    end)
  end

  defp progress_percentage(progress) do
    case progress do
      nil -> nil
      _ -> progress * 100
    end
  end

  defp get_schedule_for_week_slice(section, settings, current_user_id, week_fn) do
    schedule = get_ordered_schedule(section, current_user_id, settings, :v2)

    schedule
    |> Enum.reduce(%{}, fn {{_month, _year}, weeks}, acc ->
      weeks
      |> Enum.filter(fn {week_number, _} -> week_fn.(week_number) end)
      |> Enum.into(%{})
      |> Map.merge(acc, fn _key, value1, value2 -> value2 ++ value1 end)
    end)
  end

  @doc """
  Returns the schedule for the current week and the next week for the given section and user.
  """
  def get_schedule_for_current_and_next_week(section, settings, current_user_id) do
    current_week_number =
      OliWeb.Components.Delivery.Utils.week_number(
        section.start_date,
        Oli.DateTime.utc_now()
      )

    get_schedule_for_week_slice(section, settings, current_user_id, fn week_number ->
      week_number in [current_week_number, current_week_number + 1]
    end)
  end

  @doc """
  Create all section resources from the given section and publication and optional hierarchy definition.
  The hierarchy definition is a map of resource ids to the list of directly contained children (referenced
  by resource ids) for that parent.  The hierarchy definition must contain an entry for every container that will appear
  in the course section resources.  An example of the hierarchy definition with the root (1) and three
  top-level units (resource ids 2, 3, 4):

  ```
  %{
    1 => [2, 3, 4],
    2 => [5, 6, 7],
    3 => [8, 9],
    4 => [10]
  }
  ```

  If the hierarchy definition argument is omitted, a default hierarchy definition will be generated from
  the project's root revision and its children, recursively.

  Returns the root section resource record.

  ## Examples
      iex> create_section_resources(section, publication, hierarchy_definition)
      {:ok, %SectionResource{}}
  """
  def create_section_resources(
        %Section{} = section,
        %Publication{
          id: publication_id,
          root_resource_id: root_resource_id,
          project_id: project_id
        } = publication,
        hierarchy_definition \\ nil
      ) do
    Repo.transaction(fn ->
      published_resources_by_resource_id = published_resources_map(publication.id)

      %PublishedResource{revision: root_revision} =
        published_resources_by_resource_id[root_resource_id]

      # If a custom hierarchy_definition was supplied, use it, otherwise
      # use the hierarchy defined by the project
      hierarchy_definition =
        case hierarchy_definition do
          nil ->
            create_hierarchy_definition_from_project(
              published_resources_by_resource_id,
              root_revision,
              %{}
            )

          other ->
            other
        end

      numbering_tracker = Numbering.init_numbering_tracker()
      level = 0
      processed_ids = []

      # Generate all the section resource slugs at the same time
      titles =
        published_resources_by_resource_id
        |> Map.values()
        |> Enum.map(fn %PublishedResource{revision: revision} ->
          revision.title
        end)

      section_resource_slugs =
        Enum.zip(
          titles,
          Slug.generate(
            :section_resources,
            titles
          )
        )
        |> Enum.into(%{})

      # Transverse the hierarchy and create a list containing the SectionResource maps to be inserted
      {section_resources, _, _} =
        build_section_resource_insertion(%{
          section: section,
          publication: publication,
          published_resources_by_resource_id: published_resources_by_resource_id,
          processed_ids: processed_ids,
          revision: root_revision,
          level: level,
          numbering_tracker: numbering_tracker,
          hierarchy_definition: hierarchy_definition,
          date: DateTime.utc_now() |> DateTime.truncate(:second),
          slugs: section_resource_slugs
        })

      # Insert all the section resources without their children
      {_count, section_resources} =
        Repo.insert_all(SectionResource, section_resources,
          returning: [:id, :resource_id, :inserted_at, :updated_at]
        )

      processed_ids = Enum.map(section_resources, & &1.resource_id)

      # Rebuild the section resources (with the id they have in the database) and add their children
      section_resources_by_resource_id =
        Enum.reduce(section_resources, %{}, fn sr, map ->
          Map.put(map, sr.resource_id, sr)
        end)

      section_resources =
        Enum.reduce(section_resources, [], fn sr, section_resources ->
          children = hierarchy_definition[sr.resource_id]

          if !is_nil(children) and length(children) > 0 do
            sr =
              Map.put(
                sr,
                :children,
                Enum.map(hierarchy_definition[sr.resource_id] || [], fn child_resource_id ->
                  case section_resources_by_resource_id[child_resource_id] do
                    nil ->
                      Logger.error(
                        "Resource #{child_resource_id} is referenced in the hierarchy but does not exist in the publication"
                      )

                      nil

                    %SectionResource{id: id} ->
                      id
                  end
                end)
                |> Enum.filter(&(&1 != nil))
              )
              |> Map.take([:id, :children, :inserted_at, :updated_at])

            [sr | section_resources]
          else
            section_resources
          end
        end)

      # Update children for the section resources that were just created in the database
      # (only when it's necessary to do so)
      Repo.insert_all(SectionResource, section_resources,
        returning: [:id, :resource_id, :children],
        on_conflict: {:replace, [:children]},
        conflict_target: [:id]
      )

      survey_id =
        Project
        |> where([p], p.id == ^section.base_project_id)
        |> select([p], p.required_survey_resource_id)
        |> Repo.one()

      # Add objective hierarchies to hierarchy_definition for non-structural resources
      hierarchy_definition_with_objectives =
        add_objective_hierarchies_to_definition(
          hierarchy_definition,
          published_resources_by_resource_id,
          processed_ids
        )

      # create any remaining section resources which are not in the hierarchy
      create_nonstructural_section_resources(section.id, [publication_id],
        skip_resource_ids: processed_ids,
        required_survey_resource_id: survey_id,
        hierarchy_definition: hierarchy_definition_with_objectives
      )

      root_section_resource_id = section_resources_by_resource_id[root_resource_id].id

      update_section(section, %{root_section_resource_id: root_section_resource_id})
      |> case do
        {:ok, section} ->
          add_source_project(section, project_id, publication_id)

          Repo.preload(section, [:root_section_resource, :section_project_publications])

        e ->
          e
      end
    end)
  end

  # The following function receives a hierarchy and recursively builds a list with the
  # SectionResource maps that will be inserted in the database.
  defp build_section_resource_insertion(%{
         section: section,
         publication: publication,
         published_resources_by_resource_id: published_resources_by_resource_id,
         processed_ids: processed_ids,
         revision: revision,
         level: level,
         numbering_tracker: numbering_tracker,
         hierarchy_definition: hierarchy_definition,
         date: date,
         slugs: slugs
       }) do
    {numbering_index, numbering_tracker} =
      Numbering.next_index(numbering_tracker, level, revision)

    children = Map.get(hierarchy_definition, revision.resource_id, [])

    # Transform each child of the revision into a section resource
    {children, numbering_tracker, slugs} =
      Enum.reduce(
        children,
        {[], numbering_tracker, slugs},
        fn resource_id, {processed_children, numbering_tracker, slugs} ->
          case published_resources_by_resource_id[resource_id] do
            nil ->
              Logger.error(
                "Resource #{resource_id} is referenced in the hierarchy but does not exist in the publication"
              )

              {processed_children, numbering_tracker, slugs}

            %PublishedResource{revision: child} ->
              {section_resources, numbering_tracker, slugs} =
                build_section_resource_insertion(%{
                  section: section,
                  publication: publication,
                  published_resources_by_resource_id: published_resources_by_resource_id,
                  processed_ids: processed_ids,
                  revision: child,
                  level: level + 1,
                  numbering_tracker: numbering_tracker,
                  hierarchy_definition: hierarchy_definition,
                  date: date,
                  slugs: slugs
                })

              {section_resources ++ processed_children, numbering_tracker, slugs}
          end
        end
      )

    slug = Map.get(slugs, revision.title)

    # If the slug is a list it's because other resources in the hierarchy have the same title, so
    # we need to remove that slug from the list so it doesn't get used again
    {slug, slugs} =
      if is_list(slug) do
        slug = List.first(slug)

        slugs =
          Map.update(slugs, revision.title, [], fn slug_list ->
            Enum.filter(slug_list, &(&1 != slug))
          end)

        {slug, slugs}
      else
        {slug, slugs}
      end

    # Return the section resource for the revision along with all the section resources
    # for the revision's children
    section_resources = [
      # The below is necessary because Repo.insert_all/3 receives a map, not a struct
      # The below is necessary because Repo.insert_all/3 doesn't autogenerate values
      %SectionResource{
        numbering_index: numbering_index,
        numbering_level: level,
        slug: slug,
        collab_space_config: revision.collab_space_config,
        ai_enabled: revision.ai_enabled,
        max_attempts: revision.max_attempts || 0,
        resource_id: revision.resource_id,
        project_id: publication.project_id,
        scoring_strategy_id: revision.scoring_strategy_id,
        assessment_mode: revision.assessment_mode,
        batch_scoring: revision.batch_scoring,
        replacement_strategy: revision.replacement_strategy,
        section_id: section.id,
        retake_mode: revision.retake_mode
      }
      |> SectionResource.to_map()
      |> Map.delete(:id)
      |> Map.merge(%{
        inserted_at: date,
        updated_at: date
      })
      | children
    ]

    {section_resources, numbering_tracker, slugs}
  end

  def get_project_by_section_resource(section_id, resource_id) do
    Repo.one(
      from(s in SectionResource,
        join: p in Project,
        on: s.project_id == p.id,
        where: s.section_id == ^section_id and s.resource_id == ^resource_id,
        select: p
      )
    )
  end

  def get_section_resource(section_id, resource_id) do
    Repo.one(
      from(s in SectionResource,
        where: s.section_id == ^section_id and s.resource_id == ^resource_id,
        preload: [:scoring_strategy],
        select: s
      )
    )
  end

  @doc """
  Returns the section resource for the given section slug and resource id, with the resource type id
  """
  @spec get_section_resource_with_resource_type(
          section_slug :: String.t(),
          resource_id :: integer()
        ) ::
          %SectionResource{} | nil
  def get_section_resource_with_resource_type(section_slug, resource_id) do
    Repo.one(
      from(
        [sr, _s, _spp, _pr, rev] in DeliveryResolver.section_resource_revisions(section_slug),
        where: sr.resource_id == ^resource_id,
        select: %{sr | resource_type_id: rev.resource_type_id}
      )
    )
  end

  def get_section_revision_for_resource(section_slug, resource_id) do
    Repo.one(
      from(
        [sr, _s, _spp, _pr, rev] in DeliveryResolver.section_resource_revisions(section_slug),
        where: sr.resource_id == ^resource_id,
        select: rev
      )
    )
  end

  def get_section_resources(section_id) do
    from(sr in SectionResource,
      where: sr.section_id == ^section_id
    )
    |> Repo.all()
  end

  @doc """
  Returns information about the projects that have been remixed in a section.

  ## Examples

      iex> get_remixed_projects(1, 1)
      [%{id: 2, description: "description of project 2", title: "Project 2", ...}]

      iex> get_remixed_projects(1, 2)
      []
  """

  def get_remixed_projects(section_id, current_project_id) do
    Repo.all(
      from(
        project in Project,
        join: spp in SectionsProjectsPublications,
        on: spp.project_id == project.id,
        join: pub in Publication,
        on: pub.id == spp.publication_id,
        where:
          spp.section_id == ^section_id and
            spp.project_id != ^current_project_id,
        select: %{
          id: project.id,
          title: project.title,
          description: project.description,
          publication: pub
        }
      )
    )
  end

  @doc """
  Returns a map of project_id to the latest available publication for that project
  if a newer publication is available.
  """
  def check_for_available_publication_updates(%Section{id: section_id}) do
    from(spp in SectionsProjectsPublications,
      as: :spp,
      where: spp.section_id == ^section_id,
      join: current_pub in Publication,
      on: current_pub.id == spp.publication_id,
      join: proj in Project,
      on: proj.id == spp.project_id,
      inner_lateral_join:
        latest_pub in subquery(
          from(p in Publication,
            where: p.project_id == parent_as(:spp).project_id and not is_nil(p.published),
            group_by: p.id,
            # secondary sort by id is required here to guarantee a deterministic latest record
            # (esp. important in unit tests where subsequent publications can be published instantly)
            order_by: [desc: p.published, desc: p.id],
            limit: 1
          )
        ),
      on: true,
      preload: [:project],
      select: {spp, current_pub, latest_pub}
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn {spp, current_pub, latest_pub}, acc ->
      if current_pub.id != latest_pub.id do
        latest_pub =
          latest_pub
          |> Map.put(:project, spp.project)

        Map.put(acc, spp.project_id, latest_pub)
      else
        acc
      end
    end)
  end

  @doc """
  Counts active blueprint sections for the given project that have at least one
  available publication update.
  """
  def count_available_blueprint_updates(%Project{id: project_id}) do
    from(s in Section,
      as: :section,
      where: s.base_project_id == ^project_id and s.type == :blueprint and s.status == :active,
      join: spp in SectionsProjectsPublications,
      as: :spp,
      on: spp.section_id == s.id,
      join: current_pub in Publication,
      on: current_pub.id == spp.publication_id,
      inner_lateral_join:
        latest_pub in subquery(
          from(p in Publication,
            where: p.project_id == parent_as(:spp).project_id and not is_nil(p.published),
            order_by: [desc: p.published, desc: p.id],
            limit: 1
          )
        ),
      on: true,
      where: current_pub.id != latest_pub.id,
      select: count(s.id, :distinct)
    )
    |> Repo.one()
  end

  @doc """
  Returns a set of blueprint section ids from the given list that have at least
  one available publication update.
  """
  def blueprint_ids_with_available_updates([]), do: MapSet.new()

  def blueprint_ids_with_available_updates(blueprints) when is_list(blueprints) do
    section_ids = Enum.map(blueprints, & &1.id)
    project_ids = Enum.map(blueprints, & &1.base_project_id) |> Enum.uniq()

    latest_publications =
      from(p in Publication,
        where: p.project_id in ^project_ids and not is_nil(p.published),
        distinct: p.project_id,
        order_by: [asc: p.project_id, desc: p.published, desc: p.id],
        select: %{project_id: p.project_id, id: p.id}
      )

    from(s in Section,
      where: s.id in ^section_ids and s.type == :blueprint and s.status == :active,
      join: spp in SectionsProjectsPublications,
      on: spp.section_id == s.id,
      join: current_pub in Publication,
      on: current_pub.id == spp.publication_id,
      join: latest_pub in subquery(latest_publications),
      on: latest_pub.project_id == spp.project_id,
      where: current_pub.id != latest_pub.id,
      select: s.id,
      distinct: true
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  Returns a map of publication ids as keys for which updates are in progress for the
  given section

  ## Examples
      iex> check_for_updates_in_progress(section)
      %{1 => true, 3 => true}
  """
  def check_for_updates_in_progress(%Section{slug: section_slug}) do
    Oban.Job
    |> where([j], j.state in ["available", "executing", "scheduled"])
    |> where([j], j.queue == "updates")
    |> where([j], fragment("?->>'section_slug' = ?", j.args, ^section_slug))
    |> Repo.all()
    |> Enum.reduce(%{}, fn %Oban.Job{args: %{"publication_id" => publication_id}}, acc ->
      Map.put_new(acc, publication_id, true)
    end)
  end

  @doc """
  Adds a source project to the section pinned to the specified publication.
  """
  def add_source_project(section, project_id, publication_id) do
    # create a section project publication association
    Ecto.build_assoc(section, :section_project_publications, %{
      project_id: project_id,
      publication_id: publication_id
    })
    |> Repo.insert!()
  end

  def get_current_publication(section_id, project_id) do
    from(spp in SectionsProjectsPublications,
      join: pub in Publication,
      on: spp.publication_id == pub.id,
      where: spp.section_id == ^section_id and spp.project_id == ^project_id,
      select: pub
    )
    |> Repo.one!()
  end

  def get_current_publications(section_id) do
    from(spp in SectionsProjectsPublications,
      join: pub in Publication,
      on: spp.publication_id == pub.id,
      where: spp.section_id == ^section_id,
      select: pub
    )
    |> Repo.all()
  end

  @doc """
  Updates a single project in a section to use the specified publication
  """
  def update_section_project_publication(
        %Section{id: section_id},
        project_id,
        publication_id
      ) do
    from(spp in SectionsProjectsPublications,
      where: spp.section_id == ^section_id and spp.project_id == ^project_id
    )
    |> Repo.update_all(set: [publication_id: publication_id])
  end

  @doc """
  Rebuilds a section by upserting any new or existing section resources and removing any
  deleted section resources. Also updates the project publication mappings based on the
  given project_publications map.

  If a finalized hierarchy node is given, then the section will be rebuilt from it. Otherwise, it
  will be rebuilt from a list of section resources.

  The transaction locks the Section before writing SectionResources to serialize with JIT migration.

  project_publications is a map of the project id to the pinned publication for the section.
  %{1 => %Publication{project_id: 1, ...}, ...}
  """
  def rebuild_section_curriculum(
        %Section{id: section_id} = section,
        %HierarchyNode{} = hierarchy,
        project_publications
      ) do
    if Hierarchy.finalized?(hierarchy) do
      Multi.new()
      |> Multi.run(:lock_section, fn _repo, _ ->
        {:ok, SectionResourceMigration.lock_section!(section_id)}
      end)
      |> Multi.run(:keep_original_required_assessments_for_certificate, fn _repo, _ ->
        # guarantee no added assessments are required for gaining a certificate
        Certificates.switch_certificate_to_custom_assessments(section)
      end)
      |> Multi.run(:rebuild_section_resources, fn _repo, _ ->
        # ensure there are no duplicate resources so as to not violate the
        # section_resource [section_id, resource_id] database constraint
        hierarchy =
          Hierarchy.purge_duplicate_resources(hierarchy)
          |> Hierarchy.finalize()

        # generate a new set of section resources based on the hierarchy
        {section_resources, _} = collapse_section_hierarchy(hierarchy, section_id)

        rebuild_section_resources(section, section_resources, project_publications, hierarchy)
      end)
      |> Multi.run(
        :side_effects,
        fn _repo, _ ->
          {:ok, PostProcessing.apply(section, :all)}
        end
      )
      |> Repo.transaction()

      # reset any section cached data
      SectionCache.clear(section.slug)

      Oli.Delivery.DepotCoordinator.clear_synchronously(
        Oli.Delivery.Sections.SectionResourceDepot.depot_desc(),
        section_id
      )

      # guarantee a deleted assessment is not required for gaining a certificate
      Certificates.purge_deleted_assessments_from_certificate(section)
    else
      throw(
        "Cannot rebuild section curriculum with a hierarchy that has unfinalized changes. See Oli.Delivery.Hierarchy.finalize/1 for details."
      )
    end
  end

  def rebuild_section_resources(
        section: %Section{id: section_id} = section,
        publication: publication
      ) do
    section
    |> Section.changeset(%{root_section_resource_id: nil})
    |> Repo.update!()

    from(sr in SectionResource,
      where: sr.section_id == ^section_id
    )
    |> Repo.delete_all()

    from(spp in SectionsProjectsPublications,
      where: spp.section_id == ^section_id
    )
    |> Repo.delete_all()

    create_section_resources(section, publication)
  end

  @doc """
  Rebuilds section resources and publication mappings from a finalized hierarchy.

  Locks the Section before projection writes, retaining the lock through any enclosing transaction.
  """
  def rebuild_section_resources(
        %Section{id: section_id} = section,
        section_resources,
        project_publications,
        hierarchy
      )
      when is_list(section_resources) do
    Repo.transaction(fn ->
      SectionResourceMigration.lock_section!(section_id)

      previous_section_resource_ids =
        get_section_resources(section_id)
        |> Enum.map(fn sr -> sr.id end)

      # Upsert all hierarchical section resources. Some of these records may have
      # just been created, but that's okay we will just update them again
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      placeholders = %{timestamp: now}

      section_resource_rows =
        section_resources
        |> Enum.map(fn section_resource ->
          %{
            SectionResource.to_map(section_resource)
            | inserted_at: {:placeholder, :timestamp},
              updated_at: {:placeholder, :timestamp}
          }
        end)

      Database.batch_insert_all(SectionResource, section_resource_rows,
        placeholders: placeholders,
        on_conflict:
          {:replace_all_except,
           [
             :inserted_at,
             :scoring_strategy_id,
             :scheduling_type,
             :manually_scheduled,
             :removed_from_schedule,
             :secure_delivery,
             :start_date,
             :end_date,
             :collab_space_config,
             :explanation_strategy,
             :max_attempts,
             :retake_mode,
             :assessment_mode,
             :password,
             :late_submit,
             :late_start,
             :time_limit,
             :grace_period,
             :review_submission,
             :feedback_mode,
             :feedback_scheduled_date
           ]},
        conflict_target: [:section_id, :resource_id]
      )

      # Cleanup any deleted or non-hierarchical section resources
      processed_section_resources_by_id =
        section_resources
        |> Enum.reduce(%{}, fn sr, acc -> Map.put_new(acc, sr.id, sr) end)

      section_resource_ids_to_delete =
        previous_section_resource_ids
        |> Enum.filter(fn sr_id -> !Map.has_key?(processed_section_resources_by_id, sr_id) end)

      from(sr in SectionResource,
        where: sr.id in ^section_resource_ids_to_delete
      )
      |> Repo.delete_all()

      # Upsert section project publications ensure section project publication mappings are up to date
      project_publications
      |> Enum.map(fn {project_id, pub} ->
        %{
          section_id: section_id,
          project_id: project_id,
          publication_id: pub.id,
          inserted_at: {:placeholder, :timestamp},
          updated_at: {:placeholder, :timestamp}
        }
      end)
      |> then(
        &Repo.insert_all(SectionsProjectsPublications, &1,
          placeholders: placeholders,
          on_conflict: {:replace_all_except, [:inserted_at]},
          conflict_target: [:section_id, :project_id]
        )
      )

      # Cleanup any unused project publication mappings
      section_project_ids =
        section_resources
        |> Enum.reduce(%{}, fn sr, acc ->
          Map.put_new(acc, sr.project_id, true)
        end)
        |> Enum.map(fn {project_id, _} -> project_id end)

      from(spp in SectionsProjectsPublications,
        where: spp.section_id == ^section_id and spp.project_id not in ^section_project_ids
      )
      |> Repo.delete_all()

      # Finally, create all non-hierarchical section resources for all projects used in the section
      publication_ids =
        section_project_ids
        |> Enum.map(fn project_id ->
          project_publications[project_id]
          |> then(fn %{id: publication_id} -> publication_id end)
        end)

      processed_resource_ids =
        processed_section_resources_by_id
        |> Enum.map(fn {_id, %{resource_id: resource_id}} -> resource_id end)

      survey_id =
        Project
        |> where([p], p.id == ^section.base_project_id)
        |> select([p], p.required_survey_resource_id)
        |> Repo.one()

      create_nonstructural_section_resources(section_id, publication_ids,
        skip_resource_ids: processed_resource_ids,
        required_survey_resource_id: survey_id,
        hierarchy_definition: nil
      )

      # Rebuild section previous next index
      PreviousNextIndex.rebuild(section, hierarchy)

      {:ok, _} = rebuild_contained_pages(section, section_resources)
      {:ok, _} = rebuild_contained_objectives(section)

      section_resources
    end)
  end

  def get_contained_pages(%Section{id: section_id}) do
    from(cp in ContainedPage,
      where: cp.section_id == ^section_id
    )
    |> Repo.all()
  end

  @doc """
  Rebuilds the "contained pages" relations for a course section.  A "contained page" for a
  container is the full set of pages found immediately within that container or in any of
  its sub-containers.  For every container in a course section, one row will exist in this
  "contained pages" table for each contained page.  This allows a straightforward join through
  this relation from a container to then all of its contained pages - to power calculations like
  aggregating progress complete across all pages within a container.
  """
  def rebuild_contained_pages(%{id: section_id} = section) do
    section_resources =
      from(sr in SectionResource, where: sr.section_id == ^section_id)
      |> select([sr], %{id: sr.id, resource_id: sr.resource_id, children: sr.children})
      |> Repo.all()

    rebuild_contained_pages(section, section_resources)
  end

  def rebuild_contained_pages(
        %{slug: slug, id: section_id, root_section_resource_id: root_section_resource_id},
        section_resources
      ) do
    # First start be deleting all existing contained pages for this section.
    from(cp in ContainedPage, where: cp.section_id == ^section_id)
    |> Repo.delete_all()

    # We will need the set of resource ids for all containers in the hierarchy.
    container_type_id = Oli.Resources.ResourceType.id_for_container()

    container_ids =
      from([rev: rev] in Oli.Publishing.DeliveryResolver.section_resource_revisions(slug),
        where: rev.resource_type_id == ^container_type_id and rev.deleted == false,
        select: rev.resource_id
      )
      |> Repo.all()
      |> MapSet.new()

    # From the section resources, locate the root section resource, and also create a lookup map
    # from section_resource id to each section resource.
    root = Enum.find(section_resources, fn sr -> sr.id == root_section_resource_id end)
    map = Enum.reduce(section_resources, %{}, fn sr, map -> Map.put(map, sr.id, sr) end)

    # Now recursively traverse the containers within the course section hierarchy, starting with the root
    # to build a map of page resource_ids to lists of the ancestor container resource_ids.  The resultant
    # map will look like:
    #
    # %{
    #   234 => [32, 25, nil],
    #   135 => [33, 25, nil],
    #   299 => [25, nil],
    #   408 => [nil]
    # }
    #
    # The `nil` entries above represent their presence in the root container, and each preceding resource id
    # references a parent container (like Unit, module, etc).  All container references besides the root are
    # true resource_id references, and not ids of the section resoource.
    #
    page_map = rebuild_contained_pages_helper(root, {[nil], %{}, map, container_ids})

    # Now convert the page_map to a list of maps for bulk insert
    insertions =
      Enum.reduce(page_map, [], fn {page_id, ancestors}, all ->
        Enum.map(ancestors, fn id ->
          %{section_id: section_id, container_id: id, page_id: page_id}
        end) ++ all
      end)

    insertion_count = Repo.insert_all(ContainedPage, insertions)

    # Finally, update the contained_page_count of the container section resource
    # records.  We calculate this and cache it on the section resource to simplify
    # the queries that calculate progress
    {:ok, _} = set_contained_page_counts(section_id)

    {:ok, insertion_count}
  end

  # Recursive helper to traverse the hierarchy of the section resources and create the page to ancestor
  # container map.
  defp rebuild_contained_pages_helper(sr, {ancestors, page_map, all, container_ids}) do
    case sr do
      nil ->
        %{}

      _ ->
        case Enum.map(sr.children, fn sr_id ->
               sr = Map.get(all, sr_id)

               case sr do
                 nil ->
                   nil

                 _ ->
                   case MapSet.member?(container_ids, sr.resource_id) do
                     true ->
                       rebuild_contained_pages_helper(
                         sr,
                         {[sr.resource_id | ancestors], page_map, all, container_ids}
                       )
                       |> Map.merge(page_map)

                     false ->
                       Map.put(page_map, sr.resource_id, ancestors)
                   end
               end
             end)
             |> Enum.filter(fn m -> !is_nil(m) end) do
          [] -> %{}
          other -> Enum.reduce(other, fn m, a -> Map.merge(m, a) end)
        end
    end
  end

  defp set_contained_page_counts(section_id) do
    sql = """
    UPDATE section_resources
    SET
      contained_page_count = subquery.count,
      updated_at = NOW()
    FROM (
        SELECT COUNT(*) as count, container_id
        FROM contained_pages
        WHERE section_id = $1
        GROUP BY container_id
    ) AS subquery
    WHERE section_resources.resource_id = subquery.container_id and section_resources.section_id = $2
    """

    Ecto.Adapters.SQL.query(Repo, sql, [section_id, section_id])
  end

  @doc """
  Rebuilds the "contained objectives" relations for a course section. A "contained objective" for a
  container is the full set of objectives found within the activities (within the pages) included in the container or in any of
  its sub-containers.  For every container in a course section, one row will exist in this
  "contained objectives" table for each contained objective. This allows a straightforward join through
  this relation from a container to then all of its contained objectives.
  It includes both objectives attached directly to pages and objectives attached to activities
  within those pages.

  There will be always at least one entry per objective with the container_id being nil, which represents the inclusion of the objective in the root container.
  """

  def rebuild_contained_objectives(section) do
    timestamps = %{
      inserted_at: {:placeholder, :now},
      updated_at: {:placeholder, :now}
    }

    placeholders = %{
      now: DateTime.utc_now() |> DateTime.truncate(:second)
    }

    Multi.new()
    |> Multi.delete_all(
      :delete_all_objectives,
      from(ContainedObjective, where: [section_id: ^section.id])
    )
    |> Multi.run(:contained_objectives, &build_contained_objectives(&1, &2, section.slug))
    |> Multi.insert_all(
      :inserted_contained_objectives,
      ContainedObjective,
      &objectives_with_timestamps(&1, timestamps),
      placeholders: placeholders
    )
    |> Repo.transaction()
    |> case do
      {:ok, res} ->
        {:ok, res}

      {:error, _, changeset, _} ->
        {:error, changeset}
    end
  end

  def build_contained_objectives(repo, _changes, section_slug) do
    page_type_id = ResourceType.id_for_page()
    activity_type_id = ResourceType.id_for_activity()

    section_id = repo.one(from(s in Section, where: s.slug == ^section_slug, select: s.id))

    # Read current contained pages tuples
    contained_pages =
      repo.all(
        from(cp in ContainedPage,
          where: cp.section_id == ^section_id
        )
      )

    # Get all activity ids for all contained pages, via a JSONB query across model content
    mark = Oli.Timing.mark()

    page_activities =
      from(
        [rev: rev] in DeliveryResolver.section_resource_revisions(section_slug),
        select: %{
          page_id: rev.resource_id,
          activity_ids:
            fragment(
              "SELECT array_agg(activity_id) FROM get_all_activity_references(?)",
              rev.content
            )
        },
        where: not rev.deleted and rev.resource_type_id == ^page_type_id
      )
      |> repo.all()
      |> Enum.reduce(%{}, fn %{page_id: page_id, activity_ids: activity_ids}, acc ->
        Map.put(acc, page_id, activity_ids || [])
      end)

    Logger.info("build_contained_objectives pages: #{Oli.Timing.elapsed(mark) / 1000 / 1000}ms")
    mark = Oli.Timing.mark()

    page_objectives =
      from(
        [rev: rev] in DeliveryResolver.section_resource_revisions(section_slug),
        select: %{
          page_id: rev.resource_id,
          objectives: rev.objectives
        },
        where: not rev.deleted and rev.resource_type_id == ^page_type_id
      )
      |> repo.all()
      |> Enum.reduce(%{}, fn %{page_id: page_id, objectives: objectives}, acc ->
        Map.put(acc, page_id, objective_ids_from_objectives_map(objectives))
      end)

    activity_objectives =
      from(
        [rev: rev] in DeliveryResolver.section_resource_revisions(section_slug),
        join: obj in fragment("jsonb_each_text(?)", rev.objectives),
        on: true,
        select: %{
          activity_id: rev.resource_id,
          objective_id: fragment("jsonb_array_elements_text(?::jsonb)::integer", obj.value)
        },
        where: rev.deleted == false and rev.resource_type_id == ^activity_type_id
      )
      |> repo.all()
      |> Enum.reduce(%{}, fn %{activity_id: activity_id, objective_id: objective_id}, acc ->
        case Map.get(acc, activity_id) do
          nil -> Map.put(acc, activity_id, [objective_id])
          objs -> Map.put(acc, activity_id, [objective_id | objs])
        end
      end)

    Logger.info(
      "build_contained_objectives activities: #{Oli.Timing.elapsed(mark) / 1000 / 1000}ms"
    )

    mark = Oli.Timing.mark()

    # Build a list of ContainedObjective tuples by mapping over the ContainedPages
    # tuples
    contained_objectives =
      Enum.map(contained_pages, fn cp ->
        # Get the activity ids for the page
        activity_ids = Map.get(page_activities, cp.page_id, [])

        # Get the objective ids attached to the page itself and to any contained activities
        objective_ids =
          Map.get(page_objectives, cp.page_id, []) ++
            Enum.flat_map(activity_ids, fn activity_id ->
              Map.get(activity_objectives, activity_id, [])
            end)

        # Build a ContainedObjective tuple for each objective
        Enum.map(objective_ids, fn objective_id ->
          %{
            section_id: section_id,
            container_id: cp.container_id,
            objective_id: objective_id
          }
        end)
      end)
      |> List.flatten()
      |> Enum.uniq()

    Logger.info(
      "build_contained_objectives contained_objectives: #{Oli.Timing.elapsed(mark) / 1000 / 1000}ms"
    )

    {:ok, contained_objectives}
  end

  defp objectives_with_timestamps(%{contained_objectives: contained_objectives}, timestamps) do
    Enum.map(contained_objectives, &Map.merge(&1, timestamps))
  end

  defp objective_ids_from_objectives_map(objectives) when objectives in [nil, %{}], do: []

  defp objective_ids_from_objectives_map(objectives) when is_map(objectives) do
    objectives
    |> Enum.flat_map(fn
      {_key, value} when is_list(value) -> value
      {_key, value} when is_map(value) -> objective_ids_from_objectives_map(value)
      {_key, value} when is_integer(value) -> [value]
      {_key, _value} -> []
    end)
    |> Enum.filter(&is_integer/1)
  end

  defp objective_ids_from_objectives_map(_), do: []

  @doc """
  Returns the contained objectives for a given section and container.
  If the container id is nil, then it returns the contained objectives for the root container (all objectives of the section).
  """
  def get_section_contained_objectives(section_id, nil) do
    Repo.all(
      from(co in ContainedObjective,
        where: co.section_id == ^section_id and is_nil(co.container_id),
        select: co.objective_id
      )
    )
  end

  def get_section_contained_objectives(section_id, container_id) do
    Repo.all(
      from(co in ContainedObjective,
        where: [section_id: ^section_id, container_id: ^container_id],
        select: co.objective_id
      )
    )
  end

  @doc """
  Returns true when the requested section scope contains at least one graded page.

  Passing `nil` checks the entire course scope. Passing a `container_id` checks the
  selected container subtree using the `contained_pages` relation, so graded pages
  nested under descendant containers are included in the result.
  """
  @spec section_container_has_graded_pages?(integer(), integer() | nil) :: boolean()
  def section_container_has_graded_pages?(section_id, container_id \\ nil)

  def section_container_has_graded_pages?(section_id, nil) when is_integer(section_id) do
    page_type_id = ResourceType.id_for_page()

    from(sr in SectionResource,
      where:
        sr.section_id == ^section_id and
          sr.graded == true and
          sr.resource_type_id == ^page_type_id
    )
    |> Repo.exists?()
  end

  def section_container_has_graded_pages?(section_id, container_id)
      when is_integer(section_id) and is_integer(container_id) do
    page_type_id = ResourceType.id_for_page()

    from(cp in ContainedPage,
      join: sr in SectionResource,
      on: sr.resource_id == cp.page_id and sr.section_id == cp.section_id,
      where:
        cp.section_id == ^section_id and
          cp.container_id == ^container_id and
          sr.graded == true and
          sr.resource_type_id == ^page_type_id
    )
    |> Repo.exists?()
  end

  def section_container_has_graded_pages?(_, _), do: false

  def get_learning_objectives_for_container_id(section_id, container_id) do
    from(
      rev in Revision,
      join: co in ContainedObjective,
      on: co.objective_id == rev.resource_id,
      where: co.section_id == ^section_id and co.container_id == ^container_id,
      select: %{title: rev.title}
    )
    |> Repo.all()
  end

  @doc """
  Serializes projection writes with JIT migration by locking the Section first.

  Gracefully applies the specified publication update to a given section by leaving the existing
  curriculum and section modifications in-tact while applying the structural changes that
  occurred between the old and new publication.

  This implementation makes the assumption that a resource_id is unique within a curriculum.
  That is, a resource can only allowed to be added once in a single location within a curriculum.
  This makes it simpler to apply changes to the existing curriculum but if necessary, this implementation
  could be extended to not just apply the changes to the first node found that contains the changed resource,
  but any/all nodes in the hierarchy which reference the changed resource.

  Missing LTI selections (resource configurations chosen in external tools) are
  initialized within the update transaction, preserving existing section choices.
  Failed initialization never reports a completed update.
  """
  @spec apply_publication_update(%Section{}, integer()) :: {:ok, {:ok}} | {:error, term()}
  def apply_publication_update(
        %Section{id: section_id} = section,
        publication_id
      ) do
    Broadcaster.broadcast_update_progress(section.id, publication_id, 0)

    new_publication = Publishing.get_publication!(publication_id)
    project_id = new_publication.project_id
    current_publication = get_current_publication(section_id, project_id)

    # fetch diff from cache if one is available. If not, compute one on the fly
    diff = Publishing.get_publication_diff(current_publication, new_publication)

    result =
      case diff do
        %PublicationDiff{classification: classification}
        when classification in [:minor, :no_changes] ->
          current_hierarchy = MinimalHierarchy.full_hierarchy(section.slug)
          perform_update(:minor, section, project_id, new_publication, current_hierarchy)

        %PublicationDiff{classification: :major} ->
          cond do
            # Case 1: The course section is based on this project, but is not a product and is not seeded from a product
            section.base_project_id == project_id and section.type == :enrollable and
                is_nil(section.blueprint_id) ->
              perform_update(
                :major,
                section,
                project_id,
                current_publication,
                new_publication
              )

            # Case 2: The course section is based on this project and was seeded from a product
            section.base_project_id == project_id and !is_nil(section.blueprint_id) ->
              if section.blueprint.apply_major_updates do
                perform_update(:major, section, project_id, current_publication, new_publication)
              else
                current_hierarchy = MinimalHierarchy.full_hierarchy(section.slug)
                perform_update(:minor, section, project_id, new_publication, current_hierarchy)
              end

            # Case 3: The course section is a product based on this project
            section.base_project_id == project_id and section.type == :blueprint ->
              current_hierarchy = MinimalHierarchy.full_hierarchy(section.slug)
              perform_update(:minor, section, project_id, new_publication, current_hierarchy)

            # Case 4: The course section is not based on this project (but it remixes some materials from project)
            true ->
              current_hierarchy = MinimalHierarchy.full_hierarchy(section.slug)
              perform_update(:minor, section, project_id, new_publication, current_hierarchy)
          end
      end

    case result do
      {:ok, _} -> Broadcaster.broadcast_update_progress(section.id, new_publication.id, :complete)
      _ -> Broadcaster.broadcast_update_progress(section.id, new_publication.id, 0)
    end

    result
  end

  # Applies a minor publication change using the current section hierarchy and new
  # publication pin. Missing tool configurations are initialized in the same
  # transaction, while existing instructor choices are preserved.
  defp perform_update(:minor, section, project_id, new_publication, current_hierarchy) do
    mark = Oli.Timing.mark()

    result =
      Repo.transaction(fn ->
        SectionResourceMigration.lock_section!(section.id)

        # Update the section project publication to the new publication
        update_section_project_publication(section, project_id, new_publication.id)

        project_publications = get_pinned_project_publications(section.id)
        rebuild_section_curriculum(section, current_hierarchy, project_publications)

        case PlatformExternalTools.initialize_section_deep_links(section.id, new_publication.id) do
          {:ok, _} -> {:ok}
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    Logger.info(
      "perform_update.MINOR: section[#{section.slug}] #{Oli.Timing.elapsed(mark) / 1000 / 1000}ms"
    )

    result
  end

  # Reconciles the major publication diff with the section's existing curriculum
  # using the AIRRO steps below. Missing tool configurations are initialized only
  # after the destination resources are finalized, within the same transaction.
  defp perform_update(:major, section, project_id, prev_publication, new_publication) do
    mark = Oli.Timing.mark()

    result =
      Repo.transaction(fn ->
        SectionResourceMigration.lock_section!(section.id)

        container = ResourceType.id_for_container()

        prev_published_resources_map =
          MinimalHierarchy.published_resources_map(prev_publication.id)

        new_published_resources_map = MinimalHierarchy.published_resources_map(new_publication.id)

        # Update the section project publication to the new publication
        update_section_project_publication(section, project_id, new_publication.id)

        # Bulk create new placeholder section resource records for new published resources.
        # The children of these records may need the id of other section resource records
        # created here, so children will be set to nil initially and set in the next step.
        #
        # This is more efficient than DFS traversing the hierarchy and creating these records
        # one at a time in order to ensure that child record ids are available for the parent
        # children.
        now = DateTime.utc_now() |> DateTime.truncate(:second)
        placeholders = %{timestamp: now}

        section_resource_rows =
          new_published_resources_map
          |> Enum.filter(fn {resource_id, _pr} ->
            !Map.has_key?(prev_published_resources_map, resource_id)
          end)
          |> Enum.map(fn {resource_id, pr} ->
            %{
              resource_id: resource_id,
              project_id: project_id,
              section_id: section.id,
              # we set children to nil here so that we know it needs to be set in the next step
              children: nil,
              scoring_strategy_id: pr.scoring_strategy_id,
              ai_enabled: pr.ai_enabled,
              slug: Oli.Utils.Slug.generate("section_resources", pr.title),
              inserted_at: {:placeholder, :timestamp},
              updated_at: {:placeholder, :timestamp}
            }
          end)

        Database.batch_insert_all(SectionResource, section_resource_rows,
          placeholders: placeholders,
          on_conflict:
            {:replace_all_except,
             [
               :inserted_at,
               :scoring_strategy_id,
               :scheduling_type,
               :manually_scheduled,
               :removed_from_schedule,
               :secure_delivery,
               :start_date,
               :end_date,
               :collab_space_config,
               :explanation_strategy,
               :max_attempts,
               :retake_mode,
               :assessment_mode,
               :password,
               :late_submit,
               :late_start,
               :time_limit,
               :grace_period,
               :review_submission,
               :feedback_mode,
               :feedback_scheduled_date
             ]},
          conflict_target: [:section_id, :resource_id]
        )

        # get all section resources including freshly minted ones
        section_resources = get_section_resources(section.id)

        # build mappings from section_resource_id to resource_id and the inverse
        {sr_id_to_resource_id, resource_id_to_sr_id} =
          section_resources
          |> Enum.reduce({%{}, %{}}, fn %SectionResource{id: id, resource_id: resource_id},
                                        {sr_id_to_resource_id, resource_id_to_sr_id} ->
            {Map.put(sr_id_to_resource_id, id, resource_id),
             Map.put(resource_id_to_sr_id, resource_id, id)}
          end)

        # For all container section resources in the course project whose children attribute differs
        # from the new publication’s container children, execute the three way merge algorithm
        merged_section_resources =
          section_resources
          |> Enum.map(fn section_resource ->
            %SectionResource{
              resource_id: resource_id,
              children: current_children
            } = section_resource

            prev_published_resource = prev_published_resources_map[resource_id]

            is_container? =
              case prev_published_resource do
                %{resource_type_id: ^container} ->
                  true

                _ ->
                  false
              end

            # Guard: skip resources not in this publication (e.g., remixed from another project)
            new_published_resource = new_published_resources_map[resource_id]

            if (is_container? or is_nil(current_children)) and not is_nil(new_published_resource) do
              new_children = new_published_resource.children

              updated_section_resource =
                case current_children do
                  nil ->
                    # this section resource was just created so it can assume the newly published value
                    %SectionResource{} = sr = section_resource

                    %SectionResource{
                      sr
                      | children: Enum.map(new_children, &resource_id_to_sr_id[&1])
                    }

                  current_children ->
                    # ensure we are comparing resource_ids to resource_ids (and not section_resource_ids)
                    # by translating the current section_resource children ids to resource_ids
                    current_children_resource_ids =
                      Enum.map(current_children, &sr_id_to_resource_id[&1])

                    # check if the children resource_ids have diverged from the new value
                    if current_children_resource_ids != new_children do
                      # There is a merge conflict between the current section resource and the new published resource.
                      # Use the AIRRO three way merge algorithm to resolve
                      base = prev_published_resource.children
                      source = new_published_resource.children
                      target = current_children_resource_ids

                      case Oli.Publishing.Updating.Merge.merge(base, source, target) do
                        {:ok, merged} ->
                          %SectionResource{} = sr = section_resource

                          %SectionResource{
                            sr
                            | children: Enum.map(merged, &resource_id_to_sr_id[&1])
                          }

                        {:no_change} ->
                          section_resource
                      end
                    else
                      section_resource
                    end
                end

              clean_children(
                updated_section_resource,
                sr_id_to_resource_id,
                new_published_resources_map
              )
            else
              section_resource
            end
          end)

        # Upsert all merged section resource records. Some of these records may have just been created
        # and some may not have been changed, but that's okay we will just update them again
        now = DateTime.utc_now() |> DateTime.truncate(:second)
        placeholders = %{timestamp: now}

        section_resource_rows =
          merged_section_resources
          |> Enum.map(fn section_resource ->
            %{
              SectionResource.to_map(section_resource)
              | updated_at: {:placeholder, :timestamp}
            }
          end)

        Database.batch_insert_all(SectionResource, section_resource_rows,
          placeholders: placeholders,
          on_conflict:
            {:replace_all_except,
             [
               :inserted_at,
               :scoring_strategy_id,
               :scheduling_type,
               :manually_scheduled,
               :removed_from_schedule,
               :secure_delivery,
               :start_date,
               :end_date,
               :collab_space_config,
               :explanation_strategy,
               :max_attempts,
               :retake_mode,
               :assessment_mode,
               :password,
               :late_submit,
               :late_start,
               :time_limit,
               :grace_period,
               :review_submission,
               :feedback_mode,
               :feedback_scheduled_date
             ]},
          conflict_target: [:section_id, :resource_id]
        )

        # Finally, we must fetch and renumber the final hierarchy in order to generate the proper numberings
        {new_hierarchy, _numberings} =
          MinimalHierarchy.full_hierarchy(section.slug)
          |> Numbering.renumber_hierarchy()

        # Rebuild the section curriculum using the new hierarchy, adding any new non-hierarchical
        # resources and cleaning up any deleted ones
        pinned_project_publications = get_pinned_project_publications(section.id)
        rebuild_section_curriculum(section, new_hierarchy, pinned_project_publications)

        PostProcessing.apply(section, :all)

        Oli.Delivery.maybe_update_section_contains_explorations(section)
        Oli.Delivery.maybe_update_section_contains_deliberate_practice(section)

        case PlatformExternalTools.initialize_section_deep_links(section.id, new_publication.id) do
          {:ok, _} -> {:ok}
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    Logger.info(
      "perform_update.MAJOR: section[#{section.slug}] #{Oli.Timing.elapsed(mark) / 1000 / 1000}ms"
    )

    result
  end

  # For a given section resource, clean the children attribute to ensure that:
  # 1. All non-nil sr id references map to a non-deleted revision in the new pub get removed
  def clean_children(section_resource, sr_id_to_resource_id, new_published_resources_map) do
    updated_children =
      section_resource.children
      |> Enum.filter(fn child_id -> !is_nil(child_id) end)
      |> Enum.filter(fn child_id ->
        case Map.get(new_published_resources_map, sr_id_to_resource_id[child_id]) do
          nil -> false
          %{deleted: true} -> false
          _ -> true
        end
      end)

    %{section_resource | children: updated_children}
  end

  @doc """
  Returns a map of resource_id to published resource
  """
  def published_resources_map(
        publication_ids,
        opts \\ [preload: [:resource, :revision, :publication]]
      )

  def published_resources_map(publication_ids, opts) when is_list(publication_ids) do
    Publishing.get_published_resources_by_publication(publication_ids, opts)
    |> Enum.reduce(%{}, fn r, m -> Map.put(m, r.resource_id, r) end)
  end

  def published_resources_map(publication_id, opts) do
    published_resources_map([publication_id], opts)
  end

  @doc """
  Returns the map of project_id to publication of all the section's pinned project publications
  """
  def get_pinned_project_publications(section_id) do
    from(spp in SectionsProjectsPublications,
      as: :spp,
      where: spp.section_id == ^section_id,
      join: publication in Publication,
      on: publication.id == spp.publication_id,
      preload: [publication: :project],
      select: spp
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn spp, acc ->
      Map.put(acc, spp.project_id, spp.publication)
    end)
  end

  @doc """
  Returns pinned project publications grouped by section id for the supplied sections.

  This is the set-based counterpart to `get_pinned_project_publications/1` for
  callers that need to resolve several product sources at once.
  """
  def get_pinned_project_publications_for_sections([]), do: %{}

  def get_pinned_project_publications_for_sections(section_ids) do
    from(spp in SectionsProjectsPublications,
      where: spp.section_id in ^section_ids,
      join: publication in Publication,
      on: publication.id == spp.publication_id,
      select: {spp.section_id, spp.project_id, publication}
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn {section_id, project_id, publication}, acc ->
      Map.update(acc, section_id, %{project_id => publication}, fn publications ->
        Map.put(publications, project_id, publication)
      end)
    end)
  end

  @doc """
  For a given section and resource, determine which project this
  resource originally belongs to.
  """
  def determine_which_project_id(section_id, resource_id) do
    Repo.one(
      from(
        sr in SectionResource,
        where: sr.section_id == ^section_id and sr.resource_id == ^resource_id,
        select: sr.project_id
      )
    )
  end

  # Takes a hierarchy node and a accumulator list of section resources and returns the
  # updated collapsed list of section resources
  defp collapse_section_hierarchy(
         %HierarchyNode{
           finalized: true,
           numbering: numbering,
           children: children,
           resource_id: resource_id,
           project_id: project_id,
           revision: revision,
           section_resource: section_resource
         },
         section_id,
         section_resources \\ []
       ) do
    {section_resources, children_sr_ids} =
      Enum.reduce(children, {section_resources, []}, fn child, {section_resources, sr_ids} ->
        {child_section_resources, child_section_resource} =
          collapse_section_hierarchy(child, section_id, section_resources)

        {child_section_resources, [child_section_resource.id | sr_ids]}
      end)

    section_resource =
      case section_resource do
        nil ->
          # section resource record doesnt exist, create one on the fly.
          # this is necessary because we need the record id for the parent's children
          SectionResource.changeset(%SectionResource{}, %{
            numbering_index: numbering.index,
            numbering_level: numbering.level,
            slug: Slug.generate(:section_resources, revision.title),
            resource_id: resource_id,
            project_id: project_id,
            section_id: section_id,
            children: Enum.reverse(children_sr_ids),
            collab_space_config: revision.collab_space_config,
            ai_enabled: revision.ai_enabled,
            max_attempts: revision.max_attempts || 0,
            scoring_strategy_id: revision.scoring_strategy_id,
            retake_mode: revision.retake_mode,
            assessment_mode: revision.assessment_mode
          })
          |> Oli.Repo.insert!(
            # if there is a conflict on the unique section_id resource_id constraint,
            # we assume it is because a resource has been moved or removed/readded in
            # a remix operation, so we simply replace the existing section_resource record
            on_conflict:
              {:replace_all_except,
               [
                 :inserted_at,
                 :scoring_strategy_id,
                 :scheduling_type,
                 :manually_scheduled,
                 :removed_from_schedule,
                 :secure_delivery,
                 :start_date,
                 :end_date,
                 :collab_space_config,
                 :explanation_strategy,
                 :max_attempts,
                 :retake_mode,
                 :assessment_mode,
                 :password,
                 :late_submit,
                 :late_start,
                 :time_limit,
                 :grace_period,
                 :review_submission,
                 :feedback_mode,
                 :feedback_scheduled_date
               ]},
            conflict_target: [:section_id, :resource_id]
          )

        %SectionResource{} = section_resource ->
          # section resource record already exists, so we reuse it and update the fields which may have changed
          %{
            section_resource
            | children: Enum.reverse(children_sr_ids),
              numbering_index: numbering.index,
              numbering_level: numbering.level
          }
      end

    {[section_resource | section_resources], section_resource}
  end

  # creates all non-structural section resources for the given publication ids skipping
  # any that belong to the resource ids in skip_resource_ids
  defp create_nonstructural_section_resources(section_id, publication_ids, opts) do
    skip_resource_ids = Keyword.get(opts, :skip_resource_ids, [])
    required_survey_resource_id = Keyword.get(opts, :required_survey_resource_id, nil)
    hierarchy_definition = Keyword.get(opts, :hierarchy_definition, nil)

    published_resources_by_resource_id =
      MinimalHierarchy.published_resources_map(publication_ids)

    now = DateTime.utc_now() |> DateTime.truncate(:second)

    # determine which pages are unreachable from the hierarchy, taking into account
    # the optional survey resource
    unreachable_page_resource_ids =
      case required_survey_resource_id do
        nil -> determine_unreachable_pages(publication_ids, skip_resource_ids)
        id -> determine_unreachable_pages(publication_ids, [id | skip_resource_ids])
      end

    skip_set = MapSet.new(skip_resource_ids ++ unreachable_page_resource_ids)

    section_resource_rows =
      published_resources_by_resource_id
      |> Enum.filter(fn {resource_id, %{resource_type_id: resource_type_id}} ->
        !MapSet.member?(skip_set, resource_id) &&
          !(resource_type_id == ResourceType.get_id_by_type("container"))
      end)
      |> generate_slugs_until_uniq()
      |> Enum.map(fn {slug, item} ->
        %{
          slug: slug,
          resource_id: item.resource_id,
          project_id: item.project_id,
          section_id: section_id,
          inserted_at: now,
          updated_at: now,
          collab_space_config: item.collab_space_config,
          ai_enabled: item.ai_enabled,
          max_attempts:
            if is_nil(item.max_attempts) do
              0
            else
              item.max_attempts
            end,
          scoring_strategy_id: item.scoring_strategy_id,
          retake_mode: item.retake_mode,
          assessment_mode: item.assessment_mode
        }
      end)

    Database.batch_insert_all(SectionResource, section_resource_rows)

    # Populate children field for objectives if hierarchy_definition is available
    if hierarchy_definition != nil do
      populate_children_for_objectives(
        section_id,
        published_resources_by_resource_id,
        hierarchy_definition,
        skip_set
      )
    end

    case ObjectiveChildrenProjection.persist(section_id) do
      {:ok, _count} -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  def is_structural?(%Revision{resource_type_id: resource_type_id}) do
    container = ResourceType.id_for_container()

    resource_type_id == container
  end

  # Populates the children field for objectives by looking up their hierarchical relationships
  defp populate_children_for_objectives(
         section_id,
         published_resources_by_resource_id,
         hierarchy_definition,
         skip_set
       ) do
    objective_type_id = ResourceType.id_for_objective()

    # Get all objectives that were created as section_resources
    objectives_with_children =
      published_resources_by_resource_id
      |> Enum.filter(fn {resource_id, %{resource_type_id: resource_type_id}} ->
        !MapSet.member?(skip_set, resource_id) &&
          resource_type_id == objective_type_id &&
          hierarchy_definition[resource_id] != nil &&
          length(hierarchy_definition[resource_id]) > 0
      end)
      |> Enum.map(fn {resource_id, _} -> resource_id end)

    if length(objectives_with_children) > 0 do
      # Get section_resource records for these objectives and their potential children
      all_relevant_resource_ids =
        objectives_with_children
        |> Enum.flat_map(fn resource_id ->
          [resource_id | hierarchy_definition[resource_id]]
        end)
        |> Enum.uniq()

      section_resources_by_resource_id =
        from(sr in SectionResource,
          where: sr.section_id == ^section_id and sr.resource_id in ^all_relevant_resource_ids,
          select: {sr.resource_id, sr.id}
        )
        |> Repo.all()
        |> Map.new()

      # Build updates for objectives that have children
      section_resources_to_update =
        objectives_with_children
        |> Enum.map(fn resource_id ->
          children = hierarchy_definition[resource_id]

          children_sr_ids =
            children
            |> Enum.map(fn child_resource_id ->
              section_resources_by_resource_id[child_resource_id]
            end)
            |> Enum.filter(&(&1 != nil))

          if length(children_sr_ids) > 0 do
            %{
              id: section_resources_by_resource_id[resource_id],
              children: children_sr_ids,
              updated_at: DateTime.utc_now() |> DateTime.truncate(:second)
            }
          else
            nil
          end
        end)
        |> Enum.filter(&(&1 != nil))

      # Update the children field for objectives that have children
      if length(section_resources_to_update) > 0 do
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        # Build VALUES clause for single query update
        values_clauses =
          section_resources_to_update
          |> Enum.map(fn update ->
            children_array =
              if length(update.children) > 0 do
                "ARRAY[#{Enum.join(update.children, ",")}]"
              else
                "ARRAY[]::integer[]"
              end

            "(#{update.id}, #{children_array})"
          end)
          |> Enum.join(", ")

        # Single query to update all objectives at once
        sql = """
        UPDATE section_resources
        SET
          children = updates.new_children,
          updated_at = $1
        FROM (VALUES #{values_clauses}) AS updates(sr_id, new_children)
        WHERE section_resources.id = updates.sr_id
        """

        Repo.query(sql, [now])
      end
    end
  end

  # Function that generates a set of unique slugs that don't collide with any of the existing ones from the
  # section_resources table. It aims to minimize the number of queries to the database for ensuring that the slugs
  # generated are unique.
  defp generate_slugs_until_uniq(published_resources) do
    # generate initial slugs for new section resources
    published_resources_by_slug =
      Enum.reduce(published_resources, %{}, fn {_, pr}, acc ->
        title = pr.title

        # if a previous published resource has the same revision then generate a new initial slug different from the default
        slug_attempt = if Map.has_key?(acc, Slug.slugify(title)), do: 1, else: 0
        initial_slug = Slug.generate_nth(title, slug_attempt)

        Map.put(acc, initial_slug, pr)
      end)

    # until all slugs are unique or up to 10 attempts
    {prs_by_non_uniq_slug, prs_by_uniq_slug} =
      Enum.reduce_while(1..10, {published_resources_by_slug, %{}}, fn attempt,
                                                                      {prs_by_non_uniq_slug,
                                                                       prs_by_uniq_slug} ->
        # get all slugs that already exist in the system and can't be used for new section resources
        existing_slugs =
          prs_by_non_uniq_slug
          |> Map.keys()
          |> get_existing_slugs()

        # if all slugs are unique then finish the loop, otherwise generate new slugs for the non unique ones
        if Enum.empty?(existing_slugs) do
          {:halt, {%{}, Map.merge(prs_by_non_uniq_slug, prs_by_uniq_slug)}}
        else
          # separate the slug candidates that succeeded and are unique from the ones that are not unique yet
          {new_prs_by_non_uniq_slug, new_uniq_to_merge} =
            Map.split(prs_by_non_uniq_slug, existing_slugs)

          new_prs_by_non_uniq_slug = regenerate_slugs(new_prs_by_non_uniq_slug, attempt)
          new_prs_by_uniq_slug = Map.merge(prs_by_uniq_slug, new_uniq_to_merge)

          {:cont, {new_prs_by_non_uniq_slug, new_prs_by_uniq_slug}}
        end
      end)

    unless Enum.empty?(prs_by_non_uniq_slug) do
      throw(
        "Cannot rebuild section curriculum. After several attempts it was not possible to generate unique slugs for new nonstructural section resources. See Oli.Delivery.Sections.create_nonstructural_section_resources/3 for details."
      )
    end

    prs_by_uniq_slug
  end

  @doc """
  Filters a given list of slugs, returning only the ones that already exist in the section_resources table.
  """
  def get_existing_slugs(slugs) do
    Repo.all(
      from(
        sr in SectionResource,
        where: sr.slug in ^slugs,
        select: sr.slug,
        distinct: true
      )
    )
  end

  # Generates a new set of slug candidates
  defp regenerate_slugs(prs_by_slug, attempt) do
    Enum.reduce(prs_by_slug, %{}, fn {_slug, %{title: title} = item}, acc ->
      new_slug = Slug.generate_nth(title, attempt)

      Map.put(acc, new_slug, item)
    end)
  end

  @doc """
  Returns the base_project attributes for the given section
  """
  def get_section_attributes(section) do
    project =
      Ecto.assoc(section, :base_project)
      |> Repo.one()

    case project do
      nil -> %ProjectAttributes{}
      %Project{:attributes => nil} -> %ProjectAttributes{}
      %Project{:attributes => attributes} -> attributes
    end
  end

  @doc """
  Converts a section's start_date and end_date to the given timezone's local datetimes
  """
  def localize_section_start_end_datetimes(
        %Section{start_date: start_date, end_date: end_date} = section,
        context
      ) do
    start_date = FormatDateTime.convert_datetime(start_date, context)
    end_date = FormatDateTime.convert_datetime(end_date, context)

    section
    |> Map.put(:start_date, start_date)
    |> Map.put(:end_date, end_date)
  end

  @doc """
  Returns {:available, section} if the section is available fo enrollment.

  Otherwise returns {:unavailable, reason} where reasons is one of:
  :registration_closed, :before_start_date, :after_end_date
  """
  def available?(section) do
    now = Timex.now()

    cond do
      section.registration_open != true ->
        {:unavailable, :registration_closed}

      not is_nil(section.start_date) and Timex.before?(now, section.start_date) ->
        {:unavailable, :before_start_date}

      not is_nil(section.end_date) and Timex.after?(now, section.end_date) ->
        {:unavailable, :after_end_date}

      true ->
        {:available, section}
    end
  end

  defp build_helper(id, previous_next_index) do
    node = Map.get(previous_next_index, id)

    Map.put(
      node,
      "children",
      Enum.map(node["children"], fn id ->
        build_helper(id, previous_next_index)
      end)
    )
  end

  def build_hierarchy_from_top_level(resource_ids, previous_next_index) do
    Enum.map(resource_ids, fn resource_id -> build_helper(resource_id, previous_next_index) end)
  end

  def build_hierarchy(section) do
    {:ok, _, previous_next_index} =
      PreviousNextIndex.retrieve(section, section.root_section_resource.resource_id)

    previous_next_index =
      previous_next_index
      |> Enum.map(fn {k, v} ->
        label =
          if Map.get(v, "type") === "container" do
            Numbering.container_type_label(%Numbering{
              level: Map.get(v, "level") |> String.to_integer(),
              labels: section.customizations
            })
          else
            ""
          end

        {k, Map.put(v, "label", label)}
      end)
      |> Map.new()

    # Retrieve the top level resource ids, and convert them to strings
    resource_ids =
      Oli.Delivery.Sections.map_section_resource_children_to_resource_ids(
        section.root_section_resource
      )
      |> Enum.map(fn integer_id -> Integer.to_string(integer_id) end)

    %{
      id: "hierarchy_built_with_previous_next_index",
      # Recursively build the map based hierarchy from the structure defined by previous_next_index
      children: build_hierarchy_from_top_level(resource_ids, previous_next_index)
    }
  end

  defp get_related_resources([], _, _), do: []

  defp get_related_resources(resource_ids, section_id, user_id) do
    SectionResource
    |> join(:inner, [sr], spp in SectionsProjectsPublications,
      on: spp.section_id == sr.section_id and spp.project_id == sr.project_id
    )
    |> join(:inner, [sr, spp], pr in PublishedResource,
      on: pr.publication_id == spp.publication_id and pr.resource_id == sr.resource_id
    )
    |> join(:inner, [sr, _, pr], rev in Revision, on: rev.id == pr.revision_id)
    |> join(:left, [sr, _, _, rev], ra in ResourceAccess,
      on:
        ra.section_id == ^section_id and ra.resource_id == sr.resource_id and
          ra.user_id == ^user_id
    )
    |> join(:left, [sr, _, _, rev, ra], ra2 in ResourceAccess,
      on:
        ra2.section_id == ra.section_id and ra2.resource_id == ra.resource_id and
          ra2.user_id == ra.user_id and ra2.id > ra.id
    )
    |> where(
      [sr, _, _, rev, _ra, ra2],
      sr.section_id == ^section_id and
        rev.resource_type_id == ^ResourceType.id_for_page() and
        sr.resource_id in ^resource_ids
    )
    |> select([sr, _, _, rev, ra], %{
      id: sr.resource_id,
      title: rev.title,
      progress: ra.progress,
      slug: rev.slug,
      graded: rev.graded,
      purpose: rev.purpose
    })
    |> Repo.all()
  end

  defp append_related_resources(graded_pages, user_id) do
    case graded_pages do
      [] ->
        []

      _ ->
        section_id = graded_pages |> List.first() |> Map.get(:section_id)

        related_resources =
          graded_pages
          |> Enum.reduce([], fn page, related_pages -> page.relates_to ++ related_pages end)
          |> get_related_resources(section_id, user_id)

        Enum.map(graded_pages, fn page ->
          Map.get_and_update(page, :relates_to, fn relates_to ->
            {relates_to,
             Enum.map(relates_to, fn resource_id ->
               Enum.find(related_resources, &(&1.id == resource_id))
             end)
             |> Enum.filter(&(&1 != nil))}
          end)
          |> elem(1)
          |> Map.delete(:children)
        end)
    end
  end

  @doc """
  Returns a tuple with the units and modules from a section.
  In case there are no units or modules, it returns a zero count and the pages
  of the curriculum.
  {container_count, containers} or {0, pages}

  Each container's `numbering_index` is suppression-aware (see `decorated_numbering_map/1`):
  a container that is itself an unnumbered top-level unit, or a descendant of one, has
  `numbering_index: nil` instead of its raw index. `numbering_level` is left as the raw
  structural depth (1 = unit, 2 = module) regardless of suppression, since it is used to
  distinguish units from modules, not to display a number.

  Each container also carries `document_index`, the raw (never-suppressed) canonical index,
  meant for ordering rather than display: a caller that needs to list containers in the
  order they actually appear in the course (e.g. a sortable table) should sort by
  `document_index`, not `numbering_index` -- otherwise a suppressed container's `nil` gets
  treated as a sort key, which pushes it to one end of the list instead of leaving it in its
  natural position.
  """
  def get_units_and_modules_containers(%Section{slug: section_slug} = section) do
    query =
      from([sr, s, _spp, _pr, rev] in DeliveryResolver.section_resource_revisions(section_slug),
        where:
          s.slug == ^section_slug and sr.numbering_level in [1, 2] and rev.resource_type_id == 2,
        select: %{
          id: rev.resource_id,
          title: rev.title,
          numbering_level: sr.numbering_level,
          numbering_index: sr.numbering_index,
          document_index: sr.numbering_index
        }
      )

    case Repo.all(query) do
      [] -> {0, get_pages(section_slug)}
      containers -> {length(containers), overlay_suppression_aware_index(containers, section)}
    end
  end

  defp overlay_suppression_aware_index(containers, section) do
    overlay_numbering_index(containers, section, & &1.id)
  end

  @scheduling_types Ecto.ParameterizedType.init(Ecto.Enum,
                      values: [:due_by, :read_by, :inclass_activity, :schedule]
                    )
  @doc """
  Returns the resources scheduled dates for a given student.
  A Student exception takes precedence over all other end dates.
  Hard sceduled dates for a specific student take precedence over "global" hard scheduled dates.
  Global hard scheduled dates take precedence over soft scheduled dates.
  Removed advisory dates are suppressed; assignment deadlines, student exceptions,
  and hard-schedule restrictions retain their existing precedence and remain visible.
  """
  @spec get_resources_scheduled_dates_for_student(String.t(), integer()) ::
          list(%{
            integer => %{
              end_date: DateTime.t() | nil,
              scheduled_type: :due_by | :read_by | :inclass_activity | :schedule
            }
          })
  def get_resources_scheduled_dates_for_student(section_slug, student_id) do
    from(sr in SectionResource,
      join: s in Section,
      on: sr.section_id == s.id and s.slug == ^section_slug,
      left_join: se in Oli.Delivery.Settings.StudentException,
      on:
        se.section_id == sr.section_id and se.resource_id == sr.resource_id and
          se.user_id == ^student_id,
      left_join: gc1 in Oli.Delivery.Gating.GatingCondition,
      on:
        gc1.section_id == sr.section_id and gc1.resource_id == sr.resource_id and
          gc1.type == :schedule and gc1.user_id == ^student_id,
      left_join: gc2 in Oli.Delivery.Gating.GatingCondition,
      on:
        gc2.section_id == sr.section_id and gc2.resource_id == sr.resource_id and
          gc2.type == :schedule and is_nil(gc2.user_id),
      select: %{
        resource_id:
          fragment(
            "coalesce(?, ?, ?, ?)",
            se.resource_id,
            gc1.resource_id,
            gc2.resource_id,
            sr.resource_id
          ),
        end_date:
          fragment(
            """
            COALESCE(
                ?,
                CASE WHEN ? = 'null' THEN NULL ELSE CAST(CAST(? AS text) AS timestamp) END,
                CASE WHEN ? = 'null' THEN NULL ELSE CAST(CAST(? AS text) AS timestamp) END,
                CASE WHEN ? AND (? = 'read_by' OR
                  (? = 'inclass_activity' AND COALESCE(?, ?) = 'allow'))
                  THEN NULL ELSE ? END
            )
            """,
            se.end_date,
            gc1.data["end_datetime"],
            gc1.data["end_datetime"],
            gc2.data["end_datetime"],
            gc2.data["end_datetime"],
            sr.removed_from_schedule,
            sr.scheduling_type,
            sr.scheduling_type,
            se.late_start,
            sr.late_start,
            sr.end_date
          )
          |> type(:utc_datetime),
        scheduled_type:
          fragment(
            """
            CASE WHEN ? IS NULL THEN
              CASE WHEN ? IS NULL THEN
                CASE WHEN ? IS NULL THEN ? ELSE ? END
              ELSE ? END
            ELSE ? END
            """,
            se.end_date,
            gc1.resource_id,
            gc2.resource_id,
            sr.scheduling_type,
            gc2.type,
            gc1.type,
            sr.scheduling_type
          )
          |> type(^@scheduling_types)
      }
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn %{
                             end_date: end_date,
                             resource_id: resource_id,
                             scheduled_type: scheduled_type
                           },
                           acc ->
      Map.put(acc, resource_id, %{end_date: end_date, scheduled_type: scheduled_type})
    end)
  end

  # Only reached when a section has no units/modules at all (see
  # `get_units_and_modules_containers/1`'s `{0, pages}` fallback), so these pages never go
  # through a suppression overlay and `numbering_index` is never nulled out here. Still
  # duplicated into `document_index` so every row `content.ex` sorts has that key -- its
  # `sort_by/3` sorts on `document_index` regardless of whether the rows came from here or
  # from an overlaid container list.
  defp get_pages(section_slug) do
    query =
      from([sr, s, _spp, _pr, rev] in DeliveryResolver.section_resource_revisions(section_slug),
        where: s.slug == ^section_slug and rev.resource_type_id == 1,
        select: %{
          id: rev.resource_id,
          title: rev.title,
          numbering_index: sr.numbering_index,
          document_index: sr.numbering_index
        }
      )

    Repo.all(query)
  end

  @doc """
  Builds the student page-list query, hiding removed advisory dates while preserving
  assignment deadlines and student exceptions.
  """
  def get_student_pages(section_slug, user_id) do
    page_type_id = ResourceType.id_for_page()

    SectionResource
    |> join(:inner, [sr], s in Section, on: sr.section_id == s.id)
    |> join(:inner, [sr, s], spp in SectionsProjectsPublications,
      on: spp.section_id == s.id and spp.project_id == sr.project_id
    )
    |> join(:inner, [sr, _, spp], pr in PublishedResource,
      on: pr.publication_id == spp.publication_id and pr.resource_id == sr.resource_id
    )
    |> join(:inner, [sr, _, _, pr], rev in Revision, on: rev.id == pr.revision_id)
    |> join(:left, [sr], ds in Oli.Delivery.Settings.StudentException,
      on:
        ds.section_id == sr.section_id and ds.resource_id == sr.resource_id and
          ds.user_id == ^user_id
    )
    |> where(
      [sr, s, _, _, rev, ds],
      s.slug == ^section_slug and rev.resource_type_id == ^page_type_id
    )
    |> select([sr, s, _, _, rev, ds], %{
      id: sr.id,
      title: rev.title,
      slug: rev.slug,
      end_date:
        fragment(
          """
          CASE WHEN ? AND (? = 'read_by' OR
            (? = 'inclass_activity' AND COALESCE(?, ?) = 'allow'))
            THEN ? ELSE coalesce(?, ?) END
          """,
          sr.removed_from_schedule,
          sr.scheduling_type,
          sr.scheduling_type,
          ds.late_start,
          sr.late_start,
          ds.end_date,
          ds.end_date,
          sr.end_date
        ),
      scheduled_type: sr.scheduling_type,
      graded: rev.graded,
      resource_type_id: rev.resource_type_id,
      resource_id: rev.resource_id,
      numbering_level: sr.numbering_level,
      numbering_index: sr.numbering_index,
      scheduling_type: sr.scheduling_type,
      children: sr.children,
      section_id: s.id,
      relates_to: rev.relates_to
    })
    |> order_by([
      {:asc_nulls_last, fragment("end_date")},
      {:asc_nulls_last, fragment("numbering_index")}
    ])
  end

  @doc """
    Returns the latest page revision visited by a user in a section.
  """
  def get_latest_visited_page(section_slug, user_id) do
    from([rev: rev, s: s] in DeliveryResolver.section_resource_revisions(section_slug),
      join: e in Enrollment,
      on: e.section_id == s.id and rev.resource_id == e.most_recently_visited_resource_id,
      where: e.user_id == ^user_id and s.slug == ^section_slug,
      select: rev
    )
    |> Repo.one()
  end

  @doc """
    Returns the revision_ids of the pages visited by a user in a section.
    Instead of returning a list of revision_ids, it returns a map of revision_id to true,
    to make it more efficient to check if a page was visited (O(1) instead of O(n)).

    %{
      7185 => true,
      7349 => true
    }
  """
  def get_visited_pages(section_id, user_id) do
    page_resource_type_id = Oli.Resources.ResourceType.get_id_by_type("page")

    from(ra in ResourceAccess,
      join: r_att in ResourceAttempt,
      on: r_att.resource_access_id == ra.id,
      join: rev in Revision,
      on: r_att.revision_id == rev.id,
      where:
        rev.resource_type_id == ^page_resource_type_id and ra.section_id == ^section_id and
          ra.user_id == ^user_id,
      select: {rev.id, true}
    )
    |> Repo.all()
    |> Enum.into(%{})
  end

  @doc """
  Retrieves the last accessed but unfinished page for a given user in a specific section.

  ## Parameters:
  - `section`: The section struct containing details about the course section.
  - `user_id`: The ID of the user.

  ## Returns:
  - Returns a map with details of the last unfinished page if found, otherwise `nil`.
  """
  @spec get_last_open_and_unfinished_page(Section.t(), integer()) ::
          map() | nil
  def get_last_open_and_unfinished_page(section, user_id) do
    page_resource_type_id = Oli.Resources.ResourceType.get_id_by_type("page")

    from(
      [rev: rev, sr: sr] in Oli.Publishing.DeliveryResolver.section_resource_revisions(
        section.slug
      ),
      join: r_att in ResourceAttempt,
      on: rev.id == r_att.revision_id,
      join: ra in assoc(r_att, :resource_access),
      where:
        ra.section_id == ^section.id and ra.user_id == ^user_id and
          rev.resource_type_id == ^page_resource_type_id and ra.progress != 1.0,
      order_by: [desc: ra.updated_at],
      limit: 1,
      select: map(rev, [:id, :title, :slug, :duration_minutes, :resource_id, :graded, :purpose]),
      select_merge: %{
        numbering_index: sr.numbering_index,
        end_date: sr.end_date
      }
    )
    |> Repo.one()
  end

  @doc """
  Fetches the most recently accessed graded pages (completed or started) up to a given count for a specific user and section.
  It returns a list of pages, each with details about the page and the last attempt on that page,
  including state, update times, and scoring information. The result is ordered by the latest
  update time of resource accesses.

  ## Parameters:
  - `section`: The section struct containing details about the current section.
  - `user_id`: The user ID for whom the data is fetched.
  - `pages_count`: The maximum number of page records to return.

  ## Returns:
  - A list of maps, each containing detailed information about a page, including metadata
    like title, slug, and associated attempt details such as score and progress.
  """
  @spec get_last_completed_or_started_assignments(Section.t(), integer(), integer()) :: [map()]
  def get_last_completed_or_started_assignments(section, user_id, pages_count) do
    page_resource_type_id = Oli.Resources.ResourceType.get_id_by_type("page")

    # Subquery to fetch the last attempt for each page
    last_attempt_query =
      from(
        r_att in ResourceAttempt,
        join: ra in assoc(r_att, :resource_access),
        where: ra.user_id == ^user_id,
        select: %{
          r_att
          | row_number:
              row_number()
              |> over(partition_by: r_att.revision_id, order_by: [desc: r_att.updated_at])
        }
      )

    base_query =
      from(
        [rev: rev, sr: sr] in Oli.Publishing.DeliveryResolver.section_resource_revisions(
          section.slug
        ),
        left_join: last_att in subquery(last_attempt_query),
        on: last_att.revision_id == rev.id,
        left_join: r_att in ResourceAttempt,
        on: r_att.revision_id == rev.id,
        left_join: ra in assoc(r_att, :resource_access),
        where:
          ra.section_id == ^section.id and ra.user_id == ^user_id and rev.graded and
            rev.resource_type_id == ^page_resource_type_id and last_att.row_number == 1 and
            not sr.hidden,
        group_by: [
          rev.id,
          sr.numbering_index,
          sr.end_date,
          sr.batch_scoring,
          last_att.lifecycle_state,
          last_att.inserted_at
        ],
        select:
          map(rev, [
            :id,
            :title,
            :slug,
            :duration_minutes,
            :resource_id,
            :graded,
            :purpose,
            :max_attempts
          ]),
        select_merge: %{
          numbering_index: sr.numbering_index,
          end_date: sr.end_date,
          latest_update: max(ra.updated_at),
          attempts_count: count(r_att.id),
          score: max(ra.score),
          out_of: max(ra.out_of),
          batch_scoring: sr.batch_scoring,
          progress: max(ra.progress),
          last_attempt_started_at: last_att.inserted_at,
          last_attempt_state: last_att.lifecycle_state
        }
      )

    Repo.all(
      from(
        result in subquery(base_query),
        order_by: [desc: result.latest_update],
        limit: ^pages_count
      )
    )
  end

  @doc """
  Finds the nearest upcoming lessons in a specific section based on the current date and the lessons count.

  Removed advisory end dates do not influence selection or ordering. Operative
  deadlines, availability dates, and student date exceptions remain eligible.

  ## Parameters:
  - `section`: The section struct containing details about the course section.
  - `user_id`: The ID of the user.
  - `lessons_count`: The number of upcoming lessons to retrieve.
  - `opts`: Additional options to filter the lessons. The `:only_graded` option filters the lessons
    to only include graded lessons. The `:ignore_schedule` option ignores the schedule and returns
    lessons in course order, regardless of dates or soft-schedule removal.

  ## Returns:
  - Returns a list of maps with details of the upcoming lessons.
  """
  def get_nearest_upcoming_lessons(section, user_id, lessons_count, opts \\ []) do
    page_resource_type_id = Oli.Resources.ResourceType.get_id_by_type("page")

    today =
      Oli.Date.utc_today()
      |> DateTime.new!(~T[00:00:00])

    graded_filter =
      if opts[:only_graded] do
        dynamic([_sr, _s, _spp, _pr, rev, _ra], rev.graded)
      else
        true
      end

    section_end_date =
      dynamic(
        [sr: sr, student_exception: se],
        fragment(
          """
          CASE WHEN ? AND (? = 'read_by' OR
            (? = 'inclass_activity' AND COALESCE(?, ?) = 'allow'))
            THEN NULL ELSE ? END
          """,
          sr.removed_from_schedule,
          sr.scheduling_type,
          sr.scheduling_type,
          se.late_start,
          sr.late_start,
          sr.end_date
        )
      )

    schedule_date =
      dynamic(
        [sr: sr, student_exception: se],
        coalesce(se.start_date, se.end_date)
        |> coalesce(sr.start_date)
        |> coalesce(^section_end_date)
      )

    display_end_date =
      dynamic(
        [student_exception: se],
        type(coalesce(se.end_date, ^section_end_date), :utc_datetime)
      )

    {schedule_filter, schedule_order} =
      case opts[:ignore_schedule] do
        true ->
          {true, [asc: dynamic([sr: sr], sr.numbering_index)]}

        _ ->
          {dynamic(^schedule_date >= ^today),
           [asc: schedule_date, asc: dynamic([sr: sr], sr.numbering_index)]}
      end

    from([rev: rev, sr: sr] in DeliveryResolver.section_resource_revisions(section.slug),
      left_join: ra in ResourceAccess,
      on:
        ra.resource_id == rev.resource_id and ra.user_id == ^user_id and
          ra.section_id == ^section.id,
      left_join: r_att in ResourceAttempt,
      on: r_att.resource_access_id == ra.id,
      left_join: se in Oli.Delivery.Settings.StudentException,
      as: :student_exception,
      on:
        se.resource_id == sr.resource_id and se.user_id == ^user_id and
          se.section_id == ^section.id,
      where:
        rev.resource_type_id == ^page_resource_type_id and
          is_nil(r_att.id) and not sr.hidden,
      where: ^schedule_filter,
      order_by: ^schedule_order,
      limit: ^lessons_count,
      select:
        map(rev, [
          :id,
          :title,
          :slug,
          :duration_minutes,
          :resource_id,
          :graded,
          :purpose,
          :max_attempts
        ]),
      select_merge: %{
        numbering_index: sr.numbering_index,
        start_date: coalesce(se.start_date, sr.start_date),
        scheduling_type: sr.scheduling_type,
        batch_scoring: sr.batch_scoring,
        score: ra.score,
        out_of: ra.out_of
      }
    )
    |> where(^graded_filter)
    |> select_merge(^%{end_date: display_end_date})
    |> Repo.all()
  end

  @doc """
  Returns all the resource_ids of a section grouped by resource type
  for pages and containers in the hierarchy.

  %{
    "container" => [7742, 7743, 7744, 7745],
    "page" => [7400, 7568, 7436, 7714, 7165, 7433, 7181, 7451, 7592, 7449, 7587]
  }
  """

  def get_resource_ids_group_by_resource_type(section) do
    result =
      PreviousNextIndex.get(section)
      |> Map.values()
      |> Enum.group_by(fn item -> item["type"] end, fn item ->
        item["id"] |> String.to_integer()
      end)

    # Ensure each key is present in the result
    Map.put(result, "container", result["container"] || [])
    |> Map.put("page", result["page"] || [])
  end

  @doc """
    Returns the activities that a student need to complete next.
  """
  def get_next_activities_for_student(section_slug, user_id, session_context) do
    student_pages_query = get_student_pages(section_slug, user_id)

    query =
      from(sp in subquery(student_pages_query),
        where:
          not is_nil(sp.end_date) and
            sp.end_date >= ^DateTime.utc_now() and
            sp.resource_type_id == ^ResourceType.id_for_page(),
        limit: 2
      )

    query
    |> Repo.all()
    |> Enum.map(
      &Map.merge(
        &1,
        %{
          end_date:
            if is_nil(&1.end_date) do
              nil
            else
              OliWeb.Common.FormatDateTime.date(&1.end_date, session_context)
            end,
          progress:
            Oli.Delivery.Metrics.progress_for_page(
              &1.section_id,
              user_id,
              &1.resource_id
            ) * 100,
          completion_percentage:
            Oli.Delivery.Metrics.completion_for(
              &1.section_id,
              &1.resource_id
            )
        }
      )
    )
  end

  defp to_datetime(nd) do
    DateTime.from_naive!(nd, "Etc/UTC")
  end

  @doc """
    Returns the graded pages and their due dates for a given student.
  """
  def get_graded_pages(section_slug, user_id) do
    student_pages_query = get_student_pages(section_slug, user_id)

    {graded_pages_with_date, other_resources} =
      Repo.all(from(sp in subquery(student_pages_query)))
      |> Enum.uniq_by(& &1.id)
      |> Enum.split_with(fn page ->
        page.end_date != nil and page.graded == true and
          page.resource_type_id == ResourceType.id_for_page()
      end)

    (graded_pages_with_date ++ get_graded_pages_without_date(other_resources))
    |> append_related_resources(user_id)
    |> Enum.map(fn sr ->
      Map.put(
        sr,
        :end_date,
        if(is_nil(sr.end_date), do: nil, else: to_datetime(sr.end_date))
      )
    end)
  end

  defp get_graded_pages_without_date([]), do: []

  defp get_graded_pages_without_date(resources) do
    {root_container, graded_pages} = get_root_container_and_graded_pages(resources)

    graded_page_map = Enum.reduce(graded_pages, %{}, fn p, m -> Map.put(m, p.id, p) end)

    {reachable_graded_pages, unreachable_graded_pages} =
      get_flatten_hierarchy(
        (root_container || %{})[:children],
        resources
      )
      |> Enum.reduce({[], graded_page_map}, fn id, {acc, remaining} ->
        case Map.get(remaining, id) do
          nil -> {acc, remaining}
          page -> {[page | acc], Map.delete(remaining, id)}
        end
      end)

    Enum.reverse(reachable_graded_pages) ++
      (Map.values(unreachable_graded_pages)
       |> Enum.sort_by(&{&1.numbering_index}))
  end

  defp get_root_container_and_graded_pages(resources) do
    Enum.reduce(resources, {nil, []}, fn resource, {root_container, graded_pages} = acc ->
      cond do
        resource.numbering_level == 0 ->
          {resource, graded_pages}

        resource.resource_type_id == ResourceType.id_for_page() and
            resource.graded == true ->
          {root_container, [resource | graded_pages]}

        true ->
          acc
      end
    end)
  end

  defp get_flatten_hierarchy(nil, _), do: []
  defp get_flatten_hierarchy([], _), do: []

  defp get_flatten_hierarchy([head_id | rest], resources) do
    [
      head_id
      | get_flatten_hierarchy(
          Enum.find(resources, %{}, &(&1.id == head_id))[:children],
          resources
        )
    ] ++
      get_flatten_hierarchy(rest, resources)
  end

  @doc """
  Returns all objectives and subobjectives for a given section, with associated proficiency
  results generally available in the form:
  %{
    objective: "Parent Objective Title"
    objective_resource_id: 231,
    student_proficiency_obj: "High",
    student_proficiency_obj_dist: %{"High" => 1, "Low" => 1},
    subobjective: "Subobjective Title",
    subobjective_resource_id: 388,
    student_proficiency_subobj: "Low",
    student_proficiency_subobj_dist: %{"High" => 1, "Low" => 2},
  }

  For objectives that are subobjectives, the objective is shown as the `subobjective` like the
  above example, with the aggregated proficiency for its parent shown. For objectives that are
  top level objectives in naive sections, their proficiency is the weighted average of their own directly-attached
  evidence (when present) combined with all their Sub-LOs' evidence (see
  `Metrics.evidence_resource_ids/2`) — a leaf objective with no Sub-LOs reduces to just its own
  directly-attached evidence. LKT-AOA sections use their model provider's parent estimates.

  Only objectives contained by the currently delivered course content are returned, so that the
  instructor dashboard, the student dashboard and the CSV export report on the same objective set.

  ## Options

  * `:student_id` - If provided, filters proficiency results for a specific student
  * `:exclude_sub_objectives` - If true, only returns top-level objectives (default: false)
  * `:include_related_activities_count` - If true, includes `related_activities_count` field for each objective. A related activity is any activity that has the objective attached to it in its objectives map (default: false)

  Container scopes union objectives statically attached to pages and embedded activities with
  objectives from answered activities recorded in per-student analytics summaries. The latter
  allows realized activity-bank selections to contribute their objectives after learners encounter
  them.
  """
  def get_objectives_and_subobjectives(%Section{slug: section_slug} = section, opts \\ []) do
    student_id = if opts[:student_id], do: opts[:student_id], else: nil

    exclude_sub_objectives = if opts[:exclude_sub_objectives], do: true, else: false
    include_related_activities_count = opts[:include_related_activities_count] || false

    # Get objectives from SectionResourceDepot with related_activities field
    objectives_section_resources =
      SectionResourceDepot.objectives(section.id)

    # Create a map of section_resource_id -> resource_id for converting children
    section_resource_id_to_resource_id =
      objectives_section_resources
      |> Enum.reduce(%{}, fn sr, acc ->
        Map.put(acc, sr.id, sr.resource_id)
      end)

    revision_children_by_id =
      objectives_section_resources
      |> Enum.filter(&(List.wrap(&1.children) == []))
      |> Enum.map(& &1.revision_id)
      |> case do
        [] ->
          %{}

        revision_ids ->
          from(r in Revision,
            where: r.id in ^revision_ids,
            select: {r.id, r.children}
          )
          |> Repo.all()
          |> Map.new()
      end

    section_objectives =
      objectives_section_resources
      |> Enum.map(fn sr ->
        children =
          case sr.children || [] do
            [] ->
              Map.get(revision_children_by_id, sr.revision_id, [])

            section_resource_children ->
              section_resource_children
              |> Enum.map(fn section_resource_id ->
                section_resource_id_to_resource_id[section_resource_id]
              end)
              |> Enum.filter(&(&1 != nil))
          end

        %{
          title: sr.title,
          resource_id: sr.resource_id,
          revision_id: sr.revision_id,
          children: children,
          related_activities: sr.related_activities || []
        }
      end)

    # Include both statically contained objectives and objectives realized by enrolled learners.
    # Building this before the proficiency queries keeps objectives outside delivered content out
    # of the more expensive metrics work.
    objective_to_container_ids_map =
      objective_to_container_ids_map(section.id)

    # Section resources outlive the content that referenced them, so containment - not the
    # `deleted` flag - decides whether an objective still belongs to the delivered course.
    root_contained? = fn resource_id ->
      nil in Map.get(objective_to_container_ids_map, resource_id, [])
    end

    # From `objectives`, so membership proves a section resource exists: `children` may come from
    # the revision fallback and name objectives absent here, breaking `lookup_map` below.
    root_contained_ids =
      section_objectives
      |> Enum.filter(&root_contained?.(&1.resource_id))
      |> MapSet.new(& &1.resource_id)

    # Applied before proficiency so discards never reach the metrics queries. The parent rule
    # reads `children`, not the expanded rows, so `exclude_sub_objectives` cannot change it.
    contained_ids =
      section_objectives
      |> Enum.filter(fn objective ->
        MapSet.member?(root_contained_ids, objective.resource_id) or
          Enum.any?(objective.children, &MapSet.member?(root_contained_ids, &1))
      end)
      |> MapSet.new(& &1.resource_id)

    objectives =
      section_objectives
      |> Enum.filter(&MapSet.member?(contained_ids, &1.resource_id))
      |> Enum.map(fn objective ->
        Map.merge(objective, %{
          container_ids: Map.get(objective_to_container_ids_map, objective.resource_id, [])
        })
      end)
      |> put_related_activities_count(
        objectives_section_resources,
        include_related_activities_count
      )

    proficiencies_for_objectives =
      Metrics.aggregated_proficiency_per_student_for_objectives(section, objectives,
        student_id: student_id
      )

    student_proficiency_for_objectives =
      if student_id do
        Enum.reduce(objectives, %{}, fn objective, acc ->
          Map.put(
            acc,
            objective.resource_id,
            get_in(proficiencies_for_objectives, [objective.resource_id, student_id]) ||
              "Not enough data"
          )
        end)
      else
        %{}
      end

    {student_ids, proficiency_dist_for_objectives} =
      if is_nil(student_id) do
        student_ids = Sections.enrolled_student_ids(section_slug)

        proficiency_dist_for_objectives =
          objectives
          |> Enum.reduce(%{}, fn objective, acc ->
            student_proficiency =
              Enum.into(student_ids, %{}, fn enrolled_student_id ->
                {enrolled_student_id,
                 get_in(proficiencies_for_objectives, [objective.resource_id, enrolled_student_id]) ||
                   "Not enough data"}
              end)

            proficiency_dist =
              Enum.frequencies_by(student_proficiency, fn {_student_id, proficiency} ->
                proficiency
              end)

            {proficiency_mode, proficiency_dist} =
              if map_size(proficiency_dist) == 0 do
                {"Not enough data", %{"Not enough data" => length(student_ids)}}
              else
                proficiency_mode =
                  proficiency_dist
                  |> Enum.map(fn {key, value} ->
                    ordinal =
                      case String.downcase(key) do
                        "low" -> 0
                        "medium" -> 1
                        "high" -> 2
                        _ -> 3
                      end

                    {key, value, ordinal}
                  end)
                  |> Enum.sort_by(fn {_key, _value, ordinal} -> ordinal end)
                  |> Enum.max_by(fn {_key, value, _ordinal} -> value end)
                  |> elem(0)

                {proficiency_mode, proficiency_dist}
              end

            Map.put(acc, objective.resource_id,
              proficiency_dist: proficiency_dist,
              proficiency_mode: proficiency_mode
            )
          end)

        {student_ids, proficiency_dist_for_objectives}
      else
        {[], %{}}
      end

    # Confidence is only meaningful for models that compute it, and only for the
    # class-wide view (a single student's own confidence isn't rolled up here).
    confidence_for_objectives =
      if is_nil(student_id) and Proficiency.confidence_supported?(section) do
        confidence_per_student =
          Metrics.confidence_per_student_for_objective(
            section,
            Enum.map(objectives, & &1.resource_id)
          )

        Map.new(objectives, fn objective ->
          confidences =
            confidence_per_student
            |> Map.get(objective.resource_id, %{})
            |> Map.values()

          label =
            case confidences do
              [] -> nil
              values -> Metrics.confidence_label(Enum.sum(values) / length(values))
            end

          {objective.resource_id, label}
        end)
      else
        %{}
      end

    lookup_map =
      Enum.reduce(objectives, %{}, fn obj, acc ->
        Map.put(acc, obj.resource_id, obj)
      end)

    # identify top level objectives (those that don't have a parent)
    parent_map =
      Enum.reduce(objectives, %{}, fn obj, acc ->
        Enum.reduce(obj.children, acc, fn child, acc ->
          Map.put(acc, child, obj.resource_id)
        end)
      end)

    # Now make a pass over top level objectives, and for each one, pull in its subobjectives.
    # We have to take this approach to account for the fact that a sub objective can have
    # multiple parents.
    Enum.reduce(objectives, [], fn objective, all ->
      case Map.has_key?(parent_map, objective.resource_id) do
        # this is a top-level objective
        false ->
          {student_proficiency_obj, student_proficiency_obj_dist} =
            if student_id do
              {Map.get(
                 student_proficiency_for_objectives,
                 objective.resource_id,
                 "Not enough data"
               ), nil}
            else
              case Map.get(proficiency_dist_for_objectives, objective.resource_id) do
                nil ->
                  # When there's no proficiency data, create distribution with all students as "Not enough data"
                  not_enough_data_dist = %{"Not enough data" => length(student_ids)}
                  {"Not enough data", not_enough_data_dist}

                prof ->
                  {prof[:proficiency_mode], prof[:proficiency_dist]}
              end
            end

          objective =
            Map.merge(objective, %{
              section_id: section.id,
              objective: objective.title,
              objective_resource_id: objective.resource_id,
              student_proficiency_obj: student_proficiency_obj,
              student_proficiency_obj_dist: student_proficiency_obj_dist,
              confidence_obj: Map.get(confidence_for_objectives, objective.resource_id),
              subobjective: nil,
              subobjective_resource_id: nil,
              student_proficiency_subobj: nil,
              confidence_subobj: nil
            })

          case exclude_sub_objectives do
            false ->
              # this is a top-level objective, so we need to include its subobjectives
              # in the result set as well
              # `children` keeps every authored subobjective so callers can still resolve them
              # by id; only contained ones become rows here, and membership in
              # `root_contained_ids` guarantees `lookup_map` resolves them.
              sub_objectives =
                objective.children
                |> Enum.filter(&MapSet.member?(root_contained_ids, &1))
                |> Enum.map(fn child ->
                  sub_objective = Map.get(lookup_map, child)

                  {student_proficiency_subobj, student_proficiency_subobj_dist} =
                    if student_id do
                      {Map.get(
                         student_proficiency_for_objectives,
                         sub_objective.resource_id,
                         "Not enough data"
                       ), nil}
                    else
                      case Map.get(proficiency_dist_for_objectives, sub_objective.resource_id) do
                        nil ->
                          # When there's no proficiency data, create distribution with all students as "Not enough data"
                          not_enough_data_dist = %{"Not enough data" => length(student_ids)}
                          {"Not enough data", not_enough_data_dist}

                        prof ->
                          {prof[:proficiency_mode], prof[:proficiency_dist]}
                      end
                    end

                  Map.merge(sub_objective, %{
                    section_id: section.id,
                    objective: objective.title,
                    objective_resource_id: objective.resource_id,
                    student_proficiency_obj: student_proficiency_obj,
                    student_proficiency_obj_dist: student_proficiency_obj_dist,
                    confidence_obj: Map.get(confidence_for_objectives, objective.resource_id),
                    subobjective: sub_objective.title,
                    subobjective_resource_id: sub_objective.resource_id,
                    student_proficiency_subobj: student_proficiency_subobj,
                    student_proficiency_subobj_dist: student_proficiency_subobj_dist,
                    confidence_subobj:
                      Map.get(confidence_for_objectives, sub_objective.resource_id)
                  })
                end)

              [objective | sub_objectives] ++ all

            true ->
              # this is a top-level objective, so we just return it
              [objective] ++ all
          end

        # this is a subobjective, we do nothing as it will be handled in the context of its parent(s)
        _true ->
          all
      end
    end)
  end

  defp put_related_activities_count(objectives, _objectives_section_resources, false),
    do: objectives

  defp put_related_activities_count(objectives, objectives_section_resources, true) do
    counts =
      objectives_section_resources
      |> SectionResourceDepot.hydrate_objective_children()
      |> LinkedActivities.activity_counts_by_family()

    Enum.map(objectives, fn objective ->
      Map.put(objective, :related_activities_count, Map.fetch!(counts, objective.resource_id))
    end)
  end

  defp objective_to_container_ids_map(section_id) do
    from(co in ContainedObjective,
      where: co.section_id == ^section_id,
      select: {co.objective_id, co.container_id}
    )
    |> Repo.all()
    |> Enum.concat(realized_objective_container_pairs(section_id))
    |> Enum.reduce(%{}, fn {objective_id, container_id}, acc ->
      Map.update(acc, objective_id, MapSet.new([container_id]), &MapSet.put(&1, container_id))
    end)
    |> Map.new(fn {objective_id, container_ids} ->
      {objective_id, container_ids |> MapSet.to_list() |> Enum.sort()}
    end)
  end

  # Student response summaries retain the page on which an activity was answered. Pair them with
  # per-student resource summaries to scope realized bank objectives without scanning attempts.
  defp realized_objective_container_pairs(section_id) do
    activity_type_id = ResourceType.id_for_activity()

    # Match each recorded response to its own learner's evidence. Joining summaries
    # to all response variants for an activity/part first creates a learner-by-response
    # cross product. Deduplicate page/part membership before expanding containers or
    # loading revision JSON, whose work should not grow with enrollment.
    attempted_part =
      from(summary in ResourceSummary,
        where:
          summary.project_id == -1 and summary.section_id == ^section_id and
            summary.resource_type_id == ^activity_type_id and summary.num_attempts > 0 and
            summary.user_id == parent_as(:response).user_id and
            summary.resource_id == parent_as(:response).resource_id and
            summary.part_id == parent_as(:response).part_id,
        select: 1
      )

    recorded_parts =
      from(student_response in StudentResponse,
        join: resource_part_response in ResourcePartResponse,
        on: resource_part_response.id == student_response.resource_part_response_id,
        join: enrollment in Enrollment,
        on:
          enrollment.section_id == student_response.section_id and
            enrollment.user_id == student_response.user_id,
        join: enrollment_context_role in EnrollmentContextRole,
        on: enrollment_context_role.enrollment_id == enrollment.id,
        where:
          student_response.section_id == ^section_id and
            enrollment.status == :enrolled and
            enrollment_context_role.context_role_id == ^@student_role_id,
        distinct: true,
        select: %{
          user_id: student_response.user_id,
          page_id: student_response.page_id,
          resource_id: resource_part_response.resource_id,
          part_id: resource_part_response.part_id
        }
      )

    realized_parts =
      from(response in subquery(recorded_parts),
        as: :response,
        where: exists(subquery(attempted_part)),
        distinct: true,
        select: %{
          page_id: response.page_id,
          resource_id: response.resource_id,
          part_id: response.part_id
        }
      )

    from(part in subquery(realized_parts),
      join: contained_page in ContainedPage,
      on:
        contained_page.section_id == ^section_id and
          contained_page.page_id == part.page_id,
      join: spp in SectionsProjectsPublications,
      on: spp.section_id == ^section_id,
      join: published_resource in PublishedResource,
      on:
        published_resource.publication_id == spp.publication_id and
          published_resource.resource_id == part.resource_id,
      join: activity_revision in Revision,
      on: activity_revision.id == published_resource.revision_id,
      where: activity_revision.deleted == false,
      distinct: [contained_page.container_id, activity_revision.id, part.part_id],
      select: %{
        container_id: contained_page.container_id,
        objectives: activity_revision.objectives,
        part_id: part.part_id
      }
    )
    |> Repo.all()
    |> Enum.flat_map(fn result ->
      objective_ids_for_part(result.objectives, result.part_id)
      |> Enum.map(&{&1, result.container_id})
    end)
  end

  defp objective_ids_for_part(objectives, part_id) when is_map(objectives) do
    objectives
    |> Map.get(part_id, [])
    |> List.wrap()
    |> Enum.filter(&is_integer/1)
  end

  defp objective_ids_for_part(objectives, _part_id) when is_list(objectives) do
    Enum.filter(objectives, &is_integer/1)
  end

  defp objective_ids_for_part(_objectives, _part_id), do: []

  @doc """
  Returns the container label and numbering for a given container.
  If the container has any customizations, they are considered in the label.

  Examples:

  customizations = %{
    unit: "Unidad",
    module: "Módulo",
    section: "Sección"
  }

  iex> get_container_label_and_numbering(0, 1, customizations)
  "Curriculum 1"
  iex> get_container_label_and_numbering(1, 10, customizations)
  "Unidad 10"
  iex> get_container_label_and_numbering(0, 1, nil)
  "Curriculum 1"
  iex> get_container_label_and_numbering(1, 10, nil)
  "Unit 10"
  """
  @spec get_container_label_and_numbering(integer(), integer(), map()) :: String.t()
  def get_container_label_and_numbering(numbering_level, numbering, customizations) do
    ~s{#{get_container_label(numbering_level, customizations || Map.from_struct(CustomLabels.default()))} #{numbering}}
  end

  defp get_container_label(
         numbering_level,
         customizations
       ) do
    case numbering_level do
      0 -> "Curriculum"
      1 -> Map.get(customizations, :unit)
      2 -> Map.get(customizations, :module)
      _ -> Map.get(customizations, :section)
    end
  end

  @doc """
  Gets a map of page_id => parent container info (numbering_level, numbering_index, container_id)
  for the given page IDs in a section.

  Only includes non-root containers (numbering_level > 0). If a page has multiple parent containers,
  returns the one with the highest numbering_level (most specific parent).

  `numbering_level`/`numbering_index` reflect suppression-aware display numbering (see
  `decorated_numbering_map/1`), not raw canonical numbering. A page whose parent container is
  itself suppressed (or a descendant of a suppressed top-level unit) is treated the same as a
  page with no parent container at all -- absent from the returned map.

  ## Parameters
    - `section_id` - The ID of the section
    - `page_ids` - A list of page resource IDs to look up

  ## Returns
    A map where keys are page resource IDs and values are maps containing:
    - `container_id` - The resource ID of the parent container
    - `numbering_level` - The numbering level of the container (1 = Unit, 2 = Module, etc.)
    - `numbering_index` - The numbering index of the container

  Accepts either a section id or an already-loaded `%Section{}` -- pass the struct when the
  caller already has it in scope to avoid an extra lookup.

  ## Examples
      iex> get_parent_containers_map(section.id, [123, 456])
      %{
        123 => %{container_id: 10, numbering_level: 1, numbering_index: 2},
        456 => %{container_id: 11, numbering_level: 2, numbering_index: 1}
      }
  """
  @spec get_parent_containers_map(integer() | Section.t() | nil, [integer()]) :: %{
          integer() => %{
            container_id: integer(),
            numbering_level: integer(),
            numbering_index: integer()
          }
        }
  def get_parent_containers_map(_section_id_or_section, page_ids) when page_ids == [], do: %{}
  def get_parent_containers_map(nil, _page_ids), do: %{}

  def get_parent_containers_map(%Section{} = section, page_ids) do
    fetch_parent_containers_map(section, page_ids)
  end

  def get_parent_containers_map(section_id, page_ids) do
    case Repo.get(Section, section_id) do
      nil -> %{}
      section -> fetch_parent_containers_map(section, page_ids)
    end
  end

  defp fetch_parent_containers_map(%Section{id: section_id} = section, page_ids) do
    numbering_map = decorated_numbering_map(section)

    from(cp in ContainedPage,
      join: sr in SectionResource,
      on: sr.section_id == ^section_id and sr.resource_id == cp.container_id,
      where:
        cp.section_id == ^section_id and cp.page_id in ^page_ids and
          not is_nil(cp.container_id),
      select: %{
        page_id: cp.page_id,
        container_id: cp.container_id,
        numbering_level: sr.numbering_level,
        numbering_index: sr.numbering_index
      }
    )
    |> Repo.all()
    |> Enum.group_by(& &1.page_id)
    |> Enum.map(fn {page_id, containers} ->
      # Get the container with the highest numbering_level (most specific parent)
      parent_container =
        containers
        |> Enum.filter(fn c -> c.numbering_level > 0 end)
        |> Enum.max_by(& &1.numbering_level, fn -> nil end)

      {page_id, decorate_parent_container(parent_container, numbering_map)}
    end)
    |> Enum.filter(fn {_page_id, container} -> container != nil end)
    |> Map.new()
  end

  # Overlays suppression-aware numbering onto a raw parent-container lookup result. A
  # container absent from `numbering_map` is suppressed, which is treated the same as
  # having no parent container at all (nil), matching `name_with_container_label/3`'s
  # existing "no parent -> title only" behavior.
  defp decorate_parent_container(nil, _numbering_map), do: nil

  defp decorate_parent_container(%{container_id: container_id} = container, numbering_map) do
    case Map.get(numbering_map, container_id) do
      nil ->
        nil

      %Numbering{level: level, index: index} ->
        %{container | numbering_level: level, numbering_index: index}
    end
  end

  @doc """
  Formats a page title with its parent container label and numbering.

  If the page has no parent container (or parent is root), returns just the page title.
  Otherwise, formats as: "<container_label> <numbering_index>: <page title>"

  Container labels respect customizations from the section (e.g., "Unidad", "Módulo", "Sección")
  and fall back to defaults ("Unit", "Module", "Section") if not customized.

  ## Parameters
    - `page_title` - The title of the page
    - `parent_container_info` - A map with `numbering_level` and `numbering_index`, or `nil` if no parent
    - `customizations` - A map of container label customizations (e.g., `%{unit: "Unidad", module: "Módulo"}`)

  ## Returns
    A formatted string with the container label and page title, or just the page title if no parent.

  ## Examples
      iex> name_with_container_label("Introduction Quiz", nil, %{})
      "Introduction Quiz"

      iex> parent_info = %{numbering_level: 1, numbering_index: 2}
      iex> name_with_container_label("Introduction Quiz", parent_info, %{unit: "Unidad"})
      "Unidad 2: Introduction Quiz"
  """
  @spec name_with_container_label(String.t(), map() | nil, map() | nil) :: String.t()
  def name_with_container_label(page_title, nil, _customizations) do
    # No parent container (or parent is root), just show page title
    page_title
  end

  def name_with_container_label(page_title, parent_container_info, customizations) do
    # Parent container exists and is not root, format as: <container_label> <numbering_index>: <page title>
    container_label_with_numbering =
      get_container_label_and_numbering(
        parent_container_info.numbering_level,
        parent_container_info.numbering_index,
        customizations
      )

    "#{container_label_with_numbering}: #{page_title}"
  end

  def get_units_and_modules_from_a_section(section_slug) do
    all =
      Repo.all(
        from(
          [sr: sr, rev: rev, s: s] in DeliveryResolver.section_resource_revisions(section_slug),
          join: cp in ContainedPage,
          on: cp.container_id == rev.resource_id,
          where: rev.deleted == false and s.slug == ^section_slug and rev.resource_type_id == 2,
          group_by: [cp.container_id, rev.title, sr.numbering_level, rev.children],
          order_by: [asc: rev.title],
          select: %{
            container_id: cp.container_id,
            title: rev.title,
            level: sr.numbering_level,
            children: rev.children
          }
        )
      )

    # This is map used to get the name of a module's parent unit title
    # so that we can display a module as "Unit Title / Module Title"
    # instead of just "Module Title"

    parent_title_map =
      Enum.reduce(all, %{}, fn %{children: children} = elem, map ->
        Enum.reduce(children, map, fn child, map -> Map.put(map, child, elem.title) end)
      end)

    Enum.map(all, fn %{children: children} = elem ->
      children_from_children =
        all
        |> Enum.filter(fn %{container_id: container_id} -> container_id in children end)
        |> Enum.flat_map(fn child_map ->
          child_map[:children]
        end)

      elem = %{elem | children: children ++ children_from_children}

      if elem.level == 2 do
        # Determine the parent unit title, in a robust way that works even if the
        # somehow the module is not contained in a unit
        parent_title = Map.get(parent_title_map, elem.container_id, "Unknown")

        Map.put(
          elem,
          :title,
          "#{parent_title} / #{elem.title}"
        )
      else
        elem
      end
    end)
    |> Enum.sort_by(& &1.title)
  end

  defp do_get_survey(section_slug) do
    Section
    |> join(:inner, [s], spp in SectionsProjectsPublications, on: spp.section_id == s.id)
    |> join(:inner, [_, spp], pr in PublishedResource,
      on: pr.publication_id == spp.publication_id
    )
    |> join(:inner, [_, _, pr], rev in Revision, on: pr.revision_id == rev.id)
    |> join(:inner, [s], proj in Project, on: proj.id == s.base_project_id)
    |> where(
      [s, spp, _, pr, proj],
      s.slug == ^section_slug and
        spp.project_id == s.base_project_id and
        spp.section_id == s.id and
        (pr.resource_id == s.required_survey_resource_id or
           pr.resource_id == proj.required_survey_resource_id)
    )
    |> select([_, _, _, rev], rev)
  end

  def get_base_project_survey(section_slug) do
    do_get_survey(section_slug)
    |> where([s, spp, _, pr, proj], pr.resource_id == proj.required_survey_resource_id)
    |> limit(1)
    |> Repo.one()
  end

  def get_survey(section_slug) do
    do_get_survey(section_slug)
    |> where([s, spp, _, pr, proj], pr.resource_id == s.required_survey_resource_id)
    |> limit(1)
    |> Repo.one()
  end

  defp update_project_required_survey_resource_id(section_id, resource_id) do
    Section
    |> where([s], s.id == ^section_id)
    |> Repo.one()
    |> Section.changeset(%{required_survey_resource_id: resource_id})
    |> Repo.update()
  end

  def create_required_survey(section) do
    case section.required_survey_resource_id do
      nil -> do_create_required_survey(section)
      _ -> {:error, "The section already has a survey"}
    end
  end

  defp do_create_required_survey(section) do
    case get_base_project_survey(section.slug) do
      nil ->
        {:error, "The parent project doesn't have a survey"}

      survey ->
        update_project_required_survey_resource_id(section.id, survey.resource_id)
    end
  end

  def delete_required_survey(section) do
    case section.required_survey_resource_id do
      nil ->
        {:error, "The section doesn't have a survey"}

      _ ->
        update_project_required_survey_resource_id(section.id, nil)
    end
  end

  @type opts :: {:enrollment_state, Boolean.t()}
  @spec has_visited_section(map, map) :: boolean
  @spec has_visited_section(map, map, [opts]) :: boolean
  def has_visited_section(section, user, opts \\ [enrollment_state: true])

  def has_visited_section(section, user, opts) do
    required_survey_filter =
      if section.required_survey_resource_id,
        do: dynamic([ra], ra.resource_id != ^section.required_survey_resource_id),
        else: true

    has_resource_accesses =
      ResourceAccess
      |> where(
        [ra],
        ra.user_id == ^user.id and ra.section_id == ^section.id
      )
      |> where(^required_survey_filter)
      |> select([ra], ra.id)
      |> Repo.all()
      |> length()
      |> Kernel.>(0)

    if has_resource_accesses do
      # If the user already has a resource access, they have already visited the section
      true

      # If the user doesn't, check if the visited flag in the enrollment state is true
    else
      visited_section_key = Oli.Delivery.ExtrinsicState.Key.has_visited_once()

      state =
        case Oli.Delivery.ExtrinsicState.read_section(user.id, section.slug) do
          {:ok, state} -> state
          _ -> %{}
        end

      opts[:enrollment_state] and !is_nil(state[visited_section_key])
    end
  end

  @spec mark_section_visited_for_student(map, map) :: {:ok, map}
  def mark_section_visited_for_student(section, user) do
    visited_section_key = Oli.Delivery.ExtrinsicState.Key.has_visited_once()

    Oli.Delivery.ExtrinsicState.upsert_section(
      user.id,
      section.slug,
      Map.put(%{}, visited_section_key, true)
    )
  end

  @doc """
  Get all the revisions that have numbering_index for a given section.
  ## Examples
      iex> get_revision_indexes("test_section")
      [%{numbering_index: 1, slug: "revision_x"}, %{numbering_index: 2, slug: "revision_y"}]
  """
  def get_revision_indexes(section_slug) do
    from([sr, s, _spp, _pr, rev] in DeliveryResolver.section_resource_revisions(section_slug),
      where:
        s.slug == ^section_slug and rev.resource_type_id == 1 and not is_nil(sr.numbering_index),
      select: %{
        slug: rev.slug,
        numbering_index: sr.numbering_index
      },
      order_by: [asc: sr.numbering_index]
    )
    |> Repo.all()
  end

  @doc """
  Get the revision for a section given the revision numbering_index
  ## Examples
      iex> get_revision_by_index(3)
      %{slug: "revision_x", numbering_index: 3}
      iex> get_revision_by_index(12)
      nil
  """
  def get_revision_by_index(section_slug, numbering_index) when is_number(numbering_index) do
    from([sr, s, _spp, _pr, rev] in DeliveryResolver.section_resource_revisions(section_slug),
      where:
        s.slug == ^section_slug and rev.resource_type_id == 1 and
          sr.numbering_index == ^numbering_index,
      select: %{
        slug: rev.slug,
        numbering_index: sr.numbering_index,
        resource_type_id: rev.resource_type_id
      },
      limit: 1
    )
    |> Repo.one()
  end

  def get_revision_by_index(_, _), do: nil

  @doc """
  Get all students for a given section with their enrollment date.
  """

  def get_students_for_section_with_enrollment_date(section_id) do
    student_context_role_id = ContextRoles.get_role(:context_learner).id

    Repo.all(
      from(enrollment in Enrollment,
        join: enrollment_context_role in EnrollmentContextRole,
        on: enrollment_context_role.enrollment_id == enrollment.id,
        join: user in User,
        on: enrollment.user_id == user.id,
        where:
          enrollment.section_id == ^section_id and enrollment.status == :enrolled and
            enrollment_context_role.context_role_id == ^student_context_role_id,
        select: {user, enrollment}
      )
    )
    |> Enum.map(fn {user, enrollment} ->
      Map.put(user, :enrollment_date, enrollment.inserted_at)
    end)
    |> Enum.sort_by(fn user -> user.name end)
  end

  @doc """
  Get all instructors for a given section.

  ## Options
    * `:ids_only` - when true, returns only user IDs instead of full user structs (default: false)
  """
  def get_instructors_for_section(section_id, opts \\ []) do
    ids_only = Keyword.get(opts, :ids_only, false)

    query =
      from(enrollment in Enrollment,
        join: enrollment_context_role in EnrollmentContextRole,
        on: enrollment_context_role.enrollment_id == enrollment.id,
        where:
          enrollment.section_id == ^section_id and
            enrollment_context_role.context_role_id in ^@instructor_role_ids
      )

    query =
      if ids_only do
        from([e, _] in query, select: e.user_id)
      else
        from([e, _] in query, join: user in User, on: e.user_id == user.id, select: user)
      end

    Repo.all(query)
  end

  @doc """
    Get all sections filtered by the clauses passed as the first argument.
    The second argument is a list of fields to be selected from the Section table.
    If the second argument is not passed, all fields will be selected.
  """
  def get_sections_by(clauses, select_fields \\ nil)

  def get_sections_by(clauses, select_fields) when is_list(clauses) do
    Section
    |> apply_section_clauses(clauses)
    |> maybe_select_section_fields(select_fields)
    |> Repo.all()
  end

  def get_sections_by(clauses, select_fields) do
    Section
    |> from(where: ^clauses)
    |> maybe_select_section_fields(select_fields)
    |> Repo.all()
  end

  defp maybe_select_section_fields(query, nil), do: query

  defp maybe_select_section_fields(query, select_fields),
    do: select(query, [s], struct(s, ^select_fields))

  defp apply_section_clauses(query, []), do: query

  defp apply_section_clauses(query, clauses) do
    Enum.reduce(clauses, query, fn
      {field, value}, query when is_list(value) ->
        where(query, [s], field(s, ^field) in ^value)

      {field, value}, query ->
        where(query, [s], field(s, ^field) == ^value)
    end)
  end

  @doc """
  Returns true if the section has the ai assistant feature enabled.
  """
  def assistant_enabled?(%Section{} = section) do
    section.assistant_enabled
  end

  @doc """
  Returns true if the section has the ai assistant enabled and the page allows it.
  """
  def assistant_enabled_for_page?(%Section{} = section, page) do
    assistant_enabled?(section) and page_ai_enabled?(page)
  end

  def assistant_enabled_for_page?(_, _), do: false

  @doc """
  Returns the section-level instructor recommendation settings needed by dashboard flows.
  """
  def get_instructor_recommendation_settings(section_id) when is_integer(section_id) do
    from(s in Section,
      where: s.id == ^section_id,
      select: %{
        instructor_recommendations_enabled: s.instructor_recommendations_enabled,
        instructor_recommendation_prompt_template: s.instructor_recommendation_prompt_template
      }
    )
    |> Repo.one()
  end

  def get_instructor_recommendation_settings(_), do: nil

  @doc """
  Returns whether instructor AI recommendations are enabled for a section.
  """
  def instructor_recommendations_enabled?(%Section{} = section) do
    section.instructor_recommendations_enabled
  end

  def instructor_recommendations_enabled?(section_id) when is_integer(section_id) do
    case get_instructor_recommendation_settings(section_id) do
      %{instructor_recommendations_enabled: enabled} -> enabled
      _ -> false
    end
  end

  def instructor_recommendations_enabled?(_), do: false

  @doc """
  Returns true if ai assistant is enabled for a page.
  Falls back to the historic behavior when `ai_enabled` is nil:
  practice pages enabled, scored pages disabled.
  """
  def page_ai_enabled?(page) when is_map(page) do
    ai_enabled = Map.get(page, :ai_enabled, Map.get(page, "ai_enabled"))
    graded = Map.get(page, :graded, Map.get(page, "graded", false))

    case ai_enabled do
      nil -> !graded
      true -> true
      false -> false
      "true" -> true
      "false" -> false
      1 -> true
      0 -> false
      _ -> !graded
    end
  end

  def page_ai_enabled?(_), do: false

  @doc """
  Returns a map from resource_id to the current revision title for all resources
  """
  def section_resource_titles(section_slug) do
    from([s: s, sr: sr, rev: rev] in DeliveryResolver.section_resource_revisions(section_slug),
      select: {rev.resource_id, rev.title}
    )
    |> Repo.all()
    |> Enum.into(%{})
  end

  @doc """
  Returns a map from resource_id to the current revision title for all container resources.
  """
  def container_titles(section) do
    PreviousNextIndex.get(section)
    |> Map.values()
    |> Enum.filter(fn item -> item["type"] == "container" end)
    |> Enum.map(fn item -> {item["id"] |> String.to_integer(), item["title"]} end)
    |> Enum.into(%{})
  end

  @doc """
  Fetches the latest attempt for each resource within a specified section for a given user.

  This function retrieves the last recorded attempt (i.e., the most recent one where no newer attempts exist) for each resource accessed by the user in the specified section. It ensures that only the latest attempt is considered by checking that there is no subsequent attempt (`ra2`).

  ## Parameters
  - `section_slug`: The slug of the section.
  - `user_id`: The ID of the user.

  ## Returns
  A list of tuples, each containing the resource ID and a map with the state, submission date and date of insertion of the last attempt.

  ## Examples
      iex> get_last_attempt_per_page_id("intro-to-chemistry", 42)
      [{123, %{state: "completed", date_submitted: ~U[2024-06-21 14:11:00Z], inserted_at: ~U[2024-06-21 13:21:59Z]}}]
  """

  @spec get_last_attempt_per_page_id(String.t(), integer()) ::
          list(
            {integer(),
             %{
               state: String.t(),
               date_submitted: DateTime.t(),
               inserted_at: DateTime.t()
             }}
          )
  def get_last_attempt_per_page_id(section_slug, user_id) do
    Repo.all(
      ResourceAttempt
      |> join(:left, [ra1], a in ResourceAccess, on: a.id == ra1.resource_access_id)
      |> join(:left, [_, a], s in Section, on: a.section_id == s.id)
      |> join(:left, [ra1, a, _], ra2 in ResourceAttempt,
        on:
          a.id == ra2.resource_access_id and ra1.id < ra2.id and
            ra1.resource_access_id == ra2.resource_access_id
      )
      |> join(:left, [ra1, _, _, _], r in Revision, on: ra1.revision_id == r.id)
      |> where(
        [ra1, a, s, ra2],
        a.user_id == ^user_id and s.slug == ^section_slug and is_nil(ra2)
      )
      |> select(
        [ra1, a, _, _],
        {a.resource_id,
         %{
           state: ra1.lifecycle_state,
           date_submitted: ra1.date_submitted,
           inserted_at: ra1.inserted_at
         }}
      )
    )
  end

  @doc """
  Returns all active open and free sections that a given user is enrolled with the given context roles
  """
  def get_open_and_free_active_sections_by_roles(user_id, context_roles) do
    context_role_ids = Enum.map(context_roles, & &1.id)

    from(s in Section,
      join: e in assoc(s, :enrollments),
      join: ecr in EnrollmentContextRole,
      on: e.id == ecr.enrollment_id,
      where: e.user_id == ^user_id,
      where: e.status == :enrolled,
      where: s.open_and_free == true,
      where: s.status == :active,
      where: ecr.context_role_id in ^context_role_ids
    )
    |> Repo.all()
  end

  @doc """
  Returns true if the user is enrolled in any sections that do not require email confirmation
  """
  def user_enrolled_in_section_that_skips_email_confirmation?(user) do
    from(e in Enrollment,
      join: s in assoc(e, :section),
      where: e.user_id == ^user.id,
      where: e.status == :enrolled and s.skip_email_verification == true
    )
    |> Repo.exists?()
  end

  @doc """
  Given a section, return a map where the keys are LTI activity registration IDs and the values are lists of section resources that reference those activities.
  """
  def get_section_resources_with_lti_activities(%Section{} = section) do
    # Step 1: Find all LTI activity registration ids
    lti_activity_registration_ids =
      from(ar in Oli.Activities.ActivityRegistration,
        join: d in assoc(ar, :lti_external_tool_activity_deployment),
        select: ar.id
      )
      |> Repo.all()

    # Step 2: Get a map of LTI activity resource_id => activity_registration_id for this section
    lti_activity_resource_ids_to_registration_ids =
      from(sr in SectionResource,
        join: r in Revision,
        on: sr.revision_id == r.id,
        where:
          sr.section_id == ^section.id and r.activity_type_id in ^lti_activity_registration_ids,
        select: {r.resource_id, r.activity_type_id}
      )
      |> Repo.all()
      |> Enum.into(%{})

    activity_resource_ids =
      Map.keys(lti_activity_resource_ids_to_registration_ids)

    # Step 3: Find all page section resources that reference these LTI activities
    page_type_id = ResourceType.id_for_page()

    page_section_resources_with_lti =
      from(sr in SectionResource,
        join: r in Revision,
        on: sr.revision_id == r.id,
        where:
          sr.section_id == ^section.id and r.resource_type_id == ^page_type_id and
            fragment("? && ?", r.activity_refs, ^activity_resource_ids),
        select: {sr, r}
      )
      |> Repo.all()

    # Step 4: Group the results by LTI activity registration ID
    page_section_resources_with_lti
    |> Enum.reduce(%{}, fn {section_resource, revision}, acc ->
      # Find which LTI activities this page references
      referenced_lti_activities =
        Enum.filter(revision.activity_refs, fn ref_id ->
          ref_id in activity_resource_ids
        end)

      # For each referenced LTI activity, get its registration id and group by that
      Enum.reduce(referenced_lti_activities, acc, fn lti_resource_id, inner_acc ->
        registration_id = Map.get(lti_activity_resource_ids_to_registration_ids, lti_resource_id)

        existing = Map.get(inner_acc, registration_id, [])

        if registration_id && section_resource not in existing do
          Map.put(inner_acc, registration_id, [section_resource | existing])
        else
          inner_acc
        end
      end)
    end)
  end

  @doc """
  Returns the list of instructor roles
  """
  @spec get_instructor_roles() :: list(%Lti_1p3.DataProviders.EctoProvider.ContextRole{})
  def get_instructor_roles(), do: @instructor_roles

  @doc """
  Returns the list of instructor role ids
  """
  @spec get_instructor_role_ids() :: list(integer())
  def get_instructor_role_ids(), do: @instructor_role_ids

  @doc """
  Returns true if the list of roles contains any instructor role
  """
  @spec contains_instructor_role?(list(%Lti_1p3.DataProviders.EctoProvider.ContextRole{})) ::
          boolean()
  def contains_instructor_role?(roles) do
    Enum.any?(@instructor_roles, fn r ->
      ContextRoles.contains_role?(roles, r)
    end)
  end
end
