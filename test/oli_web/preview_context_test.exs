defmodule OliWeb.PreviewContextTest do
  use Oli.DataCase

  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.Audited, as: AccountsAudited
  alias Oli.Accounts.SystemRole
  alias Oli.Auditing.Context, as: AuditContext
  alias Oli.Delivery.PreviewContext, as: Context
  alias Oli.Delivery.Sections
  alias OliWeb.PreviewContext

  defp admin, do: insert(:author, system_role_id: SystemRole.role_id().content_admin)

  setup do
    author = admin()
    section = insert(:section, type: :enrollable)
    {:ok, context} = Context.establish(author, section)
    %{author: author, section: section, context: context, token: PreviewContext.sign(context)}
  end

  describe "sign/1 and verify/1" do
    test "round trip the author, preview user and section ids", %{context: context, token: token} do
      assert {:ok, %{author_id: author_id, preview_user_id: user_id, section_id: section_id}} =
               PreviewContext.verify(token)

      assert author_id == context.author.id
      assert user_id == context.preview_user.id
      assert section_id == context.section.id
    end

    test "reject a token without a section", %{context: context} do
      token =
        Phoenix.Token.sign(OliWeb.Endpoint, "preview context", %{
          "a" => context.author.id,
          "u" => context.preview_user.id
        })

      assert {:error, :invalid} = PreviewContext.verify(token)
    end

    test "reject a tampered token", %{token: token} do
      assert {:error, :invalid} = PreviewContext.verify(token <> "x")
      assert {:error, :invalid} = PreviewContext.verify(nil)
    end

    test "reject a token signed with another salt", %{context: context} do
      token =
        Phoenix.Token.sign(OliWeb.Endpoint, "user socket", %{
          "a" => context.author.id,
          "u" => context.preview_user.id,
          "s" => context.section.id
        })

      assert {:error, :invalid} = PreviewContext.verify(token)
    end

    test "reject a token older than 24 hours", %{context: context} do
      token =
        Phoenix.Token.sign(
          OliWeb.Endpoint,
          "preview context",
          %{"a" => context.author.id, "u" => context.preview_user.id, "s" => context.section.id},
          signed_at: System.system_time(:second) - 24 * 60 * 60 - 1
        )

      assert {:error, :expired} = PreviewContext.verify(token)
    end
  end

  describe "token_from_conn/1" do
    test "prefers the header over the query param", %{token: token} do
      conn =
        Phoenix.ConnTest.build_conn(:get, "/sections/s/learn?preview_ctx=from-query")
        |> Plug.Conn.put_req_header("x-torus-preview-context", token)
        |> Plug.Conn.fetch_query_params()

      assert PreviewContext.token_from_conn(conn) == token
    end

    test "reads the query param and ignores empty values" do
      conn =
        Phoenix.ConnTest.build_conn(:get, "/sections/s/learn?preview_ctx=from-query")
        |> Plug.Conn.fetch_query_params()

      assert PreviewContext.token_from_conn(conn) == "from-query"

      empty =
        Phoenix.ConnTest.build_conn(:get, "/sections/s/learn?preview_ctx=")
        |> Plug.Conn.fetch_query_params()

      assert PreviewContext.token_from_conn(empty) == nil
    end
  end

  describe "resolve/5 with a token" do
    test "accepts a valid token", %{author: author, section: section, token: token} do
      assert {:ok, %Context{}, ^token, :existing} =
               PreviewContext.resolve(token, author, nil, section)
    end

    test "rejects a token of another author and never falls back", %{
      section: section,
      token: token
    } do
      learner = insert(:user)

      assert {:error, :author_mismatch} =
               PreviewContext.resolve(token, admin(), learner, section)
    end

    test "re-enters an admin carrying another author's token as their own preview user", %{
      context: context,
      section: section,
      token: token
    } do
      other_admin = admin()

      assert {:ok, %Context{preview_user: preview_user}, new_token, :new} =
               PreviewContext.resolve(token, other_admin, nil, section, remint: true)

      assert preview_user.preview_owner_author_id == other_admin.id
      refute preview_user.id == context.preview_user.id
      refute new_token == token
    end

    test "rejects a token without a logged-in author", %{section: section, token: token} do
      assert {:error, :unauthorized} = PreviewContext.resolve(token, nil, nil, section)
    end

    test "rejects a stale token after a reset", %{author: author, section: section, token: token} do
      {:ok, _new_user} =
        AccountsAudited.reset_preview_user(AuditContext.for_actor(author, source: :ui), author)

      assert {:error, :stale_preview_user} = PreviewContext.resolve(token, author, nil, section)
    end

    test "re-enters with a fresh context when asked to", %{
      author: author,
      section: section,
      token: token
    } do
      {:ok, new_user} =
        AccountsAudited.reset_preview_user(AuditContext.for_actor(author, source: :ui), author)

      assert {:ok, %Context{preview_user: preview_user}, new_token, :new} =
               PreviewContext.resolve(token, author, nil, section, remint: true)

      assert preview_user.id == new_user.id
      refute new_token == token
    end

    test "does not re-enter for an unauthorized author", %{section: section, token: token} do
      author = insert(:author)

      assert {:error, :unauthorized} =
               PreviewContext.resolve(token, author, nil, section, remint: true)
    end

    test "checks a request without a section against the token's section", %{
      author: author,
      section: section,
      token: token
    } do
      assert {:ok, %Context{section: context_section}, ^token, :existing} =
               PreviewContext.resolve(token, author, nil, nil)

      assert context_section.id == section.id

      demoted = %{author | system_role_id: SystemRole.role_id().author}

      assert {:error, :unauthorized} = PreviewContext.resolve(token, demoted, nil, nil)
    end
  end

  describe "resolve/5 without a token" do
    test "establishes a context for an admin without a real user", %{author: author} do
      section = insert(:section, type: :enrollable)

      assert {:ok, %Context{preview_user: user}, token, :new} =
               PreviewContext.resolve(nil, author, nil, section)

      assert user.preview_owner_author_id == author.id
      assert {:ok, _claims} = PreviewContext.verify(token)
    end

    test "keeps a real learner outside Instructor View routes", %{
      author: author,
      section: section
    } do
      learner = insert(:user)

      assert :none = PreviewContext.resolve(nil, author, learner, section)
    end

    test "establishes a context on Instructor View routes when the real user is not an instructor",
         %{author: author, section: section} do
      learner = insert(:user)
      Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])

      assert {:ok, %Context{}, _token, :new} =
               PreviewContext.resolve(nil, author, learner, section, instructor_view: true)
    end

    test "keeps a real instructor on Instructor View routes", %{author: author, section: section} do
      instructor = insert(:user)
      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])

      assert :none =
               PreviewContext.resolve(nil, author, instructor, section, instructor_view: true)
    end

    test "does nothing for non-admin authors or without a section", %{author: author} do
      section = insert(:section, type: :enrollable)

      assert :none = PreviewContext.resolve(nil, insert(:author), nil, section)
      assert :none = PreviewContext.resolve(nil, nil, nil, section)
      assert :none = PreviewContext.resolve(nil, author, nil, nil)
    end
  end

  describe "project preview sections" do
    setup do
      author = insert(:author)
      project = insert(:project, authors: [author])
      preview = insert(:section, type: :preview, base_project: project)
      %{member: author, preview: preview}
    end

    test "start a context for the logged-in author, whoever else is logged in", %{
      member: member,
      preview: preview
    } do
      for real_user <- [nil, insert(:user)] do
        assert {:ok, context, _token, :new} =
                 PreviewContext.resolve(nil, member, real_user, preview, remint: true)

        assert context.preview_user.preview_owner_author_id == member.id
      end
    end

    @tag capture_log: true
    test "reject a missing context when a page cannot start one", %{
      member: member,
      preview: preview
    } do
      learner = insert(:user)
      Sections.enroll(learner.id, preview.id, [ContextRoles.get_role(:context_learner)])

      assert {:error, :missing_context} = PreviewContext.resolve(nil, member, learner, preview)

      assert {:error, :unauthorized} =
               PreviewContext.resolve(nil, nil, learner, preview, remint: true)

      assert {:error, :unauthorized} =
               PreviewContext.resolve(nil, insert(:author), learner, preview, remint: true)
    end

    @tag capture_log: true
    test "only accept a token issued for the same section", %{member: member, preview: preview} do
      other_project = insert(:project, authors: [member])
      other = insert(:section, type: :preview, base_project: other_project)
      {:ok, context} = Context.establish(member, other)
      token = PreviewContext.sign(context)

      assert {:ok, _context} = PreviewContext.validate(token, member, other)
      assert {:error, :section_mismatch} = PreviewContext.validate(token, member, preview)

      assert {:ok, %{section: %{id: id}}, new_token, :new} =
               PreviewContext.resolve(token, member, nil, preview, remint: true)

      assert id == preview.id
      refute new_token == token
    end
  end

  describe "with_token/2" do
    test "sets the param and keeps the rest of the query" do
      assert PreviewContext.with_token(
               "http://localhost/sections/s/learn?a=1&preview_ctx=old",
               "new"
             ) ==
               "/sections/s/learn?a=1&preview_ctx=new"

      assert PreviewContext.with_token("/sections/s/learn", "t") ==
               "/sections/s/learn?preview_ctx=t"
    end

    test "keeps the fragment" do
      assert PreviewContext.with_token("/sections/s/lesson/p?a=1#part-2", "t") ==
               "/sections/s/lesson/p?a=1&preview_ctx=t#part-2"
    end
  end

  describe "entry_path/1 and entry_requested?/1" do
    test "marks a delivery path as a preview entry and keeps its query" do
      path = PreviewContext.entry_path("/sections/s?return_to=%2Fsections%2Fs%2Fmanage")

      assert path == "/sections/s?preview_entry=true&return_to=%2Fsections%2Fs%2Fmanage"
      assert PreviewContext.entry_requested?(URI.decode_query(URI.parse(path).query))
    end

    test "ordinary params are not a preview entry" do
      refute PreviewContext.entry_requested?(%{})
      refute PreviewContext.entry_requested?(%{"preview_entry" => "false"})
    end
  end
end
