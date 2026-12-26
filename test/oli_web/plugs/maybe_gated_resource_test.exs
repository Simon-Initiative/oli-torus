defmodule Oli.Plugs.MaybeGatedResourceTest do
  use OliWeb.ConnCase

  import Oli.Factory

  alias Oli.Delivery.Attempts.Core.ResourceAccess
  alias Oli.Delivery.Sections
  alias Lti_1p3.Roles.ContextRoles

  describe "maybe_gated_resource plug" do
    setup [:user_conn, :create_elixir_project, :enroll_student_and_mark_section_visited]

    test "allows section overview access for student", %{
      conn: conn,
      section: section
    } do
      stub_current_time(~U[2023-11-04 20:00:00Z])

      conn =
        conn
        |> get(~p"/sections/#{section.slug}")

      assert html_response(conn, 200) =~ section.title
    end

    test "allows access to gated resource with an open gating condition", %{
      conn: conn,
      graded_adaptive_page: graded_adaptive_page,
      section: section,
      user: user
    } do
      _first_attempt_in_progress =
        create_attempt(user, section, graded_adaptive_page, %{lifecycle_state: :active})

      _gating_condition =
        gating_condition_fixture(%{
          section_id: section.id,
          resource_id: graded_adaptive_page.resource_id,
          data: %{start_datetime: yesterday(), end_datetime: tomorrow()}
        })

      {:ok, section} = update_resource_gating_index_fixture(section)

      conn =
        conn
        |> get(~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}")

      assert html_response(conn, 200) =~ "Graded Adaptive Page"
    end

    test "blocks access to gated resource with a closed gating condition", %{
      conn: conn,
      graded_adaptive_page: graded_adaptive_page,
      section: section
    } do
      _gating_condition =
        gating_condition_fixture(%{
          section_id: section.id,
          resource_id: graded_adaptive_page.resource_id,
          data: %{end_datetime: yesterday()}
        })

      {:ok, section} = update_resource_gating_index_fixture(section)

      conn =
        conn
        |> get(~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}")

      # since this graded page has no active attempts, the user will be first redirected to the prologue page
      # from ~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}" to ~p"/sections/#{section.slug}/prologue/#{graded_adaptive_page.slug}"
      # and the prologue page will handle the blocking gates warning

      assert html_response(conn, 302) =~
               ~p"/sections/#{section.slug}/prologue/#{graded_adaptive_page.slug}"
    end

    test "blocks access to gated graded resource when :allows_nothing is in a closed gating condition",
         %{
           conn: conn,
           graded_adaptive_page: graded_adaptive_page,
           user: user,
           section: section
         } do
      _gating_condition =
        gating_condition_fixture(%{
          graded_resource_policy: :allows_nothing,
          section_id: section.id,
          resource_id: graded_adaptive_page.resource_id,
          data: %{end_datetime: yesterday()}
        })

      _first_attempt_in_progress =
        create_attempt(user, section, graded_adaptive_page, %{lifecycle_state: :active})

      {:ok, section} = update_resource_gating_index_fixture(section)

      conn =
        conn
        |> get(~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}")

      assert html_response(conn, 403) =~
               "You are trying to access a resource that is gated by the following condition"

      assert html_response(conn, 403) =~
               "#{graded_adaptive_page.title} is scheduled to end"
    end

    test "blocks access to gated graded resource with :allows_nothing policy and attempts present",
         %{
           conn: conn,
           graded_adaptive_page: graded_adaptive_page,
           user: user,
           section: section
         } do
      _first_attempt_in_progress =
        create_attempt(user, section, graded_adaptive_page, %{lifecycle_state: :active})

      _gating_condition =
        gating_condition_fixture(%{
          graded_resource_policy: :allows_nothing,
          section_id: section.id,
          resource_id: graded_adaptive_page.resource_id,
          data: %{end_datetime: yesterday()}
        })

      {:ok, section} = update_resource_gating_index_fixture(section)

      conn =
        conn
        |> get(~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}")

      assert html_response(conn, 403) =~
               "You are trying to access a resource that is gated by the following condition"

      assert html_response(conn, 403) =~
               "#{graded_adaptive_page.title} is scheduled to end"
    end

    test "blocks access to gated graded resource with :allows_review policy and no attempts present",
         %{
           conn: conn,
           graded_adaptive_page: graded_adaptive_page,
           section: section
         } do
      _gating_condition =
        gating_condition_fixture(%{
          graded_resource_policy: :allows_review,
          section_id: section.id,
          resource_id: graded_adaptive_page.resource_id,
          data: %{end_datetime: yesterday()}
        })

      {:ok, section} = update_resource_gating_index_fixture(section)

      conn =
        conn
        |> get(~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}")

      # since this graded page has no attempts, the user will be first redirected to the prologue page
      # from ~p"/sections/#{section.slug}/lesson/#{revision.slug}" to ~p"/sections/#{section.slug}/prologue/#{revision.slug}"
      # and the prologue page will handle the blocking gates warning

      assert html_response(conn, 302) =~
               ~p"/sections/#{section.slug}/prologue/#{graded_adaptive_page.slug}"
    end

    test "allows student to resume an active attempt with :allows_review policy and active attempt present",
         %{
           conn: conn,
           graded_adaptive_page: graded_adaptive_page,
           user: user,
           section: section
         } do
      _first_attempt_in_progress =
        create_attempt(user, section, graded_adaptive_page, %{lifecycle_state: :active})

      _gating_condition =
        gating_condition_fixture(%{
          graded_resource_policy: :allows_review,
          section_id: section.id,
          resource_id: graded_adaptive_page.resource_id,
          data: %{end_datetime: yesterday()}
        })

      {:ok, section} = update_resource_gating_index_fixture(section)

      conn =
        conn
        |> get(~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}")

      assert html_response(conn, 200) =~ "Graded Adaptive Page"
    end
  end

  describe "maybe_gated_resource plug in Student Preview" do
    setup [:create_elixir_project]

    test "lets admins review a learner's attempt on a gated graded adaptive page", %{
      conn: conn,
      graded_adaptive_page: graded_adaptive_page,
      section: section
    } do
      learner = insert(:user)
      Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])

      attempt =
        create_attempt(learner, section, graded_adaptive_page, %{lifecycle_state: :evaluated})

      gating_condition_fixture(%{
        graded_resource_policy: :allows_nothing,
        section_id: section.id,
        resource_id: graded_adaptive_page.resource_id,
        data: %{end_datetime: yesterday()}
      })

      {:ok, section} = update_resource_gating_index_fixture(section)
      {:ok, conn: conn, admin: _admin} = admin_conn(%{conn: conn})

      conn =
        get(
          conn,
          ~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}/attempt/#{attempt.attempt_guid}/review"
        )

      html = html_response(conn, 200)

      assert html =~ attempt.attempt_guid
      assert html =~ "&quot;reviewMode&quot;:true"
      refute html =~ "gating-preview-note"
    end

    test "keeps the gate when the reviewed attempt belongs to another page", %{
      conn: conn,
      graded_adaptive_page: graded_adaptive_page,
      exploration_1: other_page,
      section: section
    } do
      learner = insert(:user)
      Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])
      attempt = create_attempt(learner, section, other_page, %{lifecycle_state: :evaluated})

      gating_condition_fixture(%{
        graded_resource_policy: :allows_nothing,
        section_id: section.id,
        resource_id: graded_adaptive_page.resource_id,
        data: %{end_datetime: yesterday()}
      })

      {:ok, section} = update_resource_gating_index_fixture(section)
      {:ok, conn: conn, admin: _admin} = admin_conn(%{conn: conn})

      html =
        conn
        |> get(
          ~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}/attempt/#{attempt.attempt_guid}/review"
        )
        |> html_response(403)

      assert html =~ "You are trying to access a resource that is gated"
    end

    test "keeps the gate when the reviewed attempt belongs to another section", %{
      conn: conn,
      graded_adaptive_page: graded_adaptive_page,
      section: section
    } do
      learner = insert(:user)
      other_section = insert(:section)

      attempt =
        create_attempt(learner, other_section, graded_adaptive_page, %{
          lifecycle_state: :evaluated
        })

      gating_condition_fixture(%{
        graded_resource_policy: :allows_nothing,
        section_id: section.id,
        resource_id: graded_adaptive_page.resource_id,
        data: %{end_datetime: yesterday()}
      })

      {:ok, section} = update_resource_gating_index_fixture(section)
      {:ok, conn: conn, admin: _admin} = admin_conn(%{conn: conn})

      html =
        conn
        |> get(
          ~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}/attempt/#{attempt.attempt_guid}/review"
        )
        |> html_response(403)

      assert html =~ "You are trying to access a resource that is gated"
    end

    for {label, conn_fun} <- [
          {"instructors", :instructor},
          {"admins", :admin}
        ],
        target <- [:other_section, :other_page] do
      test "#{label} cannot reveal a review of an attempt from #{target} with preview_gating", %{
        conn: conn,
        graded_adaptive_page: graded_adaptive_page,
        exploration_1: other_page,
        section: section
      } do
        learner = insert(:user)

        attempt =
          case unquote(target) do
            :other_section ->
              create_attempt(learner, insert(:section), graded_adaptive_page, %{
                lifecycle_state: :evaluated
              })

            :other_page ->
              Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])
              create_attempt(learner, section, other_page, %{lifecycle_state: :evaluated})
          end

        gating_condition_fixture(%{
          graded_resource_policy: :allows_nothing,
          section_id: section.id,
          resource_id: graded_adaptive_page.resource_id,
          data: %{end_datetime: yesterday()}
        })

        {:ok, section} = update_resource_gating_index_fixture(section)

        conn =
          case unquote(conn_fun) do
            :instructor ->
              {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
              Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
              conn

            :admin ->
              {:ok, conn: conn, admin: _admin} = admin_conn(%{conn: conn})
              conn
          end

        html =
          conn
          |> get(
            ~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}/attempt/#{attempt.attempt_guid}/review",
            %{"preview_gating" => "revealed"}
          )
          |> html_response(403)

        assert html =~ "You are trying to access a resource that is gated"
        refute html =~ "gating-preview-toggle"
      end
    end

    test "gives learners the same restriction for a classmate's attempt and an unknown attempt",
         %{
           conn: conn,
           graded_adaptive_page: graded_adaptive_page,
           section: section
         } do
      {:ok, conn: conn, user: learner} = user_conn(%{conn: conn})
      Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, learner)

      classmate = insert(:user)
      Sections.enroll(classmate.id, section.id, [ContextRoles.get_role(:context_learner)])

      classmate_attempt =
        create_attempt(classmate, section, graded_adaptive_page, %{lifecycle_state: :evaluated})

      gating_condition_fixture(%{
        graded_resource_policy: :allows_nothing,
        section_id: section.id,
        resource_id: graded_adaptive_page.resource_id,
        data: %{end_datetime: yesterday()}
      })

      {:ok, section} = update_resource_gating_index_fixture(section)

      review_path = fn guid ->
        ~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}/attempt/#{guid}/review"
      end

      for guid <- [classmate_attempt.attempt_guid, Ecto.UUID.generate()] do
        html = conn |> get(review_path.(guid)) |> html_response(403)

        assert html =~ "You are trying to access a resource that is gated"
      end
    end

    test "keeps the gate on a mismatched attempt review under an :allows_review gate", %{
      conn: conn,
      graded_adaptive_page: graded_adaptive_page,
      section: section
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      create_attempt(user, section, graded_adaptive_page, %{lifecycle_state: :evaluated})

      learner = insert(:user)

      attempt =
        create_attempt(learner, insert(:section), graded_adaptive_page, %{
          lifecycle_state: :evaluated
        })

      gating_condition_fixture(%{
        graded_resource_policy: :allows_review,
        section_id: section.id,
        resource_id: graded_adaptive_page.resource_id,
        data: %{end_datetime: yesterday()}
      })

      {:ok, section} = update_resource_gating_index_fixture(section)

      html =
        conn
        |> get(
          ~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}/attempt/#{attempt.attempt_guid}/review"
        )
        |> html_response(403)

      assert html =~ "You are trying to access a resource that is gated"
    end

    test "previewers can reveal the review of their own attempt on a gated page", %{
      conn: conn,
      graded_adaptive_page: graded_adaptive_page,
      section: section
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])

      attempt =
        create_attempt(user, section, graded_adaptive_page, %{lifecycle_state: :evaluated})

      gating_condition_fixture(%{
        graded_resource_policy: :allows_nothing,
        section_id: section.id,
        resource_id: graded_adaptive_page.resource_id,
        data: %{end_datetime: yesterday()}
      })

      {:ok, section} = update_resource_gating_index_fixture(section)

      path =
        ~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}/attempt/#{attempt.attempt_guid}/review"

      assert conn |> get(path) |> html_response(403) =~ "gating-preview-toggle"

      html = conn |> get(path, %{"preview_gating" => "revealed"}) |> html_response(200)

      assert html =~ attempt.attempt_guid
      assert html =~ "Access conditions bypassed for preview"
    end

    test "keeps learners' own attempt reviews restricted by an :allows_nothing gate", %{
      conn: conn,
      graded_adaptive_page: graded_adaptive_page,
      section: section
    } do
      {:ok, conn: conn, user: learner} = user_conn(%{conn: conn})
      Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, learner)

      attempt =
        create_attempt(learner, section, graded_adaptive_page, %{lifecycle_state: :evaluated})

      gating_condition_fixture(%{
        graded_resource_policy: :allows_nothing,
        section_id: section.id,
        resource_id: graded_adaptive_page.resource_id,
        data: %{end_datetime: yesterday()}
      })

      {:ok, section} = update_resource_gating_index_fixture(section)

      html =
        conn
        |> get(
          ~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}/attempt/#{attempt.attempt_guid}/review"
        )
        |> html_response(403)

      assert html =~ "You are trying to access a resource that is gated"
    end

    test "lets instructors resume an active attempt under an :allows_review gate like students",
         %{
           conn: conn,
           graded_adaptive_page: graded_adaptive_page,
           section: section
         } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      create_attempt(user, section, graded_adaptive_page, %{lifecycle_state: :active})

      gating_condition_fixture(%{
        graded_resource_policy: :allows_review,
        section_id: section.id,
        resource_id: graded_adaptive_page.resource_id,
        data: %{end_datetime: yesterday()}
      })

      {:ok, section} = update_resource_gating_index_fixture(section)

      html =
        conn
        |> get(~p"/sections/#{section.slug}/adaptive_lesson/#{graded_adaptive_page.slug}")
        |> html_response(200)

      assert html =~ "Graded Adaptive Page"
      refute html =~ "gating-preview-note"
    end

    test "blocks instructors like students", %{
      conn: conn,
      exploration_1: adaptive_page,
      section: section
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, adaptive_page)

      conn = get(conn, ~p"/sections/#{section.slug}/adaptive_lesson/#{adaptive_page.slug}")

      assert html_response(conn, 403) =~
               "You are trying to access a resource that is gated by the following condition"
    end

    test "blocks admins like students", %{
      conn: conn,
      exploration_1: adaptive_page,
      section: section
    } do
      {:ok, conn: conn, admin: _admin} = admin_conn(%{conn: conn})
      section = gate_resource_fixture(section, adaptive_page)

      conn = get(conn, ~p"/sections/#{section.slug}/adaptive_lesson/#{adaptive_page.slug}")

      assert html_response(conn, 403) =~
               "You are trying to access a resource that is gated by the following condition"
    end

    test "shows the restriction page with the gating preview note to instructors", %{
      conn: conn,
      exploration_1: adaptive_page,
      section: section
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, adaptive_page)
      path = ~p"/sections/#{section.slug}/adaptive_lesson/#{adaptive_page.slug}"

      html = conn |> get(path) |> html_response(403)
      document = Floki.parse_document!(html)

      assert html =~ "Page Access Conditions"

      assert html =~
               "There are gating conditions applied to this page. You can bypass them to preview the content."

      assert [form] = Floki.find(document, "#gating-preview-note form[method='get']")
      assert Floki.attribute(form, "action") == [path]

      assert Floki.attribute(form, "input[name='preview_gating']", "value") == ["revealed"]
      assert Floki.text(Floki.find(document, "button#gating-preview-toggle")) =~ "Preview Page"
      assert Floki.attribute(document, "button#gating-preview-toggle", "autofocus") == []

      assert Floki.attribute(document, "button#gating-preview-toggle", "aria-describedby") == [
               "gating-preview-note-label gating-preview-note-message"
             ]

      assert Floki.text(Floki.find(document, "#gating-preview-status")) == ""
    end

    test "reveals the adaptive page to instructors with preview_gating=revealed", %{
      conn: conn,
      exploration_1: adaptive_page,
      section: section
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, adaptive_page)
      path = ~p"/sections/#{section.slug}/adaptive_lesson/#{adaptive_page.slug}"

      html = conn |> get(path, %{"preview_gating" => "revealed"}) |> html_response(200)
      document = Floki.parse_document!(html)

      refute html =~ "You are trying to access a resource that is gated"
      assert html =~ "Access conditions bypassed for preview"
      assert Floki.find(document, "#delivery_container.gating-preview-revealed") != []
      assert Floki.attribute(document, "input[name='preview_gating']", "value") == ["restricted"]

      assert Floki.text(Floki.find(document, "button#gating-preview-toggle")) =~
               "Show Restricted View"

      assert Floki.attribute(document, "button#gating-preview-toggle", "autofocus") != []

      assert Floki.attribute(document, "button#gating-preview-toggle", "aria-describedby") == [
               "gating-preview-status gating-preview-note-label gating-preview-note-message"
             ]

      assert Floki.text(Floki.find(document, "#gating-preview-status")) =~
               "Page content shown for preview."
    end

    test "reveals the adaptive page to admins with preview_gating=revealed", %{
      conn: conn,
      exploration_1: adaptive_page,
      section: section
    } do
      {:ok, conn: conn, admin: _admin} = admin_conn(%{conn: conn})
      section = gate_resource_fixture(section, adaptive_page)
      path = ~p"/sections/#{section.slug}/adaptive_lesson/#{adaptive_page.slug}"

      assert conn |> get(path) |> html_response(403) =~ "gating-preview-toggle"

      html = conn |> get(path, %{"preview_gating" => "revealed"}) |> html_response(200)

      refute html =~ "You are trying to access a resource that is gated"
      assert html =~ "Access conditions bypassed for preview"
    end

    test "announces the restored view to instructors with preview_gating=restricted", %{
      conn: conn,
      exploration_1: adaptive_page,
      section: section
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, adaptive_page)

      html =
        conn
        |> get(~p"/sections/#{section.slug}/adaptive_lesson/#{adaptive_page.slug}", %{
          "preview_gating" => "restricted"
        })
        |> html_response(403)

      document = Floki.parse_document!(html)

      assert Floki.attribute(document, "button#gating-preview-toggle", "autofocus") != []

      assert Floki.text(Floki.find(document, "#gating-preview-status")) =~
               "Restricted view restored."

      assert Floki.attribute(document, "button#gating-preview-toggle", "aria-describedby") == [
               "gating-preview-status gating-preview-note-label gating-preview-note-message"
             ]
    end

    test "keeps return_to in the gating preview toggle form", %{
      conn: conn,
      exploration_1: adaptive_page,
      section: section
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, adaptive_page)
      path = ~p"/sections/#{section.slug}/adaptive_lesson/#{adaptive_page.slug}"
      return_to = "/sections/#{section.slug}/instructor_dashboard/overview/course_content"

      restricted_html =
        conn |> get(path, %{"return_to" => return_to}) |> html_response(403)

      revealed_html =
        conn
        |> get(path, %{"preview_gating" => "revealed", "return_to" => return_to})
        |> html_response(200)

      for html <- [restricted_html, revealed_html] do
        assert html
               |> Floki.parse_document!()
               |> Floki.attribute("#gating-preview-note input[name='return_to']", "value") ==
                 [return_to]
      end
    end

    test "keeps the plain restriction for previewers in a secure assessment session", %{
      conn: conn,
      exploration_1: adaptive_page,
      section: section
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, adaptive_page)

      token =
        Oli.Accounts.generate_user_session_token(user,
          scope: %Oli.Delivery.SecureAssessments.Scope{
            section_id: section.id,
            resource_id: adaptive_page.resource_id
          }
        )

      html =
        conn
        |> recycle()
        |> init_test_session(%{user_token: token})
        |> get(~p"/sections/#{section.slug}/adaptive_lesson/#{adaptive_page.slug}", %{
          "preview_gating" => "revealed"
        })
        |> html_response(403)

      assert html =~ "You are trying to access a resource that is gated"
      refute html =~ "gating-preview-toggle"
    end

    test "ignores preview_gating=revealed for learners", %{
      conn: conn,
      exploration_1: adaptive_page,
      section: section
    } do
      {:ok, conn: conn, user: user} = user_conn(%{conn: conn})
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.mark_section_visited_for_student(section, user)
      section = gate_resource_fixture(section, adaptive_page)

      html =
        conn
        |> get(~p"/sections/#{section.slug}/adaptive_lesson/#{adaptive_page.slug}", %{
          "preview_gating" => "revealed"
        })
        |> html_response(403)

      assert html =~
               "You are trying to access a resource that is gated by the following condition"

      refute html =~ "gating-preview-note"
      refute html =~ "gating-preview-status"
    end
  end

  describe "maybe_gated_resource plug on page_fullscreen" do
    setup [:user_conn, :create_elixir_project]

    for gated <- [:exploration_1, :module_1, :unit_1] do
      test "blocks learners when the gate is on #{gated}, even with preview_gating=revealed",
           %{conn: conn, user: user, section: section, exploration_1: adaptive_page} = ctx do
        enroll_student_and_mark_section_visited(%{user: user, section: section})
        section = gate_resource_fixture(section, ctx[unquote(gated)])
        path = ~p"/sections/#{section.slug}/page_fullscreen/#{adaptive_page.slug}"

        for params <- [%{}, %{"preview_gating" => "revealed"}] do
          html = conn |> get(path, params) |> html_response(403)

          assert html =~
                   "You are trying to access a resource that is gated by the following condition"

          refute html =~ "gating-preview-note"
          refute html =~ "Components.Delivery"
        end
      end
    end

    test "allows learners without blocking gates", %{
      conn: conn,
      user: user,
      section: section,
      exploration_1: adaptive_page
    } do
      enroll_student_and_mark_section_visited(%{user: user, section: section})

      conn = get(conn, ~p"/sections/#{section.slug}/page_fullscreen/#{adaptive_page.slug}")

      assert html_response(conn, 200) =~ "Components.Delivery"
    end

    test "allows learners with an exception to the gate", %{
      conn: conn,
      user: user,
      section: section,
      exploration_1: adaptive_page
    } do
      enroll_student_and_mark_section_visited(%{user: user, section: section})

      gate =
        gating_condition_fixture(%{
          section_id: section.id,
          resource_id: adaptive_page.resource_id,
          data: %{end_datetime: yesterday()}
        })

      gating_condition_fixture(%{
        type: :always_open,
        section_id: section.id,
        resource_id: adaptive_page.resource_id,
        user_id: user.id,
        parent_id: gate.id
      })

      {:ok, section} = update_resource_gating_index_fixture(section)

      conn = get(conn, ~p"/sections/#{section.slug}/page_fullscreen/#{adaptive_page.slug}")

      assert html_response(conn, 200) =~ "Components.Delivery"
    end

    # The route never shows an attempt review, so `:allows_review` does not open it either.
    for policy <- [:allows_nothing, :allows_review],
        attempt_state <- [nil, :active, :evaluated] do
      test "blocks learners on a graded page with #{policy} and attempt: #{inspect(attempt_state)}",
           %{conn: conn, user: user, section: section, graded_adaptive_page: graded_page} do
        enroll_student_and_mark_section_visited(%{user: user, section: section})
        maybe_create_attempt(user, section, graded_page, unquote(attempt_state))
        section = gate_graded_page(section, graded_page, unquote(policy))

        conn = get(conn, ~p"/sections/#{section.slug}/page_fullscreen/#{graded_page.slug}")

        assert html_response(conn, 403) =~ "You are trying to access a resource that is gated"
      end
    end

    test "instructors with an attempt can reveal a graded page with :allows_review", %{
      conn: conn,
      user: user,
      section: section,
      graded_adaptive_page: graded_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      maybe_create_attempt(user, section, graded_page, :active)
      section = gate_graded_page(section, graded_page, :allows_review)

      assert_restricted_until_revealed(conn, section, graded_page)
    end

    test "instructors get the restriction unless they reveal the page", %{
      conn: conn,
      user: user,
      section: section,
      exploration_1: adaptive_page
    } do
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])
      section = gate_resource_fixture(section, adaptive_page)

      assert_restricted_until_revealed(conn, section, adaptive_page)
    end

    test "admins get the restriction unless they reveal the page", %{
      section: section,
      exploration_1: adaptive_page
    } do
      {:ok, conn: conn, admin: _admin} = admin_conn(%{conn: build_conn()})
      section = gate_resource_fixture(section, adaptive_page)

      assert_restricted_until_revealed(conn, section, adaptive_page)
    end
  end

  defp maybe_create_attempt(_user, _section, _page, nil), do: nil

  defp maybe_create_attempt(user, section, page, state),
    do: create_attempt(user, section, page, %{lifecycle_state: state})

  defp gate_graded_page(section, page, policy) do
    gating_condition_fixture(%{
      graded_resource_policy: policy,
      section_id: section.id,
      resource_id: page.resource_id,
      data: %{end_datetime: yesterday()}
    })

    {:ok, section} = update_resource_gating_index_fixture(section)
    section
  end

  # The revealed page has no note of its own: `LessonLive` shows it around the iframe.
  defp assert_restricted_until_revealed(conn, section, page) do
    path = ~p"/sections/#{section.slug}/page_fullscreen/#{page.slug}"

    assert conn |> get(path) |> html_response(403) =~ "gating-preview-toggle"

    html = conn |> get(path, %{"preview_gating" => "revealed"}) |> html_response(200)

    assert html =~ "Components.Delivery"
    refute html =~ "gating-preview-note"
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
        content: resource_attempt_data[:content] || %{model: []}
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

  defp create_elixir_project(_) do
    author = insert(:author)
    project = insert(:project, authors: [author])

    # revisions...

    ## pages...

    exploration_1_revision =
      insert(:revision,
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("page"),
        title: "Exploration 1",
        purpose: :application,
        graded: false,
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
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("page"),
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

    ## modules...
    module_1_revision =
      insert(:revision, %{
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("container"),
        children: [graded_adaptive_page_revision.resource_id, exploration_1_revision.resource_id],
        title: "How to use this course"
      })

    ## units...
    unit_1_revision =
      insert(:revision, %{
        resource_type_id: Oli.Resources.ResourceType.get_id_by_type("container"),
        children: [module_1_revision.resource_id],
        title: "Introduction"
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
        exploration_1_revision,
        graded_adaptive_page_revision,
        module_1_revision,
        unit_1_revision,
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
        assistant_enabled: true
      )

    {:ok, section} = Sections.create_section_resources(section, publication)
    {:ok, _} = Sections.rebuild_contained_pages(section)

    # schedule start and end date for unit 1 section resource
    Sections.get_section_resource(section.id, unit_1_revision.resource_id)
    |> put_section_resource_fields(%{
      start_date: ~U[2023-10-31 20:00:00Z],
      end_date: ~U[2023-12-31 20:00:00Z]
    })

    %{
      section: section,
      project: project,
      publication: publication,
      exploration_1: exploration_1_revision,
      graded_adaptive_page: graded_adaptive_page_revision,
      module_1: module_1_revision,
      unit_1: unit_1_revision
    }
  end

  defp enroll_student_and_mark_section_visited(%{user: user, section: section} = ctx) do
    Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])
    ensure_user_visit(user, section)

    ctx
  end
end
