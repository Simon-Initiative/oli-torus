defmodule OliWeb.Delivery.Instructor.PreviewLessonLiveTest do
  use OliWeb.ConnCase

  import Ecto.Query
  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Oli.Activities
  alias Oli.Analytics.Summary.ResourceSummary
  alias Oli.Delivery.InstructorCustomizations
  alias Oli.Delivery.InstructorCustomizations.ActivityExclusion
  alias Oli.Delivery.Sections
  alias Oli.Publishing.DeliveryResolver
  alias Oli.Rendering.Content.JumpNavigation
  alias Oli.Resources.Collaboration.CollabSpaceConfig

  alias Oli.Delivery.Attempts.Core.{
    ActivityAttempt,
    PartAttempt,
    ResourceAccess,
    ResourceAttempt
  }

  alias Oli.Repo
  alias Oli.Seeder
  alias OliWeb.PreviewContext
  alias OliWeb.Delivery.Instructor.{PreviewPageContext, PreviewReturn, PreviewRoutes}

  describe "instructor basic page preview lesson" do
    setup [:setup_preview_section]

    test "renders a basic page at the explicit preview lesson route", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      {:ok, view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert html =~ ~s|id="instructor-preview-header"|
      assert html =~ ~s|<main id="main"|
      assert html =~ "page1"
      assert html =~ "instructor-preview-activity-wrapper"
      assert html =~ "/js/oli_multiple_choice_preview.js"
      refute html =~ "/js/oli_multiple_choice_authoring.js"
      refute html =~ "Page Discussion"
      assert has_element?(view, "#instructor-preview-lesson[data-preview-customization-copy]")

      assert has_element?(
               view,
               "#instructor-preview-lesson [data-preview-customization-status][role='status'][aria-live='polite'][phx-update='ignore']"
             )
    end

    test "renders learning objective coverage and overall available points", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      {:ok, view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert has_element?(view, "#preview-learning-objective-summary")
      assert html =~ "LEARNING OBJECTIVES &amp; PROFICIENCY"
      assert html =~ "Question counts update as questions are removed or restored"
      assert html =~ "objective one"
      assert html =~ "1 question"
      assert has_element?(view, "#preview-learning-objective-summary [role='list']")
      assert html =~ "Overall Points Available"
      assert html =~ ~s|id="preview-overall-points-available"|
      assert html =~ ~s|aria-label="Overall Points Available 10"|
    end

    test "uses preview lesson URLs for in-preview navigation and preserves safe return context",
         %{
           conn: conn,
           section: section,
           page_revision: page_revision,
           next_page_revision: next_page_revision
         } do
      {:ok, _view, html} =
        live(
          conn,
          PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
            "return_to" => "/sections/#{section.slug}/remix?from=curriculum"
          })
        )

      assert html =~ PreviewRoutes.lesson_path(section.slug, next_page_revision.slug)
      assert html =~ "return_to=%2Fsections%2F#{section.slug}%2Fremix%3Ffrom%3Dcurriculum"
      assert html =~ "id=\"bottom-bar-wrapper\""
    end

    test "records the instructor's outline panel preference", %{
      conn: conn,
      section: section,
      page_revision: page_revision,
      user: user
    } do
      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      render_hook(view, "toggle_outline_sidebar", %{})

      event = assert_audited(:preferences_changed, actor: user, source: :ui)
      assert event.changes["page_outline_panel_active?"]["after"] == true
    end

    test "does not render the outline and notes toggles for graded preview pages", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      refute has_element?(view, "#toggle_outline_button")
      refute has_element?(view, "#toggle_notes_button")
    end

    test "back link returns to preview learn with preserved state", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      preview_learn_path =
        PreviewRoutes.learn_path(section.slug, %{
          "selected_view" => "outline",
          "sidebar_expanded" => "false",
          "target_resource_id" => page_revision.resource_id
        })

      {:ok, view, _html} =
        live(
          conn,
          PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
            "return_to" => preview_learn_path
          })
        )

      view
      |> element(~s{div[data-role="back_link"] a})
      |> render_click()

      assert_redirect(view, preview_learn_path)
    end

    test "back link falls back to request_path when return_to is absent", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      request_path = "/sections/#{section.slug}/instructor/assignments"

      {:ok, view, _html} =
        live(
          conn,
          PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
            "request_path" => request_path
          })
        )

      view
      |> element(~s{div[data-role="back_link"] a})
      |> render_click()

      assert_redirect(view, request_path)
    end

    test "back link returns to preview learn when request_path is not provided", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      overview_path = "/sections/#{section.slug}/instructor_dashboard/overview/course_content"

      {:ok, view, _html} =
        live(
          conn,
          PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
            "return_to" => overview_path
          })
        )

      view
      |> element(~s{div[data-role="back_link"] a})
      |> render_click()

      assert_redirect(
        view,
        PreviewRoutes.learn_path(section.slug, %{
          "target_resource_id" => page_revision.resource_id,
          "selected_view" => "gallery",
          "sidebar_expanded" => true,
          "return_to" => overview_path
        })
      )
    end

    test "renders all decision point alternatives in instructor preview", %{
      conn: conn,
      section: section,
      project: project,
      publication: publication,
      page_revision: page_revision
    } do
      alternatives_revision =
        insert(:revision,
          author_id: page_revision.author_id,
          resource_type_id: Oli.Resources.ResourceType.id_for_alternatives(),
          content: %{
            "strategy" => "upgrade_decision_point",
            "options" => [
              %{"id" => "control", "name" => "Control"},
              %{"id" => "treatment", "name" => "Treatment"}
            ]
          }
        )

      insert(:project_resource,
        project_id: project.id,
        resource_id: alternatives_revision.resource_id
      )

      insert(:published_resource,
        publication: publication,
        resource: alternatives_revision.resource,
        revision: alternatives_revision
      )

      insert(:section_resource,
        section: section,
        project: project,
        resource_id: alternatives_revision.resource_id
      )

      {:ok, page_revision} =
        Oli.Resources.update_revision(page_revision, %{
          content: %{
            "model" => [
              %{
                "id" => "decision-point",
                "type" => "alternatives",
                "alternatives_id" => alternatives_revision.resource_id,
                "strategy" => "upgrade_decision_point",
                "children" => [
                  %{
                    "id" => "control-alternative",
                    "type" => "alternative",
                    "value" => "control",
                    "children" => [
                      %{
                        "id" => "control-content",
                        "type" => "content",
                        "children" => [
                          %{
                            "id" => "control-copy",
                            "type" => "p",
                            "children" => [%{"text" => "Control copy"}]
                          }
                        ]
                      }
                    ]
                  },
                  %{
                    "id" => "treatment-alternative",
                    "type" => "alternative",
                    "value" => "treatment",
                    "children" => [
                      %{
                        "id" => "treatment-content",
                        "type" => "content",
                        "children" => [
                          %{
                            "id" => "treatment-copy",
                            "type" => "p",
                            "children" => [%{"text" => "Treatment copy"}]
                          }
                        ]
                      }
                    ]
                  }
                ]
              }
            ]
          }
        })

      {:ok, view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert html =~ "Control copy"
      assert html =~ "Treatment copy"
      assert html =~ "experiment policy assigns one alternative to each learner"
      assert has_element?(view, ~s|[phx-hook="PreviewAlternativesTabs"]|)

      {:ok, _alternatives_revision} =
        Oli.Resources.update_revision(alternatives_revision, %{
          content: %{
            "strategy" => "user_section_preference",
            "options" => alternatives_revision.content["options"]
          }
        })

      {:ok, preference_view, _html} =
        live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert has_element?(
               preference_view,
               "#alternatives-selector-#{alternatives_revision.resource_id}"
             )

      assert render(preference_view) =~
               "stored as their preference for the section"
    end

    test "back link falls back to preview schedule request_path when return_to is absent", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      request_path = "/sections/#{section.slug}/instructor/student_schedule"

      {:ok, view, _html} =
        live(
          conn,
          PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
            "request_path" => request_path
          })
        )

      view
      |> element(~s{div[data-role="back_link"] a})
      |> render_click()

      assert_redirect(view, request_path)
    end

    test "uses the return context when safe and falls back when unsafe", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      {:ok, _view, html} =
        live(
          conn,
          PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
            "return_to" => "/sections/#{section.slug}/remix?from=curriculum"
          })
        )

      assert html =~ ~s|href="/sections/#{section.slug}/remix?from=curriculum"|
      assert html =~ "Return to Customize Content"

      {:ok, _view, html} =
        live(
          conn,
          PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
            "return_to" => "https://example.com/bad"
          })
        )

      assert html =~ ~s|href="/sections/#{section.slug}/instructor_dashboard/insights/dashboard"|
      assert html =~ "Exit to Instructor Dashboard"
    end

    test "back link returns to template Customize Content when previewing through product remix",
         %{
           conn: conn,
           section: section,
           page_revision: page_revision
         } do
      return_to = "/workspaces/course_author/history_of_football/products/#{section.slug}/remix"

      {:ok, _view, html} =
        live(
          conn,
          PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
            "return_to" => return_to
          })
        )

      assert html =~ ~s|href="#{return_to}"|
      assert html =~ "Return to Customize Content"

      assert html =~
               "return_to=%2Fworkspaces%2Fcourse_author%2Fhistory_of_football%2Fproducts%2F#{section.slug}%2Fremix"
    end

    test "rejects absolute template Customize Content return URLs with valid remix paths", %{
      section: section
    } do
      valid_path = "/workspaces/course_author/history_of_football/products/#{section.slug}/remix"
      fallback_path = PreviewReturn.fallback_path(section.slug)

      assert PreviewReturn.sanitize_return_to(
               "https://attacker.example#{valid_path}",
               section.slug
             ) ==
               fallback_path

      assert PreviewReturn.sanitize_return_to(
               "http://attacker.example#{valid_path}",
               section.slug
             ) ==
               fallback_path

      assert PreviewReturn.sanitize_return_to("//attacker.example#{valid_path}", section.slug) ==
               fallback_path
    end

    test "drops an unsafe request_path while preserving a safe return_to", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      {:ok, _view, html} =
        live(
          conn,
          PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
            "return_to" => "/sections/#{section.slug}/remix?from=curriculum",
            "request_path" => "https://example.com/bad"
          })
        )

      refute html =~ "request_path=https%3A%2F%2Fexample.com%2Fbad"
      assert html =~ "return_to=%2Fsections%2F#{section.slug}%2Fremix%3Ffrom%3Dcurriculum"
    end

    test "keeps adaptive preview handled by the existing controller route", %{
      conn: conn,
      section: section,
      adaptive_page_revision: adaptive_page_revision
    } do
      {:error, {:redirect, %{to: path}}} =
        live(conn, PreviewRoutes.lesson_path(section.slug, adaptive_page_revision.slug))

      assert path == PreviewRoutes.adaptive_page_path(section.slug, adaptive_page_revision.slug)
    end

    test "does not create learner delivery side effects for a basic page", %{
      conn: conn,
      section: section,
      user: user,
      page_revision: page_revision
    } do
      before_counts = side_effect_counts(section, user, page_revision)

      {:ok, _view, _html} =
        live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert side_effect_counts(section, user, page_revision) == before_counts
    end

    test "remove hook event stores an exclusion and shows a success flash", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      activity_resource_id = first_activity_resource_id(page_revision)

      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      html =
        view
        |> element("#instructor-preview-lesson")
        |> render_hook("toggle_preview_activity_customization", %{
          "action" => "remove",
          "target" => %{
            "kind" => "embedded_activity",
            "pageResourceId" => page_revision.resource_id,
            "activityResourceId" => activity_resource_id
          }
        })

      assert html =~ "Question removed from this page."
      assert html =~ "0 questions"
      assert html =~ ~s|aria-label="Overall Points Available 0"|

      exclusions =
        InstructorCustomizations.get_page_exclusions(section.id, page_revision.resource_id)

      assert Enum.any?(exclusions, fn exclusion ->
               exclusion.kind == :embedded_activity and
                 exclusion.excluded_resource_id == activity_resource_id
             end)
    end

    test "restore hook event removes an exclusion and shows a success flash", %{
      conn: conn,
      section: section,
      user: user,
      page_revision: page_revision
    } do
      activity_resource_id = first_activity_resource_id(page_revision)

      {:ok, _view} =
        InstructorCustomizations.exclude_activity(
          section,
          page_revision.resource_id,
          activity_resource_id,
          actor: user
        )

      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      html =
        view
        |> element("#instructor-preview-lesson")
        |> render_hook("toggle_preview_activity_customization", %{
          "action" => "restore",
          "target" => %{
            "kind" => "embedded_activity",
            "pageResourceId" => page_revision.resource_id,
            "activityResourceId" => activity_resource_id
          }
        })

      assert html =~ "Question restored to this page."
      assert html =~ "1 question"
      assert html =~ ~s|aria-label="Overall Points Available 10"|

      assert InstructorCustomizations.get_page_exclusions(section.id, page_revision.resource_id) ==
               []
    end

    test "invalid hook target is rejected and does not write exclusions", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      activity_resource_id = first_activity_resource_id(page_revision)

      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      html =
        view
        |> element("#instructor-preview-lesson")
        |> render_hook("toggle_preview_activity_customization", %{
          "action" => "remove",
          "target" => %{
            "kind" => "embedded_activity",
            "pageResourceId" => page_revision.resource_id + 999_999,
            "activityResourceId" => activity_resource_id
          }
        })

      assert html =~ "Unable to update a question outside this page preview."

      assert InstructorCustomizations.get_page_exclusions(section.id, page_revision.resource_id) ==
               []
    end

    test "renders activity bank selections through the React preview custom element", %{
      conn: conn
    } do
      %{conn: conn, section: section, page_revision: page_revision} =
        setup_activity_bank_selection_preview(conn)

      {:ok, _view, html} =
        live(
          conn,
          PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
            "return_to" => "/sections/#{section.slug}/remix?from=curriculum"
          })
        )

      assert html =~ "oli-activity-bank-selection-preview"
      assert html =~ "/js/instructor_preview_components.js"
      assert html =~ "/js/oli_multiple_choice_preview.js"
      assert html =~ "&quot;availableCount&quot;:2"
      assert html =~ "&quot;selectedCount&quot;:2"
      assert html =~ "&quot;selectionCriteriaHtml&quot;"
      refute html =~ "&quot;criteria&quot;"
      refute html =~ "&quot;criteriaHelperText&quot;"
      refute html =~ "&quot;manageQuestionsUrl&quot;:null"

      expected_request_path =
        PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
          "return_to" => "/sections/#{section.slug}/remix?from=curriculum"
        }) <> "#" <> JumpNavigation.selection_target_id("test_selection")

      assert html =~ "request_path=#{URI.encode_www_form(expected_request_path)}"

      assert html =~
               "return_to=%2Fsections%2F#{section.slug}%2Fremix%3Ffrom%3Dcurriculum"

      assert html =~ "&quot;sampleActivity&quot;"
      refute html =~ "jumbotron selection"
    end

    test "renders selection criteria with included and excluded activity type labels", %{
      conn: conn
    } do
      cata = Activities.get_registration_by_slug("oli_check_all_that_apply")
      mcq = Activities.get_registration_by_slug("oli_multiple_choice")

      selection_logic = %{
        "conditions" => %{
          "operator" => "all",
          "children" => [
            %{"fact" => "type", "operator" => "contains", "value" => [cata.id]},
            %{"fact" => "type", "operator" => "does_not_contain", "value" => [mcq.id]}
          ]
        }
      }

      %{conn: conn, section: section, page_revision: page_revision} =
        setup_activity_bank_selection_preview(conn,
          activity_slug: "oli_check_all_that_apply",
          activity_count: 1,
          selection_count: 1,
          selection_logic: selection_logic
        )

      {:ok, _view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert html =~ "Selection criteria:"
      assert html =~ "Activities must match"
      assert html =~ "of the following."
      assert html =~ "Activity Types contain:"
      assert html =~ "Check All That Apply"
      assert html =~ "Activity Types do not contain:"
      assert html =~ "Multiple Choice"
    end

    test "renders bank selection sample with authoring fallback when no preview component exists",
         %{
           conn: conn
         } do
      %{conn: conn, section: section, page_revision: page_revision} =
        setup_activity_bank_selection_preview(conn,
          activity_slug: "oli_short_answer",
          activity_count: 1,
          selection_count: 1
        )

      {:ok, _view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert html =~ "/js/oli_short_answer_authoring.js"
      assert html =~ "&quot;previewElement&quot;:&quot;oli-short-answer-authoring&quot;"
      assert html =~ "&quot;renderMode&quot;:&quot;authoring_fallback&quot;"
      assert html =~ "&quot;sampleActivity&quot;"
    end

    test "renders learning objectives for the sampled bank activity", %{conn: conn} do
      %{conn: conn, section: section, page_revision: page_revision} =
        setup_activity_bank_selection_preview(conn,
          activity_count: 1,
          selection_count: 1,
          objective_title: "Football fundamentals"
        )

      {:ok, _view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert html =~ "&quot;learningObjectives&quot;:[&quot;Football fundamentals&quot;]"
    end

    test "bank selection remove hook event stores an exclusion and shows a success flash", %{
      conn: conn
    } do
      %{conn: conn, section: section, page_revision: page_revision} =
        setup_activity_bank_selection_preview(conn)

      page_resource_id = page_revision.resource_id

      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      html =
        view
        |> element("#instructor-preview-lesson")
        |> render_hook("toggle_preview_activity_customization", %{
          "action" => "remove",
          "target" => %{
            "kind" => "bank_selection",
            "pageResourceId" => page_resource_id,
            "selectionId" => "test_selection"
          }
        })

      assert_reply(view, %{
        ok: true,
        target: %{
          kind: "bank_selection",
          pageResourceId: ^page_resource_id,
          selectionId: "test_selection"
        },
        selectionId: "test_selection",
        availableCount: 0,
        visualState: "removed",
        statusPill: %{kind: "removed", label: "Removed"},
        actions: [%{kind: "restore", label: "Restore"}]
      })

      assert html =~ "Activity bank selection removed"

      exclusions =
        InstructorCustomizations.get_page_exclusions(section.id, page_revision.resource_id)

      assert Enum.any?(exclusions, fn exclusion ->
               exclusion.kind == :bank_selection and exclusion.selection_id == "test_selection"
             end)
    end

    test "bank selection restore hook event removes an exclusion and returns contract state", %{
      conn: conn
    } do
      %{conn: conn, section: section, page_revision: page_revision, user: user} =
        setup_activity_bank_selection_preview(conn)

      page_resource_id = page_revision.resource_id

      {:ok, _view} =
        InstructorCustomizations.exclude_bank_selection(
          section,
          page_resource_id,
          "test_selection",
          actor: user
        )

      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      html =
        view
        |> element("#instructor-preview-lesson")
        |> render_hook("toggle_preview_activity_customization", %{
          "action" => "restore",
          "target" => %{
            "kind" => "bank_selection",
            "pageResourceId" => page_resource_id,
            "selectionId" => "test_selection"
          }
        })

      assert_reply(view, %{
        ok: true,
        target: %{
          kind: "bank_selection",
          pageResourceId: ^page_resource_id,
          selectionId: "test_selection"
        },
        selectionId: "test_selection",
        availableCount: 2,
        visualState: "default",
        statusPill: nil,
        actions: [%{kind: "remove", label: "Remove"}]
      })

      assert html =~ "Activity bank selection restored"

      assert InstructorCustomizations.get_page_exclusions(section.id, page_revision.resource_id) ==
               []
    end

    test "bank selection hook rejects stale page targets without writing", %{conn: conn} do
      %{conn: conn, section: section, page_revision: page_revision} =
        setup_activity_bank_selection_preview(conn)

      page_resource_id = page_revision.resource_id
      stale_page_resource_id = page_resource_id + 999_999

      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      html =
        view
        |> element("#instructor-preview-lesson")
        |> render_hook("toggle_preview_activity_customization", %{
          "action" => "remove",
          "target" => %{
            "kind" => "bank_selection",
            "pageResourceId" => stale_page_resource_id,
            "selectionId" => "test_selection"
          }
        })

      assert_reply(view, %{
        ok: false,
        reason: :invalid_page_target,
        target: %{
          kind: "bank_selection",
          pageResourceId: ^stale_page_resource_id,
          selectionId: "test_selection"
        }
      })

      assert html =~ "Unable to update an activity bank selection outside this page preview."

      assert InstructorCustomizations.get_page_exclusions(section.id, page_revision.resource_id) ==
               []
    end

    test "bank selection hook rejects unknown selection targets without writing", %{conn: conn} do
      %{conn: conn, section: section, page_revision: page_revision} =
        setup_activity_bank_selection_preview(conn)

      page_resource_id = page_revision.resource_id

      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      html =
        view
        |> element("#instructor-preview-lesson")
        |> render_hook("toggle_preview_activity_customization", %{
          "action" => "remove",
          "target" => %{
            "kind" => "bank_selection",
            "pageResourceId" => page_resource_id,
            "selectionId" => "missing_selection"
          }
        })

      assert_reply(view, %{
        ok: false,
        reason: :invalid_selection_target,
        target: %{
          kind: "bank_selection",
          pageResourceId: ^page_resource_id,
          selectionId: "missing_selection"
        }
      })

      assert html =~ "Unable to update an activity bank selection that is not part of this page."

      assert InstructorCustomizations.get_page_exclusions(section.id, page_revision.resource_id) ==
               []
    end

    test "bank selection hook rejects malformed targets without writing", %{conn: conn} do
      %{conn: conn, section: section, page_revision: page_revision} =
        setup_activity_bank_selection_preview(conn)

      page_resource_id = page_revision.resource_id

      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      html =
        view
        |> element("#instructor-preview-lesson")
        |> render_hook("toggle_preview_activity_customization", %{
          "action" => "remove",
          "target" => %{
            "kind" => "bank_selection",
            "pageResourceId" => page_resource_id
          }
        })

      assert_reply(view, %{ok: false, reason: :malformed_target})

      assert html =~
               "Unable to update an activity bank selection because the request was incomplete."

      assert InstructorCustomizations.get_page_exclusions(section.id, page_revision.resource_id) ==
               []
    end

    test "bank selection hook rejects invalid actions without writing", %{conn: conn} do
      %{conn: conn, section: section, page_revision: page_revision} =
        setup_activity_bank_selection_preview(conn)

      page_resource_id = page_revision.resource_id

      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      html =
        view
        |> element("#instructor-preview-lesson")
        |> render_hook("toggle_preview_activity_customization", %{
          "action" => "archive",
          "target" => %{
            "kind" => "bank_selection",
            "pageResourceId" => page_resource_id,
            "selectionId" => "test_selection"
          }
        })

      assert_reply(view, %{
        ok: false,
        reason: :invalid_action,
        target: %{
          kind: "bank_selection",
          pageResourceId: ^page_resource_id,
          selectionId: "test_selection"
        }
      })

      assert html =~ "Unable to update this activity bank selection."

      assert InstructorCustomizations.get_page_exclusions(section.id, page_revision.resource_id) ==
               []
    end

    test "renders and dismisses scored warning banner when students have started attempts", %{
      conn: conn
    } do
      %{conn: conn, section: section, page_revision: page_revision} =
        setup_activity_bank_selection_preview(conn)

      create_page_attempt(section, page_revision)

      {:ok, view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert html =~ "preview-attempt-warning-banner"
      assert html =~ "w-[90%]"
      assert html =~ "max-w-[1280px]"

      assert html =~
               "Students have already started this assessment. Removing or restoring questions and activity bank selections will only impact future attempts."

      view
      |> element("button[aria-label='Dismiss warning']")
      |> render_click()

      refute render(view) =~ "preview-attempt-warning-banner"
    end

    test "renders practice warning banner when students have visited the page", %{conn: conn} do
      %{conn: conn, section: section, page_revision: page_revision} =
        setup_activity_bank_selection_preview(conn, graded: false)

      create_page_access(section, page_revision)

      {:ok, _view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert html =~ "preview-attempt-warning-banner"

      assert html =~
               "Students have already visited this page. Removing or restoring questions and activity bank selections will only impact future attempts."
    end

    test "bank selection remove requires confirmation when attempts exist", %{conn: conn} do
      %{conn: conn, section: section, page_revision: page_revision} =
        setup_activity_bank_selection_preview(conn)

      create_page_attempt(section, page_revision)
      page_resource_id = page_revision.resource_id

      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      html =
        view
        |> element("#instructor-preview-lesson")
        |> render_hook("toggle_preview_activity_customization", %{
          "action" => "remove",
          "target" => %{
            "kind" => "bank_selection",
            "pageResourceId" => page_resource_id,
            "selectionId" => "test_selection"
          }
        })

      assert_reply(view, %{
        ok: false,
        reason: :confirmation_required,
        target: %{
          kind: "bank_selection",
          pageResourceId: ^page_resource_id,
          selectionId: "test_selection"
        }
      })

      assert html =~ "preview-attempt-warning-modal"
      assert html =~ "Change will affect future attempts"

      assert html =~
               "Students have already started this assessment. Removing this activity bank selection will only impact future attempts."

      assert html =~ "Remove selection"
      assert html =~ "Keep selection"

      refute Enum.any?(
               InstructorCustomizations.get_page_exclusions(section.id, page_resource_id),
               &(&1.kind == :bank_selection and &1.selection_id == "test_selection")
             )

      html =
        view
        |> element("#preview-attempt-warning-modal button", "Remove selection")
        |> render_click()

      assert_push_event(view, "preview_customization_reply", %{
        ok: true,
        target: %{
          kind: "bank_selection",
          pageResourceId: ^page_resource_id,
          selectionId: "test_selection"
        },
        selectionId: "test_selection",
        availableCount: 0,
        visualState: "removed",
        statusPill: %{kind: "removed", label: "Removed"},
        actions: [%{kind: "restore", label: "Restore"}]
      })

      assert html =~ "Activity bank selection removed"
      refute html =~ "preview-attempt-warning-modal"

      assert Enum.any?(
               InstructorCustomizations.get_page_exclusions(section.id, page_resource_id),
               &(&1.kind == :bank_selection and &1.selection_id == "test_selection")
             )
    end

    test "canceling warning confirmation leaves bank selection unchanged", %{conn: conn} do
      %{conn: conn, section: section, page_revision: page_revision} =
        setup_activity_bank_selection_preview(conn)

      create_page_attempt(section, page_revision)
      page_resource_id = page_revision.resource_id

      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      view
      |> element("#instructor-preview-lesson")
      |> render_hook("toggle_preview_activity_customization", %{
        "action" => "remove",
        "target" => %{
          "kind" => "bank_selection",
          "pageResourceId" => page_resource_id,
          "selectionId" => "test_selection"
        }
      })

      assert_reply(view, %{ok: false, reason: :confirmation_required})

      html =
        view
        |> element("#preview-attempt-warning-modal button", "Keep selection")
        |> render_click()

      refute html =~ "preview-attempt-warning-modal"

      assert InstructorCustomizations.get_page_exclusions(section.id, page_resource_id) == []
    end

    test "bank selection restore warning uses restore selection copy", %{conn: conn} do
      %{conn: conn, section: section, page_revision: page_revision, user: user} =
        setup_activity_bank_selection_preview(conn)

      create_page_attempt(section, page_revision)
      page_resource_id = page_revision.resource_id

      {:ok, _view} =
        InstructorCustomizations.exclude_bank_selection(
          section,
          page_resource_id,
          "test_selection",
          actor: user
        )

      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      html =
        view
        |> element("#instructor-preview-lesson")
        |> render_hook("toggle_preview_activity_customization", %{
          "action" => "restore",
          "target" => %{
            "kind" => "bank_selection",
            "pageResourceId" => page_resource_id,
            "selectionId" => "test_selection"
          }
        })

      assert_reply(view, %{
        ok: false,
        reason: :confirmation_required,
        target: %{
          kind: "bank_selection",
          pageResourceId: ^page_resource_id,
          selectionId: "test_selection"
        }
      })

      assert html =~
               "Students have already started this assessment. Restoring this activity bank selection will only impact future attempts."

      assert html =~ "Restore selection"
      assert html =~ "Cancel"

      view
      |> element("#preview-attempt-warning-modal button", "Restore selection")
      |> render_click()

      assert_push_event(view, "preview_customization_reply", %{
        ok: true,
        target: %{
          kind: "bank_selection",
          pageResourceId: ^page_resource_id,
          selectionId: "test_selection"
        },
        selectionId: "test_selection",
        availableCount: 2,
        visualState: "default",
        statusPill: nil,
        actions: [%{kind: "remove", label: "Remove"}]
      })

      assert InstructorCustomizations.get_page_exclusions(section.id, page_resource_id) == []
    end

    test "embedded activity remove requires confirmation when attempts exist", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      create_page_attempt(section, page_revision)

      activity_resource_id = first_activity_resource_id(page_revision)
      page_resource_id = page_revision.resource_id

      {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      html =
        view
        |> element("#instructor-preview-lesson")
        |> render_hook("toggle_preview_activity_customization", %{
          "action" => "remove",
          "target" => %{
            "kind" => "embedded_activity",
            "pageResourceId" => page_resource_id,
            "activityResourceId" => activity_resource_id
          }
        })

      assert_reply(view, %{
        ok: false,
        reason: :confirmation_required,
        target: %{
          kind: "embedded_activity",
          pageResourceId: ^page_resource_id,
          activityResourceId: ^activity_resource_id
        }
      })

      assert html =~ "preview-attempt-warning-modal"

      assert html =~
               "Students have already started this assessment. Removing this question will only impact future attempts."

      assert html =~ "Remove question"
      assert html =~ "Keep question"

      view
      |> element("#preview-attempt-warning-modal button", "Remove question")
      |> render_click()

      assert_push_event(view, "preview_customization_reply", %{
        ok: true,
        target: %{
          kind: "embedded_activity",
          pageResourceId: ^page_resource_id,
          activityResourceId: ^activity_resource_id
        },
        activityResourceId: ^activity_resource_id,
        visualState: "removed",
        statusPill: %{kind: "removed", label: "Removed"},
        actions: [%{kind: "restore", label: "Restore"}]
      })

      assert Enum.any?(
               InstructorCustomizations.get_page_exclusions(section.id, page_resource_id),
               &(&1.kind == :embedded_activity and &1.excluded_resource_id == activity_resource_id)
             )
    end
  end

  describe "page access conditions banner" do
    setup [:setup_preview_section]

    test "shows the banner with both links on a gated page", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      section = gate_resource_fixture(section, page_revision.resource_id)

      {:ok, view, _html} =
        live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert has_element?(
               view,
               "#page-access-conditions-banner-label",
               "Page Access Conditions"
             )

      assert has_element?(
               view,
               "#page-access-conditions-banner[role='note']",
               "There are gating conditions applied to this page."
             )

      refute has_element?(view, "#page-access-conditions-banner", "Instructor preview note")

      assert has_element?(
               view,
               "#page-access-conditions-banner a[href='/sections/#{section.slug}/assessment_settings/settings/all']",
               "assessment settings"
             )

      assert has_element?(
               view,
               "#page-access-conditions-banner a[href='/sections/#{section.slug}/gating_and_scheduling']",
               "advanced gating tool"
             )
    end

    test "shows the banner on a gated practice page", %{
      conn: conn,
      section: section,
      next_page_revision: next_page_revision
    } do
      section = gate_resource_fixture(section, next_page_revision.resource_id)

      {:ok, view, _html} =
        live(conn, PreviewRoutes.lesson_path(section.slug, next_page_revision.slug))

      assert has_element?(
               view,
               "#page-access-conditions-banner-label",
               "Page Access Conditions"
             )
    end

    test "shows the banner on a page under a gated container", %{
      conn: conn,
      section: section,
      page_revision: page_revision,
      container: container
    } do
      section = gate_resource_fixture(section, container.resource.id)

      {:ok, view, _html} =
        live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert has_element?(view, "#page-access-conditions-banner")
    end

    test "does not show the banner on a page without gating conditions", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      {:ok, view, _html} =
        live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      refute has_element?(view, "#page-access-conditions-banner")
    end

    test "shows the banner above a gated adaptive page", %{
      conn: conn,
      section: section,
      adaptive_page_revision: adaptive_page_revision
    } do
      section = gate_resource_fixture(section, adaptive_page_revision.resource_id)

      html =
        conn
        |> get(PreviewRoutes.adaptive_page_path(section.slug, adaptive_page_revision.slug))
        |> html_response(200)

      document = Floki.parse_document!(html)

      assert Floki.find(document, "#delivery_container.page-access-conditions") != []
      assert Floki.find(document, "#page-access-conditions-banner[role='note']") != []
    end

    test "does not show the banner above an adaptive page without gating conditions", %{
      conn: conn,
      section: section,
      adaptive_page_revision: adaptive_page_revision
    } do
      html =
        conn
        |> get(PreviewRoutes.adaptive_page_path(section.slug, adaptive_page_revision.slug))
        |> html_response(200)

      document = Floki.parse_document!(html)

      assert Floki.find(document, "#delivery_container.page-access-conditions") == []
      assert Floki.find(document, "#page-access-conditions-banner") == []
    end
  end

  describe "instructor route scopes and legacy preview links" do
    setup [:setup_preview_section]

    test "serves Instructor View from both instructor route scopes", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      lesson_path = "/sections/#{section.slug}/instructor/lesson/#{page_revision.slug}"
      learn_path = "/sections/#{section.slug}/instructor/learn"

      assert PreviewRoutes.lesson_path(section.slug, page_revision.slug) == lesson_path
      assert PreviewRoutes.learn_path(section.slug) == learn_path

      {:ok, _view, html} = live(conn, lesson_path)
      assert html =~ ~s|id="instructor-preview-header"|

      {:ok, _view, html} = live(conn, learn_path)
      assert html =~ ~s|id="instructor-preview-header"|
    end

    test "redirects legacy links to the matching instructor routes preserving query context", %{
      conn: conn,
      section: section,
      page_revision: page_revision,
      adaptive_page_revision: adaptive_page_revision
    } do
      query =
        Plug.Conn.Query.encode(%{
          "return_to" => "/sections/#{section.slug}/remix?from=curriculum",
          "request_path" => "/sections/#{section.slug}/instructor/learn"
        })

      for legacy_suffix <- [
            "",
            "/learn",
            "/student_schedule",
            "/assignments",
            "/lesson/#{page_revision.slug}",
            "/lesson/#{page_revision.slug}/selection/selection-1",
            "/container/#{page_revision.slug}",
            "/page/#{adaptive_page_revision.slug}",
            "/page/#{adaptive_page_revision.slug}/adaptive_screen/screen-1"
          ] do
        conn = get(conn, "/sections/#{section.slug}/preview#{legacy_suffix}?#{query}")

        assert redirected_to(conn) ==
                 "/sections/#{section.slug}/instructor#{legacy_suffix}?#{query}"
      end
    end

    test "legacy links keep the product remix return destination", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      return_to = "/workspaces/course_author/history_of_football/products/#{section.slug}/remix"
      query = Plug.Conn.Query.encode(%{"return_to" => return_to})

      conn = get(conn, "/sections/#{section.slug}/preview/lesson/#{page_revision.slug}?#{query}")
      redirect_path = redirected_to(conn)

      assert redirect_path ==
               PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
                 "return_to" => return_to
               })

      {:ok, _view, html} = live(recycle(conn), redirect_path)

      assert html =~ ~s|href="#{return_to}"|
      assert html =~ "Return to Customize Content"
    end

    test "enrolled students are sent to ordinary delivery from both route families", %{
      section: section,
      page_revision: page_revision
    } do
      student = user_fixture(%{independent_learner: false})
      enroll_user_to_section(student, section, :context_learner)
      Sections.mark_section_visited_for_student(section, student)
      student_conn = log_in_user(build_conn(), student)

      for {path, ordinary_path} <- [
            {PreviewRoutes.lesson_path(section.slug, page_revision.slug),
             "/sections/#{section.slug}/lesson/#{page_revision.slug}"},
            {"/sections/#{section.slug}/preview/lesson/#{page_revision.slug}",
             "/sections/#{section.slug}/lesson/#{page_revision.slug}"},
            {"/sections/#{section.slug}/instructor/lesson/instructor_notes",
             "/sections/#{section.slug}/lesson/instructor_notes"},
            {"/sections/#{section.slug}/instructor/learn?sidebar_expanded=true",
             "/sections/#{section.slug}/learn?sidebar_expanded=true"},
            {"/sections/#{section.slug}/preview/learn?sidebar_expanded=true",
             "/sections/#{section.slug}/learn?sidebar_expanded=true"},
            {"/sections/#{section.slug}/instructor", "/sections/#{section.slug}"}
          ] do
        assert redirected_to(get(student_conn, path)) == ordinary_path
      end
    end

    test "instructors from other sections are not authorized on either route family", %{
      section: section,
      page_revision: page_revision
    } do
      other_instructor = user_fixture(%{independent_learner: false})
      enroll_user_to_section(other_instructor, insert(:section), :context_instructor)
      other_conn = log_in_user(build_conn(), other_instructor)

      for path <- [
            PreviewRoutes.lesson_path(section.slug, page_revision.slug),
            "/sections/#{section.slug}/preview/lesson/#{page_revision.slug}"
          ] do
        assert html_response(get(other_conn, path), 403)
      end

      visited_conn =
        Plug.Test.init_test_session(other_conn, %{
          "visited_sections" => %{section.slug => other_instructor.id}
        })

      for path <- [
            "/sections/#{section.slug}/instructor",
            "/sections/#{section.slug}/instructor/learn"
          ] do
        assert redirected_to(get(other_conn, path)) == "/sections/#{section.slug}/welcome"
        assert html_response(get(visited_conn, path), 403)
      end
    end

    test "forged instructor_view values do not grant Instructor View", %{
      section: section,
      page_revision: page_revision
    } do
      forged_session = %{"instructor_view" => true, "preview_mode" => true}
      ordinary_lesson_path = "/sections/#{section.slug}/lesson/#{page_revision.slug}"

      student = user_fixture(%{independent_learner: false})
      enroll_user_to_section(student, section, :context_learner)
      Sections.mark_section_visited_for_student(section, student)

      student_conn =
        build_conn() |> log_in_user(student) |> Plug.Test.init_test_session(forged_session)

      assert redirected_to(
               get(student_conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))
             ) ==
               ordinary_lesson_path

      ordinary_learn_path = "/sections/#{section.slug}/learn"

      assert {:error, {:redirect, %{to: ^ordinary_learn_path}}} =
               live(student_conn, PreviewRoutes.learn_path(section.slug))

      {:ok, _view, html} = live(student_conn, "/sections/#{section.slug}/learn")
      refute html =~ ~s|id="instructor-preview-header"|

      other_instructor = user_fixture(%{independent_learner: false})
      enroll_user_to_section(other_instructor, insert(:section), :context_instructor)

      other_conn =
        build_conn()
        |> log_in_user(other_instructor)
        |> Plug.Test.init_test_session(forged_session)

      assert html_response(
               get(other_conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug)),
               403
             )
    end

    test "live navigation into another section's Instructor View is not authorized", %{
      conn: conn,
      user: user,
      section: section,
      page_revision: page_revision
    } do
      other_section = insert(:section)
      other_section_path = "/sections/#{other_section.slug}"
      enroll_user_to_section(user, other_section, :context_learner)

      {:ok, lesson_view, _html} =
        live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert {:error, {:redirect, %{to: ^other_section_path}}} =
               live_redirect(lesson_view,
                 to: PreviewRoutes.lesson_path(other_section.slug, page_revision.slug)
               )

      {:ok, learn_view, _html} = live(conn, PreviewRoutes.learn_path(section.slug))

      assert {:error, {:redirect, %{to: ^other_section_path}}} =
               live_redirect(learn_view, to: PreviewRoutes.learn_path(other_section.slug))
    end

    test "legacy links with unsafe characters in the query still redirect", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      conn =
        get(
          conn,
          "/sections/#{section.slug}/preview/lesson/#{page_revision.slug}?return_to=/%09evil.com"
        )

      assert redirected_to(conn) ==
               PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
                 "return_to" => "/\tevil.com"
               })
    end

    test "unauthenticated legacy links go to log in with the legacy path as request_path", %{
      section: section,
      page_revision: page_revision
    } do
      legacy_path = "/sections/#{section.slug}/preview/lesson/#{page_revision.slug}"

      assert redirected_to(get(build_conn(), legacy_path)) ==
               "/users/log_in?request_path=#{URI.encode_www_form(legacy_path)}"
    end
  end

  describe "preview view selector" do
    setup [:setup_preview_section]

    test "Instructor View offers Student Preview for the same lesson and keeps the Return", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      return_to = "/sections/#{section.slug}/remix?from=curriculum"

      {:ok, view, _html} =
        live(
          conn,
          PreviewRoutes.lesson_path(section.slug, page_revision.slug, %{
            "return_to" => return_to,
            "request_path" => PreviewRoutes.learn_path(section.slug)
          })
        )

      assert has_element?(view, "#instructor-preview-header[data-preview-view='instructor']")

      assert has_element?(
               view,
               "#preview-view-selector-trigger[aria-haspopup='listbox'][aria-expanded='false'][aria-label='View: Instructor view']"
             )

      assert has_element?(view, "#preview-view-option-instructor[aria-selected='true']")

      assert has_element?(
               view,
               ~s|#preview-view-option-student[aria-selected="false"][data-href="#{"/sections/#{section.slug}/lesson/#{page_revision.slug}?" <> URI.encode_query(%{"return_to" => return_to})}"]|
             )

      assert has_element?(view, "#instructor-preview-return[href='#{return_to}']")
    end

    test "Instructor View shows the selector guidance on graded and practice lessons", %{
      conn: conn,
      section: section,
      page_revision: page_revision,
      next_page_revision: next_page_revision
    } do
      for revision <- [page_revision, next_page_revision] do
        {:ok, view, _html} = live(conn, PreviewRoutes.lesson_path(section.slug, revision.slug))

        assert has_element?(view, "[data-preview-view-guidance]")
      end
    end

    test "Student Preview shows the selector to instructors on ordinary routes", %{
      conn: conn,
      section: section
    } do
      return_to = "/sections/#{section.slug}/manage"
      query = URI.encode_query(%{"return_to" => return_to})

      {:ok, view, _html} = live(conn, "/sections/#{section.slug}/learn?#{query}")

      assert has_element?(view, "#instructor-preview-header[data-preview-view='student']")

      assert has_element?(
               view,
               "#preview-view-selector-trigger[aria-label='View: Student preview']"
             )

      assert has_element?(view, "#preview-view-option-student[aria-selected='true']")

      assert has_element?(
               view,
               ~s|#preview-view-option-instructor[data-href="/sections/#{section.slug}/instructor/learn?#{query}"]|
             )

      assert has_element?(
               view,
               "#instructor-preview-return[href='#{return_to}']",
               "Return to Manage"
             )

      assert has_element?(view, ~s|#desktop_learn_nav_link[href*="#{query}"]|)

      # The mobile menu starts below the preview header instead of under it.
      assert has_element?(view, "#mobile-nav-menu.top-20")
    end

    test "Student Preview rejects unsafe or cross-section Return destinations", %{
      conn: conn,
      section: section
    } do
      for return_to <- ["//evil.com", "https://evil.com", "/sections/other-section/manage"] do
        {:ok, _view, html} =
          live(
            conn,
            "/sections/#{section.slug}/learn?" <> URI.encode_query(%{"return_to" => return_to})
          )

        assert html =~ ~s|id="instructor-preview-header"|
        refute html =~ "evil.com"
        refute html =~ "other-section"
        assert html =~ "Exit to Instructor Dashboard"
      end
    end

    test "Student Preview shows the selector to admins without a section role", %{
      section: section
    } do
      admin = author_fixture(%{system_role_id: Oli.Accounts.SystemRole.role_id().system_admin})
      unenrolled_user = user_fixture(%{independent_learner: false})

      admin_conn =
        build_conn()
        |> log_in_user(unenrolled_user)
        |> log_in_author(admin)

      # Entering from the section's management pages starts the admin's preview.
      {:ok, view, _html} =
        live(admin_conn, PreviewContext.entry_path("/sections/#{section.slug}/learn"))

      assert has_element?(view, "#instructor-preview-header[data-preview-view='student']")

      assert has_element?(
               view,
               ~s|#preview-view-option-instructor[data-href^="/sections/#{section.slug}/instructor/learn?"]|
             )

      # Without a preview context the tab runs as the logged-in user, so it shows no preview header.
      {:ok, view, _html} = live(admin_conn, "/sections/#{section.slug}/learn")

      refute has_element?(view, "#instructor-preview-header")
    end

    test "disables the other view when the page has no equivalent", %{
      conn: conn,
      section: section
    } do
      {:ok, view, _html} = live(conn, "/sections/#{section.slug}/certificate/missing-guid")

      assert has_element?(view, "#instructor-preview-header[data-preview-view='student']")
      assert has_element?(view, "#preview-view-option-instructor[aria-disabled='true']")
      refute has_element?(view, "#preview-view-option-instructor[data-href]")
    end

    test "learners never get the preview header or selector", %{section: section} do
      student = user_fixture(%{independent_learner: false})
      enroll_user_to_section(student, section, :context_learner)
      Sections.mark_section_visited_for_student(section, student)
      student_conn = log_in_user(build_conn(), student)
      query = URI.encode_query(%{"return_to" => "/sections/#{section.slug}/manage"})

      {:ok, _view, html} = live(student_conn, "/sections/#{section.slug}/learn?#{query}")

      refute html =~ ~s|id="instructor-preview-header"|
      refute html =~ ~s|id="preview-view-selector"|
    end
  end

  describe "jump to section navigation" do
    setup [:setup_jump_preview_section]

    test "renders ordered jump links for activity bank selections and embedded questions", %{
      conn: conn,
      section: section,
      page_revision: page_revision,
      first_activity_id: first_activity_id,
      second_activity_id: second_activity_id
    } do
      {:ok, view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      first_question_target = JumpNavigation.activity_target_id(first_activity_id, 1)
      selection_target = JumpNavigation.selection_target_id("selection_a")
      reused_question_target = JumpNavigation.activity_target_id(first_activity_id, 2)
      second_question_target = JumpNavigation.activity_target_id(second_activity_id, 3)

      assert has_element?(view, "#jump-to-section-nav summary", "Jump to Section")
      assert html =~ "1 Activity Bank Selection"
      assert html =~ "3 Embedded Questions"
      assert html =~ ~s|id="jump-to-section-nav"|
      assert html =~ "sticky top-[148px]"
      assert html =~ "z-[55]"
      assert html =~ "-mt-3"
      assert html =~ "flex-1 flex flex-col overflow-visible"
      refute html =~ "fixed left-1/2"

      assert html =~ ~s|href="##{first_question_target}"|
      assert html =~ ~s|href="##{selection_target}"|
      assert html =~ ~s|href="##{reused_question_target}"|
      assert html =~ ~s|href="##{second_question_target}"|

      assert_in_order(html, [
        ~s|href="##{first_question_target}"|,
        ~s|href="##{selection_target}"|,
        ~s|href="##{reused_question_target}"|,
        ~s|href="##{second_question_target}"|
      ])

      assert html =~ ~s|id="#{first_question_target}"|
      assert html =~ ~s|id="#{selection_target}"|
      assert html =~ ~s|id="#{reused_question_target}"|
      assert html =~ ~s|id="#{second_question_target}"|
      assert html =~ "scroll-mt-[280px]"
    end
  end

  describe "learning objective coverage summary with activity banks" do
    setup [:setup_bank_selection_coverage_section]

    @tag page_subobjective: true
    test "includes embedded and banked coverage for a sub-objective attached to the page", %{
      section: section,
      user: user,
      page_revision: page_revision
    } do
      preview = PreviewPageContext.build(section, page_revision, user)

      assert objective_question_range(preview.page_summary, "Thermodynamics") == {2, 3}
      assert objective_question_range(preview.page_summary, "Physical Chemistry") == {2, 3}
    end

    @tag page_subobjective: true
    test "omits a deleted sub-objective that is still tagged on the page", %{
      section: section,
      user: user,
      page_revision: page_revision
    } do
      [subobjective_id] = page_revision.objectives["attached"]

      # Leave the stale page and question tags in place.
      section.slug
      |> DeliveryResolver.from_resource_id(subobjective_id)
      |> Ecto.Changeset.change(deleted: true)
      |> Repo.update!()

      preview = PreviewPageContext.build(section, page_revision, user)
      coverages = preview.page_summary.learning_objective_coverages

      refute Enum.any?(coverages, &(&1.resource_id == subobjective_id))
      assert objective_question_range(preview.page_summary, "Kinetics") == {0, 1}
    end

    test "renders bank selection coverage as LO ranges and includes bank points", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      {:ok, _view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert html =~ "Thermodynamics"
      assert html =~ "Kinetics"
      assert html =~ "2-3 questions"
      assert html =~ "0-1 questions"
      assert html =~ "Overall Points Available"
      assert html =~ ~s|aria-label="Overall Points Available 18"|
    end

    @tag capture_log: true
    test "bulk candidate summary errors fall back to per-selection results", %{
      section: section,
      user: user,
      page_revision: page_revision
    } do
      invalid_selection = %{
        "type" => "selection",
        "id" => "invalid-bank",
        "logic" => %{
          "conditions" => %{
            "fact" => "unsupported",
            "operator" => "contains",
            "value" => [1]
          }
        },
        "count" => 1,
        "pointsPerActivity" => 4
      }

      page_revision = %{
        page_revision
        | content: update_in(page_revision.content, ["model"], &(&1 ++ [invalid_selection]))
      }

      preview_context = PreviewPageContext.build(section, page_revision, user)

      assert preview_context.page_summary.available_points == 18
      assert objective_question_range(preview_context.page_summary, "Thermodynamics") == {2, 3}
      assert objective_question_range(preview_context.page_summary, "Kinetics") == {0, 1}
    end

    test "excluded bank selections contribute zero coverage and no available points", %{
      conn: conn,
      section: section,
      user: user,
      page_revision: page_revision
    } do
      assert {:ok, _view} =
               InstructorCustomizations.exclude_bank_selection(
                 section,
                 page_revision.resource_id,
                 "bank-a",
                 actor: user
               )

      {:ok, _view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert html =~ "Thermodynamics"
      assert html =~ "Kinetics"
      assert html =~ "1 question"
      assert html =~ "0 questions"
      assert html =~ ~s|aria-label="Overall Points Available 10"|
    end

    test "bank selection points are capped by active candidate capacity", %{
      conn: conn,
      section: section,
      page_revision: page_revision,
      banked_thermo_two_id: banked_thermo_two_id,
      banked_kinetics_id: banked_kinetics_id
    } do
      for candidate_id <- [banked_thermo_two_id, banked_kinetics_id] do
        %ActivityExclusion{}
        |> ActivityExclusion.changeset(section.id, page_revision.resource_id, %{
          kind: :bank_candidate,
          selection_id: "bank-a",
          excluded_resource_id: candidate_id
        })
        |> Repo.insert!()
      end

      {:ok, _view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert html =~ "Thermodynamics"
      assert html =~ "Kinetics"
      assert html =~ ~s|aria-label="Overall Points Available 14"|
    end

    test "cached preview metadata recomputes bank candidate exclusions", %{
      section: section,
      user: user,
      page_revision: page_revision,
      banked_thermo_two_id: banked_thermo_two_id,
      banked_kinetics_id: banked_kinetics_id
    } do
      preview_context = PreviewPageContext.build(section, page_revision, user)

      assert preview_context.page_summary.available_points == 18
      assert objective_question_range(preview_context.page_summary, "Kinetics") == {0, 1}

      for candidate_id <- [banked_thermo_two_id, banked_kinetics_id] do
        %ActivityExclusion{}
        |> ActivityExclusion.changeset(section.id, page_revision.resource_id, %{
          kind: :bank_candidate,
          selection_id: "bank-a",
          excluded_resource_id: candidate_id
        })
        |> Repo.insert!()
      end

      exclusion_view =
        InstructorCustomizations.get_page_exclusion_view(section.id, page_revision.resource_id)

      page_summary =
        PreviewPageContext.build_page_summary(preview_context.preview_metadata, exclusion_view)

      assert page_summary.available_points == 14
      assert objective_question_range(page_summary, "Thermodynamics") == {2, 2}
      assert objective_question_range(page_summary, "Kinetics") == {0, 0}
    end
  end

  describe "mixed activity preview script selection" do
    setup [:setup_mixed_preview_section]

    test "uses preview scripts for supported activities and authoring fallback for unsupported activities",
         %{conn: conn, section: section, page_revision: page_revision} do
      {:ok, _view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert html =~ "/js/oli_multiple_choice_preview.js"
      assert html =~ "supported objective"
      assert html =~ "/js/oli_short_answer_authoring.js"
      assert html =~ "fallback objective"
      assert length(Regex.scan(~r/instructor-preview-activity-wrapper/, html)) == 2
      refute html =~ "/js/oli_short_answer_preview.js"
      refute html =~ "/js/oli_multiple_choice_authoring.js"
    end
  end

  defp setup_preview_section(%{conn: conn}) do
    user = user_fixture(%{independent_learner: false})

    content = %{
      "stem" => "1",
      "authoring" => %{
        "parts" => [
          %{
            "id" => "1",
            "responses" => [
              %{"rule" => "input like {a}", "score" => 10, "id" => "r1"},
              %{"rule" => "input like {b}", "score" => 0, "id" => "r2"}
            ],
            "scoringStrategy" => "best",
            "evaluationStrategy" => "regex"
          }
        ]
      }
    }

    map =
      Seeder.base_project_with_resource2()
      |> Seeder.add_objective("objective one", :o1)

    map =
      map
      |> Seeder.add_activity(
        %{
          title: "one",
          max_attempts: 2,
          content: content,
          objectives: %{"1" => [Map.get(map, :o1).resource.id]}
        },
        :publication,
        :project,
        :author,
        :activity
      )
      |> Seeder.add_adaptive_page()

    page_attrs = %{
      graded: true,
      max_attempts: 1,
      title: "page1",
      content: %{
        "model" => [
          %{
            "type" => "activity-reference",
            "purpose" => "None",
            "activity_id" => Map.get(map, :activity).resource.id
          }
        ]
      },
      objectives: %{"attached" => [Map.get(map, :o1).resource.id]}
    }

    map = Seeder.add_page(map, page_attrs, :container, :page)

    second_page_attrs = %{
      graded: false,
      title: "page2",
      content: %{
        "model" => [
          %{
            "type" => "activity-reference",
            "purpose" => "None",
            "activity_id" => Map.get(map, :activity).resource.id
          }
        ]
      }
    }

    map = Seeder.add_page(map, second_page_attrs, :container, :next_page)

    {:ok, publication} =
      Oli.TestHelpers.publish_project_fixture(map.project, "preview lesson", map.author.id)

    map =
      map
      |> Map.merge(%{publication: publication})
      |> Seeder.create_section()
      |> Seeder.create_section_resources()

    page_section_resource = Sections.get_section_resource(map.section.id, map.page.resource.id)

    {:ok, _updated_section_resource} =
      put_section_resource_fields(page_section_resource, %{
        collab_space_config: %CollabSpaceConfig{status: :enabled}
      })

    insert(:post,
      user: user,
      section: map.section,
      resource: map.page.resource,
      visibility: :public,
      content: build(:post_content, message: "Preview note for instructors")
    )

    enroll_as_instructor(%{section: map.section, user: user})
    cache_lti_context(map.section, user)

    {:ok,
     conn: log_in_user(conn, user),
     user: user,
     project: map.project,
     publication: publication,
     section: map.section,
     page_revision: map.page.revision,
     next_page_revision: map.next_page.revision,
     adaptive_page_revision: map.adaptive_page_revision,
     container: map.container}
  end

  defp setup_activity_bank_selection_preview(conn, opts \\ []) do
    map = Seeder.base_project_with_resource2()
    project = Repo.preload(map.project, :authors)
    author = List.first(project.authors)
    graded? = Keyword.get(opts, :graded, true)
    activity_count = Keyword.get(opts, :activity_count, 2)
    activity_slug = Keyword.get(opts, :activity_slug, "oli_multiple_choice")
    selection_count = Keyword.get(opts, :selection_count, 2)
    selection_logic = Keyword.get(opts, :selection_logic, %{"conditions" => nil})
    objective_title = Keyword.get(opts, :objective_title)

    section = insert(:section, base_project: project, open_and_free: true)

    objective_revision =
      if objective_title do
        objective =
          insert(:revision,
            resource_type_id: Oli.Resources.ResourceType.id_for_objective(),
            title: objective_title
          )

        insert(:project_resource, %{project_id: project.id, resource_id: objective.resource.id})

        objective
      end

    page_revision =
      insert(:revision,
        resource_type_id: Oli.Resources.ResourceType.id_for_page(),
        title: "Activity Bank Page",
        graded: graded?,
        content: %{
          "model" => [
            %{
              "type" => "selection",
              "id" => "test_selection",
              "logic" => selection_logic,
              "count" => selection_count,
              "pointsPerActivity" => 3
            }
          ]
        }
      )

    insert(:project_resource, %{project_id: project.id, resource_id: page_revision.resource.id})

    activity_type = Activities.get_registration_by_slug(activity_slug)

    activities =
      Enum.map(1..activity_count, fn index ->
        activity =
          insert(:revision,
            resource_type_id: Oli.Resources.ResourceType.id_for_activity(),
            activity_type_id: activity_type.id,
            title: "Banked Activity #{index}",
            objectives: activity_objectives(objective_revision),
            content: %{
              "stem" => "Banked activity #{index}",
              "authoring" => %{
                "parts" => [
                  %{
                    "id" => "1",
                    "responses" => [
                      %{"rule" => "input like {a}", "score" => 1, "id" => "r1"}
                    ],
                    "scoringStrategy" => "best",
                    "evaluationStrategy" => "regex"
                  }
                ]
              },
              "choices" => []
            },
            scope: :banked
          )

        insert(:project_resource, %{project_id: project.id, resource_id: activity.resource.id})

        activity
      end)

    publication =
      insert(:publication, %{project: project, root_resource_id: page_revision.resource.id})

    revisions =
      [page_revision | activities] ++
        if objective_revision, do: [objective_revision], else: []

    Enum.each(revisions, fn revision ->
      insert(:published_resource, %{
        publication: publication,
        resource: revision.resource,
        revision: revision,
        author: author
      })
    end)

    {:ok, section} = Sections.create_section_resources(section, publication)

    user = insert(:user, author: author)

    Sections.enroll(user.id, section.id, [
      Lti_1p3.Roles.ContextRoles.get_role(:context_instructor)
    ])

    %{
      conn: log_in_user(conn, user),
      section: section,
      page_revision: page_revision,
      user: user
    }
  end

  defp activity_objectives(nil), do: %{}
  defp activity_objectives(objective_revision), do: %{"1" => [objective_revision.resource_id]}

  defp setup_mixed_preview_section(%{conn: conn}) do
    user = user_fixture(%{independent_learner: false})

    content = %{
      "stem" => "mixed preview activity",
      "authoring" => %{
        "parts" => [
          %{
            "id" => "part_1",
            "responses" => [
              %{"rule" => "input like {a}", "score" => 1, "id" => "r1"},
              %{"rule" => "input like {b}", "score" => 0, "id" => "r2"}
            ],
            "scoringStrategy" => "best",
            "evaluationStrategy" => "regex"
          }
        ]
      }
    }

    short_answer_id = Activities.get_registration_by_slug("oli_short_answer").id

    map =
      Seeder.base_project_with_resource2()
      |> Seeder.add_objective("fallback objective", :fallback_objective)
      |> Seeder.add_objective("supported objective", :supported_objective)

    map =
      map
      |> Seeder.add_activity(
        %{
          title: "supported",
          content: content,
          objectives: %{"part_1" => [Map.get(map, :supported_objective).resource.id]}
        },
        :publication,
        :project,
        :author,
        :supported_activity
      )
      |> Seeder.add_activity(
        %{
          title: "unsupported",
          content: content,
          objectives: %{"attached" => [Map.get(map, :fallback_objective).resource.id]}
        },
        :publication,
        :project,
        :author,
        :unsupported_activity,
        short_answer_id
      )

    page_attrs = %{
      graded: true,
      title: "mixed preview page",
      content: %{
        "model" => [
          %{
            "type" => "activity-reference",
            "purpose" => "None",
            "activity_id" => Map.get(map, :supported_activity).resource.id
          },
          %{
            "type" => "activity-reference",
            "purpose" => "None",
            "activity_id" => Map.get(map, :unsupported_activity).resource.id
          }
        ]
      }
    }

    map = Seeder.add_page(map, page_attrs, :container, :page)

    {:ok, publication} =
      Oli.TestHelpers.publish_project_fixture(map.project, "mixed preview page", map.author.id)

    map =
      map
      |> Map.merge(%{publication: publication})
      |> Seeder.create_section()
      |> Seeder.create_section_resources()

    enroll_as_instructor(%{section: map.section, user: user})
    cache_lti_context(map.section, user)

    {:ok, conn: log_in_user(conn, user), section: map.section, page_revision: map.page.revision}
  end

  defp setup_jump_preview_section(%{conn: conn}) do
    user = user_fixture(%{independent_learner: false})

    content = %{
      "stem" => "jump preview activity",
      "authoring" => %{
        "parts" => [
          %{
            "id" => "part_1",
            "responses" => [
              %{"rule" => "input like {a}", "score" => 1, "id" => "r1"},
              %{"rule" => "input like {b}", "score" => 0, "id" => "r2"}
            ],
            "scoringStrategy" => "best",
            "evaluationStrategy" => "regex"
          }
        ]
      }
    }

    map =
      Seeder.base_project_with_resource2()
      |> Seeder.add_activity(
        %{title: "first question", content: content},
        :publication,
        :project,
        :author,
        :first_activity
      )
      |> Seeder.add_activity(
        %{title: "second question", content: content},
        :publication,
        :project,
        :author,
        :second_activity
      )

    first_activity_id = Map.get(map, :first_activity).resource.id
    second_activity_id = Map.get(map, :second_activity).resource.id

    page_attrs = %{
      graded: true,
      title: "jump preview page",
      content: %{
        "model" => [
          %{
            "type" => "activity-reference",
            "purpose" => "None",
            "activity_id" => first_activity_id
          },
          %{
            "type" => "selection",
            "id" => "selection_a",
            "logic" => %{"conditions" => nil},
            "count" => 2
          },
          %{
            "type" => "activity-reference",
            "purpose" => "None",
            "activity_id" => first_activity_id
          },
          %{
            "type" => "activity-reference",
            "purpose" => "None",
            "activity_id" => second_activity_id
          }
        ]
      }
    }

    map = Seeder.add_page(map, page_attrs, :container, :page)

    {:ok, publication} =
      Oli.TestHelpers.publish_project_fixture(map.project, "jump preview page", map.author.id)

    map =
      map
      |> Map.merge(%{publication: publication})
      |> Seeder.create_section()
      |> Seeder.create_section_resources()

    enroll_as_instructor(%{section: map.section, user: user})
    cache_lti_context(map.section, user)

    {:ok,
     conn: log_in_user(conn, user),
     section: map.section,
     page_revision: map.page.revision,
     first_activity_id: first_activity_id,
     second_activity_id: second_activity_id}
  end

  defp setup_bank_selection_coverage_section(%{conn: conn} = context) do
    user = user_fixture(%{independent_learner: false})

    map =
      Seeder.base_project_with_resource2()
      |> Seeder.add_objective("Thermodynamics", :thermodynamics)
      |> Seeder.add_objective("Kinetics", :kinetics)

    map =
      if context[:page_subobjective],
        do: Seeder.add_objective_with_children(map, "Physical Chemistry", [:thermodynamics]),
        else: map

    thermodynamics_id = Map.get(map, :thermodynamics).resource.id
    kinetics_id = Map.get(map, :kinetics).resource.id

    map =
      map
      |> Seeder.add_activity(
        %{
          title: "embedded thermo question",
          content: scored_activity_content("embedded thermo question", 10),
          objectives: %{"1" => [thermodynamics_id]},
          scope: :embedded
        },
        :publication,
        :project,
        :author,
        :embedded_activity
      )
      |> Seeder.add_activity(
        %{
          title: "banked thermo one",
          content: scored_activity_content("banked thermo one", 5),
          objectives: %{"1" => [thermodynamics_id]},
          scope: :banked
        },
        :publication,
        :project,
        :author,
        :banked_thermo_one
      )
      |> Seeder.add_activity(
        %{
          title: "banked thermo two",
          content: scored_activity_content("banked thermo two", 5),
          objectives: %{"1" => [thermodynamics_id]},
          scope: :banked
        },
        :publication,
        :project,
        :author,
        :banked_thermo_two
      )
      |> Seeder.add_activity(
        %{
          title: "banked kinetics",
          content: scored_activity_content("banked kinetics", 5),
          objectives: %{"1" => [kinetics_id]},
          scope: :banked
        },
        :publication,
        :project,
        :author,
        :banked_kinetics
      )

    page_attrs = %{
      graded: true,
      max_attempts: 1,
      title: "bank coverage page",
      content: %{
        "model" => [
          %{
            "type" => "activity-reference",
            "purpose" => "None",
            "activity_id" => Map.get(map, :embedded_activity).resource.id
          },
          %{
            "type" => "selection",
            "id" => "bank-a",
            "logic" => %{"conditions" => nil},
            "count" => 2,
            "pointsPerActivity" => 4
          }
        ]
      },
      objectives: %{"attached" => [thermodynamics_id]}
    }

    map = Seeder.add_page(map, page_attrs, :container, :page)

    {:ok, publication} =
      Oli.TestHelpers.publish_project_fixture(map.project, "bank coverage preview", map.author.id)

    map =
      map
      |> Map.merge(%{publication: publication})
      |> Seeder.create_section()
      |> Seeder.create_section_resources()

    enroll_as_instructor(%{section: map.section, user: user})
    cache_lti_context(map.section, user)

    {:ok,
     conn: log_in_user(conn, user),
     user: user,
     section: map.section,
     page_revision: map.page.revision,
     banked_thermo_two_id: Map.get(map, :banked_thermo_two).resource.id,
     banked_kinetics_id: Map.get(map, :banked_kinetics).resource.id}
  end

  defp scored_activity_content(stem, points) do
    %{
      "stem" => stem,
      "authoring" => %{
        "parts" => [
          %{
            "id" => "1",
            "responses" => [
              %{"rule" => "input like {a}", "score" => points, "id" => "r1"},
              %{"rule" => "input like {b}", "score" => 0, "id" => "r2"}
            ],
            "scoringStrategy" => "best",
            "evaluationStrategy" => "regex"
          }
        ]
      }
    }
  end

  defp objective_question_range(page_summary, title) do
    coverage =
      Enum.find(page_summary.learning_objective_coverages, fn coverage ->
        coverage.title == title
      end)

    {coverage.question_count_min, coverage.question_count_max}
  end

  defp enroll_as_instructor(%{section: section, user: user}) do
    enroll_user_to_section(user, section, :context_instructor)
    :ok
  end

  defp first_activity_resource_id(page_revision) do
    page_revision.content["model"]
    |> Enum.find_value(fn
      %{"type" => "activity-reference", "activity_id" => activity_id} -> activity_id
      _ -> nil
    end)
  end

  defp create_page_access(section, page_revision) do
    student = insert(:user)

    Repo.insert!(%ResourceAccess{
      access_count: 1,
      user_id: student.id,
      section_id: section.id,
      resource_id: page_revision.resource_id
    })
  end

  defp create_page_attempt(section, page_revision) do
    access = create_page_access(section, page_revision)

    Repo.insert!(%ResourceAttempt{
      attempt_guid: UUID.uuid4(),
      attempt_number: 1,
      resource_access_id: access.id,
      revision_id: page_revision.id,
      content: page_revision.content
    })
  end

  defp cache_lti_context(section, user) do
    Oli.Lti.TestHelpers.all_default_claims()
    |> put_in(["https://purl.imsglobal.org/spec/lti/claim/context", "id"], section.context_id)
    |> cache_lti_params(user.id)
  end

  defp side_effect_counts(section, user, page_revision) do
    resource_access_query =
      from access in ResourceAccess,
        where:
          access.section_id == ^section.id and access.user_id == ^user.id and
            access.resource_id == ^page_revision.resource_id

    resource_attempt_query =
      from attempt in ResourceAttempt,
        join: access in ResourceAccess,
        on: access.id == attempt.resource_access_id,
        where:
          access.section_id == ^section.id and access.user_id == ^user.id and
            access.resource_id == ^page_revision.resource_id

    activity_attempt_query =
      from attempt in ActivityAttempt,
        join: resource_attempt in ResourceAttempt,
        on: resource_attempt.id == attempt.resource_attempt_id,
        join: access in ResourceAccess,
        on: access.id == resource_attempt.resource_access_id,
        where:
          access.section_id == ^section.id and access.user_id == ^user.id and
            access.resource_id == ^page_revision.resource_id

    part_attempt_query =
      from part_attempt in PartAttempt,
        join: activity_attempt in ActivityAttempt,
        on: activity_attempt.id == part_attempt.activity_attempt_id,
        join: resource_attempt in ResourceAttempt,
        on: resource_attempt.id == activity_attempt.resource_attempt_id,
        join: access in ResourceAccess,
        on: access.id == resource_attempt.resource_access_id,
        where:
          access.section_id == ^section.id and access.user_id == ^user.id and
            access.resource_id == ^page_revision.resource_id

    resource_summary_query =
      from summary in ResourceSummary,
        where:
          summary.section_id == ^section.id and summary.user_id == ^user.id and
            summary.resource_id == ^page_revision.resource_id

    %{
      resource_accesses: Repo.aggregate(resource_access_query, :count),
      resource_attempts: Repo.aggregate(resource_attempt_query, :count),
      activity_attempts: Repo.aggregate(activity_attempt_query, :count),
      part_attempts: Repo.aggregate(part_attempt_query, :count),
      resource_summaries: Repo.aggregate(resource_summary_query, :count)
    }
  end

  defp assert_in_order(html, snippets) do
    snippets
    |> Enum.reduce(0, fn snippet, min_index ->
      index = :binary.match(html, snippet) |> elem(0)
      assert index >= min_index
      index + byte_size(snippet)
    end)
  end

  describe "instructor preview with learning_objectives element" do
    setup [:setup_lo_preview_section]

    test "renders without error when page contains a learning_objectives element", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      {:ok, _view, html} = live(conn, PreviewRoutes.lesson_path(section.slug, page_revision.slug))

      assert html =~ ~s|id="instructor-preview-header"|
    end
  end

  defp setup_lo_preview_section(%{conn: conn}) do
    user = user_fixture(%{independent_learner: false})

    map = Seeder.base_project_with_resource2()

    page_attrs = %{
      graded: false,
      title: "LO page",
      content: %{
        "model" => [
          %{"type" => "learning_objectives", "id" => "lo-intro", "mode" => "introduction"}
        ]
      }
    }

    map = Seeder.add_page(map, page_attrs, :container, :page)

    {:ok, publication} =
      Oli.TestHelpers.publish_project_fixture(map.project, "lo preview test", map.author.id)

    map =
      map
      |> Map.merge(%{publication: publication})
      |> Seeder.create_section()
      |> Seeder.create_section_resources()

    enroll_as_instructor(%{section: map.section, user: user})
    cache_lti_context(map.section, user)

    {:ok, conn: log_in_user(conn, user), section: map.section, page_revision: map.page.revision}
  end
end
