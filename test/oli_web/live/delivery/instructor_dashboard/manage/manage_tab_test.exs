defmodule OliWeb.Delivery.InstructorDashboard.ManageTabTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory

  alias Lti_1p3.Roles.{ContextRoles, PlatformRoles}
  alias Oli.Accounts
  alias Oli.Delivery.Sections

  defp live_view_manage_route(section_slug) do
    ~p"/sections/#{section_slug}/manage"
  end

  describe "user" do
    test "can not access page when it is not logged in", %{conn: conn} do
      section = insert(:section)

      redirect_path =
        "/users/log_in"

      assert {:error, {:redirect, %{to: ^redirect_path}}} =
               live(conn, live_view_manage_route(section.slug))
    end
  end

  describe "student" do
    setup [:user_conn]

    test "can not access page", %{user: user, conn: conn} do
      section = insert(:section)
      Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])

      redirect_path = "/unauthorized"

      assert {:error, {:redirect, %{to: ^redirect_path}}} =
               live(conn, live_view_manage_route(section.slug))
    end
  end

  test "an LMS administrator enrolled as a learner can open Manage only within their institution",
       %{conn: conn} do
    home = insert(:section, type: :enrollable)
    other = insert(:section, type: :enrollable)
    admin = insert(:user, independent_learner: false, lti_institution_id: home.institution_id)

    {:ok, admin} =
      Accounts.Audited.sync_platform_roles(
        Oli.Auditing.Context.for_system(:provider_provisioning),
        admin.id,
        [
          PlatformRoles.get_role(:institution_administrator)
        ]
      )

    learner = ContextRoles.get_role(:context_learner)
    {:ok, _} = Sections.enroll(admin.id, home.id, [learner])
    {:ok, _} = Sections.enroll(admin.id, other.id, [learner])
    conn = log_in_user(conn, admin)

    assert {:ok, _view, _html} = live(conn, live_view_manage_route(home.slug))

    assert {:error, {:redirect, %{to: "/unauthorized"}}} =
             live(conn, live_view_manage_route(other.slug))

    {:ok, _} = Sections.enroll(admin.id, other.id, [ContextRoles.get_role(:context_instructor)])
    assert {:ok, _view, _html} = live(conn, live_view_manage_route(other.slug))
  end

  describe "instructor" do
    setup [:instructor_conn, :section_with_assessment]

    for open_and_free <- [false, true] do
      @open_and_free open_and_free
      test "hides the course URL for instructors when open_and_free is #{open_and_free}", %{
        instructor: instructor,
        conn: conn
      } do
        section = insert(:section, type: :enrollable, open_and_free: @open_and_free)
        Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

        {:ok, view, _html} = live(conn, live_view_manage_route(section.slug))

        assert has_element?(view, "label", "Course Section ID")
        refute has_element?(view, "label", "URL")
      end
    end

    test "cannot access page if not enrolled to section", %{conn: conn, section: section} do
      redirect_path = "/unauthorized"

      assert {:error, {:redirect, %{to: ^redirect_path}}} =
               live(conn, live_view_manage_route(section.slug))
    end

    test "can access page if enrolled to section", %{
      instructor: instructor,
      section: section,
      conn: conn
    } do
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, live_view_manage_route(section.slug))

      # Manage tab content gets rendered
      assert render(view) =~ " Overview of course section details"

      # Collab Space Group gets rendered
      assert render(view) =~ "Collaborative Space"
    end

    test "shows course setup recommendation for a section_created parameter",
         %{
           instructor: instructor,
           section: section,
           conn: conn
         } do
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} =
        live(conn, "#{live_view_manage_route(section.slug)}?section_created=true")

      assert has_element?(view, "#section-created-setup-card")

      assert has_element?(
               view,
               ~s{#section-created-url-cleanup[phx-hook="SectionCreatedUrlCleanup"]}
             )
    end

    test "does not show certificate settings when certificates are disabled", %{
      instructor: instructor,
      section: section,
      conn: conn
    } do
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, live_view_manage_route(section.slug))

      refute has_element?(view, "h4", "Certificate Settings")
      refute has_element?(view, "a[href='/sections/#{section.slug}/certificate_settings']")
    end

    test "shows certificate settings when certificates are enabled", %{
      instructor: instructor,
      section: section,
      conn: conn
    } do
      {:ok, section} = put_section_fields(section, %{certificate_enabled: true})
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, live_view_manage_route(section.slug))

      assert has_element?(view, "h4", "Certificate Settings")

      assert has_element?(
               view,
               "div",
               "Review certificate requirements and design. Monitor students who have been issued certificates."
             )

      assert has_element?(view, "div", "This course does produce a certificate")

      assert has_element?(
               view,
               "a[href='/sections/#{section.slug}/certificate_settings']",
               "View certificate settings"
             )
    end

    test "shows template label for sections created from a template", %{
      instructor: instructor,
      conn: conn
    } do
      template = insert(:section, type: :blueprint)

      section =
        insert(:section,
          type: :enrollable,
          blueprint_id: template.id
        )

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      {:ok, view, _html} = live(conn, live_view_manage_route(section.slug))

      assert has_element?(view, "label", "Template")
      refute has_element?(view, "label", "Product")
    end
  end

  describe "instructor deleting the section" do
    setup [:instructor_conn, :section_with_assessment]

    setup %{instructor: instructor, section: section} do
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      :ok
    end

    test "deletes a section without student data and records it", %{
      conn: conn,
      instructor: instructor,
      section: section
    } do
      {:ok, view, _html} = live(conn, live_view_manage_route(section.slug))

      render_click(view, "show_delete_modal", %{})
      render_click(view, "delete_section", %{})

      assert_redirect(view, ~p"/sections")
      assert Sections.get_section!(section.id).status == :deleted

      event =
        assert_audited(:section_deleted, section_id: section.id, actor: instructor, source: :ui)

      assert event.entity_type == :section
    end

    test "archives a section with student data and records it", %{
      conn: conn,
      instructor: instructor,
      section: section
    } do
      insert(:resource_summary, section_id: section.id)

      {:ok, view, _html} = live(conn, live_view_manage_route(section.slug))

      render_click(view, "show_delete_modal", %{})
      render_click(view, "delete_section", %{})

      assert_redirect(view, ~p"/sections")
      assert Sections.get_section!(section.id).status == :archived

      event =
        assert_audited(:section_archived, section_id: section.id, actor: instructor, source: :ui)

      assert event.changes["status"]["before"] == "active"
      assert event.changes["status"]["after"] == "archived"
      assert audit_events(:section_deleted, section_id: section.id) == []
    end
  end

  for admin_setup <- [:content_admin_conn, :account_admin_conn, :admin_conn] do
    describe "course URL visibility with #{admin_setup}" do
      setup [admin_setup]

      for open_and_free <- [false, true] do
        @open_and_free open_and_free
        test "shows the course URL when open_and_free is #{open_and_free}", %{conn: conn} do
          section = insert(:section, type: :enrollable, open_and_free: @open_and_free)

          {:ok, view, _html} = live(conn, live_view_manage_route(section.slug))

          assert has_element?(view, "label", "URL")
          assert has_element?(view, "input[value='#{url(~p"/sections/#{section.slug}")}']")
        end
      end
    end
  end

  describe "admin" do
    setup [:admin_conn]

    test "can access certificate settings when certificates are disabled", %{conn: conn} do
      section =
        insert(:section, %{certificate_enabled: false, open_and_free: true, type: :enrollable})

      {:ok, view, _html} = live(conn, live_view_manage_route(section.slug))

      assert has_element?(view, "div", "This course does not produce a certificate")

      assert has_element?(
               view,
               "a[href='/sections/#{section.slug}/certificate_settings']",
               "View certificate settings"
             )
    end
  end
end
