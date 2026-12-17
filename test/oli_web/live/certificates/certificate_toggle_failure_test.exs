defmodule OliWeb.Certificates.CertificateToggleFailureTest do
  # Not async: the test rejects audit inserts with a trigger on the shared table.
  use OliWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Oli.Factory

  test "a certificate toggle that cannot be saved shows an error and the saved value", %{
    conn: conn
  } do
    section =
      insert(:section, %{certificate_enabled: false, open_and_free: true, type: :enrollable})

    insert(:certificate, section: section)
    {:ok, conn: conn, content_admin: _admin} = content_admin_conn(%{conn: conn})

    {:ok, view, _html} =
      live(conn, ~p"/sections/#{section.slug}/certificate_settings")

    assert has_element?(view, "#certificate_toggle_form_0 #enable_certificates_checkbox")
    refute has_element?(view, "#enable_certificates_checkbox[checked]")
    reject_audit_inserts()

    html =
      view
      |> element("#certificate_toggle_form_0")
      |> render_change(%{"certificate_enabled" => "on"})

    assert html =~ "Could not update the certificate settings."
    assert has_element?(view, "#certificate_toggle_form_1 #enable_certificates_checkbox")
    refute has_element?(view, "#enable_certificates_checkbox[checked]")
    refute Oli.Repo.reload!(section).certificate_enabled
  end
end
