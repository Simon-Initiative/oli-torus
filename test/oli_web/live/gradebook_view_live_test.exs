defmodule OliWeb.GradebookViewLiveTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory

  defp live_view_gradebook_view_route(section_slug) do
    Routes.live_path(
      OliWeb.Endpoint,
      OliWeb.Grades.GradebookView,
      section_slug
    )
  end

  describe "user cannot access when is not logged in" do
    setup [:section_with_assessment]

    test "redirects to login page when accessing the gradebook view", %{
      conn: conn,
      section: section
    } do
      redirect_path = "/users/log_in"

      {:error, {:redirect, %{to: ^redirect_path}}} =
        live(conn, live_view_gradebook_view_route(section.slug))
    end
  end

  describe "user cannot access when is logged in as an author but is not a system admin" do
    setup [:author_conn, :section_with_assessment]

    test "redirects to login page when accessing the student view", %{
      conn: conn,
      section: section
    } do
      conn = get(conn, live_view_gradebook_view_route(section.slug))

      redirect_path = "/users/log_in"

      assert conn
             |> get(live_view_gradebook_view_route(section.slug))
             |> html_response(302) =~
               "<html><body>You are being <a href=\"#{redirect_path}\">redirected</a>.</body></html>"
    end
  end

  describe "gradebook view" do
    setup [:admin_conn, :section_with_assessment]

    test "historical assessment scores and the downloaded CSV use the same enrollment status", %{
      conn: conn,
      section: section,
      page_revision: page
    } do
      user =
        insert(:user,
          sub: "=1+1",
          name: "Historical Learner",
          given_name: "Historical",
          family_name: "Learner"
        )

      enroll_user_to_section(user, section, :context_learner)

      Oli.Delivery.Sections.get_enrollment(section.slug, user.id)
      |> Ecto.Changeset.change(status: :unenrolled)
      |> Oli.Repo.update!()

      insert(:resource_access,
        user: user,
        section: section,
        resource: page.resource,
        score: 87.0,
        out_of: 100.0
      )

      {:ok, view, _} = live(conn, live_view_gradebook_view_route(section.slug))
      refute has_element?(view, "tr[phx-value-id='#{user.id}']")
      view |> form("form[phx-change=enrollment_status]", status: "unenrolled") |> render_change()
      assert has_element?(view, "tr[phx-value-id='#{user.id}']", "Unenrolled")
      assert has_element?(view, "tr[phx-value-id='#{user.id}']", "87")

      href =
        view
        |> element("a[download='gradebook.csv']")
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.attribute("href")
        |> hd()

      csv = conn |> get(href) |> response(200)
      assert csv =~ "Unenrolled"
      assert csv =~ user.email
      assert csv =~ "87"
      assert csv =~ "'=1+1"

      refute conn |> get(~p"/sections/#{section.slug}/grades/export") |> response(200) =~
               user.email

      view |> form("form[phx-change=enrollment_status]", status: "all") |> render_change()
      assert has_element?(view, "tr[phx-value-id='#{user.id}']", "Unenrolled")
    end

    scores_expected_format = %{
      100.334 => 100.33,
      119.336 => 119.34,
      62.889 => 62.89,
      60.33333 => 60.33,
      90.10 => 90.10,
      120 => 120.0,
      0.0 => 0.0,
      0 => 0.0
    }

    for {score, expected_score} <- scores_expected_format do
      @score score
      @expected_score expected_score
      @out_of 120.0

      test "loads gradebook view table data correctly with score: #{score}", %{
        conn: conn,
        section: section,
        page_revision: page_revision
      } do
        user = insert(:user)
        enroll_user_to_section(user, section, :context_learner)

        resource_access =
          insert(:resource_access,
            user: user,
            resource: page_revision.resource,
            section: section,
            score: @score,
            out_of: @out_of
          )

        insert(:resource_attempt, resource_access: resource_access)

        {:ok, view, _html} = live(conn, live_view_gradebook_view_route(section.slug))

        rendered_html =
          view
          |> element(
            "tr[phx-value-id='#{user.id}'] a[href=\"/sections/#{section.slug}/progress/#{user.id}/#{page_revision.resource.id}\"]"
          )
          |> render()

        assert rendered_html =~ "#{@expected_score}"
        assert rendered_html =~ "/#{@out_of}"
      end
    end

    test "table has classes to ensure overflow", %{conn: conn} do
      %{section: section} = create_project_with_n_scored_pages(conn, 30)

      user = insert(:user, %{family_name: "James", given_name: "LeBron"})
      enroll_user_to_section(user, section, :context_learner)

      {:ok, view, _html} = live(conn, live_view_gradebook_view_route(section.slug))

      # Check that the table is rendered with a horizontal scroll bar
      assert view
             |> element(~s(table[class="overflow-x-scroll block scrollbar"]))
    end
  end
end
