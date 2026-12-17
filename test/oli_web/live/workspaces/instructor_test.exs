defmodule OliWeb.Workspaces.InstructorTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.Sections

  describe "user logged in as student" do
    setup [:user_conn]

    test "can access instructor workspace", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      assert has_element?(view, "h1", "Instructor Dashboard")
      assert has_element?(view, "p", "You are not enrolled in any courses as an instructor.")
    end

    test "does not see any label on user menu", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      refute has_element?(view, "div[data-role='account label']")
    end

    test "can see product title, image and description in sections index with a link to it on instructor workspace",
         %{
           conn: conn,
           user: user
         } do
      section =
        insert(:section, %{
          open_and_free: true,
          cover_image: "https://example.com/some-image-url.png",
          description: "This is a description",
          title: "The best course ever!"
        })

      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} =
        live(conn, ~p"/workspaces/instructor?sidebar_expanded=true")

      assert render(view) =~
               ~s|style=\"background-image: url(&#39;https://example.com/some-image-url.png&#39;);\"|

      assert has_element?(view, "h5", "The best course ever!")

      assert has_element?(
               view,
               ~s{a[href="/sections/#{section.slug}/instructor_dashboard/insights/dashboard"]}
             )
    end

    test "if no cover image is set, renders default image in enrollment page on instructor workspace",
         %{
           conn: conn,
           user: user
         } do
      section = insert(:section, %{open_and_free: true})

      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      assert render(view) =~
               ~s|style=\"background-image: url(&#39;/images/course_default.png&#39;);\"|
    end

    test "can search by course name in instructor workspace", %{conn: conn, user: user} do
      section_1 = insert(:section, %{open_and_free: true, title: "The best course ever!"})
      section_2 = insert(:section, %{open_and_free: true, title: "Maths"})

      Sections.enroll(user.id, section_1.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(user.id, section_2.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      assert has_element?(view, "h5", "The best course ever!")
      assert has_element?(view, "h5", "Maths")

      view
      |> form("form[phx-change=search_section]")
      |> render_change(%{text_search: "best"})

      assert has_element?(view, "h5", "The best course ever!")
      refute has_element?(view, "h5", "Maths")

      view
      |> form("form[phx-change=search_section]")
      |> render_change(%{text_search: ""})

      assert has_element?(view, "h5", "The best course ever!")
      assert has_element?(view, "h5", "Maths")

      view
      |> form("form[phx-change=search_section]")
      |> render_change(%{text_search: "a not existing course"})

      refute has_element?(view, "h5", "The best course ever!")
      refute has_element?(view, "h5", "Maths")
    end

    test "can search by instructor name in instructor workspace", %{conn: conn, user: user} do
      section_1 = insert(:section, %{open_and_free: true, title: "The best course ever!"})
      section_2 = insert(:section, %{open_and_free: true, title: "Maths"})
      section_3 = insert(:section, %{open_and_free: true, title: "Elixir"})

      instructor_1 = insert(:user, %{name: "Lionel Messi"})
      instructor_2 = insert(:user, %{name: "Angel Di Maria"})

      Sections.enroll(user.id, section_1.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(user.id, section_2.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(user.id, section_3.id, [ContextRoles.get_role(:context_instructor)])

      Sections.enroll(instructor_1.id, section_1.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(instructor_1.id, section_2.id, [ContextRoles.get_role(:context_instructor)])

      Sections.enroll(instructor_2.id, section_2.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(instructor_2.id, section_3.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      assert has_element?(view, "h5", "The best course ever!")
      assert has_element?(view, "h5", "Maths")
      assert has_element?(view, "h5", "Elixir")

      view
      |> form("form[phx-change=search_section]")
      |> render_change(%{text_search: "messi"})

      assert has_element?(view, "h5", "The best course ever!")
      assert has_element?(view, "h5", "Maths")
      refute has_element?(view, "h5", "Elixir")

      view
      |> form("form[phx-change=search_section]")
      |> render_change(%{text_search: "maria"})

      refute has_element?(view, "h5", "The best course ever!")
      assert has_element?(view, "h5", "Maths")
      assert has_element?(view, "h5", "Elixir")

      view
      |> form("form[phx-change=search_section]")
      |> render_change(%{text_search: "a not existing instructor"})

      refute has_element?(view, "h5", "The best course ever!")
      refute has_element?(view, "h5", "Maths")
      refute has_element?(view, "h5", "Elixir")
    end

    test "only sees sections enrolled as instructor on instructor workspace", %{
      conn: conn,
      user: user
    } do
      section_1 = insert(:section, %{open_and_free: true, title: "The best course ever!"})
      section_2 = insert(:section, %{open_and_free: true, title: "Maths"})

      Sections.enroll(user.id, section_1.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(user.id, section_2.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      refute has_element?(view, "h5", "The best course ever!")
      assert has_element?(view, "h5", "Maths")
    end

    test "can not create sections on instructor worskpace when logged in as student", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      assert has_element?(
               view,
               "div[data-role='create-section-instructions']",
               "To create course sections,"
             )

      assert has_element?(view, "a[href='#']", "Create New Section")
    end

    test "can navigate between the different workspaces through the left navbar", %{
      conn: conn,
      user: user
    } do
      section_1 = insert(:section, %{open_and_free: true, title: "The best course ever!"})
      section_2 = insert(:section, %{open_and_free: true, title: "Maths"})

      Sections.enroll(user.id, section_1.id, [ContextRoles.get_role(:context_learner)])
      Sections.enroll(user.id, section_2.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, ~p"/workspaces/student")

      assert has_element?(
               view,
               "a[href='/workspaces/course_author?sidebar_expanded=true']",
               "Course Author"
             )

      assert has_element?(
               view,
               "a[href='/workspaces/instructor?sidebar_expanded=true']",
               "Instructor"
             )

      assert has_element?(
               view,
               "a[href='/workspaces/student?sidebar_expanded=true']",
               "Student"
             )

      # we are currently on the student workspace
      refute has_element?(view, "h1", "Instructor Dashboard")
      assert has_element?(view, "h2", "Courses available")

      # we go to the instructor workspace
      view
      |> element(~s{nav[id=desktop-workspace-nav-menu] a}, "Instructor")
      |> render_click()

      assert_redirected(
        view,
        ~p"/workspaces/instructor?sidebar_expanded=true"
      )

      {:ok, view, _html} =
        live(conn, ~p"/workspaces/instructor?sidebar_expanded=true")

      assert has_element?(view, "h1", "Instructor Dashboard")
      refute has_element?(view, "h2", "Courses available")

      # we go back to the student workspace
      view
      |> element(~s{nav[id=desktop-workspace-nav-menu] a}, "Student")
      |> render_click()

      assert_redirected(
        view,
        ~p"/workspaces/student?sidebar_expanded=true"
      )

      {:ok, view, _html} =
        live(conn, ~p"/workspaces/student?sidebar_expanded=true")

      refute has_element?(view, "h1", "Instructor Dashboard")
      assert has_element?(view, "h2", "Courses available")

      # we go to the course author workspace
      view
      |> element(~s{nav[id=desktop-workspace-nav-menu] a}, "Course Author")
      |> render_click()

      assert_redirected(
        view,
        ~p"/workspaces/course_author?sidebar_expanded=true"
      )
    end

    test "can see expanded/collapsed sidebar nav", %{
      conn: conn,
      user: user
    } do
      Oli.TestHelpers.update_account_fixture(user, %{can_create_sections: true})

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      assert has_element?(view, ~s{nav[id=desktop-workspace-nav-menu][aria-expanded=true]})

      labels = ["Course Author", "Instructor", "Student"]

      Enum.each(labels, fn label ->
        assert view
               |> element(~s{nav[id=desktop-workspace-nav-menu]})
               |> render() =~ label
      end)

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor?sidebar_expanded=false")

      assert has_element?(view, ~s{nav[id=desktop-workspace-nav-menu][aria-expanded=false]})

      Enum.each(labels, fn label ->
        refute has_element?(view, ~s{nav[id=desktop-workspace-nav-menu] a}, label)
      end)
    end

    test "sidebar controls expose an accessible name when collapsed", %{conn: conn, user: user} do
      Oli.TestHelpers.update_account_fixture(user, %{can_create_sections: true})

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor?sidebar_expanded=false")

      for label <- ["Course Author", "Instructor", "Student"] do
        assert has_element?(view, ~s{nav[id=desktop-workspace-nav-menu] a[aria-label="#{label}"]})
      end

      assert has_element?(
               view,
               ~s{nav[id=desktop-workspace-nav-menu] button[id="tech_support_workspace_sidebar_nav"][aria-label="Support"]}
             )

      assert has_element?(
               view,
               ~s{button[data-role="toggle sidebar"][aria-label="Expand sidebar"]}
             )
    end

    test "sidebar controls rely on visible text when expanded", %{conn: conn, user: user} do
      Oli.TestHelpers.update_account_fixture(user, %{can_create_sections: true})

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor?sidebar_expanded=true")

      refute has_element?(view, ~s{nav[id=desktop-workspace-nav-menu] a[aria-label]})

      refute has_element?(
               view,
               ~s{nav[id=desktop-workspace-nav-menu] button[id="tech_support_workspace_sidebar_nav"][aria-label]}
             )

      assert has_element?(
               view,
               ~s{nav[id=desktop-workspace-nav-menu] button[id="tech_support_workspace_sidebar_nav"]},
               "Support"
             )

      assert has_element?(
               view,
               ~s{button[data-role="toggle sidebar"][aria-label="Minimize sidebar"]}
             )
    end

    test "navbar expanded or collapsed state is kept after navigating to other menu link", %{
      conn: conn,
      user: user
    } do
      Oli.TestHelpers.update_account_fixture(user, %{can_create_sections: true})

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor?sidebar_expanded=true")

      assert has_element?(view, ~s{nav[id=desktop-workspace-nav-menu][aria-expanded=true]})

      view
      |> element(~s{nav[id=desktop-workspace-nav-menu] a}, "Student")
      |> render_click()

      assert_redirect(view, "/workspaces/student?sidebar_expanded=true")

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor?sidebar_expanded=false")

      assert has_element?(view, ~s{nav[id=desktop-workspace-nav-menu][aria-expanded=false]})

      view
      |> element(
        ~s{nav[id=desktop-workspace-nav-menu] a[id="desktop_student_workspace_nav_link"]}
      )
      |> render_click()

      assert_redirect(view, "/workspaces/student?sidebar_expanded=false")
    end
  end

  describe "user as instructor" do
    setup [:instructor_conn]

    test "can create sections on instructor worskpace when logged in", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      refute has_element?(
               view,
               "div[data-role='create-section-instructions']",
               "To create course sections,"
             )

      refute has_element?(
               view,
               "div[data-role='create-section-instructions'] button[onclick='window.showHelpModal();']",
               "contact support."
             )

      assert has_element?(view, "a[href='/sections/new']", "Create New Section")
      assert has_element?(view, "a[href='/sections/new'] svg[aria-hidden='true']")
    end

    test "hides the decorative hero graphics from assistive technology", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      assert has_element?(view, "div[aria-hidden='true'] + div h1", "Instructor Dashboard")
      assert has_element?(view, "div[aria-hidden='true'] + h1", "Instructor Dashboard")
    end

    test "sees the instructor label on user menu", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      assert has_element?(view, "div[data-role='account label']", "Instructor")
    end

    test "sees linked account email on user menu", %{conn: conn, instructor: instructor} do
      author = insert(:author)
      Oli.TestHelpers.update_account_fixture(instructor, %{author_id: author.id})

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      assert has_element?(
               view,
               "div[id='workspace-user-menu-dropdown'] div[data-role='linked-authoring-account-email']",
               author.email
             )
    end

    test "can see title, description, start date, end date and instructors in instructor workspace",
         %{
           conn: conn,
           instructor: instructor
         } do
      section =
        insert(:section, %{
          open_and_free: true,
          title: "The best course ever!",
          description: "This is a description",
          start_date: ~U[2025-01-01 00:00:00Z],
          end_date: ~U[2026-01-01 00:00:00Z]
        })

      instructor_1 = insert(:user, %{name: "Lionel Messi"})
      instructor_2 = insert(:user, %{name: "Angel Di Maria"})

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(instructor_1.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(instructor_2.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      assert has_element?(view, "h5[data-role='course-title']", "The best course ever!")
      assert has_element?(view, "p[data-role='course-description']", "This is a description")
      assert has_element?(view, "div[data-role='start-end-date']", "Jan 2025 - Jan 2026")

      assert has_element?(
               view,
               "div[data-role='instructors']",
               ~r/Instructors:\s*#{instructor.name},\s*Lionel Messi,\s*Angel Di Maria/
             )
    end

    test "constrains long descriptions within the course card padding", %{
      conn: conn,
      instructor: instructor
    } do
      description = String.duplicate("a", 300)
      section = insert(:section, open_and_free: true, description: description)

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      assert has_element?(
               view,
               "div.self-stretch.min-w-0 > p[data-role='course-description'].break-words",
               description
             )
    end
  end

  describe "user logged in as hidden instructor" do
    test "sees the hidden delivery account logout panel", %{conn: conn} do
      hidden_user =
        insert(:user,
          hidden: true,
          name: "Hidden Instructor",
          given_name: "Hidden",
          family_name: "Instructor",
          email: "hidden_instructor@example.com"
        )

      conn = log_in_user(conn, hidden_user)

      {:ok, view, _html} = live(conn, ~p"/workspaces/instructor")

      assert has_element?(
               view,
               "p",
               "You are currently logged in with a hidden delivery account:"
             )

      assert has_element?(view, "td", "hidden_instructor@example.com")
      assert has_element?(view, "a[href='/users/log_out']", "Sign out of this delivery account.")
    end
  end
end
