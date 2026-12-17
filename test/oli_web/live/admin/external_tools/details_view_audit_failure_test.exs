defmodule OliWeb.Admin.ExternalTools.DetailsViewAuditFailureTest do
  # `reject_audit_inserts/0` locks the audit table until the test ends, so these tests cannot
  # run with the asynchronous tests of `OliWeb.Admin.ExternalTools.DetailsViewTest`.
  use OliWeb.ConnCase, async: false

  import Ecto.Query
  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest
  import Oli.Factory
  import Oli.TestHelpers

  alias Oli.Lti.PlatformExternalTools
  alias Oli.Lti.PlatformExternalTools.LtiExternalToolProjectGrant
  alias Oli.Repo

  describe "tool access changes when the audit insert fails" do
    setup [:admin_conn, :insert_lti_tool]

    test "reports a failed removal and keeps the project's access", %{
      conn: conn,
      platform_instance: pi,
      deployment: dep
    } do
      project = insert(:project, title: "Audit Failure Chemistry")

      {:ok, :granted} =
        Oli.Lti.Audited.grant_project(audit_context(), dep.deployment_id, project.id)

      {:ok, view, _html} = live(conn, ~p"/admin/external_tools/#{pi.id}/details")
      assert has_element?(view, "#granted_projects_table", "Audit Failure Chemistry")

      reject_audit_inserts()

      capture_log(fn ->
        view
        |> element("#granted_projects_table button[phx-value-id='#{project.id}']", "Remove")
        |> render_click()
      end)

      assert has_element?(
               view,
               "#flash",
               "There was an error removing access for Audit Failure Chemistry."
             )

      assert granted?(dep, project)
      assert has_element?(view, "#granted_projects_table", "Audit Failure Chemistry")
    end

    test "reports a failed grant and adds no access", %{
      conn: conn,
      platform_instance: pi,
      deployment: dep
    } do
      project = insert(:project, title: "Audit Failure Physics")

      {:ok, view, _html} = live(conn, ~p"/admin/external_tools/#{pi.id}/details")
      view |> form("#project_search_form", %{value: "audit failure"}) |> render_change()

      reject_audit_inserts()

      capture_log(fn ->
        view
        |> element("#search_results_table button[phx-value-id='#{project.id}']", "Grant access")
        |> render_click()
      end)

      assert has_element?(
               view,
               "#flash",
               "There was an error granting access to Audit Failure Physics."
             )

      refute granted?(dep, project)
      assert has_element?(view, "#no_grants")
    end

    test "reports a failed availability change and keeps the availability", %{
      conn: conn,
      platform_instance: pi,
      deployment: dep
    } do
      assert reload(dep).availability == :private

      {:ok, view, _html} = live(conn, ~p"/admin/external_tools/#{pi.id}/details")

      reject_audit_inserts()

      capture_log(fn ->
        view |> form("#availability_form", %{availability: "public"}) |> render_change()
      end)

      assert has_element?(
               view,
               "#flash",
               "There was an error updating the availability of the LTI 1.3 External Tool."
             )

      assert reload(dep).availability == :private
    end
  end

  defp insert_lti_tool(_) do
    {:ok, {pi, _ar, dep}} =
      Oli.Lti.Audited.register_external_tool(audit_context(), %{
        "name" => "Original Tool",
        "description" => "A test tool",
        "target_link_uri" => "https://example.com/launch",
        "client_id" => "abc-123",
        "login_url" => "https://example.com/login",
        "keyset_url" => "https://example.com/keyset",
        "redirect_uris" => "https://example.com/redirect",
        "institution_id" => insert(:institution).id
      })

    %{platform_instance: pi, deployment: dep}
  end

  defp reload(dep),
    do: PlatformExternalTools.get_lti_external_tool_activity_deployment!(dep.deployment_id)

  defp granted?(dep, project) do
    Repo.exists?(
      from g in LtiExternalToolProjectGrant,
        where: g.deployment_id == ^dep.deployment_id and g.project_id == ^project.id
    )
  end
end
