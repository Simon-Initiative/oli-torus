defmodule OliWeb.Api.PreviewAttemptOwnerTest do
  use OliWeb.ConnCase

  import Ecto.Query, only: [from: 2]
  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.{SystemRole, User}
  alias Oli.Activities.Model.Part
  alias Oli.Delivery.Attempts.Core.{ResourceAccess, ResourceAttempt}
  alias Oli.Delivery.PreviewContext, as: Context
  alias Oli.Delivery.Sections
  alias Oli.Repo
  alias Oli.Seeder
  alias OliWeb.PreviewContext

  setup %{conn: conn} do
    admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)

    map =
      Seeder.base_project_with_resource2()
      |> Seeder.add_activity(%{title: "one"}, :activity)
      |> Seeder.create_section()
      |> Seeder.add_user(%{}, :preview_user)

    Seeder.ensure_published(map.publication.id)

    map =
      map
      |> Seeder.add_page(
        %{
          title: "page1",
          content: %{
            "model" => [
              %{
                "type" => "activity-reference",
                "activity_id" => map.activity.revision.resource_id
              }
            ]
          },
          objectives: %{"attached" => []}
        },
        :page
      )
      |> Seeder.create_section_resources()
      |> Seeder.create_resource_attempt(%{attempt_number: 1}, :preview_user, :page, :attempt)
      |> Seeder.create_activity_attempt(
        %{attempt_number: 1, transformed_model: nil},
        :activity,
        :attempt,
        :activity_attempt
      )
      |> Seeder.create_part_attempt(
        %{attempt_number: 1},
        %Part{id: "1", responses: [], hints: []},
        :activity_attempt,
        :part_attempt
      )

    # The attempts belong to the admin's preview user.
    preview_user =
      map.preview_user
      |> Ecto.Changeset.change(is_preview: true, preview_owner_author_id: admin.id)
      |> Repo.update!()

    Sections.enroll(preview_user.id, map.section.id, [
      ContextRoles.get_role(:context_instructor)
    ])

    learner = insert(:user)
    Sections.enroll(learner.id, map.section.id, [ContextRoles.get_role(:context_learner)])

    # A browser with the admin and a real learner logged in.
    conn = conn |> log_in_author(admin) |> log_in_user(learner)

    token =
      PreviewContext.sign(%Context{
        author: admin,
        preview_user: preview_user,
        section: map.section
      })

    {:ok, conn: conn, map: map, admin: admin, learner: learner, token: token}
  end

  defp with_context(conn, token),
    do: put_req_header(conn, PreviewContext.header(), token)

  defp save_active_part(conn, map) do
    patch(
      conn,
      ~p"/api/v1/state/course/#{map.section.slug}/activity_attempt/#{map.activity_attempt.attempt_guid}/part_attempt/#{map.part_attempt.attempt_guid}/active",
      %{"response" => "Hello"}
    )
  end

  describe "activity attempt endpoints" do
    test "act for the preview user with the matching context", %{
      conn: conn,
      map: map,
      learner: learner,
      token: token
    } do
      conn = conn |> with_context(token) |> save_active_part(map)

      assert %{"type" => "success"} = json_response(conn, 200)
      assert conn.assigns.current_user.id == map.preview_user.id
      refute Repo.exists?(from(a in ResourceAccess, where: a.user_id == ^learner.id))
    end

    test "act for the preview user when no real learner is logged in", %{
      admin: admin,
      map: map,
      token: token
    } do
      conn = build_conn() |> log_in_author(admin) |> with_context(token) |> save_active_part(map)

      assert %{"type" => "success"} = json_response(conn, 200)
      assert conn.assigns.current_user.id == map.preview_user.id
    end

    test "fire a hint trigger for the preview user, not the logged-in learner", %{
      conn: conn,
      map: map,
      token: token
    } do
      Repo.update!(
        Ecto.Changeset.change(map.section, triggers_enabled: true, assistant_enabled: true)
      )

      hint = %{"id" => "h1", "content" => [%{"type" => "p", "children" => [%{"text" => "Hint"}]}]}
      trigger = %{"id" => "t1", "trigger_type" => "hint", "prompt" => "Help", "ref_id" => 1}
      part = %{"id" => "1", "responses" => [], "hints" => [hint], "triggers" => [trigger]}

      Repo.update!(
        Ecto.Changeset.change(map.activity_attempt,
          transformed_model: %{"authoring" => %{"parts" => [part]}}
        )
      )

      Phoenix.PubSub.subscribe(
        Oli.PubSub,
        "trigger:#{map.preview_user.id}:#{map.section.id}:#{map.page.resource.id}"
      )

      conn
      |> with_context(token)
      |> get(
        ~p"/api/v1/state/course/#{map.section.slug}/activity_attempt/#{map.activity_attempt.attempt_guid}/part_attempt/#{map.part_attempt.attempt_guid}/hint"
      )
      |> json_response(200)

      assert_receive {:trigger, %{trigger_type: :hint}}, 2_000
    end

    test "reject a preview-owned attempt without a context instead of using the learner", %{
      conn: conn,
      map: map
    } do
      assert conn |> save_active_part(map) |> response(403)
    end

    test "reject a preview-owned attempt under another preview user's context", %{
      conn: conn,
      map: map
    } do
      other_admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      {:ok, other_context} = Context.establish(other_admin, map.section)

      conn =
        conn
        |> log_in_author(other_admin)
        |> with_context(PreviewContext.sign(other_context))

      assert conn |> save_active_part(map) |> response(403)
    end

    test "reject a bulk read that includes a preview-owned attempt", %{conn: conn, map: map} do
      conn =
        post(conn, ~p"/api/v1/state/course/#{map.section.slug}/activity_attempt", %{
          "attemptGuids" => [map.activity_attempt.attempt_guid]
        })

      assert response(conn, 403)
    end
  end

  describe "resource attempt state" do
    test "is read for the preview user with the context, and rejected without it", %{
      conn: conn,
      map: map,
      token: token
    } do
      path =
        ~p"/api/v1/state/course/#{map.section.slug}/resource_attempt/#{map.attempt.attempt_guid}"

      assert conn |> with_context(token) |> get(path) |> json_response(200)
      assert conn |> get(path) |> response(403)
    end
  end

  describe "page lifecycle" do
    test "rejects a preview-owned attempt without a context", %{conn: conn, map: map} do
      conn =
        post(conn, ~p"/api/v1/page_lifecycle", %{
          "attempt_guid" => map.attempt.attempt_guid,
          "action" => "mark_completed"
        })

      assert response(conn, 403)
    end

    test "keeps the preview context in the URL it redirects to", %{
      conn: conn,
      map: map,
      token: token
    } do
      conn =
        conn
        |> with_context(token)
        |> post(~p"/api/v1/page_lifecycle", %{
          "action" => "finalize",
          "section_slug" => map.section.slug,
          "revision_slug" => map.page.revision.slug,
          "attempt_guid" => map.attempt.attempt_guid
        })

      assert %{"redirectTo" => redirect_to} = json_response(conn, 200)
      assert redirect_to =~ "/sections/#{map.section.slug}/page/#{map.page.revision.slug}"
      assert redirect_to =~ "preview_ctx=#{token}"
    end
  end

  describe "attempts of a project preview" do
    setup %{map: map} do
      Repo.update!(Ecto.Changeset.change(map.section, type: :preview))
      :ok
    end

    test "are accepted only with that section's context", %{
      conn: conn,
      map: map,
      admin: admin,
      token: token
    } do
      other = insert(:section, type: :preview, base_project: insert(:project))
      {:ok, context} = Context.establish(admin, other)
      other_token = PreviewContext.sign(context)

      finalize = fn conn ->
        post(conn, ~p"/api/v1/page_lifecycle", %{
          "action" => "finalize",
          "section_slug" => map.section.slug,
          "revision_slug" => map.page.revision.slug,
          "attempt_guid" => map.attempt.attempt_guid
        })
      end

      # The other preview belongs to the same preview user, but it is another section.
      assert context.preview_user.id == map.preview_user.id
      assert conn |> with_context(other_token) |> finalize.() |> response(403)
      assert conn |> with_context(other_token) |> save_active_part(map) |> response(403)
      assert conn |> finalize.() |> response(403)
      assert conn |> save_active_part(map) |> response(403)
      assert Repo.get!(ResourceAttempt, map.attempt.id).lifecycle_state == :active

      assert %{"type" => "success"} =
               conn |> with_context(token) |> save_active_part(map) |> json_response(200)

      assert conn |> with_context(token) |> finalize.() |> json_response(200)
      assert Repo.get!(ResourceAttempt, map.attempt.id).lifecycle_state == :evaluated
    end
  end

  test "grades the preview user's page attempt and leaves the learner untouched", %{
    conn: conn,
    map: map,
    learner: learner,
    token: token
  } do
    conn
    |> with_context(token)
    |> post(~p"/api/v1/page_lifecycle", %{
      "action" => "finalize",
      "section_slug" => map.section.slug,
      "revision_slug" => map.page.revision.slug,
      "attempt_guid" => map.attempt.attempt_guid
    })
    |> json_response(200)

    assert %ResourceAttempt{lifecycle_state: :evaluated, date_evaluated: %DateTime{}} =
             Repo.get!(ResourceAttempt, map.attempt.id)

    assert %ResourceAccess{} =
             Repo.get_by(ResourceAccess,
               user_id: map.preview_user.id,
               section_id: map.section.id,
               resource_id: map.page.resource.id
             )

    refute Repo.exists?(from(a in ResourceAccess, where: a.user_id == ^learner.id))
  end

  describe "legacy superactivity" do
    test "rejects a preview-owned superactivity attempt without a context", %{
      conn: conn,
      map: map
    } do
      conn = get(conn, ~p"/jcourse/superactivity/context/#{map.activity_attempt.attempt_guid}")

      assert response(conn, 403)
    end
  end

  describe "section-less state API" do
    test "global state is written for the preview user", %{conn: conn, token: token, map: map} do
      conn
      |> with_context(token)
      |> put(~p"/api/v1/state", %{"key" => "value"})
      |> json_response(200)

      assert {:ok, %{"key" => "value"}} =
               Oli.Delivery.ExtrinsicState.read_global(map.preview_user.id)
    end

    test "section state is written for the preview user", %{conn: conn, token: token, map: map} do
      conn
      |> with_context(token)
      |> put(~p"/api/v1/state/course/#{map.section.slug}", %{"key" => "value"})
      |> json_response(200)

      assert {:ok, %{"key" => "value"}} =
               Oli.Delivery.ExtrinsicState.read_section(map.preview_user.id, map.section.slug)
    end
  end

  describe "after the author loses access to the section" do
    setup %{admin: admin} do
      admin
      |> Ecto.Changeset.change(system_role_id: SystemRole.role_id().author)
      |> Repo.update!()

      :ok
    end

    test "page lifecycle rejects the token and leaves the attempt active", %{
      conn: conn,
      map: map,
      token: token
    } do
      conn =
        conn
        |> with_context(token)
        |> post(~p"/api/v1/page_lifecycle", %{
          "action" => "finalize",
          "section_slug" => map.section.slug,
          "revision_slug" => map.page.revision.slug,
          "attempt_guid" => map.attempt.attempt_guid
        })

      assert response(conn, 403)

      assert %ResourceAttempt{lifecycle_state: :active} =
               Repo.get!(ResourceAttempt, map.attempt.id)
    end

    test "global state rejects the token", %{conn: conn, token: token, map: map} do
      conn = conn |> with_context(token) |> put(~p"/api/v1/state", %{"key" => "value"})

      assert response(conn, 403)
      assert {:ok, state} = Oli.Delivery.ExtrinsicState.read_global(map.preview_user.id)
      refute Map.has_key?(state, "key")
    end

    test "legacy superactivity rejects the token", %{conn: conn, map: map, token: token} do
      conn =
        conn
        |> with_context(token)
        |> get(~p"/jcourse/superactivity/context/#{map.activity_attempt.attempt_guid}")

      assert response(conn, 403)
    end
  end

  test "attempts of ordinary users are not affected", %{conn: conn, map: map} do
    Repo.update!(
      Ecto.Changeset.change(Repo.get!(User, map.preview_user.id),
        is_preview: false,
        preview_owner_author_id: nil
      )
    )

    assert conn |> save_active_part(map) |> json_response(200)
  end
end
