defmodule Oli.Resources.Collaboration.AuditedTest do
  use Oli.DataCase

  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Auditing.Context
  alias Oli.Delivery.Sections
  alias Oli.Resources.Collaboration
  alias Oli.Resources.Collaboration.{Audited, Post}
  alias Oli.Delivery.Sections.SectionsProjectsPublications
  alias Oli.Resources.ResourceType

  setup do
    project = insert(:project)
    publication = insert(:publication, project: project)
    section = insert(:section, base_project: project)

    insert(:section_project_publication,
      section: section,
      project: project,
      publication: publication
    )

    resource = publish(section, project, publication, ResourceType.id_for_page())

    instructor = insert(:user)
    student = insert(:user)

    {:ok, _} =
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

    {:ok, _} = Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

    %{
      section: section,
      resource: resource,
      instructor: instructor,
      student: student,
      context: Context.for_actor(instructor, source: :ui)
    }
  end

  describe "delete_post/4" do
    setup %{section: section, resource: resource, student: student} do
      root = insert(:post, section: section, resource: resource, user: student)
      reply = insert(:post, section: section, resource: resource, thread_root: root)

      nested =
        insert(:post,
          section: section,
          resource: resource,
          thread_root: root,
          parent_post: reply
        )

      other = insert(:post, section: section, resource: resource)

      %{root: root, reply: reply, nested: nested, other: other}
    end

    test "deletes a thread with its replies and records one event", %{
      section: section,
      resource: resource,
      context: context,
      instructor: instructor,
      student: student,
      root: root,
      reply: reply,
      nested: nested,
      other: other
    } do
      assert {:ok, 3} = Audited.delete_post(context, section, root.id)

      for post <- [root, reply, nested], do: assert(status(post) == :deleted)
      assert status(other) == :approved

      event =
        assert_audited(:thread_deleted,
          section_id: section.id,
          resource_id: resource.id,
          entity_id: "#{root.id}",
          affected_user_id: student.id,
          actor: instructor,
          source: :ui
        )

      assert event.details == %{
               "post_kind" => "note",
               "cascade_count" => 2,
               "reply_ids" => [reply.id, nested.id]
             }

      assert audit_events(:post_deleted, section_id: section.id) == []
    end

    test "deletes a reply with its own replies as a post", %{
      section: section,
      context: context,
      root: root,
      reply: reply,
      nested: nested
    } do
      assert {:ok, 2} = Audited.delete_post(context, section, reply.id)

      assert status(root) == :approved
      assert status(nested) == :deleted

      event = assert_audited(:post_deleted, entity_id: "#{reply.id}")

      assert event.details == %{
               "post_kind" => "note",
               "cascade_count" => 1,
               "reply_ids" => [nested.id]
             }
    end

    test "a self-deletion names the author as actor and affected user", %{
      section: section,
      student: student,
      root: root
    } do
      context = Context.for_actor(student, source: :api)

      assert {:ok, _count} = Audited.delete_post(context, section, root.id)

      assert_audited(:thread_deleted,
        affected_user_id: student.id,
        actor: student,
        source: :api
      )
    end

    test "a rejection records the moderation decision", %{
      section: section,
      context: context,
      other: other
    } do
      assert {:ok, 1} = Audited.delete_post(context, section, other.id, moderation: :rejected)

      event = assert_audited(:thread_deleted, entity_id: "#{other.id}")

      assert event.details == %{
               "post_kind" => "note",
               "cascade_count" => 0,
               "reply_ids" => [],
               "moderation" => "rejected"
             }
    end

    test "a single-post deletion leaves the replies and records a post deletion", %{
      section: section,
      student: student,
      root: root,
      reply: reply
    } do
      context = Context.for_actor(student, source: :ui)

      assert {:ok, 1} =
               Audited.delete_post(context, section, root.id, cascade: false, authorize: student)

      assert status(root) == :deleted
      assert status(reply) == :approved

      event = assert_audited(:post_deleted, entity_id: "#{root.id}")
      assert event.details == %{"post_kind" => "note", "cascade_count" => 0, "reply_ids" => []}
    end

    test "a single-post deletion lets an instructor of the section delete", %{
      section: section,
      context: context,
      instructor: instructor,
      other: other
    } do
      assert {:ok, 1} =
               Audited.delete_post(context, section, other.id,
                 cascade: false,
                 authorize: instructor
               )

      assert_audited(:post_deleted, entity_id: "#{other.id}", actor: instructor)
    end

    test "a single-post deletion by another learner is unauthorized", %{
      section: section,
      other: other
    } do
      intruder = insert(:user)
      context = Context.for_actor(intruder, source: :ui)

      assert {:error, :unauthorized} =
               capture_log_result(fn ->
                 Audited.delete_post(context, section, other.id,
                   cascade: false,
                   authorize: intruder
                 )
               end)

      assert status(other) == :approved
      assert audit_events(:post_deleted, section_id: section.id) == []
    end

    test "a post of another section is not found", %{context: context, root: root} do
      other_section = insert(:section)

      assert {:error, :not_found} = Audited.delete_post(context, other_section, root.id)
      assert status(root) == :approved
      assert audit_events(:thread_deleted, entity_id: "#{root.id}") == []
    end

    test "a reply of another section linked to the thread is left intact", %{
      section: section,
      context: context,
      root: root,
      reply: reply,
      nested: nested
    } do
      foreign = insert(:post, section: insert(:section), thread_root: root, parent_post: root)

      assert {:ok, 3} = Audited.delete_post(context, section, root.id)
      assert status(foreign) == :approved

      event = assert_audited(:thread_deleted, entity_id: "#{root.id}")
      assert event.details["reply_ids"] == [reply.id, nested.id]
    end

    test "a post already deleted records nothing", %{
      section: section,
      context: context,
      other: other
    } do
      delete_post_fixture(other)

      assert {:ok, 0} = Audited.delete_post(context, section, other.id)
      assert audit_events(:thread_deleted, entity_id: "#{other.id}") == []
    end

    test "replies already deleted are not counted", %{
      section: section,
      context: context,
      root: root,
      reply: reply,
      nested: nested
    } do
      delete_post_fixture(nested)

      assert {:ok, 2} = Audited.delete_post(context, section, root.id)

      event = assert_audited(:thread_deleted, entity_id: "#{root.id}")

      assert event.details == %{
               "post_kind" => "note",
               "cascade_count" => 1,
               "reply_ids" => [reply.id]
             }
    end

    test "a thread with more than 1,000 replies records the first 1,000 IDs", %{
      section: section,
      resource: resource,
      context: context,
      other: other
    } do
      now = DateTime.utc_now(:second)

      rows =
        for _ <- 1..1_001 do
          %{
            status: :approved,
            section_id: section.id,
            resource_id: resource.id,
            thread_root_id: other.id,
            parent_post_id: other.id,
            content: %Oli.Resources.Collaboration.PostContent{message: "Reply"},
            inserted_at: now,
            updated_at: now
          }
        end

      {1_001, replies} = Repo.insert_all(Post, rows, returning: [:id])

      assert {:ok, 1_002} = Audited.delete_post(context, section, other.id)

      event = assert_audited(:thread_deleted, entity_id: "#{other.id}")
      assert event.details["cascade_count"] == 1_001
      assert event.details["reply_ids_truncated"] == true

      assert event.details["reply_ids"] ==
               replies |> Enum.map(& &1.id) |> Enum.sort() |> Enum.take(1_000)
    end

    test "nothing is deleted when the event cannot be recorded", %{
      section: section,
      context: context,
      root: root,
      reply: reply
    } do
      reject_audit_inserts()

      assert {:error, %Oli.Auditing.Error{code: :insert_failed}} =
               capture_log_result(fn -> Audited.delete_post(context, section, root.id) end)

      assert status(root) == :approved
      assert status(reply) == :approved
    end

    test "nothing is deleted with an invalid context", %{
      section: section,
      context: context,
      root: root
    } do
      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.delete_post(invalid_audit_context(context), section, root.id)

      assert status(root) == :approved
    end

    test "invalid options are rejected", %{section: section, context: context, root: root} do
      assert {:error, :invalid_request} =
               Audited.delete_post(context, section, root.id, moderation: :approved)

      assert {:error, :invalid_request} =
               Audited.delete_post(context, section, "#{root.id}")
    end

    test "inside a transaction it returns nested_transaction", %{
      section: section,
      context: context,
      root: root
    } do
      assert {:ok, {:error, :nested_transaction}} =
               Repo.transaction(fn -> Audited.delete_post(context, section, root.id) end)
    end
  end

  describe "post_kind" do
    setup %{section: section} do
      %SectionsProjectsPublications{project: project, publication: publication} =
        Repo.get_by!(SectionsProjectsPublications, section_id: section.id)
        |> Repo.preload([:project, :publication])

      %{
        root_resource: publish(section, project, publication, ResourceType.id_for_container()),
        activity_resource: publish(section, project, publication, ResourceType.id_for_activity())
      }
    end

    test "is note for a post on a page and discussion for any other post", %{
      section: section,
      resource: page,
      root_resource: root_resource,
      activity_resource: activity_resource,
      context: context
    } do
      discussion = insert(:post, section: section, resource: root_resource, status: :submitted)
      note = insert(:post, section: section, resource: page, status: :submitted)
      directed = insert(:post, section: section, resource: activity_resource)

      assert {:ok, _} = Audited.moderate_post(context, section, discussion.id, :approved)
      assert {:ok, _} = Audited.moderate_post(context, section, note.id, :approved)
      assert {:ok, 1} = Audited.delete_post(context, section, discussion.id)
      assert {:ok, 1} = Audited.delete_post(context, section, note.id, cascade: false)

      assert assert_audited(:post_moderated, entity_id: "#{discussion.id}").details ==
               %{"post_kind" => "discussion"}

      assert assert_audited(:post_moderated, entity_id: "#{note.id}").details ==
               %{"post_kind" => "note"}

      assert assert_audited(:thread_deleted, entity_id: "#{discussion.id}").details[
               "post_kind"
             ] == "discussion"

      assert assert_audited(:post_deleted, entity_id: "#{note.id}").details["post_kind"] ==
               "note"

      assert {:ok, 1} = Audited.delete_post(context, section, directed.id)

      assert assert_audited(:thread_deleted, entity_id: "#{directed.id}").details["post_kind"] ==
               "discussion"
    end
  end

  describe "moderate_post/4" do
    setup %{section: section, resource: resource, student: student} do
      %{
        post:
          insert(:post, section: section, resource: resource, user: student, status: :submitted)
      }
    end

    test "approves a submitted post and records the status change", %{
      section: section,
      resource: resource,
      context: context,
      instructor: instructor,
      student: student,
      post: post
    } do
      assert {:ok, %Post{status: :approved}} =
               Audited.moderate_post(context, section, post.id, :approved)

      assert status(post) == :approved

      event =
        assert_audited(:post_moderated,
          section_id: section.id,
          resource_id: resource.id,
          entity_id: "#{post.id}",
          affected_user_id: student.id,
          actor: instructor,
          source: :ui
        )

      assert event.changes == %{
               "status" => %{"operation" => "set", "before" => "submitted", "after" => "approved"}
             }
    end

    test "archives and unarchives a post", %{section: section, context: context, post: post} do
      assert {:ok, _} = Audited.moderate_post(context, section, post.id, :approved)

      assert {:ok, %Post{status: :archived}} =
               Audited.moderate_post(context, section, post.id, :archived)

      assert {:ok, %Post{status: :approved}} =
               Audited.moderate_post(context, section, post.id, :approved)

      statuses =
        :post_moderated
        |> audit_events(entity_id: "#{post.id}")
        |> Enum.map(& &1.changes["status"]["after"])

      assert statuses == ["approved", "archived", "approved"]
    end

    test "an unchanged status records nothing", %{section: section, context: context} do
      post = insert(:post, section: section, status: :approved)

      assert {:ok, %Post{status: :approved}} =
               Audited.moderate_post(context, section, post.id, :approved)

      assert audit_events(:post_moderated, entity_id: "#{post.id}") == []
    end

    test "a deleted post is not found", %{section: section, context: context, post: post} do
      delete_post_fixture(post)

      assert {:error, :not_found} = Audited.moderate_post(context, section, post.id, :approved)
      assert status(post) == :deleted
    end

    test "a post of another section is not found", %{context: context, post: post} do
      assert {:error, :not_found} =
               Audited.moderate_post(context, insert(:section), post.id, :approved)

      assert status(post) == :submitted
    end

    test "other statuses are rejected", %{section: section, context: context, post: post} do
      for status <- [:deleted, :submitted, "approved"] do
        assert {:error, :invalid_request} =
                 Audited.moderate_post(context, section, post.id, status)
      end
    end

    test "nothing changes when the event cannot be recorded", %{
      section: section,
      context: context,
      post: post
    } do
      reject_audit_inserts()

      assert {:error, %Oli.Auditing.Error{code: :insert_failed}} =
               capture_log_result(fn ->
                 Audited.moderate_post(context, section, post.id, :approved)
               end)

      assert status(post) == :submitted
    end

    test "nothing changes with an invalid context", %{
      section: section,
      context: context,
      post: post
    } do
      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.moderate_post(invalid_audit_context(context), section, post.id, :approved)

      assert status(post) == :submitted
    end
  end

  defp status(%Post{id: id}), do: Collaboration.get_post_by(%{id: id}).status

  defp capture_log_result(fun) do
    {result, _log} = ExUnit.CaptureLog.with_log(fun)
    result
  end

  # A resource of `type_id` published in `publication` and placed in `section`
  defp publish(section, project, publication, type_id) do
    resource = insert(:resource)
    revision = insert(:revision, resource: resource, resource_type_id: type_id)
    insert(:published_resource, publication: publication, resource: resource, revision: revision)
    insert(:section_resource, section: section, project: project, resource_id: resource.id)
    resource
  end
end
