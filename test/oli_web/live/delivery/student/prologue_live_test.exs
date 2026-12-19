defmodule OliWeb.Delivery.Student.PrologueLiveTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory
  import Ecto.Query, warn: false

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.Attempts.Core.{ResourceAccess}
  alias Oli.Delivery.Settings.Combined
  alias Oli.Delivery.Sections
  alias Oli.Resources.ResourceType
  alias OliWeb.Common.SessionContext
  alias OliWeb.Delivery.Student.Utils

  @default_selected_view :gallery

  defp create_attempt(student, section, revision, resource_attempt_data \\ %{}) do
    resource_access = get_or_insert_resource_access(student, section, revision)

    resource_attempt =
      insert(:resource_attempt, %{
        resource_access: resource_access,
        revision: revision,
        date_submitted: resource_attempt_data[:date_submitted] || ~U[2023-11-14 20:00:00Z],
        date_evaluated: resource_attempt_data[:date_evaluated] || ~U[2023-11-14 20:30:00Z],
        score: Map.get(resource_attempt_data, :score, 5),
        out_of: Map.get(resource_attempt_data, :out_of, 10),
        lifecycle_state: resource_attempt_data[:lifecycle_state] || :submitted,
        content: resource_attempt_data[:content] || %{model: []}
      })

    activity_attempt =
      insert(:activity_attempt,
        resource_attempt: resource_attempt,
        resource: revision.resource,
        revision: revision,
        lifecycle_state: :submitted,
        score: 5,
        out_of: 10
      )

    insert(:part_attempt, %{
      activity_attempt_id: activity_attempt.id,
      activity_attempt: activity_attempt,
      attempt_guid: UUID.uuid4(),
      part_id: "1",
      grading_approach: :manual,
      datashop_session_id: "1234abcd",
      score: 5,
      out_of: 10,
      lifecycle_state: :submitted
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

  defp create_elixir_project(_, add_schedule? \\ true) do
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

    ## pages...
    page_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 1",
        duration_minutes: 10,
        graded: true,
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
          ]
        }
      )

    exploration_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Exploration 1",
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
        graded: true,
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
        duration_minutes: 5,
        graded: true,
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
          ]
        }
      )

    page_4_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 4",
        duration_minutes: 5,
        graded: true,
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
        children: [subsection_1_revision.resource_id, page_5_revision.resource_id],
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
          unit_2_revision.resource_id
        ],
        title: "Root Container"
      })

    all_revisions =
      [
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

    if add_schedule? do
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
        end_date: ~U[2023-11-14 20:00:00Z],
        late_submit: :disallow,
        scheduling_type: :due_by
      })
    end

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
      objective_1: objective_1_revision,
      objective_2: objective_2_revision,
      objective_3: objective_3_revision,
      objective_4: objective_4_revision,
      page_1: page_1_revision,
      exploration_1: exploration_1_revision,
      graded_adaptive_page_revision: graded_adaptive_page_revision,
      page_2: page_2_revision,
      page_3: page_3_revision,
      page_4: page_4_revision,
      page_5: page_5_revision,
      section_1: section_1_revision,
      subsection_1: subsection_1_revision,
      module_1: module_1_revision,
      module_2: module_2_revision,
      unit_1: unit_1_revision,
      unit_2: unit_2_revision
    }
  end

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
        live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

      assert redirect_path ==
               "/users/log_in"
    end
  end

  describe "student" do
    setup [:setup_tags, :user_conn, :create_elixir_project]

    for gated? <- [false, true] do
      @tag isolation: "serializable"
      test "secure prologue confines navigation with gating #{gated?}", c do
        page = c.page_3
        Sections.enroll(c.user.id, c.section.id, [ContextRoles.get_role(:context_learner)])
        refute Sections.has_visited_section(c.section, c.user)

        # A secure launch must reach the assessment even on a learner's first
        # visit, with course onboarding and a required survey still unfinished.
        Oli.Repo.update!(
          Ecto.Changeset.change(c.section, required_survey_resource_id: c.page_1.resource_id)
        )

        sr = Sections.get_section_resource(c.section.id, page.resource_id)
        Oli.Repo.update!(Ecto.Changeset.change(sr, secure_delivery: true))

        case unquote(gated?) do
          true ->
            gating_condition_fixture(%{
              section_id: c.section.id,
              resource_id: page.resource_id,
              data: %{end_datetime: yesterday()}
            })

            update_resource_gating_index_fixture(c.section)

          false ->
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
        {:ok, view, html} = live(conn, Utils.prologue_live_path(c.section.slug, page.slug))
        document = Floki.parse_document!(html)
        assert length(Floki.find(document, "#secure-assessment-content")) == 1
        assert has_element?(view, "a[href='#secure-assessment-content']", "Skip to assessment")

        assert has_element?(
                 view,
                 "form[action='/secure-assessment/exit'][method='post'] input[name='_csrf_token']"
               )

        refute has_element?(
                 view,
                 "[data-role='prev_page'], [data-role='next_page'], #dialogue-window"
               )

        refute has_element?(view, "a[href='/sections/#{c.section.slug}']")
        assert has_element?(view, "#blocking_gates_warning") == unquote(gated?)
        assert has_element?(view, "#begin_attempt_button") == not unquote(gated?)
        refute has_element?(view, "#tech_support_lti_error")

        case unquote(gated?) do
          false ->
            view |> element("#begin_attempt_button") |> render_click()
            {path, _flash} = assert_redirect(view)

            lesson_conn =
              conn
              |> recycle()
              |> init_test_session(%{user_token: token, current_user_id: c.user.id})

            {:ok, lesson, _html} = live(lesson_conn, path)
            assert has_element?(lesson, "#secure-assessment-content")

          true ->
            :ok
        end
      end
    end

    test "secure reconnect and begin_attempt revalidate only the current token", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      sr =
        Oli.Repo.get_by!(Oli.Delivery.Sections.SectionResource,
          section_id: section.id,
          resource_id: page.resource_id
        )

      Oli.Repo.update!(Ecto.Changeset.change(sr, secure_delivery: true))
      ordinary = Oli.Accounts.generate_user_session_token(user)

      token =
        Oli.Accounts.generate_user_session_token(user,
          scope: %Oli.Delivery.SecureAssessments.Scope{
            section_id: section.id,
            resource_id: page.resource_id
          }
        )

      conn =
        conn |> recycle() |> init_test_session(%{user_token: token, current_user_id: user.id})

      {:ok, view, _} = live(conn, Utils.prologue_live_path(section.slug, page.slug))
      Oli.TestHelpers.delete_user_session_token_fixture(token)

      assert {:error, {:redirect, %{to: "/secure-assessment/restricted"}}} =
               render_hook(view, "begin_attempt", %{})

      assert {:ok, %{scope: nil}} = Oli.Accounts.get_user_session(ordinary)
    end

    test "cannot access removed instructor preview prologue route", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      conn = get(conn, "/sections/#{section.slug}/instructor/prologue/#{page_3.slug}")

      assert html_response(conn, 404) =~ "Not Found"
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
        live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

      assert redirect_path == "/sections/#{section.slug}/enroll"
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

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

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

    test "can see default logo", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      put_section_fields(section, %{brand_id: nil})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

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

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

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

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

      # assert that the section has a brand
      assert is_struct(section.brand, Oli.Branding.Brand)

      # assert that the default logo is shown because the section is not open and free even if the brand is set
      assert element(view, "#header_logo_button") |> render() =~ "/images/oli_torus_logo.png"
    end

    test "can see prologue on graded pages with no attempt in progress", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_3.slug))

      assert has_element?(view, "aside[id='attempts_summary']", "Attempts")
      assert has_element?(view, "aside[id='attempts_summary']", "0/5")
      assert has_element?(view, "button[id='begin_attempt_button']", "Begin 1st Attempt")
    end

    @tag isolation: "serializable"
    test "Student Preview keeps the Return when starting an attempt", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      return_to = "/sections/#{section.slug}/manage"

      {:ok, view, _html} =
        live(conn, Utils.prologue_live_path(section.slug, page_3.slug, return_to: return_to))

      view |> element("button[id='begin_attempt_button']") |> render_click()
      {path, _flash} = assert_redirect(view)

      assert path =~ "/sections/#{section.slug}/lesson/#{page_3.slug}"
      assert path =~ URI.encode_query(%{"return_to" => return_to})
    end

    test "the enabled Begin button keeps the shared primary button colours", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_3.slug))

      classes =
        view
        |> element("button[id='begin_attempt_button']:not([disabled])")
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.attribute("class")
        |> Enum.flat_map(&String.split/1)

      assert classes |> Enum.filter(&String.contains?(&1, "bg-")) |> Enum.sort() ==
               ["bg-Fill-Buttons-fill-primary-bold", "hover:bg-Fill-Buttons-fill-primary-hover"]

      refute Enum.any?(classes, &String.contains?(&1, "brightness-"))
    end

    test "assignment terms cards expose accessible names and hide decorative icons", %{
      conn: conn,
      user: user,
      section: section,
      page_2: page_2
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      assert has_element?(
               view,
               ~s{section[id="assignment_terms"][aria-labelledby="assignment_terms_heading"]}
             )

      assert has_element?(
               view,
               ~s{section[id="page_due_terms"][aria-labelledby="page_due_terms_heading"]}
             )

      assert has_element?(
               view,
               ~s{aside[id="attempts_summary"][aria-labelledby="attempts_summary_heading"]}
             )

      assert has_element?(
               view,
               ~s{#page_due_terms [aria-hidden="true"] svg[data-role="schedule icon"]}
             )

      assert has_element?(
               view,
               ~s{#attempts_summary [aria-hidden="true"] svg[data-role="flag icon"]}
             )
    end

    test "can see prologue on graded adaptive pages with no attempt in progress", %{
      conn: conn,
      user: user,
      section: section,
      graded_adaptive_page_revision: graded_adaptive_page_revision
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} =
        live(conn, Utils.prologue_live_path(section.slug, graded_adaptive_page_revision.slug))

      assert has_element?(view, "aside[id='attempts_summary']", "Attempts")
      assert has_element?(view, "aside[id='attempts_summary']", "0/5")
      assert has_element?(view, "button[id='begin_attempt_button']", "Begin 1st Attempt")
    end

    @tag isolation: "serializable"
    test "can begin a new attempt from prologue (and its ordinal numbering is correct)", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      sr = Sections.get_section_resource(section.id, page_3.resource_id)
      put_section_resource_fields(sr, %{max_attempts: 2})

      _first_attempt = create_attempt(user, section, page_3)

      {:ok, view, _html} =
        live(
          conn,
          Utils.prologue_live_path(section.slug, page_3.slug,
            selected_view: @default_selected_view
          )
        )

      assert has_element?(view, "aside[id='attempts_summary']", "1/2")

      assert has_element?(view, "button[id='begin_attempt_button']", "Begin 2nd Attempt")

      view
      |> element("button[id='begin_attempt_button']")
      |> render_click()

      assert_redirected(
        view,
        "/sections/#{section.slug}/lesson/#{page_3.slug}?request_path=&selected_view=gallery"
      )
    end

    @tag isolation: "serializable"
    test "can begin a future attempt after scoring mode changes to score as you go", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      sr = Sections.get_section_resource(section.id, page_3.resource_id)
      put_section_resource_fields(sr, %{max_attempts: 3})

      _first_attempt = create_attempt(user, section, page_3)

      sr = Sections.get_section_resource(section.id, page_3.resource_id)
      put_section_resource_fields(sr, %{batch_scoring: false})

      {:ok, view, _html} =
        live(
          conn,
          Utils.prologue_live_path(section.slug, page_3.slug,
            selected_view: @default_selected_view
          )
        )

      assert has_element?(view, "aside[id='attempts_summary']", "Attempts")
      assert has_element?(view, "aside[id='attempts_summary']", "1/3")

      assert has_element?(view, "button[id='begin_attempt_button']", "Begin 2nd Attempt")
      refute has_element?(view, "button[id='begin_attempt_button'][disabled]")

      view
      |> element("button[id='begin_attempt_button']")
      |> render_click()

      assert_redirected(
        view,
        "/sections/#{section.slug}/lesson/#{page_3.slug}?request_path=&selected_view=gallery"
      )
    end

    @tag isolation: "serializable"
    test "can begin an attempt from the prologue view on graded adaptive pages", %{
      conn: conn,
      user: user,
      section: section,
      graded_adaptive_page_revision: graded_adaptive_page_revision
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} =
        live(
          conn,
          Utils.prologue_live_path(section.slug, graded_adaptive_page_revision.slug,
            selected_view: @default_selected_view
          )
        )

      view
      |> element("button[id='begin_attempt_button']", "Begin 1st Attempt")
      |> render_click()

      assert_redirected(
        view,
        "/sections/#{section.slug}/lesson/#{graded_adaptive_page_revision.slug}?request_path=&selected_view=gallery"
      )
    end

    test "password (if set by instructor) is required to begin a new attempt", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      sr = Sections.get_section_resource(section.id, page_3.resource_id)
      put_section_resource_fields(sr, %{password: "correct_password"})

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_3.slug))

      # if we render_click() on the button to begin the attempt, a JS command shows the modal.
      # But, since the phx-click does not have any push command, we get "no push command found within JS commands".
      # The workaround is to directly submit the form in the modal (that it is actully in the DOM but hidden)
      # https://elixirforum.com/t/testing-liveview-with-js-commands/44892/5

      view
      |> form("#password_attempt_form")
      |> render_submit(%{password: "some incorrect password"})

      assert has_element?(view, "div[id='live_flash_container']", "Incorrect password")
      refute has_element?(view, "div[role='page content']")
      refute has_element?(view, "button[id=submit_answers]", "Submit Answers")
    end

    test "can see attempt summary (number, score, submitted at and review link) on prologue", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt = create_attempt(user, section, page_3)

      _second_attempt =
        create_attempt(user, section, page_3, %{
          date_submitted: ~U[2023-11-15 20:00:00Z],
          date_evaluated: ~U[2023-11-15 20:10:00Z],
          score: 10,
          out_of: 10,
          lifecycle_state: :evaluated
        })

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_3.slug))

      assert has_element?(view, "aside[id='attempts_summary']", "Attempts")
      assert has_element?(view, "aside[id='attempts_summary']", "2/5")
      assert has_element?(view, "aside[id='attempts_summary']", "Review")

      assert has_element?(
               view,
               "div[id='attempt_1_summary']",
               "Attempt status: Submitted"
             )

      assert has_element?(
               view,
               "div[id='attempt_2_summary']",
               "Attempt score: 10.0"
             )

      assert has_element?(
               view,
               "div[id='attempt_2_summary']",
               "Attempt out of: 10.0"
             )

      assert has_element?(
               view,
               "div[id='attempt_2_summary']",
               "Attempt submission: Wed Nov 15, 2023"
             )
    end

    test "can see attempt summary for evaluated attempts without score values", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      create_attempt(user, section, page_3, %{
        score: nil,
        out_of: nil,
        lifecycle_state: :evaluated
      })

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_3.slug))

      assert has_element?(view, "aside[id='attempts_summary']", "1/5")
      assert has_element?(view, "div[id='attempt_1_summary']", "Attempt 1:")
      refute has_element?(view, "div[id='attempt_1_summary']", "Attempt score:")
      refute has_element?(view, "div[id='attempt_1_summary']", "Attempt out of:")
    end

    test "Review link redirects to the lesson review page", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      attempt = create_attempt(user, section, page_3)

      learn_path =
        Utils.learn_live_path(section.slug, target_resource_id: page_3.resource_id)

      prologue_path =
        Utils.prologue_live_path(section.slug, page_3.slug, request_path: learn_path)

      {:ok, view, _html} =
        live(
          conn,
          prologue_path
        )

      view
      |> element(~s{a[aria-label="Review attempt 1"]})
      |> render_click

      assert_redirected(
        view,
        Utils.review_live_path(section.slug, page_3.slug, attempt.attempt_guid,
          request_path: prologue_path
        )
      )
    end

    test "Review link redirects to the lesson review page for adaptive chromeles pages",
         %{
           conn: conn,
           user: user,
           section: section,
           graded_adaptive_page_revision: graded_adaptive_page_revision
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      attempt = create_attempt(user, section, graded_adaptive_page_revision)

      learn_path =
        Utils.learn_live_path(section.slug,
          target_resource_id: graded_adaptive_page_revision.resource_id
        )

      prologue_path =
        Utils.prologue_live_path(section.slug, graded_adaptive_page_revision.slug,
          request_path: learn_path
        )

      {:ok, view, _html} =
        live(
          conn,
          prologue_path
        )

      view
      |> element(~s{a[aria-label="Review attempt 1"]})
      |> render_click

      assert_redirected(
        view,
        ~p"/sections/#{section.slug}/lesson/#{graded_adaptive_page_revision.slug}/attempt/#{attempt.attempt_guid}/review?#{%{request_path: prologue_path}}"
      )

      # Note that the student will then be redirected to the adaptive chromeless review path in OliWeb.LiveSessionPlugs.RedirectAdaptiveChromeless
      # (tested in OliWeb.LiveSessionPlugs.RedirectAdaptiveChromelessTest)
    end

    test "does not render 'Review' link on attempt summary if instructor does not allow it", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt = create_attempt(user, section, page_3)

      sr = Sections.get_section_resource(section.id, page_3.resource_id)
      put_section_resource_fields(sr, %{review_submission: :disallow})

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_3.slug))

      assert has_element?(view, "aside[id='attempts_summary']", "Attempts")
      assert has_element?(view, "aside[id='attempts_summary']", "1/5")
      refute has_element?(view, "aside[id='attempts_summary']", "Review")
    end

    test "can see attempt message tooltip summary", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      _first_attempt = create_attempt(user, section, page_3)
      _second_attempt = create_attempt(user, section, page_3)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_3.slug))

      assert has_element?(view, "aside[id='attempts_summary']", "2/5")
    end

    test "can not begin a new attempt if there are no more attempts available", %{
      conn: conn,
      user: user,
      section: section,
      page_3: page_3
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      sr = Sections.get_section_resource(section.id, page_3.resource_id)
      put_section_resource_fields(sr, %{max_attempts: 2})

      _first_attempt = create_attempt(user, section, page_3)
      _second_attempt = create_attempt(user, section, page_3)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_3.slug))

      assert has_element?(view, "aside[id='attempts_summary']", "2/2")

      assert has_element?(view, "button[id='begin_attempt_button'][disabled]")
    end

    test "can see page info on header", %{
      conn: conn,
      user: user,
      section: section,
      page_2: page_2
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      assert has_element?(view, ~s{div[data-role="container label"]}, "Module 1")
      assert has_element?(view, ~s{div[data-role="page numbering index"]}, "2.")
      assert has_element?(view, ~s{h1[data-role="page title"]}, "Page 2")
      assert has_element?(view, ~s{div[data-role="page read time"]}, "15")
      refute has_element?(view, ~s{div[data-role="page schedule"]})
      refute has_element?(view, ~s{div[data-role="assignment marker"]})
    end

    test "hides numbering in scored page header when curriculum numbering is disabled", %{
      conn: conn,
      user: user,
      section: section,
      page_2: page_2
    } do
      {:ok, section} =
        put_section_fields(section, %{display_curriculum_item_numbering: false})

      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      refute has_element?(view, ~s{div[data-role="container label"]})
      assert has_element?(view, ~s{div[data-role="page numbering index"]}, "2.")
      assert has_element?(view, ~s{h1[data-role="page title"]}, "Page 2")
    end

    test "loads scored page header for pages inside an unnumbered unit", %{
      conn: conn,
      user: user,
      section: section,
      page_2: page_2,
      unit_1: unit_1
    } do
      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit_1.resource_id]})

      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      refute has_element?(view, ~s{div[data-role="container label"]})
      assert has_element?(view, ~s{div[data-role="page numbering index"]}, "2.")
      assert has_element?(view, ~s{h1[data-role="page title"]}, "Page 2")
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

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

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

    test "can see proficiency explanation modal", %{
      conn: conn,
      user: user,
      section: section,
      page_2: page_2
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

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

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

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

    test "back link returns to the learn view when visited directly", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      request_path = Utils.learn_live_path(section.slug, target_resource_id: page_1.resource_id)

      {:ok, view, _html} =
        live(
          conn,
          Utils.prologue_live_path(section.slug, page_1.slug, request_path: request_path)
        )

      view
      |> element(~s{div[data-role="back_link"] a})
      |> render_click

      assert_redirected(view, request_path)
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
        live(
          conn,
          Utils.prologue_live_path(section.slug, page_1.slug, request_path: request_path)
        )

      view
      |> element(~s{div[data-role="back_link"] a})
      |> render_click

      assert_redirected(view, request_path)
    end

    test "back link in a graded adaptive page returns to the learn view when visited from there",
         %{
           conn: conn,
           user: user,
           section: section,
           graded_adaptive_page_revision: graded_adaptive_page_revision
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      request_path =
        Utils.learn_live_path(section.slug,
          target_resource_id: graded_adaptive_page_revision.resource_id
        )

      {:ok, view, _html} =
        live(
          conn,
          Utils.prologue_live_path(section.slug, graded_adaptive_page_revision.slug,
            request_path: request_path
          )
        )

      view
      |> element(~s{div[data-role="back_link"] a})
      |> render_click

      assert_redirected(view, request_path)
    end

    test "back link correctly handle the path after ending an adaptive page attempt",
         %{
           conn: conn,
           user: user,
           section: section,
           graded_adaptive_page_revision: graded_adaptive_page_revision
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      # The following path simulate the one used after ending an adaptive page attempt
      initial_path = ~p"/sections/#{section.slug}/page/#{graded_adaptive_page_revision.slug}"

      conn = get(conn, initial_path)

      redirect_path_1 = "/sections/#{section.slug}/lesson/#{graded_adaptive_page_revision.slug}"
      assert redirected_to(conn, 302) =~ redirect_path_1

      conn = log_in_user(recycle(conn), user)

      conn = get(conn, redirect_path_1)

      redirect_path_2 =
        "/sections/#{section.slug}/prologue/#{graded_adaptive_page_revision.slug}"

      assert redirected_to(conn, 302) =~ redirect_path_2

      conn = log_in_user(recycle(conn), user)
      {:ok, view, _html} = live(conn, redirect_path_2)

      [href] =
        view
        |> element(~s{div[data-role="back_link"] a})
        |> render()
        |> Floki.parse_document!()
        |> Floki.find("a")
        |> Floki.attribute("href")

      assert href ==
               "/sections/#{section.slug}/learn?target_resource_id=#{graded_adaptive_page_revision.resource_id}"
    end

    test "page due terms are not shown when page has no schedule information",
         %{
           conn: conn,
           user: user,
           section: section,
           page_5: page_5
         } do
      enroll_and_mark_visited(user, section)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_5.slug))

      refute has_element?(view, "#page_due_terms")
    end

    test "page due terms are not shown when course has no scheduled resources",
         %{
           conn: conn,
           user: user
         } do
      %{section: section_without_schedule, page_5: page_5} = create_elixir_project(%{}, false)

      enroll_and_mark_visited(user, section_without_schedule)

      {:ok, view, _html} =
        live(conn, Utils.prologue_live_path(section_without_schedule.slug, page_5.slug))

      refute has_element?(view, "#page_due_terms")
    end

    test "removed assignments retain operative dates on the prologue", ctx do
      %{conn: conn, user: user, section: section, page_2: page} = ctx
      enroll_and_mark_visited(user, section)
      resource = Sections.get_section_resource(section.id, page.resource_id)

      assert {:ok, _} =
               resource
               |> Oli.Delivery.Sections.SectionResource.changeset(%{removed_from_schedule: true})
               |> Oli.Repo.update()

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page.slug))
      assert has_element?(view, "#page_due_terms", "Available:")
      assert render(view) =~ page.title
      saved = Sections.get_section_resource(section.id, page.resource_id)
      assert saved.start_date == resource.start_date
      assert saved.end_date == resource.end_date
    end

    for {base_policy, exception_policy, visible?} <- [
          {:allow, nil, false},
          {:disallow, nil, true},
          {:allow, :disallow, true},
          {:disallow, :allow, false}
        ] do
      test "removed in-class assessment with #{base_policy} late starts and #{inspect(exception_policy)} exception has visible cutoff #{visible?}",
           ctx do
        %{conn: conn, user: user, section: section, page_2: page} = ctx
        enroll_and_mark_visited(user, section)
        end_date = DateTime.utc_now() |> DateTime.add(-2, :day) |> DateTime.truncate(:second)

        get_and_update_section_resource(section.id, page.resource_id, %{
          scheduling_type: :inclass_activity,
          removed_from_schedule: true,
          start_date: nil,
          end_date: end_date,
          late_start: unquote(base_policy),
          grace_period: 0
        })

        case unquote(exception_policy) do
          nil ->
            :ok

          policy ->
            insert(:student_exception,
              section: section,
              user: user,
              resource: Oli.Repo.get!(Oli.Resources.Resource, page.resource_id),
              late_start: policy
            )
        end

        {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page.slug))

        assert has_element?(view, "#page_due_terms") == unquote(visible?)
        assert has_element?(view, "#begin_attempt_button[disabled]") == unquote(visible?)

        sidebar = Sections.get_resources_scheduled_dates_for_student(section.slug, user.id)
        assert sidebar[page.resource_id].end_date == if(unquote(visible?), do: end_date)

        pages =
          Oli.Repo.all(from(p in subquery(Sections.get_student_pages(section.slug, user.id))))

        display_page = Enum.find(pages, &(&1.resource_id == page.resource_id))
        assert display_page.end_date == if(unquote(visible?), do: DateTime.to_naive(end_date))

        scheduled_ids =
          for {_, weeks} <- Sections.get_ordered_schedule(section, user.id, nil, :v2),
              {_, groups} <- weeks,
              group <- groups,
              item <- group.resources,
              do: item.resource.resource_id

        assert page.resource_id in scheduled_ids == unquote(visible?)
        assert Sections.get_section_resource(section.id, page.resource_id).end_date == end_date
      end
    end

    test "page terms render the due date when is set", ctx do
      %{conn: conn, user: user, section: section, page_2: page_2} = ctx

      enroll_and_mark_visited(user, section)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      assert view |> element("#page_due_terms") |> render() =~
               "Available:"

      assert view |> element("#page_due_terms") |> render() =~ "Tuesday, November 14, 2023"
    end

    test "page terms render the schedule using the user's timezone value", ctx do
      %{conn: conn, user: user, section: section, page_2: page_2} = ctx

      enroll_and_mark_visited(user, section)

      conn =
        Plug.Test.init_test_session(conn, %{browser_timezone: "America/Argentina/Buenos_Aires"})

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      html = view |> element("#page_due_terms") |> render()

      assert html =~ "Available:"
      assert html =~ "-03"
    end

    test "page terms are shown correctly when page is scheduled", ctx do
      %{conn: conn, user: user, section: section, page_2: page_2} = ctx

      enroll_and_mark_visited(user, section)

      params = %{scoring_strategy_id: 1}

      get_and_update_section_resource(section.id, page_2.resource_id, params)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      html = view |> element("#page_scoring_terms") |> render()

      assert html =~ "Your final score will be your"
      assert html =~ "average attempt"
    end

    test "page terms show correct scoring messages for different policies and strategies", ctx do
      %{conn: conn, user: user, section: section, page_2: page_2} = ctx

      enroll_and_mark_visited(user, section)

      # Test score at the end (batch_scoring: true) with different strategies
      test_cases = [
        # {batch_scoring, scoring_strategy_id, expected_message}
        {true, 1, ["Your final score will be your", "average attempt"]},
        {true, 2, ["Your final score will be your", "best attempt"]},
        {true, 3, ["Your final score will be your", "most recent attempt"]},
        {true, 4, ["Your final score will be your", "total score across attempts"]},
        {false, 1, ["average score", "for each question will count toward your final score."]},
        {false, 2, ["best score", "for each question will count toward your final score."]},
        {false, 3,
         ["most recent score", "for each question will count toward your final score."]},
        {false, 4, ["total score", "for each question will count toward your final score."]}
      ]

      Enum.each(test_cases, fn {batch_scoring, scoring_strategy_id, expected_parts} ->
        params = %{batch_scoring: batch_scoring, scoring_strategy_id: scoring_strategy_id}
        get_and_update_section_resource(section.id, page_2.resource_id, params)

        {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

        html = view |> element("#page_scoring_terms") |> render()

        Enum.each(expected_parts, fn expected_part ->
          assert html =~ expected_part
        end)
      end)
    end

    test "page terms render a time limit message", ctx do
      %{conn: conn, user: user, section: section, page_2: page_2} = ctx

      enroll_and_mark_visited(user, section)

      params = %{time_limit: 1}

      get_and_update_section_resource(section.id, page_2.resource_id, params)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      assert view |> element("#page_due_terms") |> render() =~
               "Available:"

      assert view |> element("#page_time_limit_term") |> render() =~
               "1 minute"

      assert view |> element("#page_time_limit_term") |> render() =~
               "to complete once you begin"
    end

    test "page terms render no time limit message when it is not set", ctx do
      %{conn: conn, user: user, section: section, page_2: page_2} = ctx

      enroll_and_mark_visited(user, section)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      refute has_element?(view, "#page_time_limit_term", "<li id=\"page_time_limit_term\">")
    end

    test "page terms render a time limit late submit in both due_by and read_by scheduling types",
         ctx do
      %{conn: conn, user: user, section: section, page_2: page_2} = ctx

      enroll_and_mark_visited(user, section)

      params = %{late_submit: :allow, time_limit: 10, scheduling_type: :due_by}

      get_and_update_section_resource(section.id, page_2.resource_id, params)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      assert view |> element("#page_submit_term") |> render() =~
               "The due date has passed. If you start a"

      params = %{late_submit: :allow, time_limit: 10, scheduling_type: :read_by}

      get_and_update_section_resource(section.id, page_2.resource_id, params)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      html = view |> element("#page_submit_term") |> render()

      assert html =~ "Submissions"
      assert html =~ "past the time limit"
      assert html =~ "marked late"
    end

    test "page terms render a late submit due date message only for pages with due date", ctx do
      %{conn: conn, user: user, section: section, page_2: page_2} = ctx

      enroll_and_mark_visited(user, section)

      params = %{late_submit: :allow, time_limit: 0, scheduling_type: :due_by}

      get_and_update_section_resource(section.id, page_2.resource_id, params)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      assert view |> element("#page_submit_term") |> render() =~
               "The due date has passed. If you start a"

      params = %{late_submit: :allow, time_limit: 0, scheduling_type: :read_by}

      get_and_update_section_resource(section.id, page_2.resource_id, params)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      refute view |> has_element?("#page_submit_term")
    end

    test "page terms render no message when late submit is disallowed", ctx do
      %{conn: conn, user: user, section: section, page_2: page_2} = ctx

      enroll_and_mark_visited(user, section)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      refute has_element?(view, "#page_submit_term", "<li id=\"page_submit_term\">")
    end

    test "page terms render no submit term when late submit is allowed but time limit is nil" do
      terms =
        Oli.Delivery.Page.PrologueTerms.build(
          %Combined{late_submit: :allow, time_limit: nil, scheduling_type: :due_by},
          %SessionContext{
            browser_timezone: "Etc/UTC",
            local_tz: "Etc/UTC",
            author: nil,
            user: nil,
            is_liveview: false,
            section: nil
          },
          false
        )

      refute Enum.any?(terms, fn term -> term.id == "page_submit_term" end)
    end

    test "cannot start new attempt when entering page past due date with late start and late submit disallowed",
         ctx do
      %{conn: conn, user: user, section: section, page_2: page_2} = ctx

      enroll_and_mark_visited(user, section)

      due_date = DateTime.utc_now() |> DateTime.add(-30, :second)

      params = %{
        end_date: due_date,
        late_start: :disallow,
        late_submit: :disallow,
        scheduling_type: :due_by
      }

      get_and_update_section_resource(section.id, page_2.resource_id, params)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_2.slug))

      assert view |> element("#page_due_terms") |> render() =~ "Available:"

      assert view
             |> element("button[id='begin_attempt_button'][disabled]")
             |> has_element?()
    end

    test "cannot start new attempt on adaptive page when entering page past due date with late start and late submit disallowed",
         ctx do
      %{
        conn: conn,
        user: user,
        section: section,
        graded_adaptive_page_revision: graded_adaptive_page
      } = ctx

      enroll_and_mark_visited(user, section)

      start_date = DateTime.utc_now() |> DateTime.add(-7, :day)
      due_date = DateTime.utc_now() |> DateTime.add(-30, :second)

      params = %{
        start_date: start_date,
        end_date: due_date,
        late_start: :disallow,
        late_submit: :disallow,
        scheduling_type: :due_by
      }

      get_and_update_section_resource(section.id, graded_adaptive_page.resource_id, params)

      {:ok, view, _html} =
        live(conn, Utils.prologue_live_path(section.slug, graded_adaptive_page.slug))

      assert view |> element("#page_due_terms") |> render() =~ "Available:"

      assert view
             |> element("button[id='begin_attempt_button'][disabled]")
             |> has_element?()
    end

    test "redirects to prologue when trying to access adaptive page lesson URL directly after due date",
         ctx do
      %{
        conn: conn,
        user: user,
        section: section,
        graded_adaptive_page_revision: graded_adaptive_page
      } = ctx

      enroll_and_mark_visited(user, section)

      start_date = DateTime.utc_now() |> DateTime.add(-7, :day)
      due_date = DateTime.utc_now() |> DateTime.add(-30, :second)

      params = %{
        start_date: start_date,
        end_date: due_date,
        late_start: :disallow,
        late_submit: :disallow,
        scheduling_type: :due_by
      }

      get_and_update_section_resource(section.id, graded_adaptive_page.resource_id, params)

      # Try to access the lesson URL directly (without going through prologue)
      {:error, {:redirect, %{to: redirect_path}}} =
        live(conn, Utils.lesson_live_path(section.slug, graded_adaptive_page.slug))

      # Should redirect to the prologue page
      assert redirect_path =~
               Utils.prologue_live_path(section.slug, graded_adaptive_page.slug)
    end

    test "auto-submits active attempt on adaptive page when re-entering after due date has passed",
         ctx do
      %{
        conn: conn,
        user: user,
        section: section,
        graded_adaptive_page_revision: graded_adaptive_page
      } = ctx

      enroll_and_mark_visited(user, section)

      # Set due date in the future (1 hour from now)
      start_date = DateTime.utc_now() |> DateTime.add(-7, :day)
      due_date = DateTime.utc_now() |> DateTime.add(1, :hour)

      params = %{
        start_date: start_date,
        end_date: due_date,
        late_start: :disallow,
        late_submit: :disallow,
        scheduling_type: :due_by
      }

      get_and_update_section_resource(section.id, graded_adaptive_page.resource_id, params)

      # Create an active attempt (simulating user starting the lesson before deadline)
      _active_attempt =
        create_attempt(user, section, graded_adaptive_page, %{lifecycle_state: :active})

      # Now simulate the due date passing by updating it to the past
      past_due_date = DateTime.utc_now() |> DateTime.add(-30, :second)

      params = %{
        end_date: past_due_date,
        late_start: :disallow,
        late_submit: :disallow,
        scheduling_type: :due_by
      }

      get_and_update_section_resource(section.id, graded_adaptive_page.resource_id, params)

      # Try to access the lesson URL (user re-entering after deadline)
      result = live(conn, Utils.lesson_live_path(section.slug, graded_adaptive_page.slug))

      # The system should auto-submit the attempt and redirect to review
      case result do
        {:error, {:redirect, %{to: redirect_path}}} ->
          # Should redirect to the review page or prologue, not allow continuing the attempt
          assert redirect_path =~ "review" or redirect_path =~ "prologue",
                 "Expected redirect to review or prologue, got: #{redirect_path}"

        {:ok, _view, _html} ->
          flunk(
            "User should not be able to continue the active attempt after the deadline has passed. The attempt should be auto-submitted."
          )
      end
    end

    defp enroll_and_mark_visited(user, section) do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
    end

    defp get_and_update_section_resource(section_id, resource_id, updated_params) do
      Sections.get_section_resource(section_id, resource_id)
      |> put_section_resource_fields(updated_params)
    end
  end

  describe "Gated resources: Prologue view" do
    setup [:user_conn, :create_elixir_project]

    test "does not show the blocking gates warning when the resource is not gated", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

      refute has_element?(view, "div[id='blocking_gates_warning']")
      assert has_element?(view, "button[id='begin_attempt_button']")
    end

    test "does not show the blocking gates warning when the resource is gated but gating condition is not yet met",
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

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

      refute has_element?(view, "div[id='blocking_gates_warning']")
      assert has_element?(view, "button[id='begin_attempt_button']")
    end

    test "shows the blocking gates warning when the page is gated and the gating condition is met",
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

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

      assert has_element?(view, "div[id='blocking_gates_warning']")
      refute has_element?(view, "button[id='begin_attempt_button']")
    end
  end

  describe "gating in Student Preview" do
    setup [:create_elixir_project]

    test "instructors see the restriction students see on a gated graded page", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, page_1)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

      assert has_element?(view, "div[id='blocking_gates_warning']")
      refute has_element?(view, "button[id='begin_attempt_button']")
    end

    test "admins see the restriction students see on a gated graded page", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      {:ok, conn: conn, admin: _admin} = admin_conn(%{conn: conn})
      section = gate_resource_fixture(section, page_1)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

      assert has_element?(view, "div[id='blocking_gates_warning']")
      refute has_element?(view, "button[id='begin_attempt_button']")
    end

    test "a gate on the page's unit restricts the graded page for instructors", %{
      conn: conn,
      section: section,
      unit_1: unit_1,
      page_1: page_1
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, unit_1)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

      assert has_element?(view, "div[id='blocking_gates_warning']")
    end

    test "instructors can reveal and restore a gated graded page without enabling attempts", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, page_1)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

      assert_restricted_prologue(view)

      view |> element("#gating-preview-toggle") |> render_click()

      refute has_element?(view, "div[id='blocking_gates_warning']")
      assert has_element?(view, "#assignment_terms")
      assert has_element?(view, "button[id='begin_attempt_button'][disabled]")
      assert has_element?(view, "#gating-preview-note", "Access conditions bypassed for preview")
      assert has_element?(view, "button#gating-preview-toggle", "Show restricted view")
      assert has_element?(view, "#gating-preview-status", "Page content shown for preview.")
      assert_push_event(view, "js-exec", %{to: "#gating-preview-toggle", attr: "data-focus"})

      view |> element("#gating-preview-toggle") |> render_click()

      assert_restricted_prologue(view)
      assert has_element?(view, "#gating-preview-status", "Restricted view restored.")
    end

    test "admins can reveal a gated graded page", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      {:ok, conn: conn, admin: _admin} = admin_conn(%{conn: conn})
      section = gate_resource_fixture(section, page_1)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

      assert_restricted_prologue(view)

      view |> element("#gating-preview-toggle") |> render_click()

      refute has_element?(view, "div[id='blocking_gates_warning']")
      assert has_element?(view, "#assignment_terms")
    end

    test "learners see only the restriction on a gated graded page and cannot reveal it", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      section = gate_resource_fixture(section, page_1)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

      assert has_element?(view, "div[id='blocking_gates_warning']")
      refute has_element?(view, "#gating-preview-note")

      render_click(view, "toggle_gating_preview", %{})

      refute_push_event(view, "js-exec", %{to: "#gating-preview-toggle"})
      assert has_element?(view, "div[id='blocking_gates_warning']")
      refute has_element?(view, "#assignment_terms")
    end
  end

  defp assert_restricted_prologue(view) do
    assert has_element?(view, "div[id='blocking_gates_warning']")
    refute has_element?(view, "#assignment_terms")
    assert has_element?(view, "#gating-preview-note[role='note']", "Page Access Conditions")
    assert has_element?(view, "button#gating-preview-toggle", "Preview Page")
  end

  describe "offline detector" do
    setup [:user_conn, :create_elixir_project]

    test "does NOT get loaded on prologue", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)

      {:ok, view, _html} = live(conn, Utils.prologue_live_path(section.slug, page_1.slug))

      refute has_element?(view, "div[id='offline_detector']")
    end
  end
end
