defmodule OliWeb.GrantedCertificatesControllerTest do
  use OliWeb.ConnCase

  import Oli.Factory

  alias Oli.Accounts.SystemRole

  describe "download_granted_certificates" do
    test "returns a csv with the granted certificates - state = earned - of the provided product id",
         %{conn: conn} do
      {:ok, conn: conn, author: author} = author_conn(%{conn: conn})
      project = insert(:project, authors: [author])
      product = insert(:section, type: :blueprint, base_project: project)
      section = insert(:section, type: :enrollable, blueprint_id: product.id)
      certificate = insert(:certificate, section: section)
      [gc_1, gc_2] = insert_pair(:granted_certificate, certificate: certificate, state: :earned)
      [gc_3, gc_4] = insert_pair(:granted_certificate, certificate: certificate, state: :denied)

      conn = get(conn, ~p"/authoring/products/#{product.id}/downloads/granted_certificates")

      assert response(conn, 200)

      assert Enum.any?(conn.resp_headers, fn h ->
               h ==
                 {"content-disposition",
                  "attachment; filename=\"#{product.id}_granted_certificates_content.csv\""}
             end)

      assert Enum.any?(conn.resp_headers, fn h -> h == {"content-type", "text/csv"} end)
      assert conn.resp_body =~ "student_name,student_email,issued_at,issuer_name,guid"

      assert conn.resp_body =~ gc_1.user.given_name
      assert conn.resp_body =~ gc_2.user.given_name
      refute conn.resp_body =~ gc_3.user.given_name
      refute conn.resp_body =~ gc_4.user.given_name
    end

    test "admins can download without project membership", %{conn: conn} do
      product = insert(:section, type: :blueprint)
      section = insert(:section, type: :enrollable, blueprint_id: product.id)
      certificate = insert(:certificate, section: section)
      granted = insert(:granted_certificate, certificate: certificate, state: :earned)

      for role <- [:content_admin, :account_admin, :system_admin] do
        admin = insert(:author, system_role_id: Map.fetch!(SystemRole.role_id(), role))

        conn =
          conn
          |> log_in_author(admin)
          |> get(~p"/authoring/products/#{product.id}/downloads/granted_certificates")

        assert response(conn, 200) =~ granted.user.email
      end
    end

    test "denies an unrelated author for both template and course section IDs", %{conn: conn} do
      {:ok, conn: conn, author: _} = author_conn(%{conn: conn})
      product = insert(:section, type: :blueprint)
      section = insert(:section, type: :enrollable, blueprint_id: product.id)

      for id <- [product.id, section.id] do
        response_conn = get(conn, ~p"/authoring/products/#{id}/downloads/granted_certificates")
        assert response(response_conn, 404)
        assert get_resp_header(response_conn, "content-disposition") == []
      end
    end

    test "denies a course section ID even for an admin", %{conn: conn} do
      admin = insert(:author, system_role_id: SystemRole.role_id().system_admin)
      section = insert(:section, type: :enrollable)

      assert conn
             |> log_in_author(admin)
             |> get(~p"/authoring/products/#{section.id}/downloads/granted_certificates")
             |> response(404)
    end
  end
end
