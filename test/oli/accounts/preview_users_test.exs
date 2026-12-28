defmodule Oli.Accounts.PreviewUsersTest do
  use Oli.DataCase

  import Ecto.Query, warn: false
  import ExUnit.CaptureLog
  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts
  alias Oli.Accounts.{PreviewUsers, SystemRole, User, UserToken}
  alias Oli.Auditing.{Context, Error}
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{Enrollment, EnrollmentContextRole, Section}
  alias Oli.Repo

  describe "resolve_preview_user/1" do
    test "creates a preview user owned by the author on first use" do
      author = insert(:author)

      assert {:ok, %User{} = user} = PreviewUsers.resolve_preview_user(author)

      assert user.is_preview
      assert user.preview_owner_author_id == author.id
      assert is_nil(user.preview_superseded_at)
      assert is_nil(user.author_id)
      assert is_nil(user.email)
      refute user.hidden
      assert user.research_opt_out
      assert user.name == "Preview User"
    end

    test "reuses the current preview user on later uses" do
      author = insert(:author)

      {:ok, first} = PreviewUsers.resolve_preview_user(author)
      {:ok, second} = PreviewUsers.resolve_preview_user(author)

      assert first.id == second.id
      assert preview_user_count(author) == 1
    end

    test "gives distinct authors distinct preview users" do
      author = insert(:author)
      other_author = insert(:author)

      {:ok, user} = PreviewUsers.resolve_preview_user(author)
      {:ok, other_user} = PreviewUsers.resolve_preview_user(other_author)

      refute user.id == other_user.id
      assert other_user.preview_owner_author_id == other_author.id
    end

    test "does not use or modify the author's linked learner account" do
      author = insert(:author)
      linked_user = insert(:user, author: author)

      {:ok, preview_user} = PreviewUsers.resolve_preview_user(author)

      refute preview_user.id == linked_user.id
      reloaded = Repo.reload!(linked_user)
      assert reloaded.author_id == author.id
      assert reloaded.updated_at == linked_user.updated_at
      refute reloaded.is_preview
      assert is_nil(reloaded.preview_owner_author_id)
    end

    test "does not create a session token for the preview user" do
      author = insert(:author)

      {:ok, user} = PreviewUsers.resolve_preview_user(author)

      refute Repo.exists?(from t in UserToken, where: t.user_id == ^user.id)
    end

    test "returns an error without falling back when the author does not exist" do
      author = insert(:author)
      Repo.delete!(author)

      assert {:error, :author_not_found} = PreviewUsers.resolve_preview_user(author)
      refute Repo.exists?(from u in User, where: u.is_preview)
    end
  end

  describe "Accounts.Audited.reset_preview_user/2" do
    test "records preview_user_reset with the previous and the new preview user" do
      author = insert(:author)
      {:ok, old_user} = PreviewUsers.resolve_preview_user(author)

      {:ok, new_user} = Accounts.Audited.reset_preview_user(ui(author), author)

      author_id = to_string(author.id)

      expected_details = %{
        "previous_preview_user_id" => old_user.id,
        "preview_user_id" => new_user.id
      }

      assert %{entity_type: :author, entity_id: ^author_id, details: ^expected_details} =
               assert_audited(:preview_user_reset,
                 actor: author,
                 affected_author_id: author.id,
                 source: :ui
               )
    end

    test "records only the new preview user when the author had none" do
      author = insert(:author)

      {:ok, user} = Accounts.Audited.reset_preview_user(ui(author), author)

      author_id = to_string(author.id)
      expected_details = %{"preview_user_id" => user.id}

      assert %{entity_type: :author, entity_id: ^author_id, details: ^expected_details} =
               assert_audited(:preview_user_reset,
                 actor: author,
                 affected_author_id: author.id,
                 source: :ui
               )
    end

    test "keeps the previous preview user current when the audit insert fails" do
      author = insert(:author)
      {:ok, old_user} = PreviewUsers.resolve_preview_user(author)
      reject_audit_inserts()

      capture_log(fn ->
        assert {:error, %Error{code: :insert_failed, event_type: :preview_user_reset}} =
                 Accounts.Audited.reset_preview_user(ui(author), author)
      end)

      assert is_nil(Repo.reload!(old_user).preview_superseded_at)
      assert preview_user_count(author) == 1
      assert {:ok, ^old_user} = PreviewUsers.resolve_preview_user(author)
    end

    test "rejects a context that is not the author's own and writes nothing" do
      author = insert(:author)
      other_author = insert(:author)
      {:ok, old_user} = PreviewUsers.resolve_preview_user(author)

      for context <- [
            ui(other_author),
            Context.for_actor(insert(:user), source: :ui),
            Context.for_system(:provider_provisioning)
          ] do
        assert {:error, :invalid_request} = Accounts.Audited.reset_preview_user(context, author)
      end

      assert is_nil(Repo.reload!(old_user).preview_superseded_at)
      assert preview_user_count(author) == 1
      assert audit_events(:preview_user_reset, affected_author_id: author.id) == []
    end

    test "replaces the current preview user with a new one" do
      author = insert(:author)
      {:ok, old_user} = PreviewUsers.resolve_preview_user(author)

      assert {:ok, new_user} = Accounts.Audited.reset_preview_user(ui(author), author)

      refute new_user.id == old_user.id
      assert new_user.is_preview
      assert new_user.preview_owner_author_id == author.id
      assert is_nil(new_user.preview_superseded_at)
      assert {:ok, ^new_user} = PreviewUsers.resolve_preview_user(author)

      old_user = Repo.reload!(old_user)
      assert old_user.is_preview
      assert old_user.preview_owner_author_id == author.id
      refute is_nil(old_user.preview_superseded_at)
    end

    test "creates a preview user when the author has none" do
      author = insert(:author)

      assert {:ok, user} = Accounts.Audited.reset_preview_user(ui(author), author)
      assert {:ok, ^user} = PreviewUsers.resolve_preview_user(author)
    end

    test "keeps the superseded user's enrollments and progress" do
      author = insert(:author)
      section = insert(:section)
      {:ok, old_user} = PreviewUsers.resolve_preview_user(author)

      {:ok, enrollment} =
        Sections.enroll(old_user.id, section.id, [ContextRoles.get_role(:context_learner)])

      resource_access = insert(:resource_access, user: old_user, section: section)

      {:ok, _new_user} = Accounts.Audited.reset_preview_user(ui(author), author)

      assert Repo.reload(enrollment)
      assert Repo.reload!(resource_access).access_count == resource_access.access_count
      assert Sections.is_enrolled?(old_user.id, section.slug)
    end

    test "does not affect other authors' preview users" do
      author = insert(:author)
      other_author = insert(:author)
      {:ok, _user} = PreviewUsers.resolve_preview_user(author)
      {:ok, other_user} = PreviewUsers.resolve_preview_user(other_author)

      {:ok, _new_user} = Accounts.Audited.reset_preview_user(ui(author), author)

      assert {:ok, ^other_user} = PreviewUsers.resolve_preview_user(other_author)
      assert is_nil(Repo.reload!(other_user).preview_superseded_at)
    end

    test "keeps the previous preview user current when creating the new one fails" do
      author = insert(:author)
      {:ok, old_user} = PreviewUsers.resolve_preview_user(author)

      # Makes any newly inserted user row fail, while still allowing the existing row update.
      Repo.query!(
        "ALTER TABLE users ADD CONSTRAINT test_block_new_users CHECK (id <= #{old_user.id}) NOT VALID"
      )

      assert_raise Ecto.ConstraintError, ~r/test_block_new_users/, fn ->
        Accounts.Audited.reset_preview_user(ui(author), author)
      end

      assert is_nil(Repo.reload!(old_user).preview_superseded_at)
      assert {:ok, ^old_user} = PreviewUsers.resolve_preview_user(author)
    end

    test "returns an error when the author does not exist" do
      author = insert(:author)
      Repo.delete!(author)

      assert {:error, :author_not_found} = Accounts.Audited.reset_preview_user(ui(author), author)
    end

    test "leaves every preview user classifiable after repeated resets" do
      author = insert(:author)
      real_user = insert(:user, author: author)
      {:ok, _user} = PreviewUsers.resolve_preview_user(author)

      for _ <- 1..3, do: {:ok, _} = Accounts.Audited.reset_preview_user(ui(author), author)

      owned = from(u in User, where: u.is_preview and u.preview_owner_author_id == ^author.id)

      assert Repo.aggregate(where(owned, [u], is_nil(u.preview_superseded_at)), :count) == 1
      assert Repo.aggregate(where(owned, [u], not is_nil(u.preview_superseded_at)), :count) == 3

      real_user_ids =
        Repo.all(
          from u in User,
            where: u.author_id == ^author.id and not u.is_preview and not u.hidden,
            select: u.id
        )

      assert real_user_ids == [real_user.id]
    end
  end

  describe "preview_enrollment_role/1" do
    test "is learner for regular authors" do
      assert PreviewUsers.preview_enrollment_role(insert(:author)) == :context_learner
    end

    test "is instructor for every admin role" do
      for role <- [:system_admin, :account_admin, :content_admin] do
        author = insert(:author, system_role_id: SystemRole.role_id()[role])
        assert PreviewUsers.preview_enrollment_role(author) == :context_instructor
      end
    end
  end

  describe "enroll_preview_user/3" do
    test "enrolls a regular author's preview user as learner" do
      author = insert(:author)
      section = insert(:section)

      assert {:ok, user} = PreviewUsers.enroll_preview_user(ui(author), author, section)

      assert user.preview_owner_author_id == author.id
      assert enrollment_roles(user, section) == [:context_learner]
      assert Repo.preload(user, :platform_roles).platform_roles == []
      assert_enrollment_created(author, user, section, "learner")
    end

    test "enrolls an admin's preview user as instructor" do
      author = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      section = insert(:section)

      assert {:ok, user} = PreviewUsers.enroll_preview_user(ui(author), author, section)

      assert enrollment_roles(user, section) == [:context_instructor]
      assert_enrollment_created(author, user, section, "instructor")
    end

    test "is idempotent" do
      author = insert(:author)
      section = insert(:section)

      {:ok, user} = PreviewUsers.enroll_preview_user(ui(author), author, section)
      {:ok, same_user} = PreviewUsers.enroll_preview_user(ui(author), author, section)

      assert user.id == same_user.id
      assert Repo.aggregate(where(Enrollment, user_id: ^user.id), :count) == 1
      assert_enrollment_created(author, user, section, "learner")
    end

    test "uses the stored author role rather than a stale struct" do
      author = insert(:author)
      section = insert(:section)
      admin = insert(:author, system_role_id: SystemRole.role_id().system_admin)
      {:ok, _} = update_role(author, %{system_role_id: 3}, admin)

      {:ok, user} = PreviewUsers.enroll_preview_user(ui(author), author, section)

      assert enrollment_roles(user, section) == [:context_instructor]
    end

    test "keeps existing enrollments after demotion and enrolls new sections as learner" do
      admin = insert(:author, system_role_id: SystemRole.role_id().system_admin)
      author = insert(:author, system_role_id: SystemRole.role_id().account_admin)
      section = insert(:section)
      new_section = insert(:section)
      {:ok, user} = PreviewUsers.enroll_preview_user(ui(author), author, section)

      {:ok, demoted} =
        update_role(author, %{system_role_id: SystemRole.role_id().author}, admin)

      {:ok, ^user} = PreviewUsers.enroll_preview_user(ui(demoted), demoted, section)
      {:ok, ^user} = PreviewUsers.enroll_preview_user(ui(demoted), demoted, new_section)

      assert enrollment_roles(user, section) == [:context_instructor]
      assert enrollment_roles(user, new_section) == [:context_learner]

      {:ok, new_user} = Accounts.Audited.reset_preview_user(ui(demoted), demoted)
      {:ok, ^new_user} = PreviewUsers.enroll_preview_user(ui(demoted), demoted, section)

      assert enrollment_roles(new_user, section) == [:context_learner]
    end

    for status <- [:suspended, :pending_confirmation, :rejected] do
      test "reactivates a #{status} enrollment and records only the status change" do
        prior_status = unquote(status)
        author = insert(:author)
        section = insert(:section)
        {:ok, user} = PreviewUsers.resolve_preview_user(author)

        {:ok, enrollment} =
          Sections.enroll(
            user.id,
            section.id,
            [ContextRoles.get_role(:context_instructor)],
            prior_status
          )

        assert {:ok, ^user} = PreviewUsers.enroll_preview_user(ui(author), author, section)

        assert Repo.reload!(enrollment).status == :enrolled
        assert enrollment_roles(user, section) == [:context_instructor]

        assert_preview_enrollment_audited(author, user, section, %{
          "status" => %{
            "operation" => "set",
            "before" => Atom.to_string(prior_status),
            "after" => "enrolled"
          }
        })
      end
    end

    test "rolls back the preview user and its first enrollment when the audit insert fails" do
      author = insert(:author)
      section = insert(:section)
      reject_audit_inserts()

      capture_log(fn ->
        assert {:error, %Error{code: :insert_failed, event_type: :enrollment_changed}} =
                 PreviewUsers.enroll_preview_user(ui(author), author, section)
      end)

      assert preview_user_count(author) == 0
      refute Repo.exists?(from e in Enrollment, where: e.section_id == ^section.id)
    end

    test "rolls back enrollment reactivation when the audit insert fails" do
      author = insert(:author)
      section = insert(:section)
      {:ok, user} = PreviewUsers.resolve_preview_user(author)

      {:ok, enrollment} =
        Sections.enroll(
          user.id,
          section.id,
          [ContextRoles.get_role(:context_learner)],
          :suspended
        )

      reject_audit_inserts()

      capture_log(fn ->
        assert {:error, %Error{code: :insert_failed, event_type: :enrollment_changed}} =
                 PreviewUsers.enroll_preview_user(ui(author), author, section)
      end)

      assert Repo.reload!(enrollment).status == :suspended
      assert enrollment_roles(user, section) == [:context_learner]
    end

    test "rejects a context that is not the author's own and writes nothing" do
      author = insert(:author)
      section = insert(:section)

      for context <- [
            ui(insert(:author)),
            Context.for_actor(insert(:user), source: :ui),
            Context.for_system(:provider_provisioning)
          ] do
        assert {:error, :invalid_request} =
                 PreviewUsers.enroll_preview_user(context, author, section)
      end

      assert preview_user_count(author) == 0
      refute Repo.exists?(from e in Enrollment, where: e.section_id == ^section.id)

      # The context is rejected before any lock or lookup: a missing section is not reached.
      Repo.delete!(section)

      assert {:error, :invalid_request} =
               PreviewUsers.enroll_preview_user(ui(insert(:author)), author, section)
    end

    test "returns an error when the author does not exist" do
      author = insert(:author)
      section = insert(:section)
      Repo.delete!(author)

      assert {:error, :author_not_found} =
               PreviewUsers.enroll_preview_user(ui(author), author, section)
    end

    test "returns an error and creates no preview user when the section does not exist" do
      author = insert(:author)
      section = insert(:section)
      Repo.delete!(section)

      assert {:error, :section_not_found} =
               PreviewUsers.enroll_preview_user(ui(author), author, section)

      refute Repo.exists?(where(User, preview_owner_author_id: ^author.id))
    end
  end

  describe "promotion to admin" do
    setup do
      %{admin: insert(:author, system_role_id: SystemRole.role_id().system_admin)}
    end

    test "upgrades the current preview user's enrollments to instructor and keeps progress", %{
      admin: admin
    } do
      author = insert(:author)

      [section, other_section, instructor_section, roleless_section, developer_section] =
        insert_list(5, :section)

      {:ok, superseded} = PreviewUsers.enroll_preview_user(ui(author), author, section)
      {:ok, _} = Accounts.Audited.reset_preview_user(ui(author), author)
      {:ok, user} = PreviewUsers.enroll_preview_user(ui(author), author, section)

      {:ok, suspended_enrollment} =
        Sections.enroll(
          user.id,
          other_section.id,
          [ContextRoles.get_role(:context_learner), ContextRoles.get_role(:context_instructor)],
          :suspended
        )

      {:ok, _} =
        Sections.enroll(user.id, instructor_section.id, [
          ContextRoles.get_role(:context_instructor)
        ])

      roleless_enrollment = insert(:enrollment, user: user, section: roleless_section)

      {:ok, developer_enrollment} =
        Sections.enroll(user.id, developer_section.id, [
          ContextRoles.get_role(:context_content_developer),
          ContextRoles.get_role(:context_instructor)
        ])

      resource_access = insert(:resource_access, user: user, section: section)
      enrollments_before = audit_events(:enrollment_changed, affected_user_id: user.id)

      assert {:ok, _} =
               update_role(author, %{system_role_id: SystemRole.role_id().content_admin}, admin)

      assert enrollment_roles(user, section) == [:context_instructor]
      assert enrollment_roles(user, other_section) == [:context_instructor]
      assert enrollment_roles(user, roleless_section) == [:context_instructor]
      assert enrollment_roles(user, developer_section) == [:context_instructor]
      assert Repo.reload!(suspended_enrollment).status == :suspended
      assert enrollment_roles(superseded, section) == [:context_learner]
      assert Repo.reload!(resource_access).access_count == resource_access.access_count

      enrollment = Repo.get_by!(Enrollment, user_id: user.id, section_id: section.id)

      upgraded_ids =
        Enum.sort([
          enrollment.id,
          suspended_enrollment.id,
          roleless_enrollment.id,
          developer_enrollment.id
        ])

      preview_user_id = user.id

      assert %{
               details:
                 %{
                   "preview_user_id" => ^preview_user_id,
                   "preview_enrollment_ids" => ^upgraded_ids,
                   "preview_enrollment_count" => 4
                 } = details
             } =
               assert_audited(:author_role_changed,
                 actor: admin,
                 affected_author_id: author.id,
                 source: :ui
               )

      refute Map.has_key?(details, "preview_enrollment_ids_truncated")

      assert audit_events(:enrollment_changed, affected_user_id: user.id) == enrollments_before
    end

    test "does not create a preview user when the author has none", %{admin: admin} do
      author = insert(:author)

      assert {:ok, _} =
               update_role(author, %{system_role_id: SystemRole.role_id().system_admin}, admin)

      refute Repo.exists?(from u in User, where: u.preview_owner_author_id == ^author.id)

      event = assert_audited(:author_role_changed, affected_author_id: author.id)

      assert Map.take(event.details, [
               "preview_user_id",
               "preview_enrollment_ids",
               "preview_enrollment_count"
             ]) == %{}
    end

    test "after a reset, new sections are enrolled as instructor", %{admin: admin} do
      author = insert(:author)
      section = insert(:section)
      {:ok, _} = PreviewUsers.resolve_preview_user(author)

      {:ok, promoted} =
        update_role(author, %{system_role_id: SystemRole.role_id().account_admin}, admin)

      {:ok, _} = Accounts.Audited.reset_preview_user(ui(promoted), promoted)
      {:ok, user} = PreviewUsers.enroll_preview_user(ui(promoted), promoted, section)

      assert enrollment_roles(user, section) == [:context_instructor]
    end

    test "an edit without a role change does not upgrade enrollments" do
      account_admin = insert(:author, system_role_id: SystemRole.role_id().account_admin)
      author = insert(:author)
      section = insert(:section)
      {:ok, user} = PreviewUsers.enroll_preview_user(ui(author), author, section)

      # Only system admins may change roles; the admin form drops the role for anyone else.
      {:ok, _} = update_role(author, %{given_name: "Renamed"}, account_admin)

      assert enrollment_roles(user, section) == [:context_learner]
      assert audit_events(:author_role_changed, affected_author_id: author.id) == []
    end

    test "role changes that are not a promotion leave enrollments unchanged", %{admin: admin} do
      author = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      section = insert(:section)
      {:ok, user} = PreviewUsers.enroll_preview_user(ui(author), author, section)
      # Marker role: an upgrade would replace it with instructor.
      {:ok, _} = Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} =
        update_role(author, %{system_role_id: SystemRole.role_id().account_admin}, admin)

      assert enrollment_roles(user, section) == [:context_learner]

      event = assert_audited(:author_role_changed, affected_author_id: author.id)

      assert Map.take(event.details, [
               "preview_user_id",
               "preview_enrollment_ids",
               "preview_enrollment_count"
             ]) == %{}
    end

    test "upgrades every enrollment and caps the recorded IDs on a large promotion", %{
      admin: admin
    } do
      author = insert(:author)
      section = insert(:section)
      {:ok, user} = PreviewUsers.resolve_preview_user(author)
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      # Each of these 10-digit IDs takes 11 JSON bytes with its separator. The full list would
      # exceed the 16 KiB detail limit.
      ids = 2_000_000_001..2_000_001_600

      {_, sections} =
        Repo.insert_all(
          Section,
          Enum.map(ids, fn id ->
            %{
              title: "Preview section #{id}",
              slug: "preview-section-#{id}",
              institution_id: section.institution_id,
              base_project_id: section.base_project_id,
              inserted_at: now,
              updated_at: now
            }
          end),
          returning: [:id]
        )

      Repo.insert_all(
        Enrollment,
        Enum.zip_with(sections, ids, fn section, id ->
          %{id: id, user_id: user.id, section_id: section.id, inserted_at: now, updated_at: now}
        end)
      )

      assert {:ok, _} =
               update_role(author, %{system_role_id: SystemRole.role_id().content_admin}, admin)

      instructor_role_id = ContextRoles.get_role(:context_instructor).id

      assert Repo.aggregate(
               from(r in EnrollmentContextRole,
                 where:
                   r.enrollment_id in ^Enum.to_list(ids) and
                     r.context_role_id == ^instructor_role_id
               ),
               :count
             ) == 1600

      expected_ids = Enum.take(ids, 1000)

      assert %{
               details: %{
                 "preview_enrollment_ids" => ^expected_ids,
                 "preview_enrollment_count" => 1600,
                 "preview_enrollment_ids_truncated" => true
               }
             } = assert_audited(:author_role_changed, affected_author_id: author.id)
    end

    test "rolls back the role and the enrollment upgrade when the audit insert fails", %{
      admin: admin
    } do
      author = insert(:author)
      section = insert(:section)
      {:ok, user} = PreviewUsers.enroll_preview_user(ui(author), author, section)
      reject_audit_inserts()

      capture_log(fn ->
        assert {:error, %Error{code: :insert_failed, event_type: :author_role_changed}} =
                 update_role(author, %{system_role_id: SystemRole.role_id().content_admin}, admin)
      end)

      assert Repo.reload!(author).system_role_id == SystemRole.role_id().author
      assert enrollment_roles(user, section) == [:context_learner]
    end
  end

  describe "login" do
    test "a preview user cannot log in with a password even if one is set" do
      author = insert(:author)
      {:ok, user} = PreviewUsers.resolve_preview_user(author)
      password = "a valid password 123"

      user
      |> User.password_changeset(%{password: password})
      |> Ecto.Changeset.put_change(:email, "preview@example.edu")
      |> Repo.update!()

      refute Accounts.get_independent_user_by_email_and_password("preview@example.edu", password)
    end
  end

  describe "linking to author accounts" do
    test "a preview user cannot be linked to an author account" do
      author = insert(:author)
      other_author = insert(:author)
      {:ok, user} = PreviewUsers.resolve_preview_user(author)

      assert {:error, :preview_user} =
               Accounts.Audited.link_accounts(audit_context(), user.id, author.id)

      assert {:error, :preview_user} =
               Accounts.Audited.link_accounts(audit_context(), user.id, other_author.id)

      assert is_nil(Repo.reload!(user).author_id)
    end

    test "real users can still be linked" do
      author = insert(:author)
      user = insert(:user, author: nil)

      assert {:ok, linked} = Accounts.Audited.link_accounts(audit_context(), user.id, author.id)
      assert linked.author_id == author.id
    end
  end

  describe "database constraints" do
    test "allow at most one current preview user per author" do
      author = insert(:author)
      {:ok, _user} = PreviewUsers.resolve_preview_user(author)

      assert_raise Ecto.ConstraintError, ~r/users_current_preview_user_per_author_index/, fn ->
        Repo.insert!(%User{
          sub: UUID.uuid4(),
          is_preview: true,
          preview_owner_author_id: author.id
        })
      end
    end

    test "require is_preview when a preview owner is set" do
      author = insert(:author)

      assert_raise Ecto.ConstraintError, ~r/preview_owner_requires_is_preview/, fn ->
        Repo.insert!(%User{
          sub: UUID.uuid4(),
          is_preview: false,
          preview_owner_author_id: author.id
        })
      end
    end

    test "prevent linking a preview user through author_id" do
      author = insert(:author)
      {:ok, user} = PreviewUsers.resolve_preview_user(author)

      assert_raise Ecto.ConstraintError, ~r/preview_user_without_author_link/, fn ->
        user |> Ecto.Changeset.change(author_id: author.id) |> Repo.update!()
      end
    end

    test "keep the preview user, marked as preview, when the owning author is deleted" do
      author = insert(:author)
      {:ok, user} = PreviewUsers.resolve_preview_user(author)

      Repo.delete!(author)

      user = Repo.reload!(user)
      assert user.is_preview
      assert is_nil(user.preview_owner_author_id)
    end
  end

  defp assert_enrollment_created(author, user, section, role) do
    assert_preview_enrollment_audited(author, user, section, %{
      "status" => %{"operation" => "set", "after" => "enrolled"},
      "context_roles" => %{"operation" => "set", "after" => [role]}
    })
  end

  defp assert_preview_enrollment_audited(author, user, section, changes) do
    enrollment = Repo.get_by!(Enrollment, user_id: user.id, section_id: section.id)
    entity_id = to_string(enrollment.id)

    assert %{entity_type: :enrollment, entity_id: ^entity_id, changes: ^changes} =
             assert_audited(:enrollment_changed,
               actor: author,
               affected_user_id: user.id,
               section_id: section.id,
               project_id: section.base_project_id,
               institution_id: section.institution_id,
               source: :ui
             )
  end

  defp enrollment_roles(user, section) do
    Repo.all(
      from e in Enrollment,
        join: ecr in EnrollmentContextRole,
        on: ecr.enrollment_id == e.id,
        where: e.user_id == ^user.id and e.section_id == ^section.id,
        select: ecr.context_role_id
    )
    |> Enum.map(fn id ->
      cond do
        id == ContextRoles.get_role(:context_instructor).id -> :context_instructor
        id == ContextRoles.get_role(:context_learner).id -> :context_learner
      end
    end)
  end

  defp preview_user_count(author) do
    Repo.aggregate(
      from(u in User, where: u.preview_owner_author_id == ^author.id),
      :count
    )
  end

  defp update_role(author, attrs, admin) do
    Accounts.Audited.admin_update_author(
      Context.for_actor(admin, source: :ui),
      author.id,
      attrs
    )
  end

  defp ui(author), do: Context.for_actor(author, source: :ui)
end
