defmodule OliWeb.Api.ActivityReportDataController do
  use OliWeb, :controller
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Section
  alias Oli.Activities.Reports.ProviderList
  alias OliWeb.PreviewContext

  def fetch(conn, %{
        "section_id" => section_id,
        "resource_id" => resource_id
      }) do
    user = conn.assigns.current_user

    with section <- Sections.get_section!(section_id),
         true <- Sections.is_enrolled?(user.id, section.slug),
         true <- section_allowed?(section, conn.assigns) do
      revision =
        Sections.get_section_revision_for_resource(section.slug, resource_id)
        |> Oli.Repo.preload(:activity_type)

      report_provider = ProviderList.report_provider(revision.activity_type.slug)

      data =
        Oli.Activities.Reports.Renderer.report_data(
          report_provider,
          section.id,
          user.id,
          resource_id
        )

      json(conn, data)
    else
      _ -> error(conn, 403, "Forbidden")
    end
  end

  # The route has no section slug, so `OliWeb.Plugs.PreviewContext` cannot check it: a project
  # preview section is only read with its own preview context.
  defp section_allowed?(%Section{type: :preview, id: id}, assigns),
    do: PreviewContext.section_id(assigns) == id

  defp section_allowed?(_section, _assigns), do: true

  defp error(conn, code, reason) do
    conn
    |> send_resp(code, reason)
    |> halt()
  end
end
