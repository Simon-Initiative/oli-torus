defmodule OliWeb.Sections.AssessmentSettings.SettingsLiveTest do
  use ExUnit.Case, async: false
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory

  alias Oli.Delivery.{Settings, Sections}
  alias Oli.Delivery
  alias Oli.Repo
  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Resources.ResourceType
  alias Oli.Publishing.DeliveryResolver
  alias OliWeb.Common.Utils
  alias OliWeb.Delivery.Instructor.PreviewRoutes

  defp set_student_exception(section, resource, student, params \\ %{}) do
    insert(
      :delivery_setting,
      Map.merge(
        %{
          user: student,
          section: section,
          resource: resource
        },
        params
      )
    )
  end

  defp live_view_overview_route(section_slug, active_tab, assessment_id, params \\ %{}) do
    case active_tab do
      "settings" ->
        Routes.live_path(
          OliWeb.Endpoint,
          OliWeb.Sections.AssessmentSettings.SettingsLive,
          section_slug,
          assessment_id,
          params
        )

      _ ->
        Routes.live_path(
          OliWeb.Endpoint,
          OliWeb.Sections.AssessmentSettings.StudentExceptionsLive,
          section_slug,
          assessment_id,
          params
        )
    end
  end

  defp create_project(%{user: user}) do
    author = insert(:author)
    project = insert(:project, authors: [author])

    # revisions...
    ## objectives
    objective_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Objective 1"
      )

    objective_2_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Objective 2"
      )

    objective_3_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Objective 3"
      )

    objective_4_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_objective(),
        title: "Objective 4"
      )

    ## graded pages (assessments)...
    page_1_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        objectives: %{"attached" => [objective_1_revision.resource_id]},
        title: "Page 1",
        graded: true
      )

    page_2_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        objectives: %{"attached" => [objective_2_revision.resource_id]},
        title: "Page 2",
        graded: true
      )

    page_3_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        objectives: %{"attached" => [objective_3_revision.resource_id]},
        title: "Page 3",
        graded: true
      )

    page_4_revision =
      insert(:revision,
        resource_type_id: ResourceType.id_for_page(),
        objectives: %{"attached" => [objective_4_revision.resource_id]},
        title: "Page 4",
        graded: true
      )

    ## modules...
    module_1_revision =
      insert(:revision, %{
        resource: insert(:resource),
        objectives: %{},
        resource_type_id: Oli.Resources.ResourceType.id_for_container(),
        children: [page_1_revision.resource_id, page_2_revision.resource_id],
        content: %{},
        deleted: false,
        title: "Module 1"
      })

    module_2_revision =
      insert(:revision, %{
        resource: insert(:resource),
        objectives: %{},
        resource_type_id: Oli.Resources.ResourceType.id_for_container(),
        children: [page_3_revision.resource_id, page_4_revision.resource_id],
        content: %{},
        deleted: false,
        title: "Module 2"
      })

    ## units...
    unit_1_revision =
      insert(:revision, %{
        resource: insert(:resource),
        objectives: %{},
        resource_type_id: Oli.Resources.ResourceType.id_for_container(),
        children: [module_1_revision.resource_id],
        content: %{},
        deleted: false,
        title: "Unit 1"
      })

    unit_2_revision =
      insert(:revision, %{
        resource: insert(:resource),
        objectives: %{},
        resource_type_id: Oli.Resources.ResourceType.id_for_container(),
        children: [module_2_revision.resource_id],
        content: %{},
        deleted: false,
        title: "Unit 2"
      })

    ## root container...
    container_revision =
      insert(:revision, %{
        resource: insert(:resource),
        objectives: %{},
        resource_type_id: Oli.Resources.ResourceType.id_for_container(),
        children: [unit_1_revision.resource_id, unit_2_revision.resource_id],
        content: %{},
        deleted: false,
        title: "Root Container"
      })

    # asociate resources to project
    insert(:project_resource, %{
      project_id: project.id,
      resource_id: objective_1_revision.resource_id
    })

    insert(:project_resource, %{
      project_id: project.id,
      resource_id: objective_2_revision.resource_id
    })

    insert(:project_resource, %{
      project_id: project.id,
      resource_id: objective_3_revision.resource_id
    })

    insert(:project_resource, %{
      project_id: project.id,
      resource_id: objective_4_revision.resource_id
    })

    insert(:project_resource, %{
      project_id: project.id,
      resource_id: page_1_revision.resource_id
    })

    insert(:project_resource, %{
      project_id: project.id,
      resource_id: page_2_revision.resource_id
    })

    insert(:project_resource, %{
      project_id: project.id,
      resource_id: page_3_revision.resource_id
    })

    insert(:project_resource, %{
      project_id: project.id,
      resource_id: page_4_revision.resource_id
    })

    insert(:project_resource, %{
      project_id: project.id,
      resource_id: module_1_revision.resource_id
    })

    insert(:project_resource, %{
      project_id: project.id,
      resource_id: module_2_revision.resource_id
    })

    insert(:project_resource, %{
      project_id: project.id,
      resource_id: unit_1_revision.resource_id
    })

    insert(:project_resource, %{
      project_id: project.id,
      resource_id: unit_2_revision.resource_id
    })

    insert(:project_resource, %{
      project_id: project.id,
      resource_id: container_revision.resource_id
    })

    # publish project and resources
    publication =
      insert(:publication, %{
        project: project,
        root_resource_id: container_revision.resource_id
      })

    insert(:published_resource, %{
      publication: publication,
      resource: objective_1_revision.resource,
      revision: objective_1_revision,
      author: author
    })

    insert(:published_resource, %{
      publication: publication,
      resource: objective_2_revision.resource,
      revision: objective_2_revision,
      author: author
    })

    insert(:published_resource, %{
      publication: publication,
      resource: objective_3_revision.resource,
      revision: objective_3_revision,
      author: author
    })

    insert(:published_resource, %{
      publication: publication,
      resource: objective_4_revision.resource,
      revision: objective_4_revision,
      author: author
    })

    insert(:published_resource, %{
      publication: publication,
      resource: page_1_revision.resource,
      revision: page_1_revision,
      author: author
    })

    insert(:published_resource, %{
      publication: publication,
      resource: page_2_revision.resource,
      revision: page_2_revision,
      author: author
    })

    insert(:published_resource, %{
      publication: publication,
      resource: page_3_revision.resource,
      revision: page_3_revision,
      author: author
    })

    insert(:published_resource, %{
      publication: publication,
      resource: page_4_revision.resource,
      revision: page_4_revision,
      author: author
    })

    insert(:published_resource, %{
      publication: publication,
      resource: module_1_revision.resource,
      revision: module_1_revision,
      author: author
    })

    insert(:published_resource, %{
      publication: publication,
      resource: module_2_revision.resource,
      revision: module_2_revision,
      author: author
    })

    insert(:published_resource, %{
      publication: publication,
      resource: unit_1_revision.resource,
      revision: unit_1_revision,
      author: author
    })

    insert(:published_resource, %{
      publication: publication,
      resource: unit_2_revision.resource,
      revision: unit_2_revision,
      author: author
    })

    insert(:published_resource, %{
      publication: publication,
      resource: container_revision.resource,
      revision: container_revision,
      author: author
    })

    # create section...
    section =
      insert(:section,
        base_project: project,
        context_id: UUID.uuid4(),
        open_and_free: true,
        registration_open: true,
        type: :enrollable
      )

    {:ok, section} = Sections.create_section_resources(section, publication)
    {:ok, _} = Sections.rebuild_contained_pages(section)

    # enroll students to section
    student_1 = insert(:user, %{name: "Student 1"})
    student_2 = insert(:user, %{name: "Student 2"})
    [student_3, student_4] = insert_pair(:user)

    Sections.enroll(student_1.id, section.id, [
      ContextRoles.get_role(:context_learner)
    ])

    Sections.enroll(student_2.id, section.id, [
      ContextRoles.get_role(:context_learner)
    ])

    Sections.enroll(student_3.id, section.id, [
      ContextRoles.get_role(:context_learner)
    ])

    Sections.enroll(student_4.id, section.id, [
      ContextRoles.get_role(:context_learner)
    ])

    Sections.enroll(user.id, section.id, [
      ContextRoles.get_role(:context_instructor)
    ])

    Sections.get_section_resource(section.id, page_4_revision.resource_id)
    |> put_section_resource_fields(%{
      scheduling_type: :due_by,
      start_date: ~U[2024-12-18 20:00:00Z],
      end_date: ~U[2024-12-25 20:00:00Z]
    })

    Sections.get_section_resource(section.id, page_2_revision.resource_id)
    |> put_section_resource_fields(%{
      scheduling_type: :due_by,
      start_date: ~U[2024-12-20 20:00:00Z],
      end_date: ~U[2024-12-22 20:00:00Z]
    })

    %{
      section: section,
      page_1: page_1_revision,
      page_2: page_2_revision,
      page_3: page_3_revision,
      page_4: page_4_revision,
      page_1_objective: objective_1_revision,
      page_2_objective: objective_2_revision,
      page_3_objective: objective_3_revision,
      page_4_objective: objective_4_revision,
      module_1: module_1_revision,
      module_2: module_2_revision,
      unit_1: unit_1_revision,
      unit_2: unit_2_revision,
      student_1: student_1,
      student_2: student_2,
      student_3: student_3,
      student_4: student_4,
      instructor: user
    }
  end

  defp create_section(_conn) do
    section = insert(:section)

    [section: section]
  end

  defp get_assessments(section_slug, student_exceptions) do
    DeliveryResolver.graded_pages_revisions_and_section_resources(section_slug)
    |> Enum.map(fn {rev, sr} ->
      Settings.combine(rev, sr, nil)
      |> Map.merge(%{
        name: rev.title,
        scheduling_type: sr.scheduling_type,
        exceptions_count:
          Enum.count(student_exceptions, fn se ->
            se.resource_id == rev.resource_id
          end)
      })
    end)
  end

  defp table_as_list_of_maps(view, tab_name) do
    keys =
      case tab_name do
        :settings ->
          [
            :index,
            :name,
            :available_date,
            :due_date,
            :max_attempts,
            :time_limit,
            :late_policy,
            :scoring_strategy_id,
            :grace_period,
            :retake_mode,
            :assessment_mode,
            :batch_scoring,
            :replacement_strategy,
            :feedback_mode,
            :review_submission,
            :password,
            :exceptions_count
          ]

        :student_exceptions ->
          [
            :student,
            :available_date,
            :due_date,
            :max_attempts,
            :time_limit,
            :late_policy,
            :scoring_strategy_id,
            :grace_period,
            :retake_mode,
            :assessment_mode,
            :feedback_mode,
            :review_submission,
            :password,
            :exceptions_count
          ]
      end

    assessments =
      view
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.find(~s{.instructor_dashboard_table tbody tr})
      |> Enum.map(fn row ->
        Floki.find(row, "td")
        |> Enum.map(fn data ->
          case Floki.find(data, "select") do
            [] ->
              Floki.text(data) |> String.trim()

            select ->
              Floki.find(select, "option[selected]")
              |> Floki.text()
              |> String.trim()
          end
        end)
      end)

    Enum.map(assessments, fn a ->
      Enum.zip(keys, a)
      |> Enum.into(%{})
    end)
  end

  describe "user cannot access when is not logged in" do
    setup [:create_section]

    test "redirects to new session when accessing the settings view", %{
      conn: conn,
      section: section
    } do
      redirect_path =
        "/users/log_in"

      {:error, {:redirect, %{to: ^redirect_path}}} =
        live(conn, live_view_overview_route(section.slug, "settings", "all"))
    end

    test "redirects to new session when accessing the student_exceptions view",
         %{
           conn: conn,
           section: section
         } do
      redirect_path =
        "/users/log_in"

      {:error, {:redirect, %{to: ^redirect_path}}} =
        live(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", "all")
        )
    end
  end

  describe "user cannot access when is logged in as an instructor but is not enrolled in the section" do
    setup [:user_conn]

    test "redirects to new session when accessing the settings view", %{
      conn: conn
    } do
      section = insert(:section, %{type: :enrollable})

      conn = get(conn, live_view_overview_route(section.slug, "settings", "all"))

      redirect_path = "/unauthorized"
      assert redirected_to(conn, 302) =~ redirect_path
    end

    test "redirects to new session when accessing the student_exceptions view",
         %{
           conn: conn
         } do
      section = insert(:section, %{type: :enrollable})

      conn =
        get(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", "all")
        )

      redirect_path = "/unauthorized"
      assert redirected_to(conn, 302) =~ redirect_path
    end
  end

  describe "user cannot access when is logged in as a student and is enrolled in the section" do
    setup [:user_conn]

    test "redirects to new session when accessing the settings view", %{
      conn: conn,
      user: user
    } do
      section = insert(:section, %{type: :enrollable})

      Sections.enroll(user.id, section.id, [
        ContextRoles.get_role(:context_learner)
      ])

      conn = get(conn, live_view_overview_route(section.slug, "settings", "all"))

      redirect_path = "/unauthorized"
      assert redirected_to(conn, 302) =~ redirect_path
    end

    test "redirects to new session when accessing the student_exceptions view",
         %{
           conn: conn,
           user: user
         } do
      section = insert(:section, %{type: :enrollable})

      Sections.enroll(user.id, section.id, [
        ContextRoles.get_role(:context_learner)
      ])

      conn =
        get(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", "all")
        )

      redirect_path = "/unauthorized"
      assert redirected_to(conn, 302) =~ redirect_path
    end
  end

  describe "admin can access" do
    setup [:user_conn, :create_project]

    test "the assessment settings view", %{
      conn: conn,
      section: section,
      page_1: page_1,
      page_2: page_2,
      page_3: page_3,
      page_4: page_4
    } do
      admin =
        author_fixture(%{
          system_role_id: Oli.Accounts.SystemRole.role_id().system_admin
        })

      # log out instructor, leaving only admin logged in
      conn =
        conn
        |> OliWeb.UserAuth.clear_all_session_data()
        |> log_in_author(admin)

      {:ok, view, html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      [assessment_1, assessment_2, assessment_3, assessment_4] =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tbody tr td:nth-of-type(2)})
        |> Enum.map(fn row -> Floki.text(row) |> String.trim() end)

      assert view
             |> has_element?("p", "These are your current assessment settings.")

      assert has_element?(
               view,
               "#assessment-settings-scoring-mode-warning",
               "Review scoring mode settings before students begin work."
             )

      assert has_element?(
               view,
               ~s{#assessment-settings-scoring-mode-warning[aria-labelledby="assessment-settings-scoring-mode-warning-region-label"] #assessment-settings-scoring-mode-warning-region-label.sr-only},
               "Scoring mode warning"
             )

      assert has_element?(
               view,
               "#assessment-settings-scoring-mode-warning.bg-Fill-Accent-fill-accent-orange.rounded-lg.px-5.py-4"
             )

      assert has_element?(
               view,
               "#assessment-settings-scoring-mode-warning .stroke-Icon-icon-accent-orange.h-4.w-4"
             )

      assert has_element?(
               view,
               "#assessment-settings-scoring-mode-warning p.text-base.font-semibold.leading-6.text-Text-text-high"
             )

      assert has_element?(
               view,
               ~s{button#assessment-settings-batch-scoring-column-tooltip[phx-hook="GlobalTooltip"][data-tooltip="Once students begin an assignment, scoring mode can no longer be changed."][data-tooltip-style="body"][data-tooltip-stop-propagation="true"].text-Icon-icon-accent-orange .h-5.w-5}
             )

      assert assessment_1 == page_1.title
      assert assessment_2 == page_2.title
      assert assessment_3 == page_3.title
      assert assessment_4 == page_4.title

      assert html =~
               ~s(<a href="/sections/#{section.slug}/manage">Manage</a>)
    end
  end

  describe "user can access when is logged in as an instructor and is enrolled in the section" do
    setup [:user_conn, :create_project]

    test "settings view loads correctly", %{
      conn: conn,
      section: section,
      page_1: page_1,
      page_2: page_2,
      page_3: page_3,
      page_4: page_4
    } do
      {:ok, view, html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      [assessment_1, assessment_2, assessment_3, assessment_4] =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tbody tr td:nth-of-type(2)})
        |> Enum.map(fn row -> Floki.text(row) |> String.trim() end)

      assert view
             |> has_element?("p", "These are your current assessment settings.")

      assert assessment_1 == page_1.title
      assert assessment_2 == page_2.title
      assert assessment_3 == page_3.title
      assert assessment_4 == page_4.title

      assert html =~
               ~s(<a href="/sections/#{section.slug}/manage">Manage</a>)
    end

    test "assessment titles link to instructor view", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      href =
        PreviewRoutes.lesson_path(section.slug, page_1.slug,
          return_to: "/sections/#{section.slug}/assessment_settings/settings/all"
        )

      assert has_element?(
               view,
               ~s{.instructor_dashboard_table tbody tr td:nth-of-type(2) a[href="#{href}"][aria-label="Open #{page_1.title} in Instructor View"]},
               page_1.title
             )
    end

    test "scoring mode warning close only dismisses for the current session", %{
      conn: conn,
      section: section
    } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      assert has_element?(
               view,
               "#assessment-settings-scoring-mode-warning",
               "Review scoring mode settings before students begin work."
             )

      assert has_element?(
               view,
               ~s{#assessment-settings-scoring-mode-warning button[aria-label="Dismiss scoring mode warning"].h-10.w-10}
             )

      view
      |> element(
        ~s{#assessment-settings-scoring-mode-warning button[aria-label="Dismiss scoring mode warning"]}
      )
      |> render_click()

      refute has_element?(view, "#assessment-settings-scoring-mode-warning")

      {:ok, reloaded_view, _html} =
        live(conn, live_view_overview_route(section.slug, "settings", "all"))

      assert has_element?(
               reloaded_view,
               "#assessment-settings-scoring-mode-warning",
               "Review scoring mode settings before students begin work."
             )
    end

    test "scoring mode warning permanent dismissal persists for the instructor", %{
      conn: conn,
      section: section
    } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      assert has_element?(
               view,
               "#assessment-settings-scoring-mode-warning",
               "Don't show me this again"
             )

      view
      |> element(
        ~s{#assessment-settings-scoring-mode-warning button},
        "Don't show me this again"
      )
      |> render_click()

      refute has_element?(view, "#assessment-settings-scoring-mode-warning")

      event = assert_audited(:preferences_changed, source: :ui)

      assert event.changes["assessment_settings_scoring_mode_warning_dismissed"]["after"] ==
               true

      {:ok, reloaded_view, _html} =
        live(conn, live_view_overview_route(section.slug, "settings", "all"))

      refute has_element?(reloaded_view, "#assessment-settings-scoring-mode-warning")
    end

    test "student_exceptions view loads correctly", %{
      conn: conn,
      section: section
    } do
      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", "all")
        )

      assert view
             |> has_element?(
               "label",
               "Select an assessment to manage student specific exceptions"
             )
    end
  end

  describe "settings tab" do
    setup [:user_conn, :create_project]

    test "secure control stays unavailable on unsupported instances, including forged edits", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page,
      page_2: other_page
    } do
      previous = Application.fetch_env(:oli, :supports_secure_delivery)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:oli, :supports_secure_delivery, value)
          :error -> Application.delete_env(:oli, :supports_secure_delivery)
        end
      end)

      route = live_view_overview_route(section.slug, "settings", "all")

      Application.put_env(:oli, :supports_secure_delivery, false)
      {:ok, view, _} = live(conn, route)
      refute has_element?(view, "select[name^=secure_delivery]")

      # A fabricated event must not activate policy merely because the control is hidden.
      view
      |> element(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["secure_delivery-#{page.resource_id}"],
        "secure_delivery-#{page.resource_id}" => "true"
      })

      assert render(view) =~ "Secure delivery setting could not be updated"
      refute Sections.get_section_resource(section.id, page.resource_id).secure_delivery

      Application.put_env(:oli, :supports_secure_delivery, true)
      # A policy established through the domain API is not copied by bulk apply.
      assert {:ok, _} =
               Oli.Delivery.Settings.Audited.update_assessment_settings(
                 Oli.Auditing.Context.for_actor(user, source: :ui),
                 section,
                 page.resource_id,
                 %{secure_delivery: true}
               )

      {:ok, view, _} = live(conn, route)

      view
      |> form(~s{form[for="bulk_apply_settings"]})
      |> render_submit(%{"assessment_id" => page.resource_id})

      view
      |> form(~s{form[phx-submit=confirm_bulk_apply]})
      |> render_submit(%{})

      assert Sections.get_section_resource(section.id, page.resource_id).secure_delivery
      refute Sections.get_section_resource(section.id, other_page.resource_id).secure_delivery

      refute :assessment_settings_changed
             |> audit_events(resource_id: other_page.resource_id)
             |> Enum.any?(&Map.has_key?(&1.changes, "secure_delivery"))
    end

    test "secure column follows runtime capability and edits persist", %{
      conn: conn,
      section: section,
      page_1: page,
      page_2: other_page
    } do
      previous = Application.fetch_env(:oli, :supports_secure_delivery)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:oli, :supports_secure_delivery, value)
          :error -> Application.delete_env(:oli, :supports_secure_delivery)
        end
      end)

      other_page
      |> Ecto.Changeset.change(
        content: Map.put(other_page.content || %{}, "advancedDelivery", true)
      )
      |> Repo.update!()

      route = live_view_overview_route(section.slug, "settings", "all")
      Application.put_env(:oli, :supports_secure_delivery, false)
      {:ok, hidden, _} = live(conn, route)
      refute has_element?(hidden, "select[name^=secure_delivery]")
      Application.put_env(:oli, :supports_secure_delivery, true)
      {:ok, view, _} = live(conn, route)
      assert has_element?(view, "select[name=secure_delivery-#{page.resource_id}]")

      assert has_element?(
               view,
               "select[name=secure_delivery-#{other_page.resource_id}]:not([disabled])"
             )

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["secure_delivery-#{page.resource_id}"],
        "secure_delivery-#{page.resource_id}" => "true"
      })

      assert Sections.get_section_resource(section.id, page.resource_id).secure_delivery

      assert has_element?(
               view,
               "select[name=secure_delivery-#{page.resource_id}] option[value=true][selected]"
             )

      view
      |> form(~s{form[for="bulk_apply_settings"]})
      |> render_submit(%{"assessment_id" => page.resource_id})

      view
      |> form(~s{form[phx-submit=confirm_bulk_apply]})
      |> render_submit(%{})

      refute Sections.get_section_resource(section.id, other_page.resource_id).secure_delivery

      refute :assessment_settings_changed
             |> audit_events(resource_id: other_page.resource_id)
             |> Enum.any?(&Map.has_key?(&1.changes, "secure_delivery"))

      # Bulk apply redirects, so mount the destination before testing a stale control.
      {:ok, view, _} = live(conn, route)
      Application.put_env(:oli, :supports_secure_delivery, false)
      # A previously rendered control cannot enable policy after instance disablement.
      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["secure_delivery-#{page.resource_id}"],
        "secure_delivery-#{page.resource_id}" => "true"
      })

      assert render(view) =~ "Secure delivery setting could not be updated"

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["secure_delivery-#{page.resource_id}"],
        "secure_delivery-#{page.resource_id}" => "false"
      })

      refute Sections.get_section_resource(section.id, page.resource_id).secure_delivery

      assert has_element?(
               view,
               "select[name=secure_delivery-#{page.resource_id}] option[value=false][selected]"
             )

      view
      |> form(~s{form[for="bulk_apply_settings"]})
      |> render_submit(%{"assessment_id" => page.resource_id})

      view
      |> form(~s{form[phx-submit=confirm_bulk_apply]})
      |> render_submit(%{})

      # Bulk apply leaves secure delivery unchanged on other assessments.
      refute Sections.get_section_resource(section.id, other_page.resource_id).secure_delivery
    end

    test "gets a correct exception count", %{
      conn: conn,
      section: section,
      student_1: student_1,
      student_2: student_2,
      student_3: student_3,
      student_4: student_4,
      page_1: page_1,
      page_2: page_2,
      page_3: page_3,
      page_4: page_4
    } do
      set_student_exception(section, page_1.resource, student_1)
      set_student_exception(section, page_1.resource, student_2)
      set_student_exception(section, page_1.resource, student_3)
      set_student_exception(section, page_1.resource, student_4)

      set_student_exception(section, page_2.resource, student_1)
      set_student_exception(section, page_2.resource, student_2)
      set_student_exception(section, page_2.resource, student_3)

      set_student_exception(section, page_3.resource, student_1)
      set_student_exception(section, page_3.resource, student_2)

      set_student_exception(section, page_4.resource, student_1)

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      [assessment_1, assessment_2, assessment_3, assessment_4] =
        table_as_list_of_maps(view, :settings)

      assert assessment_1.exceptions_count =~ "4"
      assert assessment_2.exceptions_count =~ "3"
      assert assessment_3.exceptions_count =~ "2"
      assert assessment_4.exceptions_count =~ "1"
    end

    test "bulk-apply assessment selector shows suppression-aware container labels when a top-level unit is unnumbered",
         %{
           conn: conn,
           section: section,
           unit_1: unit_1
         } do
      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit_1.resource_id]})

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      select_html = view |> element(~s{select#assessment_select}) |> render()

      # Page 1 is nested under the suppressed Unit 1 (via Module 1), so it shows no
      # container-number prefix at all, matching how Learn presents a suppressed unit.
      assert select_html =~ "Page 1"
      refute select_html =~ "Unit 1: Page 1"
      refute select_html =~ "Module 1: Page 1"

      # Page 3 is nested under Unit 2 / Module 2. Unit 1 being suppressed means Module 1
      # (nested inside it) never consumes a numbering slot, so Module 2 becomes "Module 1"
      # instead of the raw "Module 2" -- this is the exact bug reported in the ticket.
      refute select_html =~ "Module 2: Page 3"
      assert select_html =~ "Module 1: Page 3"
    end

    test "password is not shown until the user clicks the input", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      # set a password to page 1
      page_1_section_resource = Sections.get_section_resource(section.id, page_1.resource_id)

      put_section_resource_fields(page_1_section_resource, %{
        password: "a_very_strong_password!"
      })

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      view
      |> element("input[type=password][value='***********************']")
      |> has_element?()

      # click on the password input to edit it
      view
      |> element(
        ~s{button[phx-value-assessment_id="#{page_1.resource.id}"][role="edit_password"]}
      )
      |> render_click()

      view
      |> element("input[type=password][value='a_very_strong_password!']")
      |> has_element?()
    end

    test "can remove password", ctx do
      %{conn: conn, section: section, page_1: %{resource_id: resource_id}} = ctx

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # Set a password to page 1
      set_password(view, resource_id, "strong_password!")

      # Verify change of password
      assert view |> element("input[type=password][value='****************']") |> has_element?()

      # Remove password - Set to ""
      set_password(view, resource_id, "")

      assert view
             |> element("input[placeholder='Enter password'][name='password-#{resource_id}']")
             |> has_element?()
    end

    defp set_password(view, resource_id, password) do
      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["password-#{resource_id}"],
        "password-#{resource_id}" => password
      })
    end

    test "adaptive page basic-page-only settings are disabled with explanatory tooltip", %{
      conn: conn,
      section: section,
      page_1: page_1,
      student_1: student_1
    } do
      page_1
      |> Ecto.Changeset.change(%{
        content: Map.put(page_1.content || %{}, "advancedDelivery", true)
      })
      |> Repo.update!()

      section_resource = Sections.get_section_resource(section.id, page_1.resource_id)

      put_section_resource_fields(section_resource, %{
        batch_scoring: false,
        replacement_strategy: :dynamic,
        retake_mode: :targeted,
        assessment_mode: :one_at_a_time,
        feedback_mode: :scheduled,
        review_submission: :disallow
      })

      learner_resource_access =
        insert(:resource_access,
          section: section,
          resource: page_1.resource,
          user: student_1
        )

      insert(:resource_attempt,
        resource_access: learner_resource_access,
        revision: page_1
      )

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))
      html = render(view)

      tooltip = "This setting does not apply to adaptive pages"

      assert has_element?(
               view,
               ~s{#batch_scoring-wrapper-#{page_1.resource_id}[phx-hook="GlobalTooltip"][data-tooltip="#{tooltip}"][data-tooltip-style="body"][tabindex="0"][aria-describedby="batch_scoring-wrapper-#{page_1.resource_id}-description"] div[aria-disabled="true"]}
             )

      assert has_element?(
               view,
               ~s{#batch_scoring-wrapper-#{page_1.resource_id} div[aria-disabled="true"][aria-label="Disabled setting: Score at the end. #{tooltip}"]}
             )

      refute has_element?(
               view,
               ~s{#batch_scoring-wrapper-#{page_1.resource_id} div[aria-disabled="true"][title]}
             )

      refute has_element?(
               view,
               ~s{#batch_scoring-wrapper-#{page_1.resource_id} [data-role="lock icon"]}
             )

      assert has_element?(
               view,
               ~s{#batch_scoring-wrapper-#{page_1.resource_id}-description.sr-only},
               tooltip
             )

      assert has_element?(
               view,
               ~s{#replacement_strategy-wrapper-#{page_1.resource_id}[data-tooltip-style="body"][tabindex="0"][aria-describedby="replacement_strategy-wrapper-#{page_1.resource_id}-description"] div[aria-disabled="true"]}
             )

      assert has_element?(
               view,
               ~s{#retake_mode-wrapper-#{page_1.resource_id}[data-tooltip-style="body"][tabindex="0"][aria-describedby="retake_mode-wrapper-#{page_1.resource_id}-description"] div[aria-disabled="true"]}
             )

      assert has_element?(
               view,
               ~s{#assessment_mode-wrapper-#{page_1.resource_id}[data-tooltip-style="body"][tabindex="0"][aria-describedby="assessment_mode-wrapper-#{page_1.resource_id}-description"] div[aria-disabled="true"]}
             )

      assert has_element?(
               view,
               ~s{#feedback_mode-wrapper-#{page_1.resource_id}[data-tooltip-style="body"][tabindex="0"][aria-describedby="feedback_mode-wrapper-#{page_1.resource_id}-description"] div[aria-disabled="true"]}
             )

      assert has_element?(
               view,
               ~s{#review_submission-wrapper-#{page_1.resource_id}[data-tooltip-style="body"][tabindex="0"][aria-describedby="review_submission-wrapper-#{page_1.resource_id}-description"] div[aria-disabled="true"]}
             )

      assert html =~ "border-Text-text-low-alpha text-Text-text-low-alpha"

      refute has_element?(
               view,
               ~s{#batch_scoring-wrapper-#{page_1.resource_id} select[name="batch_scoring-#{page_1.resource_id}"]}
             )

      refute has_element?(
               view,
               ~s{#replacement_strategy-wrapper-#{page_1.resource_id} select[name="replacement_strategy-#{page_1.resource_id}"]}
             )
    end

    test "scoring mode is locked after learner attempts but not instructor-only attempts", %{
      conn: conn,
      section: section,
      page_1: page_1,
      page_2: page_2,
      student_1: student_1,
      instructor: instructor
    } do
      learner_resource_access =
        insert(:resource_access,
          section: section,
          resource: page_1.resource,
          user: student_1
        )

      insert(:resource_attempt,
        resource_access: learner_resource_access,
        revision: page_1
      )

      instructor_resource_access =
        insert(:resource_access,
          section: section,
          resource: page_2.resource,
          user: instructor
        )

      insert(:resource_attempt,
        resource_access: instructor_resource_access,
        revision: page_2
      )

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      tooltip =
        "Students have already started this assignment. Scoring mode can no longer be changed."

      assert has_element?(
               view,
               ~s{#batch_scoring-wrapper-#{page_1.resource_id}[phx-hook="GlobalTooltip"][data-tooltip="#{tooltip}"][data-tooltip-style="body"][tabindex="0"][aria-describedby="batch_scoring-wrapper-#{page_1.resource_id}-description"] div[aria-disabled="true"]}
             )

      assert has_element?(
               view,
               ~s{#batch_scoring-wrapper-#{page_1.resource_id} [data-role="lock icon"].text-Text-text-low-alpha}
             )

      assert has_element?(
               view,
               ~s{#batch_scoring-wrapper-#{page_1.resource_id} div[aria-disabled="true"][aria-label="Locked setting: Score at the end. Locked because students have started this assignment."][role="group"].text-Text-text-low-alpha.border-Text-text-low-alpha},
               "Score at the end"
             )

      refute has_element?(
               view,
               ~s{#batch_scoring-wrapper-#{page_1.resource_id} div[aria-disabled="true"][title]}
             )

      refute has_element?(
               view,
               ~s{#batch_scoring-wrapper-#{page_1.resource_id} div[aria-disabled="true"].bg-Surface-surface-primary}
             )

      refute has_element?(
               view,
               ~s{#batch_scoring-wrapper-#{page_2.resource_id} select[name="batch_scoring-#{page_2.resource_id}"][disabled]}
             )

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["batch_scoring-#{page_1.resource.id}"],
        "batch_scoring-#{page_1.resource.id}" => "false"
      })

      assert render(view) =~
               "Scoring mode cannot be changed because students have already started this assessment."

      assert Sections.get_section_resource(section.id, page_1.resource.id).batch_scoring == true

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["batch_scoring-#{page_2.resource.id}"],
        "batch_scoring-#{page_2.resource.id}" => "false"
      })

      assert Sections.get_section_resource(section.id, page_2.resource.id).batch_scoring == false
    end

    test "scoring mode update rechecks learner attempts after table render", %{
      conn: conn,
      section: section,
      page_1: page_1,
      student_1: student_1
    } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      resource_access =
        insert(:resource_access,
          section: section,
          resource: page_1.resource,
          user: student_1
        )

      insert(:resource_attempt,
        resource_access: resource_access,
        revision: page_1
      )

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["batch_scoring-#{page_1.resource.id}"],
        "batch_scoring-#{page_1.resource.id}" => "false"
      })

      assert render(view) =~
               "Scoring mode cannot be changed because students have already started this assessment."

      assert Sections.get_section_resource(section.id, page_1.resource.id).batch_scoring == true
    end

    test "exception count links to corresponding student exceptions for that assessment",
         %{
           conn: conn,
           section: section,
           student_1: student_1,
           page_1: page_1
         } do
      set_student_exception(section, page_1.resource, student_1)

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      {:error, {:live_redirect, %{kind: :push, to: url}}} =
        element(
          view,
          ".instructor_dashboard_table tbody tr:first-of-type td:nth-last-of-type(2) a",
          "1"
        )
        |> render_click()

      assert url ==
               Routes.live_path(
                 OliWeb.Endpoint,
                 OliWeb.Sections.AssessmentSettings.StudentExceptionsLive,
                 section.slug,
                 page_1.resource.id
               )
    end

    test "changing an assessment setting updates that record on the DB and on the UI",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      page_1_assessment_settings =
        get_assessments(section.slug, [])
        |> Enum.find(fn assessment ->
          assessment.resource_id == page_1.resource.id
        end)

      assert page_1_assessment_settings.late_submit == :allow

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["late_submit-#{page_1.resource.id}"],
        "late_submit-#{page_1.resource.id}" => "disallow"
      })

      updated_page_1_assessment_settings =
        get_assessments(section.slug, [])
        |> Enum.find(fn assessment ->
          assessment.resource_id == page_1.resource.id
        end)

      assert view
             |> has_element?("#flash[role='alert']", "Setting updated!")

      assert updated_page_1_assessment_settings.late_submit == :disallow
    end

    test "clicking on bulk apply button shows the confirm modal for the selected assessment",
         %{
           conn: conn,
           section: section,
           page_2: page_2
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      refute element(view, "#confirm_bulk_apply_modal")
             |> has_element?()

      view
      |> form(~s{form[for="bulk_apply_settings"]})
      |> render_submit(%{"assessment_id" => page_2.resource.id})

      assert element(view, "#confirm_bulk_apply_modal")
             |> has_element?()

      assert element(view, "#confirm_bulk_apply_modal")
             |> render() =~
               "Apply the <strong>Page 2</strong> settings to all other assessments?"

      # nobody is taking an exam, so there is nothing to warn about
      refute has_element?(view, "#confirm_bulk_apply_modal section")
    end

    test "confirming the bulk apply modal applies the selected setting to all other assessments",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           page_2: page_2,
           page_3: page_3,
           page_4: page_4
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # Reset start and end dates for all assessments
      for page <- [page_1, page_2, page_3, page_4] do
        Sections.get_section_resource(section.id, page.resource.id)
        |> put_section_resource_fields(%{
          start_date: nil,
          end_date: nil
        })
      end

      [assessment_1, assessment_2, assessment_3, assessment_4] =
        table_as_list_of_maps(view, :settings)

      assert assessment_1.late_policy == "Allow late start and late submit"
      assert assessment_2.late_policy == "Allow late start and late submit"
      assert assessment_3.late_policy == "Allow late start and late submit"
      assert assessment_4.late_policy == "Allow late start and late submit"

      # we change page 3 late submit setting to :disallow
      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["late_policy-#{page_3.resource.id}"],
        "late_policy-#{page_3.resource.id}" => "disallow_late_start_and_late_submit"
      })

      # and bulk apply that change to all other assessments
      view
      |> form(~s{form[for="bulk_apply_settings"]})
      |> render_submit(%{"assessment_id" => page_3.resource.id})

      {:error, {:redirect, %{to: redirect_path}}} =
        view
        |> form(~s{form[phx-submit=confirm_bulk_apply]})
        |> render_submit(%{})

      assert redirect_path =~ "/sections/#{section.slug}/assessment_settings/settings/all?"

      # after being redirected, we validate all changes were applied
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      [assessment_1, assessment_2, assessment_3, assessment_4] =
        table_as_list_of_maps(view, :settings)

      assert assessment_1.late_policy == "Disallow late start and late submit"
      assert assessment_2.late_policy == "Disallow late start and late submit"
      assert assessment_3.late_policy == "Disallow late start and late submit"
      assert assessment_4.late_policy == "Disallow late start and late submit"

      assert Enum.uniq([
               Map.drop(assessment_1, [:name, :index]),
               Map.drop(assessment_2, [:name, :index]),
               Map.drop(assessment_3, [:name, :index]),
               Map.drop(assessment_4, [:name, :index])
             ])
             |> length() == 1
    end

    test "confirming the bulk apply modal applies scoring mode replacement and allow hints",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           page_2: page_2,
           page_3: page_3,
           page_4: page_4
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["batch_scoring-#{page_3.resource.id}"],
        "batch_scoring-#{page_3.resource.id}" => "false"
      })

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["replacement_strategy-#{page_3.resource.id}"],
        "replacement_strategy-#{page_3.resource.id}" => "dynamic"
      })

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["allow_hints-#{page_3.resource.id}"],
        "allow_hints-#{page_3.resource.id}" => "true"
      })

      view
      |> form(~s{form[for="bulk_apply_settings"]})
      |> render_submit(%{"assessment_id" => page_3.resource.id})

      view
      |> form(~s{form[phx-submit=confirm_bulk_apply]})
      |> render_submit(%{})

      assessments_by_resource_id =
        section.slug
        |> get_assessments([])
        |> Map.new(&{&1.resource_id, &1})

      for page <- [page_1, page_2, page_3, page_4] do
        assessment = assessments_by_resource_id[page.resource.id]

        assert assessment.batch_scoring == false
        assert assessment.replacement_strategy == :dynamic
        assert assessment.allow_hints == true
      end
    end

    test "bulk apply scoring mode skips learner-started assessments but not instructor-started assessments",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           page_2: page_2,
           page_3: page_3,
           page_4: page_4,
           student_1: student_1,
           student_2: student_2,
           instructor: instructor
         } do
      for page <- [page_1, page_2, page_4] do
        section.id
        |> Sections.get_section_resource(page.resource.id)
        |> put_section_resource_fields(%{
          batch_scoring: false,
          replacement_strategy: :none,
          allow_hints: false
        })
      end

      section.id
      |> Sections.get_section_resource(page_3.resource.id)
      |> put_section_resource_fields(%{
        batch_scoring: true,
        replacement_strategy: :dynamic,
        allow_hints: true
      })

      for {page, student} <- [{page_1, student_1}, {page_2, student_2}] do
        resource_access =
          insert(:resource_access,
            section: section,
            resource: page.resource,
            user: student
          )

        insert(:resource_attempt,
          resource_access: resource_access,
          revision: page
        )
      end

      instructor_resource_access =
        insert(:resource_access,
          section: section,
          resource: page_4.resource,
          user: instructor
        )

      insert(:resource_attempt,
        resource_access: instructor_resource_access,
        revision: page_4
      )

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      view
      |> form(~s{form[for="bulk_apply_settings"]})
      |> render_submit(%{"assessment_id" => page_3.resource.id})

      modal = "#confirm_bulk_apply_modal"
      assert has_element?(view, modal, "Scoring mode will not change on 2 exams")
      assert has_element?(view, modal, "It can't change once students have started an exam.")
      assert has_element?(view, "#{modal} details li", page_1.title)
      assert has_element?(view, "#{modal} details li", page_2.title)
      assert has_element?(view, modal, "All other selected settings will be applied.")

      view
      |> form(~s{form[phx-submit=confirm_bulk_apply]})
      |> render_submit(%{})

      assessments_by_resource_id =
        section.slug
        |> get_assessments([])
        |> Map.new(&{&1.resource_id, &1})

      assert assessments_by_resource_id[page_1.resource.id].batch_scoring == false
      assert assessments_by_resource_id[page_2.resource.id].batch_scoring == false
      assert assessments_by_resource_id[page_4.resource.id].batch_scoring == true

      for page <- [page_1, page_2, page_4] do
        assessment = assessments_by_resource_id[page.resource.id]

        assert assessment.replacement_strategy == :dynamic
        assert assessment.allow_hints == true
      end
    end

    test "bulk apply rechecks learner attempts before changing scoring mode", %{
      conn: conn,
      section: section,
      page_1: page_1,
      page_2: page_2,
      page_3: page_3,
      student_1: student_1
    } do
      section.id
      |> Sections.get_section_resource(page_1.resource.id)
      |> put_section_resource_fields(%{
        batch_scoring: false,
        replacement_strategy: :none,
        allow_hints: false
      })

      section.id
      |> Sections.get_section_resource(page_3.resource.id)
      |> put_section_resource_fields(%{
        batch_scoring: true,
        replacement_strategy: :dynamic,
        allow_hints: true
      })

      section.id
      |> Sections.get_section_resource(page_2.resource.id)
      |> put_section_resource_fields(%{batch_scoring: false})

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # Started with the table already on screen: the dialog must still report it
      insert(:resource_attempt,
        resource_access:
          insert(:resource_access, section: section, resource: page_2.resource, user: student_1),
        revision: page_2
      )

      view
      |> form(~s{form[for="bulk_apply_settings"]})
      |> render_submit(%{"assessment_id" => page_3.resource.id})

      modal = "#confirm_bulk_apply_modal"
      assert has_element?(view, modal, "Scoring mode will not change on 1 exam")
      assert has_element?(view, "#{modal} details li", page_2.title)

      # Started with the dialog open: the write must still leave it alone
      resource_access =
        insert(:resource_access,
          section: section,
          resource: page_1.resource,
          user: student_1
        )

      insert(:resource_attempt,
        resource_access: resource_access,
        revision: page_1
      )

      view
      |> form(~s{form[phx-submit=confirm_bulk_apply]})
      |> render_submit(%{})

      assessment =
        section.slug
        |> get_assessments([])
        |> Enum.find(&(&1.resource_id == page_1.resource.id))

      assert assessment.batch_scoring == false
      assert assessment.replacement_strategy == :dynamic
      assert assessment.allow_hints == true
    end

    test "bulk apply does not apply basic-page-only scoring settings to adaptive assessments",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           page_3: page_3
         } do
      page_1
      |> Ecto.Changeset.change(%{
        content: Map.put(page_1.content || %{}, "advancedDelivery", true)
      })
      |> Repo.update!()

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["batch_scoring-#{page_3.resource.id}"],
        "batch_scoring-#{page_3.resource.id}" => "false"
      })

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["replacement_strategy-#{page_3.resource.id}"],
        "replacement_strategy-#{page_3.resource.id}" => "dynamic"
      })

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["allow_hints-#{page_3.resource.id}"],
        "allow_hints-#{page_3.resource.id}" => "true"
      })

      view
      |> form(~s{form[for="bulk_apply_settings"]})
      |> render_submit(%{"assessment_id" => page_3.resource.id})

      view
      |> form(~s{form[phx-submit=confirm_bulk_apply]})
      |> render_submit(%{})

      adaptive_assessment =
        section.slug
        |> get_assessments([])
        |> Enum.find(&(&1.resource_id == page_1.resource.id))

      assert adaptive_assessment.batch_scoring == true
      assert adaptive_assessment.replacement_strategy == :none
      assert adaptive_assessment.allow_hints == true
    end

    test "cancelling the bulk apply modal hides the modal without changing any setting",
         %{
           conn: conn,
           section: section,
           page_3: page_3
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      [
        initial_assessment_1,
        initial_assessment_2,
        initial_assessment_3,
        initial_assessment_4
      ] = table_as_list_of_maps(view, :settings)

      # open bulk apply modal for page 3
      view
      |> form(~s{form[for="bulk_apply_settings"]})
      |> render_submit(%{"assessment_id" => page_3.resource.id})

      assert element(view, "#confirm_bulk_apply_modal")
             |> has_element?()

      # click the cancel button
      view
      |> element("button[id=cancel_bulk_apply_button]")
      |> render_click()

      refute element(view, "#confirm_bulk_apply_modal")
             |> has_element?()

      [
        final_assessment_1,
        final_assessment_2,
        final_assessment_3,
        final_assessment_4
      ] = table_as_list_of_maps(view, :settings)

      assert initial_assessment_1 == final_assessment_1
      assert initial_assessment_2 == final_assessment_2
      assert initial_assessment_3 == final_assessment_3
      assert initial_assessment_4 == final_assessment_4
    end

    test "bulk apply dropdown defaults to first assessment when no param is provided",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # Verify that the first assessment is selected by default
      assert view
             |> element(
               ~s{select[id="assessment_select"] option[selected][value="#{page_1.resource_id}"]}
             )
             |> has_element?()
    end

    test "changing the bulk apply dropdown updates the URL with the selected assessment id",
         %{
           conn: conn,
           section: section,
           page_2: page_2
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # Change the selection to page 2
      view
      |> element(~s{select[id="assessment_select"]})
      |> render_change(%{"assessment_id" => page_2.resource_id})

      # Verify the new selection is now shown in the dropdown (which means the URL param was updated)
      assert view
             |> element(
               ~s{select[id="assessment_select"] option[selected][value="#{page_2.resource_id}"]}
             )
             |> has_element?()
    end

    test "bulk apply selection persists after searching",
         %{
           conn: conn,
           section: section,
           page_3: page_3
         } do
      # Start with page_3 selected via URL param
      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(section.slug, "settings", "all", %{
            bulk_apply_selected_assessment_id: page_3.resource_id
          })
        )

      # Perform a search
      view
      |> form(~s{form[for="search"]})
      |> render_change(%{"assessment_name" => "Page"})

      # Verify the bulk_apply_selected_assessment_id is still selected in the dropdown
      assert view
             |> element(
               ~s{select[id="assessment_select"] option[selected][value="#{page_3.resource_id}"]}
             )
             |> has_element?()
    end

    test "bulk apply selection persists after pagination",
         %{
           conn: conn,
           section: section,
           page_2: page_2
         } do
      # Start with page_2 selected and limit to 2 assessments per page
      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(section.slug, "settings", "all", %{
            limit: 2,
            offset: 0,
            bulk_apply_selected_assessment_id: page_2.resource_id
          })
        )

      # Click on the next page button
      view
      |> element("button[phx-value-offset='2'][phx-value-limit='2']", "2")
      |> render_click()

      # Verify the bulk_apply_selected_assessment_id is still selected in the dropdown
      assert view
             |> element(
               ~s{select[id="assessment_select"] option[selected][value="#{page_2.resource_id}"]}
             )
             |> has_element?()
    end

    test "bulk apply selection persists after sorting",
         %{
           conn: conn,
           section: section,
           page_4: page_4
         } do
      # Start with page_4 selected
      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(section.slug, "settings", "all", %{
            bulk_apply_selected_assessment_id: page_4.resource_id
          })
        )

      # Sort by name
      view
      |> element("th[phx-value-sort_by=name]")
      |> render_click()

      # Verify the bulk_apply_selected_assessment_id is still selected in the dropdown
      assert view
             |> element(
               ~s{select[id="assessment_select"] option[selected][value="#{page_4.resource_id}"]}
             )
             |> has_element?()
    end

    test "bulk apply selection persists after confirm and redirect",
         %{
           conn: conn,
           section: section,
           page_2: page_2
         } do
      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(section.slug, "settings", "all", %{
            bulk_apply_selected_assessment_id: page_2.resource_id
          })
        )

      # Open and confirm bulk apply modal
      view
      |> form(~s{form[for="bulk_apply_settings"]})
      |> render_submit(%{"assessment_id" => page_2.resource_id})

      {:error, {:redirect, %{to: redirect_path}}} =
        view
        |> form(~s{form[phx-submit=confirm_bulk_apply]})
        |> render_submit(%{})

      # Verify the redirect URL includes the bulk_apply_selected_assessment_id parameter
      assert redirect_path =~ "bulk_apply_selected_assessment_id=#{page_2.resource_id}"
    end

    test "search input filters assessments by the provided text input",
         %{
           conn: conn,
           section: section
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      view
      |> form(~s{form[for="search"]})
      |> render_change(%{"assessment_name" => "Page 3"})

      assessments = table_as_list_of_maps(view, :settings)

      assert length(assessments) == 1
      assert hd(assessments).name == "Page 3"
    end

    test "can be sorted", %{conn: conn, section: section, page_3: page_3} do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      assessments =
        [initial_a1, initial_a2, initial_a3, initial_a4] = table_as_list_of_maps(view, :settings)

      # Default sort is by index descendent
      for {assessment, index} <- Enum.with_index(assessments, 1) do
        assert assessment.index == "#{index}"
        assert assessment.name == "Page #{index}"
      end

      view
      |> element("th[phx-value-sort_by=index]")
      |> render_click()

      [sorted_1, sorted_2, sorted_3, sorted_4] = table_as_list_of_maps(view, :settings)

      assert initial_a4 == sorted_1
      assert initial_a3 == sorted_2
      assert initial_a2 == sorted_3
      assert initial_a1 == sorted_4

      # change page 3 late_policy value to "disallow_late_start_and_late_submit" and then sort by that column
      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["late_policy-#{page_3.resource.id}"],
        "late_policy-#{page_3.resource.id}" => "disallow_late_start_and_late_submit"
      })

      view
      |> element("th[phx-value-sort_by=late_policy]")
      |> render_click()

      [sorted_1, sorted_2, sorted_3, sorted_4] = table_as_list_of_maps(view, :settings)

      assert initial_a3.name == sorted_1.name
      assert sorted_1.late_policy == "Disallow late start and late submit"
      assert sorted_2.late_policy == "Allow late start and late submit"
      assert sorted_3.late_policy == "Allow late start and late submit"
      assert sorted_4.late_policy == "Allow late start and late submit"
    end

    test "can be sorted by date", %{conn: conn, section: section} do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # Sort by available date
      view
      |> element("th[phx-value-sort_by=available_date]")
      |> render_click()

      [sorted_1, sorted_2, sorted_3, sorted_4] = table_as_list_of_maps(view, :settings)

      assert sorted_1.name == "Page 1"
      assert sorted_1.available_date == "Always available"

      assert sorted_2.name == "Page 3"
      assert sorted_2.available_date == "Always available"

      assert sorted_3.name == "Page 4"
      assert sorted_3.available_date == "December 18, 2024 8:00 PM UTC"

      assert sorted_4.name == "Page 2"
      assert sorted_4.available_date == "December 20, 2024 8:00 PM UTC"

      # Sort by due date
      view
      |> element("th[phx-value-sort_by=due_date]")
      |> render_click()

      [sorted_1, sorted_2, sorted_3, sorted_4] = table_as_list_of_maps(view, :settings)

      assert sorted_1.name == "Page 1"
      assert sorted_1.due_date == "No due date"

      assert sorted_2.name == "Page 3"
      assert sorted_2.due_date == "No due date"

      assert sorted_3.name == "Page 2"
      assert sorted_3.due_date == "December 22, 2024 8:00 PM UTC"

      assert sorted_4.name == "Page 4"
      assert sorted_4.due_date == "December 25, 2024 8:00 PM UTC"
    end

    test "can be paginated", %{
      conn: conn,
      section: section,
      page_1: page_1,
      page_2: page_2,
      page_3: page_3,
      page_4: page_4
    } do
      # set params to limit to 2 assessments per page
      params = %{
        limit: 2,
        offset: 0
      }

      {:ok, view, _html} =
        live(conn, live_view_overview_route(section.slug, "settings", "all", params))

      # assert that the first two assessments are shown
      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(1) > td > div",
               "#{page_1.title}"
             )

      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(2) > td > div",
               "#{page_2.title}"
             )

      refute has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr > td > div",
               "#{page_3.title}"
             )

      refute has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr > td > div",
               "#{page_4.title}"
             )

      # click on the next page button
      view
      |> element("button[phx-value-offset='2'][phx-value-limit='2']", "2")
      |> render_click()

      # assert that the next two assessments are shown
      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(1) > td > div",
               "#{page_3.title}"
             )

      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(2) > td > div",
               "#{page_4.title}"
             )

      refute has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr > td > div",
               "#{page_1.title}"
             )

      refute has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr > td > div",
               "#{page_2.title}"
             )
    end

    test "changing a value of a setting of the column used for sorting does not trigger the re-sorting",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           page_2: page_2,
           page_3: page_3,
           page_4: page_4
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # sort by late_policy
      view
      |> element("th[phx-value-sort_by=late_policy]")
      |> render_click()

      [sorted_1, sorted_2, sorted_3, sorted_4] = table_as_list_of_maps(view, :settings)

      # change the late_policy value of the second listed assessment
      second_listed_page =
        Enum.find([page_1, page_2, page_3, page_4], fn page ->
          page.title == sorted_2.name
        end)

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["late_policy-#{second_listed_page.resource.id}"],
        "late_policy-#{second_listed_page.resource.id}" => "disallow_late_start_and_late_submit"
      })

      [assessment_1, assessment_2, assessment_3, assessment_4] =
        table_as_list_of_maps(view, :settings)

      assert sorted_1 == assessment_1
      assert sorted_2.name == assessment_2.name
      assert assessment_2.late_policy == "Disallow late start and late submit"
      assert sorted_3 == assessment_3
      assert sorted_4 == assessment_4
    end

    test "if feedback_mode value is set to :scheduled a model is shown to set the scheduled date",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      page_1_assessment_settings =
        get_assessments(section.slug, [])
        |> Enum.find(fn assessment ->
          assessment.resource_id == page_1.resource.id
        end)

      assert page_1_assessment_settings.feedback_mode == :allow
      assert page_1_assessment_settings.feedback_scheduled_date == nil

      refute has_element?(view, "div[id=scheduled_modal]")

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["feedback_mode-#{page_1.resource.id}"],
        "feedback_mode-#{page_1.resource.id}" => "scheduled"
      })

      assert has_element?(view, "div[id=scheduled_modal]")
    end

    test "an error is shown if the scheduled modal is confirmed without providing a scheduled date",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      page_1_assessment_settings =
        get_assessments(section.slug, [])
        |> Enum.find(fn assessment ->
          assessment.resource_id == page_1.resource.id
        end)

      assert page_1_assessment_settings.feedback_mode == :allow
      assert page_1_assessment_settings.feedback_scheduled_date == nil

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["feedback_mode-#{page_1.resource.id}"],
        "feedback_mode-#{page_1.resource.id}" => "scheduled"
      })

      view
      |> form(~s{form[phx-submit=submit_scheduled_date]})
      |> render_submit()

      assert has_element?(
               view,
               ~s{form[phx-submit=submit_scheduled_date] span},
               "can't be blank"
             )
    end

    test "a scheduled date is set when the modal is confirmed and updated in the UI",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      page_1_assessment_settings =
        get_assessments(section.slug, [])
        |> Enum.find(fn assessment ->
          assessment.resource_id == page_1.resource.id
        end)

      assert page_1_assessment_settings.feedback_mode == :allow
      assert page_1_assessment_settings.feedback_scheduled_date == nil

      [form_id] =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{form[for="settings_table"]})
        |> Floki.attribute("id")

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["feedback_mode-#{page_1.resource.id}"],
        "feedback_mode-#{page_1.resource.id}" => "scheduled"
      })

      view
      |> form(~s{form[phx-submit=submit_scheduled_date]})
      |> render_submit(%{
        "section_resource" => %{
          "feedback_scheduled_date" => "2023-05-29T21:50"
        }
      })

      [updated_form_id] =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{form[for="settings_table"]})
        |> Floki.attribute("id")

      page_1_assessment_settings =
        get_assessments(section.slug, [])
        |> Enum.find(fn assessment ->
          assessment.resource_id == page_1.resource.id
        end)

      [ass_1, _ass_2, _ass_3, _ass_4] = table_as_list_of_maps(view, :settings)

      assert ass_1.feedback_mode == "Scheduled"
      assert page_1_assessment_settings.feedback_mode == :scheduled

      assert page_1_assessment_settings.feedback_scheduled_date ==
               ~U[2023-05-29 21:50:00Z]

      # we update the form id to guarantee the selected value in the dropdown gets updated in the UI
      assert updated_form_id != form_id
    end

    test "a scheduled date that cannot be recorded closes the modal and keeps the saved mode",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["feedback_mode-#{page_1.resource.id}"],
        "feedback_mode-#{page_1.resource.id}" => "scheduled"
      })

      reject_audit_inserts()

      ExUnit.CaptureLog.capture_log(fn ->
        view
        |> form(~s{form[phx-submit=submit_scheduled_date]})
        |> render_submit(%{
          "section_resource" => %{"feedback_scheduled_date" => "2023-05-29T21:50"}
        })
      end)

      refute has_element?(view, ~s{form[phx-submit=submit_scheduled_date]})

      page_1_assessment_settings =
        get_assessments(section.slug, [])
        |> Enum.find(&(&1.resource_id == page_1.resource.id))

      assert page_1_assessment_settings.feedback_mode == :allow
    end

    test "feedback_mode value is not set to :scheduled when the modal is cancelled and the modal closes",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      page_1_assessment_settings =
        get_assessments(section.slug, [])
        |> Enum.find(fn assessment ->
          assessment.resource_id == page_1.resource.id
        end)

      assert page_1_assessment_settings.feedback_mode == :allow
      assert page_1_assessment_settings.feedback_scheduled_date == nil

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["feedback_mode-#{page_1.resource.id}"],
        "feedback_mode-#{page_1.resource.id}" => "scheduled"
      })

      assert has_element?(view, "div[id=scheduled_modal]")

      view
      |> element(~s{button[id=scheduled_cancel_button]})
      |> render_click()

      refute has_element?(view, "div[id=scheduled_modal]")

      page_1_assessment_settings =
        get_assessments(section.slug, [])
        |> Enum.find(fn assessment ->
          assessment.resource_id == page_1.resource.id
        end)

      assert page_1_assessment_settings.feedback_mode == :allow
      assert page_1_assessment_settings.feedback_scheduled_date == nil
    end

    test "available date can be changed by clicking the available date in the table",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # LiveViewTest doesn't support testing two or more JS.push chained so I need to trigger two events separatedly
      view
      |> with_target("#settings_table")
      |> render_click("edit_date", %{assessment_id: "#{page_1.resource_id}"})

      view
      |> with_target("#assessment_available_date_modal")
      |> render_click("open", %{})

      assert has_element?(view, "h5", "Page 1 available date")

      assert has_element?(
               view,
               "label",
               "Please pick an available date for the selected assessment"
             )

      new_date = ~U[2023-10-10 16:00:00Z]

      view
      |> element("#assessment-available-date-form")
      |> render_submit(%{start_date: new_date})

      assert has_element?(view, "button", "October 10, 2023")
    end

    test "preserves distance when setting available date after due date",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      Sections.get_section_resource(section.id, page_1.resource.id)
      |> put_section_resource_fields(%{
        start_date: ~U[2023-10-10 16:00:00Z],
        end_date: ~U[2023-10-11 17:00:00Z],
        scheduling_type: :due_by
      })

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # LiveViewTest doesn't support testing two or more JS.push chained so I need to trigger two events separatedly
      view
      |> with_target("#settings_table")
      |> render_click("edit_date", %{assessment_id: "#{page_1.resource_id}"})

      view
      |> with_target("#assessment_available_date_modal")
      |> render_click("open", %{})

      assert has_element?(view, "h5", "Page 1 available date")

      assert has_element?(
               view,
               "label",
               "Please pick an available date for the selected assessment"
             )

      new_date = ~U[2023-10-14 17:00:00Z]

      view
      |> element("#assessment-available-date-form")
      |> render_submit(%{start_date: new_date})

      # due date should be moved to 1 day after the new available date
      assert has_element?(view, "button", "October 15, 2023 6:00 PM")
    end

    test "limits datetime selection when setting available date for the first time and the due date is already set",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      end_date = ~U[2023-10-11 17:00:00Z]

      Sections.get_section_resource(section.id, page_1.resource.id)
      |> put_section_resource_fields(%{
        start_date: nil,
        end_date: end_date,
        scheduling_type: :due_by
      })

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # LiveViewTest doesn't support testing two or more JS.push chained so I need to trigger two events separatedly
      view
      |> with_target("#settings_table")
      |> render_click("edit_date", %{assessment_id: "#{page_1.resource_id}"})

      view
      |> with_target("#assessment_available_date_modal")
      |> render_click("open", %{})

      assert has_element?(view, "h5", "Page 1 available date")

      assert has_element?(
               view,
               "label",
               "Please pick an available date for the selected assessment"
             )

      # it only allows start dates up to one day before the end date for this scenario
      view
      |> element("#start_date_input[max]")
      |> render() =~ "max=\"2023-10-10T17:00\""
    end

    test "available date renders 'Always available' if it is not set",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           page_2: page_2
         } do
      Sections.get_section_resource(section.id, page_1.resource.id)
      |> put_section_resource_fields(%{
        start_date: ~U[2023-10-10 16:00:00Z]
      })

      Sections.get_section_resource(section.id, page_2.resource.id)
      |> put_section_resource_fields(%{
        start_date: nil
      })

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      [assessment_1, assessment_2, _assessment_3, _assessment_4] =
        table_as_list_of_maps(view, :settings)

      assert assessment_1.available_date =~ "October 10, 2023"
      assert assessment_2.available_date =~ "Always available"
    end

    test "due date can be changed by clicking the due date in the table",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # LiveViewTest doesn't support testing two or more JS.push chained so I need to trigger two events separatedly
      view
      |> with_target("#settings_table")
      |> render_click("edit_date", %{assessment_id: "#{page_1.resource_id}"})

      view
      |> with_target("#assessment_due_date_modal")
      |> render_click("open", %{})

      assert has_element?(view, "h5", "Page 1 due date")

      assert has_element?(
               view,
               "label",
               "Please pick a due date for the selected assessment"
             )

      new_date = ~U[2023-10-10 16:00:00Z]

      view
      |> element("#assessment-due-date-form")
      |> render_submit(%{end_date: new_date})

      assert has_element?(view, "button", "October 10, 2023")
    end

    test "preserves distance when setting due date before available date",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      Sections.get_section_resource(section.id, page_1.resource.id)
      |> put_section_resource_fields(%{
        start_date: ~U[2023-10-10 16:00:00Z],
        end_date: ~U[2023-10-11 17:00:00Z],
        scheduling_type: :due_by
      })

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # LiveViewTest doesn't support testing two or more JS.push chained so I need to trigger two events separatedly
      view
      |> with_target("#settings_table")
      |> render_click("edit_date", %{assessment_id: "#{page_1.resource_id}"})

      view
      |> with_target("#assessment_due_date_modal")
      |> render_click("open", %{})

      assert has_element?(view, "h5", "Page 1 due date")

      assert has_element?(
               view,
               "label",
               "Please pick a due date for the selected assessment"
             )

      new_date = ~U[2023-10-08 12:00:00Z]

      view
      |> element("#assessment-due-date-form")
      |> render_submit(%{end_date: new_date})

      # available date should be moved to 1 day before the new due date
      assert has_element?(view, "button", "October 7, 2023 11:00 AM")
    end

    test "limits datetime selection when setting due date for the first time and the available date is already set",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      start_date = ~U[2023-10-11 17:00:00Z]

      Sections.get_section_resource(section.id, page_1.resource.id)
      |> put_section_resource_fields(%{
        start_date: start_date,
        end_date: nil,
        scheduling_type: :due_by
      })

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # LiveViewTest doesn't support testing two or more JS.push chained so I need to trigger two events separatedly
      view
      |> with_target("#settings_table")
      |> render_click("edit_date", %{assessment_id: "#{page_1.resource_id}"})

      view
      |> with_target("#assessment_due_date_modal")
      |> render_click("open", %{})

      assert has_element?(view, "h5", "Page 1 due date")

      assert has_element?(
               view,
               "label",
               "Please pick a due date for the selected assessment"
             )

      # it only allows end dates one day after from the start date for this scenario
      view
      |> element("#end_date_input[min]")
      |> render() =~ "min=\"2023-10-12T17:00\""
    end

    test "due date renders 'No due date' if scheduling type != due_by, and renders the date if scheduling type = due_by",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           page_2: page_2
         } do
      Sections.get_section_resource(section.id, page_1.resource.id)
      |> put_section_resource_fields(%{
        end_date: ~U[2023-10-10 16:00:00Z],
        scheduling_type: :due_by
      })

      Sections.get_section_resource(section.id, page_2.resource.id)
      |> put_section_resource_fields(%{
        end_date: ~U[2023-10-10 16:00:00Z],
        scheduling_type: :read_by
      })

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      [assessment_1, assessment_2, _assessment_3, _assessment_4] =
        table_as_list_of_maps(view, :settings)

      assert assessment_1.due_date =~ "October 10, 2023"
      assert assessment_2.due_date =~ "No due date"
    end

    test "a debounced grace period edit cannot replace a pending time limit extension",
         %{conn: conn, section: section, page_1: page, student_1: student} do
      resource = Sections.get_section_resource(section.id, page.resource_id)

      {:ok, _} =
        put_section_resource_fields(resource, %{
          time_limit: 30,
          grace_period: 5,
          late_submit: :disallow,
          end_date: nil
        })

      access = insert(:resource_access, section: section, resource: page.resource, user: student)
      insert(:resource_attempt, resource_access: access, revision: page, lifecycle_state: :active)

      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))
      limit = "time_limit-#{page.resource_id}"
      grace = "grace_period-#{page.resource_id}"
      selector = ~s{form[for="settings_table"]}

      view |> form(selector) |> render_change(%{"_target" => [limit], limit => "45"})
      assert has_element?(view, "#confirm_extension_modal")

      view
      |> form(selector)
      |> render_change(%{"_target" => [grace], limit => "45", grace => "10"})

      view |> element("#confirm_extension_modal button", "Confirm") |> render_click()

      updated = Repo.reload!(resource)
      assert {updated.time_limit, updated.grace_period} == {45, 5}
      assert has_element?(view, ~s{input[name="#{grace}"][value="5"]})
    end

    test "only extending open attempts requires confirmation and cancellation leaves jobs alone",
         %{
           conn: conn,
           section: section,
           page_1: page,
           student_1: student,
           student_2: second_student
         } do
      resource = Sections.get_section_resource(section.id, page.resource_id)

      {:ok, _} =
        put_section_resource_fields(resource, %{
          time_limit: 25,
          late_submit: :disallow,
          end_date: nil
        })

      access = insert(:resource_access, section: section, resource: page.resource, user: student)

      attempt =
        insert(:resource_attempt,
          resource_access: access,
          revision: page,
          lifecycle_state: :active
        )

      {:ok, job_id} =
        Oli.Delivery.Attempts.AutoSubmit.Worker.maybe_schedule_auto_submit(
          Settings.get_combined_settings(attempt),
          section.slug,
          attempt,
          "session"
        )

      Repo.update!(Ecto.Changeset.change(attempt, auto_submit_job_id: job_id))

      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))
      key = "time_limit-#{page.resource_id}"

      change_limit = fn minutes ->
        view
        |> form(~s{form[for="settings_table"]})
        |> render_change(%{"_target" => [key], key => minutes})
      end

      change_limit.("45")

      assert has_element?(
               view,
               "#confirm_extension_modal",
               "This change will extend the time for 1 student currently taking this exam. Continue?"
             )

      assert has_element?(
               view,
               "#confirm_extension_modal-container[phx-hook='Phoenix.FocusWrap'] #confirm_extension_modal-confirm"
             )

      view |> element("#confirm_extension_modal button", "Cancel") |> render_click()
      refute has_element?(view, "#confirm_extension_modal")

      change_limit.("45")

      view
      |> element("#confirm_extension_modal-container")
      |> render_keydown(%{"key" => "Escape"})

      refute has_element?(view, "#confirm_extension_modal")
      assert Repo.reload!(resource).time_limit == 25
      assert Repo.reload!(attempt).auto_submit_job_id == job_id
      assert Repo.get!(Oban.Job, job_id).state == "scheduled"

      second_access =
        insert(:resource_access, section: section, resource: page.resource, user: second_student)

      insert(:resource_attempt,
        resource_access: second_access,
        revision: page,
        lifecycle_state: :active
      )

      change_limit.("45")

      assert has_element?(
               view,
               "#confirm_extension_modal",
               "This change will extend the time for 2 students currently taking this exam. Continue?"
             )

      view |> element("#confirm_extension_modal button", "Confirm") |> render_click()
      refute has_element?(view, "#confirm_extension_modal")
      assert Repo.reload!(resource).time_limit == 45
      assert Repo.get!(Oban.Job, job_id).state == "cancelled"
      assert Repo.get!(Oban.Job, Repo.reload!(attempt).auto_submit_job_id).state == "scheduled"
      assert render(view) =~ "Extended time for 2 students."
    end

    test "confirming a due date extension reports only attempts still open at save time",
         %{conn: conn, section: section, page_1: page, student_1: student} do
      resource = Sections.get_section_resource(section.id, page.resource_id)
      due = ~U[2030-10-10 16:00:00Z]

      {:ok, _} =
        put_section_resource_fields(resource, %{
          time_limit: 0,
          late_submit: :disallow,
          scheduling_type: :due_by,
          end_date: due
        })

      access = insert(:resource_access, section: section, resource: page.resource, user: student)

      attempt =
        insert(:resource_attempt,
          resource_access: access,
          revision: page,
          lifecycle_state: :active
        )

      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      view
      |> with_target("#settings_table")
      |> render_click("edit_date", %{assessment_id: to_string(page.resource_id)})

      view |> with_target("#assessment_due_date_modal") |> render_click("open", %{})

      view
      |> element("#assessment-due-date-form")
      |> render_submit(%{end_date: ~U[2030-10-11 16:00:00Z]})

      assert has_element?(view, "#confirm_extension_modal", "1 student")
      assert Repo.reload!(resource).end_date == due
      assert audit_events(:assessment_settings_changed, section_id: section.id) == []

      attempt |> Ecto.Changeset.change(lifecycle_state: :submitted) |> Repo.update!()
      view |> element("#confirm_extension_modal button", "Confirm") |> render_click()
      assert DateTime.after?(Repo.reload!(resource).end_date, due)
      assert render(view) =~ "Extended time for 0 students."
    end

    test "saving a prefilled suggested date as a due date audits only the type change and its impact",
         %{
           conn: conn,
           section: section,
           page_1: page,
           student_1: student,
           instructor: instructor
         } do
      # The Scheduler can set a suggested date without imposing a cutoff.
      date = ~U[2030-10-10 16:00:00Z]
      resource = Sections.get_section_resource(section.id, page.resource_id)

      {:ok, _} =
        put_section_resource_fields(resource, %{
          scheduling_type: :read_by,
          end_date: date,
          late_submit: :allow,
          time_limit: 0
        })

      access = insert(:resource_access, section: section, resource: page.resource, user: student)
      insert(:resource_attempt, resource_access: access, revision: page)

      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))
      [row | _] = table_as_list_of_maps(view, :settings)
      assert row.due_date == "No due date"

      view
      |> with_target("#settings_table")
      |> render_click("edit_date", %{assessment_id: to_string(page.resource_id)})

      view |> with_target("#assessment_due_date_modal") |> render_click("open", %{})
      assert has_element?(view, "#end_date_input[value^='2030-10-10']")
      view |> form("#assessment-due-date-form") |> render_submit()

      updated = Repo.reload!(resource)
      assert updated.end_date == date
      assert updated.scheduling_type == :due_by

      event =
        assert_audited(:assessment_settings_changed,
          section_id: section.id,
          resource_id: page.resource_id,
          actor: instructor,
          source: :ui
        )

      assert event.changes == %{
               "scheduling_type" => %{
                 "operation" => "set",
                 "before" => "read_by",
                 "after" => "due_by"
               }
             }

      assert event.details == %{
               "in_progress_attempts" => %{"extended" => 0, "shortened" => 0, "unchanged" => 1}
             }
    end

    test "changing an assessment setting persists that action in the database", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1
    } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      assert audit_events(:assessment_settings_changed, section_id: section.id) == []

      ## Changes the late_submit setting to disallow
      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["late_submit-#{page_1.resource.id}"],
        "late_submit-#{page_1.resource.id}" => "disallow"
      })

      event =
        assert_audited(:assessment_settings_changed,
          section_id: section.id,
          resource_id: page_1.resource.id,
          actor: user,
          source: :ui
        )

      assert event.changes["late_submit"]["after"] == "disallow"

      ## Changes the late_submit setting back to allow
      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["late_submit-#{page_1.resource.id}"],
        "late_submit-#{page_1.resource.id}" => "allow"
      })

      assert [_disallow, allow] =
               audit_events(:assessment_settings_changed, resource_id: page_1.resource.id)

      assert allow.changes["late_submit"] == %{
               "operation" => "set",
               "before" => "disallow",
               "after" => "allow"
             }
    end

    test "bulk apply settings persist all changes in the database", ctx do
      %{
        conn: conn,
        user: user,
        section: section,
        page_1: page_1,
        page_2: page_2,
        page_3: page_3,
        page_4: page_4
      } = ctx

      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      assert audit_events(:assessment_settings_changed, section_id: section.id) == []

      # we change page 3 password setting to "asdf"
      set_password(view, page_3.resource_id, "asdf")

      change_for_page_3 =
        assert_audited(:assessment_settings_changed, resource_id: page_3.resource.id)

      # The password is recorded only as a redaction marker
      assert change_for_page_3.changes == %{"password" => Oli.Auditing.Changes.secret_record()}

      # and bulk apply that change to all other assessments
      view
      |> form(~s{form[for="bulk_apply_settings"]})
      |> render_submit(%{"assessment_id" => page_3.resource.id})

      view
      |> form(~s{form[phx-submit=confirm_bulk_apply]})
      |> render_submit(%{})

      # One event per assessment that changed, each recording the copied password as redacted
      for page <- [page_1, page_2, page_4] do
        event =
          assert_audited(:assessment_settings_changed,
            resource_id: page.resource.id,
            actor: user,
            source: :ui
          )

        assert event.changes["password"] == Oli.Auditing.Changes.secret_record()
      end

      assert length(audit_events(:assessment_settings_changed, section_id: section.id)) == 4
    end

    test "bulk apply dropdown displays assessments sorted by numbering_index", %{
      conn: conn,
      section: section,
      page_1: page_1,
      page_2: page_2,
      page_3: page_3,
      page_4: page_4
    } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      # Get the bulk apply dropdown options
      html = render(view)

      # Extract option text from the select dropdown
      options =
        html
        |> Floki.parse_document!()
        |> Floki.find("form[for=\"bulk_apply_settings\"] select option")
        |> Enum.map(&Floki.text/1)
        |> Enum.map(&String.trim/1)

      # Verify that assessments appear in curriculum order (by numbering_index)
      # The first option should be "Select an assessment" placeholder (or empty)
      assert length(options) >= 4

      # Find the indices of each page title in the options
      page_1_index = Enum.find_index(options, &String.contains?(&1, page_1.title))
      page_2_index = Enum.find_index(options, &String.contains?(&1, page_2.title))
      page_3_index = Enum.find_index(options, &String.contains?(&1, page_3.title))
      page_4_index = Enum.find_index(options, &String.contains?(&1, page_4.title))

      # Verify all pages are present
      assert not is_nil(page_1_index)
      assert not is_nil(page_2_index)
      assert not is_nil(page_3_index)
      assert not is_nil(page_4_index)

      # Verify pages are in numbering_index order (curriculum order)
      assert page_1_index < page_2_index
      assert page_2_index < page_3_index
      assert page_3_index < page_4_index
    end

    test "can change allow hints setting", %{
      conn: conn,
      section: section,
      page_1: page_1
    } do
      {:ok, view, _html} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      assert audit_events(:assessment_settings_changed, section_id: section.id) == []

      ## Changes the allow_hints setting to allow
      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["allow_hints-#{page_1.resource.id}"],
        "allow_hints-#{page_1.resource.id}" => true
      })

      ## Changes the allow_hints setting back to disallow
      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{
        "_target" => ["allow_hints-#{page_1.resource.id}"],
        "allow_hints-#{page_1.resource.id}" => false
      })

      assert [allowed, disallowed] =
               audit_events(:assessment_settings_changed, resource_id: page_1.resource.id)

      assert allowed.changes["allow_hints"]["after"] == true
      assert disallowed.changes["allow_hints"]["after"] == false
    end
  end

  describe "extend time for students taking an exam" do
    setup [:user_conn, :create_project]

    setup %{section: section, page_1: page, student_1: student} do
      resource = Sections.get_section_resource(section.id, page.resource_id)

      {:ok, _} =
        put_section_resource_fields(resource, %{
          time_limit: 30,
          grace_period: 0,
          late_submit: :disallow,
          end_date: nil
        })

      access = insert(:resource_access, section: section, resource: page.resource, user: student)

      attempt =
        insert(:resource_attempt,
          resource_access: access,
          revision: page,
          lifecycle_state: :active
        )

      %{attempt: attempt}
    end

    for {limit, shown, hidden} <- [
          {10, "Time settings will not change on 1 exam", "Will get more time"},
          {60, "Will get more time", "will not change"}
        ] do
      test "the bulk apply dialog previews a #{limit} minute limit", %{
        conn: conn,
        section: section,
        page_2: base,
        student_1: student
      } do
        {:ok, _} =
          put_section_resource_fields(
            Sections.get_section_resource(section.id, base.resource_id),
            %{time_limit: unquote(limit), late_submit: :disallow}
          )

        {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

        view
        |> with_target("#settings_table")
        |> render_click("bulk_apply", %{"assessment_id" => to_string(base.resource_id)})

        modal = "#confirm_bulk_apply_modal"
        assert has_element?(view, modal, unquote(shown))
        refute has_element?(view, modal, unquote(hidden))
        assert has_element?(view, "#{modal} details li", Utils.name(student))

        case unquote(limit) do
          10 ->
            assert has_element?(
                     view,
                     modal,
                     "You can't take time away from students while they are taking an exam."
                   )

            assert has_element?(view, modal, "Would be cut off earlier")

            assert has_element?(
                     view,
                     modal,
                     "Time limit, grace period and late submission stay as they are."
                   )

            assert has_element?(view, modal, "All other selected settings will be applied.")

          60 ->
            assert has_element?(
                     view,
                     modal,
                     "1 student taking an exam right now will get more time as soon as you apply."
                   )

            refute has_element?(view, modal, "All other selected settings will be applied.")
        end
      end
    end

    test "bulk apply reports the exams that keep their time settings", %{
      conn: conn,
      section: section,
      page_1: page,
      page_2: base
    } do
      {:ok, _} =
        put_section_resource_fields(
          Sections.get_section_resource(section.id, base.resource_id),
          %{
            time_limit: 10,
            late_submit: :disallow
          }
        )

      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      view
      |> with_target("#settings_table")
      |> render_click("bulk_apply", %{"assessment_id" => to_string(base.resource_id)})

      view |> with_target("#settings_table") |> render_click("confirm_bulk_apply", %{})

      {_path, flash} = assert_redirect(view)

      assert flash["info"] ==
               "Settings applied. Time settings were not changed for 1 exam that students are taking."

      assert Sections.get_section_resource(section.id, page.resource_id).time_limit == 30
    end

    test "a change that takes time away is not saved and says who is taking the exam", %{
      conn: conn,
      section: section,
      page_1: page,
      student_1: student
    } do
      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))
      key = "time_limit-#{page.resource_id}"

      view
      |> form(~s{form[for="settings_table"]})
      |> render_change(%{"_target" => [key], key => "20"})

      modal = "#time_reduction_modal"
      assert has_element?(view, modal, "This change was not saved")
      assert has_element?(view, modal, "Time settings cannot change on this exam")

      assert has_element?(
               view,
               modal,
               "You can't take time away from students while they are taking an exam."
             )

      assert has_element?(view, "#{modal} details summary", "Show details")
      assert has_element?(view, "#{modal} details", "Would be cut off earlier")
      assert has_element?(view, "#{modal} details li", Utils.name(student))
      assert has_element?(view, ~s{input[name="#{key}"][value="30"]})
      assert Sections.get_section_resource(section.id, page.resource_id).time_limit == 30

      view |> element("#{modal}-close") |> render_click()
      refute has_element?(view, modal)
    end

    test "an exception edit that takes time away is not saved", %{
      conn: conn,
      section: section,
      page_1: page,
      student_1: student
    } do
      # A due date only cuts students off on a "due by" assessment
      section.id
      |> Sections.get_section_resource(page.resource_id)
      |> put_section_resource_fields(%{scheduling_type: :due_by})

      set_student_exception(section, page.resource, student, %{time_limit: 60})

      {:ok, view, _} =
        live(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", page.resource_id)
        )

      key = "time_limit-#{student.id}"

      view
      |> form(~s{form[for="student_exceptions_table"]})
      |> render_change(%{"_target" => [key], key => "20"})

      assert has_element?(view, "#time_reduction_modal", "This exception was not saved")
      assert has_element?(view, "#time_reduction_modal details li", Utils.name(student))
      assert has_element?(view, ~s{input[name="#{key}"][value="60"]})
      assert_focus_returns_to(view, "#student_exceptions_table [name='#{key}']")

      view |> element("#time_reduction_modal-close") |> render_click()
      view |> element(~s{button[data-setting="end_date-#{student.id}"]}) |> render_click()

      # Far enough back to be earlier than the attempt's cutoff in any time zone
      earlier =
        DateTime.utc_now() |> DateTime.add(-2, :day) |> Calendar.strftime("%Y-%m-%dT%H:%M")

      view |> form("#student-due-date-form") |> render_submit(%{"end_date" => earlier})

      assert has_element?(view, "#time_reduction_modal", "This exception was not saved")

      assert_focus_returns_to(
        view,
        "#student_exceptions_table button[data-setting='end_date-#{student.id}']"
      )
    end

    test "an exception whose removal takes time away is not removed", %{
      conn: conn,
      section: section,
      page_1: page,
      student_1: student
    } do
      set_student_exception(section, page.resource, student, %{time_limit: 60})

      {:ok, view, _} =
        live(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", page.resource_id)
        )

      view
      |> form(~s{form[for="student_exceptions_table"]})
      |> render_change(%{
        "_target" => ["checkbox-#{student.id}"],
        "checkbox-#{student.id}" => "on"
      })

      view |> element(~s{button[phx-click=show_modal]}, "Remove Selected") |> render_click()
      view |> form(~s{form[phx-submit=remove_student_exceptions]}) |> render_submit()

      assert has_element?(view, "#time_reduction_modal", "This exception was not removed")
      assert_focus_returns_to(view, "#remove_selected_exceptions_button")
      assert [_] = table_as_list_of_maps(view, :student_exceptions)
    end

    # Refusing redraws the table, so closing the dialog has to find the control again
    defp assert_focus_returns_to(view, selector) do
      [command] =
        view
        |> render()
        |> Floki.parse_document!()
        |> Floki.attribute("#time_reduction_focus_return", "phx-remove")

      assert command =~ ~s("#{selector}")
    end

    test "shows the count only on exams with students taking them", %{
      conn: conn,
      section: section,
      page_1: page,
      page_2: other
    } do
      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      assert has_element?(view, "#in_progress_#{page.resource_id}", "1 in progress")
      assert has_element?(view, "#in_progress_#{page.resource_id} button", "Extend time")
      refute has_element?(view, "#in_progress_#{other.resource_id}")
    end

    test "adds the confirmed minutes to the students taking the exam", %{
      conn: conn,
      section: section,
      page_1: page,
      attempt: attempt
    } do
      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))

      view |> element("#in_progress_#{page.resource_id} button", "Extend time") |> render_click()

      assert has_element?(
               view,
               "#extend_time_modal",
               "Add minutes to the 1 student currently taking this exam."
             )

      assert has_element?(view, ~s{#extend_time_form input[name="minutes"][value="15"]})

      view |> form("#extend_time_form", %{"minutes" => "20"}) |> render_submit()

      refute has_element?(view, "#extend_time_modal")
      assert render(view) =~ "Added 20 minutes for 1 student."
      assert Repo.reload!(attempt).extended_minutes == 20

      assert [_event] =
               audit_events(:in_progress_time_extended, resource_id: page.resource_id)
    end

    test "rejects minutes outside 1 to 1440 and keeps the dialog open", %{
      conn: conn,
      section: section,
      page_1: page,
      attempt: attempt
    } do
      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))
      view |> element("#in_progress_#{page.resource_id} button", "Extend time") |> render_click()

      view |> form("#extend_time_form", %{"minutes" => "0"}) |> render_submit()

      assert has_element?(
               view,
               "#extend_time_modal",
               "Enter a whole number of minutes from 1 to 1440."
             )

      assert Repo.reload!(attempt).extended_minutes == 0
    end

    test "refuses a user who stopped being an instructor while the page was open", %{
      conn: conn,
      section: section,
      user: user,
      page_1: page,
      attempt: attempt
    } do
      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))
      view |> element("#in_progress_#{page.resource_id} button", "Extend time") |> render_click()
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])

      view |> form("#extend_time_form", %{"minutes" => "20"}) |> render_submit()

      assert render(view) =~ "You no longer have permission to extend time in this section."
      assert Repo.reload!(attempt).extended_minutes == 0
      assert audit_events(:in_progress_time_extended, resource_id: page.resource_id) == []
    end

    test "reports when nobody is taking the exam anymore at confirm time", %{
      conn: conn,
      section: section,
      page_1: page,
      attempt: attempt
    } do
      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))
      view |> element("#in_progress_#{page.resource_id} button", "Extend time") |> render_click()
      Repo.update!(Ecto.Changeset.change(attempt, lifecycle_state: :evaluated))

      view |> form("#extend_time_form", %{"minutes" => "20"}) |> render_submit()

      assert render(view) =~ "No students are taking this exam now; nothing was changed."
      link = "#assessment_link_#{page.resource_id}"
      assert_push_event(view, "js-exec", %{to: ^link, attr: "data-focus"})
      refute has_element?(view, "#in_progress_#{page.resource_id}")
      assert audit_events(:in_progress_time_extended, resource_id: page.resource_id) == []
    end

    test "shows the extra time already added, in the row and in the dialog", %{
      conn: conn,
      section: section,
      page_1: page
    } do
      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))
      row = "#in_progress_#{page.resource_id}"
      refute has_element?(view, row, "min added")

      view |> element("#{row} button", "Extend time") |> render_click()
      refute has_element?(view, "#extend_time_modal", "Extra time already added")
      view |> form("#extend_time_form", %{"minutes" => "20"}) |> render_submit()

      assert has_element?(view, row, "up to +20 min added")

      view |> element("#{row} button", "Extend time") |> render_click()

      assert has_element?(
               view,
               "#extend_time_modal",
               "Extra time already added: up to 20 minutes."
             )
    end

    test "explains how extra time works in the row tooltip and in the dialog", %{
      conn: conn,
      section: section,
      page_1: page
    } do
      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))
      row = "#in_progress_#{page.resource_id}"

      assert has_element?(view, "#{row} button[aria-label^='About extra time for']")
      assert has_element?(view, "#{row} [role=tooltip]", "can't be undone")
      assert has_element?(view, "#{row} button[aria-label^='Extend time for']")

      view |> element("#{row} button", "Extend time") |> render_click()

      for text <- [
            "added to each student's deadline, even past the due date",
            "Extensions add up and can't be undone",
            "Students who start later, or already submitted, are not affected"
          ] do
        assert render(element(view, "#extend_time_modal"))
               |> Floki.parse_fragment!()
               |> Floki.text() =~
                 text
      end
    end

    test "the dialog can be closed with its X button", %{
      conn: conn,
      section: section,
      page_1: page,
      attempt: attempt
    } do
      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))
      view |> element("#in_progress_#{page.resource_id} button", "Extend time") |> render_click()

      view |> element("#extend_time_modal button[aria-label=close]") |> render_click()

      refute has_element?(view, "#extend_time_modal")
      assert Repo.reload!(attempt).extended_minutes == 0
    end

    test "cancel closes the dialog without changes", %{
      conn: conn,
      section: section,
      page_1: page,
      attempt: attempt
    } do
      {:ok, view, _} = live(conn, live_view_overview_route(section.slug, "settings", "all"))
      view |> element("#in_progress_#{page.resource_id} button", "Extend time") |> render_click()

      view |> element("#extend_time_modal button", "Cancel") |> render_click()

      refute has_element?(view, "#extend_time_modal")
      assert Repo.reload!(attempt).extended_minutes == 0
    end
  end

  describe "student exceptions tab" do
    setup [:user_conn, :create_project]

    test "user can filter by assessment",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           page_2: page_2,
           page_3: page_3,
           student_1: student_1,
           student_2: student_2
         } do
      set_student_exception(section, page_1.resource, student_1)
      set_student_exception(section, page_1.resource, student_2)
      set_student_exception(section, page_2.resource, student_1)

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", "all")
        )

      # select assessment 1
      view
      |> form(~s{form[id=assessment_select]})
      |> render_change(%{"assessment_id" => page_1.resource.id})

      assert [se_1, se_2] = table_as_list_of_maps(view, :student_exceptions)
      assert se_1.student =~ Utils.name_and_email(student_1)
      assert se_2.student =~ Utils.name_and_email(student_2)
      refute render(view) =~ "None exist"

      # select assessment 2
      view
      |> form(~s{form[id=assessment_select]})
      |> render_change(%{"assessment_id" => page_2.resource.id})

      assert [se_1] = table_as_list_of_maps(view, :student_exceptions)
      assert se_1.student =~ Utils.name_and_email(student_1)
      refute render(view) =~ "None exist"

      # select assessment 3
      view
      |> form(~s{form[id=assessment_select]})
      |> render_change(%{"assessment_id" => page_3.resource.id})

      assert [] = table_as_list_of_maps(view, :student_exceptions)
      assert render(view) =~ "None exist"
    end

    test "assessment selector shows suppression-aware container labels when a top-level unit is unnumbered",
         %{
           conn: conn,
           section: section,
           unit_1: unit_1
         } do
      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit_1.resource_id]})

      {:ok, view, _html} =
        live(conn, live_view_overview_route(section.slug, "student_exceptions", "all"))

      select_html = view |> element(~s{form[id=assessment_select] select}) |> render()

      # Page 1 (nested under the suppressed Unit 1) shows no container-number prefix.
      assert select_html =~ "Page 1"
      refute select_html =~ "Unit 1: Page 1"
      refute select_html =~ "Module 1: Page 1"

      # Page 3 (nested under Unit 2 / Module 2) is renumbered: Module 1 already skipped
      # its numbering slot inside the suppressed Unit 1, so Module 2 becomes "Module 1".
      assert select_html =~ "Module 1: Page 3"
      refute select_html =~ "Module 2: Page 3"
    end

    test "the remove button is disbled if no student exception is selected", %{
      conn: conn,
      section: section
    } do
      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", "all")
        )

      assert has_element?(
               view,
               ~s{button[phx-click=show_modal][disabled]},
               "Remove Selected"
             )
    end

    test "a student exception can be removed", %{
      conn: conn,
      user: user,
      section: section,
      page_1: page_1,
      student_1: student_1
    } do
      set_student_exception(section, page_1.resource, student_1)

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      [student_exception] = table_as_list_of_maps(view, :student_exceptions)

      assert student_exception.student =~ Utils.name_and_email(student_1)

      # check the student exception
      view
      |> form(~s{form[for="student_exceptions_table"]})
      |> render_change(%{
        "_target" => ["checkbox-#{student_1.id}"],
        "checkbox-#{student_1.id}" => "on"
      })

      # click the remove button (that has been enabled)
      view
      |> element(
        ~s{button[phx-click=show_modal]},
        "Remove Selected"
      )
      |> render_click()

      # the confirm modal is shown
      assert has_element?(view, ~s{div[id=confirm_removal_modal]})

      assert element(view, ~s{div[id=confirm_removal_modal]})
             |> render() =~
               "Are you sure you want to remove the selected exceptions?"

      # user confirms removal
      view
      |> form(~s{form[phx-submit=remove_student_exceptions]})
      |> render_submit()

      # a flash message confirms the removal and the exception is not listed anymore
      assert has_element?(
               view,
               "#flash[role='alert']",
               "Student Exception/s removed!"
             )

      assert_audited(:student_exception_deleted,
        section_id: section.id,
        resource_id: page_1.resource.id,
        affected_user_id: student_1.id,
        actor: user,
        source: :ui
      )

      assert table_as_list_of_maps(view, :student_exceptions) == []
      assert render(view) =~ "None exist"
    end

    test "a student exception is not removed if the confirm modal is cancelled",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           student_1: student_1
         } do
      set_student_exception(section, page_1.resource, student_1)

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      [initial_student_exception] = table_as_list_of_maps(view, :student_exceptions)

      # check the student exception
      view
      |> form(~s{form[for="student_exceptions_table"]})
      |> render_change(%{
        "_target" => ["checkbox-#{student_1.id}"],
        "checkbox-#{student_1.id}" => "on"
      })

      # click the remove button (that has been enabled)
      view
      |> element(
        ~s{button[phx-click=show_modal]},
        "Remove Selected"
      )
      |> render_click()

      # the confirm modal is shown
      assert has_element?(view, ~s{div[id=confirm_removal_modal]})

      assert element(view, ~s{div[id=confirm_removal_modal]})
             |> render() =~
               "Are you sure you want to remove the selected exceptions?"

      # user cancels removal
      view
      |> element(~s{button[id=cancel_removal_button]})
      |> render_click()

      # modal is hidden and the student exception is still listed
      [listed_student_exception] = table_as_list_of_maps(view, :student_exceptions)

      refute has_element?(view, ~s{div[id=confirm_removal_modal]})
      assert initial_student_exception == listed_student_exception
    end

    test "a student exception can be added",
         %{
           conn: conn,
           user: user,
           section: section,
           page_1: page_1,
           student_1: student_1
         } do
      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      assert [] = table_as_list_of_maps(view, :student_exceptions)
      assert render(view) =~ "None exist"

      view
      |> element(
        ~s{button[phx-value-modal_name=add_student_exception]},
        "Add New"
      )
      |> render_click()

      # the modal is shown
      assert has_element?(view, ~s{div[id="add_student_exception_modal"]})

      # student one is selected and the form is submitted
      view
      |> form(~s{form[phx-submit=add_student_exception]})
      |> render_submit(%{"student_exception" => %{"student_id" => student_1.id}})

      assert [se_1] = table_as_list_of_maps(view, :student_exceptions)
      assert se_1.student =~ Utils.name_and_email(student_1)
      refute render(view) =~ "None exist"

      # An exception created without overrides is recorded with no field changes
      event =
        assert_audited(:student_exception_created,
          section_id: section.id,
          resource_id: page_1.resource.id,
          affected_user_id: student_1.id,
          actor: user,
          source: :ui
        )

      assert event.changes == %{}
    end

    test "malformed student id does not crash when adding a student exception",
         %{
           conn: conn,
           section: section,
           page_1: page_1
         } do
      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      view
      |> element(
        ~s{button[phx-value-modal_name=add_student_exception]},
        "Add New"
      )
      |> render_click()

      assert has_element?(view, ~s{div[id="add_student_exception_modal"]})

      view
      |> form(~s{form[phx-submit=add_student_exception]})
      |> render_submit(%{"student_exception" => %{"student_id" => "not-an-integer"}})

      assert render(view) =~ "ERROR: Student Exception could not be updated"
      assert table_as_list_of_maps(view, :student_exceptions) == []
    end

    test "retains the selected option after opening modal", ctx do
      %{conn: conn, section: section, page_1: page_1, page_2: page_2} = ctx

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", page_1.resource.id)
        )

      # Select Page 2
      view
      |> form(~s{form[id=assessment_select]})
      |> render_change(%{"assessment_id" => page_2.resource.id})

      target_element = ~s{select[id=assessment_select_assessment_id] > option[selected]}

      assert view |> element(target_element) |> render() =~ "Page 2"

      # Open "Add New" modal
      view
      |> element(~s{button[phx-click=show_modal]}, "Add New")
      |> render_click()

      assert view |> element(target_element) |> render() =~ "Page 2"

      # Close "Add New" modal
      view
      |> element(~s{button[id=cancel_exception_button]}, "Cancel")
      |> render_click()

      assert view |> element(target_element) |> render() =~ "Page 2"
    end

    test "the add button is disabled if all students already have an exception for the given assessment",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           student_1: student_1,
           student_2: student_2,
           student_3: student_3,
           student_4: student_4
         } do
      set_student_exception(section, page_1.resource, student_1)
      set_student_exception(section, page_1.resource, student_2)
      set_student_exception(section, page_1.resource, student_3)
      set_student_exception(section, page_1.resource, student_4)

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      assert has_element?(
               view,
               ~s{button[disabled][phx-value-modal_name=add_student_exception]},
               "Add New"
             )
    end

    test "a student exception value can be set",
         %{
           conn: conn,
           user: user,
           section: section,
           page_1: page_1,
           student_1: student_1
         } do
      set_student_exception(section, page_1.resource, student_1)

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      [student_exception_1] = table_as_list_of_maps(view, :student_exceptions)

      assert student_exception_1.scoring_strategy_id == "-"

      view
      |> form(~s{form[for="student_exceptions_table"]})
      |> render_change(%{
        "_target" => ["scoring_strategy_id-#{student_1.id}"],
        "scoring_strategy_id-#{student_1.id}" => "2"
      })

      [updated_student_exception_1] = table_as_list_of_maps(view, :student_exceptions)

      assert updated_student_exception_1.scoring_strategy_id == "Best"
      assert student_exception_1.student == updated_student_exception_1.student

      event =
        assert_audited(:student_exception_updated,
          section_id: section.id,
          affected_user_id: student_1.id,
          actor: user,
          source: :ui
        )

      assert event.changes["scoring_strategy_id"]["after"] == 2
    end

    test "the current exceptions count works correctly",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           student_1: student_1,
           student_2: student_2
         } do
      set_student_exception(section, page_1.resource, student_1)
      set_student_exception(section, page_1.resource, student_2)

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      assert has_element?(
               view,
               "p",
               "Current exceptions: 2 students, 0 exceptions"
             )

      # set an exception for student 1
      view
      |> form(~s{form[for="student_exceptions_table"]})
      |> render_change(%{
        "_target" => ["scoring_strategy_id-#{student_1.id}"],
        "scoring_strategy_id-#{student_1.id}" => "1"
      })

      assert has_element?(
               view,
               "p",
               "Current exceptions: 2 students, 1 exception"
             )

      # set an exception for student 2
      view
      |> form(~s{form[for="student_exceptions_table"]})
      |> render_change(%{
        "_target" => ["scoring_strategy_id-#{student_2.id}"],
        "scoring_strategy_id-#{student_2.id}" => "2"
      })

      assert has_element?(
               view,
               "p",
               "Current exceptions: 2 students, 2 exceptions"
             )
    end

    test "available date can be changed by clicking the available date in the table",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           student_1: student_1
         } do
      exception = set_student_exception(section, page_1.resource, student_1)

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      # LiveViewTest doesn't support testing two or more JS.push chained so I need to trigger two events separatedly
      view
      |> with_target("#student_exceptions_table")
      |> render_click("edit_date", %{user_id: "#{exception.user_id}"})

      view
      |> with_target("#student_available_date_modal")
      |> render_click("open", %{})

      assert has_element?(view, "h5", "Available date for #{Utils.name_and_email(student_1)}")

      assert has_element?(
               view,
               "label",
               "Please pick an available date for the selected student"
             )

      new_date = ~U[2023-10-10 16:00:00Z]

      view
      |> element("#student-available-date-form")
      |> render_submit(%{start_date: new_date})

      assert has_element?(view, "button", "October 10, 2023")
    end

    test "available date edits stay scoped to the current section",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           student_1: student_1
         } do
      exception = set_student_exception(section, page_1.resource, student_1)
      other_section = insert(:section)

      other_exception =
        set_student_exception(other_section, page_1.resource, student_1, %{
          start_date: ~U[2023-09-01 16:00:00Z]
        })

      other_exception_id = other_exception.id

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      view
      |> with_target("#student_exceptions_table")
      |> render_click("edit_date", %{user_id: "#{exception.user_id}"})

      view
      |> with_target("#student_available_date_modal")
      |> render_click("open", %{})

      new_date = ~U[2023-10-10 16:00:00Z]

      view
      |> element("#student-available-date-form")
      |> render_submit(%{start_date: new_date})

      assert %Oli.Delivery.Settings.StudentException{start_date: ^new_date} =
               Delivery.get_delivery_setting_by(%{
                 section_id: section.id,
                 resource_id: page_1.resource.id,
                 user_id: student_1.id
               })

      assert %Oli.Delivery.Settings.StudentException{
               id: ^other_exception_id,
               start_date: ~U[2023-09-01 16:00:00Z]
             } =
               Delivery.get_delivery_setting_by(%{
                 section_id: other_section.id,
                 resource_id: page_1.resource.id,
                 user_id: student_1.id
               })
    end

    test "preserves distance when setting available date after due date",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           student_1: student_1
         } do
      exception = set_student_exception(section, page_1.resource, student_1)

      Delivery.get_delivery_setting_by(%{
        resource_id: page_1.resource.id,
        user_id: student_1.id
      })
      |> put_student_exception_fields(%{
        start_date: ~U[2023-10-10 16:00:00Z],
        end_date: ~U[2023-10-11 17:00:00Z],
        scheduling_type: :due_by
      })

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      # LiveViewTest doesn't support testing two or more JS.push chained so I need to trigger two events separatedly
      view
      |> with_target("#student_exceptions_table")
      |> render_click("edit_date", %{user_id: "#{exception.user_id}"})

      view
      |> with_target("#student_available_date_modal")
      |> render_click("open", %{})

      assert has_element?(view, "h5", "Available date for #{Utils.name_and_email(student_1)}")

      assert has_element?(
               view,
               "label",
               "Please pick an available date for the selected student"
             )

      new_date = ~U[2023-10-14 17:00:00Z]

      view
      |> element("#student-available-date-form")
      |> render_submit(%{start_date: new_date})

      # due date should be moved to 1 day after the new available date
      assert has_element?(view, "button", "October 15, 2023 6:00 PM")
    end

    test "limits datetime selection when setting available date for the first time and the due date is already set",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           student_1: student_1
         } do
      end_date = ~U[2023-10-11 17:00:00Z]
      exception = set_student_exception(section, page_1.resource, student_1)

      Delivery.get_delivery_setting_by(%{
        resource_id: page_1.resource.id,
        user_id: student_1.id
      })
      |> put_student_exception_fields(%{
        start_date: nil,
        end_date: end_date,
        scheduling_type: :due_by
      })

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", page_1.resource.id)
        )

      # LiveViewTest doesn't support testing two or more JS.push chained so I need to trigger two events separatedly
      view
      |> with_target("#student_exceptions_table")
      |> render_click("edit_date", %{user_id: "#{exception.user_id}"})

      view
      |> with_target("#student_available_date_modal")
      |> render_click("open", %{})

      assert has_element?(view, "h5", "Available date for #{Utils.name_and_email(student_1)}")

      assert has_element?(
               view,
               "label",
               "Please pick an available date for the selected student"
             )

      # it only allows start dates from one day before the end date for this scenario
      view
      |> element("#start_date_input[max]")
      |> render() =~ "max=\"2023-10-10T17:00\""
    end

    test "available date renders 'Always available' if it is not set",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           student_1: student_1,
           student_2: student_2
         } do
      _exception_1 = set_student_exception(section, page_1.resource, student_1)
      _exception_2 = set_student_exception(section, page_1.resource, student_2)

      Delivery.get_delivery_setting_by(%{
        resource_id: page_1.resource.id,
        user_id: student_1.id
      })
      |> put_student_exception_fields(%{
        start_date: ~U[2023-10-10 16:00:00Z]
      })

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      [student_1_exception, student_2_exception] =
        table_as_list_of_maps(view, :student_exceptions)
        |> Enum.sort_by(& &1.student)

      assert student_1_exception.available_date =~ "October 10, 2023"
      assert student_2_exception.available_date =~ "Always available"
    end

    test "due date can be changed by clicking the due date in the table",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           student_1: student_1
         } do
      exception = set_student_exception(section, page_1.resource, student_1)

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      # LiveViewTest doesn't support testing two or more JS.push chained so I need to trigger two events separatedly
      view
      |> with_target("#student_exceptions_table")
      |> render_click("edit_date", %{user_id: "#{exception.user_id}"})

      view
      |> with_target("#student_due_date_modal")
      |> render_click("open", %{})

      assert has_element?(view, "h5", "Due date for #{Utils.name_and_email(student_1)}")

      assert has_element?(
               view,
               "label",
               "Please pick a due date for the selected student"
             )

      new_date = ~U[2023-10-10 16:00:00Z]

      view
      |> element("#student-due-date-form")
      |> render_submit(%{end_date: new_date})

      assert has_element?(view, "button", "October 10, 2023")
    end

    test "preserves distance when setting due date before available date",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           student_1: student_1
         } do
      exception = set_student_exception(section, page_1.resource, student_1)

      Delivery.get_delivery_setting_by(%{
        resource_id: page_1.resource.id,
        user_id: student_1.id
      })
      |> put_student_exception_fields(%{
        start_date: ~U[2023-10-10 16:00:00Z],
        end_date: ~U[2023-10-11 17:00:00Z],
        scheduling_type: :due_by
      })

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      # LiveViewTest doesn't support testing two or more JS.push chained so I need to trigger two events separatedly
      view
      |> with_target("#student_exceptions_table")
      |> render_click("edit_date", %{user_id: "#{exception.user_id}"})

      view
      |> with_target("#student_due_date_modal")
      |> render_click("open", %{})

      assert has_element?(view, "h5", "Due date for #{Utils.name_and_email(student_1)}")

      assert has_element?(
               view,
               "label",
               "Please pick a due date for the selected student"
             )

      new_date = ~U[2023-10-03 12:00:00Z]

      view
      |> element("#student-due-date-form")
      |> render_submit(%{end_date: new_date})

      # available date should be moved to 1 day before the new due date
      assert has_element?(view, "button", "October 2, 2023 11:00 AM")
    end

    test "limits datetime selection when setting due date for the first time and the available date is already set",
         %{
           conn: conn,
           section: section,
           page_1: page_1,
           student_1: student_1
         } do
      start_date = ~U[2023-10-11 17:00:00Z]
      exception = set_student_exception(section, page_1.resource, student_1)

      Delivery.get_delivery_setting_by(%{
        resource_id: page_1.resource.id,
        user_id: student_1.id
      })
      |> put_student_exception_fields(%{
        start_date: start_date,
        end_date: nil,
        scheduling_type: :due_by
      })

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", page_1.resource.id)
        )

      # LiveViewTest doesn't support testing two or more JS.push chained so I need to trigger two events separatedly
      view
      |> with_target("#student_exceptions_table")
      |> render_click("edit_date", %{user_id: "#{exception.user_id}"})

      view
      |> with_target("#student_due_date_modal")
      |> render_click("open", %{})

      assert has_element?(view, "h5", "Due date for #{Utils.name_and_email(student_1)}")

      assert has_element?(
               view,
               "label",
               "Please pick a due date for the selected student"
             )

      # it only allows end dates from one day after the start date for this scenario
      view
      |> element("#end_date_input[min]")
      |> render() =~ "min=\"2023-10-12T17:00\""
    end

    test "student exceptions table can be paginated", %{
      conn: conn,
      section: section,
      student_1: student_1,
      student_2: student_2,
      student_3: student_3,
      student_4: student_4,
      page_1: page_1
    } do
      set_student_exception(section, page_1.resource, student_1)
      set_student_exception(section, page_1.resource, student_2)
      set_student_exception(section, page_1.resource, student_3)
      set_student_exception(section, page_1.resource, student_4)

      # set params to limit to 2 student exceptions per page
      params = %{
        limit: 2,
        offset: 0
      }

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", page_1.resource.id, params)
        )

      # assert that the first two assessments are shown
      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(1) > td > div",
               "#{Utils.name_and_email(student_1)}"
             )

      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(2) > td > div",
               "#{Utils.name_and_email(student_2)}"
             )

      refute has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr > td > div",
               "#{Utils.name_and_email(student_3)}"
             )

      refute has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr > td > div",
               "#{Utils.name_and_email(student_4)}"
             )

      # click on the next page button
      view
      |> element("button[phx-value-offset='2'][phx-value-limit='2']", "2")
      |> render_click()

      # assert that the next two assessments are shown
      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(1) > td > div",
               "#{Utils.name_and_email(student_3)}"
             )

      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(2) > td > div",
               "#{Utils.name_and_email(student_4)}"
             )

      refute has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr > td > div",
               "#{Utils.name_and_email(student_1)}"
             )

      refute has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr > td > div",
               "#{Utils.name_and_email(student_2)}"
             )
    end

    test "student exceptions table can be sorted", %{
      conn: conn,
      section: section,
      student_1: student_1,
      student_2: student_2,
      student_3: student_3,
      student_4: student_4,
      page_1: page_1
    } do
      set_student_exception(section, page_1.resource, student_1)
      set_student_exception(section, page_1.resource, student_2)
      set_student_exception(section, page_1.resource, student_3)
      set_student_exception(section, page_1.resource, student_4)

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", page_1.resource.id)
        )

      # assert that the students are shown in ascending order
      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(1) > td > div",
               "#{Utils.name_and_email(student_1)}"
             )

      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(2) > td > div",
               "#{Utils.name_and_email(student_2)}"
             )

      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(3) > td > div",
               "#{Utils.name_and_email(student_3)}"
             )

      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(4) > td > div",
               "#{Utils.name_and_email(student_4)}"
             )

      # sort by student column in descending order
      view
      |> with_target("#student_exceptions_table")
      |> render_click("paged_table_sort", %{"sort_by" => "student"})

      # assert that the students are shown in descending order
      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(1) > td > div",
               "#{Utils.name_and_email(student_4)}"
             )

      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(2) > td > div",
               "#{Utils.name_and_email(student_3)}"
             )

      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(3) > td > div",
               "#{Utils.name_and_email(student_2)}"
             )

      assert has_element?(
               view,
               "table.instructor_dashboard_table > tbody > tr:nth-child(4) > td > div",
               "#{Utils.name_and_email(student_1)}"
             )
    end

    test "late policy setting is set correctly", %{
      conn: conn,
      section: section,
      page_1: page_1,
      student_1: student_1
    } do
      set_student_exception(section, page_1.resource, student_1)

      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(
            section.slug,
            "student_exceptions",
            page_1.resource.id
          )
        )

      [student_exception_1] = table_as_list_of_maps(view, :student_exceptions)

      # When no late policy is set, a placeholder "-" is shown to indicate it uses the assessment default
      assert student_exception_1.late_policy == "-"

      # set late start and late submit allowed
      view
      |> form(~s{form[for="student_exceptions_table"]})
      |> render_change(%{
        "_target" => ["late_policy-#{student_1.id}"],
        "late_policy-#{student_1.id}" => "allow_late_start_and_late_submit"
      })

      [updated_student_exception_1] = table_as_list_of_maps(view, :student_exceptions)

      assert updated_student_exception_1.late_policy == "Allow late start and late submit"

      # verify that values are stored correctly
      exception =
        Delivery.get_delivery_setting_by(%{
          resource_id: page_1.resource.id,
          user_id: student_1.id
        })

      assert exception.late_start == :allow
      assert exception.late_submit == :allow

      # set late start and late submit disallowed
      view
      |> form(~s{form[for="student_exceptions_table"]})
      |> render_change(%{
        "_target" => ["late_policy-#{student_1.id}"],
        "late_policy-#{student_1.id}" => "disallow_late_start_and_late_submit"
      })

      [updated_student_exception_2] = table_as_list_of_maps(view, :student_exceptions)
      assert updated_student_exception_2.late_policy == "Disallow late start and late submit"

      # Verify that values are stored correctly
      exception =
        Delivery.get_delivery_setting_by(%{
          resource_id: page_1.resource.id,
          user_id: student_1.id
        })

      assert exception.late_start == :disallow
      assert exception.late_submit == :disallow
    end

    test "defaults to first assessment when none is selected", %{
      conn: conn,
      section: section,
      page_1: page_1,
      page_2: page_2,
      student_1: student_1,
      student_2: student_2
    } do
      # set up one exception on each of two assessments
      set_student_exception(section, page_1.resource, student_1)
      set_student_exception(section, page_2.resource, student_2)

      # load the student_exceptions tab with no specific assessment selected
      {:ok, view, _html} =
        live(
          conn,
          live_view_overview_route(section.slug, "student_exceptions", "all")
        )

      # verify the first assessment (page_1) is selected by default
      selected =
        view
        |> element(~s{select[id="assessment_select_assessment_id"] option[selected]})
        |> render()

      assert selected =~ page_1.title

      # and only exceptions for that first assessment are shown
      [se] = table_as_list_of_maps(view, :student_exceptions)
      assert se.student =~ Utils.name_and_email(student_1)
    end
  end
end
