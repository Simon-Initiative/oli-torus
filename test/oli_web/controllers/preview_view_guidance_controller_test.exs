defmodule OliWeb.PreviewViewGuidanceControllerTest do
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Oli.Accounts
  alias Oli.Accounts.User
  alias Oli.Auditing.Context
  alias OliWeb.{PreviewContext, PreviewViewGuidanceController}

  @callout "[data-preview-view-guidance]"
  @message "Switch between instructor view and student preview."

  setup [:user_conn]

  setup %{user: user} do
    [section, other_section] =
      for _ <- 1..2 do
        {:ok, section: section, unit_one_revision: _, page_revision: _, page_2_revision: _} =
          section_with_assessment(%{})

        enroll_user_to_section(user, section, :context_instructor)
        section
      end

    %{section: section, other_section: other_section}
  end

  test "shows until it is dismissed, and then stays dismissed across courses and sessions", %{
    conn: conn,
    user: user,
    section: section,
    other_section: other_section
  } do
    {:ok, view, _html} = live(conn, learn_path(section))

    assert has_element?(view, "#{@callout} #preview-view-guidance-message", @message)

    assert has_element?(
             view,
             "#{@callout} button[aria-label='Dismiss preview guidance']",
             "Dismiss"
           )

    assert has_element?(
             view,
             "#preview-view-selector-trigger[aria-describedby='preview-view-guidance-message']"
           )

    # Display alone saves nothing.
    refute dismissed?(user)
    {:ok, view, _html} = live(conn, learn_path(section))
    assert has_element?(view, @callout)

    assert conn |> post(dismiss_path(section)) |> response(204)
    assert dismissed?(user)
    event = assert_audited(:preferences_changed, actor: user, source: :ui)
    assert event.changes["preview_view_guidance_dismissed"]["after"] == true

    for {conn, section} <- [{conn, section}, {log_in_user(build_conn(), user), other_section}] do
      {:ok, view, _html} = live(conn, learn_path(section))
      assert has_element?(view, "#preview-view-selector-trigger")
      refute has_element?(view, @callout)
      refute has_element?(view, "#preview-view-selector-trigger[aria-describedby]")
    end
  end

  test "a failed write is not reported as a dismissal", %{conn: conn, user: user} do
    conn =
      conn
      |> assign(:current_user, %User{id: -1})
      |> PreviewViewGuidanceController.dismiss(%{})

    assert response(conn, 500)
    refute dismissed?(user)
  end

  test "one instructor's dismissal does not affect another instructor", %{
    conn: conn,
    section: section
  } do
    other_instructor = user_fixture()
    enroll_user_to_section(other_instructor, section, :context_instructor)

    assert conn |> post(dismiss_path(section)) |> response(204)

    {:ok, view, _html} =
      build_conn() |> log_in_user(other_instructor) |> live(learn_path(section))

    assert has_element?(view, @callout)
  end

  test "is not shown in Student Preview", %{conn: conn, section: section} do
    {:ok, view, _html} = live(conn, "/sections/#{section.slug}/learn")

    assert has_element?(view, "#instructor-preview-header[data-preview-view='student']")
    refute has_element?(view, @callout)
  end

  test "is not shown in template previews", %{conn: conn, section: section} do
    conn =
      Plug.Test.init_test_session(conn, %{
        template_preview_mode: true,
        template_preview_section_slug: section.slug
      })

    {:ok, view, _html} = live(conn, learn_path(section))

    refute has_element?(view, @callout)
  end

  test "learners cannot reach the dismissal", %{section: section} do
    student = user_fixture()
    enroll_user_to_section(student, section, :context_learner)

    conn = build_conn() |> log_in_user(student) |> post(dismiss_path(section))

    assert redirected_to(conn)
    refute dismissed?(student)
  end

  test "an admin's dismissal belongs to the preview user, so a reset shows it again", %{
    section: section
  } do
    {:ok, conn: conn, admin: admin} = admin_conn(%{conn: build_conn()})
    page = get(conn, learn_path(section))
    preview_user = page.assigns.current_user

    assert preview_user.is_preview
    assert html_response(page, 200) =~ "data-preview-view-guidance"

    assert conn
           |> put_req_header(PreviewContext.header(), page.assigns.preview_token)
           |> post(dismiss_path(section))
           |> response(204)

    assert dismissed?(preview_user)

    refute conn |> get(learn_path(section)) |> html_response(200) =~
             "data-preview-view-guidance"

    {:ok, _user} =
      Accounts.Audited.reset_preview_user(Context.for_actor(admin, source: :ui), admin)

    assert conn |> get(learn_path(section)) |> html_response(200) =~
             "data-preview-view-guidance"
  end

  defp learn_path(section), do: ~p"/sections/#{section.slug}/instructor/learn"
  defp dismiss_path(section), do: ~p"/sections/#{section.slug}/instructor/view_guidance/dismiss"

  defp dismissed?(user),
    do: Accounts.get_user_preference(user.id, :preview_view_guidance_dismissed, false)
end
