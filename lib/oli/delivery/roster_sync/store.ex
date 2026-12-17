defmodule Oli.Delivery.RosterSync.Store do
  @moduledoc false
  import Ecto.Query
  alias Oli.Accounts.User
  alias Oli.Delivery.Sections.{Enrollment, EnrollmentContextRole}
  alias Oli.Delivery.RosterSync.Reconciler
  alias Oli.Lti.LmsIdentity
  alias Oli.Repo

  @doc "Stores one normalized page. Identical repeated subjects count only once."
  def stage(run_id, rows) do
    unique = Enum.uniq(rows)
    subjects = Enum.map(unique, & &1.subject)

    if length(subjects) != length(Enum.uniq(subjects)) do
      {:error, :conflicting_member}
    else
      previous =
        Repo.all(
          from(m in "roster_sync_members",
            where: m.run_id == ^run_id and m.subject in ^subjects,
            select: %{subject: m.subject, status: m.status, roles: m.roles, name: m.name}
          ),
          log: false
        )

      stored = Map.new(previous, &{&1.subject, &1})

      if Enum.all?(unique, fn row -> Map.get(stored, row.subject, row) == row end) do
        new =
          for row <- unique,
              not Map.has_key?(stored, row.subject),
              do: Map.put(row, :run_id, run_id)

        Repo.insert_all("roster_sync_members", new, log: false)
        {:ok, length(new)}
      else
        {:error, :conflicting_member}
      end
    end
  end

  @doc "Builds a bounded deterministic preview, including enrollments absent from staging."
  def plan(section, run) do
    members =
      Repo.all(
        from m in "roster_sync_members",
          where: m.run_id == ^run.id,
          order_by: m.subject,
          select: %{subject: m.subject, status: m.status, roles: m.roles, name: m.name}
      )

    rows =
      Repo.all(
        from e in Enrollment,
          where: e.section_id == ^section.id,
          order_by: e.id,
          limit: 10_001,
          select:
            struct(e, [
              :id,
              :user_id,
              :role_overridden,
              :status,
              :managed_by,
              :lms_membership_status
            ]),
          preload: [
            :context_roles,
            user:
              ^from(u in User,
                select: struct(u, [:id, :sub, :name, :hidden, :is_preview, :author_id])
              )
          ]
      )

    with true <- length(rows) <= 10_000,
         {:ok, ids} <-
           LmsIdentity.resolve(
             section.lti_1p3_deployment.registration,
             section.institution_id,
             Enum.map(members, & &1.subject)
           ) do
      by_user = Map.new(rows, &{&1.user_id, &1})
      matched = MapSet.new(Map.values(ids))

      present =
        Enum.map(members, fn member ->
          entry(by_user[ids[member.subject]], member, ids[member.subject])
        end)

      absent =
        for row <- rows,
            not MapSet.member?(matched, row.user_id),
            do: entry(row, nil, row.user_id)

      # A roster subject must never be interpreted both as a new user and as a
      # missing LMS-owned enrollment because of an ambiguous legacy identity.
      subjects = MapSet.new(members, & &1.subject)

      cond do
        length(rows) + Enum.count(present, &(is_nil(&1.before) and &1.member.status == "active")) >
            10_000 ->
          {:error, :roster_too_large}

        Enum.any?(
          absent,
          &(&1.before["owner"] == "lms" and MapSet.member?(subjects, &1.subject))
        ) ->
          {:error, :ambiguous_identity}

        true ->
          {:ok,
           Reconciler.plan(
             present ++ absent,
             section,
             Map.merge(run.requester, Oli.Delivery.Enrollments.principal(run.requester))
           )
           |> Map.put(:snapshot_hash, Oli.Delivery.RosterSync.digest(members))}
      end
    else
      false -> {:error, :roster_too_large}
      error -> error
    end
  end

  defp entry(nil, member, user_id),
    do: %{
      subject: member.subject,
      member: member,
      before: nil,
      enrollment_id: nil,
      user_id: user_id,
      name: member.name
    }

  defp entry(e, member, user_id),
    do: %{
      subject: if(member, do: member.subject, else: e.user.sub),
      author_id: e.user.author_id,
      synthetic_user?: e.user.hidden or e.user.is_preview,
      member: member,
      before: Oli.Delivery.Enrollments.facts(e),
      enrollment_id: e.id,
      user_id: user_id,
      name: e.user.name
    }

  @doc "Materializes the approved shape of a preview for indexed paging until the run closes."
  def stage_preview(run, ref, changes) do
    rows =
      Enum.with_index(changes, 1)
      |> Enum.map(fn {row, i} ->
        row
        |> Map.take([
          :subject,
          :user_id,
          :enrollment_id,
          :name,
          :outcome,
          :reason,
          :before,
          :after
        ])
        |> Map.merge(%{run_id: run.id, preview_ref: ref, id: i, unmapped: row.unmapped?})
      end)

    insert_rows("roster_sync_preview_rows", rows, [])
  end

  @doc "Checks for new cross-section identities that do not advance the section version."
  def preview_current?(section, run) do
    rows =
      from p in "roster_sync_preview_rows",
        where: p.run_id == ^run.id and p.preview_ref == ^run.preview_ref

    registration_id = section.lti_1p3_deployment.registration.id

    Repo.exists?(rows) and
      not Repo.exists?(
        from p in rows,
          join: i in LmsIdentity,
          on: i.registration_id == ^registration_id and i.subject == p.subject,
          where: is_nil(p.user_id) or p.user_id != i.user_id
      )
  end

  @doc "Applies a verified diff inside the caller's section-locked transaction."
  def apply!(section, run, changes) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    {fresh, existing} = Enum.split_with(changes, &is_nil(&1.enrollment_id))
    expected = Map.new(existing, &{&1.enrollment_id, &1.before["override"]})
    ids = Map.keys(expected)

    locked =
      Repo.all(
        from e in Enrollment,
          where: e.section_id == ^section.id and e.id in ^ids,
          order_by: e.id,
          lock: "FOR UPDATE",
          select: {e.id, e.role_overridden}
      )

    if Map.new(locked) != expected, do: Repo.rollback(:stale_preview)

    # Legacy identities were resolved using registration evidence before approval.
    legacy_ids = for row <- fresh, row.user_id, do: row.user_id

    Repo.update_all(from(u in User, where: u.id in ^legacy_ids and is_nil(u.lti_institution_id)),
      set: [lti_institution_id: section.institution_id]
    )

    users =
      for row <- fresh,
          is_nil(row.user_id),
          do: %{
            sub: row.subject,
            name: row.name,
            independent_learner: false,
            lti_institution_id: section.institution_id,
            inserted_at: now,
            updated_at: now
          }

    # A concurrent first launch in another section may win the identity. Force
    # a fresh preview rather than silently approving a different account link.
    inserted = insert_rows(User, users, returning: [:id, :sub], on_conflict: :nothing)
    if length(inserted) != length(users), do: Repo.rollback(:stale_preview)
    ids = Map.new(inserted, &{&1.sub, &1.id})

    fresh =
      Enum.map(fresh, fn row -> %{row | user_id: row.user_id || Map.fetch!(ids, row.subject)} end)

    insert_rows(
      LmsIdentity,
      Enum.map(
        fresh,
        &%{
          registration_id: section.lti_1p3_deployment.registration_id,
          subject: &1.subject,
          user_id: &1.user_id
        }
      ),
      on_conflict: :nothing
    )

    subjects = Enum.map(fresh, & &1.subject)
    expected_links = Map.new(fresh, &{&1.subject, &1.user_id})

    case LmsIdentity.resolve(
           section.lti_1p3_deployment.registration,
           section.institution_id,
           subjects
         ) do
      {:ok, ^expected_links} -> :ok
      _ -> Repo.rollback(:ambiguous_identity)
    end

    inserted_enrollments =
      insert_rows(
        Enrollment,
        Enum.map(
          fresh,
          &%{
            user_id: &1.user_id,
            section_id: section.id,
            managed_by: :lms,
            lms_membership_status: :active,
            status: :enrolled,
            inserted_at: now,
            updated_at: now
          }
        ),
        returning: [:id, :user_id]
      )

    enrollments = Map.new(inserted_enrollments, &{&1.user_id, &1.id})

    existing
    |> Enum.group_by(&{&1.after["status"], &1.after["observation"]}, & &1.enrollment_id)
    |> Enum.each(fn {{status, observation}, ids} ->
      Repo.update_all(from(e in Enrollment, where: e.section_id == ^section.id and e.id in ^ids),
        set: [
          status: String.to_existing_atom(status),
          lms_membership_status: String.to_existing_atom(observation),
          updated_at: now
        ]
      )
    end)

    changes =
      existing ++
        Enum.map(fresh, fn row -> %{row | enrollment_id: Map.fetch!(enrollments, row.user_id)} end)

    role_changes =
      Enum.filter(
        changes,
        &(!&1.after["override"] and (&1.before["roles"] || []) != &1.after["roles"])
      )

    role_ids = Enum.map(role_changes, & &1.enrollment_id)
    Repo.delete_all(from r in EnrollmentContextRole, where: r.enrollment_id in ^role_ids)

    role_rows =
      for row <- role_changes,
          role <- row.after["roles"],
          do: %{enrollment_id: row.enrollment_id, context_role_id: role}

    insert_rows(EnrollmentContextRole, role_rows, [])

    insert_rows(
      "enrollment_transitions",
      Enum.map(
        changes,
        &%{
          run_id: run.id,
          enrollment_id: &1.enrollment_id,
          mechanism: "nrps",
          actor: run.approver,
          outcome: &1.outcome,
          reason: &1.reason,
          before: &1.before,
          after: &1.after,
          inserted_at: DateTime.utc_now()
        }
      ),
      []
    )

    :ok
  end

  defp insert_rows(schema, rows, opts) do
    rows
    |> Enum.chunk_every(500)
    |> Enum.flat_map(fn batch ->
      {_count, result} = Repo.insert_all(schema, batch, Keyword.put(opts, :log, false))
      result || []
    end)
  end
end
