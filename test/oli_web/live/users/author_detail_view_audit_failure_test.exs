defmodule OliWeb.Users.AuthorDetailViewAuditFailureTest do
  # `reject_audit_inserts/0` locks the audit table until the test ends, so these tests cannot
  # run with the asynchronous tests of `OliWeb.Users.AuthorsDetailViewTest`.
  use OliWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest
  import Oli.Factory

  alias Oli.Authoring.Authors.AuthorProject
  alias Oli.Repo

  describe "admin responses to a project invitation when the audit insert fails" do
    setup [:admin_conn]

    setup do
      author = insert(:author, email_confirmed_at: nil, invitation_accepted_at: nil)
      project = insert(:project, title: "Pending Project")

      insert(:author_project,
        author_id: author.id,
        project_id: project.id,
        status: :pending_confirmation
      )

      insert(:author_token,
        author: author,
        context: "collaborator_invitation:#{project.slug}"
      )

      %{author: author, project: project}
    end

    test "reports a failed acceptance and keeps the invitation pending", %{
      conn: conn,
      author: author,
      project: project
    } do
      {:ok, view, _html} =
        live(conn, Routes.live_path(OliWeb.Endpoint, OliWeb.Users.AuthorsDetailView, author.id))

      render_async(view)
      reject_audit_inserts()

      {html, _log} =
        with_log(fn ->
          view |> element("#author_pending_invitations button", "Accept") |> render_click()
        end)

      assert html =~ "Invitation could not be accepted."
      refute html =~ "Invitation accepted."
      assert invitation_status(author, project) == :pending_confirmation
      assert is_nil(Repo.reload!(author).invitation_accepted_at)
      assert has_element?(view, "#author_pending_invitations", "Pending Project")
    end

    test "reports a failed decline and keeps the invitation pending", %{
      conn: conn,
      author: author,
      project: project
    } do
      {:ok, view, _html} =
        live(conn, Routes.live_path(OliWeb.Endpoint, OliWeb.Users.AuthorsDetailView, author.id))

      render_async(view)

      view
      |> element("#author_pending_invitations button", "Decline")
      |> render_click()

      reject_audit_inserts()

      {html, _log} =
        with_log(fn ->
          view |> element("#decline_invitation_modal-confirm") |> render_click()
        end)

      assert html =~ "Invitation could not be declined."
      refute html =~ "Invitation declined."
      assert invitation_status(author, project) == :pending_confirmation
      assert has_element?(view, "#author_pending_invitations", "Pending Project")
    end
  end

  defp invitation_status(author, project),
    do: Repo.get_by!(AuthorProject, author_id: author.id, project_id: project.id).status
end
