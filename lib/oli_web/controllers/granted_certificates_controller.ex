defmodule OliWeb.GrantedCertificatesController do
  use OliWeb, :controller

  alias Oli.Accounts
  alias Oli.Analytics.DataTables.DataTable
  alias Oli.Delivery.{Certificates, Sections}
  alias Oli.Delivery.Sections.Blueprint
  alias OliWeb.Common.Utils

  @doc """
  Downloads earned certificates across a template's courses for admins and
  authors of the template's base project.
  """
  def download_granted_certificates(conn, %{"product_id" => product_id}) do
    author = conn.assigns.current_author

    with %Sections.Section{} = product <-
           Sections.get_section_by(id: product_id, type: :blueprint),
         true <-
           Accounts.at_least_content_admin?(author) or
             Blueprint.is_author_of_blueprint?(product.slug, author.id) do
      send_certificates_csv(conn, product.id)
    else
      _ -> send_resp(conn, :not_found, "")
    end
  end

  defp send_certificates_csv(conn, product_id) do
    data =
      Certificates.get_granted_certificates_by_section_id(product_id,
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
      filename: "#{product_id}_granted_certificates_content.csv"
    )
  end
end
