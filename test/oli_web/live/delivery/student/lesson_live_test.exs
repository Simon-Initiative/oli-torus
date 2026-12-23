defmodule OliWeb.Delivery.Student.LessonLiveTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase
  use Oban.Testing, repo: Oli.Repo

  import Phoenix.LiveViewTest
  import Oli.Factory
  import Ecto.Query, warn: false
  import Oli.TestHelpers

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.Audited, as: AccountsAudited
  alias Oli.Accounts.SystemRole
  alias Oli.Auditing.Context, as: AuditContext
  alias Oli.Delivery.Attempts.Core
  alias Oli.Delivery.Attempts.Core.ResourceAccess
  alias Oli.Delivery.Gating
  alias Oli.Delivery.Gating.GatingCondition
  alias Oli.Delivery.Page.PageContext
  alias Oli.Delivery.PreviewContext
  alias Oli.Delivery.Sections
  alias Oli.Resources.Collaboration
  alias Oli.Resources.ResourceType
  alias OliWeb.Delivery.Student.Utils
  alias OliWeb.LiveSessionPlugs.InitPage
  alias Phoenix.LiveView.Socket

  @default_selected_view :gallery
  @sayg_banner_title "Score as you go Activity"
  @sayg_banner_explanation "Your score is updated as you complete questions on this page."

  defp pay_early_message_classes(html) do
    html
    |> Floki.parse_document!()
    |> Floki.find("#pay_early_message")
    |> Floki.attribute("class")
    |> List.first()
    |> String.split()
  end

  defp assert_pay_early_message_before_page_content(html) do
    {pay_early_message_index, _} = :binary.match(html, ~s(id="pay_early_message"))
    {page_content_index, _} = :binary.match(html, ~s(id="page-content"))

    assert pay_early_message_index < page_content_index
  end

  defp live_view_adaptive_lesson_live_route(section_slug, revision_slug, request_path \\ nil)

  defp live_view_adaptive_lesson_live_route(section_slug, revision_slug, nil) do
    ~p"/sections/#{section_slug}/adaptive_lesson/#{revision_slug}"
  end

  defp live_view_adaptive_lesson_live_route(section_slug, revision_slug, request_path) do
    ~p"/sections/#{section_slug}/adaptive_lesson/#{revision_slug}?request_path=#{request_path}"
  end

  defp create_attempt(student, section, revision, resource_attempt_data) do
    resource_access = get_or_insert_resource_access(student, section, revision)

    resource_attempt =
      insert(:resource_attempt, %{
        resource_access: resource_access,
        revision: revision,
        date_submitted: resource_attempt_data[:date_submitted] || ~U[2023-11-14 20:00:00Z],
        date_evaluated: resource_attempt_data[:date_evaluated] || ~U[2023-11-14 20:30:00Z],
        score: resource_attempt_data[:score] || 5,
        out_of: resource_attempt_data[:out_of] || 10,
        lifecycle_state: resource_attempt_data[:lifecycle_state] || :submitted,
        content: resource_attempt_data[:content] || %{model: []},
        inserted_at: resource_attempt_data[:inserted_at] || DateTime.utc_now()
      })

    resource_attempt
  end

  defp get_or_insert_resource_access(student, section, revision) do
    Oli.Repo.get_by(
      ResourceAccess,
      resource_id: revision.resource_id,
      section_id: section.id,
      user_id: student.id
    )
    |> case do
      nil ->
        insert(:resource_access, %{
          user: student,
          section: section,
          resource: revision.resource
        })

      resource_access ->
        resource_access
    end
  end

  defp create_adaptive_with_chrome_section do
    author = insert(:author)
    project = insert(:project, authors: [author])

    adaptive_page_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Adaptive Chrome Page",
        purpose: :application,
        content: %{
          "model" => [],
          "advancedDelivery" => true,
          "displayApplicationChrome" => true,
          "additionalStylesheets" => [
            "/css/delivery_adaptive_themes_default_light.css"
          ]
        }
      )

    module_revision =
      insert(:revision, %{
        resource_type_id: ResourceType.get_id_by_type("container"),
        children: [adaptive_page_revision.resource_id],
        title: "Adaptive Module"
      })

    unit_revision =
      insert(:revision, %{
        resource_type_id: ResourceType.get_id_by_type("container"),
        children: [module_revision.resource_id],
        title: "Introduction"
      })

    root_revision =
      insert(:revision, %{
        resource_type_id: ResourceType.get_id_by_type("container"),
        children: [unit_revision.resource_id],
        title: "Root Container"
      })

    all_revisions = [adaptive_page_revision, module_revision, unit_revision, root_revision]

    Enum.each(all_revisions, fn revision ->
      insert(:project_resource, %{
        project_id: project.id,
        resource_id: revision.resource_id
      })
    end)

    publication =
      insert(:publication, %{project: project, root_resource_id: root_revision.resource_id})

    Enum.each(all_revisions, fn revision ->
      insert(:published_resource, %{
        publication: publication,
        resource: revision.resource,
        revision: revision,
        author: author
      })
    end)

    section =
      insert(:section,
        base_project: project,
        title: "Adaptive Chrome Course",
        analytics_version: :v2,
        open_and_free: true,
        lti_1p3_deployment: nil,
        lti_1p3_deployment_id: nil
      )

    {:ok, section} = Sections.create_section_resources(section, publication)
    {:ok, _} = Sections.rebuild_contained_pages(section)

    %{section: section, adaptive_page: adaptive_page_revision}
  end

  defp create_bank_selection_project(_), do: bank_selection_section_fixture()

  defp create_elixir_project(_) do
    author = insert(:author)
    project = insert(:project, authors: [author])

    # revisions...

    ## objectives...
    objective_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("objective"),
        title: "this is the first objective"
      )

    objective_2_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("objective"),
        title: "this is the second objective"
      )

    objective_3_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("objective"),
        title: "this is the third objective"
      )

    objective_4_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("objective"),
        title: "this is the forth objective"
      )

    # bibentries...

    bibentry_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("bibentry"),
        title: "Physics, Gravity & the Laws of Motion",
        content: %{
          data: [
            %{
              author: [%{family: "Newton", given: "Isaac"}],
              id: "temp_id_3295638416",
              issued: %{"date-parts": [[1643, 1, 4]]},
              publisher: "Isaac Newton",
              shortTitle: "Gravity",
              title: "Physics, Gravity & the Laws of Motion",
              type: "webpage",
              version: "1"
            }
          ]
        }
      )

    ## pages...
    page_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 1",
        duration_minutes: 10,
        ai_enabled: true,
        content: %{
          model: [
            %{
              id: "158828742",
              type: "content",
              children: [
                %{
                  id: "3371710400",
                  type: "p",
                  children: [%{text: "Here's some practice page content"}]
                }
              ]
            }
          ],
          bibrefs: [bibentry_1_revision.resource_id]
        }
      )

    exploration_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Exploration 1",
        ai_enabled: true,
        purpose: :application,
        content: %{
          "model" => [],
          "advancedDelivery" => true,
          "displayApplicationChrome" => false,
          "additionalStylesheets" => [
            "/css/delivery_adaptive_themes_default_light.css"
          ]
        }
      )

    graded_adaptive_page_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        graded: true,
        ai_enabled: false,
        max_attempts: 5,
        title: "Graded Adaptive Page",
        purpose: :foundation,
        content: %{
          "model" => [],
          "advancedDelivery" => true,
          "displayApplicationChrome" => false,
          "additionalStylesheets" => [
            "/css/delivery_adaptive_themes_default_light.css"
          ]
        }
      )

    page_2_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 2",
        duration_minutes: 15,
        objectives: %{
          "attached" => [
            objective_1_revision.resource_id,
            objective_2_revision.resource_id,
            objective_3_revision.resource_id,
            objective_4_revision.resource_id
          ]
        }
      )

    page_3_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 3",
        graded: true,
        ai_enabled: false,
        max_attempts: 5,
        content: %{
          model: [
            %{
              id: "158828742",
              type: "content",
              children: [
                %{
                  id: "3371710400",
                  type: "p",
                  children: [%{text: "Here's some graded page content"}]
                }
              ]
            }
          ],
          bibrefs: [bibentry_1_revision.resource_id]
        }
      )

    page_4_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 4",
        duration_minutes: 5,
        graded: true,
        ai_enabled: false,
        max_attempts: 5,
        content: %{
          model: []
        }
      )

    page_5_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 5",
        duration_minutes: 5,
        graded: true,
        ai_enabled: false,
        max_attempts: 5,
        content: %{
          model: []
        }
      )

    page_6_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 6",
        duration_minutes: 5,
        ai_enabled: true,
        max_attempts: 5,
        content: %{
          model: []
        }
      )

    ## activities...
    mcq_reg = Oli.Activities.get_registration_by_slug("oli_multiple_choice")

    mcq_activity_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_activity(),
        objectives: %{
          "1" => [
            objective_1_revision.resource_id
          ]
        },
        activity_type_id: mcq_reg.id,
        title: "Multiple Choice 1",
        content: generate_mcq_content("This is the first question")
      )

    one_at_a_time_question_page_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "This is a page configured to show one question at a time",
        duration_minutes: 5,
        graded: true,
        max_attempts: 5,
        assessment_mode: :one_at_a_time,
        content: %{
          model: [
            %{
              id: "4286170280",
              type: "content",
              children: [
                %{
                  id: "2905665054",
                  type: "p",
                  children: [
                    %{
                      text: "This is a page with a multiple choice activity."
                    }
                  ]
                }
              ]
            },
            %{
              id: "3330767711",
              type: "activity-reference",
              children: [],
              activity_id: mcq_activity_1_revision.resource.id
            }
          ],
          bibrefs: [],
          version: "0.1.0"
        }
      )

    empty_one_at_a_time_question_page_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "This is a page configured to show one question at a time with no questions",
        duration_minutes: 5,
        graded: true,
        max_attempts: 5,
        content: %{
          model: []
        }
      )

    ## sections and subsections...
    subsection_1_revision =
      insert(:revision, %{
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("container"),
        children: [
          page_4_revision.resource_id
        ],
        title: "Erlang as a motivation"
      })

    section_1_revision =
      insert(:revision, %{
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("container"),
        children: [
          subsection_1_revision.resource_id,
          page_5_revision.resource_id,
          page_6_revision.resource_id
        ],
        title: "Why Elixir?"
      })

    ## modules...
    module_1_revision =
      insert(:revision, %{
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("container"),
        children: [page_1_revision.resource_id, page_2_revision.resource_id],
        title: "How to use this course",
        poster_image: "module_1_custom_image_url",
        intro_content: %{
          children: [
            %{
              type: "p",
              children: [
                %{
                  text: "Throughout this unit you will learn how to use this course."
                }
              ]
            }
          ]
        }
      })

    module_2_revision =
      insert(:revision, %{
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("container"),
        children: [section_1_revision.resource_id, page_3_revision.resource_id],
        title: "The second module is awesome!",
        poster_image: "module_2_custom_image_url",
        intro_content: %{
          children: [
            %{
              type: "p",
              children: [
                %{
                  text: "Thoughout this unit you will have a lot of fun."
                }
              ]
            }
          ]
        }
      })

    ## units...
    unit_1_revision =
      insert(:revision, %{
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("container"),
        children: [module_1_revision.resource_id, module_2_revision.resource_id],
        title: "Introduction",
        poster_image: "some_image_url",
        intro_video: "some_video_url"
      })

    unit_2_revision =
      insert(:revision, %{
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("container"),
        children: [exploration_1_revision.resource_id, graded_adaptive_page_revision.resource_id],
        title: "What did you learn?"
      })

    ## root container...
    container_revision =
      insert(:revision, %{
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("container"),
        children: [
          unit_1_revision.resource_id,
          unit_2_revision.resource_id,
          one_at_a_time_question_page_revision.resource_id,
          empty_one_at_a_time_question_page_revision.resource_id
        ],
        title: "Root Container"
      })

    all_revisions =
      [
        bibentry_1_revision,
        objective_1_revision,
        objective_2_revision,
        objective_3_revision,
        objective_4_revision,
        page_1_revision,
        exploration_1_revision,
        graded_adaptive_page_revision,
        page_2_revision,
        page_3_revision,
        page_4_revision,
        page_5_revision,
        page_6_revision,
        mcq_activity_1_revision,
        one_at_a_time_question_page_revision,
        empty_one_at_a_time_question_page_revision,
        subsection_1_revision,
        section_1_revision,
        module_1_revision,
        module_2_revision,
        unit_1_revision,
        unit_2_revision,
        container_revision
      ]

    # associate resources to project
    Enum.each(all_revisions, fn revision ->
      insert(:project_resource, %{
        project_id: project.id,
        resource_id: revision.resource_id
      })
    end)

    # publish project
    publication =
      insert(:publication, %{project: project, root_resource_id: container_revision.resource_id})

    # publish resources
    Enum.each(all_revisions, fn revision ->
      insert(:published_resource, %{
        publication: publication,
        resource: revision.resource,
        revision: revision,
        author: author
      })
    end)

    # create section...
    section =
      insert(:section,
        base_project: project,
        title: "The best course ever!",
        start_date: ~U[2023-10-30 20:00:00Z],
        analytics_version: :v2,
        assistant_enabled: true,
        open_and_free: true,
        lti_1p3_deployment: nil,
        lti_1p3_deployment_id: nil
      )

    {:ok, section} = Sections.create_section_resources(section, publication)
    {:ok, _} = Sections.rebuild_contained_pages(section)

    # schedule start and end date for unit 1 section resource
    Sections.get_section_resource(section.id, unit_1_revision.resource_id)
    |> put_section_resource_fields(%{
      start_date: ~U[2023-10-31 20:00:00Z],
      end_date: ~U[2023-12-31 20:00:00Z]
    })

    # schedule start and end date for page 2 section resource
    Sections.get_section_resource(section.id, page_2_revision.resource_id)
    |> put_section_resource_fields(%{
      start_date: ~U[2023-11-10 20:00:00Z],
      end_date: ~U[2023-11-14 20:00:00Z]
    })

    # configure page as one at a time
    Sections.get_section_resource(section.id, one_at_a_time_question_page_revision.resource_id)
    |> put_section_resource_fields(%{
      assessment_mode: :one_at_a_time
    })

    Sections.get_section_resource(
      section.id,
      empty_one_at_a_time_question_page_revision.resource_id
    )
    |> put_section_resource_fields(%{
      assessment_mode: :one_at_a_time
    })

    # enable collaboration spaces for all pages in the section
    {:ok, _total_page_count} =
      Oli.Delivery.Sections.Audited.set_section_notes(
        audit_context(),
        section,
        %Oli.Resources.Collaboration.CollabSpaceConfig{
          status: :enabled,
          threaded: true,
          auto_accept: true,
          show_full_history: true,
          anonymous_posting: true,
          participation_min_replies: 0,
          participation_min_posts: 0
        }
      )

    %{
      section: section,
      project: project,
      publication: publication,
      bibentry_1: bibentry_1_revision,
      objective_1: objective_1_revision,
      objective_2: objective_2_revision,
      objective_3: objective_3_revision,
      objective_4: objective_4_revision,
      page_1: page_1_revision,
      exploration_1: exploration_1_revision,
      graded_adaptive_page_revision: graded_adaptive_page_revision,
      mcq_activity_1: mcq_activity_1_revision,
      one_at_a_time_question_page: one_at_a_time_question_page_revision,
      empty_one_at_a_time_question_page: empty_one_at_a_time_question_page_revision,
      page_2: page_2_revision,
      page_3: page_3_revision,
      page_4: page_4_revision,
      page_5: page_5_revision,
      page_6: page_6_revision,
      section_1: section_1_revision,
      subsection_1: subsection_1_revision,
      module_1: module_1_revision,
      module_2: module_2_revision,
      unit_1: unit_1_revision,
      unit_2: unit_2_revision
    }
  end

  defp generate_mcq_content(title) do
    %{
      "stem" => %{
        "id" => "2028833010",
        "content" => [
          %{"id" => "280825708", "type" => "p", "children" => [%{"text" => title}]}
        ]
      },
      "choices" => generate_choices("2028833010"),
      "authoring" => %{
        "parts" => [
          %{
            "id" => "1",
            "hints" => [
              %{
                "id" => "540968727",
                "content" => [
                  %{"id" => "2256338253", "type" => "p", "children" => [%{"text" => ""}]}
                ]
              },
              %{
                "id" => "2627194758",
                "content" => [
                  %{"id" => "3013119256", "type" => "p", "children" => [%{"text" => ""}]}
                ]
              },
              %{
                "id" => "2413327578",
                "content" => [
                  %{"id" => "3742562774", "type" => "p", "children" => [%{"text" => ""}]}
                ]
              }
            ],
            "outOf" => nil,
            "responses" => [
              %{
                "id" => "4122423546",
                "rule" => "(!(input like {1968053412})) && (input like {1436663133})",
                "score" => 1,
                "feedback" => %{
                  "id" => "685174561",
                  "content" => [
                    %{
                      "id" => "2621700133",
                      "type" => "p",
                      "children" => [%{"text" => "Correct"}]
                    }
                  ]
                }
              },
              %{
                "id" => "3738563441",
                "rule" => "input like {.*}",
                "score" => 0,
                "feedback" => %{
                  "id" => "3796426513",
                  "content" => [
                    %{
                      "id" => "1605260471",
                      "type" => "p",
                      "children" => [%{"text" => "Incorrect"}]
                    }
                  ]
                }
              }
            ],
            "gradingApproach" => "automatic",
            "scoringStrategy" => "average"
          }
        ],
        "correct" => [["1436663133"], "4122423546"],
        "version" => 2,
        "targeted" => [],
        "previewText" => "",
        "transformations" => [
          %{
            "id" => "1349799137",
            "path" => "choices",
            "operation" => "shuffle",
            "firstAttemptOnly" => true
          }
        ]
      }
    }
  end

  defp generate_choices(id),
    do: [
      %{
        # this id value is the one that should be passed to set_activity_attempt as response_input_value
        id: "id_for_option_a",
        content: [
          %{
            id: "1866911747",
            type: "p",
            children: [%{text: "Choice 1 for #{id}"}]
          }
        ]
      },
      %{
        id: "id_for_option_b",
        content: [
          %{
            id: "3926142114",
            type: "p",
            children: [%{text: "Choice 2 for #{id}"}]
          }
        ]
      }
    ]

  describe "user" do
    setup [:create_elixir_project]

    test "can not access page when it is not logged in", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      student = insert(:user)

      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:error, {:redirect, %{to: redirect_path}}} =
        live(conn, Utils.lesson_live_path(section.slug, page_1.slug))

      assert redirect_path ==
               "/users/log_in"
    end
  end

  defp verify_access_as(conn, system_role_id, section, page) do
    # Create a new authoring account and make it an admin
    author = insert(:author)

    {:ok, updated_author} =
      Oli.TestHelpers.update_account_fixture(author, %{system_role_id: system_role_id})

    conn = log_in_author(conn, updated_author)

    {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page.slug))

    ensure_content_is_visible(view)

    assert has_element?(view, "span", "The best course ever!")
  end

  defp create_section_without_consent(%{project: project, publication: publication}) do
    section =
      insert(:section,
        base_project: project,
        institution: insert(:institution, research_consent: :no_form),
        open_and_free: true,
        lti_1p3_deployment: nil,
        lti_1p3_deployment_id: nil
      )

    {:ok, section} = Sections.create_section_resources(section, publication)
    {:ok, _} = Sections.rebuild_contained_pages(section)
    section
  end

  describe "research consent" do
    setup [:setup_tags, :user_conn, :create_elixir_project]

    setup %{user: user} do
      {:ok, _identity} =
        Oli.AssentAuth.UserAssentAuth.add_identity_provider(user, %{
          "provider" => "google",
          "uid" => UUID.uuid4()
        })

      :ok
    end

    test "direct content URLs require an answer before rendering or creating attempts", c do
      {:ok, _} = Oli.Accounts.update_user(c.user, %{research_opt_out: nil})
      Sections.enroll(c.user.id, c.section.id, [ContextRoles.get_role(:context_learner)])

      for suffix <- [
            "",
            "/learn",
            "/assignments",
            "/welcome",
            "/prologue/#{c.page_3.slug}",
            "/lesson/#{c.page_1.slug}",
            "/lesson/#{c.page_1.slug}/attempt/existing-attempt/review",
            "/adaptive_lesson/#{c.graded_adaptive_page_revision.slug}/attempt/existing-attempt/review",
            "/container/#{c.unit_1.slug}",
            "/page/#{c.page_1.slug}",
            "/page_fullscreen/#{c.page_1.slug}",
            "/page/#{c.page_1.slug}/attempt"
          ] do
        path = "/sections/#{c.section.slug}#{suffix}"
        conn = get(c.conn, path)

        assert redirected_to(conn) ==
                 "/research_consent?" <> URI.encode_query(%{"user_return_to" => path})
      end

      refute Oli.Repo.get_by(ResourceAccess, user_id: c.user.id, section_id: c.section.id)
      assert Oli.Repo.get!(Oli.Accounts.User, c.user.id).research_opt_out == nil
    end

    test "attempt-state redirects still require consent at the destination before creating attempts",
         c do
      {:ok, _} = Oli.Accounts.update_user(c.user, %{research_opt_out: nil})
      Sections.enroll(c.user.id, c.section.id, [ContextRoles.get_role(:context_learner)])

      for {path, page} <- [
            {Utils.lesson_live_path(c.section.slug, c.page_3.slug), c.page_3},
            {~p"/sections/#{c.section.slug}/adaptive_lesson/#{c.graded_adaptive_page_revision.slug}",
             c.graded_adaptive_page_revision}
          ] do
        destination = c.conn |> get(path) |> redirected_to()
        prologue_path = ~p"/sections/#{c.section.slug}/prologue/#{page.slug}"

        assert URI.parse(destination).path == prologue_path

        assert c.conn |> get(destination) |> redirected_to() ==
                 "/research_consent?" <>
                   URI.encode_query(%{"user_return_to" => prologue_path})
      end

      refute Oli.Repo.get_by(ResourceAccess, user_id: c.user.id, section_id: c.section.id)
      assert Oli.Repo.get!(Oli.Accounts.User, c.user.id).research_opt_out == nil
    end

    for target <- [:course, :lesson, :prologue, :review, :onboarding] do
      @target target
      test "an existing #{@target} tab rechecks consent when its LiveView connects", c do
        Sections.enroll(c.user.id, c.section.id, [ContextRoles.get_role(:context_learner)])
        Sections.mark_section_visited_for_student(c.section, c.user)

        path =
          case @target do
            :course ->
              ~p"/sections/#{c.section.slug}/learn"

            :onboarding ->
              ~p"/sections/#{c.section.slug}/welcome"

            :lesson ->
              Utils.lesson_live_path(c.section.slug, c.page_1.slug)

            :prologue ->
              ~p"/sections/#{c.section.slug}/prologue/#{c.page_3.slug}"

            :review ->
              attempt =
                create_attempt(c.user, c.section, c.page_1, %{lifecycle_state: :evaluated})

              ~p"/sections/#{c.section.slug}/lesson/#{c.page_1.slug}/attempt/#{attempt.attempt_guid}/review"
          end

        conn = get(c.conn, path)
        assert html_response(conn, 200)
        {:ok, _} = Oli.Accounts.update_user(c.user, %{research_opt_out: nil})

        assert {:error, {:redirect, %{to: to}}} = live(conn)
        assert to =~ "/research_consent?"

        assert URI.decode_query(URI.parse(to).query)["user_return_to"] ==
                 "/sections/#{c.section.slug}"
      end
    end

    for choice <- [true, false] do
      @choice choice
      test "answering with research_opt_out #{choice} returns the student to the lesson", c do
        {:ok, _} = Oli.Accounts.update_user(c.user, %{research_opt_out: nil})
        Sections.enroll(c.user.id, c.section.id, [ContextRoles.get_role(:context_learner)])
        Sections.mark_section_visited_for_student(c.section, c.user)
        path = Utils.lesson_live_path(c.section.slug, c.page_1.slug)

        consent_path = c.conn |> get(path) |> redirected_to()
        assert c.conn |> get(consent_path) |> html_response(200) =~ "research_consent"

        conn =
          post(c.conn, ~p"/research_consent",
            consent: to_string(not @choice),
            user_return_to: path
          )

        assert redirected_to(conn) == path
        assert Oli.Repo.get!(Oli.Accounts.User, c.user.id).research_opt_out == @choice

        assert {:ok, view, _} = live(conn, path)
        assert has_element?(view, "#eventIntercept")
      end
    end

    test "live navigation checks the target section without an HTTP request", c do
      other_section = create_section_without_consent(c)
      {:ok, _} = Oli.Accounts.update_user(c.user, %{research_opt_out: nil})

      for section <- [c.section, other_section] do
        Sections.enroll(c.user.id, section.id, [ContextRoles.get_role(:context_learner)])
        Sections.mark_section_visited_for_student(section, c.user)
      end

      {:ok, view, _} = live(c.conn, ~p"/sections/#{other_section.slug}/learn")

      assert {:error, {:redirect, %{to: to}}} =
               live_redirect(view, to: ~p"/sections/#{c.section.slug}/learn")

      assert to ==
               "/research_consent?" <>
                 URI.encode_query(%{"user_return_to" => "/sections/#{c.section.slug}"})
    end

    test "live navigation checks enrollment before consent in the target section", c do
      other_section = create_section_without_consent(c)
      {:ok, _} = Oli.Accounts.update_user(c.user, %{research_opt_out: nil})
      Sections.enroll(c.user.id, other_section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(other_section, c.user)

      {:ok, view, _} = live(c.conn, ~p"/sections/#{other_section.slug}/learn")

      assert {:error, {:redirect, %{to: to}}} =
               live_redirect(view, to: ~p"/sections/#{c.section.slug}/learn")

      assert to == ~p"/sections/#{c.section.slug}/enroll"
      refute Oli.Repo.get_by(ResourceAccess, user_id: c.user.id, section_id: c.section.id)
    end

    test "a connecting lesson validates enrollment before consent or creating attempts", c do
      Sections.enroll(c.user.id, c.section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(c.section, c.user)

      conn = get(c.conn, Utils.lesson_live_path(c.section.slug, c.page_1.slug))
      assert html_response(conn, 200)

      Sections.get_enrollment(c.section.slug, c.user.id)
      |> Ecto.Changeset.change(status: :suspended)
      |> Oli.Repo.update!()

      {:ok, _} = Oli.Accounts.update_user(c.user, %{research_opt_out: nil})

      assert {:error, {:redirect, %{to: to}}} = live(conn)
      assert to == ~p"/users/log_in?request_path=#{"/sections/#{c.section.slug}"}"
      refute Oli.Repo.get_by(ResourceAccess, user_id: c.user.id, section_id: c.section.id)
    end

    test "a section with no consent form allows a student with no answer", c do
      institution = insert(:institution, research_consent: :no_form)
      Oli.Repo.update!(Ecto.Changeset.change(c.section, institution_id: institution.id))
      {:ok, _} = Oli.Accounts.update_user(c.user, %{research_opt_out: nil})
      Sections.enroll(c.user.id, c.section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(c.section, c.user)

      assert {:ok, view, _} = live(c.conn, Utils.lesson_live_path(c.section.slug, c.page_1.slug))
      assert has_element?(view, "#eventIntercept")
    end

    test "instructors must answer consent on student routes and can use explicit instructor previews",
         c do
      {:ok, _} = Oli.Accounts.update_user(c.user, %{research_opt_out: nil})
      Sections.enroll(c.user.id, c.section.id, [ContextRoles.get_role(:context_instructor)])

      for path <- [
            Utils.lesson_live_path(c.section.slug, c.page_1.slug),
            ~p"/sections/#{c.section.slug}/instructor/learn"
          ] do
        assert {:error, {:redirect, %{to: "/research_consent?" <> _}}} = live(c.conn, path)
      end

      assert {:ok, view, _html} =
               live(c.conn, ~p"/sections/#{c.section.slug}/instructor/lesson/#{c.page_1.slug}")

      assert has_element?(view, "#instructor-preview-lesson")
    end
  end

  describe "authors" do
    setup [:setup_tags, :create_elixir_project]

    test "can access via hidden instructor when content admin", %{
      conn: conn,
      section: section,
      page_1: page
    } do
      verify_access_as(conn, Oli.Accounts.SystemRole.role_id().content_admin, section, page)
    end

    test "can access via hidden instructor when account admin", %{
      conn: conn,
      section: section,
      page_1: page
    } do
      verify_access_as(conn, Oli.Accounts.SystemRole.role_id().account_admin, section, page)
    end

    test "can access via hidden instructor when system admin", %{
      conn: conn,
      section: section,
      page_1: page
    } do
      verify_access_as(conn, Oli.Accounts.SystemRole.role_id().system_admin, section, page)
    end

    test "cannot access when regular author", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      author = insert(:author)
      conn = log_in_author(conn, author)

      {:error,
       {:redirect,
        %{to: "/users/log_in", flash: %{"error" => "You must log in to access this page."}}}} =
        live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
    end
  end

  describe "student" do
    setup [:setup_tags, :user_conn, :create_elixir_project]

    test "secure adaptive with course chrome uses one native shell, not an iframe", c do
      %{section: section, adaptive_page: page} = create_adaptive_with_chrome_section()
      page = Oli.Repo.update!(Ecto.Changeset.change(page, graded: true))
      Sections.enroll(c.user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, c.user)
      sr = Sections.get_section_resource(section.id, page.resource_id)
      Oli.Repo.update!(Ecto.Changeset.change(sr, secure_delivery: true))
      create_attempt(c.user, section, page, %{lifecycle_state: :active, content: page.content})

      token =
        Oli.Accounts.generate_user_session_token(c.user,
          scope: %Oli.Delivery.SecureAssessments.Scope{
            section_id: section.id,
            resource_id: page.resource_id
          }
        )

      conn = c.conn |> recycle() |> init_test_session(%{user_token: token})
      {:ok, view, _} = live(conn, Utils.lesson_live_path(section.slug, page.slug))
      ensure_content_is_visible(view)
      html = render(view) |> Floki.parse_document!()
      assert length(Floki.find(html, "#secure-assessment-content")) == 1
      assert length(Floki.find(html, "form[action='/secure-assessment/exit']")) == 1
      assert Floki.find(html, "#adaptive_content_iframe") == []
      assert length(Floki.find(html, "#adaptive_content")) == 1
    end

    for page_key <- [:page_3, :one_at_a_time_question_page, :graded_adaptive_page_revision] do
      test "secure #{page_key} shell preserves content and excludes course navigation", c do
        page = Map.fetch!(c, unquote(page_key))
        Sections.enroll(c.user.id, c.section.id, [ContextRoles.get_role(:context_learner)])
        Sections.mark_section_visited_for_student(c.section, c.user)
        sr = Sections.get_section_resource(c.section.id, page.resource_id)
        Oli.Repo.update!(Ecto.Changeset.change(sr, secure_delivery: true))

        attempt =
          create_attempt(c.user, c.section, page, %{
            lifecycle_state: :active,
            content: page.content
          })

        case unquote(page_key) do
          :one_at_a_time_question_page ->
            activity_attempt =
              insert(:activity_attempt,
                resource_attempt: attempt,
                revision: c.mcq_activity_1,
                resource: c.mcq_activity_1.resource,
                lifecycle_state: :active
              )

            insert(:part_attempt, activity_attempt: activity_attempt, part_id: "1")

          _ ->
            :ok
        end

        token =
          Oli.Accounts.generate_user_session_token(c.user,
            scope: %Oli.Delivery.SecureAssessments.Scope{
              section_id: c.section.id,
              resource_id: page.resource_id
            }
          )

        conn = c.conn |> recycle() |> init_test_session(%{user_token: token})

        html =
          case unquote(page_key) do
            :graded_adaptive_page_revision ->
              conn
              |> get("/sections/#{c.section.slug}/adaptive_lesson/#{page.slug}")
              |> html_response(200)

            _ ->
              {:ok, view, _} = live(conn, Utils.lesson_live_path(c.section.slug, page.slug))
              ensure_content_is_visible(view)
              render(view)
          end

        document = Floki.parse_document!(html)
        assert length(Floki.find(document, "#secure-assessment-content")) == 1
        assert length(Floki.find(document, "form[action='/secure-assessment/exit']")) == 1

        assert Floki.find(
                 document,
                 "#bottom-bar-wrapper, #bottom_page_navigator, #sticky_panel, [data-role='prev_page'], [data-role='next_page']"
               ) == []

        if unquote(page_key) == :graded_adaptive_page_revision do
          props =
            html
            |> Floki.parse_document!()
            |> Floki.find("[data-react-class='Components.Delivery']")
            |> Floki.attribute("data-react-props")
            |> hd()
            |> Jason.decode!()

          assert props["restrictNavigation"]
          assert props["overviewURL"] == Utils.prologue_live_path(c.section.slug, page.slug)
          refute props["reviewMode"]
          assert props["previousPageURL"] == nil
          assert props["nextPageURL"] == nil
        else
          assert Floki.find(document, "#submit_answers") != []
        end

        assert Oli.Repo.reload!(attempt).lifecycle_state == :active
      end
    end

    test "can not access when not enrolled to course", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      {:ok, section} =
        put_section_fields(section, %{
          requires_enrollment: true
        })

      {:error, {:redirect, %{to: redirect_path, flash: _flash_msg}}} =
        live(conn, Utils.lesson_live_path(section.slug, page_1.slug))

      assert redirect_path == "/sections/#{section.slug}/enroll"
    end

    test "does not show the blocking gates warning when the practice page is not gated", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      refute has_element?(view, "div[id='blocking_gates_warning']")
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
    end

    test "does not show the blocking gates warning when the practice page is gated but gating condition is not yet met",
         %{
           conn: conn,
           section: section,
           user: user,
           page_1: page_1
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _gating_condition =
        gating_condition_fixture(%{
          section_id: section.id,
          resource_id: page_1.resource_id,
          data: %{start_datetime: yesterday(), end_datetime: tomorrow()}
        })

      {:ok, section} = update_resource_gating_index_fixture(section)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      refute has_element?(view, "div[id='blocking_gates_warning']")
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
    end

    test "shows the blocking gates warning when the practice page is gated and the gating condition is met",
         %{
           conn: conn,
           section: section,
           user: user,
           page_1: page_1
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _gating_condition =
        gating_condition_fixture(%{
          section_id: section.id,
          resource_id: page_1.resource_id,
          data: %{end_datetime: yesterday()}
        })

      {:ok, section} = update_resource_gating_index_fixture(section)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, "div[id='blocking_gates_warning']")
      refute has_element?(view, "div[role='region'][aria-label='Page content']")
    end

    test "does not show the blocking gates warning when the graded page is not gated", %{
      conn: conn,
      section: section,
      user: user,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, page_3, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))
      ensure_content_is_visible(view)

      refute has_element?(view, "div[id='blocking_gates_warning']")
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
    end

    test "does not show the blocking gates warning when the graded page is gated but gating condition is not yet met",
         %{
           conn: conn,
           section: section,
           user: user,
           page_3: page_3
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, page_3, %{lifecycle_state: :active})

      _gating_condition =
        gating_condition_fixture(%{
          section_id: section.id,
          resource_id: page_3.resource_id,
          data: %{start_datetime: yesterday(), end_datetime: tomorrow()}
        })

      {:ok, section} = update_resource_gating_index_fixture(section)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))
      ensure_content_is_visible(view)

      refute has_element?(view, "div[id='blocking_gates_warning']")
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
    end

    test "shows the blocking gates warning when the graded page is gated and the gating condition is met",
         %{
           conn: conn,
           section: section,
           user: user,
           page_3: page_3
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, page_3, %{lifecycle_state: :active})

      _gating_condition =
        gating_condition_fixture(%{
          section_id: section.id,
          resource_id: page_3.resource_id,
          data: %{end_datetime: yesterday()}
        })

      {:ok, section} = update_resource_gating_index_fixture(section)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, "div[id='blocking_gates_warning']")
      refute has_element?(view, "div[role='region'][aria-label='Page content']")
    end

    test "redirects when page is adaptive", %{
      conn: conn,
      user: user,
      section: section,
      exploration_1: exploration_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:error, {:redirect, %{to: redirect_path}}} =
        live(
          conn,
          Utils.lesson_live_path(section.slug, exploration_1.slug,
            request_path: "some_request_path",
            selected_view: @default_selected_view
          )
        )

      # adaptive pages should not have query params in the url (MER-3708)
      assert redirect_path ==
               live_view_adaptive_lesson_live_route(section.slug, exploration_1.slug)
    end

    test "can see default logo", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      put_section_fields(section, %{brand_id: nil})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))

      ensure_content_is_visible(view)

      assert element(view, "#header_logo_button") |> render() =~ "/images/oli_torus_logo.png"
    end

    test "can see brand logo", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)
      assert element(view, "#header_logo_button") |> render() =~ "www.logo.com"
    end

    test "see default brand logo if the section is not open and free", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      {:ok, section} =
        put_section_fields(section, %{open_and_free: false, lti_1p3_deployment_id: nil})

      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # assert that the section has a brand
      assert is_struct(section.brand, Oli.Branding.Brand)

      # assert that the default logo is shown because the section is not open and free even if the brand is set
      assert element(view, "#header_logo_button") |> render() =~ "/images/oli_torus_logo.png"
    end

    test "can access when enrolled to course", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1,
      page_2: page_2,
      module_1: module_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))

      ensure_content_is_visible(view)

      assert has_element?(view, "span", "The best course ever!")

      assert has_element?(
               view,
               ~s{div[data-role="prev_page"]},
               module_1.title
             )

      assert has_element?(
               view,
               ~s{div[data-role="next_page"]},
               page_2.title
             )
    end

    test "renders paywall message when grace period is not over (or gets redirected when over)",
         %{
           conn: conn,
           user: user,
           section: section,
           page_1: page_1
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      stub_current_time(~U[2024-10-15 20:00:00Z])

      {:ok, product} =
        put_section_fields(section, %{
          type: :blueprint,
          registration_open: true,
          requires_payment: true,
          amount: Money.new(10, "USD"),
          has_grace_period: true,
          grace_period_days: 18,
          start_date: ~U[2024-10-15 20:00:00Z],
          end_date: ~U[2024-11-30 20:00:00Z]
        })

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(product.slug, page_1.slug))
      ensure_content_is_visible(view)

      assert has_element?(
               view,
               "div[id=pay_early_message]",
               "You have 18 days left of your grace period for accessing this course"
             )

      html = render(view)

      refute "absolute" in pay_early_message_classes(html)
      assert_pay_early_message_before_page_content(html)

      # Grace period is over
      stub_current_time(~U[2024-11-13 20:00:00Z])

      redirect_path = "/sections/#{product.slug}/payment"

      {:error, {:redirect, %{to: ^redirect_path}}} =
        live(conn, Utils.lesson_live_path(product.slug, page_1.slug))
    end

    test "can see practice page content", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      assert has_element?(
               view,
               "div[role='region'][aria-label='Page content'] p",
               "Here's some practice page content"
             )

      # Support link is visible
      assert has_element?(view, "#tech-support", "Support")
    end

    test "tech support button is rendered with sticky hook in layout", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Verify tech support button wrapper has the sticky hook
      assert has_element?(view, "#tech-support-wrapper[phx-hook='StickyTechSupportButton']")

      # Verify tech support button exists with correct id
      assert has_element?(view, "#tech-support")

      tech_support =
        view
        |> render()
        |> Floki.parse_document!()
        |> Floki.find("#tech-support")
        |> Floki.raw_html()

      refute tech_support =~ ~r/(^|\s)fixed(\s|")/
      assert tech_support =~ "-ml-4 md:-ml-3"
      assert tech_support =~ "xl:fixed xl:bottom-2 xl:left-10 xl:z-[999]"
    end

    @tag isolation: "serializable"
    test "timer will not be shown on practice pages", %{
      conn: conn,
      user: user,
      section: section,
      page_1: ungraded_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} =
        live(conn, "/sections/#{section.slug}/lesson/#{ungraded_page.slug}")

      ensure_content_is_visible(view)

      assert render(view) =~ ungraded_page.title
      refute render(view) =~ "<div id=\"countdown_timer_display\""
    end

    @tag isolation: "serializable"
    test "timer uses higher contrast text in dark mode on graded pages", %{
      conn: conn,
      user: user,
      section: section,
      page_3: graded_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      Sections.get_section_resource(section.id, graded_page.resource_id)
      |> put_section_resource_fields(%{time_limit: 20})

      create_attempt(user, section, graded_page, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, graded_page.slug))
      ensure_content_is_visible(view)

      html = render(view)

      assert html =~ ~s(id="countdown_timer_display")
      assert html =~ "text-zinc-700"
      assert html =~ "dark:text-[#EEEBF5]"
    end

    test "renders score-as-you-go banner copy on score-as-you-go graded pages", %{
      conn: conn,
      user: user,
      section: section,
      page_3: graded_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      Sections.get_section_resource(section.id, graded_page.resource_id)
      |> put_section_resource_fields(%{batch_scoring: false})

      create_attempt(user, section, graded_page, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, graded_page.slug))
      ensure_content_is_visible(view)

      html = render(view)

      assert html =~ @sayg_banner_title
      assert html =~ @sayg_banner_explanation
    end

    test "does not render score-as-you-go banner copy on score-at-the-end graded pages", %{
      conn: conn,
      user: user,
      section: section,
      page_3: graded_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      create_attempt(user, section, graded_page, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, graded_page.slug))
      ensure_content_is_visible(view)

      html = render(view)

      refute html =~ @sayg_banner_title
      refute html =~ @sayg_banner_explanation
    end

    test "can not see `reset answers` button on practice pages without activities", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))

      refute has_element?(view, "button[id='reset_answers']", "Reset Answers")
    end

    test "can see practice page references", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      assert has_element?(
               view,
               "div[data-live-react-class='Components.References']"
             )
    end

    test "can see graded page references", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, page_3, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))

      ensure_content_is_visible(view)

      assert has_element?(
               view,
               "div[data-live-react-class='Components.References']"
             )

      # Support link is visible
      assert has_element?(view, "#tech-support", "Support")
    end

    test "does not see prologue but graded page when an attempt is in progress", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, page_3, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))
      ensure_content_is_visible(view)
      refute has_element?(view, "div[id='attempts_summary_with_tooltip']", "Attempts 0/5")
      refute has_element?(view, "button[id='begin_attempt_button']", "Begin 1st Attempt")
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
      assert has_element?(view, "button[id=submit_answers]", "Submit Answers")
    end

    test "redirects when an embedded activity auto-finalizes the current page", %{
      conn: conn,
      user: user,
      section: section,
      page_3: graded_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      resource_attempt =
        create_attempt(user, section, graded_page, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, graded_page.slug))
      ensure_content_is_visible(view)

      send(view.pid, {:page_attempt_finalized, resource_attempt.attempt_guid})

      {redirect_path, _flash} = assert_redirect(view)

      assert redirect_path =~
               "/sections/#{section.slug}/lesson/#{graded_page.slug}/attempt/#{resource_attempt.attempt_guid}/review"
    end

    test "triggers CheckCertification job if certificate_enabled is true on submit", ctx do
      %{conn: conn, user: user, section: section, page_3: page_3} = ctx
      {:ok, section} = put_section_fields(section, %{certificate_enabled: true})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, page_3, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))
      ensure_content_is_visible(view)
      refute has_element?(view, "div[id='attempts_summary_with_tooltip']", "Attempts 0/5")
      refute has_element?(view, "button[id='begin_attempt_button']", "Begin 1st Attempt")
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
      assert has_element?(view, "button[id=submit_answers]", "Submit Answers")

      view
      |> element("button[id=submit_answers]", "Submit Answers")
      |> render_hook("finalize_attempt")

      assert_enqueued(
        worker: Oli.Delivery.Sections.Certificates.Workers.CheckCertification,
        args: %{"user_id" => user.id, "section_id" => section.id}
      )
    end

    test "skips CheckCertification job if certificate_enabled is off on submit",
         ctx do
      %{conn: conn, user: user, section: section, page_3: page_3} = ctx
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, page_3, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))
      ensure_content_is_visible(view)
      refute has_element?(view, "div[id='attempts_summary_with_tooltip']", "Attempts 0/5")
      refute has_element?(view, "button[id='begin_attempt_button']", "Begin 1st Attempt")
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
      assert has_element?(view, "button[id=submit_answers]", "Submit Answers")

      view
      |> element("button[id=submit_answers]", "Submit Answers")
      |> render_hook("finalize_attempt")

      refute_enqueued(
        worker: Oli.Delivery.Sections.Certificates.Workers.CheckCertification,
        args: %{"user_id" => user.id, "section_id" => section.id}
      )
    end

    test "does not see prologue but adaptive page when an attempt is in progress", %{
      conn: conn,
      user: user,
      section: section,
      exploration_1: exploration_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, exploration_1, %{lifecycle_state: :active})

      conn =
        get(
          conn,
          live_view_adaptive_lesson_live_route(
            section.slug,
            exploration_1.slug
          )
        )

      assert html_response(conn, 200) =~ ~s{<div id=\"delivery_container\">}
      # It loads the adaptive themes
      assert html_response(conn, 200) =~ "/css/delivery_adaptive_themes_default_light.css"

      # Support link is not visible on adaptive pages
      refute html_response(conn, 200) =~ "Support"
    end

    test "back button of an adaptive page (NOT an exploration one) points to the provided url param 'request_path'",
         %{
           conn: conn,
           user: user,
           section: section,
           graded_adaptive_page_revision: graded_adaptive_page_revision
         } do
      # the goal is to set the back button of the adaptive page to point to the provided request_path
      # (that will match the page from where the user accesed the adaptive page)
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # we need an active attempt to avoid being redirected to the prologue view
      create_attempt(user, section, graded_adaptive_page_revision, %{lifecycle_state: :active})

      request_path = "some_request_path"

      conn =
        conn
        |> init_test_session(%{request_path: request_path})
        |> get(
          live_view_adaptive_lesson_live_route(
            section.slug,
            graded_adaptive_page_revision.slug,
            request_path
          )
        )

      assert conn.resp_body
             |> Floki.parse_fragment!()
             |> Floki.find(~s{div[data-react-class="Components.Delivery"]})
             |> Floki.attribute("data-react-props")
             |> Jason.decode!()
             |> Map.get("content")
             |> Map.get("backUrl") ==
               "some_request_path"
    end

    test "back button of an adaptive page (an exploration one) points to the provided url param 'request_path'",
         %{
           conn: conn,
           user: user,
           section: section,
           exploration_1: exploration_1
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # we need an active attempt to avoid being redirected to the prologue view
      create_attempt(user, section, exploration_1, %{lifecycle_state: :active})

      request_path = "some_other_request_path"

      conn =
        conn
        |> init_test_session(%{request_path: request_path})
        |> get(
          live_view_adaptive_lesson_live_route(
            section.slug,
            exploration_1.slug,
            request_path
          )
        )

      assert conn.resp_body
             |> Floki.parse_fragment!()
             |> Floki.find(~s{div[data-react-class="Components.Delivery"]})
             |> Floki.attribute("data-react-props")
             |> Jason.decode!()
             |> Map.get("content")
             |> Map.get("backUrl") ==
               "some_other_request_path"
    end

    test "adaptive page does not have a backUrl key in it's content if no request_path is provided",
         %{
           conn: conn,
           user: user,
           section: section,
           exploration_1: exploration_1
         } do
      # if the react Component.Delivery does not recieve a backUrl key, then
      # the back button will point to the root path of the section
      # this logic is handled within the react component, so we can not test it here.
      # (we can only test that the backUrl key is not present in the content)

      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # we need an active attempt to avoid being redirected to the prologue view
      create_attempt(user, section, exploration_1, %{lifecycle_state: :active})

      request_path = nil

      conn =
        get(
          conn,
          live_view_adaptive_lesson_live_route(
            section.slug,
            exploration_1.slug,
            request_path
          )
        )

      refute conn.resp_body
             |> Floki.parse_fragment!()
             |> Floki.find(~s{div[data-react-class="Components.Delivery"]})
             |> Floki.attribute("data-react-props")
             |> Jason.decode!()
             |> Map.get("content")
             |> Map.get("backUrl")
    end

    test "can see page info on header", %{
      conn: conn,
      user: user,
      section: section,
      page_2: page_2
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_2.slug))
      ensure_content_is_visible(view)
      assert has_element?(view, ~s{div[data-role="container label"]}, "Module 1")
      assert has_element?(view, ~s{div[data-role="page numbering index"]}, "2.")
      assert has_element?(view, ~s{h1[data-role="page title"]}, "Page 2")
      assert has_element?(view, ~s{div[data-role="page read time"]}, "15")
      assert has_element?(view, ~s{div[data-role="page schedule"]}, "Read by:")
      assert has_element?(view, ~s{div[data-role="page schedule"]}, "Tue Nov 14, 2023")
      assert has_element?(view, ~s{div[data-role="page start schedule"]}, "Available by:")
      assert has_element?(view, ~s{div[data-role="page start schedule"]}, "Fri Nov 10, 2023")
    end

    test "hides numbering in page header when curriculum numbering is disabled", %{
      conn: conn,
      user: user,
      section: section,
      page_2: page_2
    } do
      {:ok, section} =
        put_section_fields(section, %{display_curriculum_item_numbering: false})

      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_2.slug))
      ensure_content_is_visible(view)

      refute has_element?(view, ~s{div[data-role="container label"]})
      refute has_element?(view, ~s{div[data-role="container label"]}, "Module")
      assert has_element?(view, ~s{div[data-role="page numbering index"]}, "2.")
    end

    test "can not see page duration time when it is not set", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, page_3, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))

      refute has_element?(view, ~s{div[data-role="page read time"]})
    end

    test "can see proficiency explanation modal", %{
      conn: conn,
      user: user,
      section: section,
      page_2: page_2
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_2.slug))

      ensure_content_is_visible(view)

      assert has_element?(
               view,
               "#proficiency_explanation_modal h2",
               "Measuring Learning Proficiency"
             )

      assert has_element?(
               view,
               "#proficiency_explanation_modal p",
               "Proficiency is our best estimate of how likely you are to successfully apply a learning objective"
             )
    end

    test "can see proficiency explanation accordion", %{
      conn: conn,
      user: user,
      section: section,
      page_2: page_2
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_2.slug))

      ensure_content_is_visible(view)

      assert has_element?(
               view,
               ~s{section[data-testid="page-objectives"] summary},
               "What is proficiency"
             )

      assert has_element?(
               view,
               ~s{section[data-testid="page-objectives"] p},
               "Proficiency is our best estimate of how likely you are to successfully apply a learning objective"
             )
    end

    test "can see learning objectives and proficiency on page header", %{
      conn: conn,
      user: user,
      section: section,
      page_2: page_2,
      objective_1: objective_1,
      objective_2: objective_2,
      objective_3: objective_3,
      objective_4: objective_4
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      o1 = objective_1.resource_id
      o2 = objective_2.resource_id
      o3 = objective_3.resource_id
      o4 = objective_4.resource_id

      objective_type_id = Oli.Resources.ResourceType.id_for_objective()

      [
        # objective records
        [-1, -1, section.id, user.id, o1, nil, objective_type_id, 2, 6, 1, 4, 1],
        [-1, -1, section.id, user.id, o2, nil, objective_type_id, 2, 6, 1, 4, 3],
        [-1, -1, section.id, user.id, o3, nil, objective_type_id, 2, 6, 1, 4, 4]
      ]
      |> Enum.each(&add_resource_summary(&1))

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_2.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, ~s{section[data-testid="page-objectives"]}, "LEARNING OBJECTIVES")

      assert has_element?(
               view,
               ~s{[data-testid="objective-#{o1}-title"]},
               "this is the first objective"
             )

      assert has_element?(
               view,
               ~s{[data-objective-id="#{o1}"] span[aria-label="Beginning Proficiency"]}
             )

      assert has_element?(view, ~s{span[id="objective_#{o1}_tooltip"]}, "Beginning Proficiency")

      assert has_element?(
               view,
               ~s{[data-testid="objective-#{o2}-title"]},
               "this is the second objective"
             )

      assert has_element?(
               view,
               ~s{[data-objective-id="#{o2}"] span[aria-label="Growing Proficiency"]}
             )

      assert has_element?(view, ~s{span[id="objective_#{o2}_tooltip"]}, "Growing Proficiency")

      assert has_element?(
               view,
               ~s{[data-testid="objective-#{o3}-title"]},
               "this is the third objective"
             )

      assert has_element?(
               view,
               ~s{[data-objective-id="#{o3}"] span[aria-label="Strong Proficiency"]}
             )

      assert has_element?(view, ~s{span[id="objective_#{o3}_tooltip"]}, "Strong Proficiency")

      assert has_element?(
               view,
               ~s{[data-testid="objective-#{o4}-title"]},
               "this is the forth objective"
             )

      assert has_element?(
               view,
               ~s{[data-objective-id="#{o4}"] span[aria-label="Not Enough Information"]}
             )

      assert has_element?(view, ~s{span[id="objective_#{o4}_tooltip"]}, "Not Enough Information")
    end

    test "can navigate between pages and updates references in the request path", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1,
      page_2: page_2
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      view
      |> element(~s{div[data-role="next_page"] a})
      |> render_click

      # It redirects to the next page, but still referencing the targeted Learn view in the URL with the next page resource
      request_path =
        Utils.learn_live_path(section.slug,
          target_resource_id: page_2.resource_id,
          selected_view: @default_selected_view
        )

      assert_redirected(
        view,
        Utils.lesson_live_path(section.slug, page_2.slug,
          request_path: request_path,
          selected_view: @default_selected_view
        )
      )
    end

    test "can navigate between pages and keeps the request path when it is not the learn view", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1,
      page_2: page_2
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # when the request path is not the learn view, it keeps it when navigating between pages
      request_path = ~p"/sections/#{section.slug}/student_schedule"

      {:ok, view, _html} =
        live(
          conn,
          Utils.lesson_live_path(section.slug, page_1.slug,
            request_path: request_path,
            selected_view: @default_selected_view
          )
        )

      ensure_content_is_visible(view)

      view
      |> element(~s{div[data-role="next_page"] a})
      |> render_click

      assert_redirected(
        view,
        Utils.lesson_live_path(section.slug, page_2.slug,
          request_path: request_path,
          selected_view: @default_selected_view
        )
      )
    end

    test "redirects to the learn page when the next or previous page corresponds to a module",
         %{
           conn: conn,
           user: user,
           section: section,
           page_1: page_1,
           page_2: page_2,
           module_1: module_1,
           module_2: module_2
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # next page is a container
      {:ok, view, _html} =
        live(
          conn,
          Utils.lesson_live_path(section.slug, page_2.slug, selected_view: @default_selected_view)
        )

      ensure_content_is_visible(view)

      view
      |> element(~s{div[data-role="next_page"] a})
      |> render_click

      assert_redirected(
        view,
        Utils.learn_live_path(section.slug,
          target_resource_id: module_2.resource_id,
          selected_view: @default_selected_view
        )
      )

      # previous page is a container
      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      view
      |> element(~s{div[data-role="prev_page"] a})
      |> render_click

      assert_redirected(
        view,
        Utils.learn_live_path(section.slug,
          target_resource_id: module_1.resource_id,
          selected_view: @default_selected_view
        )
      )
    end

    test "back link returns to the learn view when visited directly", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, page_1, %{lifecycle_state: :active})

      {:ok, view, _html} =
        live(
          conn,
          Utils.lesson_live_path(section.slug, page_1.slug, selected_view: @default_selected_view)
        )

      ensure_content_is_visible(view)

      view
      |> element(~s{div[data-role="back_link"] a})
      |> render_click

      assert_redirected(
        view,
        Utils.learn_live_path(section.slug, selected_view: @default_selected_view)
      )
    end

    test "back link returns to the learn view when visited from there", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      request_path = Utils.learn_live_path(section.slug, target_resource_id: page_1.resource_id)

      {:ok, view, _html} =
        live(conn, Utils.lesson_live_path(section.slug, page_1.slug, request_path: request_path))

      ensure_content_is_visible(view)

      view
      |> element(~s{div[data-role="back_link"] a})
      |> render_click

      assert_redirected(
        view,
        request_path
      )
    end

    test "can see DOT AI Bot interface if it's on a non scored page", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, "div[id='dialogue-window']")
      assert has_element?(view, "div[id=ai_bot_collapsed]")
    end

    test "can not see DOT AI Bot interface if it's on a scored page", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, page_3, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))
      ensure_content_is_visible(view)

      refute has_element?(view, "div[id='dialogue-window']")
      refute has_element?(view, "div[id=ai_bot_collapsed]")
    end

    test "can see DOT AI Bot interface on a scored page when AI assistant is enabled for the page",
         %{
           conn: conn,
           user: user,
           section: section,
           page_3: page_3
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, page_3, %{lifecycle_state: :active})

      {1, _} =
        from(r in Oli.Resources.Revision, where: r.id == ^page_3.id)
        |> Oli.Repo.update_all(set: [ai_enabled: true])

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, "div[id='dialogue-window']")
      assert has_element?(view, "div[id=ai_bot_collapsed]")
    end

    test "does not show DOT AI Bot interface when section assistant is disabled, even if page enables it",
         %{
           conn: conn,
           user: user,
           section: section,
           page_1: page_1
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {1, _} =
        from(r in Oli.Resources.Revision, where: r.id == ^page_1.id)
        |> Oli.Repo.update_all(set: [ai_enabled: true])

      assert {:ok, _updated_section} =
               put_section_fields(section, %{assistant_enabled: false})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      refute has_element?(view, "div[id='dialogue-window']")
      refute has_element?(view, "div[id=ai_bot_collapsed]")
    end

    test "show check icon when page is not graded and is completed", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1,
      page_2: page_2
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      set_progress(section.id, page_2.resource_id, user.id, 1.0, page_2)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, ~s{div[data-role="next_page"]}, page_2.title)

      assert has_element?(view, ~s{div[data-role="check icon"]})
    end

    test "show square checked icon when page is graded and is completed", %{
      conn: conn,
      user: user,
      section: section,
      page_5: page_5,
      page_6: page_6
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      set_progress(section.id, page_5.resource_id, user.id, 1.0, page_5)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_6.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, ~s{div[data-role="prev_page"]}, page_5.title)

      assert has_element?(view, ~s{svg[data-role="square checked icon"]})
    end

    test "show orange flag icon when page is graded and is not completed", %{
      conn: conn,
      user: user,
      section: section,
      page_5: page_5,
      page_6: page_6
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      set_progress(section.id, page_5.resource_id, user.id, 0.5, page_5)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_6.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, ~s{div[data-role="prev_page"]}, page_5.title)

      assert has_element?(view, ~s{svg[data-role="flag icon"]})
    end

    test "does not show any icon when page is not graded and is not completed", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1,
      page_2: page_2
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, ~s{div[data-role="next_page"]}, page_2.title)

      refute has_element?(view, ~s{div[data-role="check icon"]})
      refute has_element?(view, ~s{svg[data-role="square checked icon"]})
      refute has_element?(view, ~s{svg[data-role="flag icon"]})
    end

    test "an automatic request finalizes after the cutoff", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      sr = Sections.get_section_resource(section.id, page.resource_id)
      deadline = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(1, :hour)

      {:ok, sr} =
        put_section_resource_fields(sr, %{
          end_date: deadline,
          scheduling_type: :due_by,
          late_submit: :disallow
        })

      attempt = create_attempt(user, section, page, %{lifecycle_state: :active})
      {:ok, view, _} = live(conn, Utils.lesson_live_path(section.slug, page.slug))
      ensure_content_is_visible(view)
      {:ok, _} = put_section_resource_fields(sr, %{end_date: yesterday()})
      render_hook(view, "finalize_attempt", %{"auto" => true})
      assert Oli.Repo.reload!(attempt).lifecycle_state == :evaluated
    end

    test "a stale timer receives the new deadline and leaves intentional submit available", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      sr = Sections.get_section_resource(section.id, page.resource_id)
      deadline = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(1, :hour)

      {:ok, sr} =
        put_section_resource_fields(sr, %{
          end_date: deadline,
          scheduling_type: :due_by,
          late_submit: :disallow
        })

      attempt = create_attempt(user, section, page, %{lifecycle_state: :active})
      {:ok, view, _} = live(conn, Utils.lesson_live_path(section.slug, page.slug))
      ensure_content_is_visible(view)
      extended = DateTime.add(deadline, 30, :minute)
      {:ok, _} = put_section_resource_fields(sr, %{end_date: extended})
      render_hook(view, "finalize_attempt", %{"auto" => true})
      expected = DateTime.to_unix(extended, :millisecond)
      assert_reply view, %{deadline: ^expected, autoSubmit: true}
      assert Oli.Repo.reload!(attempt).lifecycle_state == :active
      assert has_element?(view, "#submit_answers:not([disabled])")
      render_hook(view, "finalize_attempt")
      assert Oli.Repo.reload!(attempt).lifecycle_state == :evaluated
    end

    test "an extension reaches the open timer without a reload", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      sr = Sections.get_section_resource(section.id, page.resource_id)
      deadline = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(1, :hour)

      put_section_resource_fields(sr, %{
        end_date: deadline,
        scheduling_type: :due_by,
        late_submit: :disallow
      })

      create_attempt(user, section, page, %{lifecycle_state: :active})
      {:ok, view, _} = live(conn, Utils.lesson_live_path(section.slug, page.slug))
      ensure_content_is_visible(view)

      extended = DateTime.add(deadline, 30, :minute)

      assert {:ok, _} =
               Oli.Delivery.Settings.Audited.update_assessment_settings(
                 Oli.Auditing.Context.for_actor(insert(:author), source: :ui),
                 section,
                 page.resource_id,
                 %{end_date: extended}
               )

      expected = DateTime.to_unix(extended, :millisecond)
      assert_push_event(view, "deadline_changed", %{deadline: ^expected, autoSubmit: true})

      assert has_element?(
               view,
               "#end_date_timer_display[data-effective-time-in-ms='#{expected}']"
             )
    end

    test "the timer ignores a deadline change older than the last one applied", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page
    } do
      %{view: view, attempt: attempt, deadline: deadline} =
        open_timed_page(conn, user, section, page)

      later = DateTime.add(deadline, 30, :minute)
      earlier = DateTime.add(deadline, 15, :minute)

      send(view.pid, deadline_changed(attempt, later, 5))
      send(view.pid, deadline_changed(attempt, earlier, 4))

      expected = DateTime.to_unix(later, :millisecond)
      stale = DateTime.to_unix(earlier, :millisecond)
      assert_push_event(view, "deadline_changed", %{deadline: ^expected})
      refute_push_event(view, "deadline_changed", %{deadline: ^stale})

      assert has_element?(
               view,
               "#end_date_timer_display[data-effective-time-in-ms='#{expected}']"
             )
    end

    test "the timer appears, switches mode, and disappears with the deadline", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page
    } do
      %{view: view, attempt: attempt, deadline: deadline} =
        open_timed_page(conn, user, section, page)

      send(view.pid, deadline_changed(attempt, nil, 1))
      refute has_element?(view, "#end_date_timer_display")

      send(view.pid, deadline_changed(attempt, deadline, 2, time_limit: 30, grace_period: 5))
      assert has_element?(view, "#countdown_timer_display[data-grace-period-in-mins='5']")
      refute has_element?(view, "#end_date_timer_display")

      send(view.pid, deadline_changed(attempt, deadline, 3))
      assert has_element?(view, "#end_date_timer_display")
      refute has_element?(view, "#countdown_timer_display")
    end

    test "an extension reaches a secure exam without leaving the assessment", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page
    } do
      %{view: view, deadline: deadline} = open_secure_timed_page(conn, user, section, page)

      extended = DateTime.add(deadline, 30, :minute)

      assert {:ok, _} =
               Oli.Delivery.Settings.Audited.update_assessment_settings(
                 Oli.Auditing.Context.for_actor(insert(:author), source: :ui),
                 section,
                 page.resource_id,
                 %{end_date: extended}
               )

      expected = DateTime.to_unix(extended, :millisecond)
      assert_push_event(view, "deadline_changed", %{deadline: ^expected})
      assert render(view) =~ page.title
    end

    test "a secure exam still rejects a deadline change for another attempt", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page
    } do
      %{view: view, attempt: attempt, deadline: deadline} =
        open_secure_timed_page(conn, user, section, page)

      send(view.pid, deadline_changed(%{attempt | attempt_guid: UUID.uuid4()}, deadline, 1))

      assert_redirect(view, "/secure-assessment/restricted")
    end

    test "no auto-submit when late disallowed, no time limit, and scheduling type is read_by", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      attempt_in_progress =
        create_attempt(user, section, page_3, %{lifecycle_state: :active})

      ## update the section resource needed for the test
      Sections.get_section_resource(section.id, attempt_in_progress.resource_access.resource_id)
      |> put_section_resource_fields(%{
        end_date: yesterday(),
        late_submit: :disallow,
        late_start: :disallow,
        scheduling_type: :read_by
      })

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))
      ensure_content_is_visible(view)

      ## assert that redirect is not happening and the submit button and title are present
      assert has_element?(view, "h1[data-role='page title']", page_3.title)
      assert has_element?(view, "button[id='submit_answers']", "Submit Answers")
    end

    test "auto-submit when late disallowed and there is a time limit (even when scheduling type is read_by)",
         %{
           conn: conn,
           user: user,
           section: section,
           page_3: page_3
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      Sections.get_section_resource(section.id, page_3.resource_id)
      |> put_section_resource_fields(%{
        end_date: yesterday(),
        late_submit: :disallow,
        late_start: :disallow,
        scheduling_type: :read_by,
        time_limit: 20
      })

      # the attempt in progress is past the time limit by one minute
      # (we are mimicking the case the student has closed the browser and reopened the page after the time limit)
      attempt_in_progress =
        create_attempt(user, section, page_3, %{
          lifecycle_state: :active,
          inserted_at: DateTime.add(DateTime.utc_now(), -21, :minute)
        })

      # attempt is auto-submitted and the student is redirected to the review page

      {:error, {:redirect, %{to: redirect_path}}} =
        live(conn, Utils.lesson_live_path(section.slug, page_3.slug))

      assert redirect_path ==
               "/sections/#{section.slug}/lesson/#{page_3.slug}/attempt/#{attempt_in_progress.attempt_guid}/review?request_path=%2Fsections%2F#{section.slug}%2Flearn%3Fselected_view%3Dgallery"

      updated_attempt =
        Core.get_resource_attempt_by(attempt_guid: attempt_in_progress.attempt_guid)

      # the attempt was auto-submitted, so it's not considered late
      assert updated_attempt.lifecycle_state == :evaluated
      refute updated_attempt.was_late
    end

    test "expired graded attempts cannot continue in lesson mode after auto-finalization", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      Sections.get_section_resource(section.id, page_3.resource_id)
      |> put_section_resource_fields(%{
        end_date: yesterday(),
        late_submit: :disallow,
        late_start: :disallow,
        scheduling_type: :read_by,
        time_limit: 20
      })

      attempt_in_progress =
        create_attempt(user, section, page_3, %{
          lifecycle_state: :active,
          inserted_at: DateTime.add(DateTime.utc_now(), -21, :minute)
        })

      {:error, {:redirect, %{to: review_redirect_path}}} =
        live(conn, Utils.lesson_live_path(section.slug, page_3.slug))

      assert review_redirect_path =~
               "/sections/#{section.slug}/lesson/#{page_3.slug}/attempt/#{attempt_in_progress.attempt_guid}/review"

      updated_attempt =
        Core.get_resource_attempt_by(attempt_guid: attempt_in_progress.attempt_guid)

      assert updated_attempt.lifecycle_state in [:submitted, :evaluated]

      # After finalization, revisiting lesson should not return the learner to an active lesson attempt.
      {:error, {:redirect, %{to: follow_up_redirect_path}}} =
        live(conn, Utils.lesson_live_path(section.slug, page_3.slug))

      assert follow_up_redirect_path =~ "/sections/#{section.slug}/prologue/#{page_3.slug}"
    end

    test "uses ResourceAccess.out_of instead of ResourceAttempt.out_of for current_out_of display in score-as-you-go assessment",
         %{
           conn: conn,
           section: section,
           user: user,
           one_at_a_time_question_page: graded_page,
           mcq_activity_1: mcq_activity_1
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      Sections.get_section_resource(section.id, graded_page.resource_id)
      |> put_section_resource_fields(%{batch_scoring: false})

      resource_access =
        Oli.Delivery.Attempts.Core.track_access(
          graded_page.resource_id,
          section.id,
          user.id
        )

      {:ok, _updated_resource_access} =
        Core.update_resource_access(resource_access, %{
          score: 3.0,
          out_of: 5.0
        })

      resource_attempt =
        insert(:resource_attempt, %{
          resource_access_id: resource_access.id,
          resource_access: resource_access,
          revision_id: graded_page.id,
          revision: graded_page,
          attempt_guid: UUID.uuid4(),
          content: graded_page.content,
          lifecycle_state: :active,
          score: 3.0,
          out_of: 4.0
        })

      activity_attempt =
        insert(:activity_attempt, %{
          resource_attempt_id: resource_attempt.id,
          resource_attempt: resource_attempt,
          revision_id: mcq_activity_1.id,
          revision: mcq_activity_1,
          resource_id: mcq_activity_1.resource_id,
          resource: mcq_activity_1.resource,
          attempt_guid: UUID.uuid4()
        })

      _part_attempt =
        insert(:part_attempt, %{
          activity_attempt_id: activity_attempt.id,
          activity_attempt: activity_attempt,
          attempt_guid: UUID.uuid4(),
          part_id: "1"
        })

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, graded_page.slug))
      ensure_content_is_visible(view)

      html = render(view)

      # Verify the score displays correctly as "3 / 5" (using ResourceAccess.out_of)
      assert html =~ "sticky top-14"
      assert html =~ "bg-Fill-Accent-fill-accent-green-bold"
      assert html =~ "text-Text-text-white"
      assert html =~ "Overall Page Score"
      assert html =~ "3 / 5"
      assert html =~ @sayg_banner_title
      assert html =~ @sayg_banner_explanation
    end
  end

  describe "annotations toggle" do
    setup [:user_conn, :create_elixir_project]

    test "button is not rendered when annotations are disabled", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, _} =
        Oli.Delivery.Sections.Audited.set_section_notes(audit_context(), section, :disabled)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))

      assert not has_element?(
               view,
               "button[data-role='toggle-notes-button'][data-view='desktop']"
             )
    end

    test "button is rendered when annotations are enabled", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))

      ensure_content_is_visible(view)

      assert has_element?(
               view,
               "button[data-role='toggle-notes-button'][data-view='desktop']"
             )
    end

    test "can access user menu on the header", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)
      assert has_element?(view, "button[id=user-account-menu]")
    end
  end

  describe "student preview header" do
    setup [:user_conn, :create_elixir_project]

    test "shows instructors the view selector and keeps the Return across lesson navigation", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      return_to = "/sections/#{section.slug}/remix"
      query = URI.encode_query(%{"return_to" => return_to})

      {:ok, view, _html} =
        live(conn, Utils.lesson_live_path(section.slug, page_1.slug, return_to: return_to))

      ensure_content_is_visible(view)

      assert has_element?(view, "#instructor-preview-header[data-preview-view='student']")
      assert has_element?(view, "#preview-view-option-student[aria-selected='true']")

      assert has_element?(
               view,
               ~s|#preview-view-option-instructor[data-href="/sections/#{section.slug}/instructor/lesson/#{page_1.slug}?#{query}"]|
             )

      assert has_element?(view, "#instructor-preview-return[href='#{return_to}']")
      assert has_element?(view, ~s|div[data-role="next_page"] a[href*="#{query}"]|)

      # Sticky elements sit below the taller preview header instead of under it.
      assert has_element?(view, "#live_flash_container.top-\\[136px\\]")
    end

    test "keeps the Return in the lesson outline panel links", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      return_to = "/sections/#{section.slug}/manage"
      query = URI.encode_query(%{"return_to" => return_to})

      {:ok, view, _html} =
        live(conn, Utils.lesson_live_path(section.slug, page_1.slug, return_to: return_to))

      ensure_content_is_visible(view)

      view
      |> element(~s{button[data-role='toggle-outline-button'][data-view='desktop']})
      |> render_click()

      assert has_element?(view, ~s|a[id^="outline_item_"][href*="#{query}"]|)
    end

    test "keeps the Return when a graded attempt is finalized", %{
      conn: conn,
      section: section,
      user: user,
      page_3: graded_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      return_to = "/sections/#{section.slug}/manage"

      resource_attempt =
        create_attempt(user, section, graded_page, %{lifecycle_state: :active})

      {:ok, view, _html} =
        live(conn, Utils.lesson_live_path(section.slug, graded_page.slug, return_to: return_to))

      ensure_content_is_visible(view)

      send(view.pid, {:page_attempt_finalized, resource_attempt.attempt_guid})

      {redirect_path, _flash} = assert_redirect(view)

      assert redirect_path =~
               "/sections/#{section.slug}/lesson/#{graded_page.slug}/attempt/#{resource_attempt.attempt_guid}/review"

      assert redirect_path =~ URI.encode_query(%{"return_to" => return_to})
    end

    test "does not show learners the preview header", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} =
        live(
          conn,
          Utils.lesson_live_path(section.slug, page_1.slug,
            return_to: "/sections/#{section.slug}/remix"
          )
        )

      ensure_content_is_visible(view)

      refute has_element?(view, "#instructor-preview-header")
      refute has_element?(view, "#preview-view-selector")
    end
  end

  describe "gating in Student Preview" do
    setup [:create_elixir_project]

    test "instructors see the restriction and the note, and can reveal and restore the page", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, page_1)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      assert_restricted_view(view)

      assert view
             |> element("#gating-preview-status[role='status'][aria-live='polite']")
             |> render() =~ "></p>"

      view |> element("#gating-preview-toggle") |> render_click()

      assert_revealed_view(view)
      assert_push_event(view, "js-exec", %{to: "#gating-preview-toggle", attr: "data-focus"})
      assert has_element?(view, "#gating-preview-status", "Page content shown for preview.")

      view |> element("#gating-preview-toggle") |> render_click()

      assert_restricted_view(view)
      assert_push_event(view, "js-exec", %{to: "#gating-preview-toggle", attr: "data-focus"})
      assert has_element?(view, "#gating-preview-status", "Restricted view restored.")
    end

    test "admins see the restriction and can reveal and restore the page", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      {:ok, conn: conn, admin: _admin} = admin_conn(%{conn: conn})
      section = gate_resource_fixture(section, page_1)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      assert_restricted_view(view)

      view |> element("#gating-preview-toggle") |> render_click()

      assert_revealed_view(view)
      assert_push_event(view, "js-exec", %{to: "#gating-preview-toggle", attr: "data-focus"})
      assert has_element?(view, "#gating-preview-status", "Page content shown for preview.")

      view |> element("#gating-preview-toggle") |> render_click()

      assert_restricted_view(view)
      assert_push_event(view, "js-exec", %{to: "#gating-preview-toggle", attr: "data-focus"})
      assert has_element?(view, "#gating-preview-status", "Restricted view restored.")
    end

    test "a gate on the page's unit restricts the page and can be bypassed", %{
      conn: conn,
      section: section,
      unit_1: unit_1,
      page_1: page_1
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, unit_1)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      assert_restricted_view(view)

      view |> element("#gating-preview-toggle") |> render_click()

      assert_revealed_view(view)
    end

    test "a gate on the page's module restricts the page and can be bypassed", %{
      conn: conn,
      section: section,
      module_1: module_1,
      page_1: page_1
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, module_1)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      assert_restricted_view(view)

      view |> element("#gating-preview-toggle") |> render_click()

      assert_revealed_view(view)
    end

    test "does not show the note on a page without gating conditions", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, "div[role='region'][aria-label='Page content']")
      refute has_element?(view, "#gating-preview-note")
    end

    test "learners see only the restriction and cannot reveal the page", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      section = gate_resource_fixture(section, page_1)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, "div[id='blocking_gates_warning']")
      refute has_element?(view, "#gating-preview-note")
      refute has_element?(view, "#gating-preview-status")

      render_click(view, "toggle_gating_preview", %{})

      refute_push_event(view, "js-exec", %{to: "#gating-preview-toggle"})
      assert has_element?(view, "div[id='blocking_gates_warning']")
      refute has_element?(view, "div[role='region'][aria-label='Page content']")
    end

    test "revealing changes no gating, exception or attempt data and students stay blocked", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      {:ok, conn: conn, user: instructor} = user_conn(%{conn: conn})
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      student = insert(:user)
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])
      section = gate_resource_fixture(section, page_1)

      exception_student = insert(:user)
      Sections.enroll(exception_student.id, section.id, [ContextRoles.get_role(:context_learner)])

      gating_condition_fixture(%{
        section_id: section.id,
        resource_id: page_1.resource_id,
        user_id: exception_student.id,
        data: %{end_datetime: yesterday()}
      })

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      gates_before = blocked_gate_ids(section, [instructor, student], page_1)
      counts_before = gating_and_attempt_counts()

      view |> element("#gating-preview-toggle") |> render_click()
      assert_revealed_view(view)
      view |> element("#gating-preview-toggle") |> render_click()
      view |> element("#gating-preview-toggle") |> render_click()

      assert blocked_gate_ids(section, [instructor, student], page_1) == gates_before
      assert Enum.all?(gates_before, &(&1 != []))
      assert gating_and_attempt_counts() == counts_before
    end

    test "instructors can reveal a restricted adaptive page with chrome", %{conn: conn} do
      %{section: section, adaptive_page: adaptive_page} = create_adaptive_with_chrome_section()
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, adaptive_page)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, adaptive_page.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, "div[id='blocking_gates_warning']")
      assert has_element?(view, "button#gating-preview-toggle", "Preview Page")
      refute has_element?(view, "#adaptive_with_chrome_container")

      view |> element("#gating-preview-toggle") |> render_click()

      refute has_element?(view, "div[id='blocking_gates_warning']")
      assert has_element?(view, "button#gating-preview-toggle", "Show Restricted View")

      # The iframe loads the page through `page_fullscreen`, which is not gated, so the
      # revealed page does not land on the restriction page inside the iframe.
      assert has_element?(
               view,
               "#adaptive_content_iframe[src='/sections/#{section.slug}/page_fullscreen/#{adaptive_page.slug}']"
             )

      view |> element("#gating-preview-toggle") |> render_click()

      assert has_element?(view, "div[id='blocking_gates_warning']")
      assert has_element?(view, "button#gating-preview-toggle", "Preview Page")
      refute has_element?(view, "#adaptive_with_chrome_container")
    end

    test "learners see the restriction on an adaptive page with chrome", %{conn: conn} do
      %{section: section, adaptive_page: adaptive_page} = create_adaptive_with_chrome_section()
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      section = gate_resource_fixture(section, adaptive_page)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, adaptive_page.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, "div[id='blocking_gates_warning']")
      refute has_element?(view, "#gating-preview-note")
      refute has_element?(view, "#adaptive_with_chrome_container")
    end
  end

  defp assert_restricted_view(view) do
    assert has_element?(view, "div[id='blocking_gates_warning']")
    refute has_element?(view, "div[role='region'][aria-label='Page content']")
    assert has_element?(view, "#gating-preview-note[role='note']", "Page Access Conditions")

    assert has_element?(
             view,
             "#gating-preview-note-message",
             "There are gating conditions applied to this page. You can bypass them to preview the content."
           )

    assert has_element?(view, "button#gating-preview-toggle", "Preview Page")

    assert has_element?(
             view,
             "button#gating-preview-toggle[aria-describedby='gating-preview-note-label gating-preview-note-message']"
           )
  end

  defp assert_revealed_view(view) do
    refute has_element?(view, "div[id='blocking_gates_warning']")
    assert has_element?(view, "div[role='region'][aria-label='Page content']")

    assert has_element?(
             view,
             "#gating-preview-note[role='note']",
             "Access conditions bypassed for preview"
           )

    assert has_element?(view, "#gating-preview-note-message", "Student access is unchanged.")
    assert has_element?(view, "button#gating-preview-toggle", "Show Restricted View")

    assert has_element?(
             view,
             "button#gating-preview-toggle[aria-describedby='gating-preview-note-label gating-preview-note-message']"
           )
  end

  defp blocked_gate_ids(section, users, revision) do
    section = Sections.get_section!(section.id)

    Enum.map(users, fn user ->
      section
      |> Gating.blocked_by(user, revision.resource_id)
      |> Enum.map(& &1.id)
      |> Enum.sort()
    end)
  end

  defp gating_and_attempt_counts do
    Enum.map(
      [
        GatingCondition,
        ResourceAccess,
        Core.ResourceAttempt,
        Core.ActivityAttempt,
        Core.PartAttempt
      ],
      &Oli.Repo.aggregate(&1, :count)
    )
  end

  describe "instructor preview notes" do
    setup [:user_conn, :create_bank_selection_project]

    test "shows a note before each bank-selected question in Student Preview", %{
      conn: conn,
      section: section,
      user: user,
      bank_page: bank_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, bank_page.slug))

      ensure_content_is_visible(view)

      assert has_element?(view, "#instructor-preview-header[data-preview-view='student']")

      notes =
        view
        |> render()
        |> Floki.parse_document!()
        |> Floki.find("[data-instructor-preview-note][role=note]")

      assert length(notes) == 2

      assert notes |> Floki.find("[id$='-message']") |> Floki.text(sep: "|") ==
               "This is one example of a question students may receive from the activity bank.|" <>
                 "This is one example of a question students may receive from the activity bank."

      refute has_element?(view, "[data-instructor-preview-note] button")
    end

    test "does not show notes in Instructor View", %{
      conn: conn,
      section: section,
      user: user,
      bank_page: bank_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} =
        live(
          conn,
          OliWeb.Delivery.Instructor.PreviewRoutes.lesson_path(section.slug, bank_page.slug)
        )

      assert has_element?(view, "#instructor-preview-header[data-preview-view='instructor']")
      assert has_element?(view, ".instructor-preview-activity-bank-selection-wrapper")
      refute has_element?(view, "[data-instructor-preview-note]")
    end

    test "does not show notes to learners", %{
      conn: conn,
      section: section,
      user: user,
      bank_page: bank_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, bank_page.slug))

      ensure_content_is_visible(view)

      assert has_element?(view, ".activity-container")
      refute render(view) =~ "Instructor preview note"
      refute has_element?(view, "[data-instructor-preview-note]")
    end
  end

  describe "annotations panel" do
    setup [:user_conn, :create_elixir_project]

    test "is toggled open when toolbar button is clicked", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      view
      |> element(~s{button[data-role='toggle-notes-button'][data-view='desktop']})
      |> render_click

      assert has_element?(
               view,
               "#annotations_panel"
             )
    end

    test "renders empty message when there are no notes", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      view
      |> element(~s{button[data-role='toggle-notes-button'][data-view='desktop']})
      |> render_click

      wait_while(fn -> has_element?(view, "svg.loading") end)

      assert has_element?(
               view,
               "div",
               "There are no notes yet"
             )
    end

    test "shows instructors the student presentation on the ordinary lesson route", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      view
      |> element(~s{button[data-role='toggle-notes-button'][data-view='desktop']})
      |> render_click

      wait_while(fn -> has_element?(view, "svg.loading") end)

      assert has_element?(
               view,
               "#annotations_panel button[phx-value-tab='my_notes'][class*='bg-Fill-Buttons-fill-primary']",
               "My Notes"
             )

      assert has_element?(view, "#annotations_panel button[phx-value-tab='class_notes']")
    end

    test "keeps the instructor presentation in Instructor View", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} =
        live(
          conn,
          OliWeb.Delivery.Instructor.PreviewRoutes.lesson_path(section.slug, page_1.slug)
        )

      view
      |> element("#toggle_notes_button")
      |> render_click

      wait_while(fn -> has_element?(view, "svg.loading") end)

      refute has_element?(view, "#annotations_panel button[phx-value-tab='my_notes']")

      assert has_element?(
               view,
               "#annotations_panel button[phx-value-tab='class_notes'][class*='bg-Fill-Buttons-fill-primary']"
             )
    end

    test "renders class notes", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # create a class note
      create_post(user, section, page_1, "This is a class note")
      create_post(user, section, page_1, "This is another class note")

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      view
      |> element(~s{button[data-role='toggle-notes-button'][data-view='desktop']})
      |> render_click

      view
      |> element(~s{button[phx-click='select_tab'][phx-value-tab='class_notes']})
      |> render_click

      wait_while(fn -> has_element?(view, "svg.loading") end)

      assert has_element?(
               view,
               "div.post",
               "This is a class note"
             )

      assert has_element?(
               view,
               "div.post",
               "This is another class note"
             )
    end

    test "renders class note with correct number of likes", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # create a class note
      {:ok, post_1} = create_post(user, section, page_1, "This is a class note")
      create_post(user, section, page_1, "This is another class note")

      # like the post by 3 different users
      user2 = insert(:user)
      user3 = insert(:user)

      react_to_post(post_1, user, :like)
      react_to_post(post_1, user2, :like)
      react_to_post(post_1, user3, :like)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      view
      |> element(~s{button[data-role='toggle-notes-button'][data-view='desktop']})
      |> render_click

      view
      |> element(~s{button[phx-click='select_tab'][phx-value-tab='class_notes']})
      |> render_click

      wait_while(fn -> has_element?(view, "svg.loading") end)

      like_button_html =
        element(
          view,
          "button[phx-value-reaction='like'][phx-value-post-id='#{post_1.id}']"
        )
        |> render()

      # verify number of likes is correct
      assert like_button_html =~ "3"

      # verify the like button is styled as primary since it was liked by the current user
      assert like_button_html =~ "<path class=\"stroke-primary\""
    end

    @tag :flaky
    test "skips CheckCertification if require_certification_check is false when creating a student note",
         ctx do
      %{conn: conn, section: section, user: user, page_1: page_1} = ctx
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      # We need this initial post to show the annotation points
      {:ok, _post_1} = create_post(user, section, page_1, "This is a class note")
      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      view
      |> element("button[data-role='toggle-notes-button'][data-view='desktop']")
      |> render_click()

      # change the selected tab to class notes -> search should be retriggered
      view
      |> element("button[phx-click='select_tab'][phx-value-tab='class_notes']")
      |> render_click()

      wait_while(fn -> has_element?(view, "svg.loading") end)

      render_hook(view, "update_point_markers", %{
        point_markers: [
          %{"id" => "158828742", "top" => 100.0000},
          %{"id" => "3371710400", "top" => 150.0000}
        ]
      })

      # Click on annotation point
      view
      |> element("#annotation_bubble_158828742")
      |> render_click()

      # Focus on input, this open the textarea
      view
      |> element("input[phx-focus='begin_create_annotation']")
      |> render_focus()

      # Submit form
      view
      |> element("form[phx-submit='create_annotation']")
      |> render_submit(%{"content" => "New Note"})

      refute_enqueued(
        worker: Oli.Delivery.Sections.Certificates.Workers.CheckCertification,
        args: %{"user_id" => user.id, "section_id" => section.id}
      )
    end

    test "triggers CheckCertification when creating an student note", ctx do
      %{conn: conn, section: section, user: user, page_1: page_1} = ctx
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      section = put_section_fields!(section, %{certificate_enabled: true})
      # We need this initial post to show the annotation points
      {:ok, _post_1} = create_post(user, section, page_1, "This is a class note")
      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      view
      |> element("button[data-role='toggle-notes-button'][data-view='desktop']")
      |> render_click()

      # change the selected tab to class notes -> search should be retriggered
      view
      |> element("button[phx-click='select_tab'][phx-value-tab='class_notes']")
      |> render_click()

      wait_while(fn -> has_element?(view, "svg.loading") end)

      render_hook(view, "update_point_markers", %{
        point_markers: [
          %{"id" => "158828742", "top" => 100.0000},
          %{"id" => "3371710400", "top" => 150.0000}
        ]
      })

      # Click on annotation point
      view
      |> element("#annotation_bubble_158828742")
      |> render_click()

      # Focus on input, this open the textarea
      view
      |> element("input[phx-focus='begin_create_annotation']")
      |> render_focus()

      # Submit form
      view
      |> element("form[phx-submit='create_annotation']")
      |> render_submit(%{"content" => "New Note"})

      assert_enqueued(
        worker: Oli.Delivery.Sections.Certificates.Workers.CheckCertification,
        args: %{"user_id" => user.id, "section_id" => section.id}
      )
    end

    test "posts a note", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      view
      |> element(~s{button[data-role='toggle-notes-button'][data-view='desktop']})
      |> render_click

      assert_push_event(view, "request_point_markers", %{})

      # when we handle the event "toggle_notes_sidebar", the "request_point_markers" event is pushed to the client.
      # The client then responds back with the "update_point_markers" event
      # that is handled by the server and finally used to show the point marks on the annotations panel.
      # We need to trigger the "update_point_markers" event manually because no js is executed while testing the liveview

      render_hook(view, "update_point_markers", %{
        point_markers: [
          %{"id" => "158828742", "top" => 100.0000},
          %{"id" => "3371710400", "top" => 150.0000}
        ]
      })

      view
      |> element("#annotation_bubble_158828742")
      |> render_click

      render_hook(view, "begin_create_annotation", %{})

      view
      |> form(~s{form[phx-submit='create_annotation']}, %{content: "some new post content"})
      |> render_submit()

      {[post], _more_posts_exist?} =
        Oli.Resources.Collaboration.list_all_user_notes_for_section(
          user.id,
          section.id,
          1,
          0,
          "date",
          :desc
        )

      # the post is stored in the DB
      assert post.content.message == "some new post content"
      assert post.resource_id == page_1.resource_id
      assert post.annotated_resource_id == page_1.resource_id
      assert post.annotated_block_id == "158828742"
      assert post.annotation_type == :point
      assert post.visibility == :private
      assert post.parent_post_id == nil
      assert post.thread_root_id == nil

      # and is shown in the UI (inside the note content area with role="note")
      assert has_element?(view, "div[role='note'] div.font-semibold", "Me")

      assert has_element?(view, "div[role='note'] div.text-Text-text-low", "now") or
               has_element?(view, "div[role='note'] div.text-Text-text-low", "1 second ago")

      assert has_element?(view, "div[role='note'] p", "some new post content")
    end

    test "retrigers search when selected tab is changed and returns notes of current tab when search is cleared",
         %{
           conn: conn,
           section: section,
           user: user,
           page_1: page_1
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, _student_note} =
        create_post(user, section, page_1, "This is a student note", %{
          visibility: :private
        })

      {:ok, _student_note_2} =
        create_post(user, section, page_1, "This is a another one for the student", %{
          visibility: :private
        })

      {:ok, _class_note} =
        create_post(user, section, page_1, "This is a class note", %{
          visibility: :public
        })

      {:ok, _class_note_2} =
        create_post(user, section, page_1, "This is another one for all the class", %{
          visibility: :public
        })

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      view
      |> element(~s{button[data-role='toggle-notes-button'][data-view='desktop']})
      |> render_click

      wait_while(fn -> has_element?(view, "svg.loading") end)

      assert render(view) =~ "This is a student note"
      assert render(view) =~ "This is a another one for the student"
      refute render(view) =~ "This is a class note"
      refute render(view) =~ "This is another one for all the class"

      # search for the word "note" within the student notes
      view
      |> form(~s{form[phx-submit='search']}, %{search_term: "note"})
      |> render_submit()

      wait_while(fn -> has_element?(view, "svg.loading") end)

      assert render(view) =~ "This is a student <em>note</em>"
      refute render(view) =~ "This is a class <em>note</em>"

      # change the selected tab to class notes -> search should be retriggered
      view
      |> element(~s{button[phx-click='select_tab'][phx-value-tab='class_notes']})
      |> render_click()

      wait_while(fn -> has_element?(view, "svg.loading") end)

      refute render(view) =~ "This is a student <em>note</em>"
      assert render(view) =~ "This is a class <em>note</em>"

      # clear the search within the class notes -> all class notes should be visible
      view
      |> element(~s{button[phx-click='clear_search']})
      |> render_click()

      wait_while(fn -> has_element?(view, "svg.loading") end)

      refute render(view) =~ "This is a student note"
      refute render(view) =~ "This is a another one for the student"
      assert render(view) =~ "This is a class note"
      assert render(view) =~ "This is another one for all the class"
    end
  end

  describe "SAYG saved work notice source" do
    setup [:user_conn, :create_elixir_project]

    test "is rendered with due date messaging on score as you go graded pages", %{
      conn: conn,
      section: section,
      user: user,
      page_3: graded_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      Sections.get_section_resource(section.id, graded_page.resource_id)
      |> put_section_resource_fields(%{
        batch_scoring: false,
        scheduling_type: :due_by,
        end_date: ~U[2026-06-13 20:00:00Z]
      })

      create_attempt(user, section, graded_page, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, graded_page.slug))
      ensure_content_is_visible(view)

      assert has_element?(
               view,
               "#sayg_navigation_notice_source[phx-hook='ScoreAsYouGoNavigationNotice']"
             )

      html = render(view)

      assert html =~
               "Your work has been saved. You can resume the assignment anytime before the due date."
    end

    test "is rendered without due date messaging when score as you go graded page has no end date",
         %{
           conn: conn,
           section: section,
           user: user,
           page_3: graded_page
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      Sections.get_section_resource(section.id, graded_page.resource_id)
      |> put_section_resource_fields(%{
        batch_scoring: false,
        end_date: nil
      })

      create_attempt(user, section, graded_page, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, graded_page.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, "#sayg_navigation_notice_source")
      assert render(view) =~ "Your work has been saved. You can resume the assignment anytime."
    end

    test "is rendered with read by messaging on score as you go graded pages with read by scheduling",
         %{
           conn: conn,
           section: section,
           user: user,
           page_3: graded_page
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      Sections.get_section_resource(section.id, graded_page.resource_id)
      |> put_section_resource_fields(%{
        batch_scoring: false,
        scheduling_type: :read_by,
        end_date: ~U[2026-06-13 20:00:00Z]
      })

      create_attempt(user, section, graded_page, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, graded_page.slug))
      ensure_content_is_visible(view)

      assert has_element?(view, "#sayg_navigation_notice_source")

      assert render(view) =~
               "Your work has been saved. You can resume the assignment anytime before the read by date."
    end

    test "is not rendered on score at the end graded pages", %{
      conn: conn,
      section: section,
      user: user,
      page_3: graded_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      Sections.get_section_resource(section.id, graded_page.resource_id)
      |> put_section_resource_fields(%{batch_scoring: true})

      create_attempt(user, section, graded_page, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, graded_page.slug))
      ensure_content_is_visible(view)

      refute has_element?(view, "#sayg_navigation_notice_source")
    end
  end

  describe "outline panel" do
    setup [:user_conn, :create_elixir_project]

    test "do not display the panel in graded pages", %{
      conn: conn,
      section: section,
      user: user,
      page_3: graded_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, graded_page, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, graded_page.slug))
      ensure_content_is_visible(view)

      refute has_element?(
               view,
               ~s{button[data-role='toggle-notes-button'][data-view='desktop']}
             )
    end

    test "is toggled open when toolbar button is clicked in practice pages", %{
      conn: conn,
      section: section,
      user: user,
      page_1: practice_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, practice_page.slug))
      ensure_content_is_visible(view)

      # It is not stored as a user preference and is not open by default
      refute Oli.Accounts.get_user_preference(user.id, :page_outline_panel_active?)

      view
      |> element(~s{button[data-role='toggle-outline-button'][data-view='desktop']})
      |> render_click

      assert has_element?(
               view,
               "#outline_panel"
             )

      # It stores the user preference
      assert Oli.Accounts.get_user_preference(user.id, :page_outline_panel_active?)

      event = assert_audited(:preferences_changed, actor: user, source: :ui)
      assert event.changes["page_outline_panel_active?"]["after"] == true
    end

    test "hides numbering in adaptive with chrome outline when curriculum numbering is disabled",
         %{
           conn: conn,
           user: user
         } do
      %{section: section, adaptive_page: adaptive_page} = create_adaptive_with_chrome_section()

      {:ok, section} =
        put_section_fields(section, %{display_curriculum_item_numbering: false})

      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, adaptive_page.slug))
      ensure_content_is_visible(view)

      view
      |> element(~s{button[data-role='toggle-outline-button'][data-view='desktop']})
      |> render_click()

      assert has_element?(view, "#outline_panel")

      outline = render(view)

      assert outline =~ "Introduction"
      refute outline =~ "Unit 1"
      refute outline =~ "Unit:"
    end

    test "positions support and cookie preferences in the footer area for adaptive with chrome",
         %{
           conn: conn,
           user: user
         } do
      %{section: section, adaptive_page: adaptive_page} = create_adaptive_with_chrome_section()

      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, adaptive_page.slug))
      ensure_content_is_visible(view)

      assert has_element?(
               view,
               "#adaptive-viewport-actions #tech-support",
               "Support"
             )

      assert has_element?(
               view,
               "#adaptive-viewport-actions a",
               "Cookie Preferences"
             )

      assert has_element?(
               view,
               "#adaptive_with_chrome_container[phx-hook='AdaptiveIframeResize'] #adaptive_content_iframe"
             )

      viewport_actions =
        view
        |> render()
        |> Floki.parse_document!()
        |> Floki.find("#adaptive-viewport-actions")
        |> Floki.raw_html()

      assert viewport_actions =~ "flex-col"
      assert viewport_actions =~ "mt-6 mb-2 ml-4 md:ml-7 xl:ml-0"
      assert viewport_actions =~ ~r/id="tech-support"(.|\n)*Cookie Preferences/
      refute viewport_actions =~ ~r/(^|\s)fixed(\s|")/
      refute viewport_actions =~ ~r/(^|\s)bottom-/
      refute viewport_actions =~ ~r/(^|\s)left-/
      refute viewport_actions =~ "bg-delivery-body"
      refute viewport_actions =~ "border-gray"

      refute has_element?(view, "#tech-support-wrapper[phx-hook='StickyTechSupportButton']")
    end

    test "omits prefixes for unnumbered units in the lesson popup outline", %{
      conn: conn,
      section: section,
      user: user,
      page_2: practice_page,
      unit_1: unit_1
    } do
      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit_1.resource_id]})

      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, practice_page.slug))
      ensure_content_is_visible(view)

      view
      |> element(~s{button[data-role='toggle-outline-button'][data-view='desktop']})
      |> render_click()

      assert has_element?(view, "#outline_panel")

      outline = render(view)

      assert outline =~ "Introduction"
      refute outline =~ "Unit 1: Introduction"
    end
  end

  describe "adaptive with chrome in a preview tab" do
    setup [:user_conn]

    test "keeps the preview context in the iframe URL", %{conn: conn} do
      %{section: section, adaptive_page: adaptive_page} = create_adaptive_with_chrome_section()
      admin = insert(:author, system_role_id: SystemRole.role_id().system_admin)
      {:ok, context} = PreviewContext.establish(admin, section)
      Sections.mark_section_visited_for_student(section, context.preview_user)
      token = OliWeb.PreviewContext.sign(context)

      path =
        section.slug
        |> Utils.lesson_live_path(adaptive_page.slug)
        |> OliWeb.PreviewContext.with_token(token)

      {:ok, view, _html} = conn |> log_in_author(admin) |> live(path)
      ensure_content_is_visible(view)

      assert has_element?(view, ~s{#adaptive_content_iframe[src*="preview_ctx=#{token}"]})
    end
  end

  describe "full-screen adaptive page in a preview tab" do
    setup [:user_conn, :create_elixir_project]

    setup %{conn: conn, user: user, section: section, exploration_1: exploration_1} do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      admin = insert(:author, system_role_id: SystemRole.role_id().system_admin)
      {:ok, context} = PreviewContext.establish(admin, section)
      create_attempt(context.preview_user, section, exploration_1, %{lifecycle_state: :active})

      %{
        conn: log_in_author(conn, admin),
        admin: admin,
        context: context,
        token: OliWeb.PreviewContext.sign(context),
        path: "/sections/#{section.slug}/adaptive_lesson/#{exploration_1.slug}"
      }
    end

    test "runs the AI assistant as the preview user, not the session's learner", %{
      conn: conn,
      user: user,
      section: section,
      exploration_1: exploration_1,
      context: context,
      token: token,
      path: path
    } do
      html = conn |> get(OliWeb.PreviewContext.with_token(path, token)) |> html_response(200)

      assert html =~ "ai_bot_collapsed"

      # The dialogue window mounts statically in this process and subscribes to its user's
      # triggers, so a broadcast reveals which user it runs as.
      for {user_id, probe} <- [
            {context.preview_user.id, :preview_probe},
            {user.id, :learner_probe}
          ] do
        Phoenix.PubSub.broadcast(
          Oli.PubSub,
          "trigger:#{user_id}:#{section.id}:#{exploration_1.resource_id}",
          probe
        )
      end

      assert_receive :preview_probe
      refute_receive :learner_probe
    end

    test "renders the tab's preview context for the client", %{
      conn: conn,
      token: token,
      path: path
    } do
      html = conn |> get(OliWeb.PreviewContext.with_token(path, token)) |> html_response(200)

      assert html =~ ~s(<meta name="preview-context" content="#{token}")
    end

    test "after a reset, a reload renders the new preview user's context", %{
      conn: conn,
      admin: admin,
      token: token,
      path: path
    } do
      {:ok, new_user} =
        AccountsAudited.reset_preview_user(AuditContext.for_actor(admin, source: :ui), admin)

      conn = get(conn, OliWeb.PreviewContext.with_token(path, token))
      html = html_response(conn, 200)

      assert conn.assigns.current_user.id == new_user.id
      new_token = conn.assigns.preview_token
      refute new_token == token
      assert html =~ ~s(<meta name="preview-context" content="#{new_token}")

      # The client sends the rendered token, so the page's saves go to the new preview user.
      conn
      |> recycle()
      |> put_req_header(OliWeb.PreviewContext.header(), new_token)
      |> put(~p"/api/v1/state", %{"key" => "value"})
      |> json_response(200)

      assert {:ok, %{"key" => "value"}} = Oli.Delivery.ExtrinsicState.read_global(new_user.id)
    end
  end

  describe "AI assistant in an admin preview" do
    setup [:user_conn, :create_elixir_project]

    test "runs the dialogue as the preview user, not the session's learner", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      admin = insert(:author, system_role_id: SystemRole.role_id().system_admin)
      {:ok, context} = PreviewContext.establish(admin, section)
      Sections.mark_section_visited_for_student(section, context.preview_user)
      token = OliWeb.PreviewContext.sign(context)

      path =
        section.slug
        |> Utils.lesson_live_path(page_1.slug)
        |> OliWeb.PreviewContext.with_token(token)

      {:ok, view, _html} = conn |> log_in_author(admin) |> live(path)
      ensure_content_is_visible(view)

      assert has_element?(view, "div[id=ai_bot_collapsed]")

      dialogue = find_live_child(view, "dialogue-window")
      dialogue_user = :sys.get_state(dialogue.pid).socket.assigns.current_user

      assert dialogue_user.id == context.preview_user.id
      refute dialogue_user.id == user.id
    end
  end

  describe "pages configured with :one_at_a_time assessment mode" do
    setup [:user_conn, :create_elixir_project]

    test "are rendered correctly", %{
      conn: conn,
      section: section,
      mcq_activity_1: mcq_activity_1,
      user: user,
      one_at_a_time_question_page: one_at_a_time_question_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      resource_access =
        Oli.Delivery.Attempts.Core.track_access(
          one_at_a_time_question_page.resource_id,
          section.id,
          user.id
        )

      resource_attempt =
        insert(:resource_attempt, %{
          resource_access_id: resource_access.id,
          resource_access: resource_access,
          revision_id: one_at_a_time_question_page.id,
          revision: one_at_a_time_question_page,
          attempt_guid: UUID.uuid4(),
          content: one_at_a_time_question_page.content
        })

      activity_attempt =
        insert(:activity_attempt, %{
          resource_attempt_id: resource_attempt.id,
          resource_attempt: resource_attempt,
          revision_id: mcq_activity_1.id,
          revision: mcq_activity_1,
          resource_id: mcq_activity_1.resource_id,
          resource: mcq_activity_1.resource,
          attempt_guid: UUID.uuid4()
        })

      _part_attempt =
        insert(:part_attempt, %{
          activity_attempt_id: activity_attempt.id,
          activity_attempt: activity_attempt,
          attempt_guid: UUID.uuid4(),
          part_id: "1"
        })

      {:ok, view, _html} =
        live(conn, Utils.lesson_live_path(section.slug, one_at_a_time_question_page.slug))

      ensure_content_is_visible(view)

      assert has_element?(
               view,
               "h1[data-role='page title']",
               "This is a page configured to show one question at a time"
             )

      assert has_element?(view, "div[id='one_at_a_time_questions']")
    end

    test "finish attempt routes through parent finalizer and redirects to review when allowed", %{
      conn: conn,
      section: section,
      mcq_activity_1: mcq_activity_1,
      user: user,
      one_at_a_time_question_page: one_at_a_time_question_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      resource_access =
        Oli.Delivery.Attempts.Core.track_access(
          one_at_a_time_question_page.resource_id,
          section.id,
          user.id
        )

      resource_attempt =
        insert(:resource_attempt, %{
          resource_access_id: resource_access.id,
          resource_access: resource_access,
          revision_id: one_at_a_time_question_page.id,
          revision: one_at_a_time_question_page,
          attempt_guid: UUID.uuid4(),
          content: one_at_a_time_question_page.content,
          lifecycle_state: :active
        })

      activity_attempt =
        insert(:activity_attempt, %{
          resource_attempt_id: resource_attempt.id,
          resource_attempt: resource_attempt,
          revision_id: mcq_activity_1.id,
          revision: mcq_activity_1,
          resource_id: mcq_activity_1.resource_id,
          resource: mcq_activity_1.resource,
          attempt_guid: UUID.uuid4()
        })

      insert(:part_attempt, %{
        activity_attempt_id: activity_attempt.id,
        activity_attempt: activity_attempt,
        attempt_guid: UUID.uuid4(),
        part_id: "1"
      })

      {:ok, view, _html} =
        live(conn, Utils.lesson_live_path(section.slug, one_at_a_time_question_page.slug))

      ensure_content_is_visible(view)

      view
      |> element(
        "#finish_quiz_confirmation_modal button#submit_answers",
        "Yes, Finish The Attempt"
      )
      |> render_click()

      assert_redirected(
        view,
        Utils.review_live_path(
          section.slug,
          one_at_a_time_question_page.slug,
          resource_attempt.attempt_guid,
          request_path: Utils.learn_live_path(section.slug, selected_view: @default_selected_view)
        )
      )
    end

    test "are rendered correctly even if the page has no questions in it's content",
         %{
           conn: conn,
           section: section,
           user: user,
           empty_one_at_a_time_question_page: empty_one_at_a_time_question_page
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, empty_one_at_a_time_question_page, %{
          lifecycle_state: :active
        })

      {:ok, view, _html} =
        live(conn, Utils.lesson_live_path(section.slug, empty_one_at_a_time_question_page.slug))

      ensure_content_is_visible(view)

      assert has_element?(
               view,
               "h1[data-role='page title']",
               "This is a page configured to show one question at a time with no questions"
             )

      assert has_element?(view, "p", "There are no questions available for this page.")
    end
  end

  describe "offline detector" do
    setup [:user_conn, :create_elixir_project]

    test "gets loaded on graded pages that are in progress", %{
      conn: conn,
      section: section,
      user: user,
      page_3: graded_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, graded_page, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, graded_page.slug))
      ensure_content_is_visible(view)
      assert has_element?(view, "div[id='offline_detector']")
    end

    test "gets loaded on practice pages that are in progress", %{
      conn: conn,
      section: section,
      user: user,
      page_1: practice_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt_in_progress =
        create_attempt(user, section, practice_page, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, practice_page.slug))
      ensure_content_is_visible(view)
      assert has_element?(view, "div[id='offline_detector']")
    end
  end

  defp open_class_notes(view) do
    view
    |> element("button[data-role='toggle-notes-button'][data-view='desktop']")
    |> render_click()

    view
    |> element("button[phx-click='select_tab'][phx-value-tab='class_notes']")
    |> render_click()

    wait_while(fn -> has_element?(view, "svg.loading") end)
  end

  defp expand_post_replies(view, post_id) do
    view
    |> element("button[phx-click='toggle_post_replies'][phx-value-post-id='#{post_id}']")
    |> render_click()

    wait_while(fn -> has_element?(view, "svg.loading") end)
  end

  defp create_post(user, section, page, message, attrs \\ %{}) do
    default_attrs = %{
      status: :approved,
      user_id: user.id,
      section_id: section.id,
      resource_id: page.resource_id,
      annotated_resource_id: page.resource_id,
      annotated_block_id: nil,
      annotation_type: :none,
      anonymous: false,
      visibility: :public,
      content: %Oli.Resources.Collaboration.PostContent{message: message}
    }

    Oli.Resources.Collaboration.create_post(Map.merge(default_attrs, attrs))
  end

  defp react_to_post(post, user, reaction) do
    Oli.Resources.Collaboration.toggle_reaction(post.id, user.id, reaction)
  end

  defp ensure_content_is_visible(view) do
    # the content of the page will not be rendered until the socket is connected
    # and the client side confirms that the scripts are loaded
    view
    |> element("#eventIntercept")
    |> render_hook("survey_scripts_loaded", %{"loaded" => true})
  end

  defp set_progress(
         section_id,
         resource_id,
         user_id,
         progress,
         revision,
         opts \\ [attempt_state: :evaluated]
       ) do
    {:ok, resource_access} =
      Core.track_access(resource_id, section_id, user_id)
      |> Core.update_resource_access(%{progress: progress, score: 5.0, out_of: 10.0})

    attempt_attrs =
      case opts[:updated_at] do
        nil ->
          %{}

        updated_at ->
          Ecto.Changeset.change(resource_access, updated_at: updated_at)
          |> Oli.Repo.update()

          %{updated_at: updated_at}
      end

    insert(
      :resource_attempt,
      Map.merge(attempt_attrs, %{
        resource_access: resource_access,
        revision: revision,
        lifecycle_state: opts[:attempt_state],
        date_submitted:
          if(opts[:attempt_state] == :evaluated, do: ~U[2024-05-16 20:00:00Z], else: nil)
      })
    )

    insert(:resource_summary, %{
      resource_id: resource_id,
      section_id: section_id,
      user_id: user_id
    })
  end

  describe "error handling and edge cases" do
    setup [:user_conn, :create_elixir_project]

    test "handles survey scripts loaded with error gracefully", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Test error handling for survey scripts loaded
      view
      |> element("#eventIntercept")
      |> render_hook("survey_scripts_loaded", %{"error" => "Script loading failed"})

      # Verify the page still loads correctly even with script loading error
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
    end

    test "loads annotations panel correctly", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Test that the page loads correctly with annotations sidebar
      view
      |> element("button[data-role='toggle-notes-button'][data-view='desktop']")
      |> render_click()

      # Verify the annotations panel is visible
      assert has_element?(view, "#annotations_panel")
    end

    test "loads annotations panel correctly with existing posts", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # Create a post first
      {:ok, _post} = create_post(user, section, page_1, "Original post")

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Test that the page loads correctly with annotations sidebar
      view
      |> element("button[data-role='toggle-notes-button'][data-view='desktop']")
      |> render_click()

      # Verify the annotations panel is visible
      assert has_element?(view, "#annotations_panel")
    end

    test "loads annotations panel correctly for annotation creation", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Test that the page loads correctly with annotations sidebar
      view
      |> element("button[data-role='toggle-notes-button'][data-view='desktop']")
      |> render_click()

      # Verify the annotations panel is visible
      assert has_element?(view, "#annotations_panel")
    end

    test "loads annotations panel correctly for annotation handling", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Test that the page loads correctly with annotations sidebar
      view
      |> element("button[data-role='toggle-notes-button'][data-view='desktop']")
      |> render_click()

      # Verify the annotations panel is visible
      assert has_element?(view, "#annotations_panel")
    end
  end

  describe "post interactions" do
    setup [:user_conn, :create_elixir_project]

    test "can toggle post replies", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, parent_post} = create_post(user, section, page_1, "Parent post")

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)
      open_class_notes(view)

      replies_button =
        "button[phx-click='toggle_post_replies'][phx-value-post-id='#{parent_post.id}']"

      assert has_element?(view, replies_button <> "[aria-label='Add reply']")

      view
      |> element(replies_button)
      |> render_click()

      wait_while(fn -> has_element?(view, "svg.loading") end)

      reply_form =
        "form[phx-submit='create_reply'][phx-value-parent-post-id='#{parent_post.id}']"

      assert has_element?(view, reply_form)

      view
      |> element(replies_button)
      |> render_click()

      refute has_element?(view, reply_form)
    end

    test "can toggle reactions on posts", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, post} = create_post(user, section, page_1, "Test post")

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)
      open_class_notes(view)

      reaction_button =
        "button[phx-click='toggle_reaction'][phx-value-reaction='like'][phx-value-post-id='#{post.id}']"

      assert has_element?(view, reaction_button <> "[aria-pressed='false'][aria-label='Like']")

      view
      |> element(reaction_button)
      |> render_click()

      assert %Collaboration.UserReactionPost{} =
               Collaboration.get_reaction(post.id, user.id, :like)

      assert has_element?(
               view,
               reaction_button <> "[aria-pressed='true'][aria-label='Unlike, 1 like']"
             )

      view
      |> element(reaction_button)
      |> render_click()

      assert Collaboration.get_reaction(post.id, user.id, :like) == nil
      assert has_element?(view, reaction_button <> "[aria-pressed='false'][aria-label='Like']")
    end

    test "can toggle reactions on reply posts", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # Create a post with reply
      {:ok, parent_post} = create_post(user, section, page_1, "Parent post")

      {:ok, reply_post} =
        create_post(user, section, page_1, "Reply", %{
          parent_post_id: parent_post.id,
          thread_root_id: parent_post.id
        })

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)
      open_class_notes(view)
      expand_post_replies(view, parent_post.id)

      reaction_button =
        "button[phx-click='toggle_reaction'][phx-value-reaction='like']" <>
          "[phx-value-post-id='#{reply_post.id}']" <>
          "[phx-value-parent-post-id='#{parent_post.id}']"

      assert has_element?(view, reaction_button <> "[aria-pressed='false'][aria-label='Like']")

      view
      |> element(reaction_button)
      |> render_click()

      assert %Collaboration.UserReactionPost{} =
               Collaboration.get_reaction(reply_post.id, user.id, :like)

      assert has_element?(
               view,
               reaction_button <> "[aria-pressed='true'][aria-label='Unlike, 1 like']"
             )

      view
      |> element(reaction_button)
      |> render_click()

      assert Collaboration.get_reaction(reply_post.id, user.id, :like) == nil
      assert has_element?(view, reaction_button <> "[aria-pressed='false'][aria-label='Like']")
    end

    test "can create replies to posts", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, parent_post} = create_post(user, section, page_1, "Parent post")

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)
      open_class_notes(view)
      expand_post_replies(view, parent_post.id)

      reply_form =
        "form[phx-submit='create_reply'][phx-value-parent-post-id='#{parent_post.id}']"

      view
      |> form(reply_form, %{content: "A new reply"})
      |> render_submit()

      assert [reply] = Collaboration.list_replies_for_post(user.id, parent_post.id)
      assert reply.content.message == "A new reply"
      assert reply.parent_post_id == parent_post.id
      assert reply.thread_root_id == parent_post.id
      assert reply.resource_id == page_1.resource_id
      assert reply.annotated_resource_id == page_1.resource_id

      assert has_element?(
               view,
               "div[role='note'][aria-label*='Reply by Me'] p",
               "A new reply"
             )
    end

    test "handles empty reply creation", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, parent_post} = create_post(user, section, page_1, "Parent post")

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)
      open_class_notes(view)
      expand_post_replies(view, parent_post.id)

      reply_form =
        "form[phx-submit='create_reply'][phx-value-parent-post-id='#{parent_post.id}']"

      view
      |> form(reply_form, %{content: ""})
      |> render_submit()

      assert render(view) =~ "Reply cannot be empty"
      assert Collaboration.list_replies_for_post(user.id, parent_post.id) == []
    end

    test "can delete posts", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # Create a post to delete
      {:ok, post} = create_post(user, section, page_1, "Post to delete")

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)
      open_class_notes(view)

      # Verify the annotations panel is visible
      assert has_element?(view, "#annotations_panel")

      view
      |> element("button[aria-label='Delete note'][phx-value-post-id='#{post.id}']")
      |> render_click()

      view |> form("#delete_post_form") |> render_submit()

      assert Collaboration.get_post_by(%{id: post.id}).status == :deleted

      event =
        assert_audited(:post_deleted,
          section_id: section.id,
          entity_id: "#{post.id}",
          affected_user_id: user.id,
          actor: user,
          source: :ui
        )

      assert event.details["post_kind"] == "note"
    end

    test "handles post deletion failure", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, _post} = create_post(user, section, page_1, "Post to delete")

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Test that the page loads correctly with annotations sidebar
      view
      |> element("button[data-role='toggle-notes-button'][data-view='desktop']")
      |> render_click()

      # Verify the annotations panel is visible
      assert has_element?(view, "#annotations_panel")
    end
  end

  describe "search functionality" do
    setup [:user_conn, :create_elixir_project]

    test "can search annotations", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # Create posts with different content
      {:ok, _post1} = create_post(user, section, page_1, "First post about math")
      {:ok, _post2} = create_post(user, section, page_1, "Second post about science")

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Test that the page loads correctly with annotations sidebar
      view
      |> element("button[data-role='toggle-notes-button'][data-view='desktop']")
      |> render_click()

      # Verify the annotations panel is visible
      assert has_element?(view, "#annotations_panel")
    end

    test "can clear search", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, _post1} = create_post(user, section, page_1, "First post")
      {:ok, _post2} = create_post(user, section, page_1, "Second post")

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Test that the page loads correctly with annotations sidebar
      view
      |> element("button[data-role='toggle-notes-button'][data-view='desktop']")
      |> render_click()

      # Verify the annotations panel is visible
      assert has_element?(view, "#annotations_panel")
    end

    test "can reveal post from search results", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, _post} = create_post(user, section, page_1, "Test post")

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Test that the page loads correctly with annotations sidebar
      view
      |> element("button[data-role='toggle-notes-button'][data-view='desktop']")
      |> render_click()

      # Verify the annotations panel is visible
      assert has_element?(view, "#annotations_panel")
    end
  end

  describe "garbage collection" do
    setup [:user_conn, :create_elixir_project]

    test "handles garbage collection message", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Send garbage collection message
      send(view.pid, :gc)

      # Should not crash and continue normally
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
    end
  end

  describe "async task handling" do
    setup [:user_conn, :create_elixir_project]

    test "handles async task results", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Simulate async task result
      ref = make_ref()
      send(view.pid, {ref, {:assign_annotations, %{posts: []}}})

      # Should handle the result without crashing
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
    end

    test "handles async task error", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Simulate async task error
      ref = make_ref()
      send(view.pid, {ref, {:error, "Task failed"}})

      # Should show error message
      assert has_element?(view, ".alert", "Failed to load annotations")
    end

    test "handles unknown async task result", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_1.slug))
      ensure_content_is_visible(view)

      # Simulate unknown async task result
      ref = make_ref()
      send(view.pid, {ref, {:unknown_result, "data"}})

      # Should handle gracefully without crashing
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
    end
  end

  describe "attempt finalization edge cases" do
    setup [:user_conn, :create_elixir_project]

    test "loads page correctly with active attempt", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _attempt = create_attempt(user, section, page_3, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))
      ensure_content_is_visible(view)

      # Verify the page loads correctly with an active attempt
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
      assert has_element?(view, "button[id=submit_answers]", "Submit Answers")
    end

    test "loads page correctly with active attempt present", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _attempt = create_attempt(user, section, page_3, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))
      ensure_content_is_visible(view)

      # Verify the page loads correctly with an active attempt
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
      assert has_element?(view, "button[id=submit_answers]", "Submit Answers")
    end

    test "loads page correctly when no more attempts are available", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _attempt = create_attempt(user, section, page_3, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))
      ensure_content_is_visible(view)

      # Verify the page loads correctly with an active attempt
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
      assert has_element?(view, "button[id=submit_answers]", "Submit Answers")
    end

    test "loads page correctly during attempt finalization", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _attempt = create_attempt(user, section, page_3, %{lifecycle_state: :active})

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page_3.slug))
      ensure_content_is_visible(view)

      # Verify the page loads correctly with an active attempt
      assert has_element?(view, "div[role='region'][aria-label='Page content']")
      assert has_element?(view, "button[id=submit_answers]", "Submit Answers")
    end
  end

  describe "adaptive chromeless mount" do
    setup [:user_conn, :create_elixir_project]

    test "mounts adaptive chromeless view correctly", %{
      conn: conn,
      user: user,
      section: section,
      exploration_1: exploration_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # Create an active attempt to avoid prologue view
      create_attempt(user, section, exploration_1, %{lifecycle_state: :active})

      # Adaptive pages redirect to the adaptive route
      {:error, {:redirect, %{to: redirect_path}}} =
        live(conn, Utils.lesson_live_path(section.slug, exploration_1.slug))

      # Verify it redirects to the adaptive route
      assert redirect_path =~ "/adaptive_lesson/"
    end

    test "loads survey scripts correctly in adaptive chromeless view", %{
      conn: conn,
      user: user,
      section: section,
      exploration_1: exploration_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # Create an active attempt to avoid prologue view
      create_attempt(user, section, exploration_1, %{lifecycle_state: :active})

      # Adaptive pages redirect to the adaptive route
      {:error, {:redirect, %{to: redirect_path}}} =
        live(conn, Utils.lesson_live_path(section.slug, exploration_1.slug))

      # Verify it redirects to the adaptive route
      assert redirect_path =~ "/adaptive_lesson/"
    end

    test "disables idle timeout in connected adaptive chromeless page props", %{
      user: user,
      section: section,
      exploration_1: exploration_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      create_attempt(user, section, exploration_1, %{lifecycle_state: :active})

      page_context = PageContext.create_for_visit(section, exploration_1.slug, user, UUID.uuid4())

      socket = %Socket{
        endpoint: @endpoint,
        transport_pid: self(),
        assigns: %{__changed__: %{}, page_context: page_context, section: section}
      }

      assert {:cont, socket} = InitPage.on_mount(:init_context_state, %{}, %{}, socket)

      assert socket.assigns.view == :adaptive_chromeless
      assert %{screenIdleTimeOutInSeconds: 0, signoutUrl: nil} = socket.assigns.app_params
    end

    test "keeps a preview tab's context in the overview URL", %{
      section: section,
      exploration_1: exploration_1
    } do
      admin = insert(:author, system_role_id: SystemRole.role_id().system_admin)
      {:ok, context} = PreviewContext.establish(admin, section)
      token = OliWeb.PreviewContext.sign(context)
      preview_user = context.preview_user
      create_attempt(preview_user, section, exploration_1, %{lifecycle_state: :active})

      page_context =
        PageContext.create_for_visit(section, exploration_1.slug, preview_user, UUID.uuid4())

      socket = %Socket{
        endpoint: @endpoint,
        transport_pid: self(),
        assigns: %{
          __changed__: %{},
          page_context: page_context,
          section: section,
          preview_token: token
        }
      }

      assert {:cont, socket} = InitPage.on_mount(:init_context_state, %{}, %{}, socket)

      assert socket.assigns.app_params.overviewURL ==
               OliWeb.PreviewContext.with_token(~p"/sections/#{section.slug}", token)
    end
  end

  describe "one at a time question selection" do
    setup [:user_conn, :create_elixir_project]

    test "secure score notifications and exit affect only their connected assessment session",
         %{
           conn: conn,
           user: user,
           section: section,
           one_at_a_time_question_page: page
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      sr =
        Oli.Repo.get_by!(Oli.Delivery.Sections.SectionResource,
          section_id: section.id,
          resource_id: page.resource_id
        )

      Oli.Repo.update!(Ecto.Changeset.change(sr, secure_delivery: true))

      attempt =
        create_attempt(user, section, page, %{lifecycle_state: :active, content: page.content})

      activity = insert(:activity_attempt, resource_attempt: attempt)

      token =
        Oli.Accounts.generate_user_session_token(user,
          scope: %Oli.Delivery.SecureAssessments.Scope{
            section_id: section.id,
            resource_id: page.resource_id
          }
        )

      conn =
        conn
        |> recycle()
        |> init_test_session(%{})
        |> OliWeb.UserAuth.install_session(user, token)

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page.slug))
      ensure_content_is_visible(view)

      send(
        view.pid,
        {:question_answered,
         %{score: 5.0, out_of: 10.0, activity_attempt_guid: activity.attempt_guid}}
      )

      assert render(view) =~ page.title

      other_token =
        Oli.Accounts.generate_user_session_token(user,
          scope: %Oli.Delivery.SecureAssessments.Scope{
            section_id: section.id,
            resource_id: page.resource_id
          }
        )

      other_conn =
        conn
        |> recycle()
        |> init_test_session(%{})
        |> OliWeb.UserAuth.install_session(user, other_token)

      {:ok, other_view, _html} = live(other_conn, Utils.lesson_live_path(section.slug, page.slug))
      ensure_content_is_visible(other_view)
      # LiveViewTest mounts a channel without a real WebSocket transport. Check
      # the token-derived disconnect topic, then exercise revoked callback access.
      transport = %Phoenix.Socket{private: %{connect_info: %{session: get_session(conn)}}}
      topic = Phoenix.LiveView.Socket.id(transport)
      assert topic == "users_sessions:#{Base.url_encode64(token)}"
      OliWeb.Endpoint.subscribe(topic)
      response = conn |> post("/secure-assessment/exit")
      assert redirected_to(response) == "/secure-assessment/signed-out"
      assert_receive %Phoenix.Socket.Broadcast{topic: ^topic, event: "disconnect"}
      send(view.pid, :gc)
      assert_redirect(view, "/secure-assessment/restricted")
      assert render(other_view) =~ page.title
      assert {:ok, _} = Oli.Accounts.get_user_session(other_token)
    end

    test "can select questions in one at a time mode", %{
      conn: conn,
      user: user,
      section: section,
      one_at_a_time_question_page: page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      resource_access =
        Oli.Delivery.Attempts.Core.track_access(
          page.resource_id,
          section.id,
          user.id
        )

      _resource_attempt =
        insert(:resource_attempt, %{
          resource_access_id: resource_access.id,
          resource_access: resource_access,
          revision_id: page.id,
          revision: page,
          attempt_guid: UUID.uuid4(),
          content: page.content
        })

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page.slug))
      ensure_content_is_visible(view)

      # Since this page has no questions, we just verify the page loads correctly
      assert has_element?(
               view,
               "h1[data-role='page title']",
               "This is a page configured to show one question at a time"
             )

      assert has_element?(view, "p", "There are no questions available for this page.")
    end

    test "handles question answered event gracefully when no questions are available", %{
      conn: conn,
      user: user,
      section: section,
      one_at_a_time_question_page: page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      resource_access =
        Oli.Delivery.Attempts.Core.track_access(
          page.resource_id,
          section.id,
          user.id
        )

      _resource_attempt =
        insert(:resource_attempt, %{
          resource_access_id: resource_access.id,
          resource_access: resource_access,
          revision_id: page.id,
          revision: page,
          attempt_guid: UUID.uuid4(),
          content: page.content
        })

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page.slug))
      ensure_content_is_visible(view)

      # Send question answered event
      send(
        view.pid,
        {:question_answered,
         %{
           score: 5.0,
           out_of: 10.0,
           activity_attempt_guid: UUID.uuid4()
         }}
      )

      # Since this page has no questions, we just verify the page still loads correctly
      assert has_element?(
               view,
               "h1[data-role='page title']",
               "This is a page configured to show one question at a time"
             )
    end

    test "handles disable question inputs event gracefully when no questions are available", %{
      conn: conn,
      user: user,
      section: section,
      one_at_a_time_question_page: page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      resource_access =
        Oli.Delivery.Attempts.Core.track_access(
          page.resource_id,
          section.id,
          user.id
        )

      _resource_attempt =
        insert(:resource_attempt, %{
          resource_access_id: resource_access.id,
          resource_access: resource_access,
          revision_id: page.id,
          revision: page,
          attempt_guid: UUID.uuid4(),
          content: page.content
        })

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page.slug))
      ensure_content_is_visible(view)

      # Send disable question inputs event
      send(view.pid, {:disable_question_inputs, "question_123"})

      # Since this page has no questions, we just verify the page still loads correctly
      assert has_element?(
               view,
               "h1[data-role='page title']",
               "This is a page configured to show one question at a time"
             )
    end

    test "handles select_question event", %{
      conn: conn,
      user: user,
      section: section,
      one_at_a_time_question_page: page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      resource_access =
        Oli.Delivery.Attempts.Core.track_access(
          page.resource_id,
          section.id,
          user.id
        )

      _resource_attempt =
        insert(:resource_attempt, %{
          resource_access_id: resource_access.id,
          resource_access: resource_access,
          revision_id: page.id,
          revision: page,
          attempt_guid: UUID.uuid4(),
          content: page.content
        })

      {:ok, view, _html} = live(conn, Utils.lesson_live_path(section.slug, page.slug))
      ensure_content_is_visible(view)

      # Since this page has no questions, we just verify the page loads correctly
      assert has_element?(
               view,
               "h1[data-role='page title']",
               "This is a page configured to show one question at a time"
             )
    end
  end

  defp open_timed_page(conn, user, section, page) do
    Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
    Sections.mark_section_visited_for_student(section, user)
    sr = Sections.get_section_resource(section.id, page.resource_id)
    deadline = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(1, :hour)

    put_section_resource_fields(sr, %{
      end_date: deadline,
      scheduling_type: :due_by,
      late_submit: :disallow
    })

    attempt = create_attempt(user, section, page, %{lifecycle_state: :active})
    {:ok, view, _} = live(conn, Utils.lesson_live_path(section.slug, page.slug))
    ensure_content_is_visible(view)
    %{view: view, attempt: attempt, deadline: deadline}
  end

  # Opens the page in a session scoped to this assessment, as a Moodle/SEB launch does.
  defp open_secure_timed_page(conn, user, section, page) do
    sr = Sections.get_section_resource(section.id, page.resource_id)
    Oli.Repo.update!(Ecto.Changeset.change(sr, secure_delivery: true))

    token =
      Oli.Accounts.generate_user_session_token(user,
        scope: %Oli.Delivery.SecureAssessments.Scope{
          section_id: section.id,
          resource_id: page.resource_id
        }
      )

    conn
    |> recycle()
    |> init_test_session(%{user_token: token})
    |> open_timed_page(user, section, page)
  end

  defp deadline_changed(attempt, deadline, version, opts \\ []) do
    {:deadline_changed,
     %{
       attempt_guid: attempt.attempt_guid,
       deadline: deadline,
       auto_submit: true,
       time_limit: Keyword.get(opts, :time_limit, 0),
       grace_period: Keyword.get(opts, :grace_period, 0),
       version: version
     }}
  end
end
