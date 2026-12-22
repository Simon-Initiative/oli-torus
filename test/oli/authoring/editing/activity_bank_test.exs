defmodule Oli.Authoring.Editing.ActivityBankTest do
  use Oli.DataCase

  import Oli.Factory

  alias Oli.Activities.Realizer.Logic
  alias Oli.Activities.Realizer.Query.Paging
  alias Oli.Authoring.Course.Project
  alias Oli.Authoring.Editing.ResourceEditor
  alias Oli.Authoring.Editing.ActivityBank
  alias Oli.Repo
  alias Oli.Resources.ResourceType
  alias Oli.Seeder

  describe "create/3" do
    setup [:project_with_metadata]

    test "creates a banked activity and resolves objective and tag titles", %{
      author: author,
      objective: objective,
      project: project,
      tag: tag
    } do
      assert {:ok, {revision, _content}} =
               ActivityBank.create(project.slug, author, %{
                 type: "oli_multiple_choice",
                 title: "Created from titles",
                 objectives: [objective.title],
                 tags: [tag.title],
                 content: activity_content()
               })

      assert revision.scope == :banked
      assert revision.tags == [tag.resource_id]
      assert Map.get(revision.objectives, "1") == [objective.resource_id]
      assert Map.get(revision.objectives, "2") == [objective.resource_id]
    end

    test "rejects unauthorized authors before creating activity", %{
      project: project
    } do
      unauthorized_author =
        author_fixture(%{
          email: "unauthorized#{System.unique_integer([:positive])}@test.com",
          system_role_id: Oli.Accounts.SystemRole.role_id().author
        })

      assert {:error, {:not_authorized}} =
               ActivityBank.create(project.slug, unauthorized_author, %{
                 type: "oli_multiple_choice",
                 title: "Unauthorized activity",
                 content: activity_content()
               })
    end

    test "accepts numeric objective and tag ids scoped to the project", %{
      author: author,
      objective: objective,
      project: project,
      tag: tag
    } do
      assert {:ok, {revision, _content}} =
               ActivityBank.create(project.slug, author, %{
                 type: "oli_multiple_choice",
                 title: "Created from ids",
                 objectives: [objective.resource_id],
                 tags: [tag.resource_id],
                 content: activity_content()
               })

      assert revision.tags == [tag.resource_id]
      assert Map.get(revision.objectives, "1") == [objective.resource_id]
      assert Map.get(revision.objectives, "2") == [objective.resource_id]
    end

    test "rejects numeric objective and tag ids outside the project", %{
      author: author,
      project: project
    } do
      {:ok, other} = project_with_metadata(%{})
      objective_error = "Objective resource '#{other.objective.resource_id}' not found in project"
      tag_error = "Tag resource '#{other.tag.resource_id}' not found in project"

      assert {:error, ^objective_error} =
               ActivityBank.create(project.slug, author, %{
                 type: "oli_multiple_choice",
                 title: "Cross-project objective",
                 objectives: [other.objective.resource_id],
                 content: activity_content()
               })

      assert {:error, ^tag_error} =
               ActivityBank.create(project.slug, author, %{
                 type: "oli_multiple_choice",
                 title: "Cross-project tag",
                 tags: [other.tag.resource_id],
                 content: activity_content()
               })
    end

    test "rejects numeric ids with the wrong resource type", %{
      author: author,
      project: project,
      tag: tag
    } do
      expected_error =
        "Objective resource '#{tag.resource_id}' does not have the expected resource type"

      assert {:error, ^expected_error} =
               ActivityBank.create(project.slug, author, %{
                 type: "oli_multiple_choice",
                 title: "Wrong type objective",
                 objectives: [tag.resource_id],
                 content: activity_content()
               })
    end

    test "rejects objective map ids outside the project", %{
      author: author,
      project: project
    } do
      {:ok, other} = project_with_metadata(%{})
      expected_error = "Objective resource '#{other.objective.resource_id}' not found in project"

      assert {:error, ^expected_error} =
               ActivityBank.create(project.slug, author, %{
                 type: "oli_multiple_choice",
                 title: "Cross-project objective map",
                 objective_map: %{"1" => [other.objective.resource_id]},
                 content: activity_content()
               })
    end
  end

  describe "create_bulk/3" do
    setup [:project_with_metadata]

    test "creates banked activities and resolves metadata titles for each item", %{
      author: author,
      objective: objective,
      project: project,
      tag: tag
    } do
      assert {:ok, [%{activity: revision}]} =
               ActivityBank.create_bulk(project.slug, author, [
                 %{
                   activityTypeSlug: "oli_multiple_choice",
                   title: "Bulk created from titles",
                   objectives: [objective.title],
                   tags: [tag.title],
                   content: activity_content()
                 }
               ])

      assert revision.scope == :banked
      assert revision.tags == [tag.resource_id]
      assert Map.get(revision.objectives, "1") == [objective.resource_id]
      assert Map.get(revision.objectives, "2") == [objective.resource_id]
    end

    test "preserves explicit objective maps for each item", %{
      author: author,
      objective: objective,
      project: project
    } do
      assert {:ok, [%{activity: revision}]} =
               ActivityBank.create_bulk(project.slug, author, [
                 %{
                   activityTypeSlug: "oli_multiple_choice",
                   title: "Bulk created with objective map",
                   objective_map: %{"1" => [objective.resource_id]},
                   content: activity_content()
                 }
               ])

      assert revision.scope == :banked
      assert revision.objectives == %{"1" => [objective.resource_id]}
    end

    test "rejects objective map ids outside the project", %{
      author: author,
      project: project
    } do
      {:ok, other} = project_with_metadata(%{})
      expected_error = "Objective resource '#{other.objective.resource_id}' not found in project"

      assert {:error, ^expected_error} =
               ActivityBank.create_bulk(project.slug, author, [
                 %{
                   activityTypeSlug: "oli_multiple_choice",
                   title: "Bulk cross-project objective map",
                   objective_map: %{"1" => [other.objective.resource_id]},
                   content: activity_content()
                 }
               ])
    end

    test "rejects unauthorized authors before bulk creation", %{
      project: project
    } do
      unauthorized_author =
        author_fixture(%{
          email: "unauthorized#{System.unique_integer([:positive])}@test.com",
          system_role_id: Oli.Accounts.SystemRole.role_id().author
        })

      assert {:error, {:not_authorized}} =
               ActivityBank.create_bulk(project.slug, unauthorized_author, [
                 %{
                   activityTypeSlug: "oli_multiple_choice",
                   title: "Unauthorized bulk activity",
                   content: activity_content()
                 }
               ])
    end
  end

  describe "mutations" do
    setup [:project_with_metadata]

    test "rejects unauthorized authors before update and delete", %{
      author: author,
      project: project
    } do
      unauthorized_author =
        author_fixture(%{
          email: "unauthorized#{System.unique_integer([:positive])}@test.com",
          system_role_id: Oli.Accounts.SystemRole.role_id().author
        })

      assert {:ok, {revision, _content}} =
               ActivityBank.create(project.slug, author, %{
                 type: "oli_multiple_choice",
                 title: "Authorized activity",
                 content: activity_content()
               })

      assert {:error, {:not_authorized}} =
               ActivityBank.update(
                 Oli.TestHelpers.author_audit_context(),
                 project.slug,
                 unauthorized_author,
                 revision.resource_id,
                 %{
                   "title" => "Unauthorized update"
                 }
               )

      assert {:error, {:not_authorized}} =
               ActivityBank.delete(
                 Oli.TestHelpers.author_audit_context(),
                 project.slug,
                 unauthorized_author,
                 revision.resource_id
               )

      assert {:error, {:not_authorized}} =
               ActivityBank.delete_bulk(
                 Oli.TestHelpers.author_audit_context(),
                 project.slug,
                 unauthorized_author,
                 [revision.resource_id]
               )
    end

    test "rejects non-banked resources before update and delete", %{
      author: author,
      project: project,
      publication: publication,
      tag: tag
    } do
      %{revision: embedded_revision} =
        Seeder.create_activity(
          %{
            scope: :embedded,
            title: "Embedded activity",
            content: %{model: activity_content()}
          },
          publication,
          project,
          author
        )

      expected_scope_error =
        "Activity resource '#{embedded_revision.resource_id}' is not banked"

      assert {:error, ^expected_scope_error} =
               ActivityBank.update(
                 Oli.TestHelpers.author_audit_context(),
                 project.slug,
                 author,
                 embedded_revision.resource_id,
                 %{
                   "title" => "Updated embedded"
                 }
               )

      assert {:error, ^expected_scope_error} =
               ActivityBank.delete(
                 Oli.TestHelpers.author_audit_context(),
                 project.slug,
                 author,
                 embedded_revision.resource_id
               )

      assert {:error, ^expected_scope_error} =
               ActivityBank.delete_bulk(
                 Oli.TestHelpers.author_audit_context(),
                 project.slug,
                 author,
                 [embedded_revision.resource_id]
               )

      expected_type_error =
        "Activity resource '#{tag.resource_id}' does not have the expected resource type"

      assert {:error, ^expected_type_error} =
               ActivityBank.update(
                 Oli.TestHelpers.author_audit_context(),
                 project.slug,
                 author,
                 tag.resource_id,
                 %{
                   "title" => "Updated tag"
                 }
               )
    end

    test "rejects metadata update ids outside the project", %{
      author: author,
      project: project
    } do
      {:ok, other} = project_with_metadata(%{})

      assert {:ok, {revision, _content}} =
               ActivityBank.create(project.slug, author, %{
                 type: "oli_multiple_choice",
                 title: "Metadata update target",
                 content: activity_content()
               })

      expected_objective_error =
        "Objective resource '#{other.objective.resource_id}' not found in project"

      assert {:error, ^expected_objective_error} =
               ActivityBank.update(
                 Oli.TestHelpers.author_audit_context(),
                 project.slug,
                 author,
                 revision.resource_id,
                 %{
                   "objectives" => %{"1" => [other.objective.resource_id]}
                 }
               )

      assert {:error, ^expected_objective_error} =
               ActivityBank.update(
                 Oli.TestHelpers.author_audit_context(),
                 project.slug,
                 author,
                 revision.resource_id,
                 %{
                   "objective_map" => %{"1" => [other.objective.resource_id]}
                 }
               )

      expected_tag_error = "Tag resource '#{other.tag.resource_id}' not found in project"

      assert {:error, ^expected_tag_error} =
               ActivityBank.update(
                 Oli.TestHelpers.author_audit_context(),
                 project.slug,
                 author,
                 revision.resource_id,
                 %{
                   "tags" => [other.tag.resource_id]
                 }
               )
    end
  end

  describe "query/4" do
    setup [:project_with_activity_bank]

    test "queries banked activities from JSON-like logic and paging maps", %{
      author: author,
      project: project
    } do
      assert {:ok, result} =
               ActivityBank.query(
                 project.slug,
                 author,
                 %{
                   "conditions" => %{
                     "fact" => "objectives",
                     "operator" => "contains",
                     "value" => [2]
                   }
                 },
                 %{"limit" => 5, "offset" => 0}
               )

      assert result.totalCount == 1
      assert result.rowCount == 1
      assert [%{title: "Banked objective 2"}] = result.rows
    end

    test "does not return embedded or deleted activities", %{author: author, project: project} do
      assert {:ok, result} =
               ActivityBank.query(
                 project.slug,
                 author,
                 %{"conditions" => nil},
                 %{"limit" => 10, "offset" => 0}
               )

      assert Enum.map(result.rows, & &1.title) == ["Banked objective 1", "Banked objective 2"]
      assert result.totalCount == 2
    end

    test "query_section_publication rejects publications not attached to the section", %{
      author: author,
      project: project,
      publication: publication
    } do
      section = insert(:section, base_project: project)
      {:ok, section} = Oli.Delivery.Sections.create_section_resources(section, publication)

      user = insert(:user, author: author)

      Oli.Delivery.Sections.enroll(user.id, section.id, [
        Lti_1p3.Roles.ContextRoles.get_role(:context_instructor)
      ])

      {:ok, other} = project_with_activity_bank(%{})

      assert {:error, {:not_authorized}} =
               ActivityBank.query_section_publication(
                 section.slug,
                 user,
                 author,
                 other.publication.id,
                 %Logic{conditions: nil},
                 %Paging{limit: 1, offset: 0}
               )
    end

    test "query_section_publication handles nil authors as unauthorized", %{
      project: project,
      publication: publication
    } do
      section = insert(:section, base_project: project)
      {:ok, section} = Oli.Delivery.Sections.create_section_resources(section, publication)
      user = insert(:user)

      assert {:error, {:not_authorized}} =
               ActivityBank.query_section_publication(
                 section.slug,
                 user,
                 nil,
                 publication.id,
                 %Logic{conditions: nil},
                 %Paging{limit: 1, offset: 0}
               )
    end

    test "query_section_publication allows content admins without a user", %{
      project: project,
      publication: publication
    } do
      section = insert(:section, base_project: project)
      {:ok, section} = Oli.Delivery.Sections.create_section_resources(section, publication)

      admin_author =
        author_fixture(%{
          email: "content-admin#{System.unique_integer([:positive])}@test.com",
          system_role_id: Oli.Accounts.SystemRole.role_id().content_admin
        })

      assert {:ok, %Oli.Activities.Realizer.Query.Result{}} =
               ActivityBank.query_section_publication(
                 section.slug,
                 nil,
                 admin_author,
                 publication.id,
                 %Logic{conditions: nil},
                 %Paging{limit: 1, offset: 0}
               )
    end
  end

  describe "preview_activity/3" do
    setup [:project_with_metadata]

    test "renders a banked activity that is not used by any page", %{
      author: author,
      project: project,
      publication: publication
    } do
      %{revision: banked} =
        create_preview_activity(%{scope: :banked}, publication, project, author)

      assert {:ok, %{revision: revision, content_html: content_html, bib_revisions: []}} =
               ActivityBank.preview_activity(project.slug, author, "#{banked.resource_id}")

      assert revision.resource_id == banked.resource_id

      html = IO.iodata_to_binary(content_html)
      assert html =~ ~s(id="activity-#{banked.resource_id}")
      assert html =~ ~s(mode="author_preview")
    end

    test "includes the question's bibliography and skips missing, deleted, and non-bibliography references",
         %{
           author: author,
           project: project,
           publication: publication
         } do
      bib_entry_attrs = fn attrs ->
        Map.merge(
          %{
            resource_type_id: Oli.Resources.ResourceType.id_for_bibentry(),
            activity_type_id: nil,
            content: %{"data" => []}
          },
          attrs
        )
      end

      %{revision: bib_entry} =
        Seeder.create_activity(
          bib_entry_attrs.(%{title: "Smith 2020"}),
          publication,
          project,
          author
        )

      %{revision: deleted_bib_entry} =
        Seeder.create_activity(
          bib_entry_attrs.(%{title: "Deleted 2019", deleted: true}),
          publication,
          project,
          author
        )

      %{revision: other_activity} =
        create_preview_activity(%{scope: :banked}, publication, project, author)

      bibrefs = [
        bib_entry.resource_id,
        999_999_999,
        deleted_bib_entry.resource_id,
        other_activity.resource_id,
        9_223_372_036_854_775_808,
        "not-an-id"
      ]

      %{revision: banked} =
        create_preview_activity(
          %{
            scope: :banked,
            content: Map.put(activity_content(), "bibrefs", bibrefs)
          },
          publication,
          project,
          author
        )

      assert {:ok, %{bib_revisions: [bib_revision]}} =
               ActivityBank.preview_activity(project.slug, author, banked.resource_id)

      assert %{id: id, title: "Smith 2020", ordinal: 1} = bib_revision
      assert id == bib_entry.resource_id
    end

    test "renders a question whose bibliography references are not a list", %{
      author: author,
      project: project,
      publication: publication
    } do
      for bibrefs <- [nil, "not-a-list"] do
        %{revision: banked} =
          create_preview_activity(
            %{
              scope: :banked,
              content: Map.put(activity_content(), "bibrefs", bibrefs)
            },
            publication,
            project,
            author
          )

        assert {:ok, %{bib_revisions: []}} =
                 ActivityBank.preview_activity(project.slug, author, banked.resource_id)
      end
    end

    test "accepts an integer activity id", %{
      author: author,
      project: project,
      publication: publication
    } do
      %{revision: banked} =
        create_preview_activity(%{scope: :banked}, publication, project, author)

      assert {:ok, %{revision: %{resource_id: resource_id}}} =
               ActivityBank.preview_activity(project.slug, author, banked.resource_id)

      assert resource_id == banked.resource_id
    end

    test "rejects authors without access to the project", %{
      author: author,
      project: project,
      publication: publication
    } do
      %{revision: banked} =
        create_preview_activity(%{scope: :banked}, publication, project, author)

      unauthorized_author =
        author_fixture(%{
          email: "unauthorized#{System.unique_integer([:positive])}@test.com",
          system_role_id: Oli.Accounts.SystemRole.role_id().author
        })

      assert {:error, {:not_authorized}} =
               ActivityBank.preview_activity(
                 project.slug,
                 unauthorized_author,
                 "#{banked.resource_id}"
               )
    end

    test "returns not found for activities that are not previewable banked questions", %{
      author: author,
      project: project,
      publication: publication,
      revision1: page_revision,
      tag: tag
    } do
      %{revision: embedded} =
        create_preview_activity(%{scope: :embedded}, publication, project, author)

      %{revision: deleted} =
        create_preview_activity(%{scope: :banked, deleted: true}, publication, project, author)

      {:ok, other} = project_with_metadata(%{})

      %{revision: other_project_banked} =
        create_preview_activity(%{scope: :banked}, other.publication, other.project, other.author)

      for activity_id <- [
            "#{embedded.resource_id}",
            "#{deleted.resource_id}",
            "#{other_project_banked.resource_id}",
            "#{tag.resource_id}",
            "#{page_revision.resource_id}",
            "0",
            "-1",
            "12abc",
            "not-an-id",
            "999999999",
            "9223372036854775808"
          ] do
        assert {:error, {:not_found}} =
                 ActivityBank.preview_activity(project.slug, author, activity_id)
      end
    end

    test "returns not found for an unknown project", %{author: author} do
      assert {:error, {:not_found}} =
               ActivityBank.preview_activity("missing-project", author, "1")
    end
  end

  describe "context/2" do
    setup [:project_with_activity_bank]

    test "builds the Activity Bank editor context", %{author: author, project: project} do
      project
      |> Project.trusted_lo_well_formed_changeset(%{lo_well_formed: nil})
      |> Repo.update!()

      assert {:ok, context} = ActivityBank.context(project.slug, author)

      assert context.authorEmail == author.email
      assert context.projectSlug == project.slug
      assert context.totalCount == 2
      refute context.loWellFormed
      assert is_map(context.editorMap)
      assert is_list(context.allObjectives)
      assert is_list(context.allTags)
      refute Repo.get!(Project, project.id).lo_well_formed
    end

    test "returns not found when working publication lookup returns nil", %{author: author} do
      assert {:error, :not_found} = ActivityBank.context("missing-project", author)
    end
  end

  defp project_with_activity_bank(_context) do
    map = Seeder.base_project_with_resource2()

    Seeder.create_activity(
      %{
        scope: :banked,
        objectives: %{"1" => [1]},
        title: "Banked objective 1",
        content: %{model: %{stem: "this is the first question"}}
      },
      map.publication,
      map.project,
      map.author
    )

    Seeder.create_activity(
      %{
        scope: :banked,
        objectives: %{"1" => [2]},
        title: "Banked objective 2",
        content: %{model: %{stem: "this is the second question"}}
      },
      map.publication,
      map.project,
      map.author
    )

    Seeder.create_activity(
      %{
        scope: :banked,
        deleted: true,
        objectives: %{"1" => [2]},
        title: "Deleted banked",
        content: %{model: %{stem: "this is deleted"}}
      },
      map.publication,
      map.project,
      map.author
    )

    Seeder.create_activity(
      %{
        scope: :embedded,
        objectives: %{"1" => [2]},
        title: "Embedded",
        content: %{model: %{stem: "this is embedded"}}
      },
      map.publication,
      map.project,
      map.author
    )

    {:ok, map}
  end

  defp project_with_metadata(_context) do
    map =
      Seeder.base_project_with_resource2()
      |> Seeder.add_objective("Objective A", :objective)

    {:ok, tag} =
      ResourceEditor.create(map.project.slug, map.author, ResourceType.id_for_tag(), %{
        "title" => "Easy"
      })

    {:ok, Map.merge(map, %{objective: map.objective.revision, tag: tag})}
  end

  defp create_preview_activity(attrs, publication, project, author) do
    Seeder.create_activity(
      Map.merge(
        %{title: "Preview question", content: activity_content()},
        attrs
      ),
      publication,
      project,
      author
    )
  end

  defp activity_content do
    %{
      "stem" => "1",
      "authoring" => %{
        "parts" => [
          %{
            "id" => "1",
            "responses" => [
              %{
                "rule" => "input like {a}",
                "score" => 10,
                "id" => "r1",
                "feedback" => %{"id" => "1", "content" => "yes"}
              }
            ],
            "scoringStrategy" => "best"
          },
          %{
            "id" => "2",
            "responses" => [
              %{
                "rule" => "input like {a}",
                "score" => 2,
                "id" => "r1",
                "feedback" => %{"id" => "4", "content" => "yes"}
              }
            ],
            "scoringStrategy" => "best"
          }
        ],
        "transformations" => []
      }
    }
  end
end
