defmodule OliWeb.Components.Delivery.LayoutsTest do
  use OliWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias OliWeb.Components.Delivery.Layouts
  alias OliWeb.Common.SessionContext
  alias Oli.Delivery.Sections.Section
  alias Oli.Authoring.Course.Project
  alias Oli.Accounts.User
  alias Oli.Resources.Collaboration.CollabSpaceConfig
  alias OliWeb.Workspaces.SubMenuItem
  alias OliWeb.Workspaces.Utils, as: WorkspaceUtils

  describe "header/1" do
    test "renders header with logo if include_logo is true" do
      assigns = %{
        include_logo: true,
        instructor_view: false,
        section: %Section{id: 1, brand: nil, lti_1p3_deployment: nil},
        ctx: %SessionContext{
          user: %User{id: 1},
          browser_timezone: "America/Montevideo",
          is_liveview: true,
          author: nil,
          local_tz: "America/Montevideo"
        },
        sidebar_expanded: true,
        is_admin: true
      }

      assert render_component(&Layouts.header/1, assigns) =~ "header_logo_button"
    end

    test "renders logos with descriptive alt text" do
      assigns = %{
        include_logo: true,
        instructor_view: false,
        section: %Section{id: 1, brand: nil, lti_1p3_deployment: nil},
        ctx: %SessionContext{
          user: %User{id: 1},
          browser_timezone: "America/Montevideo",
          is_liveview: true,
          author: nil,
          local_tz: "America/Montevideo"
        },
        sidebar_expanded: true,
        is_admin: true
      }

      html = render_component(&Layouts.header/1, assigns)

      assert html =~ ~s(alt="OLI Torus logo")
    end

    test "does not offset the header in normal delivery mode" do
      assigns = %{
        include_logo: true,
        instructor_view: false,
        section: %Section{
          id: 1,
          slug: "test-section",
          title: "Test Section",
          brand: nil,
          lti_1p3_deployment: nil
        },
        ctx: %SessionContext{
          user: %User{id: 1},
          browser_timezone: "America/Montevideo",
          is_liveview: true,
          author: nil,
          local_tz: "America/Montevideo"
        },
        sidebar_expanded: true,
        is_admin: true
      }

      html = render_component(&Layouts.header/1, assigns)

      assert html =~ "top-0"
      assert html =~ "z-50"
      refute html =~ "top-20"
      refute html =~ "z-[60]"
    end

    test "offsets the header below the instructor preview banner in instructor preview mode" do
      assigns = %{
        include_logo: true,
        instructor_view: true,
        instructor_preview_return: %{path: "/sections/test-section/remix", label: "Return"},
        section: %Section{
          id: 1,
          slug: "test-section",
          title: "Test Section",
          brand: nil,
          lti_1p3_deployment: nil
        },
        ctx: %SessionContext{
          user: %User{id: 1},
          browser_timezone: "America/Montevideo",
          is_liveview: true,
          author: nil,
          local_tz: "America/Montevideo"
        },
        sidebar_expanded: true,
        is_admin: true
      }

      html = render_component(&Layouts.header/1, assigns)

      assert html =~ "top-20"
      assert html =~ "z-[60]"
    end
  end

  describe "logo_img/1" do
    test "renders workspace logos with contain sizing so aspect ratio is preserved" do
      html = render_component(&Layouts.logo_img/1, %{section: nil})

      assert html =~ "max-h-9"
      assert html =~ "max-w-full"
      assert html =~ "w-auto"
      assert html =~ "object-contain"
      refute html =~ "object-cover"
    end
  end

  describe "title/1" do
    test "renders resource title if provided" do
      assigns = %{resource_title: "Test Resource", rest: %{class: "custom-class"}}
      assert render_component(&Layouts.title/1, assigns) =~ "Test Resource"
      assert render_component(&Layouts.title/1, assigns) =~ "custom-class"
    end

    test "renders section title if provided" do
      assigns = %{
        section: %Section{title: "Test Section", brand: nil, lti_1p3_deployment: nil},
        rest: %{class: "custom-class"},
        instructor_view: false
      }

      assert render_component(&Layouts.title/1, assigns) =~ "Test Section"
      assert render_component(&Layouts.title/1, assigns) =~ "custom-class"
    end

    test "does not append '(Preview Mode)' when instructor_view is true" do
      assigns = %{
        section: %Section{title: "Test Section", brand: nil, lti_1p3_deployment: nil},
        instructor_view: true,
        rest: %{class: "custom-class"}
      }

      html = render_component(&Layouts.title/1, assigns)

      assert html =~ "Test Section"
      refute html =~ "Preview Mode"
    end

    test "renders project title if provided" do
      assigns = %{project: %Project{title: "Test Project"}, rest: %{class: "custom-class"}}
      assert render_component(&Layouts.title/1, assigns) =~ "Test Project"
      assert render_component(&Layouts.title/1, assigns) =~ "custom-class"
    end

    test "does not render anything if no title is provided" do
      assigns = %{rest: %{class: "custom-class"}}
      assert render_component(&Layouts.title/1, assigns) == "\n\n"
    end
  end

  describe "template_preview_banner/1" do
    test "renders preview banner with exit action when template preview mode is active" do
      html =
        render_component(&Layouts.template_preview_banner/1, %{
          template_preview_mode: true,
          template_preview_exit_path: "/authoring/template_preview/exit"
        })

      assert html =~ "Preview Mode"
      assert html =~ "Exit Preview"
      assert html =~ "/authoring/template_preview/exit"
      assert html =~ "bg-[#deecff]"
      assert html =~ "border-[#8ab8e5]"
    end

    test "renders the Full Course Preview banner with an Exit preview that closes the tab" do
      html =
        render_component(&Layouts.template_preview_banner/1, %{full_course_preview_mode: true})

      assert html =~ ~s(id="full-course-preview-banner")
      assert html =~ ~s(aria-labelledby="full-course-preview-label")
      assert html =~ ~s(id="full-course-preview-label")
      assert html =~ "Preview Mode"
      assert html =~ "Exit preview"
      assert html =~ ~s(type="button")
      assert html =~ ~s(onclick="window.close\(\)")
      refute html =~ "template-preview-banner"
      refute html =~ ~s(data-method="delete")
    end

    test "does not render when template preview mode is inactive" do
      assert render_component(&Layouts.template_preview_banner/1, %{
               template_preview_mode: false,
               template_preview_exit_path: nil
             }) =~ ""
    end
  end

  describe "user_given_name/1" do
    test "returns 'Guest' if user is a guest" do
      ctx = %SessionContext{
        user: %User{guest: true},
        browser_timezone: "America/Montevideo",
        is_liveview: true,
        author: nil,
        local_tz: "America/Montevideo"
      }

      assert Layouts.user_given_name(ctx) == "Guest"
    end

    test "returns user's given_name if user is present" do
      ctx = %SessionContext{
        user: %User{id: 1, given_name: "John"},
        browser_timezone: "America/Montevideo",
        is_liveview: true,
        author: nil,
        local_tz: "America/Montevideo"
      }

      assert Layouts.user_given_name(ctx) == "John"
    end
  end

  describe "user_name/1" do
    test "returns 'Guest' if user is a guest" do
      ctx = %SessionContext{
        user: %User{guest: true},
        browser_timezone: "America/Montevideo",
        is_liveview: true,
        author: nil,
        local_tz: "America/Montevideo"
      }

      assert Layouts.user_name(ctx) == "Guest"
    end

    test "returns user's name if user is present" do
      ctx = %SessionContext{
        user: %User{name: "John Doe"},
        browser_timezone: "America/Montevideo",
        is_liveview: true,
        author: nil,
        local_tz: "America/Montevideo"
      }

      assert Layouts.user_name(ctx) == "John Doe"
    end
  end

  describe "show_collab_space?/1" do
    test "returns false if config is nil" do
      assert Layouts.show_collab_space?(nil) == false
    end

    test "returns false if status is disabled" do
      assert Layouts.show_collab_space?(%CollabSpaceConfig{status: :disabled}) == false
    end

    test "returns true otherwise" do
      assert Layouts.show_collab_space?(%CollabSpaceConfig{status: :enabled}) == true
    end
  end

  describe "sidebar_nav/1" do
    test "renders mobile menu as a full-screen overlay with settings" do
      assigns = %{
        ctx: %SessionContext{
          user: %User{id: 1, name: "Test User", platform_roles: []},
          browser_timezone: "America/Montevideo",
          is_liveview: true,
          author: nil,
          local_tz: "America/Montevideo"
        },
        is_admin: false,
        section: %Section{
          id: 1,
          title: "Test Section",
          slug: "test-section",
          brand: nil,
          lti_1p3_deployment: nil
        },
        active_tab: :index,
        sidebar_expanded: true,
        notes_enabled: false,
        discussions_enabled: false,
        instructor_view: false,
        has_scheduled_resources?: false,
        notification_badges: %{}
      }

      html = render_component(&Layouts.sidebar_nav/1, assigns)

      assert html =~ ~s(id="mobile-nav-menu")
      assert html =~ "fixed"
      assert html =~ "inset-0"
      assert html =~ "h-[100dvh]"
      assert html =~ ~s(aria-label="Close menu")
      assert html =~ ~s(aria-label="Settings")
      assert html =~ "Exit Course"
    end

    test "shows the Notes link with lesson notes only on ordinary delivery, not in Instructor View" do
      assigns = %{
        ctx: %SessionContext{
          user: %User{id: 1, name: "Test User", platform_roles: []},
          browser_timezone: "America/Montevideo",
          is_liveview: true,
          author: nil,
          local_tz: "America/Montevideo"
        },
        is_admin: false,
        section: %Section{
          id: 1,
          title: "Test Section",
          slug: "test-section",
          brand: nil,
          lti_1p3_deployment: nil
        },
        active_tab: :index,
        sidebar_expanded: true,
        notes_enabled: true,
        discussions_enabled: false,
        instructor_view: false,
        has_scheduled_resources?: false,
        notification_badges: %{}
      }

      assert render_component(&Layouts.sidebar_nav/1, assigns) =~
               ~s(id="desktop_discussions_nav_link")

      refute render_component(&Layouts.sidebar_nav/1, %{assigns | instructor_view: true}) =~
               ~s(id="desktop_discussions_nav_link")

      assert render_component(&Layouts.sidebar_nav/1, %{
               assigns
               | instructor_view: true,
                 discussions_enabled: true
             }) =~ ~s(id="desktop_discussions_nav_link")
    end
  end

  describe "workspace_sidebar_nav/1" do
    test "renders mobile menu as a full-screen overlay with settings" do
      assigns = %{
        ctx: %SessionContext{
          user: %User{id: 1, name: "Test User", platform_roles: []},
          browser_timezone: "America/Montevideo",
          is_liveview: true,
          author: nil,
          local_tz: "America/Montevideo"
        },
        is_admin: false,
        active_workspace: :student,
        active_view: nil,
        sidebar_expanded: true,
        instructor_view: false,
        section: %Section{
          id: 1,
          title: "Test Section",
          slug: "test-section",
          brand: nil,
          lti_1p3_deployment: nil
        },
        resource_title: "Workspace",
        resource_slug: nil,
        show_desktop: true
      }

      html = render_component(&Layouts.workspace_sidebar_nav/1, assigns)

      assert html =~ ~s(id="mobile-nav-menu")
      assert html =~ "fixed"
      assert html =~ "inset-0"
      assert html =~ "h-[100dvh]"
      assert html =~ ~s(aria-label="Close menu")
      assert html =~ ~s(aria-label="Settings")
      assert html =~ "Exit Course"
    end

    test "renders template update badge on Publish when sidebar is expanded but submenu is collapsed" do
      assigns = %{
        hierarchy: [
          %SubMenuItem{
            text: "Publish",
            view: :author_publish,
            badge_key: :template_updates,
            children: [
              %SubMenuItem{text: "Review", view: :review, parent_view: :author_publish},
              %SubMenuItem{text: "Publish", view: :publish, parent_view: :author_publish},
              %SubMenuItem{
                text: "Templates",
                view: :products,
                parent_view: :author_publish,
                badge_key: :template_updates
              }
            ]
          }
        ],
        resource_slug: "project-slug",
        resource_title: "Project",
        active_workspace: :course_author,
        active_view: :overview,
        sidebar_expanded: true,
        notification_badges: %{template_updates: 13}
      }

      html = render_component(&WorkspaceUtils.sub_menu/1, assigns)

      assert html =~ "button_for_author_publish"
      assert html =~ ~s(id="publish_badge")
      assert html =~ ~s(id="templates_badge" class="hidden")
      assert length(Regex.scan(~r/>\s*13\s*<\/span>/, html)) == 2
    end

    test "renders template update badge on Templates when Publish submenu is expanded" do
      assigns = %{
        hierarchy: [
          %SubMenuItem{
            text: "Publish",
            view: :author_publish,
            badge_key: :template_updates,
            children: [
              %SubMenuItem{text: "Review", view: :review, parent_view: :author_publish},
              %SubMenuItem{text: "Publish", view: :publish, parent_view: :author_publish},
              %SubMenuItem{
                text: "Templates",
                view: :products,
                parent_view: :author_publish,
                badge_key: :template_updates
              }
            ]
          }
        ],
        resource_slug: "project-slug",
        resource_title: "Project",
        active_workspace: :course_author,
        active_view: :products,
        sidebar_expanded: true,
        notification_badges: %{template_updates: 13}
      }

      html = render_component(&WorkspaceUtils.sub_menu/1, assigns)

      assert html =~ "Templates"
      assert html =~ ~s(id="publish_badge" class="hidden")
      assert html =~ ~s(id="templates_badge")
      refute html =~ ~s(id="templates_badge" class="hidden")
      assert length(Regex.scan(~r/>\s*13\s*<\/span>/, html)) == 2
    end

    test "renders template update badge on Templates when Publish submenu is expanded on Review" do
      assigns = %{
        hierarchy: [
          %SubMenuItem{
            text: "Publish",
            view: :author_publish,
            badge_key: :template_updates,
            children: [
              %SubMenuItem{text: "Review", view: :review, parent_view: :author_publish},
              %SubMenuItem{text: "Publish", view: :publish, parent_view: :author_publish},
              %SubMenuItem{
                text: "Templates",
                view: :products,
                parent_view: :author_publish,
                badge_key: :template_updates
              }
            ]
          }
        ],
        resource_slug: "project-slug",
        resource_title: "Project",
        active_workspace: :course_author,
        active_view: :review,
        sidebar_expanded: true,
        notification_badges: %{template_updates: 13}
      }

      html = render_component(&WorkspaceUtils.sub_menu/1, assigns)

      assert html =~ ~s(id="publish_badge" class="hidden")
      assert html =~ ~s(id="templates_badge")
      refute html =~ ~s(id="templates_badge" class="hidden")
    end

    test "renders template update badge on Templates when Publish submenu is expanded on Publish" do
      assigns = %{
        hierarchy: [
          %SubMenuItem{
            text: "Publish",
            view: :author_publish,
            badge_key: :template_updates,
            children: [
              %SubMenuItem{text: "Review", view: :review, parent_view: :author_publish},
              %SubMenuItem{text: "Publish", view: :publish, parent_view: :author_publish},
              %SubMenuItem{
                text: "Templates",
                view: :products,
                parent_view: :author_publish,
                badge_key: :template_updates
              }
            ]
          }
        ],
        resource_slug: "project-slug",
        resource_title: "Project",
        active_workspace: :course_author,
        active_view: :publish,
        sidebar_expanded: true,
        notification_badges: %{template_updates: 13}
      }

      html = render_component(&WorkspaceUtils.sub_menu/1, assigns)

      assert html =~ ~s(id="publish_badge" class="hidden")
      assert html =~ ~s(id="templates_badge")
      refute html =~ ~s(id="templates_badge" class="hidden")
    end

    test "renders template update badge on Publish when the whole sidebar is collapsed" do
      assigns = %{
        hierarchy: [
          %SubMenuItem{
            text: "Publish",
            view: :author_publish,
            badge_key: :template_updates,
            children: [
              %SubMenuItem{text: "Review", view: :review, parent_view: :author_publish},
              %SubMenuItem{text: "Publish", view: :publish, parent_view: :author_publish},
              %SubMenuItem{
                text: "Templates",
                view: :products,
                parent_view: :author_publish,
                badge_key: :template_updates
              }
            ]
          }
        ],
        resource_slug: "project-slug",
        resource_title: "Project",
        active_workspace: :course_author,
        active_view: :overview,
        sidebar_expanded: false,
        notification_badges: %{template_updates: 13}
      }

      html = render_component(&WorkspaceUtils.sub_menu/1, assigns)

      assert html =~ "button_for_author_publish"
      assert html =~ ~s(id="publish_badge")
      refute html =~ ~s(id="publish_badge" class="hidden")
      refute html =~ ~s(id="templates_badge")
      assert Regex.match?(~r/>\s*13\s*<\/span>/, html)
      assert length(Regex.scan(~r/>\s*13\s*<\/span>/, html)) == 1
    end
  end
end
