defmodule OliWeb.ActivityControllerTest do
  use OliWeb.ConnCase

  import Mox
  import Oli.Factory

  alias Oli.Authoring.Editing.PageEditor
  alias Oli.Authoring.Editing.ActivityEditor
  alias Oli.Publishing.AuthoringResolver

  setup :verify_on_exit!
  setup [:project_seed]

  describe "bulk retrieval" do
    test "retrieves multiple secondary documents", %{
      conn: conn,
      project: project,
      activity_id: activity_id
    } do
      original_conn = conn

      # Create two documents
      update_1 = %{"title" => "Title 1", "content" => %{"1" => "2"}}

      conn =
        post(
          original_conn,
          Routes.activity_path(conn, :create_secondary, project.slug, activity_id),
          update_1
        )

      assert %{"result" => "success", "resourceId" => id_1} = json_response(conn, 201)

      update_2 = %{"title" => "Title 2", "content" => %{"1" => "2"}}

      conn =
        post(
          original_conn,
          Routes.activity_path(conn, :create_secondary, project.slug, activity_id),
          update_2
        )

      assert %{"result" => "success", "resourceId" => id_2} = json_response(conn, 201)

      # And now fetch them using the bulk retrieval endpoint
      conn =
        post(original_conn, Routes.activity_path(original_conn, :bulk_retrieve, project.slug), %{
          "resourceIds" => [id_1, id_2]
        })

      assert %{"result" => "success", "results" => results} = json_response(conn, 200)

      assert length(results) == 2
      assert [%{"title" => "Title 1"}, %{"title" => "Title 2"}] = results
    end

    test "handles missing documents with a failure placeholder", %{
      conn: conn,
      project: project,
      activity_id: activity_id
    } do
      original_conn = conn

      # Create two documents
      update_1 = %{"title" => "Title 1", "content" => %{"1" => "2"}}

      conn =
        post(
          original_conn,
          Routes.activity_path(conn, :create_secondary, project.slug, activity_id),
          update_1
        )

      assert %{"result" => "success", "resourceId" => id_1} = json_response(conn, 201)

      update_2 = %{"title" => "Title 2", "content" => %{"1" => "2"}}

      conn =
        post(
          original_conn,
          Routes.activity_path(conn, :create_secondary, project.slug, activity_id),
          update_2
        )

      assert %{"result" => "success", "resourceId" => id_2} = json_response(conn, 201)

      # And now fetch them using the bulk retrieval endpoint, but with a non-existent document id interspersed
      conn =
        post(original_conn, Routes.activity_path(original_conn, :bulk_retrieve, project.slug), %{
          "resourceIds" => [id_1, 189_183, id_2]
        })

      assert %{"result" => "success", "results" => results} = json_response(conn, 200)

      assert length(results) == 3
      assert [%{"title" => "Title 1"}, %{"result" => "failed"}, %{"title" => "Title 2"}] = results
    end
  end

  describe "create and then delete a secondary resource" do
    test "succeeds when attempting to delete an activity primary document", %{
      conn: conn,
      author: author,
      project: project,
      activity_id: activity_id,
      revision1: revision
    } do
      conn =
        delete(
          conn,
          Routes.activity_path(conn, :delete, project.slug, activity_id, %{
            "lock" => revision.resource_id
          })
        )

      assert response(conn, 200)

      event =
        assert_audited(:authoring_content_removed,
          project_id: project.id,
          actor: author,
          source: :api
        )

      assert event.resource_id == activity_id
    end

    test "creates a secondary resource for an activity", %{
      conn: conn,
      project: project,
      activity_id: activity_id,
      revision1: revision
    } do
      original_conn = conn

      update = %{"title" => "A title", "content" => %{"1" => "2"}}

      conn =
        post(
          conn,
          Routes.activity_path(conn, :create_secondary, project.slug, activity_id),
          update
        )

      assert %{"result" => "success", "resourceId" => id} = json_response(conn, 201)

      r = AuthoringResolver.from_resource_id(project.slug, id)
      assert r.title == "A title"
      assert r.content["1"] == "2"
      assert r.deleted == false
      assert r.resource_type_id == Oli.Resources.ResourceType.id_for_secondary()

      conn =
        delete(
          original_conn,
          Routes.activity_path(original_conn, :delete, project.slug, id, %{
            "lock" => revision.resource_id
          })
        )

      assert %{"result" => "success"} = json_response(conn, 200)

      r = AuthoringResolver.from_resource_id(project.slug, id)
      assert r.deleted == true
    end
  end

  test "bulk create and then bulk delete activities", %{
    conn: conn,
    author: author,
    project: project
  } do
    original_conn = conn

    bulk_content = %{
      "bulkData" => [
        %{
          "activityTypeSlug" => "oli_multiple_choice",
          "objectives" => [],
          "content" => %{"stem" => "Hey there"},
          "title" => "title1",
          "tags" => []
        },
        %{
          "activityTypeSlug" => "oli_short_answer",
          "objectives" => [],
          "content" => %{"stem" => "Hey there2"},
          "title" => "title2",
          "tags" => []
        }
      ]
    }

    conn =
      post(
        conn,
        Routes.activity_path(conn, :create_bulk, project.slug),
        bulk_content
      )

    assert %{"revisions" => revisions, "type" => "success"} = json_response(conn, 200)

    r = AuthoringResolver.from_resource_id(project.slug, hd(revisions)["resourceId"])
    assert r.title == "title1"
    assert r.content["stem"] == "Hey there"
    assert r.deleted == false

    r2 = AuthoringResolver.from_resource_id(project.slug, hd(tl(revisions))["resourceId"])
    assert r2.title == "title2"
    assert r2.content["stem"] == "Hey there2"
    assert r2.deleted == false

    conn =
      post(
        original_conn,
        Routes.activity_path(conn, :delete_bulk, project.slug),
        %{"resourceIds" => Enum.map(revisions, & &1["resourceId"])}
      )

    assert %{"result" => "success"} = json_response(conn, 200)

    r = AuthoringResolver.from_resource_id(project.slug, hd(revisions)["resourceId"])
    assert r.deleted == true

    r2 = AuthoringResolver.from_resource_id(project.slug, hd(tl(revisions))["resourceId"])
    assert r2.deleted == true

    events =
      audit_events(:authoring_content_removed,
        project_id: project.id,
        actor: author,
        source: :api
      )

    assert Enum.sort(Enum.map(events, & &1.resource_id)) ==
             Enum.sort(Enum.map(revisions, & &1["resourceId"]))

    assert [operation_id] = events |> Enum.map(& &1.operation_id) |> Enum.uniq()
    assert is_binary(operation_id)
  end

  test "create returns persisted embedded content", %{conn: conn, project: project} do
    content = %{
      "base" => "embedded",
      "src" => "index.html",
      "title" => "Embedded activity",
      "stem" => %{"content" => []},
      "modelXml" => """
      <embed_activity id="custom_side" width="670" height="300">
        <title>Custom Activity</title>
        <source>webcontent/custom_activity/customactivity.js</source>
      </embed_activity>
      """,
      "resourceBase" => "1234",
      "resourceURLs" => [],
      "authoring" => %{
        "parts" => [
          %{
            "id" => "1",
            "responses" => [],
            "hints" => [],
            "scoringStrategy" => "average"
          }
        ],
        "previewText" => ""
      }
    }

    expect(Oli.Test.MockAws, :request, 2, fn %ExAws.Operation.S3{} = op ->
      case op.http_method do
        :get ->
          {:ok,
           %{
             status_code: 200,
             body: %{
               contents: [
                 %{key: "media/webcontent/custom_activity/customactivity.js"}
               ]
             }
           }}

        :put ->
          {:ok, %{status_code: 200}}
      end
    end)

    conn =
      post(conn, Routes.activity_path(conn, :create, project.slug, "oli_embedded"), %{
        "model" => content,
        "objectives" => [],
        "includeContent" => true
      })

    assert %{
             "type" => "success",
             "content" => %{"resourceBase" => resource_base}
           } = json_response(conn, 200)

    assert resource_base =~ ~r/^bundles\//
    assert resource_base != "1234"
  end

  test "create omits heavy activity fields by default", %{conn: conn, project: project} do
    content = %{
      "stem" => %{"content" => []},
      "authoring" => %{"parts" => [%{"id" => "1"}]}
    }

    conn =
      post(conn, Routes.activity_path(conn, :create, project.slug, "oli_short_answer"), %{
        "model" => content,
        "objectives" => []
      })

    response = json_response(conn, 200)

    assert %{
             "type" => "success",
             "revisionSlug" => _slug,
             "resourceId" => _resource_id,
             "title" => _title
           } = response

    refute Map.has_key?(response, "content")
    refute Map.has_key?(response, "objectives")
    refute Map.has_key?(response, "tags")
  end

  test "create accepts string include flags without crashing", %{conn: conn, project: project} do
    content = %{
      "stem" => %{"content" => []},
      "authoring" => %{"parts" => [%{"id" => "1"}]}
    }

    conn =
      post(conn, Routes.activity_path(conn, :create, project.slug, "oli_short_answer"), %{
        "model" => content,
        "objectives" => [],
        "includeContent" => "true",
        "includeMetadata" => "true"
      })

    assert %{
             "type" => "success",
             "content" => ^content,
             "objectives" => %{"1" => []},
             "tags" => []
           } = json_response(conn, 200)
  end

  test "create persists tags from the request body", %{conn: conn, project: project} do
    content = %{
      "stem" => %{"content" => []},
      "authoring" => %{"parts" => [%{"id" => "1"}]}
    }

    conn =
      post(conn, Routes.activity_path(conn, :create, project.slug, "oli_short_answer"), %{
        "model" => content,
        "objectives" => [],
        "tags" => [42],
        "includeMetadata" => true
      })

    assert %{
             "type" => "success",
             "tags" => [42]
           } = json_response(conn, 200)
  end

  describe "get resource" do
    test "retrieves the unpublished activity", %{
      conn: conn,
      project: project,
      activity_id: activity_id
    } do
      conn = get(conn, Routes.activity_path(conn, :retrieve, project.slug, activity_id))

      assert %{
               "objectives" => %{},
               "content" => %{"stem" => "1"},
               "authoring" => %{"parts" => [part]}
             } = json_response(conn, 200)

      assert %{
               "id" => "1",
               "responses" => [],
               "scoringStrategy" => "best",
               "evaluationStrategy" => "regex"
             } = part
    end

    test "updates the title", %{
      conn: conn,
      project: project,
      activity_id: activity_id,
      revision1: revision
    } do
      update = %{"title" => "updated title"}

      conn =
        put(
          conn,
          Routes.activity_path(conn, :update, project.slug, activity_id, %{
            "lock" => revision.resource_id
          }),
          update
        )

      assert %{"result" => "success"} = json_response(conn, 200)

      r = AuthoringResolver.from_resource_id(project.slug, activity_id)
      assert r.title == "updated title"
    end

    test "updates content (and title), but not authoring", %{
      conn: conn,
      project: project,
      activity_id: activity_id,
      revision1: revision
    } do
      update = %{"title" => "updated title", "content" => %{"1" => "2"}}

      conn =
        put(
          conn,
          Routes.activity_path(conn, :update, project.slug, activity_id, %{
            "lock" => revision.resource_id
          }),
          update
        )

      assert %{"result" => "success"} = json_response(conn, 200)

      r = AuthoringResolver.from_resource_id(project.slug, activity_id)
      assert r.title == "updated title"
      assert r.content["1"] == "2"
      assert length(r.content["authoring"]["parts"]) == 1
    end

    test "records objective changes for the author, one event per activity", %{
      conn: conn,
      author: author,
      project: project,
      activity_id: activity_id,
      activity_id2: activity_id2,
      revision1: revision
    } do
      conn =
        put(
          conn,
          Routes.activity_path(conn, :update, project.slug, activity_id, %{
            "lock" => revision.resource_id
          }),
          %{"objectives" => %{"1" => [4700]}}
        )

      assert %{"result" => "success"} = json_response(conn, 200)

      event =
        assert_audited(:learning_objectives_changed,
          project_id: project.id,
          actor: author,
          source: :api
        )

      assert event.resource_id == activity_id

      conn =
        put(
          conn,
          Routes.activity_path(conn, :bulk_update, project.slug, %{
            "lock" => revision.resource_id
          }),
          %{
            "updates" => [
              %{"resource_id" => activity_id, "objectives" => %{"1" => [4701]}},
              %{"resource_id" => activity_id2, "objectives" => %{"1" => [4701]}}
            ]
          }
        )

      assert %{"result" => "success"} = json_response(conn, 200)

      [_single | bulk] = audit_events(:learning_objectives_changed, project_id: project.id)

      assert Enum.map(bulk, & &1.resource_id) |> Enum.sort() ==
               Enum.sort([activity_id, activity_id2])

      assert [operation_id] = bulk |> Enum.map(& &1.operation_id) |> Enum.uniq()
      assert is_binary(operation_id)
    end

    test "bulk update", %{
      conn: conn,
      project: project,
      activity_id: activity_id,
      activity_id2: activity_id2,
      revision1: revision
    } do
      updates = %{
        "updates" => [
          %{
            "resource_id" => activity_id,
            "title" => "updated title1",
            "content" => %{"1" => "2"}
          },
          %{
            "resource_id" => activity_id2,
            "title" => "updated title2",
            "content" => %{"1" => "2"}
          }
        ]
      }

      conn =
        put(
          conn,
          Routes.activity_path(conn, :bulk_update, project.slug, %{
            "lock" => revision.resource_id
          }),
          updates
        )

      assert %{"result" => "success"} = json_response(conn, 200)

      r = AuthoringResolver.from_resource_id(project.slug, activity_id)
      assert r.title == "updated title1"
      assert r.content["1"] == "2"
      assert length(r.content["authoring"]["parts"]) == 1

      r = AuthoringResolver.from_resource_id(project.slug, activity_id2)
      assert r.title == "updated title2"
      assert r.content["1"] == "2"
      assert length(r.content["authoring"]["parts"]) == 1
    end

    test "updates authoring, but not content", %{
      conn: conn,
      project: project,
      activity_id: activity_id,
      revision1: revision
    } do
      update = %{
        "authoring" => %{
          "parts" => [
            %{
              "id" => "1",
              "responses" => [],
              "scoringStrategy" => "best",
              "evaluationStrategy" => "none"
            }
          ]
        }
      }

      conn =
        put(
          conn,
          Routes.activity_path(conn, :update, project.slug, activity_id, %{
            "lock" => revision.resource_id
          }),
          update
        )

      assert %{"result" => "success"} = json_response(conn, 200)

      r = AuthoringResolver.from_resource_id(project.slug, activity_id)
      assert r.content["stem"] == "1"
      assert hd(r.content["authoring"]["parts"])["evaluationStrategy"] == "none"
    end

    test "including an invalid key gets rejected", %{
      conn: conn,
      project: project,
      activity_id: activity_id,
      revision1: revision
    } do
      update = %{"title" => "updated title", "resourceId" => "2"}

      conn =
        put(
          conn,
          Routes.activity_path(conn, :update, project.slug, activity_id, %{
            "lock" => revision.resource_id
          }),
          update
        )

      assert response(conn, 400)
    end

    test "updates authoring and content", %{
      conn: conn,
      project: project,
      activity_id: activity_id,
      revision1: revision
    } do
      update = %{
        "content" => %{"1" => "2"},
        "authoring" => %{
          "parts" => [
            %{
              "id" => "1",
              "responses" => [],
              "scoringStrategy" => "best",
              "evaluationStrategy" => "none"
            }
          ]
        }
      }

      conn =
        put(
          conn,
          Routes.activity_path(conn, :update, project.slug, activity_id, %{
            "lock" => revision.resource_id
          }),
          update
        )

      assert %{"result" => "success"} = json_response(conn, 200)

      r = AuthoringResolver.from_resource_id(project.slug, activity_id)
      assert r.content["1"] == "2"
      assert hd(r.content["authoring"]["parts"])["evaluationStrategy"] == "none"
    end
  end

  describe "tool creation eligibility" do
    test "bulk answers a malformed request with 400 and creates nothing", %{
      conn: conn,
      project: project
    } do
      before_counts = creation_counts()

      conn =
        post(conn, Routes.activity_path(conn, :create_bulk, project.slug), %{
          "bulkData" => [
            %{
              "activityTypeSlug" => "oli_multiple_choice",
              "content" => %{},
              "objectives" => [],
              "title" => "Without tags"
            }
          ]
        })

      assert response(conn, 400) == "invalid request"
      assert creation_counts() == before_counts
    end

    test "bulk refuses a mixed batch without retaining an earlier eligible activity", %{
      conn: conn,
      project: project
    } do
      public_tool = tool_registration(:public)
      private_tool = tool_registration(:private)
      before_counts = creation_counts()

      data =
        Enum.map([public_tool, private_tool], fn tool ->
          %{
            "activityTypeSlug" => tool.slug,
            "content" => %{"authoring" => %{"parts" => []}},
            "objectives" => [],
            "title" => "Mixed batch",
            "tags" => []
          }
        end)

      conn =
        post(conn, Routes.activity_path(conn, :create_bulk, project.slug), %{"bulkData" => data})

      assert response(conn, 403) == "unauthorized"
      assert creation_counts() == before_counts
    end

    for endpoint <- [:single, :bulk] do
      @creation_endpoint endpoint

      test "#{endpoint} refuses an ungranted private tool without creating resources", %{
        conn: conn,
        project: project
      } do
        tool = tool_registration(:private)
        before_counts = creation_counts()

        conn = create_tool(conn, project, tool, @creation_endpoint)

        assert response(conn, 403) == "unauthorized"
        assert creation_counts() == before_counts
      end

      for eligibility <- [:granted, :associated, :public, :global] do
        @eligibility eligibility

        test "#{endpoint} creates a #{@eligibility} tool", %{conn: conn, project: project} do
          tool = tool_registration(:private)

          case @eligibility do
            :granted ->
              deployment =
                Oli.Repo.get_by!(Oli.Lti.PlatformExternalTools.LtiExternalToolActivityDeployment,
                  activity_registration_id: tool.id
                )

              {:ok, _} =
                Oli.Lti.Audited.grant_project(
                  audit_context(),
                  deployment.deployment_id,
                  project.id
                )

            :associated ->
              insert(:activity_registration_project,
                activity_registration_id: tool.id,
                project_id: project.id,
                status: :disabled
              )

            :public ->
              Oli.Repo.get_by!(Oli.Lti.PlatformExternalTools.LtiExternalToolActivityDeployment,
                activity_registration_id: tool.id
              )
              |> Ecto.Changeset.change(availability: :public)
              |> Oli.Repo.update!()

            :global ->
              tool |> Ecto.Changeset.change(globally_available: true) |> Oli.Repo.update!()
          end

          conn = create_tool(conn, project, tool, @creation_endpoint)
          body = json_response(conn, 200)

          resource_id =
            case @creation_endpoint do
              :single ->
                body["resourceId"]

              :bulk ->
                assert [revision] = body["revisions"]
                revision["resourceId"]
            end

          revision = AuthoringResolver.from_resource_id(project.slug, resource_id)
          assert revision.activity_type_id == tool.id
          assert revision.content == %{"authoring" => %{"parts" => []}}
        end
      end
    end
  end

  defp tool_registration(availability) do
    tool = insert(:activity_registration, globally_available: false, globally_visible: true)

    insert(:lti_external_tool_activity_deployment,
      activity_registration: tool,
      availability: availability,
      status: :enabled
    )

    tool
  end

  defp create_tool(conn, project, tool, :single) do
    post(conn, Routes.activity_path(conn, :create, project.slug, tool.slug), %{
      "model" => %{"authoring" => %{"parts" => []}},
      "objectives" => []
    })
  end

  defp create_tool(conn, project, tool, :bulk) do
    post(conn, Routes.activity_path(conn, :create_bulk, project.slug), %{
      "bulkData" => [
        %{
          "activityTypeSlug" => tool.slug,
          "content" => %{"authoring" => %{"parts" => []}},
          "objectives" => [],
          "title" => "Tool activity",
          "tags" => []
        }
      ]
    })
  end

  defp creation_counts do
    Enum.map(
      [
        Oli.Resources.Resource,
        Oli.Resources.Revision,
        Oli.Authoring.Course.ProjectResource,
        Oli.Publishing.PublishedResource
      ],
      &Oli.Repo.aggregate(&1, :count)
    )
  end

  def project_seed(%{conn: conn}) do
    content = %{
      "stem" => "1",
      "authoring" => %{
        "parts" => [
          %{
            "id" => "1",
            "responses" => [],
            "scoringStrategy" => "best",
            "evaluationStrategy" => "regex"
          }
        ]
      }
    }

    seeds = Oli.Seeder.base_project_with_resource2()

    project = Map.get(seeds, :project)
    revision = Map.get(seeds, :revision1)
    author = Map.get(seeds, :author)

    {:ok, {%{slug: slug, resource_id: activity_id}, _}} =
      ActivityEditor.create(project.slug, "oli_multiple_choice", author, content, [])

    {:ok, {%{slug: slug2, resource_id: activity_id2}, _}} =
      ActivityEditor.create(project.slug, "oli_multiple_choice", author, content, [])

    seeds = Map.put(seeds, :activity_id, activity_id) |> Map.put(:activity_id2, activity_id2)

    update = %{
      "content" => %{
        "version" => "0.1.0",
        "model" => [
          %{
            "type" => "activity-reference",
            "id" => "1",
            "activity_id" => Oli.Resources.get_resource_from_slug(slug).id
          },
          %{
            "type" => "activity-reference",
            "id" => "2",
            "activity_id" => Oli.Resources.get_resource_from_slug(slug2).id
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

    conn =
      log_in_author(
        conn,
        seeds.author
      )

    {:ok, Map.merge(%{conn: conn}, seeds)}
  end
end
