defmodule Oli.Delivery.PreviewContextTest do
  use Oli.DataCase

  import Ecto.Query, warn: false
  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.Audited, as: AccountsAudited
  alias Oli.Accounts.{SystemRole, User}
  alias Oli.Auditing.Context, as: AuditContext
  alias Oli.Delivery.Attempts.Core.ResourceAccess
  alias Oli.Delivery.Audience
  alias Oli.Delivery.PreviewContext
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{Enrollment, EnrollmentContextRole}
  alias Oli.Repo

  defp admin(role \\ :content_admin),
    do: insert(:author, system_role_id: SystemRole.role_id()[role])

  defp blueprint_with_author do
    author = insert(:author)
    project = insert(:project, authors: [author])
    section = insert(:section, base_project: project, type: :blueprint, status: :active)
    %{author: author, section: section}
  end

  defp project_preview do
    author = insert(:author)
    project = insert(:project, authors: [author])
    section = insert(:section, base_project: project, type: :preview, status: :active)
    %{author: author, project: project, section: section}
  end

  defp enrollable_section, do: insert(:section, type: :enrollable)

  describe "authorize/2" do
    test "lets admins preview any section" do
      for role <- [:system_admin, :account_admin, :content_admin] do
        author = admin(role)

        assert :ok = PreviewContext.authorize(author, enrollable_section())
        assert :ok = PreviewContext.authorize(author, insert(:section, type: :blueprint))
      end
    end

    test "lets a blueprint author preview only their blueprint" do
      %{author: author, section: section} = blueprint_with_author()

      assert :ok = PreviewContext.authorize(author, section)
      assert {:error, :unauthorized} = PreviewContext.authorize(author, insert(:section))
    end

    test "rejects regular authors on enrollable sections" do
      assert {:error, :unauthorized} =
               PreviewContext.authorize(insert(:author), enrollable_section())
    end

    test "lets only authors of the project and admins preview a project preview" do
      %{author: author, project: project, section: section} = project_preview()

      assert :ok = PreviewContext.authorize(author, section)
      assert :ok = PreviewContext.authorize(admin(), section)
      assert {:error, :unauthorized} = PreviewContext.authorize(insert(:author), section)

      Repo.delete_all(from(ap in "authors_projects", where: ap.project_id == ^project.id))
      assert {:error, :unauthorized} = PreviewContext.authorize(author, section)
    end

    test "rejects locked authors, retired sections and deleted projects, also for admins" do
      %{author: author, project: project, section: section} = project_preview()

      locked = %{author | locked_at: DateTime.utc_now()}
      assert {:error, :unauthorized} = PreviewContext.authorize(locked, section)

      for actor <- [author, admin()] do
        assert {:error, :unauthorized} =
                 PreviewContext.authorize(actor, %{section | status: :deleted})
      end

      Repo.update!(Ecto.Changeset.change(project, status: :deleted))

      for actor <- [author, admin()] do
        assert {:error, :unauthorized} = PreviewContext.authorize(actor, section)
      end
    end

    test "rejects a missing author" do
      assert {:error, :unauthorized} = PreviewContext.authorize(nil, enrollable_section())
    end
  end

  describe "establish/2" do
    test "gives an admin's preview user an instructor enrollment" do
      author = admin()
      section = enrollable_section()

      assert {:ok, %PreviewContext{author: ^author, preview_user: user, section: ^section}} =
               PreviewContext.establish(author, section)

      assert user.is_preview
      assert user.preview_owner_author_id == author.id
      assert enrollment_roles(user, section) == [:context_instructor]
    end

    test "gives a template author's preview user a learner enrollment" do
      %{author: author, section: section} = blueprint_with_author()

      assert {:ok, %PreviewContext{preview_user: user}} =
               PreviewContext.establish(author, section)

      assert enrollment_roles(user, section) == [:context_learner]
    end

    test "gives a template admin's preview user an instructor enrollment" do
      %{section: section} = blueprint_with_author()

      assert {:ok, %PreviewContext{preview_user: user}} =
               PreviewContext.establish(admin(), section)

      assert enrollment_roles(user, section) == [:context_instructor]
    end

    test "reuses the same preview user across sections" do
      author = admin()
      section = enrollable_section()
      other_section = enrollable_section()

      {:ok, %{preview_user: user}} = PreviewContext.establish(author, section)
      {:ok, %{preview_user: same_user}} = PreviewContext.establish(author, other_section)
      {:ok, %{preview_user: again}} = PreviewContext.establish(author, section)

      assert user.id == same_user.id
      assert user.id == again.id
      assert preview_user_count(author) == 1
      assert Repo.aggregate(where(Enrollment, user_id: ^user.id), :count) == 2
    end

    test "gives distinct authors distinct preview users in the same section" do
      section = enrollable_section()

      {:ok, %{preview_user: user}} = PreviewContext.establish(admin(), section)
      {:ok, %{preview_user: other_user}} = PreviewContext.establish(admin(), section)

      refute user.id == other_user.id
    end

    test "creates one preview user and one enrollment on repeated entry" do
      author = admin()
      section = enrollable_section()

      results =
        1..5
        |> Task.async_stream(fn _ -> PreviewContext.establish(author, section) end)
        |> Enum.map(fn {:ok, {:ok, context}} -> context.preview_user.id end)

      assert [_single_id] = Enum.uniq(results)
      assert preview_user_count(author) == 1
      assert Repo.aggregate(where(Enrollment, section_id: ^section.id), :count) == 1
    end

    test "uses the replacement preview user after a reset" do
      author = admin()
      section = enrollable_section()
      {:ok, %{preview_user: old_user}} = PreviewContext.establish(author, section)
      old_access = insert(:resource_access, user: old_user, section: section)

      {:ok, new_user} =
        AccountsAudited.reset_preview_user(AuditContext.for_actor(author, source: :ui), author)

      assert {:ok, %{preview_user: %User{id: new_id}}} = PreviewContext.establish(author, section)
      assert new_id == new_user.id
      refute new_id == old_user.id
      assert enrollment_roles(new_user, section) == [:context_instructor]
      refute Repo.exists?(from(a in ResourceAccess, where: a.user_id == ^new_id))

      # The superseded user keeps its enrollment and progress.
      assert enrollment_roles(old_user, section) == [:context_instructor]
      assert Repo.get(ResourceAccess, old_access.id)
    end

    test "gives an instructor enrollment after the author is promoted to admin" do
      %{author: author, section: section} = blueprint_with_author()
      other_section = enrollable_section()
      {:ok, %{preview_user: user}} = PreviewContext.establish(author, section)
      assert enrollment_roles(user, section) == [:context_learner]
      assert {:error, :unauthorized} = PreviewContext.establish(author, other_section)

      {:ok, promoted} =
        AccountsAudited.admin_update_author(
          AuditContext.for_actor(admin(:system_admin), source: :ui),
          author.id,
          %{system_role_id: SystemRole.role_id().content_admin}
        )

      assert {:ok, %{preview_user: promoted_user}} =
               PreviewContext.establish(promoted, other_section)

      assert promoted_user.id == user.id
      assert enrollment_roles(promoted_user, section) == [:context_instructor]
      assert enrollment_roles(promoted_user, other_section) == [:context_instructor]
    end

    test "rejects an unauthorized author without creating a preview user" do
      author = insert(:author)

      assert {:error, :unauthorized} = PreviewContext.establish(author, enrollable_section())
      assert preview_user_count(author) == 0
    end

    test "returns an error and no user when provisioning fails" do
      author = admin()
      section = enrollable_section()
      Repo.delete!(section)

      assert {:error, :provisioning_failed} = PreviewContext.establish(author, section)
      assert preview_user_count(author) == 0
    end
  end

  describe "roles inside a project preview" do
    test "stay learner for every author, while the enrollment keeps the role rule" do
      %{author: author, section: section} = project_preview()
      template_admin = admin()

      for {actor, stored_role} <- [
            {author, :context_learner},
            {template_admin, :context_instructor}
          ] do
        {:ok, %{preview_user: first}} = PreviewContext.establish(actor, section)

        {:ok, _replacement} =
          AccountsAudited.reset_preview_user(AuditContext.for_actor(actor, source: :ui), actor)

        {:ok, %{preview_user: replacement}} = PreviewContext.establish(actor, section)
        refute replacement.id == first.id

        for user <- [first, replacement] do
          assert enrollment_roles(user, section) == [stored_role]

          assert Sections.get_user_roles(user, section.slug) == %{
                   is_instructor?: false,
                   is_student?: true
                 }

          refute Sections.has_instructor_role?(user, section.slug)
          refute Sections.is_instructor?(user, section.slug)
          assert Audience.audience_role(user, section.slug) == :student
        end
      end
    end

    test "keep the instructor role in an ordinary section" do
      author = admin()
      section = enrollable_section()
      {:ok, %{preview_user: user}} = PreviewContext.establish(author, section)

      assert Sections.is_instructor?(user, section.slug)
      assert %{is_instructor?: true} = Sections.get_user_roles(user, section.slug)
      assert Audience.audience_role(user, section.slug) == :instructor
    end

    test "are empty without an enrollment" do
      %{section: section} = project_preview()
      user = insert(:user)

      refute Sections.is_instructor?(user, section.slug)

      assert Sections.get_user_roles(user, section.slug) == %{
               is_instructor?: false,
               is_student?: false
             }
    end
  end

  describe "validate/3" do
    setup do
      author = admin()
      section = enrollable_section()
      {:ok, context} = PreviewContext.establish(author, section)
      %{author: author, section: section, user: context.preview_user}
    end

    test "accepts the author's current preview user", %{
      author: author,
      section: section,
      user: user
    } do
      assert {:ok, %PreviewContext{author: ^author, preview_user: ^user, section: ^section}} =
               PreviewContext.validate(author, user.id, section)
    end

    test "checks only ownership when no section is given", %{author: author, user: user} do
      assert {:ok, %PreviewContext{preview_user: ^user, section: nil}} =
               PreviewContext.validate(author, user.id, nil)
    end

    test "enrolls the preview user in a section reached without an enrollment", %{
      author: author,
      user: user
    } do
      other_section = enrollable_section()

      assert {:ok, _context} = PreviewContext.validate(author, user.id, other_section)
      assert enrollment_roles(user, other_section) == [:context_instructor]
    end

    test "rejects a preview user superseded by a reset", %{
      author: author,
      section: section,
      user: user
    } do
      {:ok, _new_user} =
        AccountsAudited.reset_preview_user(AuditContext.for_actor(author, source: :ui), author)

      assert {:error, :stale_preview_user} = PreviewContext.validate(author, user.id, section)
      assert {:error, :stale_preview_user} = PreviewContext.validate(author, user.id, nil)
    end

    test "rejects another author's preview user", %{section: section, user: user} do
      assert {:error, :author_mismatch} = PreviewContext.validate(admin(), user.id, section)
    end

    test "rejects real users and unknown ids", %{author: author, section: section} do
      real_user = insert(:user)
      hidden_user = insert(:user, hidden: true)

      assert {:error, :author_mismatch} = PreviewContext.validate(author, real_user.id, section)
      assert {:error, :author_mismatch} = PreviewContext.validate(author, hidden_user.id, section)
      assert {:error, :author_mismatch} = PreviewContext.validate(author, -1, section)
    end

    test "rejects a missing author", %{section: section, user: user} do
      assert {:error, :unauthorized} = PreviewContext.validate(nil, user.id, section)
    end

    test "rejects an author who lost access even though the enrollment remains", %{
      author: author,
      section: section,
      user: user
    } do
      {:ok, demoted} =
        AccountsAudited.admin_update_author(
          AuditContext.for_actor(admin(:system_admin), source: :ui),
          author.id,
          %{system_role_id: SystemRole.role_id().author}
        )

      assert {:error, :unauthorized} = PreviewContext.validate(demoted, user.id, section)
      assert enrollment_roles(user, section) == [:context_instructor]
    end

    test "rejects a template author removed from the blueprint project" do
      %{author: author, section: section} = blueprint_with_author()
      {:ok, %{preview_user: user}} = PreviewContext.establish(author, section)

      Repo.delete_all(
        from ap in Oli.Authoring.Authors.AuthorProject, where: ap.author_id == ^author.id
      )

      assert {:error, :unauthorized} = PreviewContext.validate(author, user.id, section)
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
