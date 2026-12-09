defmodule Oli.Accounts.PreviewUsersTest do
  use Oli.DataCase

  import Ecto.Query, warn: false
  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts
  alias Oli.Accounts.{PreviewUsers, SystemRole, User, UserToken}
  alias Oli.Auditing
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{Enrollment, EnrollmentContextRole}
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

  describe "reset_preview_user/1" do
    test "replaces the current preview user with a new one" do
      author = insert(:author)
      {:ok, old_user} = PreviewUsers.resolve_preview_user(author)

      assert {:ok, new_user} = PreviewUsers.reset_preview_user(author)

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

      assert {:ok, user} = PreviewUsers.reset_preview_user(author)
      assert {:ok, ^user} = PreviewUsers.resolve_preview_user(author)
    end

    test "keeps the superseded user's enrollments and progress" do
      author = insert(:author)
      section = insert(:section)
      {:ok, old_user} = PreviewUsers.resolve_preview_user(author)

      {:ok, enrollment} =
        Sections.enroll(old_user.id, section.id, [ContextRoles.get_role(:context_learner)])

      resource_access = insert(:resource_access, user: old_user, section: section)

      {:ok, _new_user} = PreviewUsers.reset_preview_user(author)

      assert Repo.reload(enrollment)
      assert Repo.reload!(resource_access).access_count == resource_access.access_count
      assert Sections.is_enrolled?(old_user.id, section.slug)
    end

    test "does not affect other authors' preview users" do
      author = insert(:author)
      other_author = insert(:author)
      {:ok, _user} = PreviewUsers.resolve_preview_user(author)
      {:ok, other_user} = PreviewUsers.resolve_preview_user(other_author)

      {:ok, _new_user} = PreviewUsers.reset_preview_user(author)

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
        PreviewUsers.reset_preview_user(author)
      end

      assert is_nil(Repo.reload!(old_user).preview_superseded_at)
      assert {:ok, ^old_user} = PreviewUsers.resolve_preview_user(author)
    end

    test "returns an error when the author does not exist" do
      author = insert(:author)
      Repo.delete!(author)

      assert {:error, :author_not_found} = PreviewUsers.reset_preview_user(author)
    end

    test "leaves every preview user classifiable after repeated resets" do
      author = insert(:author)
      real_user = insert(:user, author: author)
      {:ok, _user} = PreviewUsers.resolve_preview_user(author)

      for _ <- 1..3, do: {:ok, _} = PreviewUsers.reset_preview_user(author)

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

  describe "enroll_preview_user/2" do
    test "enrolls a regular author's preview user as learner" do
      author = insert(:author)
      section = insert(:section)

      assert {:ok, user} = PreviewUsers.enroll_preview_user(author, section)

      assert user.preview_owner_author_id == author.id
      assert enrollment_roles(user, section) == [:context_learner]
      assert Repo.preload(user, :platform_roles).platform_roles == []
    end

    test "enrolls an admin's preview user as instructor" do
      author = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      section = insert(:section)

      assert {:ok, user} = PreviewUsers.enroll_preview_user(author, section)

      assert enrollment_roles(user, section) == [:context_instructor]
    end

    test "is idempotent" do
      author = insert(:author)
      section = insert(:section)

      {:ok, user} = PreviewUsers.enroll_preview_user(author, section)
      {:ok, same_user} = PreviewUsers.enroll_preview_user(author, section)

      assert user.id == same_user.id
      assert Repo.aggregate(where(Enrollment, user_id: ^user.id), :count) == 1
    end

    test "uses the stored author role rather than a stale struct" do
      author = insert(:author)
      section = insert(:section)
      admin = insert(:author, system_role_id: SystemRole.role_id().system_admin)
      {:ok, _} = Accounts.admin_update_author(author, %{system_role_id: 3}, admin)

      {:ok, user} = PreviewUsers.enroll_preview_user(author, section)

      assert enrollment_roles(user, section) == [:context_instructor]
    end

    test "keeps existing enrollments after demotion and enrolls new sections as learner" do
      admin = insert(:author, system_role_id: SystemRole.role_id().system_admin)
      author = insert(:author, system_role_id: SystemRole.role_id().account_admin)
      section = insert(:section)
      new_section = insert(:section)
      {:ok, user} = PreviewUsers.enroll_preview_user(author, section)

      {:ok, demoted} =
        Accounts.admin_update_author(
          author,
          %{system_role_id: SystemRole.role_id().author},
          admin
        )

      {:ok, ^user} = PreviewUsers.enroll_preview_user(demoted, section)
      {:ok, ^user} = PreviewUsers.enroll_preview_user(demoted, new_section)

      assert enrollment_roles(user, section) == [:context_instructor]
      assert enrollment_roles(user, new_section) == [:context_learner]

      {:ok, new_user} = PreviewUsers.reset_preview_user(demoted)
      {:ok, ^new_user} = PreviewUsers.enroll_preview_user(demoted, section)

      assert enrollment_roles(new_user, section) == [:context_learner]
    end

    test "reactivates an inactive enrollment and keeps its roles" do
      author = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      section = insert(:section)
      {:ok, user} = PreviewUsers.enroll_preview_user(author, section)
      enrollment = Repo.get_by!(Enrollment, user_id: user.id, section_id: section.id)
      enrollment |> Ecto.Changeset.change(status: :suspended) |> Repo.update!()

      {:ok, ^user} = PreviewUsers.enroll_preview_user(author, section)

      assert Repo.reload!(enrollment).status == :enrolled
      assert enrollment_roles(user, section) == [:context_instructor]
    end

    test "returns an error when the author does not exist" do
      author = insert(:author)
      section = insert(:section)
      Repo.delete!(author)

      assert {:error, :author_not_found} = PreviewUsers.enroll_preview_user(author, section)
    end

    test "returns an error and creates no preview user when the section does not exist" do
      author = insert(:author)
      section = insert(:section)
      Repo.delete!(section)

      assert {:error, :section_not_found} = PreviewUsers.enroll_preview_user(author, section)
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
      [section, other_section] = insert_pair(:section)
      {:ok, superseded} = PreviewUsers.enroll_preview_user(author, section)
      {:ok, _} = PreviewUsers.reset_preview_user(author)
      {:ok, user} = PreviewUsers.enroll_preview_user(author, section)
      {:ok, ^user} = PreviewUsers.enroll_preview_user(author, other_section)
      resource_access = insert(:resource_access, user: user, section: section)

      assert {:ok, _} =
               Accounts.admin_update_author(
                 author,
                 %{system_role_id: SystemRole.role_id().content_admin},
                 admin
               )

      assert enrollment_roles(user, section) == [:context_instructor]
      assert enrollment_roles(user, other_section) == [:context_instructor]
      assert enrollment_roles(superseded, section) == [:context_learner]
      assert Repo.reload!(resource_access).access_count == resource_access.access_count
      assert [_event] = Auditing.list_events(event_type: :author_role_changed)
    end

    test "does not create a preview user when the author has none", %{admin: admin} do
      author = insert(:author)

      assert {:ok, _} =
               Accounts.admin_update_author(
                 author,
                 %{system_role_id: SystemRole.role_id().system_admin},
                 admin
               )

      refute Repo.exists?(from u in User, where: u.preview_owner_author_id == ^author.id)
    end

    test "after a reset, new sections are enrolled as instructor", %{admin: admin} do
      author = insert(:author)
      section = insert(:section)
      {:ok, _} = PreviewUsers.resolve_preview_user(author)

      {:ok, promoted} =
        Accounts.admin_update_author(
          author,
          %{system_role_id: SystemRole.role_id().account_admin},
          admin
        )

      {:ok, _} = PreviewUsers.reset_preview_user(promoted)
      {:ok, user} = PreviewUsers.enroll_preview_user(promoted, section)

      assert enrollment_roles(user, section) == [:context_instructor]
    end

    test "a role change rejected for a non-system admin does not upgrade enrollments" do
      account_admin = insert(:author, system_role_id: SystemRole.role_id().account_admin)
      author = insert(:author)
      section = insert(:section)
      {:ok, user} = PreviewUsers.enroll_preview_user(author, section)

      {:ok, _} =
        Accounts.admin_update_author(
          author,
          %{system_role_id: SystemRole.role_id().system_admin},
          account_admin
        )

      assert enrollment_roles(user, section) == [:context_learner]
    end

    test "role changes that are not a promotion leave enrollments unchanged", %{admin: admin} do
      author = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      section = insert(:section)
      {:ok, user} = PreviewUsers.enroll_preview_user(author, section)
      # Marker role: an upgrade would replace it with instructor.
      {:ok, _} = Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} =
        Accounts.admin_update_author(
          author,
          %{system_role_id: SystemRole.role_id().account_admin},
          admin
        )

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

      assert {:error, :preview_user} = Accounts.link_user_author_account(user, author)
      assert {:error, :preview_user} = Accounts.link_user_author_account(user, other_author)
      assert is_nil(Repo.reload!(user).author_id)
    end

    test "real users can still be linked" do
      author = insert(:author)
      user = insert(:user, author: nil)

      assert {:ok, linked} = Accounts.link_user_author_account(user, author)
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
end
