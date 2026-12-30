defmodule OliWeb.Users.AuthorsDetailViewTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory

  alias Oli.Accounts
  alias Oli.Authoring.Authors.ProjectRole
  alias Oli.Accounts.{PreviewUsers, SystemRole}
  alias Oli.Auditing
  alias Oli.Auditing.Context
  alias Oli.Delivery.Sections.Enrollment
  alias Oli.Repo

  # The rows load in an async task; under a loaded suite, 100 ms is not always enough.
  @async_timeout 2_000

  defp authors_detail_view(author_id) do
    Routes.live_path(OliWeb.Endpoint, OliWeb.Users.AuthorsDetailView, author_id)
  end

  describe "users cannot access" do
    setup [:user_conn]

    test "author details", %{conn: conn} do
      author = insert(:author)

      {:error, {:redirect, %{to: _}}} = live(conn, authors_detail_view(author.id))
    end
  end

  describe "admins can access" do
    setup [:admin_conn]

    test "author details", %{conn: conn} do
      author = insert(:author)

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))

      assert render(view) =~ author.name
    end

    test "author details layout order and copy", %{conn: conn} do
      author = insert(:author)

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))

      html = render(view)

      {projects_idx, _} = :binary.match(html, "Projects")
      {details_idx, _} = :binary.match(html, "Details")
      {actions_idx, _} = :binary.match(html, "Actions")

      assert projects_idx < details_idx
      assert details_idx < actions_idx

      assert html =~ "Projects that the Author has either created or is a collaborator within"
      assert html =~ "User details"
      assert html =~ "Actions that can be taken for this author"
    end

    test "admins can accept a pending project invitation", %{conn: conn, admin: admin} do
      author = insert(:author, email_confirmed_at: nil, invitation_accepted_at: nil)
      project = insert(:project, title: "Pending Project")

      insert(:author_project,
        author_id: author.id,
        project_id: project.id,
        status: :pending_confirmation
      )

      insert(:author_token,
        author: author,
        context: "collaborator_invitation:#{project.slug}",
        non_hashed_token: "pending-project-invitation"
      )

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))
      render_async(view)

      assert has_element?(view, "#author_pending_invitations", "Pending Project")

      assert has_element?(
               view,
               "#author_pending_invitations a[href='/workspaces/course_author/#{project.slug}/overview']",
               "Pending Project"
             )

      view
      |> element("#author_pending_invitations button", "Accept")
      |> render_click()

      assert Oli.Repo.get_by!(Oli.Authoring.Authors.AuthorProject,
               author_id: author.id,
               project_id: project.id
             ).status == :accepted

      assert_audited(:project_collaborator_changed,
        actor: admin,
        source: :ui,
        project_id: project.id,
        affected_author_id: author.id
      )

      assert_audited(:account_updated,
        actor: admin,
        source: :ui,
        affected_author_id: author.id
      )

      render_async(view)
      refute has_element?(view, "#author_pending_invitations")
    end

    test "admins can decline a pending project invitation", %{conn: conn, admin: admin} do
      author = insert(:author, email_confirmed_at: nil, invitation_accepted_at: nil)
      project = insert(:project, title: "Pending Project")

      insert(:author_project,
        author_id: author.id,
        project_id: project.id,
        status: :pending_confirmation
      )

      insert(:author_token,
        author: author,
        context: "collaborator_invitation:#{project.slug}",
        non_hashed_token: "pending-project-invitation-to-decline"
      )

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))
      render_async(view)

      view
      |> element("#author_pending_invitations button", "Decline")
      |> render_click()

      assert has_element?(
               view,
               "#decline_invitation_modal",
               "Are you sure you want to decline this invitation?"
             )

      assert Oli.Repo.get_by!(Oli.Authoring.Authors.AuthorProject,
               author_id: author.id,
               project_id: project.id
             ).status == :pending_confirmation

      view
      |> element("#decline_invitation_modal-confirm")
      |> render_click()

      assert Oli.Repo.get_by!(Oli.Authoring.Authors.AuthorProject,
               author_id: author.id,
               project_id: project.id
             ).status == :rejected

      assert_audited(:project_collaborator_changed,
        actor: admin,
        source: :ui,
        project_id: project.id,
        affected_author_id: author.id
      )

      assert audit_events(:account_updated, affected_author_id: author.id) == []
    end
  end

  describe "author details - projects group" do
    setup [:admin_conn]

    test "section gets rendered when there are no projects assigned to the author",
         %{
           conn: conn
         } do
      author = insert(:author)
      {:ok, view, _html} = live(conn, authors_detail_view(author.id))

      assert render(view) =~ "Projects"

      refute has_element?(view, "#author_projects tbody tr")
    end

    test "author projects get listed", %{conn: conn} do
      author = insert(:author)
      project_1 = create_project_for(author, :owner, %{title: "Elixir"})
      project_2 = create_project_for(author, :contributor, %{title: "Ruby"})

      author_2 = insert(:author)
      create_project_for(author_2, :owner, %{title: "JS"})

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))

      assert render(view) =~ ~r/Date Created \([A-Z]{2,4}\)/
      assert render(view) =~ ~r/Most Recent Edit \([A-Z]{2,4}\)/

      assert view
             |> element("#author_projects table tr[id='#{project_1.id}']")
             |> render() =~
               "Elixir"

      assert view
             |> element("#author_projects table tr[id='#{project_1.id}']")
             |> render() =~
               "Owner"

      assert view
             |> element("#author_projects table tr[id='#{project_2.id}']")
             |> render() =~
               "Ruby"

      assert view
             |> element("#author_projects table tr[id='#{project_2.id}']")
             |> render() =~
               "Collaborator"

      refute view |> element("#author_projects") |> render() =~ "JS"
    end

    test "most recent edit value corresponds to author edit (not considering edits by other authors)",
         %{conn: conn} do
      author = insert(:author)
      project = create_project_for(author, :owner, %{title: "Elixir"})

      #  first publication 
      # (its date should not be considered as most recent edit as there will be a more recent one)
      page_1_revision =
        insert(:revision,
          resource_type_id: Oli.Resources.ResourceType.id_for_page(),
          title: "Page 1",
          graded: true,
          author_id: author.id,
          updated_at: ~U[2023-07-20 12:30:00Z]
        )

      container_revision =
        insert(:revision, %{
          resource: insert(:resource),
          objectives: %{},
          resource_type_id: Oli.Resources.ResourceType.id_for_container(),
          children: [page_1_revision.resource_id],
          content: %{},
          deleted: false,
          title: "Root Container",
          author_id: author.id,
          updated_at: ~U[2023-07-20 12:30:00Z]
        })

      insert(:project_resource, %{
        project_id: project.id,
        resource_id: page_1_revision.resource_id
      })

      insert(:project_resource, %{
        project_id: project.id,
        resource_id: container_revision.resource_id
      })

      publication =
        insert(:publication, %{
          project: project,
          root_resource_id: container_revision.resource_id
        })

      insert(:published_resource, %{
        publication: publication,
        resource: page_1_revision.resource,
        revision: page_1_revision,
        author: author
      })

      insert(:published_resource, %{
        publication: publication,
        resource: container_revision.resource,
        revision: container_revision,
        author: author
      })

      # make another publication
      # (this one should be considered as most recent edit value)
      page_1_revision_v2 =
        insert(:revision,
          resource_type_id: Oli.Resources.ResourceType.id_for_page(),
          title: "Page 1 (edited)",
          graded: true,
          resource: page_1_revision.resource,
          author_id: author.id,
          updated_at: ~U[2023-07-21 12:31:00Z]
        )

      container_revision_v2 =
        insert(:revision, %{
          resource: container_revision.resource,
          objectives: %{},
          resource_type_id: Oli.Resources.ResourceType.id_for_container(),
          children: [page_1_revision.resource_id],
          content: %{},
          deleted: false,
          title: "Root Container",
          author_id: author.id,
          updated_at: ~U[2023-07-21 12:31:00Z]
        })

      publication_v2 =
        insert(:publication, %{
          project: project,
          root_resource_id: container_revision_v2.resource_id
        })

      insert(:published_resource, %{
        publication: publication_v2,
        resource: page_1_revision_v2.resource,
        revision: page_1_revision_v2,
        author: author
      })

      insert(:published_resource, %{
        publication: publication_v2,
        resource: container_revision_v2.resource,
        revision: container_revision_v2,
        author: author
      })

      # make another publication by other author
      # (this one should not be considered as most recent edit value, as it corresponds to another author)
      author_2 = insert(:author)

      page_1_revision_v2 =
        insert(:revision,
          resource_type_id: Oli.Resources.ResourceType.id_for_page(),
          title: "Page 1 (edited)",
          graded: true,
          resource: page_1_revision.resource,
          author_id: author_2.id,
          updated_at: ~U[2023-07-21 12:32:00Z]
        )

      container_revision_v2 =
        insert(:revision, %{
          resource: container_revision.resource,
          objectives: %{},
          resource_type_id: Oli.Resources.ResourceType.id_for_container(),
          children: [page_1_revision.resource_id],
          content: %{},
          deleted: false,
          title: "Root Container",
          author_id: author_2.id,
          updated_at: ~U[2023-07-21 12:32:00Z]
        })

      publication_v2 =
        insert(:publication, %{
          project: project,
          root_resource_id: container_revision_v2.resource_id
        })

      insert(:published_resource, %{
        publication: publication_v2,
        resource: page_1_revision_v2.resource,
        revision: page_1_revision_v2,
        author: author_2
      })

      insert(:published_resource, %{
        publication: publication_v2,
        resource: container_revision_v2.resource,
        revision: container_revision_v2,
        author: author_2
      })

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))

      assert view
             |> element("#author_projects table tr[id='#{project.id}']")
             |> render() =~
               "Elixir"

      assert view
             |> element("#author_projects table tr[id='#{project.id}']")
             |> render() =~
               "Owner"

      assert view
             |> element("#author_projects table tr[id='#{project.id}']")
             |> render() =~
               "ago"
    end

    test "can search author projects", %{conn: conn} do
      author = insert(:author)
      project_1 = create_project_for(author, :owner, %{title: "Elixir"})
      project_2 = create_project_for(author, :contributor, %{title: "Ruby"})

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))

      assert view
             |> element("#author_projects table tr[id='#{project_1.id}']")
             |> render() =~
               "Elixir"

      assert view
             |> element("#author_projects table tr[id='#{project_2.id}']")
             |> render() =~
               "Ruby"

      view
      |> element(~s{form[phx-change="search_project"]})
      |> render_change(%{project_title: "lix"})

      assert view
             |> element("#author_projects table tr[id='#{project_1.id}']")
             |> render() =~
               "Elixir"

      refute view |> element("#author_projects") |> render() =~ "Ruby"
    end

    test "can sort author projects", %{conn: conn} do
      author = insert(:author)
      create_project_for(author, :owner, %{title: "Elixir"})
      create_project_for(author, :contributor, %{title: "Ruby"})
      create_project_for(author, :contributor, %{title: "JS"})

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))

      assert view
             |> element("#author_projects tbody tr:nth-of-type(1)")
             |> render() =~
               "Elixir"

      assert view
             |> element("#author_projects tbody tr:nth-of-type(2)")
             |> render() =~
               "JS"

      assert view
             |> element("#author_projects tbody tr:nth-of-type(3)")
             |> render() =~
               "Ruby"

      # sort by title :desc
      view
      |> element("#author_projects th:first-of-type")
      |> render_click

      assert view
             |> element("#author_projects tbody tr:nth-of-type(1)")
             |> render() =~
               "Ruby"

      assert view
             |> element("#author_projects tbody tr:nth-of-type(2)")
             |> render() =~
               "JS"

      assert view
             |> element("#author_projects tbody tr:nth-of-type(3)")
             |> render() =~
               "Elixir"
    end

    test "project title links to corresponding project", %{conn: conn} do
      author = insert(:author)
      project = create_project_for(author, :owner, %{title: "Elixir"})

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))

      assert view
             |> element("#author_projects table tr[id='#{project.id}']")
             |> render() =~
               "Elixir"

      assert view
             |> element("#author_projects table tr[id='#{project.id}']")
             |> render() =~ ~p"/workspaces/course_author/#{project.slug}/overview"
    end

    test "system admin can edit author role", %{conn: conn} do
      author = insert(:author)

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))

      # Start edit author
      view
      |> element("button[phx-click='start_edit']")
      |> render_click()

      # Assert that the author has author role
      assert view
             |> element("select option[value='#{author.system_role_id}']")
             |> render() =~
               "Author"

      # Change author role to account admin
      view
      |> element("#edit_author[phx-submit='submit']")
      |> render_submit(%{"author" => %{"system_role_id" => "3"}})

      # Assert that the author has account admin role
      assert view
             |> element("select option[value='#{SystemRole.role_id().account_admin}']")
             |> render() =~
               "Account Admin"

      assert has_element?(view, "div.alert-info", "Author successfully updated.")
    end

    test "system admin can create a reset password link for an author", %{conn: conn} do
      author = insert(:author)

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))

      view
      |> element(~s{button[phx-click="generate_reset_password_link"]})
      |> render_click()

      assert has_element?(view, "p", "This link will expire in 24 hours.")

      assert render(view) =~ "/authors/reset_password/"
    end
  end

  describe "author details - edit author" do
    setup [:account_admin_conn]

    test "non system admin cannot edit author role", %{conn: conn} do
      author = insert(:author)

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))

      # Start edit author
      view
      |> element("button[phx-click='start_edit']")
      |> render_click()

      # Assert that the author role select is disabled
      assert has_element?(view, "select[name='author[system_role_id]'][disabled]")
    end
  end

  describe "internal flag management" do
    setup [:admin_conn]

    test "system admin toggles internal flag and records audit event", %{conn: conn} do
      author = insert(:author, is_internal: false)

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))

      assert has_element?(view, "input[name='author[is_internal]']")

      view
      |> element("button", "Edit")
      |> render_click()

      params = %{
        "author" => %{
          "given_name" => author.given_name,
          "family_name" => author.family_name,
          "email" => author.email,
          "system_role_id" => Integer.to_string(author.system_role_id),
          "is_internal" => "true"
        }
      }

      render_submit(element(view, "form#edit_author"), params)

      updated = Accounts.get_author!(author.id)
      assert updated.is_internal

      [event] = Auditing.list_events(event_type: :account_internal_flag_changed, limit: 1)
      assert event.details["account_type"] == "author"
      assert event.details["is_internal"] == true
      assert event.details["previous"] == false
    end

    test "toggling internal checkbox preserves name display", %{conn: conn} do
      author = insert(:author, is_internal: false)

      {:ok, view, _html} = live(conn, authors_detail_view(author.id))

      view
      |> element("button", "Edit")
      |> render_click()

      view
      |> element("form#edit_author")
      |> render_change(%{"author" => %{"is_internal" => "true"}})

      assert render(view) =~ "#{author.given_name} #{author.family_name}"
    end
  end

  describe "role change auditing" do
    setup [:admin_conn]

    test "records promotions, demotions, and removal with both identities", %{
      conn: conn,
      admin: admin
    } do
      author = insert(:author)
      {:ok, view, _} = live(conn, authors_detail_view(author.id))

      for {from, to} <- [
            {:author, :content_admin},
            {:content_admin, :author},
            {:author, :system_admin},
            {:system_admin, :account_admin},
            {:account_admin, :author}
          ] do
        view |> element("button", "Edit") |> render_click()
        role_id = SystemRole.role_id()[to]

        view
        |> element("form#edit_author")
        |> render_submit(%{"author" => %{"system_role_id" => to_string(role_id)}})

        assert Accounts.get_author!(author.id).system_role_id == role_id

        [event] =
          Auditing.list_events(event_type: :author_role_changed, order_by: [desc: :id], limit: 1)

        assert event.author_id == admin.id
        assert event.affected_author_id == author.id
        assert event.details["actor_name"] == admin.name
        assert event.details["actor_email"] == admin.email
        assert event.details["author_name"] == author.name
        assert event.details["author_email"] == author.email
        assert event.details["previous_role"] == SystemRole.label(SystemRole.role_id()[from])
        assert event.details["new_role"] == SystemRole.label(role_id)
      end

      assert length(Auditing.list_events(event_type: :author_role_changed)) == 5
    end

    test "records the preview enrollment upgraded by a promotion", %{conn: conn, admin: admin} do
      author = insert(:author)
      section = insert(:section)

      {:ok, preview_user} =
        PreviewUsers.enroll_preview_user(
          Context.for_actor(author, source: :ui),
          author,
          section
        )

      enrollment = Repo.get_by!(Enrollment, user_id: preview_user.id, section_id: section.id)
      preview_user_id = preview_user.id
      enrollment_id = enrollment.id

      {:ok, view, _} = live(conn, authors_detail_view(author.id))
      view |> element("button", "Edit") |> render_click()

      view
      |> element("form#edit_author")
      |> render_submit(%{
        "author" => %{"system_role_id" => to_string(SystemRole.role_id().content_admin)}
      })

      assert %{
               details: %{
                 "preview_user_id" => ^preview_user_id,
                 "preview_enrollment_ids" => [^enrollment_id]
               }
             } =
               assert_audited(:author_role_changed,
                 actor: admin,
                 affected_author_id: author.id,
                 source: :ui
               )
    end

    test "unchanged roles and failed updates produce no role audit", %{admin: admin} do
      author = insert(:author)

      assert {:ok, _} =
               Accounts.Audited.admin_update_author(
                 Context.for_actor(admin, source: :ui),
                 author.id,
                 %{given_name: "Changed"}
               )

      assert {:error, _} =
               Accounts.Audited.admin_update_author(
                 Context.for_actor(admin, source: :ui),
                 author.id,
                 %{email: "invalid", system_role_id: 2}
               )

      assert Accounts.get_author!(author.id).system_role_id == author.system_role_id
      assert Auditing.list_events(event_type: :author_role_changed) == []
    end

    test "uses the persisted previous role when the editor has stale data", %{admin: admin} do
      author = insert(:author)

      assert {:ok, _} =
               Accounts.Audited.admin_update_author(
                 Context.for_actor(admin, source: :ui),
                 author.id,
                 %{system_role_id: 2}
               )

      assert {:ok, _} =
               Accounts.Audited.admin_update_author(
                 Context.for_actor(admin, source: :ui),
                 author.id,
                 %{system_role_id: 3}
               )

      [event] =
        Auditing.list_events(event_type: :author_role_changed, order_by: [desc: :id], limit: 1)

      assert event.details["previous_role"] == "System Admin"
      assert event.details["new_role"] == "Account Admin"
    end

    test "audit page shows identities and transition after identity changes", %{
      conn: conn,
      admin: admin
    } do
      author = insert(:author)

      assert {:ok, _} =
               Accounts.Audited.admin_update_author(
                 Context.for_actor(admin, source: :ui),
                 author.id,
                 %{system_role_id: 4}
               )

      assert {:ok, _} =
               Accounts.Audited.admin_update_author(
                 Context.for_actor(admin, source: :ui),
                 author.id,
                 %{email: "changed@example.com"}
               )

      {:ok, view, _} = live(conn, ~p"/admin/audit_log?event=author_role_changed")
      # The rows, then the count of their operations, which starts once the rows arrive.
      render_async(view, @async_timeout)
      render_async(view, @async_timeout)
      assert has_element?(view, ".audit-log-table", admin.name)
      assert has_element?(view, ".audit-log-table", admin.email)
      assert has_element?(view, ".audit-log-table", author.name)
      assert has_element?(view, ".audit-log-table", author.email)
      assert has_element?(view, ".audit-log-table", "Author → Content Admin")

      view |> element("button", "View details") |> render_click()
      assert has_element?(view, "[role=dialog]", "Previous role")
      assert has_element?(view, "[role=dialog]", "Content Admin")
    end
  end

  describe "role change authorization" do
    setup [:account_admin_conn]

    test "ignores forged role changes", %{conn: conn} do
      author = insert(:author)
      {:ok, view, _} = live(conn, authors_detail_view(author.id))
      render_submit(view, "submit", %{"author" => %{"system_role_id" => "2"}})
      assert Accounts.get_author!(author.id).system_role_id == author.system_role_id
      assert Auditing.list_events(event_type: :author_role_changed) == []
    end
  end

  defp create_project_for(author, :owner, attrs) do
    project = insert(:project, attrs)

    insert(:author_project, %{
      author_id: author.id,
      project_id: project.id,
      project_role_id: ProjectRole.role_id().owner
    })

    project
  end

  defp create_project_for(author, :contributor, attrs) do
    project = insert(:project, attrs)

    insert(:author_project, %{
      project_id: project.id
    })

    insert(:author_project, %{
      project_id: project.id,
      author_id: author.id,
      project_role_id: ProjectRole.role_id().contributor
    })

    project
  end
end
