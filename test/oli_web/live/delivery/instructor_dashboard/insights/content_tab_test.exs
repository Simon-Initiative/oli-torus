defmodule OliWeb.Delivery.InstructorDashboard.ContentTabTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Attempts.Core
  alias Oli.Resources.ResourceType
  alias Oli.Seeder
  alias OliWeb.Router.Helpers, as: Routes

  defp live_view_content_route(section_slug, params \\ %{}) do
    Routes.live_path(
      OliWeb.Endpoint,
      OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
      section_slug,
      :insights,
      :content,
      params
    )
  end

  describe "user" do
    test "can not access page when it is not logged in", %{conn: conn} do
      section = insert(:section)

      redirect_path =
        "/users/log_in"

      assert {:error, {:redirect, %{to: ^redirect_path}}} =
               live(conn, live_view_content_route(section.slug))
    end
  end

  describe "student" do
    setup [:user_conn]

    test "can not access page", %{user: user, conn: conn} do
      section = insert(:section)
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])

      redirect_path = "/unauthorized"

      assert {:error, {:redirect, %{to: ^redirect_path}}} =
               live(conn, live_view_content_route(section.slug))
    end
  end

  describe "instructor" do
    setup [:instructor_conn, :section_with_assessment]

    test "cannot access page if not enrolled to section", %{conn: conn, section: section} do
      redirect_path = "/unauthorized"

      assert {:error, {:redirect, %{to: ^redirect_path}}} =
               live(conn, live_view_content_route(section.slug))
    end

    test "can access page if enrolled to section", %{
      instructor: instructor,
      section: section,
      conn: conn
    } do
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug))

      # Content tab is the selected one
      assert has_element?(
               view,
               ~s{a[href="#{live_view_content_route(section.slug)}"].border-b-2},
               "Content"
             )

      # Content tab content gets rendered
      assert has_element?(view, ~s{button[id=filter_units_button]})
      assert has_element?(view, ~s{button[id=filter_modules_button]})
    end

    test "content table gets rendered considering the given url params given a section with units and modules",
         %{
           instructor: instructor,
           conn: conn
         } do
      %{
        section: section,
        mod1_pages: mod1_pages,
        unit1_resource: unit1_resource,
        unit2_resource: unit2_resource
      } = Seeder.base_project_with_larger_hierarchy()

      [page_1, _page_2, _page_3] = mod1_pages

      user_1 = insert(:user, %{given_name: "Lionel", family_name: "Messi"})
      user_2 = insert(:user, %{given_name: "Luis", family_name: "Suarez"})
      user_3 = insert(:user, %{given_name: "Neymar", family_name: "Jr"})
      user_4 = insert(:user, %{given_name: "Angelito", family_name: "Di Maria"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(user_1.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(user_2.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(user_3.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(user_4.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} = Sections.rebuild_contained_pages(section)

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        user_1.id,
        0.9,
        page_1.revision
      )

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        user_2.id,
        0.6,
        page_1.revision
      )

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        user_3.id,
        0,
        page_1.revision
      )

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        user_4.id,
        0.3,
        page_1.revision
      )

      ### sorting by module
      params = %{
        sort_order: :desc,
        sort_by: :container_name,
        container_filter_by: :modules
      }

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      [module_for_tr_1, module_for_tr_2, module_for_tr_3] =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr a})
        |> Enum.map(fn a_tag -> Floki.text(a_tag) end)

      assert module_for_tr_1 =~ "Module 3"
      assert module_for_tr_2 =~ "Module 2"
      assert module_for_tr_3 =~ "Module 1"

      ### text filtering
      params = %{
        text_search: "Module 2",
        container_filter_by: :modules
      }

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      assert view
             |> render()
             |> Floki.parse_fragment!()
             |> Floki.find(~s{.instructor_dashboard_table tbody tr td a})
             |> Floki.text() =~ "Module 2"

      assert element(view, "#content_search_input-input") |> render() =~
               ~s'value="Module 2"'

      ### pagination
      params = %{
        offset: 2,
        limit: 2,
        container_filter_by: :modules
      }

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      assert view
             |> render()
             |> Floki.parse_fragment!()
             |> Floki.find(~s{.instructor_dashboard_table tbody tr td a})
             |> Floki.text() =~ "Module 3"

      assert element(view, "#footer_paging > div:first-child") |> render() =~
               "Showing result 3 - 3 of 3 total"

      selected_page =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{li.page-item.active button})
        |> Floki.text()

      assert selected_page =~ "2"

      ### filtering by modules
      params = %{container_filter_by: :modules}

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      progress =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr [data-progress-check]})
        |> Enum.map(fn div_tag -> Floki.text(div_tag) |> String.trim() end)

      assert progress == ["15%", "0%", "0%"]

      ### filtering by units
      params = %{container_filter_by: :units}

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      progress =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr [data-progress-check]})
        |> Enum.map(fn div_tag -> Floki.text(div_tag) |> String.trim() end)

      assert progress == ["8%", "0%"]

      ### links to students tab with container_id as url param
      {:ok, view, _html} = live(conn, live_view_content_route(section.slug))

      links =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr a})
        |> Floki.attribute("href")

      filtered_links = Enum.map(links, &remove_navigation_data/1)

      expected_links = [
        Routes.live_path(
          OliWeb.Endpoint,
          OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
          section.slug,
          :insights,
          :content,
          %{container_id: unit1_resource.id}
        ),
        Routes.live_path(
          OliWeb.Endpoint,
          OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
          section.slug,
          :insights,
          :content,
          %{container_id: unit2_resource.id}
        )
      ]

      assert filtered_links == expected_links

      ### both "units" and "modules" buttons are shown to user
      options_for_select =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{button[phx-click="filter_container"]})
        |> Floki.attribute("phx-value-filter")

      assert options_for_select == ["units", "modules"]
    end

    test "content table's Order column and container navigator are suppression-aware", %{
      instructor: instructor,
      conn: conn
    } do
      %{
        section: section,
        unit1_resource: unit1_resource,
        unit2_resource: unit2_resource
      } = Seeder.base_project_with_larger_hierarchy()

      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit1_resource.id]})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      {:ok, _} = Sections.rebuild_contained_pages(section)

      ### Order column: modules under the suppressed unit1 show no order number, while
      ### unit2's module is renumbered to 1 (it's the first module that still counts).
      params = %{container_filter_by: :modules}
      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      rows =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tbody tr})

      order_and_name =
        Enum.map(rows, fn row ->
          order = row |> Floki.find("td:first-child") |> Floki.text() |> String.trim()
          name = row |> Floki.find("td a") |> Floki.text() |> String.trim()
          {order, name}
        end)

      assert {"", "Module 1"} in order_and_name
      assert {"", "Module 2"} in order_and_name
      assert {"1", "Module 3"} in order_and_name

      ### Container navigator: drilling into unit2 (not suppressed) should not show a
      ### "Unit : Title" label for the suppressed unit1 sibling in its navigator dropdown.
      params = %{container_id: unit2_resource.id}
      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      html = render(view)

      refute html =~ "Unit : "
      assert html =~ "Unit 1: Unit 2"
    end

    test "content table row order stays document order (not sorted by the suppressed nil) in both sort directions",
         %{
           instructor: instructor,
           conn: conn
         } do
      author = insert(:author)
      project = insert(:project, authors: [author])

      unit_a_module =
        insert(:revision, resource_type_id: ResourceType.id_for_container(), title: "Mod A")

      unit_a =
        insert(:revision,
          resource_type_id: ResourceType.id_for_container(),
          children: [unit_a_module.resource_id],
          title: "Alpha"
        )

      unit_b_module =
        insert(:revision, resource_type_id: ResourceType.id_for_container(), title: "Mod B")

      unit_b =
        insert(:revision,
          resource_type_id: ResourceType.id_for_container(),
          children: [unit_b_module.resource_id],
          title: "Beta"
        )

      unit_c_module =
        insert(:revision, resource_type_id: ResourceType.id_for_container(), title: "Mod C")

      unit_c =
        insert(:revision,
          resource_type_id: ResourceType.id_for_container(),
          children: [unit_c_module.resource_id],
          title: "Gamma"
        )

      container_revision =
        insert(:revision,
          resource_type_id: ResourceType.id_for_container(),
          children: [unit_a.resource_id, unit_b.resource_id, unit_c.resource_id],
          title: "Root Container"
        )

      all_revisions = [
        unit_a_module,
        unit_a,
        unit_b_module,
        unit_b,
        unit_c_module,
        unit_c,
        container_revision
      ]

      Enum.each(all_revisions, fn revision ->
        insert(:project_resource, project_id: project.id, resource_id: revision.resource_id)
      end)

      publication =
        insert(:publication, project: project, root_resource_id: container_revision.resource_id)

      Enum.each(all_revisions, fn revision ->
        insert(:published_resource,
          publication: publication,
          resource: revision.resource,
          revision: revision,
          author: author
        )
      end)

      section =
        insert(:section,
          base_project: project,
          context_id: UUID.uuid4(),
          open_and_free: true,
          registration_open: true,
          type: :enrollable
        )

      {:ok, section} = Sections.create_section_resources(section, publication)

      {:ok, section} =
        put_section_fields(section, %{unnumbered_unit_ids: [unit_b.resource_id]})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      # "Beta" (the suppressed, middle unit) has no order number, but its row must stay
      # between "Alpha" and "Gamma" -- their document order -- whether ascending or
      # descending. Before the fix, the row order and the "Order" column's displayed
      # number both came from the same suppression-aware (nullable) field, so `nil`
      # sorted last ascending and first descending, yanking "Beta" out of its real
      # position instead of leaving it where it actually sits in the course.
      params = %{container_filter_by: :units, sort_by: :numbering_index, sort_order: :asc}
      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      row_titles = fn view ->
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tbody tr td a})
        |> Enum.map(&(Floki.text(&1) |> String.trim()))
      end

      assert row_titles.(view) == ["Alpha", "Beta", "Gamma"]

      params = %{container_filter_by: :units, sort_by: :numbering_index, sort_order: :desc}
      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      assert row_titles.(view) == ["Gamma", "Beta", "Alpha"]
    end

    test "content table given a section with only units",
         %{
           instructor: instructor,
           conn: conn
         } do
      %{
        unit1_resource: unit1_resource,
        unit2_resource: unit2_resource,
        section: section
      } = Seeder.base_project_with_units()

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug))

      ### links to content tab with unit_id as url param
      links =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr a})
        |> Floki.attribute("href")

      filtered_links = Enum.map(links, &remove_navigation_data/1)

      expected_links = [
        Routes.live_path(
          OliWeb.Endpoint,
          OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
          section.slug,
          :insights,
          :content,
          %{container_id: unit1_resource.id}
        ),
        Routes.live_path(
          OliWeb.Endpoint,
          OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
          section.slug,
          :insights,
          :content,
          %{container_id: unit2_resource.id}
        )
      ]

      assert filtered_links == expected_links

      ### "units" button is selected
      assert button_has_class?(view, "filter_units_button", "bg-Fill-Buttons-fill-primary")
      refute button_has_class?(view, "filter_units_button", "bg-white")

      assert button_has_class?(view, "filter_modules_button", "bg-Background-bg-primary")
      refute button_has_class?(view, "filter_modules_button", "bg-Fill-Buttons-fill-primary")
    end

    test "content table sort headers are named buttons that expose the sort state",
         %{instructor: instructor, conn: conn} do
      %{section: section} = Seeder.base_project_with_units()
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug))

      for column <- ["Order", "Units", "Student Progress", "Student Proficiency"] do
        assert has_element?(view, "th[aria-sort] button[aria-label='Sort by #{column}']")
      end

      refute has_element?(view, ".instructor_dashboard_table th[phx-click]")
    end

    test "content table gets rendered given a section with only pages",
         %{
           instructor: instructor,
           conn: conn
         } do
      %{page1: page1, revision1: revision1, page2: page2, revision2: revision2, section: section} =
        Oli.Seeder.base_project_with_pages()

      user_1 = insert(:user, %{given_name: "Lionel", family_name: "Messi"})
      user_2 = insert(:user, %{given_name: "Luis", family_name: "Suarez"})
      user_3 = insert(:user, %{given_name: "Neymar", family_name: "Jr"})
      user_4 = insert(:user, %{given_name: "Angelito", family_name: "Di Maria"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(user_1.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(user_2.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(user_3.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(user_4.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} = Sections.rebuild_contained_pages(section)

      set_progress(section.id, page1.id, user_1.id, 0.9, revision1)
      set_progress(section.id, page1.id, user_2.id, 0.6, revision1)
      set_progress(section.id, page1.id, user_3.id, 0, revision1)
      set_progress(section.id, page1.id, user_4.id, 0.3, revision1)

      set_progress(section.id, page2.id, user_1.id, 0.8, revision2)
      set_progress(section.id, page2.id, user_2.id, 0.8, revision2)
      set_progress(section.id, page2.id, user_3.id, 0.8, revision2)
      set_progress(section.id, page2.id, user_4.id, 0.8, revision2)

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug))

      progress =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr [data-progress-check]})
        |> Enum.map(fn div_tag -> Floki.text(div_tag) |> String.trim() end)

      assert progress == ["45%", "80%"]

      ### links to students tab with page_id as url param
      links =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr a})
        |> Floki.attribute("href")

      filtered_links = Enum.map(links, &remove_navigation_data/1)

      expected_links = [
        Routes.live_path(
          OliWeb.Endpoint,
          OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
          section.slug,
          :insights,
          :content,
          %{page_id: page1.id}
        ),
        Routes.live_path(
          OliWeb.Endpoint,
          OliWeb.Delivery.InstructorDashboard.InstructorDashboardLive,
          section.slug,
          :insights,
          :content,
          %{page_id: page2.id}
        )
      ]

      assert filtered_links == expected_links
    end

    test "content tab shows the container details view when a student is clicked on the contents table",
         %{
           instructor: instructor,
           conn: conn
         } do
      %{
        section: section,
        mod1_pages: mod1_pages
      } = Seeder.base_project_with_larger_hierarchy()

      [page_1, _page_2, _page_3] = mod1_pages

      user_1 = insert(:user, %{given_name: "Diego", family_name: "Forlán"})
      user_2 = insert(:user, %{given_name: "Federico", family_name: "Valverde"})
      user_3 = insert(:user, %{given_name: "Rodrigo", family_name: "Bentancur"})
      user_4 = insert(:user, %{given_name: "Diego", family_name: "Lugano"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(user_1.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(user_2.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(user_3.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(user_4.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} = Sections.rebuild_contained_pages(section)

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        user_1.id,
        0.9,
        page_1.revision
      )

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        user_2.id,
        0.6,
        page_1.revision
      )

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        user_3.id,
        0,
        page_1.revision
      )

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        user_4.id,
        0.3,
        page_1.revision
      )

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug))

      view
      |> element(".instructor_dashboard_table tbody tr:first-of-type a")
      |> render_click()

      assert has_element?(view, "h4", "Unit 1")
      assert has_element?(view, "a", "Download Student Progress CSV")
      assert has_element?(view, "th", "Student Name")
      assert has_element?(view, "th", "Last Interacted")
      assert has_element?(view, "th", "Student Progress")
      assert has_element?(view, "th", "Student Proficiency")
      assert has_element?(view, "tbody tr td", "Forlán, Diego")
      assert has_element?(view, "tbody tr td", "Valverde, Federico")
      assert has_element?(view, "tbody tr td", "Bentancur, Rodrigo")
      assert has_element?(view, "tbody tr td", "Lugano, Diego")
    end

    test "selecting students in the container details view opens the Draft Email modal", %{
      instructor: instructor,
      conn: conn
    } do
      %{section: section, mod1_pages: mod1_pages} = Seeder.base_project_with_larger_hierarchy()
      [page_1, _page_2, _page_3] = mod1_pages

      student =
        insert(:user, %{
          given_name: "Diego",
          family_name: "Forlán",
          email: "diego.forlan@example.edu"
        })

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} = Sections.rebuild_contained_pages(section)

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        student.id,
        0.5,
        page_1.revision
      )

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug))

      # Drill into the first container to reach the container-scoped student list.
      view
      |> element(".instructor_dashboard_table tbody tr:first-of-type a")
      |> render_click()

      assert has_element?(view, "h4", "Unit 1")

      # Select the student and open the email modal.
      view
      |> element(~s{input[type="checkbox"][phx-click*="paged_table_selection_change"]})
      |> render_click()

      view
      |> element(~s{#email-dropdown-email_button_component button}, "Send email")
      |> render_click()

      html = render(view)

      # The context-aware DraftEmailModal is rendered (not the legacy EmailModal).
      assert has_element?(view, "#draft_email_modal_container_details_table_wrapper")
      refute has_element?(view, "#email_modal")
      assert html =~ "Draft Email"
      assert html =~ student.email
    end

    test "buttons to select containers works as expected", %{
      conn: conn,
      instructor: instructor
    } do
      %{section: section} = Seeder.base_project_with_larger_hierarchy()
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      {:ok, view, _html} = live(conn, live_view_content_route(section.slug))

      ## filtering by modules
      element(view, "#filter_modules_button") |> render_click()

      assert button_has_class?(view, "filter_modules_button", "bg-Fill-Buttons-fill-primary")
      refute button_has_class?(view, "filter_units_button", "bg-Fill-Buttons-fill-primary")

      [module_for_tr_1, module_for_tr_2, module_for_tr_3] =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr a})
        |> Enum.map(&Floki.text/1)

      assert module_for_tr_1 =~ "Module 1"
      assert module_for_tr_2 =~ "Module 2"
      assert module_for_tr_3 =~ "Module 3"

      ## filtering by units
      element(view, "#filter_units_button") |> render_click()

      assert button_has_class?(view, "filter_units_button", "bg-Fill-Buttons-fill-primary")
      refute button_has_class?(view, "filter_modules_button", "bg-Fill-Buttons-fill-primary")

      [unit_for_tr_1, unit_for_tr_2] =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr a})
        |> Enum.map(&Floki.text/1)

      assert unit_for_tr_1 =~ "Unit 1"
      assert unit_for_tr_2 =~ "Unit 2"
    end

    test "cards to filter works correctly", %{
      conn: conn,
      instructor: instructor
    } do
      %{
        section: section,
        mod1_pages: mod1_pages
      } = Seeder.base_project_with_larger_hierarchy()

      [page_1, page_2, page_3] = mod1_pages
      user_1 = insert(:user, %{given_name: "Diego", family_name: "Forlán"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(user_1.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} = Sections.rebuild_contained_pages(section)

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        user_1.id,
        1,
        page_1.revision
      )

      set_progress(
        section.id,
        page_2.published_resource.resource_id,
        user_1.id,
        1,
        page_2.revision
      )

      set_progress(
        section.id,
        page_3.published_resource.resource_id,
        user_1.id,
        1,
        page_3.revision
      )

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug))

      [unit_for_tr_1, unit_for_tr_2] =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr a})
        |> Enum.map(fn a_tag -> Floki.text(a_tag) end)

      assert unit_for_tr_1 =~ "Unit 1"
      assert unit_for_tr_2 =~ "Unit 2"

      ## Filtering by zero student progress card
      element(view, "button[phx-value-selected='zero_student_progress']") |> render_click()

      refute has_element?(view, "table tr td div a", "Unit 1")
      assert has_element?(view, "table tr td div a", "Unit 2")

      ## Filtering by High Progress, Low Proficiency card
      element(view, "button[phx-value-selected='high_progress_low_proficiency']")
      |> render_click()

      refute has_element?(view, "table tr td div a", "Unit 1")
      refute has_element?(view, "table tr td div a", "Unit 2")
    end

    test "cards to filter works correctly when there are no containers", %{
      conn: conn,
      instructor: instructor
    } do
      count_of_pages = 10
      %{section: section} = create_project_with_n_scored_pages(conn, count_of_pages)

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug))

      ## Assert that button to filter by unit is disabled
      assert has_element?(view, "button[id=filter_units_button][disabled]", "Units")

      ## Assert that button to filter by module is disabled
      assert has_element?(view, "button[id=filter_modules_button][disabled]", "Modules")

      ## Filtering by zero student progress card
      element(view, "button[phx-value-selected='zero_student_progress']") |> render_click()

      results =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr a})
        |> Enum.map(fn a_tag -> Floki.text(a_tag) end)

      ## Assert that filtering by zero student progress card returns all pages
      assert length(results) == count_of_pages

      ## Filtering by High Progress, Low Proficiency card
      element(view, "button[phx-value-selected='high_progress_low_proficiency']")
      |> render_click()

      ## Assert that filtering by High Progress, Low Proficiency card returns no pages
      assert has_element?(view, "p", "None exist")
    end

    test "flat-course progress excludes dual-role administrator learners", %{
      conn: conn,
      instructor: instructor
    } do
      %{section: section, pages: pages} = create_project_with_n_scored_pages(conn, 3)
      [page_1, page_2, page_3] = pages

      learner = insert(:user, %{given_name: "Active", family_name: "Learner"})
      admin_and_learner = insert(:user, %{given_name: "Dual", family_name: "Role"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])

      Sections.enroll(admin_and_learner.id, section.id, [
        ContextRoles.get_role(:context_administrator),
        ContextRoles.get_role(:context_learner)
      ])

      set_progress(section.id, page_1.resource_id, learner.id, 1.0, page_1)
      set_progress(section.id, page_2.resource_id, learner.id, 1.0, page_2)
      set_progress(section.id, page_3.resource_id, learner.id, 1.0, page_3)

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug))

      progress =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr [data-progress-check]})
        |> Enum.map(fn div_tag -> Floki.text(div_tag) |> String.trim() end)

      assert progress == ["100%", "100%", "100%"]
    end

    test "cards to filter works correctly combined with input search", %{
      conn: conn,
      instructor: instructor
    } do
      %{
        section: section,
        mod1_pages: mod1_pages
      } = Seeder.base_project_with_larger_hierarchy()

      [page_1, page_2, page_3] = mod1_pages
      user_1 = insert(:user, %{given_name: "Diego", family_name: "Forlán"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(user_1.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} = Sections.rebuild_contained_pages(section)

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        user_1.id,
        1,
        page_1.revision
      )

      set_progress(
        section.id,
        page_2.published_resource.resource_id,
        user_1.id,
        1,
        page_2.revision
      )

      set_progress(
        section.id,
        page_3.published_resource.resource_id,
        user_1.id,
        1,
        page_3.revision
      )

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug))

      [unit_for_tr_1, unit_for_tr_2] =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr a})
        |> Enum.map(fn a_tag -> Floki.text(a_tag) end)

      assert unit_for_tr_1 =~ "Unit 1"
      assert unit_for_tr_2 =~ "Unit 2"

      ## Filtering by zero student progress card
      element(view, "button[phx-value-selected='zero_student_progress']") |> render_click()

      assert has_element?(view, "table tr td div a", "Unit 2")
      refute has_element?(view, "table tr td div a", "Unit 1")

      ## Search for "Unit" string
      view
      |> element("form[phx-change='search_container']")
      |> render_change(%{container_name: "Unit"})

      assert has_element?(view, "table tr td div a", "Unit 2")
      refute has_element?(view, "table tr td div a", "Unit 1")
    end

    test "filter by progress works correctly", %{
      conn: conn,
      instructor: instructor
    } do
      %{
        section: section,
        mod1_pages: mod1_pages
      } = Seeder.base_project_with_larger_hierarchy()

      [page_1, page_2, page_3] = mod1_pages
      user_1 = insert(:user, %{given_name: "Diego", family_name: "Forlán"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(user_1.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} = Sections.rebuild_contained_pages(section)

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        user_1.id,
        1,
        page_1.revision
      )

      set_progress(
        section.id,
        page_2.published_resource.resource_id,
        user_1.id,
        1,
        page_2.revision
      )

      set_progress(
        section.id,
        page_3.published_resource.resource_id,
        user_1.id,
        1,
        page_3.revision
      )

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug))

      [unit_for_tr_1, unit_for_tr_2] =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr a})
        |> Enum.map(fn a_tag -> Floki.text(a_tag) end)

      assert unit_for_tr_1 =~ "Unit 1"
      assert unit_for_tr_2 =~ "Unit 2"

      # Filter by progress percentage greater than or equal to 50
      params = %{
        progress_percentage: "50",
        progress_selector: "is_equal_to"
      }

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      [unit_for_tr_1] =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr a})
        |> Enum.map(fn a_tag -> Floki.text(a_tag) end)

      assert unit_for_tr_1 =~ "Unit 1"

      # Filter by progress percentage less than or equal to 49
      params = %{
        progress_percentage: "49",
        progress_selector: "is_less_than_or_equal"
      }

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      [unit_for_tr_2] =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr a})
        |> Enum.map(fn a_tag -> Floki.text(a_tag) end)

      assert unit_for_tr_2 =~ "Unit 2"
    end

    test "clear_all_filters resets all filters to default values", %{
      conn: conn,
      instructor: instructor
    } do
      %{section: section, page_1: page_1} = create_section_with_units_and_modules()

      user_1 = insert(:user, %{given_name: "Diego", family_name: "Forlán"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(user_1.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} = Sections.rebuild_contained_pages(section)

      set_progress(section.id, page_1.resource_id, user_1.id, 1, page_1.revision)

      # Start with filters applied
      params = %{
        text_search: "Unit 1",
        selected_card_value: "zero_student_progress",
        progress_percentage: "50",
        progress_selector: "is_equal_to",
        container_filter_by: :modules
      }

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      # Verify filters are applied
      assert element(view, "#content_search_input-input") |> render() =~ ~s'value="Unit 1"'

      # Click clear all filters
      view
      |> element("button[phx-click='clear_all_filters']")
      |> render_click()

      # Verify redirect happened - clear_all_filters preserves container_filter_by
      assert_patch(view, live_view_content_route(section.slug, %{container_filter_by: :modules}))

      # Verify search input is empty after reload
      {:ok, view, _html} =
        live(conn, live_view_content_route(section.slug, %{container_filter_by: :modules}))

      refute element(view, "#content_search_input-input") |> render() =~ ~s'value="Unit 1"'
    end

    test "filter_container resets other filters when changing container type", %{
      conn: conn,
      instructor: instructor
    } do
      %{section: section, page_1: page_1} = create_section_with_units_and_modules()

      user_1 = insert(:user, %{given_name: "Diego", family_name: "Forlán"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(user_1.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} = Sections.rebuild_contained_pages(section)

      set_progress(section.id, page_1.resource_id, user_1.id, 1, page_1.revision)

      # Start with filters applied (text search, progress, card selection)
      params = %{
        text_search: "Unit 1",
        selected_card_value: "zero_student_progress",
        progress_percentage: "50",
        progress_selector: "is_equal_to",
        container_filter_by: :units
      }

      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      # Verify filters are applied
      assert element(view, "#content_search_input-input") |> render() =~ ~s'value="Unit 1"'

      # Click filter_modules_button to switch to modules
      element(view, "#filter_modules_button") |> render_click()

      # Verify redirect happened
      assert_patch(view, live_view_content_route(section.slug, %{container_filter_by: :modules}))

      # Reload view to verify filters were reset
      {:ok, view, _html} =
        live(conn, live_view_content_route(section.slug, %{container_filter_by: :modules}))

      # Verify search input is empty (text_search was reset)
      refute element(view, "#content_search_input-input") |> render() =~ ~s'value="Unit 1"'

      # Verify modules are shown (container_filter_by was preserved)
      assert button_has_class?(view, "filter_modules_button", "bg-Fill-Buttons-fill-primary")
    end

    test "instructor progress submissions do not affect class progress calculation", %{
      conn: conn,
      instructor: instructor
    } do
      # This test verifies the fix for MER-5130: instructors previewing and submitting
      # activities should not contribute to course progress metrics
      %{
        section: section,
        mod1_pages: mod1_pages
      } = Seeder.base_project_with_larger_hierarchy()

      [page_1, page_2, page_3] = mod1_pages

      student = insert(:user, %{given_name: "Test", family_name: "Student"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} = Sections.rebuild_contained_pages(section)

      # Student completes all pages in module 1 (100% progress)
      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        student.id,
        1.0,
        page_1.revision
      )

      set_progress(
        section.id,
        page_2.published_resource.resource_id,
        student.id,
        1.0,
        page_2.revision
      )

      set_progress(
        section.id,
        page_3.published_resource.resource_id,
        student.id,
        1.0,
        page_3.revision
      )

      # Instructor also submits progress (simulating preview as student)
      # Before the fix, this would cause progress to exceed 100%
      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        instructor.id,
        1.0,
        page_1.revision
      )

      set_progress(
        section.id,
        page_2.published_resource.resource_id,
        instructor.id,
        1.0,
        page_2.revision
      )

      set_progress(
        section.id,
        page_3.published_resource.resource_id,
        instructor.id,
        1.0,
        page_3.revision
      )

      params = %{container_filter_by: :modules}
      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      progress =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr [data-progress-check]})
        |> Enum.map(fn div_tag -> Floki.text(div_tag) |> String.trim() end)

      # Module 1 should show 100% (not 200%) because instructor progress is excluded
      # Module 2 and 3 should show 0% (no student progress)
      assert progress == ["100%", "0%", "0%"]
    end

    test "administrator progress submissions do not affect class progress calculation", %{
      conn: conn,
      instructor: instructor
    } do
      %{
        section: section,
        mod1_pages: mod1_pages
      } = Seeder.base_project_with_larger_hierarchy()

      [page_1, page_2, page_3] = mod1_pages

      student = insert(:user, %{given_name: "Test", family_name: "Student"})
      admin = insert(:user, %{given_name: "Test", family_name: "Admin"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(admin.id, section.id, [ContextRoles.get_role(:context_administrator)])

      {:ok, _} = Sections.rebuild_contained_pages(section)

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        student.id,
        1.0,
        page_1.revision
      )

      set_progress(
        section.id,
        page_2.published_resource.resource_id,
        student.id,
        1.0,
        page_2.revision
      )

      set_progress(
        section.id,
        page_3.published_resource.resource_id,
        student.id,
        1.0,
        page_3.revision
      )

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        admin.id,
        1.0,
        page_1.revision
      )

      set_progress(
        section.id,
        page_2.published_resource.resource_id,
        admin.id,
        1.0,
        page_2.revision
      )

      set_progress(
        section.id,
        page_3.published_resource.resource_id,
        admin.id,
        0.0,
        page_3.revision
      )

      params = %{container_filter_by: :modules}
      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      progress =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr [data-progress-check]})
        |> Enum.map(fn div_tag -> Floki.text(div_tag) |> String.trim() end)

      assert progress == ["100%", "0%", "0%"]
    end

    test "administrator with learner role is excluded from class progress denominator", %{
      conn: conn,
      instructor: instructor
    } do
      %{
        section: section,
        mod1_pages: mod1_pages
      } = Seeder.base_project_with_larger_hierarchy()

      [page_1, page_2, page_3] = mod1_pages

      student = insert(:user, %{given_name: "Test", family_name: "Student"})
      admin_and_learner = insert(:user, %{given_name: "Dual", family_name: "Role"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(student.id, section.id, [ContextRoles.get_role(:context_learner)])

      Sections.enroll(admin_and_learner.id, section.id, [
        ContextRoles.get_role(:context_administrator),
        ContextRoles.get_role(:context_learner)
      ])

      {:ok, _} = Sections.rebuild_contained_pages(section)

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        student.id,
        1.0,
        page_1.revision
      )

      set_progress(
        section.id,
        page_2.published_resource.resource_id,
        student.id,
        1.0,
        page_2.revision
      )

      set_progress(
        section.id,
        page_3.published_resource.resource_id,
        student.id,
        1.0,
        page_3.revision
      )

      params = %{container_filter_by: :modules}
      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      progress =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr [data-progress-check]})
        |> Enum.map(fn div_tag -> Floki.text(div_tag) |> String.trim() end)

      assert progress == ["100%", "0%", "0%"]
    end

    test "suspended learners do not affect class progress calculation", %{
      conn: conn,
      instructor: instructor
    } do
      %{
        section: section,
        mod1_pages: mod1_pages
      } = Seeder.base_project_with_larger_hierarchy()

      [page_1, page_2, page_3] = mod1_pages

      active_student = insert(:user, %{given_name: "Active", family_name: "Student"})
      suspended_student = insert(:user, %{given_name: "Suspended", family_name: "Student"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(active_student.id, section.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(suspended_student.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} = Sections.rebuild_contained_pages(section)

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        active_student.id,
        1.0,
        page_1.revision
      )

      set_progress(
        section.id,
        page_2.published_resource.resource_id,
        active_student.id,
        1.0,
        page_2.revision
      )

      set_progress(
        section.id,
        page_3.published_resource.resource_id,
        active_student.id,
        1.0,
        page_3.revision
      )

      set_progress(
        section.id,
        page_1.published_resource.resource_id,
        suspended_student.id,
        1.0,
        page_1.revision
      )

      set_progress(
        section.id,
        page_2.published_resource.resource_id,
        suspended_student.id,
        1.0,
        page_2.revision
      )

      set_progress(
        section.id,
        page_3.published_resource.resource_id,
        suspended_student.id,
        0.0,
        page_3.revision
      )

      {:ok, _} =
        unenroll_fixture(suspended_student.id, section.id, [
          ContextRoles.get_role(:context_learner)
        ])

      params = %{container_filter_by: :modules}
      {:ok, view, _html} = live(conn, live_view_content_route(section.slug, params))

      progress =
        view
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find(~s{.instructor_dashboard_table tr [data-progress-check]})
        |> Enum.map(fn div_tag -> Floki.text(div_tag) |> String.trim() end)

      assert progress == ["100%", "0%", "0%"]
    end
  end

  defp set_progress(section_id, resource_id, user_id, progress, revision) do
    {:ok, resource_access} =
      Core.track_access(resource_id, section_id, user_id)
      |> Core.update_resource_access(%{progress: progress})

    insert(:resource_attempt, %{
      resource_access: resource_access,
      revision: revision,
      lifecycle_state: :evaluated
    })
  end

  def remove_navigation_data(url) do
    uri = URI.parse(url)
    query_params = URI.decode_query(uri.query)
    filtered_query_params = Map.drop(query_params, ["navigation_data"])
    new_query = URI.encode_query(filtered_query_params)
    URI.to_string(%{uri | query: new_query})
  end

  defp button_has_class?(view, button_id, expected_class) do
    view
    |> render()
    |> Floki.parse_fragment!()
    |> Floki.find("##{button_id}")
    |> Floki.attribute("class")
    |> List.first()
    |> to_string()
    |> String.contains?(expected_class)
  end

  defp create_section_with_units_and_modules() do
    author = insert(:author)
    project = insert(:project, authors: [author])

    # Create pages
    page_1_resource = insert(:resource)

    page_1_revision =
      insert(:revision, %{
        resource: page_1_resource,
        resource_type_id: ResourceType.id_for_page(),
        title: "Page 1",
        slug: "page_1",
        content: %{"model" => []},
        children: [],
        objectives: %{},
        deleted: false
      })

    insert(:project_resource, %{project_id: project.id, resource_id: page_1_resource.id})

    # Create module 1
    module_1_resource = insert(:resource)

    module_1_revision =
      insert(:revision, %{
        resource: module_1_resource,
        resource_type_id: ResourceType.id_for_container(),
        title: "Module 1",
        slug: "module_1",
        content: %{},
        children: [page_1_resource.id],
        objectives: %{},
        deleted: false
      })

    insert(:project_resource, %{project_id: project.id, resource_id: module_1_resource.id})

    # Create unit 1
    unit_1_resource = insert(:resource)

    unit_1_revision =
      insert(:revision, %{
        resource: unit_1_resource,
        resource_type_id: ResourceType.id_for_container(),
        title: "Unit 1",
        slug: "unit_1",
        content: %{},
        children: [module_1_resource.id],
        objectives: %{},
        deleted: false
      })

    insert(:project_resource, %{project_id: project.id, resource_id: unit_1_resource.id})

    # Create root container
    root_resource = insert(:resource)

    root_revision =
      insert(:revision, %{
        resource: root_resource,
        resource_type_id: ResourceType.id_for_container(),
        title: "Curriculum",
        slug: "root_container",
        content: %{},
        children: [unit_1_resource.id],
        objectives: %{},
        deleted: false
      })

    insert(:project_resource, %{project_id: project.id, resource_id: root_resource.id})

    # Create publication
    publication =
      insert(:publication, %{
        project: project,
        root_resource_id: root_resource.id
      })

    # Publish all resources
    [page_1_resource, module_1_resource, unit_1_resource, root_resource]
    |> Enum.zip([page_1_revision, module_1_revision, unit_1_revision, root_revision])
    |> Enum.each(fn {resource, revision} ->
      insert(:published_resource, %{
        publication: publication,
        resource: resource,
        revision: revision,
        author: author
      })
    end)

    # Create section
    section =
      insert(:section,
        base_project: project,
        context_id: UUID.uuid4(),
        open_and_free: true,
        registration_open: true,
        type: :enrollable
      )

    {:ok, section} = Sections.create_section_resources(section, publication)

    %{
      section: section,
      page_1: %{resource_id: page_1_resource.id, revision: page_1_revision}
    }
  end
end
