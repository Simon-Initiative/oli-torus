defmodule Oli.Authoring.Editing.ObjectiveEditorTest do
  use Oli.DataCase

  alias Oli.Authoring.Editing.{ActivityEditor, ObjectiveEditor, PageEditor}
  alias Oli.Publishing
  alias Oli.Publishing.AuthoringResolver
  alias Oli.Resources.Revision

  describe "objective editing" do
    setup do
      map =
        Seeder.base_project_with_resource2()
        |> Seeder.add_objective("sub objective 1", :subobjective12A)
        |> Seeder.add_objective("sub objective 2", :subobjective2B)
        |> Seeder.add_objective("sub objective 3", :subobjective3A)
        |> Seeder.add_objective_with_children("objective 1", [:subobjective12A], :objective1)
        |> Seeder.add_objective_with_children(
          "objective 2",
          [:subobjective12A, :subobjective2B],
          :objective2
        )
        |> Seeder.add_objective_with_children("objective 3", [:subobjective3A], :objective3)

      %{
        map: map,
        author: map.author,
        project: map.project,
        revision1: map.revision1
      }
    end

    test "delete/3 removes an objective", %{author: author, project: project} do
      {:ok, %{revision: parent}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Test Objective"},
          author,
          project
        )

      parent = AuthoringResolver.from_resource_id(project.slug, parent.resource_id)

      {:ok, _} =
        Oli.Authoring.Audited.delete_objective(
          Oli.TestHelpers.author_audit_context(),
          parent.slug,
          author,
          project
        )

      updated_parent = AuthoringResolver.from_resource_id(project.slug, parent.resource_id)

      assert updated_parent.deleted == true
    end

    test "delete/4 removes objectives from parent during deletion", %{
      author: author,
      project: project
    } do
      {:ok, %{revision: parent}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Test Objective"},
          author,
          project
        )

      {:ok, %{revision: child}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Sub Objective"},
          author,
          project,
          parent.slug
        )

      parent = AuthoringResolver.from_resource_id(project.slug, parent.resource_id)
      assert parent.children == [child.resource_id]

      {:ok, _} =
        Oli.Authoring.Audited.delete_objective(
          Oli.TestHelpers.author_audit_context(),
          child.slug,
          author,
          project,
          parent
        )

      updated_parent = AuthoringResolver.from_resource_id(project.slug, parent.resource_id)
      updated_child = AuthoringResolver.from_resource_id(project.slug, child.resource_id)

      assert updated_child.deleted == true
      refute Enum.any?(updated_parent.children, fn id -> id == updated_child.resource_id end)
    end

    test "add_new/3 can add an objetive", %{author: author, project: project} do
      {:ok, %{revision: revision}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Test Objective"},
          author,
          project
        )

      assert revision.title == "Test Objective"
    end

    test "add_new/4 can add an objetive to a parent objective", %{
      author: author,
      project: project
    } do
      {:ok, %{revision: parent}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Test Objective"},
          author,
          project
        )

      {:ok, %{revision: child}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Sub Objective"},
          author,
          project,
          parent.slug
        )

      parent = AuthoringResolver.from_resource_id(project.slug, parent.resource_id)
      assert parent.children == [child.resource_id]
    end

    test "edit/4 edits the title of an objective", %{author: author, project: project} do
      {:ok, %{revision: revision}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Test Objective"},
          author,
          project
        )

      {:ok, edited} =
        Oli.Authoring.Audited.edit_objective(
          Oli.TestHelpers.author_audit_context(),
          revision.slug,
          %{title: "Edited"},
          author,
          project
        )

      assert edited.title == "Edited"
      refute edited.id == revision.id
    end

    test "detach_objective/3 removes an objective from pages", %{
      author: author,
      project: project,
      revision1: revision
    } do
      {:ok, %{revision: objective}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Test Objective"},
          author,
          project
        )

      # attach it to a page and release the lock
      objectives = %{"attached" => [objective.resource_id]}
      PageEditor.acquire_lock(project.slug, revision.slug, author.email)

      {:ok, updated_revision} =
        Oli.Authoring.Audited.edit_page(
          author_audit_context(),
          project.slug,
          revision.slug,
          author.email,
          %{"objectives" => objectives}
        )

      PageEditor.release_lock(project.slug, revision.slug, author.email)

      Oli.Authoring.Audited.detach_objective(
        Oli.Auditing.Context.for_actor(author, source: :ui),
        objective.resource_id,
        project,
        author
      )

      updated_page =
        AuthoringResolver.from_resource_id(project.slug, updated_revision.resource_id)

      assert updated_page.objectives == %{"attached" => []}

      detached = assert_audited(:learning_objectives_changed, actor: author, source: :ui)
      assert detached.resource_id == revision.resource_id
      assert detached.changes["objectives"]["after"] == %{"attached" => []}
    end

    test "detach_objective/3 skips stale deleted page attachments", %{
      author: author,
      project: project,
      revision1: revision
    } do
      {:ok, %{revision: objective}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Test Objective"},
          author,
          project
        )

      objectives = %{"attached" => [objective.resource_id]}
      PageEditor.acquire_lock(project.slug, revision.slug, author.email)

      {:ok, _updated_revision} =
        Oli.Authoring.Audited.edit_page(
          author_audit_context(),
          project.slug,
          revision.slug,
          author.email,
          %{"objectives" => objectives}
        )

      PageEditor.release_lock(project.slug, revision.slug, author.email)

      PageEditor.acquire_lock(project.slug, revision.slug, author.email)

      assert {:ok, _} =
               Oli.Authoring.Audited.edit_page(
                 author_audit_context(),
                 project.slug,
                 revision.slug,
                 author.email,
                 %{deleted: true}
               )

      PageEditor.release_lock(project.slug, revision.slug, author.email)

      assert [] =
               Oli.Authoring.Audited.detach_objective(
                 Oli.TestHelpers.author_audit_context(),
                 objective.resource_id,
                 project,
                 author
               )

      publication = Publishing.project_working_publication(project.slug)
      assert [] = Publishing.retrieve_lock_info([revision.resource_id], publication.id)
    end

    test "detach_objective/3 does not remove when locked", %{
      author: author,
      project: project,
      revision1: revision
    } do
      {:ok, %{revision: objective}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Test Objective"},
          author,
          project
        )

      # attach it to a page and release the lock
      objectives = %{"attached" => [objective.resource_id]}

      PageEditor.acquire_lock(project.slug, revision.slug, author.email)

      {:ok, updated_revision} =
        Oli.Authoring.Audited.edit_page(
          author_audit_context(),
          project.slug,
          revision.slug,
          author.email,
          %{"objectives" => objectives}
        )

      Oli.Authoring.Audited.detach_objective(
        Oli.Auditing.Context.for_actor(author, source: :ui),
        objective.resource_id,
        project,
        author
      )

      updated_page =
        AuthoringResolver.from_resource_id(project.slug, updated_revision.resource_id)

      assert updated_page.objectives == %{"attached" => [objective.resource_id]}
    end

    test "detach_objective/3 removes an objective from an activity", %{
      author: author,
      project: project,
      revision1: revision
    } do
      {:ok, %{revision: objective}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Test Objective"},
          author,
          project
        )

      # attach it to a page and release the lock
      content = %{"stem" => "one"}

      {:ok, {%{slug: slug, resource_id: activity_id}, _}} =
        ActivityEditor.create(project.slug, "oli_multiple_choice", author, content, [])

      update = %{
        "content" => %{
          "version" => "0.1.0",
          "model" => [
            %{
              "type" => "activity-reference",
              "id" => "1",
              "activity_id" => Oli.Resources.get_resource_from_slug(slug).id
            }
          ]
        }
      }

      PageEditor.acquire_lock(project.slug, revision.slug, author.email)

      assert {:ok, _} =
               Oli.Authoring.Audited.edit_page(
                 author_audit_context(),
                 project.slug,
                 revision.slug,
                 author.email,
                 update
               )

      attachment = %{
        "objectives" => %{"1" => [objective.resource_id]},
        "content" => %{"authoring" => %{"parts" => [%{"id" => "1"}]}}
      }

      Oli.Authoring.Audited.edit_activity(
        Oli.TestHelpers.author_audit_context(),
        project.slug,
        revision.resource_id,
        activity_id,
        author.email,
        attachment
      )

      PageEditor.release_lock(project.slug, revision.slug, author.email)

      Oli.Authoring.Audited.detach_objective(
        Oli.Auditing.Context.for_actor(author, source: :ui),
        objective.resource_id,
        project,
        author
      )

      updated_activity = AuthoringResolver.from_resource_id(project.slug, activity_id)
      assert updated_activity.objectives == %{"1" => []}

      detached =
        assert_audited(:learning_objectives_changed,
          actor: author,
          source: :ui,
          resource_id: activity_id
        )

      assert detached.changes["objectives"]["after"] == [
               %{"part_id" => "1", "objective_ids" => []}
             ]
    end

    test "detach_objective/3 removes an objective from a banked activity", %{
      author: author,
      project: project
    } do
      {:ok, %{revision: objective}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Test Objective"},
          author,
          project
        )

      # attach it to a page and release the lock
      content = %{"stem" => "one"}

      {:ok, {%{slug: slug, resource_id: activity_id}, _}} =
        ActivityEditor.create(project.slug, "oli_multiple_choice", author, content, [], :banked)

      PageEditor.acquire_lock(project.slug, slug, author.email)

      attachment = %{
        "objectives" => %{"1" => [objective.resource_id]},
        "content" => %{"authoring" => %{"parts" => [%{"id" => "1"}]}}
      }

      Oli.Authoring.Audited.edit_activity(
        Oli.TestHelpers.author_audit_context(),
        project.slug,
        activity_id,
        activity_id,
        author.email,
        attachment
      )

      PageEditor.release_lock(project.slug, slug, author.email)

      Oli.Authoring.Audited.detach_objective(
        Oli.Auditing.Context.for_actor(author, source: :ui),
        objective.resource_id,
        project,
        author
      )

      updated_activity = AuthoringResolver.from_resource_id(project.slug, activity_id)
      assert updated_activity.objectives == %{"1" => []}
    end

    test "detach_objective/3 does not remove an objective from a locked banked activity", %{
      author: author,
      project: project
    } do
      {:ok, %{revision: objective}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Test Objective"},
          author,
          project
        )

      # attach it to a page and release the lock
      content = %{"stem" => "one"}

      {:ok, {%{slug: slug, resource_id: activity_id}, _}} =
        ActivityEditor.create(project.slug, "oli_multiple_choice", author, content, [], :banked)

      PageEditor.acquire_lock(project.slug, slug, author.email)

      attachment = %{
        "objectives" => %{"1" => [objective.resource_id]},
        "content" => %{"authoring" => %{"parts" => [%{"id" => "1"}]}}
      }

      Oli.Authoring.Audited.edit_activity(
        Oli.TestHelpers.author_audit_context(),
        project.slug,
        activity_id,
        activity_id,
        author.email,
        attachment
      )

      Oli.Authoring.Audited.detach_objective(
        Oli.Auditing.Context.for_actor(author, source: :ui),
        objective.resource_id,
        project,
        author
      )

      updated_activity = AuthoringResolver.from_resource_id(project.slug, activity_id)
      refute updated_activity.objectives == %{"1" => []}
    end

    test "detach_objective/3 does not remove an objective from an activity that is locked", %{
      author: author,
      project: project,
      revision1: revision
    } do
      {:ok, %{revision: objective}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Test Objective"},
          author,
          project
        )

      # attach it to a page and release the lock
      content = %{"stem" => "one"}

      {:ok, {%{slug: slug, resource_id: activity_id}, _}} =
        ActivityEditor.create(project.slug, "oli_multiple_choice", author, content, [])

      update = %{
        "content" => %{
          "version" => "0.1.0",
          "model" => [
            %{
              "type" => "activity-reference",
              "id" => "1",
              "activity_id" => Oli.Resources.get_resource_from_slug(slug).id
            }
          ]
        }
      }

      PageEditor.acquire_lock(project.slug, revision.slug, author.email)

      assert {:ok, _} =
               Oli.Authoring.Audited.edit_page(
                 author_audit_context(),
                 project.slug,
                 revision.slug,
                 author.email,
                 update
               )

      attachment = %{
        "objectives" => %{"1" => [objective.slug]},
        "content" => %{"authoring" => %{"parts" => [%{"id" => "1"}]}}
      }

      Oli.Authoring.Audited.edit_activity(
        Oli.TestHelpers.author_audit_context(),
        project.slug,
        revision.resource_id,
        activity_id,
        author.email,
        attachment
      )

      Oli.Authoring.Audited.detach_objective(
        Oli.Auditing.Context.for_actor(author, source: :ui),
        objective.resource_id,
        project,
        author
      )

      updated_activity = AuthoringResolver.from_resource_id(project.slug, activity_id)
      refute updated_activity.objectives == %{"1" => []}
    end

    test "add_new_parent_for_sub_objective/4", %{
      project: project,
      author: author,
      map: %{
        objective1: %{revision: %Revision{slug: objective1_slug, children: objective1_children}},
        subobjective3A: %{
          revision: %Revision{resource_id: subobjective3A_resource_id, slug: subobjective3A_slug}
        }
      }
    } do
      assert length(objective1_children) == 1
      refute Enum.member?(objective1_children, subobjective3A_resource_id)

      {:ok, %Revision{slug: slug, children: children}} =
        Oli.Authoring.Audited.link_sub_objective(
          Oli.TestHelpers.author_audit_context(),
          subobjective3A_slug,
          objective1_slug,
          project.slug,
          author
        )

      assert slug == objective1_slug
      assert length(children) == 2
      assert Enum.member?(children, subobjective3A_resource_id)
    end

    test "remove_sub_objective_from_parent/4", %{
      project: project,
      author: author,
      map: %{
        objective1: %{
          revision: %Revision{slug: objective1_slug, children: objective1_children} = objective1
        },
        objective2: %{revision: %Revision{children: objective2_children}},
        subobjective12A: %{
          revision: %Revision{
            resource_id: subobjective12A_resource_id,
            slug: subobjective12A_slug
          }
        }
      }
    } do
      assert length(objective1_children) == 1
      assert Enum.member?(objective1_children, subobjective12A_resource_id)

      {:ok, %Revision{slug: slug, children: children}} =
        Oli.Authoring.Audited.unlink_sub_objective(
          Oli.TestHelpers.author_audit_context(),
          subobjective12A_slug,
          author,
          project,
          objective1
        )

      assert slug == objective1_slug
      assert length(children) == 0
      refute Enum.member?(children, subobjective12A_resource_id)
      assert Enum.member?(objective2_children, subobjective12A_resource_id)

      updated_sub_objective =
        AuthoringResolver.from_revision_slug(project.slug, subobjective12A_slug)

      refute updated_sub_objective.deleted
    end

    test "remove_sub_objective_from_parent/4 rejects a mismatched parent", %{
      project: project,
      author: author,
      map: %{
        objective1: %{revision: %Revision{slug: objective1_slug}},
        subobjective3A: %{
          revision: %Revision{slug: subobjective3A_slug, resource_id: subobjective3A_resource_id}
        }
      }
    } do
      assert {:error, :not_associated} =
               Oli.Authoring.Audited.unlink_sub_objective(
                 Oli.TestHelpers.author_audit_context(),
                 subobjective3A_slug,
                 author,
                 project,
                 objective1_slug
               )

      unchanged = AuthoringResolver.from_resource_id(project.slug, subobjective3A_resource_id)
      refute unchanged.deleted
    end

    test "remove_sub_objective_from_parent/4 rejects a repeated detach", %{
      project: project,
      author: author,
      map: %{
        objective1: %{revision: %Revision{slug: objective1_slug}},
        subobjective12A: %{revision: %Revision{slug: subobjective12A_slug}}
      }
    } do
      assert {:ok, _parent} =
               Oli.Authoring.Audited.unlink_sub_objective(
                 Oli.TestHelpers.author_audit_context(),
                 subobjective12A_slug,
                 author,
                 project,
                 objective1_slug
               )

      assert {:error, :not_associated} =
               Oli.Authoring.Audited.unlink_sub_objective(
                 Oli.TestHelpers.author_audit_context(),
                 subobjective12A_slug,
                 author,
                 project,
                 objective1_slug
               )
    end

    test "unlink rejects the final association without changing either revision", %{
      project: project,
      author: author
    } do
      {:ok, %{revision: parent}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Parent"},
          author,
          project
        )

      {:ok, %{revision: child}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Child"},
          author,
          project,
          parent.slug
        )

      assert {:error, :last_association} =
               Oli.Authoring.Audited.unlink_sub_objective(
                 Oli.TestHelpers.author_audit_context(),
                 child.slug,
                 author,
                 project,
                 parent.slug
               )

      assert AuthoringResolver.from_resource_id(project.slug, child.resource_id).id == child.id

      assert child.resource_id in AuthoringResolver.from_resource_id(
               project.slug,
               parent.resource_id
             ).children
    end

    test "delete_sub_objective/4 removes an untagged final association atomically", %{
      author: author,
      project: project
    } do
      {:ok, %{revision: parent}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Parent"},
          author,
          project
        )

      {:ok, %{revision: child}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Child"},
          author,
          project,
          parent.slug
        )

      assert {:ok, _} =
               ObjectiveEditor.sub_objective_delete_eligibility(child.slug, project, parent.slug)

      handler_id = {__MODULE__, :deletion_locks, make_ref()}

      :ok =
        :telemetry.attach(
          handler_id,
          [:oli, :repo, :query],
          fn _event, _measurements, metadata, owner ->
            case self() == owner and String.contains?(metadata.query, "FOR UPDATE") do
              true -> send(owner, {:deletion_lock_query, metadata.params})
              false -> :ok
            end
          end,
          self()
        )

      result =
        try do
          Oli.Authoring.Audited.delete_sub_objective(
            Oli.TestHelpers.author_audit_context(),
            child.slug,
            author,
            project,
            parent.slug
          )
        after
          :telemetry.detach(handler_id)
        end

      assert {:ok, deleted} = result

      # The audited command locks the same two mappings by ID to read the before-state
      assert_receive {:deletion_lock_query, audit_params}
      assert audit_params == [project.id, [child.resource_id, parent.resource_id]]
      assert_receive {:deletion_lock_query, params}
      assert [child.slug, parent.slug] in params
      refute_receive {:deletion_lock_query, _params}

      assert deleted.deleted
      assert AuthoringResolver.from_resource_id(project.slug, parent.resource_id).children == []

      refute Enum.any?(
               ObjectiveEditor.fetch_objective_mappings(project),
               &(&1.resource_id == child.resource_id)
             )

      assert {:error, :not_found} =
               Oli.Authoring.Audited.delete_sub_objective(
                 Oli.TestHelpers.author_audit_context(),
                 child.slug,
                 author,
                 project,
                 parent.slug
               )

      assert {:error, :not_found} =
               Oli.Authoring.Audited.link_sub_objective(
                 Oli.TestHelpers.author_audit_context(),
                 child.slug,
                 parent.slug,
                 project.slug,
                 author
               )
    end

    test "delete_sub_objective/4 rejects shared children", %{
      author: author,
      project: project,
      map: %{
        objective1: %{revision: parent},
        subobjective12A: %{revision: child}
      }
    } do
      assert {:error, :associated} =
               Oli.Authoring.Audited.delete_sub_objective(
                 Oli.TestHelpers.author_audit_context(),
                 child.slug,
                 author,
                 project,
                 parent.slug
               )

      refute AuthoringResolver.from_resource_id(project.slug, child.resource_id).deleted

      assert child.resource_id in AuthoringResolver.from_resource_id(
               project.slug,
               parent.resource_id
             ).children
    end

    test "delete_sub_objective/4 rejects activity-tagged children and preserves their final association",
         %{
           author: author,
           project: project
         } do
      {:ok, %{revision: parent}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Parent"},
          author,
          project
        )

      {:ok, %{revision: child}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Child"},
          author,
          project,
          parent.slug
        )

      {:ok, {%{resource_id: activity_id}, _}} =
        ActivityEditor.create(
          project.slug,
          "oli_multiple_choice",
          author,
          %{"stem" => "one"},
          [],
          :banked
        )

      activity = AuthoringResolver.from_resource_id(project.slug, activity_id)

      assert {:ok, tagged_activity} =
               Oli.Authoring.Audited.edit_objective(
                 Oli.TestHelpers.author_audit_context(),
                 activity.slug,
                 %{objectives: %{"part" => [child.resource_id]}},
                 author,
                 project
               )

      assert {:error, :tagged} =
               ObjectiveEditor.sub_objective_delete_eligibility(child.slug, project, parent.slug)

      assert {:error, :tagged} =
               Oli.Authoring.Audited.delete_sub_objective(
                 Oli.TestHelpers.author_audit_context(),
                 child.slug,
                 author,
                 project,
                 parent.slug
               )

      refute AuthoringResolver.from_resource_id(project.slug, child.resource_id).deleted

      assert child.resource_id in AuthoringResolver.from_resource_id(
               project.slug,
               parent.resource_id
             ).children

      assert AuthoringResolver.from_resource_id(project.slug, activity_id).objectives ==
               tagged_activity.objectives
    end

    test "shared unlink preserves child revision and course tags", %{
      author: author,
      project: project,
      map: %{
        objective1: %{revision: parent},
        subobjective12A: %{revision: child}
      }
    } do
      assert {:ok, tagged_child} =
               Oli.Authoring.Audited.edit_objective(
                 Oli.TestHelpers.author_audit_context(),
                 child.slug,
                 %{tags: [1, 2]},
                 author,
                 project
               )

      assert {:ok, _} =
               Oli.Authoring.Audited.unlink_sub_objective(
                 Oli.TestHelpers.author_audit_context(),
                 tagged_child.slug,
                 author,
                 project,
                 parent.slug
               )

      assert AuthoringResolver.from_resource_id(project.slug, child.resource_id).id ==
               tagged_child.id

      assert AuthoringResolver.from_resource_id(project.slug, child.resource_id).tags == [1, 2]
    end

    test "detach_objective/3 preserves tags when removing an objective from a banked activity", %{
      author: author,
      project: project
    } do
      # Create an objective
      {:ok, %{revision: objective}} =
        Oli.Authoring.Audited.create_objective(
          Oli.TestHelpers.author_audit_context(),
          %{title: "Test Objective"},
          author,
          project
        )

      # Create a banked activity with tags
      content = %{"stem" => "one"}
      tags = [1, 2, 3]

      {:ok, {%{slug: slug, resource_id: activity_id}, _}} =
        ActivityEditor.create(
          project.slug,
          "oli_multiple_choice",
          author,
          content,
          [],
          :banked,
          nil,
          %{},
          tags
        )

      # Verify the activity has tags
      initial_activity = AuthoringResolver.from_resource_id(project.slug, activity_id)
      assert initial_activity.tags == tags

      # Attach the objective to the activity
      PageEditor.acquire_lock(project.slug, slug, author.email)

      attachment = %{
        "objectives" => %{"1" => [objective.resource_id]},
        "content" => %{"authoring" => %{"parts" => [%{"id" => "1"}]}}
      }

      Oli.Authoring.Audited.edit_activity(
        Oli.TestHelpers.author_audit_context(),
        project.slug,
        activity_id,
        activity_id,
        author.email,
        attachment
      )

      PageEditor.release_lock(project.slug, slug, author.email)

      # Verify objective was attached
      activity_with_objective = AuthoringResolver.from_resource_id(project.slug, activity_id)
      assert activity_with_objective.objectives == %{"1" => [objective.resource_id]}
      assert activity_with_objective.tags == tags

      # Detach the objective
      Oli.Authoring.Audited.detach_objective(
        Oli.Auditing.Context.for_actor(author, source: :ui),
        objective.resource_id,
        project,
        author
      )

      # Verify objective was removed but tags were preserved
      updated_activity = AuthoringResolver.from_resource_id(project.slug, activity_id)
      assert updated_activity.objectives == %{"1" => []}
      assert updated_activity.tags == tags
    end
  end
end
