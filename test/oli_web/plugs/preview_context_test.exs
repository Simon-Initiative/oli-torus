defmodule OliWeb.Plugs.PreviewContextTest do
  use OliWeb.ConnCase

  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.Audited, as: AccountsAudited
  alias Oli.Accounts.{SystemRole, User}
  alias Oli.Auditing.Context, as: AuditContext
  alias Oli.Delivery.PreviewContext, as: Context
  alias Oli.Delivery.Sections
  alias OliWeb.PreviewContext
  alias OliWeb.Plugs.PreviewContext, as: PreviewContextPlug

  setup do
    admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)
    section = insert(:section, type: :enrollable)
    %{admin: admin, section: section}
  end

  defp request(path, assigns, opts \\ []) do
    conn =
      Phoenix.ConnTest.build_conn(Keyword.get(opts, :method, :get), path)
      |> Phoenix.ConnTest.init_test_session(%{})
      |> Phoenix.Controller.put_format(Keyword.get(opts, :format, "html"))

    conn =
      Enum.reduce(Keyword.get(opts, :headers, []), conn, fn {key, value}, conn ->
        Plug.Conn.put_req_header(conn, key, value)
      end)

    conn = %{conn | path_params: Keyword.get(opts, :path_params, %{})}

    assigns
    |> Enum.reduce(conn, fn {key, value}, conn -> Plug.Conn.assign(conn, key, value) end)
    |> PreviewContextPlug.call([])
  end

  defp token_for(author, section) do
    {:ok, context} = Context.establish(author, section)
    {context.preview_user, PreviewContext.sign(context)}
  end

  describe "with a valid token" do
    test "runs the request as the preview user and keeps the real learner", %{
      admin: admin,
      section: section
    } do
      learner = insert(:user)
      {preview_user, token} = token_for(admin, section)

      conn =
        request("/sections/#{section.slug}/learn?preview_ctx=#{token}", %{
          current_author: admin,
          current_user: learner,
          section: section
        })

      refute conn.halted
      assert %User{id: id} = conn.assigns.current_user
      assert id == preview_user.id
      assert conn.assigns.real_user.id == learner.id
      assert conn.assigns.preview_token == token
      assert conn.assigns.ctx.user.id == preview_user.id
    end

    test "accepts the token from the header on API requests", %{admin: admin, section: section} do
      {preview_user, token} = token_for(admin, section)

      conn =
        request(
          "/api/v1/state/course/#{section.slug}/activity_attempt/x",
          %{current_author: admin, section: section},
          method: :post,
          format: "json",
          headers: [{"x-torus-preview-context", token}]
        )

      refute conn.halted
      assert conn.assigns.current_user.id == preview_user.id
    end

    test "never writes a session token for the preview user", %{admin: admin, section: section} do
      {_preview_user, token} = token_for(admin, section)

      conn =
        request("/sections/#{section.slug}/learn?preview_ctx=#{token}", %{
          current_author: admin,
          section: section
        })

      assert get_session(conn, :user_token) == nil
      assert get_session(conn, :current_user_id) == nil
    end

    test "hands the preview token to the client instead of signing the preview user", %{
      admin: admin,
      section: section
    } do
      {_preview_user, token} = token_for(admin, section)

      conn =
        "/sections/#{section.slug}/learn?preview_ctx=#{token}"
        |> request(%{current_author: admin, current_user: insert(:user), section: section})
        |> OliWeb.Plugs.SetToken.call(nil)

      assert conn.assigns.user_token == token

      socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}}}

      {:cont, socket} =
        OliWeb.LiveSessionPlugs.SetToken.on_mount(
          :default,
          %{},
          %{},
          Phoenix.Component.assign(socket,
            current_user: conn.assigns.current_user,
            preview_token: token
          )
        )

      assert socket.assigns.user_token == token
    end

    test "keeps the token on redirects inside delivery only", %{admin: admin, section: section} do
      {_preview_user, token} = token_for(admin, section)

      redirect = fn to ->
        "/sections/#{section.slug}/learn?preview_ctx=#{token}"
        |> request(%{current_author: admin, section: section})
        |> Phoenix.Controller.redirect(to: to)
        |> redirected_to()
      end

      assert redirect.("/sections/#{section.slug}/welcome?a=1") ==
               "/sections/#{section.slug}/welcome?a=1&preview_ctx=#{token}"

      assert redirect.("/workspaces/course_author") == "/workspaces/course_author"
    end
  end

  describe "with an invalid token" do
    test "re-enters an HTML page with a fresh context after a reset", %{
      admin: admin,
      section: section
    } do
      {_old_user, token} = token_for(admin, section)

      {:ok, new_user} =
        AccountsAudited.reset_preview_user(AuditContext.for_actor(admin, source: :ui), admin)

      conn =
        request("/sections/#{section.slug}/learn?preview_ctx=#{token}", %{
          current_author: admin,
          section: section
        })

      refute conn.halted
      assert conn.assigns.current_user.id == new_user.id
      refute conn.assigns.preview_token == token
    end

    test "rejects API requests with 403 instead of using the real learner", %{
      admin: admin,
      section: section
    } do
      learner = insert(:user)
      {_old_user, token} = token_for(admin, section)

      {:ok, _new_user} =
        AccountsAudited.reset_preview_user(AuditContext.for_actor(admin, source: :ui), admin)

      conn =
        request(
          "/api/v1/page_lifecycle",
          %{current_author: admin, current_user: learner, section: section},
          method: :post,
          format: "json",
          headers: [{"x-torus-preview-context", token}]
        )

      assert conn.halted
      assert conn.status == 403
    end

    test "rejects a forged token on an HTML page without falling back", %{section: section} do
      learner = insert(:user)
      regular_author = insert(:author)

      conn =
        request("/sections/#{section.slug}/learn?preview_ctx=forged", %{
          current_author: regular_author,
          current_user: learner,
          section: section
        })

      assert conn.halted
      assert conn.status == 403
    end

    test "rejects another author's token", %{admin: admin, section: section} do
      {_preview_user, token} = token_for(admin, section)
      learner = insert(:user)
      regular_author = insert(:author)

      conn =
        request("/sections/#{section.slug}/learn?preview_ctx=#{token}", %{
          current_author: regular_author,
          current_user: learner,
          section: section
        })

      assert conn.halted
      assert conn.status == 403
    end
  end

  describe "on routes that do not load the section" do
    test "checks the token against the section in the path", %{admin: admin, section: section} do
      {preview_user, token} = token_for(admin, section)
      path = "/sections/#{section.slug}/student_dashboard/1/content?preview_ctx=#{token}"
      path_params = %{"section_slug" => section.slug}

      conn = request(path, %{current_author: admin}, path_params: path_params)

      refute conn.halted
      assert conn.assigns.current_user.id == preview_user.id

      demoted = %{admin | system_role_id: SystemRole.role_id().author}
      conn = request(path, %{current_author: demoted}, path_params: path_params)

      assert conn.halted
      assert conn.status == 403
    end

    test "rejects a stale token instead of starting a new preview", %{
      admin: admin,
      section: section
    } do
      {_old_user, token} = token_for(admin, section)

      {:ok, _new_user} =
        AccountsAudited.reset_preview_user(AuditContext.for_actor(admin, source: :ui), admin)

      conn =
        request(
          "/sections/#{section.slug}/student_dashboard/1/content?preview_ctx=#{token}",
          %{current_author: admin},
          path_params: %{"section_slug" => section.slug}
        )

      assert conn.halted
      assert conn.status == 403
    end
  end

  describe "without a token" do
    test "gives an admin with no real user the preview user", %{admin: admin, section: section} do
      conn =
        request("/sections/#{section.slug}/instructor_dashboard/overview", %{
          current_author: admin,
          section: section
        })

      refute conn.halted
      assert %User{is_preview: true} = user = conn.assigns.current_user
      assert user.preview_owner_author_id == admin.id
      assert conn.assigns.real_user == nil
      assert get_session(conn, :user_token) == nil
    end

    test "keeps a real learner on ordinary delivery routes", %{admin: admin, section: section} do
      learner = insert(:user)

      conn =
        request("/sections/#{section.slug}/learn", %{
          current_author: admin,
          current_user: learner,
          section: section
        })

      assert conn.assigns.current_user.id == learner.id
      refute Map.has_key?(conn.assigns, :preview_context)
    end

    test "uses the preview user on Instructor View routes when the real user is a learner", %{
      admin: admin,
      section: section
    } do
      learner = insert(:user)
      Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])

      conn =
        request("/sections/#{section.slug}/instructor/learn", %{
          current_author: admin,
          current_user: learner,
          section: section
        })

      assert %User{is_preview: true} = conn.assigns.current_user
      assert conn.assigns.real_user.id == learner.id
    end

    test "uses the preview user on a preview entry link when the real user is a learner", %{
      admin: admin,
      section: section
    } do
      learner = insert(:user)
      Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])

      conn =
        request(PreviewContext.entry_path("/sections/#{section.slug}"), %{
          current_author: admin,
          current_user: learner,
          section: section
        })

      assert %User{is_preview: true} = conn.assigns.current_user
      assert conn.assigns.real_user.id == learner.id
      assert is_binary(conn.assigns.preview_token)
    end

    test "never keeps a legacy session of the section's shared hidden instructor", %{
      admin: admin,
      section: section
    } do
      hidden_instructor = insert(:user, hidden: true)

      Sections.enroll(hidden_instructor.id, section.id, [
        ContextRoles.get_role(:context_instructor)
      ])

      for path <- [
            "/sections/#{section.slug}/learn",
            PreviewContext.entry_path("/sections/#{section.slug}"),
            "/sections/#{section.slug}/instructor/learn"
          ] do
        conn =
          request(path, %{
            current_author: admin,
            current_user: hidden_instructor,
            section: section
          })

        assert %User{is_preview: true} = user = conn.assigns.current_user
        assert user.preview_owner_author_id == admin.id
      end
    end

    test "keeps a real instructor on a preview entry link", %{admin: admin, section: section} do
      instructor = insert(:user)
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      conn =
        request(PreviewContext.entry_path("/sections/#{section.slug}"), %{
          current_author: admin,
          current_user: instructor,
          section: section
        })

      assert conn.assigns.current_user.id == instructor.id
      refute Map.has_key?(conn.assigns, :preview_context)
    end

    test "a preview entry link changes nothing for someone who is not an admin", %{
      section: section
    } do
      learner = insert(:user)
      Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])

      conn =
        request(PreviewContext.entry_path("/sections/#{section.slug}"), %{
          current_author: insert(:author),
          current_user: learner,
          section: section
        })

      assert conn.assigns.current_user.id == learner.id
      refute Map.has_key?(conn.assigns, :preview_context)
    end

    test "keeps a real instructor on Instructor View routes", %{admin: admin, section: section} do
      instructor = insert(:user)
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      conn =
        request("/sections/#{section.slug}/instructor/learn", %{
          current_author: admin,
          current_user: instructor,
          section: section
        })

      assert conn.assigns.current_user.id == instructor.id
    end

    test "shows an error without falling back when the preview user cannot be provisioned", %{
      admin: admin,
      section: section
    } do
      Oli.Repo.delete!(section)

      conn =
        request("/sections/#{section.slug}/instructor_dashboard/overview", %{
          current_author: admin,
          section: section
        })

      assert conn.halted
      assert conn.status == 403
      assert conn.assigns[:current_user] == nil
    end

    test "does nothing for regular authors", %{section: section} do
      conn =
        request("/sections/#{section.slug}/learn", %{
          current_author: insert(:author),
          section: section
        })

      assert conn.assigns[:current_user] == nil
      refute conn.halted
    end
  end
end
