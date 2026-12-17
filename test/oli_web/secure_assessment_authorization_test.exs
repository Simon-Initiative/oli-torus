defmodule OliWeb.SecureAssessmentAuthorizationTest do
  use OliWeb.ConnCase, async: false
  import Phoenix.LiveViewTest, only: [live: 1, live: 2]
  import Oli.Factory
  alias Oli.Accounts
  alias Oli.Delivery.SecureAssessments, as: Policy
  alias Oli.Delivery.SecureAssessments.Scope
  alias Oli.Delivery.Sections.SectionResourceDepot
  alias OliWeb.LiveSessionPlugs.SecureAssessment, as: LiveBoundary
  alias OliWeb.Plugs.SecureAssessment, as: Boundary

  setup do
    previous_support = Application.fetch_env(:oli, :supports_secure_delivery)
    Application.put_env(:oli, :supports_secure_delivery, true)

    on_exit(fn ->
      case previous_support do
        {:ok, value} -> Application.put_env(:oli, :supports_secure_delivery, value)
        :error -> Application.delete_env(:oli, :supports_secure_delivery)
      end
    end)

    user = insert(:user)
    section = insert(:section)
    revision = insert(:revision, graded: true)

    sr =
      insert(:section_resource,
        section: section,
        resource_id: revision.resource_id,
        revision_id: revision.id,
        revision_slug: revision.slug,
        graded: true,
        resource_type_id: Oli.Resources.ResourceType.id_for_page(),
        secure_delivery: true
      )

    access = insert(:resource_access, section: section, user: user, resource: revision.resource)
    attempt = insert(:resource_attempt, resource_access: access, revision: revision)
    activity = insert(:activity_attempt, resource_attempt: attempt)
    scope = %Scope{section_id: section.id, resource_id: revision.resource_id}
    normal_token = Accounts.generate_user_session_token(user)
    secure_token = Accounts.generate_user_session_token(user, scope: scope)
    {:ok, normal} = Accounts.get_user_session(normal_token)
    {:ok, secure} = Accounts.get_user_session(secure_token)

    %{
      user: user,
      section: section,
      revision: revision,
      sr: sr,
      attempt: attempt,
      activity: activity,
      scope: scope,
      normal: normal,
      secure: secure,
      normal_token: normal_token,
      secure_token: secure_token
    }
  end

  test "secure assessment entry defers course onboarding and required surveys", c do
    Oli.Delivery.Sections.enroll(c.user.id, c.section.id, [
      Lti_1p3.Roles.ContextRoles.get_role(:context_learner)
    ])

    conn =
      c.conn
      |> init_test_session(%{})
      |> assign(:current_user, c.user)
      |> assign(:section, %{c.section | required_survey_resource_id: c.revision.resource_id})
      |> assign(:user_session, c.secure)

    assert OliWeb.Plugs.EnsureUserSectionVisit.call(conn, []) == conn
    assert Oli.Plugs.ForceRequiredSurvey.call(conn, []) == conn
    refute get_session(conn, "visited_sections")
    refute get_session(conn, "completed_section_surveys")

    ordinary = assign(conn, :user_session, c.normal)

    assert redirected_to(OliWeb.Plugs.EnsureUserSectionVisit.call(ordinary, [])) ==
             "/sections/#{c.section.slug}/welcome"
  end

  test "secure consent permits only a return to the scoped assessment", c do
    return_to = "/sections/#{c.section.slug}/page/#{c.revision.slug}"

    for action <- [:show_research_consent, :research_consent] do
      assert :ok =
               Boundary.check(c.secure, OliWeb.DeliveryController, action, %{
                 "user_return_to" => return_to
               })

      for destination <- [
            nil,
            "/sections",
            "/research_consent",
            "https://example.com" <> return_to
          ] do
        assert {:error, :secure_resource_mismatch} =
                 Boundary.check(c.secure, OliWeb.DeliveryController, action, %{
                   "user_return_to" => destination
                 })
      end

      other = insert(:revision, graded: true)

      insert(:section_resource,
        section: c.section,
        resource_id: other.resource_id,
        revision_id: other.id
      )

      assert {:error, :secure_resource_mismatch} =
               Boundary.check(c.secure, OliWeb.DeliveryController, action, %{
                 "user_return_to" => "/sections/#{c.section.slug}/page/#{other.slug}"
               })
    end
  end

  test "a restriction page issues a usable CSRF token for secure exit", c do
    Plug.CSRFProtection.delete_csrf_token()

    conn =
      c.conn
      |> init_test_session(%{user_token: c.secure_token})
      |> Plug.Conn.put_private(:plug_skip_csrf_protection, false)
      |> get("/workspaces/student")

    body = html_response(conn, 403)
    assert body =~ "Exit assessment"

    [token] =
      body
      |> Floki.parse_document!()
      |> Floki.find("input[name=_csrf_token]")
      |> Floki.attribute("value")

    exited =
      conn
      |> recycle()
      |> Plug.Conn.put_private(:plug_skip_csrf_protection, false)
      |> post("/secure-assessment/exit", %{"_csrf_token" => token})

    assert redirected_to(exited) == "/secure-assessment/signed-out"
    assert {:error, :unauthenticated} = Accounts.get_user_session(c.secure_token)
  end

  test "a secure learner can submit required consent and return to the assessment", c do
    Oli.Repo.update!(Ecto.Changeset.change(c.section.institution, research_consent: :oli_form))
    Oli.Repo.update!(Ecto.Changeset.change(c.user, research_opt_out: nil))
    return_to = "/sections/#{c.section.slug}/page/#{c.revision.slug}"
    Plug.CSRFProtection.delete_csrf_token()

    conn =
      c.conn
      |> init_test_session(%{user_token: c.secure_token})
      |> Plug.Conn.put_private(:plug_skip_csrf_protection, false)
      |> get("/research_consent", %{"user_return_to" => return_to})

    body = html_response(conn, 200)
    assert body =~ "Online Consent Form"

    [token] =
      body
      |> Floki.parse_document!()
      |> Floki.find("input[name=_csrf_token]")
      |> Floki.attribute("value")

    submitted =
      conn
      |> recycle()
      |> Plug.Conn.put_private(:plug_skip_csrf_protection, false)
      |> post("/research_consent", %{
        "_csrf_token" => token,
        "consent" => "false",
        "user_return_to" => return_to
      })

    assert redirected_to(submitted) == return_to
    assert Oli.Repo.reload!(c.user).research_opt_out
    assert {:ok, %{scope: scope}} = Accounts.get_user_session(c.secure_token)
    assert scope == c.scope
  end

  test "ordinary page and attempt entry requires secure admission", c do
    p = %{"section_slug" => c.section.slug, "revision_slug" => c.revision.slug}

    assert {:error, :secure_launch_required} =
             Boundary.check(c.normal, OliWeb.PageDeliveryController, :page, p)

    assert {:error, :secure_launch_required} =
             Boundary.check(nil, OliWeb.PageDeliveryController, :page, p)

    assert :ok = Boundary.check(c.secure, OliWeb.PageDeliveryController, :page, p)

    assert {:error, :review_not_allowed} =
             Boundary.check(c.normal, OliWeb.Api.AttemptController, :bulk_retrieve, %{
               "section_slug" => c.section.slug,
               "attemptGuids" => [c.activity.attempt_guid]
             })
  end

  test "section depot detects secure graded pages without materializing all graded pages", c do
    assert SectionResourceDepot.has_secure_graded_pages?(c.section.id)

    Oli.Repo.update!(Ecto.Changeset.change(c.sr, secure_delivery: false))

    Oli.Delivery.DepotCoordinator.clear_synchronously(
      SectionResourceDepot.depot_desc(),
      c.section.id
    )

    refute SectionResourceDepot.has_secure_graded_pages?(c.section.id)
  end

  test "section boundary resolves the section slug when no Section was assigned", c do
    path = "/sections/#{c.section.slug}/page/#{c.revision.slug}"

    conn =
      c.conn
      |> Map.put(:request_path, path)
      |> Map.put(:params, %{
        "_format" => "html",
        "section_slug" => c.section.slug,
        "revision_slug" => c.revision.slug
      })
      |> Plug.Conn.assign(:user_session, c.normal)
      |> Boundary.call(:section)

    assert conn.status == 403
  end

  test "disabled support skips ordinary checks but confines an existing scoped session", c do
    Application.put_env(:oli, :supports_secure_delivery, false)
    path = "/sections/#{c.section.slug}/page/#{c.revision.slug}"

    ordinary =
      c.conn
      |> init_test_session(%{user_token: c.normal_token})
      |> get(path)

    refute ordinary.status == 403

    scoped =
      c.conn
      |> recycle()
      |> init_test_session(%{user_token: c.secure_token})
      |> get("/authors/settings")

    assert html_response(scoped, 403) =~ "Assessment access restricted"
  end

  test "parent-attempt model parameters do not unlock unfinished provider adapters", c do
    params = %{
      "section_slug" => c.section.slug,
      "activity_id" => to_string(c.activity.resource_id),
      "activity_attempt_guid" => c.activity.attempt_guid,
      "resource_attempt_guid" => c.attempt.attempt_guid
    }

    assert {:error, _} =
             Boundary.check(c.secure, OliWeb.Api.LtiController, :launch_details, params)

    assert {:error, _} =
             Boundary.check(c.normal, OliWeb.Api.LtiController, :launch_details, params)

    assert {:error, _} =
             Boundary.check(
               c.secure,
               OliWeb.Api.DirectedDiscussionController,
               :index,
               Map.put(params, "resource_id", c.activity.resource_id)
             )
  end

  test "explicit exit is current-token-only, idempotent and does not finish an attempt", c do
    other_secure = Accounts.generate_user_session_token(c.user, scope: c.scope)
    other_topic = "users_sessions:#{Base.url_encode64(other_secure)}"
    live_topic = "users_sessions:#{Base.url_encode64(c.secure_token)}"
    OliWeb.Endpoint.subscribe(other_topic)
    OliWeb.Endpoint.subscribe(live_topic)
    original_attempt = Oli.Repo.reload!(c.attempt)

    conn =
      c.conn
      |> init_test_session(%{user_token: c.secure_token, user_live_socket_id: live_topic})
      |> post("/secure-assessment/exit", %{return_to: "/sections/anything"})

    assert redirected_to(conn) == "/secure-assessment/signed-out"
    refute get_session(conn, :user_token)
    assert {:error, :unauthenticated} = Accounts.get_user_session(c.secure_token)
    assert_receive %Phoenix.Socket.Broadcast{topic: ^live_topic, event: "disconnect"}
    refute_receive %Phoenix.Socket.Broadcast{topic: ^other_topic, event: "disconnect"}
    assert {:ok, %{scope: nil}} = Accounts.get_user_session(c.normal_token)
    assert {:ok, _} = Accounts.get_user_session(other_secure)
    assert Oli.Repo.reload!(c.attempt) == original_attempt
    repeated = recycle(conn) |> post("/secure-assessment/exit")
    assert redirected_to(repeated) == "/secure-assessment/signed-out"
    body = recycle(repeated) |> get("/secure-assessment/signed-out") |> html_response(200)
    assert body =~ "Assessment session ended"
    refute body =~ Base.url_encode64(c.secure_token)
  end

  test "exit after finalization leaves result unchanged and ordinary logout cannot choose a secure return target",
       c do
    attempt =
      c.attempt
      |> Ecto.Changeset.change(lifecycle_state: :evaluated)
      |> Oli.Repo.update!()
      |> Oli.Repo.reload!()

    conn =
      c.conn
      |> init_test_session(%{user_token: c.secure_token})
      |> delete("/users/log_out", %{request_path: "/sections/elsewhere"})

    assert redirected_to(conn) == "/secure-assessment/signed-out"
    assert Oli.Repo.reload!(attempt) == attempt
    assert {:ok, %{scope: nil}} = Accounts.get_user_session(c.normal_token)
  end

  test "explicit exit requires CSRF protection", c do
    assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
      c.conn
      |> init_test_session(%{user_token: c.secure_token})
      |> Plug.Conn.put_private(:plug_skip_csrf_protection, false)
      |> post("/secure-assessment/exit")
    end

    assert {:ok, _} = Accounts.get_user_session(c.secure_token)
  end

  test "secure installation clears remember-me and ordinary replacement leaves old authority independent",
       c do
    conn =
      c.conn |> init_test_session(%{}) |> OliWeb.UserAuth.install_session(c.user, c.secure_token)

    assert %{max_age: 0} = conn.resp_cookies["_oli_web_user_remember_me"]
    assert get_session(conn, :user_token) == c.secure_token
    ordinary = OliWeb.UserAuth.create_session(conn, c.user)
    assert {:ok, %{scope: nil}} = Accounts.get_user_session(get_session(ordinary, :user_token))
    assert {:ok, %{scope: scope}} = Accounts.get_user_session(c.secure_token)
    assert scope == c.scope
  end

  test "current token only controls confinement, never other ordinary sessions", c do
    assert :ok = Boundary.check(c.normal, OliWeb.PageDeliveryController, :index, %{})

    assert {:error, :secure_resource_mismatch} =
             Boundary.check(c.secure, OliWeb.PageDeliveryController, :index, %{})

    Oli.TestHelpers.delete_user_session_token_fixture(c.secure_token)
    assert {:ok, %{scope: nil}} = Accounts.get_user_session(c.normal_token)
    assert {:error, :unauthenticated} = Accounts.get_user_session_by_id(c.secure.token_id)
  end

  test "author login mounts with a deleted learner token", c do
    Oli.TestHelpers.delete_user_session_token_fixture(c.normal_token)

    conn = init_test_session(c.conn, %{user_token: c.normal_token, current_user_id: c.user.id})
    assert {:ok, _view, html} = live(conn, ~p"/authors/log_in")
    assert html =~ "Sign in"
  end

  test "an expired learner token leaves an authenticated author able to open settings", c do
    Oli.Accounts.UserToken
    |> Oli.Repo.get!(c.normal.token_id)
    |> Ecto.Changeset.change(inserted_at: DateTime.add(DateTime.utc_now(:second), -61, :day))
    |> Oli.Repo.update!()

    conn = c.conn |> log_in_author(author_fixture()) |> put_session(:user_token, c.normal_token)
    assert {:ok, _view, html} = live(conn, ~p"/authors/settings")
    assert html =~ "Change Password"
  end

  test "a revoked assessment session cannot reopen its protected lesson", c do
    Oli.TestHelpers.delete_user_session_token_fixture(c.secure_token)

    conn =
      c.conn
      |> init_test_session(%{user_token: c.secure_token, current_user_id: c.user.id})
      |> get("/sections/#{c.section.slug}/lesson/#{c.revision.slug}")

    assert html_response(conn, 403) =~ "Assessment access restricted"
    refute conn.assigns.current_user
  end

  test "a simultaneous author cookie does not bypass scoped navigation", c do
    conn =
      c.conn
      |> log_in_author(insert(:author))
      |> put_session(:user_token, c.secure_token)
      |> get("/authors/settings")

    assert html_response(conn, 403) =~ "Assessment access restricted"
    assert {:ok, %{scope: nil}} = Accounts.get_user_session(c.normal_token)
  end

  test "canonical ownership and pinned revision cannot be overridden", c do
    assert {:ok, [target]} = Policy.resolve_attempts(:activity, [c.activity.attempt_guid])
    assert target.revision_id == c.attempt.revision_id
    assert target.activity_revision_id == c.activity.revision_id
    assert {:error, :not_found} = Policy.authorize(c.scope, insert(:user).id, :save, target)

    assert {:error, :not_found} =
             Policy.authorize_batch(c.scope, c.user.id, :save, [target], %{
               resource_attempt_guid: "another-parent"
             })

    assert {:error, :secure_resource_mismatch} =
             Policy.authorize(
               %Scope{section_id: c.section.id, resource_id: insert(:resource).id},
               c.user.id,
               :save,
               target
             )
  end

  test "batch validation rejects missing, duplicate and excessive identifiers", c do
    guid = c.activity.attempt_guid
    assert {:error, :not_found} = Policy.resolve_attempts(:activity, [guid, "unknown"])
    assert {:error, :invalid_batch} = Policy.resolve_attempts(:activity, [guid, guid], true)

    assert {:error, :invalid_batch} =
             Policy.resolve_attempts(:activity, List.duplicate(guid, 101))

    assert {:error, :invalid_batch} = Policy.resolve_attempts(:activity, [nil])
    assert {:ok, [_]} = Policy.resolve_attempts(:activity, [guid, guid])
  end

  test "protected attempt existence checks each attempt kind", c do
    part = insert(:part_attempt, activity_attempt: c.activity)

    assert Policy.protected_attempts?(:resource, ["missing", c.attempt.attempt_guid])
    assert Policy.protected_attempts?(:activity, ["missing", c.activity.attempt_guid])
    assert Policy.protected_attempts?(:part, ["missing", part.attempt_guid])
    refute Policy.protected_attempts?(:resource, ["missing"])

    Oli.Repo.update!(Ecto.Changeset.change(c.sr, secure_delivery: false))
    refute Policy.protected_attempts?(:resource, [c.attempt.attempt_guid])
    refute Policy.protected_attempts?(:activity, [c.activity.attempt_guid])
    refute Policy.protected_attempts?(:part, [part.attempt_guid])
  end

  test "ordinary finalized review is independent of secure-session existence", c do
    assert {:ok, [target]} = Policy.resolve_attempts(:resource, [c.attempt.attempt_guid])
    assert {:error, :review_not_allowed} = Policy.authorize(nil, c.user.id, :review, target)

    assert {:ok, :review} =
             Policy.authorize(nil, c.user.id, :review, %{target | lifecycle_state: :evaluated})

    assert {:error, :secure_launch_required} =
             Policy.authorize(nil, c.user.id, :save, %{target | lifecycle_state: :evaluated})

    for operation <- [:start, :save, :submit, :dependency_read, :dependency_write] do
      assert {:error, :review_not_allowed} =
               Policy.authorize(c.scope, c.user.id, operation, %{
                 target
                 | lifecycle_state: :evaluated
               })
    end
  end

  test "ordinary review reaches its existing handler while mixed protected batches fail closed",
       c do
    params = %{
      "section_slug" => c.section.slug,
      "attempt_guid" => c.attempt.attempt_guid
    }

    assert {:error, :not_found} =
             Boundary.check(c.normal, OliWeb.Api.AttemptController, :bulk_retrieve, %{
               "section_slug" => c.section.slug,
               "attemptGuids" => [c.activity.attempt_guid, "missing"]
             })

    Oli.Repo.update!(Ecto.Changeset.change(c.sr, secure_delivery: false))

    assert :ok = Boundary.check(c.normal, OliWeb.Delivery.Student.ReviewLive, :show, params)

    assert :ok =
             Boundary.check(
               c.normal,
               OliWeb.Delivery.Student.ReviewLive,
               :show,
               %{params | "attempt_guid" => "missing"}
             )
  end

  test "scoped denials use each API route's response format", c do
    json_conn =
      c.conn
      |> init_test_session(%{user_token: c.secure_token})
      |> get("/jcourse/superactivity/context/#{c.activity.attempt_guid}")

    assert json_response(json_conn, 403)["error"] == "secure_resource_mismatch"

    text_conn =
      c.conn
      |> recycle()
      |> init_test_session(%{user_token: c.secure_token})
      |> get("/api/v1/blob/missing")

    assert response(text_conn, 403) == "Assessment access restricted"
  end

  test "excluded superactivity routes stay closed to secure sessions", c do
    assert {:error, :secure_resource_mismatch} =
             Boundary.check(c.secure, OliWeb.LegacySuperactivityController, :context, %{
               "attempt_guid" => c.activity.attempt_guid
             })

    assert {:error, :secure_resource_mismatch} =
             Boundary.check(c.secure, OliWeb.LegacySuperactivityController, :process, %{
               "activityContextGuid" => c.activity.attempt_guid,
               "commandName" => "loadContentFile"
             })
  end

  test "capability disablement and removing policy do not broaden a secure token", c do
    assert {:ok, target} = Policy.resolve_page(c.section.slug, c.revision.slug)
    target = %{target | secure_delivery: false, resource_id: insert(:resource).id}

    assert {:error, :secure_resource_mismatch} =
             Policy.authorize(c.scope, c.user.id, :deliver, target)

    assert {:ok, :ordinary_delivery} = Policy.authorize(nil, c.user.id, :deliver, target)
  end

  test "HTTP protected page is denied before delivery context and is not cached", c do
    conn =
      c.conn
      |> init_test_session(%{user_token: c.normal_token})
      |> get("/sections/#{c.section.slug}/page/#{c.revision.slug}")

    body = html_response(conn, 403)
    assert body =~ "Assessment access restricted"
    assert body =~ "/css/app.css"
    assert body =~ "id=\"header\""
    assert body =~ c.section.title
    refute body =~ "/js/app.js"
    refute body =~ "data-phx-main"

    cache_directives =
      conn
      |> get_resp_header("cache-control")
      |> Enum.flat_map(&String.split(&1, ","))
      |> Enum.map(&String.trim/1)

    assert "no-store" in cache_directives
  end

  test "a secure lesson with multiple revisions sharing its slug is denied outside a secure session",
       c do
    insert(:revision, resource: c.revision.resource, slug: c.revision.slug)
    insert(:revision, resource: c.revision.resource, slug: c.revision.slug)

    assert {:ok, %{revision_id: revision_id}} =
             Policy.resolve_page(c.section.slug, c.revision.slug)

    assert revision_id == c.revision.id

    conn =
      c.conn
      |> init_test_session(%{user_token: c.normal_token})
      |> get("/sections/#{c.section.slug}/lesson/#{c.revision.slug}")

    assert html_response(conn, 403) =~ "Assessment access restricted"
  end

  test "a forged review GUID cannot turn delivery or prologue into review", c do
    p = %{
      "section_slug" => c.section.slug,
      "revision_slug" => c.revision.slug,
      "attempt_guid" => c.attempt.attempt_guid
    }

    for view <- [OliWeb.Delivery.Student.PrologueLive, OliWeb.Delivery.Student.LessonLive] do
      assert {:error, :secure_launch_required} = Boundary.check(c.normal, view, :show, p)
    end

    conn =
      c.conn
      |> init_test_session(%{user_token: c.normal_token})
      |> get(
        "/sections/#{c.section.slug}/prologue/#{c.revision.slug}?attempt_guid=#{c.attempt.attempt_guid}"
      )

    assert html_response(conn, 403) =~ "Assessment access restricted"
  end

  test "external tool entry and mixed model batches cannot bypass protected parent", c do
    # Persisted dynamic/pinned attempt membership protects models even before the
    # current publication's related_activities projection contains the activity.
    assert Policy.protected_models?(c.section.slug, [c.activity.resource_id])
    Oli.Repo.update!(Ecto.Changeset.change(c.sr, related_activities: [c.activity.resource_id]))
    p = %{"section_slug" => c.section.slug, "activity_id" => to_string(c.activity.resource_id)}

    assert {:error, :secure_launch_required} =
             Boundary.check(c.normal, OliWeb.Api.LtiController, :launch_details, p)

    assert {:error, :secure_launch_required} =
             Boundary.check(c.normal, OliWeb.Api.ActivityController, :bulk_retrieve_delivery, %{
               "section_slug" => c.section.slug,
               "resourceIds" => [c.activity.resource_id, insert(:resource).id]
             })
  end

  test "mixed part mutation is rejected before changing any response", c do
    part = insert(:part_attempt, activity_attempt: c.activity, response: %{"input" => "original"})
    foreign = insert(:part_attempt)

    conn =
      c.conn
      |> init_test_session(%{user_token: c.secure_token})
      |> patch(
        "/api/v1/state/course/#{c.section.slug}/activity_attempt/#{c.activity.attempt_guid}",
        %{
          "partInputs" => [
            %{"attemptGuid" => part.attempt_guid, "response" => %{"input" => "changed"}},
            %{"attemptGuid" => foreign.attempt_guid, "response" => %{"input" => "changed"}}
          ]
        }
      )

    assert json_response(conn, 404)["error"] == "not_found"
    assert Oli.Repo.reload!(part).response == %{"input" => "original"}
  end

  test "native upload binds the part to its parent and rejects finalized writes", c do
    part = insert(:part_attempt, activity_attempt: c.activity)

    params = %{
      "section_slug" => c.section.slug,
      "activity_attempt_guid" => c.activity.attempt_guid,
      "part_attempt_guid" => part.attempt_guid
    }

    assert :ok = Boundary.check(c.secure, OliWeb.Api.AttemptController, :file_upload, params)

    assert {:error, :not_found} =
             Boundary.check(
               c.secure,
               OliWeb.Api.AttemptController,
               :file_upload,
               Map.put(params, "activity_attempt_guid", "different-parent")
             )

    assert {:error, :secure_launch_required} =
             Boundary.check(c.normal, OliWeb.Api.AttemptController, :file_upload, params)

    Oli.Repo.update!(Ecto.Changeset.change(c.attempt, lifecycle_state: :evaluated))

    assert {:error, :review_not_allowed} =
             Boundary.check(c.secure, OliWeb.Api.AttemptController, :file_upload, params)
  end

  test "ordinary authoring mounts without installing assessment callbacks", c do
    socket = %Phoenix.LiveView.Socket{
      view: OliWeb.AuthorSettingsLive,
      router: OliWeb.Router,
      private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}}
    }

    for session <- [%{}, %{"user_token" => c.normal_token}] do
      assert {:cont, mounted} = LiveBoundary.on_mount(:default, %{}, session, socket)
      assert mounted.private == socket.private
    end

    assert {:halt, %{redirected: {:redirect, %{to: "/secure-assessment/restricted"}}}} =
             LiveBoundary.on_mount(:default, %{}, %{"user_token" => c.secure_token}, socket)
  end

  test "ordinary lesson callbacks follow current instance and graded page settings", c do
    socket = %Phoenix.LiveView.Socket{
      view: OliWeb.Delivery.Student.LessonLive,
      router: OliWeb.Router,
      private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}}
    }

    params = %{"section_slug" => c.section.slug, "revision_slug" => c.revision.slug}
    resource = Oli.Repo.update!(Ecto.Changeset.change(c.sr, secure_delivery: false))

    assert {:cont, socket} =
             LiveBoundary.on_mount(:default, params, %{"user_token" => c.normal_token}, socket)

    assert {:cont, _} = Phoenix.LiveView.Lifecycle.handle_event("begin_attempt", %{}, socket)

    resource = Oli.Repo.update!(Ecto.Changeset.change(resource, secure_delivery: true))

    assert {:halt, %{redirected: {:redirect, %{to: "/secure-assessment/restricted"}}}} =
             Phoenix.LiveView.Lifecycle.handle_event("begin_attempt", %{}, socket)

    Application.put_env(:oli, :supports_secure_delivery, false)
    assert :ok = LiveBoundary.authorize(socket, params)

    Application.put_env(:oli, :supports_secure_delivery, true)
    Oli.Repo.update!(Ecto.Changeset.change(resource, graded: false))
    assert :ok = LiveBoundary.authorize(socket, params)
    refute Policy.protected_attempts?(:resource, [c.attempt.attempt_guid])
    refute Policy.protected_models?(c.section.slug, [c.activity.resource_id])
  end

  test "expired learner credentials at socket mount return through HTTP authentication", c do
    author_conn =
      c.conn
      |> init_test_session(%{user_token: c.normal_token})
      |> get(~p"/authors/reset_password")

    dual_role_conn =
      c.conn
      |> log_in_author(author_fixture())
      |> put_session(:user_token, c.normal_token)
      |> get(~p"/users/settings")

    assert html_response(author_conn, 200)
    assert html_response(dual_role_conn, 200)
    Oli.TestHelpers.delete_user_session_token_fixture(c.normal_token)

    assert {:error, {:redirect, %{to: "/authors/log_in"}}} = live(author_conn)
    assert {:error, {:redirect, %{to: "/users/log_in"}}} = live(dual_role_conn)
  end

  test "a stale secure session reference cannot fall back to another credential", c do
    Oli.TestHelpers.delete_user_session_token_fixture(c.secure_token)

    assert {:halt, %{redirected: {:redirect, %{to: "/secure-assessment/restricted"}}}} =
             LiveBoundary.on_mount(
               :default,
               %{},
               %{"secure_session_id" => c.secure.token_id, "user_token" => c.normal_token},
               %Phoenix.LiveView.Socket{view: OliWeb.AuthorLoginLive}
             )
  end

  test "connected assessment authorization rechecks deletion and policy", c do
    params = %{"section_slug" => c.section.slug, "revision_slug" => c.revision.slug}

    socket = %Phoenix.LiveView.Socket{
      view: OliWeb.Delivery.Student.LessonLive,
      assigns: %{user_session: c.secure}
    }

    assert :ok = OliWeb.LiveSessionPlugs.SecureAssessment.authorize(socket, params)
    Oli.TestHelpers.delete_user_session_token_fixture(c.secure_token)

    assert {:error, :unauthenticated} =
             OliWeb.LiveSessionPlugs.SecureAssessment.authorize(socket, params)

    assert {:ok, %{scope: nil}} = Accounts.get_user_session(c.normal_token)
  end

  test "malformed index and oversized state projection produce typed denials", c do
    assert {:error, :not_found} =
             Boundary.check(c.normal, OliWeb.PageDeliveryController, :navigate_by_index, %{
               "section_slug" => c.section.slug,
               "page_number" => %{}
             })

    assert {:error, :invalid_batch} =
             Boundary.check(c.secure, OliWeb.Api.ResourceAttemptStateController, :read, %{
               "resource_attempt_guid" => c.attempt.attempt_guid,
               "keys" => List.duplicate("key", 101)
             })
  end

  test "nested page assistant rechecks current policy and credential", c do
    socket = %Phoenix.LiveView.Socket{
      view: OliWeb.Dialogue.WindowLive,
      assigns: %{user_session: c.normal}
    }

    params = %{"section_slug" => c.section.slug, "resource_id" => c.revision.resource_id}

    assert {:error, :secure_launch_required} =
             OliWeb.LiveSessionPlugs.SecureAssessment.authorize(socket, params)

    Oli.Repo.update!(Ecto.Changeset.change(c.sr, secure_delivery: false))
    assert :ok = LiveBoundary.authorize(socket, params)
    Oli.TestHelpers.delete_user_session_token_fixture(c.normal_token)

    assert {:error, :learner_login_required} =
             OliWeb.LiveSessionPlugs.SecureAssessment.authorize(socket, params)
  end

  test "component mutation cannot use a foreign GUID or a deleted credential", c do
    component = OliWeb.Delivery.Student.Lesson.Components.OneAtATimeQuestion
    params = %{"section_slug" => c.section.slug, "revision_slug" => c.revision.slug}

    socket = %Phoenix.LiveView.Socket{
      view: OliWeb.Delivery.Student.LessonLive,
      assigns: %{
        __changed__: %{},
        user_session: c.secure,
        secure_route_params: params,
        section_slug: c.section.slug,
        questions: [%{number: 1, state: %{"attemptGuid" => c.activity.attempt_guid}}]
      }
    }

    assert {:noreply, %{redirected: {:redirect, %{to: "/secure-assessment/restricted"}}}} =
             component.handle_event(
               "submit_selected_question",
               %{"attempt_guid" => "foreign", "question_id" => "question_1"},
               socket
             )

    Oli.TestHelpers.delete_user_session_token_fixture(c.secure_token)

    assert {:noreply, %{redirected: {:redirect, %{to: "/secure-assessment/restricted"}}}} =
             component.handle_event("select_question", %{"question_number" => 1}, socket)
  end

  @tag capture_log: true
  test "attempt batch is one query and unrelated ordinary LiveViews issue no policy queries", c do
    handler = "secure-query-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:oli, :repo, :query],
      fn _, _, _, owner ->
        case self() == owner do
          true -> send(owner, :secure_query)
          false -> :ok
        end
      end,
      self()
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    assert {:ok, [_]} =
             Policy.resolve_attempts(:activity, List.duplicate(c.activity.attempt_guid, 100))

    assert_receive :secure_query
    refute_receive :secure_query, 0

    socket = %Phoenix.LiveView.Socket{
      view: OliWeb.Delivery.Student.IndexLive,
      assigns: %{user_session: c.normal}
    }

    assert :ok = OliWeb.LiveSessionPlugs.SecureAssessment.authorize(socket, %{})
    refute_receive :secure_query, 0
  end

  @tag capture_log: true
  test "denial telemetry contains only bounded reason and transport", c do
    handler = "secure-denial-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler,
      [:oli, :secure_assessment, :denied],
      fn _, measurements, metadata, owner ->
        case self() == owner do
          true -> send(owner, {:denial, measurements, metadata})
          false -> :ok
        end
      end,
      self()
    )

    on_exit(fn -> :telemetry.detach(handler) end)
    Boundary.deny(c.conn, :secure_launch_required)

    assert_receive {:denial, %{count: 1},
                    %{reason: :secure_launch_required, transport: :http} = metadata}

    assert map_size(metadata) == 2
  end
end
