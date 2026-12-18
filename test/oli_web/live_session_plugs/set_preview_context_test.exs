defmodule OliWeb.LiveSessionPlugs.SetPreviewContextTest do
  use OliWeb.ConnCase

  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.Audited, as: AccountsAudited
  alias Oli.Accounts.PreviewUsers
  alias Oli.Auditing.Context, as: AuditContext
  alias Oli.Delivery.PreviewContext, as: Context
  alias Oli.Delivery.Sections
  alias OliWeb.PreviewContext

  setup [:admin_conn, :section_with_assessment]

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp learner_in(section) do
    learner = insert(:user)
    Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])
    Sections.mark_section_visited_for_student(section, learner)
    learner
  end

  defp token_for(admin, section) do
    {:ok, context} = Context.establish(admin, section)
    {context.preview_user, PreviewContext.sign(context)}
  end

  test "an admin without a real user enters Instructor View as their preview user and keeps the token in the URL",
       %{conn: conn, admin: admin, section: section} do
    {:ok, view, _html} = live(conn, ~p"/sections/#{section.slug}/instructor/learn")

    {:ok, preview_user} = PreviewUsers.resolve_preview_user(admin)
    %{current_user: user, preview_token: token} = assigns(view)
    assert user.id == preview_user.id
    assert Sections.is_instructor?(preview_user, section.slug)

    # The token was patched into the URL, so the view switch link keeps it.
    assert assigns(view).preview_switch_path =~ "preview_ctx=#{token}"
  end

  test "a learner tab and a preview tab of the same section run as different users", %{
    conn: conn,
    admin: admin,
    section: section
  } do
    learner = learner_in(section)
    conn = log_in_user(conn, learner)
    {preview_user, token} = token_for(admin, section)

    {:ok, learner_tab, _html} = live(conn, ~p"/sections/#{section.slug}/learn")

    {:ok, preview_tab, _html} =
      live(conn, ~p"/sections/#{section.slug}/learn?preview_ctx=#{token}")

    assert assigns(learner_tab).current_user.id == learner.id
    assert assigns(learner_tab).preview_token == nil

    assert assigns(preview_tab).current_user.id == preview_user.id
    assert assigns(preview_tab).real_user.id == learner.id
    assert assigns(preview_tab).ctx.user.id == preview_user.id
  end

  test "an admin with a real learner gets the preview user in Instructor View", %{
    conn: conn,
    admin: admin,
    section: section
  } do
    learner = learner_in(section)

    {:ok, view, _html} =
      conn
      |> log_in_user(learner)
      |> live(~p"/sections/#{section.slug}/instructor/learn")

    {:ok, preview_user} = PreviewUsers.resolve_preview_user(admin)
    %{current_user: user, real_user: real_user} = assigns(view)
    assert user.id == preview_user.id
    assert real_user.id == learner.id
  end

  test "reconnects with the token from the connect params", %{
    conn: conn,
    admin: admin,
    section: section
  } do
    learner = learner_in(section)
    {preview_user, token} = token_for(admin, section)

    {:ok, view, _html} =
      conn
      |> log_in_user(learner)
      |> put_connect_params(%{"preview_ctx" => token})
      |> live(~p"/sections/#{section.slug}/learn")

    assert assigns(view).current_user.id == preview_user.id
    assert assigns(view).preview_switch_path =~ "preview_ctx=#{token}"
  end

  test "rejects a forged or foreign token on connect instead of using the learner", %{
    admin: admin,
    section: section
  } do
    learner = learner_in(section)
    {_preview_user, admin_token} = token_for(admin, section)
    conn = build_conn() |> log_in_author(insert(:author)) |> log_in_user(learner)

    for token <- ["forged", admin_token] do
      assert {:error, {:redirect, %{to: "/unauthorized"}}} =
               conn
               |> put_connect_params(%{"preview_ctx" => token})
               |> live(~p"/sections/#{section.slug}/learn")
    end
  end

  test "re-enters with the replacement preview user after a reset", %{
    conn: conn,
    admin: admin,
    section: section
  } do
    {_old_user, token} = token_for(admin, section)

    {:ok, new_user} =
      AccountsAudited.reset_preview_user(AuditContext.for_actor(admin, source: :ui), admin)

    {:ok, view, _html} = live(conn, ~p"/sections/#{section.slug}/learn?preview_ctx=#{token}")

    assert assigns(view).current_user.id == new_user.id
    refute assigns(view).preview_token == token
  end

  test "a template author without a real user enters the template as their preview user", %{
    section: section
  } do
    author = insert(:author)
    insert(:author_project, author_id: author.id, project_id: section.base_project_id)
    {:ok, template} = Sections.update_section(section, %{type: :blueprint})
    {preview_user, token} = token_for(author, template)

    conn = log_in_author(build_conn(), author)

    # The preview user is a new learner, so it is sent to the welcome page with the token.
    assert {:error, {:redirect, %{to: welcome_path}}} =
             live(conn, ~p"/sections/#{template.slug}/learn?preview_ctx=#{token}")

    assert welcome_path ==
             PreviewContext.with_token(~p"/sections/#{template.slug}/welcome", token)

    {:ok, view, _html} = live(conn, welcome_path)

    assert assigns(view).current_user.id == preview_user.id
    assert assigns(view).real_user == nil
  end

  test "an ordinary instructor keeps their identity in Instructor View", %{section: section} do
    instructor = insert(:user)
    Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

    {:ok, view, _html} =
      build_conn()
      |> log_in_user(instructor)
      |> live(~p"/sections/#{section.slug}/instructor/learn")

    assert assigns(view).current_user.id == instructor.id
    assert assigns(view).preview_token == nil
  end
end
