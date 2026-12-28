defmodule OliWeb.GrantedCertificatesController do
  use OliWeb, :controller

  alias Oli.Analytics.DataTables.DataTable
  alias Oli.Delivery.Certificates
  alias Oli.Delivery.Sections.Blueprint
  alias OliWeb.Common.Utils

  @doc """
  Downloads earned certificates in CSV format.

  Admins can download them for a template or a course section. Authors of a
  template's base project can download them for that template. A template's CSV
  includes the certificates of all the courses created from it.
  """
  def download_granted_certificates(conn, %{"product_id" => product_id}) do
    case Blueprint.get_authorized_certificate_section_id(
           product_id,
           conn.assigns.current_author
         ) do
      nil -> send_resp(conn, :not_found, "")
      id -> send_certificates_csv(conn, id)
    end
  end

  defp send_certificates_csv(conn, section_id) do
    data =
      Certificates.get_granted_certificates_by_section_id(section_id,
        filter_by_state: [:earned]
      )
      |> Enum.reduce([], fn %{recipient: recipient, issuer: issuer} = gc, acc ->
        record = %{
          student_name: Utils.name(recipient.name, recipient.family_name, recipient.given_name),
          student_email: gc.recipient.email,
          issued_at: gc.issued_at,
          issuer_name: Utils.name(issuer.name, issuer.family_name, issuer.given_name),
          guid: gc.guid
        }

        [record | acc]
      end)
      |> Enum.reverse()

    contents =
      data
      |> DataTable.new()
      |> DataTable.headers([:student_name, :student_email, :issued_at, :issuer_name, :guid])
      |> DataTable.to_csv_content()

    conn
    |> send_download({:binary, contents},
      filename: "#{section_id}_granted_certificates_content.csv"
    )
  end
end
