defmodule Oli.Delivery.TemplatePreviewTest do
  use Oli.DataCase

  import Oli.Factory

  alias Oli.Accounts.SystemRole
  alias Oli.Delivery.{PreviewContext, Sections, TemplatePreview}

  describe "prepare_launch/2" do
    test "enrolls a template author's preview user as a learner" do
      %{author: author, section: section} = blueprint_fixture()

      assert {:ok, %PreviewContext{author: ^author, preview_user: user, section: ^section}} =
               TemplatePreview.prepare_launch(section, author)

      assert user.is_preview
      assert user.preview_owner_author_id == author.id
      assert Sections.is_enrolled?(user.id, section.slug)
      refute Sections.is_instructor?(user, section.slug)
    end

    test "enrolls an admin's preview user as an instructor" do
      %{section: section} = blueprint_fixture()
      admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)

      assert {:ok, %PreviewContext{preview_user: user}} =
               TemplatePreview.prepare_launch(section, admin)

      assert Sections.is_instructor?(user, section.slug)
    end

    test "reuses the author's preview user across launches" do
      %{author: author, section: section} = blueprint_fixture()

      assert {:ok, %PreviewContext{preview_user: %{id: user_id}}} =
               TemplatePreview.prepare_launch(section, author)

      assert {:ok, %PreviewContext{preview_user: %{id: ^user_id}}} =
               TemplatePreview.prepare_launch(section, author)
    end

    test "returns an error for unauthorized authors" do
      %{section: section} = blueprint_fixture()

      assert {:error, :unauthorized} = TemplatePreview.prepare_launch(section, insert(:author))
    end

    test "returns an error for archived template sections" do
      %{author: author, section: section} = blueprint_fixture()

      assert {:error, :section_unavailable} =
               TemplatePreview.prepare_launch(%{section | status: :archived}, author)
    end
  end

  defp blueprint_fixture do
    author = insert(:author)
    project = insert(:project, authors: [author])
    section = insert(:section, base_project: project, type: :blueprint, status: :active)

    %{author: author, section: section}
  end
end
