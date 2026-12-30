defmodule OliWeb.Delivery.Student.ReviewLiveTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory
  import Ecto.Query, warn: false

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.Page.PageContext
  alias Oli.Delivery.Sections
  alias Oli.Repo
  alias Oli.Resources.ResourceType
  alias OliWeb.Delivery.Student.Utils

  @default_selected_view :gallery

  defp create_attempt(student, section, revision) do
    resource_access =
      insert(:resource_access, %{
        user: student,
        section: section,
        resource: revision.resource,
        score: 5,
        out_of: 10
      })

    resource_attempt =
      insert(:resource_attempt, %{
        resource_access: resource_access,
        revision: revision,
        date_evaluated: DateTime.utc_now(),
        score: 5,
        out_of: 10,
        content: %{model: []},
        lifecycle_state: :active
      })

    resource_attempt
  end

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

    ## pages...
    page_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 1",
        duration_minutes: 10,
        content: %{
          model: [
            %{
              id: "158828742",
              type: "content",
              children: [
                %{
                  id: "3371710400",
                  type: "p",
                  children: [%{text: "Here's some test page content"}]
                }
              ]
            }
          ]
        },
        graded: true
      )

    page_2_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 2",
        duration_minutes: 15,
        objectives: %{
          "attached" => [objective_1_revision.resource_id, objective_2_revision.resource_id]
        },
        graded: true
      )

    page_3_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        title: "Page 3",
        duration_minutes: 5,
        graded: true
      )

    graded_adaptive_page_revision =
      insert(:revision,
        resource_type_id: ResourceType.get_id_by_type("page"),
        graded: true,
        max_attempts: 5,
        title: "Graded Adaptive Page",
        # purpose: :foundation,
        content: %{
          "model" => [],
          "advancedDelivery" => true,
          "displayApplicationChrome" => false,
          "additionalStylesheets" => [
            "/css/delivery_adaptive_themes_default_light.css"
          ]
        }
      )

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
        children: [page_3_revision.resource_id, graded_adaptive_page_revision.resource_id],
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

    ## root container...
    container_revision =
      insert(:revision, %{
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("container"),
        children: [
          unit_1_revision.resource_id
        ],
        title: "Root Container"
      })

    all_revisions =
      [
        objective_1_revision,
        objective_2_revision,
        page_1_revision,
        page_2_revision,
        page_3_revision,
        graded_adaptive_page_revision,
        module_1_revision,
        module_2_revision,
        unit_1_revision,
        container_revision
      ]

    # asociate resources to project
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

    %{
      objective_1: objective_1_revision,
      objective_2: objective_2_revision,
      section: section,
      page_1: page_1_revision,
      page_2: page_2_revision,
      page_3: page_3_revision,
      graded_adaptive_page_revision: graded_adaptive_page_revision,
      module_1: module_1_revision,
      module_2: module_2_revision,
      unit_1: unit_1_revision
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

      attempt = create_attempt(student, section, page_1)

      {:error, {:redirect, %{to: redirect_path}}} =
        live(conn, Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid))

      assert redirect_path ==
               "/users/log_in"
    end
  end

  describe "student" do
    setup [:user_conn, :create_elixir_project]

    for mode <- [:traditional, :one_at_a_time] do
      test "secure #{mode} review retains one exit and no course navigation", c do
        mode = unquote(mode)
        Sections.enroll(c.user.id, c.section.id, [ContextRoles.get_role(:context_learner)])
        Sections.mark_section_visited_for_student(c.section, c.user)
        sr = Sections.get_section_resource(c.section.id, c.page_3.resource_id)
        Oli.Repo.update!(Ecto.Changeset.change(sr, secure_delivery: true, assessment_mode: mode))

        attempt =
          create_attempt(c.user, c.section, c.page_3)
          |> Ecto.Changeset.change(lifecycle_state: :evaluated)
          |> Oli.Repo.update!()

        secure =
          Oli.Accounts.generate_user_session_token(c.user,
            scope: %Oli.Delivery.SecureAssessments.Scope{
              section_id: c.section.id,
              resource_id: c.page_3.resource_id
            }
          )

        conn = c.conn |> recycle() |> init_test_session(%{user_token: secure})
        path = Utils.review_live_path(c.section.slug, c.page_3.slug, attempt.attempt_guid)
        {:ok, view, html} = live(conn, path)
        assert length(Floki.find(Floki.parse_document!(html), "#secure-assessment-content")) == 1
        ensure_content_is_visible(view)
        assert has_element?(view, "form[action='/secure-assessment/exit'][method='post']")
        refute has_element?(view, "[data-role='prev_page']")
        refute has_element?(view, "[data-role='next_page']")
        refute has_element?(view, "a[href='/sections/#{c.section.slug}']")
        ordinary = c.conn |> recycle() |> log_in_user(c.user)
        assert {:ok, ordinary_view, _} = live(ordinary, path)
        ensure_content_is_visible(ordinary_view)
        refute has_element?(ordinary_view, "form[action='/secure-assessment/exit']")
        assert has_element?(ordinary_view, "[data-role='prev_page'], [data-role='next_page']")
        assert Oli.Repo.reload!(attempt).lifecycle_state == :evaluated
      end
    end

    for feedback <- [:disallow, :scheduled] do
      test "adaptive secure and ordinary review retain attempt state with #{feedback} feedback",
           c do
        page = c.graded_adaptive_page_revision
        Sections.enroll(c.user.id, c.section.id, [ContextRoles.get_role(:context_learner)])
        Sections.mark_section_visited_for_student(c.section, c.user)
        sr = Sections.get_section_resource(c.section.id, page.resource_id)

        Oli.Repo.update!(
          Ecto.Changeset.change(sr,
            secure_delivery: true,
            feedback_mode: unquote(feedback),
            feedback_scheduled_date:
              DateTime.utc_now() |> DateTime.add(86_400) |> DateTime.truncate(:second)
          )
        )

        attempt =
          create_attempt(c.user, c.section, page)
          |> Ecto.Changeset.change(
            lifecycle_state: :evaluated,
            state: %{
              "session.tutorialScore" => 987_654,
              "session.currentQuestionScore" => 456_789,
              "session.resume" => "screen-1",
              "app.calculator.input" => 42
            }
          )
          |> Oli.Repo.update!()

        scope = %Oli.Delivery.SecureAssessments.Scope{
          section_id: c.section.id,
          resource_id: page.resource_id
        }

        for secure? <- [true, false] do
          token = Oli.Accounts.generate_user_session_token(c.user, scope: if(secure?, do: scope))
          conn = c.conn |> recycle() |> init_test_session(%{user_token: token})

          html =
            conn
            |> get(
              "/sections/#{c.section.slug}/adaptive_lesson/#{page.slug}/attempt/#{attempt.attempt_guid}/review"
            )
            |> html_response(200)

          props =
            html
            |> Floki.parse_document!()
            |> Floki.find("[data-react-class='Components.Delivery']")
            |> Floki.attribute("data-react-props")
            |> hd()
            |> Jason.decode!()

          assert props["reviewMode"]
          assert !!props["restrictNavigation"] == secure?
          assert props["resourceAttemptState"]["session.tutorialScore"] == 987_654
          assert props["resourceAttemptState"]["session.resume"] == "screen-1"
          assert props["resourceAttemptState"]["app.calculator.input"] == 42

          if secure? do
            assert props["overviewURL"] == Utils.prologue_live_path(c.section.slug, page.slug)

            assert length(Floki.find(Floki.parse_document!(html), "#secure-assessment-content")) ==
                     1
          end
        end

        assert Oli.Repo.reload!(attempt).state == attempt.state
      end
    end

    test "can not access when not enrolled to course", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      {:ok, section} =
        put_section_fields(section, %{
          requires_enrollment: true
        })

      attempt = create_attempt(user, section, page_1)

      {:error, {:redirect, %{to: redirect_path, flash: _flash_msg}}} =
        live(conn, Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid))

      assert redirect_path == "/sections/#{section.slug}/enroll"
    end

    test "can not access when review is not allowed", %{
      conn: conn,
      section: section,
      page_1: page_1,
      user: user
    } do
      # Disallow review submission
      insert(:delivery_setting, %{
        section: section,
        user: user,
        resource: page_1.resource,
        review_submission: :disallow
      })

      Sections.mark_section_visited_for_student(section, user)
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])

      attempt = create_attempt(user, section, page_1)

      {:error, {:redirect, %{to: redirect_path}}} =
        live(conn, Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid))

      assert redirect_path == Utils.learn_live_path(section.slug)
    end

    test "an admin in a project preview follows the student's review rules", %{
      section: section,
      page_1: page_1
    } do
      section = section |> Ecto.Changeset.change(type: :preview) |> Repo.update!()
      admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().content_admin)
      {:ok, %{preview_user: preview_user}} = Oli.Delivery.PreviewContext.establish(admin, section)
      attempt = create_attempt(preview_user, section, page_1)
      conn = log_in_author(build_conn(), admin)
      path = Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid)

      assert {:ok, _view, _html} = live(conn, path)

      insert(:delivery_setting, %{
        section: section,
        user: preview_user,
        resource: page_1.resource,
        review_submission: :disallow
      })

      assert {:error, {:redirect, %{to: redirect_path}}} = live(conn, path)
      assert URI.parse(redirect_path).path == Utils.learn_live_path(section.slug)
    end

    test "redirects when the reviewed attempt was deleted", %{
      conn: conn,
      section: section,
      page_1: page_1,
      user: user
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      attempt = create_attempt(user, section, page_1)
      Repo.delete!(attempt)

      {:error, {:redirect, %{to: redirect_path, flash: _flash_msg}}} =
        live(conn, Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid))

      assert redirect_path == Utils.learn_live_path(section.slug)
    end

    test "can not access when the current user did not originate the attempt", %{
      conn: conn,
      section: section,
      page_1: page_1,
      user: user
    } do
      # another student is enrolled and has an attempt
      another_student = insert(:user)
      Sections.enroll(another_student.id, section.id, [ContextRoles.get_role(:context_learner)])
      another_student_attempt = create_attempt(another_student, section, page_1)

      # current user is enrolled and has an attempt
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      create_attempt(user, section, page_1)

      # we visit the student attempt as a different user
      {:error, {:redirect, %{to: redirect_path}}} =
        live(
          conn,
          Utils.review_live_path(
            section.slug,
            page_1.slug,
            another_student_attempt.attempt_guid
          )
        )

      assert redirect_path == Utils.learn_live_path(section.slug)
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
      attempt = create_attempt(user, section, page_1)

      {:ok, view, _html} =
        live(conn, Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid))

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

    test "can see page info on header", %{
      conn: conn,
      user: user,
      section: section,
      objective_1: o1,
      objective_2: o2,
      page_2: page_2
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      attempt = create_attempt(user, section, page_2)

      {:ok, view, _html} =
        live(conn, Utils.review_live_path(section.slug, page_2.slug, attempt.attempt_guid))

      ensure_content_is_visible(view)

      assert has_element?(view, ~s{div[data-role="container label"]}, "Module 1")
      assert has_element?(view, ~s{div[data-role="page numbering index"]}, "2.")
      assert has_element?(view, ~s{h1[data-role="page title"]}, "Page 2")
      assert has_element?(view, ~s{div[data-role="page read time"]}, "15")
      assert has_element?(view, ~s{div[data-role="page schedule"]}, "Tue Nov 14, 2023")

      assert has_element?(
               view,
               ~s{[data-testid="objective-#{o1.resource_id}-title"]},
               "this is the first objective"
             )

      assert has_element?(
               view,
               ~s{[data-testid="objective-#{o2.resource_id}-title"]},
               "this is the second objective"
             )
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
      attempt = create_attempt(user, section, page_2)

      {:ok, view, _html} =
        live(conn, Utils.review_live_path(section.slug, page_2.slug, attempt.attempt_guid))

      ensure_content_is_visible(view)

      refute has_element?(view, ~s{div[data-role="container label"]})
      assert has_element?(view, ~s{div[data-role="page numbering index"]}, "2.")
      assert has_element?(view, ~s{h1[data-role="page title"]}, "Page 2")
    end

    test "loads review header for pages inside an unnumbered unit", %{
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
      attempt = create_attempt(user, section, page_2)

      {:ok, view, _html} =
        live(conn, Utils.review_live_path(section.slug, page_2.slug, attempt.attempt_guid))

      ensure_content_is_visible(view)

      refute has_element?(view, ~s{div[data-role="container label"]})
      assert has_element?(view, ~s{div[data-role="page numbering index"]}, "2.")
      assert has_element?(view, ~s{h1[data-role="page title"]}, "Page 2")
    end

    test "back to summary screen button redirects to the prologue page", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      attempt = create_attempt(user, section, page_1)

      request_path = Utils.learn_live_path(section.slug, target_resource_id: page_1.resource_id)

      {:ok, view, _html} =
        live(
          conn,
          Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid,
            request_path: request_path
          )
        )

      ensure_content_is_visible(view)
      assert has_element?(view, ~s{section[data-role="page-content"][aria-label="Page content"]})

      view
      |> element(~s{a[data-role="back-to-summary-link"]})
      |> render_click

      assert_redirected(
        view,
        Utils.lesson_live_path(section.slug, page_1.slug, request_path: request_path)
      )
    end

    test "Student Preview keeps the Return when going back to the summary screen", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      attempt = create_attempt(user, section, page_1)
      request_path = Utils.learn_live_path(section.slug, target_resource_id: page_1.resource_id)
      return_to = "/sections/#{section.slug}/manage"

      {:ok, view, _html} =
        live(
          conn,
          Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid,
            request_path: request_path,
            return_to: return_to
          )
        )

      ensure_content_is_visible(view)

      # Reviewing one's own attempt is Student Preview, so the header stays.
      assert has_element?(view, "#instructor-preview-header[data-preview-view='student']")

      view
      |> element(~s{a[data-role="back-to-summary-link"]})
      |> render_click

      assert_redirected(
        view,
        Utils.lesson_live_path(section.slug, page_1.slug,
          request_path: request_path,
          return_to: return_to
        )
      )
    end

    test "an instructor reviewing a student's attempt does not get the Student Preview header", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      student = insert(:user)
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])
      attempt = create_attempt(student, section, page_1)

      {:ok, view, html} =
        live(conn, Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid))

      refute html =~ ~s(id="instructor-preview-header")

      ensure_content_is_visible(view)

      refute has_element?(view, "#instructor-preview-header")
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
      attempt = create_attempt(user, section, page_1)

      {:ok, view, _html} =
        live(conn, Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid))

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
      attempt = create_attempt(user, section, page_1)

      # when the request path is not the learn view, it keeps it when navigating between pages
      request_path = ~p"/sections/#{section.slug}/student_schedule"

      {:ok, view, _html} =
        live(
          conn,
          Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid,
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

    test "redirects to the learn page when the next or previous page corresponds to a container",
         %{
           conn: conn,
           user: user,
           section: section,
           page_2: page_2,
           page_3: page_3,
           module_2: module_2
         } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      attempt = create_attempt(user, section, page_2)
      _attempt_2 = create_attempt(user, section, page_3)

      # next page is a container
      {:ok, view, _html} =
        live(
          conn,
          Utils.review_live_path(section.slug, page_2.slug, attempt.attempt_guid,
            selected_view: @default_selected_view
          )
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
      {:ok, view, _html} =
        live(
          conn,
          Utils.lesson_live_path(section.slug, page_3.slug, selected_view: @default_selected_view)
        )

      ensure_content_is_visible(view)

      view
      |> element(~s{div[data-role="prev_page"] a})
      |> render_click

      assert_redirected(
        view,
        Utils.learn_live_path(section.slug,
          target_resource_id: module_2.resource_id,
          selected_view: @default_selected_view
        )
      )
    end

    test "back link returns to the learn page", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      attempt = create_attempt(user, section, page_1)

      request_path = Utils.learn_live_path(section.slug, target_resource_id: page_1.resource_id)

      {:ok, view, _html} =
        live(
          conn,
          Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid,
            request_path: request_path
          )
        )

      ensure_content_is_visible(view)

      view
      |> element(~s{div[data-role="back_link"] a})
      |> render_click

      assert_redirected(
        view,
        request_path
      )
    end

    test "does not show adaptive debugger link to learners", %{
      conn: conn,
      user: user,
      section: section,
      graded_adaptive_page_revision: graded_adaptive_page_revision
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      attempt = create_attempt(user, section, graded_adaptive_page_revision)

      conn =
        get(
          conn,
          "/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page_revision.slug}/attempt/#{attempt.attempt_guid}/review"
        )

      html = html_response(conn, 200)
      refute html =~ ~s(/sections/#{section.slug}/debugger/#{attempt.attempt_guid})
    end
  end

  describe "instructor" do
    setup [:instructor_conn, :create_elixir_project]

    test "can access to adaptive page review", %{
      conn: conn,
      instructor: instructor,
      section: section,
      graded_adaptive_page_revision: graded_adaptive_page_revision
    } do
      user = insert(:user)

      Sections.mark_section_visited_for_student(section, user)
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      attempt = create_attempt(user, section, graded_adaptive_page_revision)

      initial_path =
        Utils.review_live_path(
          section.slug,
          graded_adaptive_page_revision.slug,
          attempt.attempt_guid
        )

      conn = get(conn, initial_path)

      assert redirected_to(conn, 302) =~
               "/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page_revision.slug}/attempt/#{attempt.attempt_guid}/review"

      conn =
        recycle(conn)
        |> log_in_user(instructor)

      conn =
        get(
          conn,
          "/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page_revision.slug}/attempt/#{attempt.attempt_guid}/review"
        )

      assert html_response(conn, 200) =~ "Graded Adaptive Page"
    end

    test "does not show adaptive debugger link to instructors", %{
      conn: conn,
      instructor: instructor,
      section: section,
      graded_adaptive_page_revision: graded_adaptive_page_revision
    } do
      user = insert(:user)

      Sections.mark_section_visited_for_student(section, user)
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      attempt = create_attempt(user, section, graded_adaptive_page_revision)

      conn =
        recycle(conn)
        |> log_in_user(instructor)

      conn =
        get(
          conn,
          "/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page_revision.slug}/attempt/#{attempt.attempt_guid}/review"
        )

      html = html_response(conn, 200)
      refute html =~ ~s(/sections/#{section.slug}/debugger/#{attempt.attempt_guid})
    end

    test "can access student attempt even when review_submission is disallowed", %{
      conn: conn,
      instructor: instructor,
      section: section,
      page_1: page_1
    } do
      student = insert(:user)

      # Enroll both instructor and student
      {:ok, _enrollment} =
        Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, _enrollment} =
        Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      Sections.mark_section_visited_for_student(section, student)

      # Disallow review submission for this page
      section_resource = Sections.get_section_resource(section.id, page_1.resource_id)
      put_section_resource_fields(section_resource, %{review_submission: :disallow})

      # Create an attempt for the student
      attempt = create_attempt(student, section, page_1)

      # Verify instructor role is set correctly
      user_roles = Sections.get_user_roles(instructor, section.slug)
      assert user_roles.is_instructor? == true

      # Instructor should be able to access the student's attempt
      {:ok, view, _html} =
        live(conn, Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid))

      ensure_content_is_visible(view)
      assert has_element?(view, "span", "The best course ever!")
      assert has_element?(view, ~s{h1[data-role="page title"]}, "Page 1")
    end

    test "student cannot access attempt when review_submission is disallowed", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      student = insert(:user)

      # Enroll student
      {:ok, _enrollment} =
        Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      Sections.mark_section_visited_for_student(section, student)

      # Disallow review submission for this page
      section_resource = Sections.get_section_resource(section.id, page_1.resource_id)
      put_section_resource_fields(section_resource, %{review_submission: :disallow})

      # Create an attempt for the student
      attempt = create_attempt(student, section, page_1)

      # Log in as the student
      conn = log_in_user(conn, student)

      # Student should NOT be able to access their own attempt
      {:error, {:redirect, %{to: redirect_path}}} =
        live(conn, Utils.review_live_path(section.slug, page_1.slug, attempt.attempt_guid))

      assert redirect_path == Utils.learn_live_path(section.slug)
    end
  end

  describe "admin" do
    setup [:admin_conn, :create_elixir_project]

    test "can access to adaptive page review", %{
      conn: conn,
      section: section,
      graded_adaptive_page_revision: graded_adaptive_page_revision,
      admin: admin
    } do
      user = insert(:user)

      Sections.mark_section_visited_for_student(section, user)

      attempt = create_attempt(user, section, graded_adaptive_page_revision)

      initial_path =
        Utils.review_live_path(
          section.slug,
          graded_adaptive_page_revision.slug,
          attempt.attempt_guid
        )

      conn = get(conn, initial_path)

      assert redirected_to(conn, 302) =~
               "/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page_revision.slug}/attempt/#{attempt.attempt_guid}/review"

      conn =
        recycle(conn)
        |> log_in_author(admin)

      conn =
        get(
          conn,
          "/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page_revision.slug}/attempt/#{attempt.attempt_guid}/review"
        )

      assert html_response(conn, 200) =~ "Graded Adaptive Page"
    end

    test "shows adaptive debugger link to admins in a new tab", %{
      conn: conn,
      section: section,
      graded_adaptive_page_revision: graded_adaptive_page_revision,
      admin: admin
    } do
      user = insert(:user)

      Sections.mark_section_visited_for_student(section, user)
      attempt = create_attempt(user, section, graded_adaptive_page_revision)

      conn =
        recycle(conn)
        |> log_in_author(admin)

      conn =
        get(
          conn,
          "/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page_revision.slug}/attempt/#{attempt.attempt_guid}/review"
        )

      html = html_response(conn, 200)

      assert html =~ "/sections/#{section.slug}/debugger/#{attempt.attempt_guid}"
    end
  end

  describe "instructor preview notes" do
    setup [:user_conn]

    setup do
      bank_selection_section_fixture()
    end

    test "shows a note before each bank-selected question when instructors review their own attempt",
         %{conn: conn, user: user, section: section, bank_page: bank_page} do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      attempt = visit_bank_page(section, bank_page, user)

      {:ok, view, _html} =
        live(conn, Utils.review_live_path(section.slug, bank_page.slug, attempt.attempt_guid))

      ensure_content_is_visible(view)

      assert view
             |> render()
             |> Floki.parse_document!()
             |> Floki.find("[data-instructor-preview-note]")
             |> length() == 2

      assert has_element?(
               view,
               "[data-instructor-preview-note]",
               "This is one example of a question students may receive from the activity bank."
             )
    end

    test "does not show notes when instructors review a student's attempt", %{
      conn: conn,
      user: user,
      section: section,
      bank_page: bank_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      student = insert(:user)
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])
      attempt = visit_bank_page(section, bank_page, student)

      {:ok, view, _html} =
        live(conn, Utils.review_live_path(section.slug, bank_page.slug, attempt.attempt_guid))

      ensure_content_is_visible(view)

      assert has_element?(view, ".activity-container")
      refute has_element?(view, "[data-instructor-preview-note]")
    end
  end

  defp visit_bank_page(section, bank_page, user) do
    %PageContext{resource_attempts: [attempt | _]} =
      PageContext.create_for_visit(section, bank_page.slug, user, UUID.uuid4())

    attempt
  end

  defp ensure_content_is_visible(view) do
    # the content of the page will not be rendered until the socket is connected
    # and the client side confirms that the scripts are loaded
    view
    |> element("#eventIntercept")
    |> render_hook("survey_scripts_loaded", %{"loaded" => true})
  end
end
