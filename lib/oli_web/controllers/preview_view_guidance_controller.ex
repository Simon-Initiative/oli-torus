defmodule OliWeb.PreviewViewGuidanceController do
  @moduledoc """
  Persists the dismissal of the preview view selector guidance.

  It is an HTTP action, not a LiveView event, because the selector also appears on
  controller-rendered pages. Authorization runs in the router pipeline before this action.
  """

  use OliWeb, :controller

  alias OliWeb.Delivery.Instructor.PreviewViewGuidance

  @doc """
  Dismisses the guidance for the current user. Responds 204 only when the dismissal was saved.
  """
  def dismiss(conn, _params) do
    case PreviewViewGuidance.dismiss(conn.assigns.current_user) do
      {:ok, _user} -> send_resp(conn, :no_content, "")
      {:error, _error} -> send_resp(conn, :internal_server_error, "")
    end
  end
end
