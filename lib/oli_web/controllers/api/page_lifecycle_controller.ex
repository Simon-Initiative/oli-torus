defmodule OliWeb.Api.PageLifecycleController do
  use OliWeb, :controller

  alias Oli.Delivery.Attempts.PageLifecycle.FinalizationSummary
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Attempts.PageLifecycle
  alias Oli.Delivery.ProjectPreview
  alias OliWeb.PreviewContext
  require Logger

  plug OliWeb.Plugs.PreviewAttemptOwner, resource: ["attempt_guid"]
  plug :reject_retired_progress when action == :transition

  def transition(conn, %{
        "action" => "finalize",
        "section_slug" => section_slug,
        "revision_slug" => revision_slug,
        "attempt_guid" => attempt_guid
      }) do
    datashop_session_id = Plug.Conn.get_session(conn, :datashop_session_id)

    case PageLifecycle.finalize(section_slug, attempt_guid, datashop_session_id) do
      {:ok,
       %FinalizationSummary{
         graded: true,
         resource_access: %Oli.Delivery.Attempts.Core.ResourceAccess{id: id},
         effective_settings: effective_settings
       }} ->
        # graded resource finalization success
        section = Sections.get_section_by(slug: section_slug)

        if section.grade_passback_enabled,
          do: PageLifecycle.GradeUpdateWorker.create(section.id, id, :inline)

        is_adaptive_page? =
          case Oli.Publishing.DeliveryResolver.from_revision_slug(section_slug, revision_slug) do
            %Oli.Resources.Revision{content: %{"advancedDelivery" => true}} -> true
            _ -> false
          end

        restart_url =
          Routes.page_delivery_path(
            conn,
            :page,
            section_slug,
            revision_slug
          )

        redirectTo =
          case {effective_settings.review_submission, is_adaptive_page?} do
            {:allow, false} ->
              Routes.page_delivery_path(
                conn,
                :review_attempt,
                section_slug,
                revision_slug,
                attempt_guid
              )

            _ ->
              restart_url
          end

        json(conn, %{
          result: "success",
          commandResult: "success",
          redirectTo: with_preview_token(conn, redirectTo),
          # Adaptive lessons will use restartUrl when the user is explicitly choosing the "restart" option
          restartUrl: with_preview_token(conn, restart_url)
        })

      {:ok, %FinalizationSummary{graded: false}} ->
        # ungraded resource finalization success
        is_adaptive_page? =
          case Oli.Publishing.DeliveryResolver.from_revision_slug(section_slug, revision_slug) do
            %Oli.Resources.Revision{content: %{"advancedDelivery" => true}} -> true
            _ -> false
          end

        redirect_to =
          case is_adaptive_page? do
            true ->
              Routes.page_delivery_path(
                conn,
                :review_attempt,
                section_slug,
                revision_slug,
                attempt_guid
              )

            false ->
              Routes.page_delivery_path(conn, :page, section_slug, revision_slug)
          end

        json(conn, %{
          result: "success",
          commandResult: "success",
          redirectTo: with_preview_token(conn, redirect_to)
        })

      {:error, {reason}}
      when reason in [:already_submitted, :active_attempt_present, :no_more_attempts] ->
        command_failure(conn, reason, section_slug, revision_slug)

      e ->
        error(e)
        command_failure(conn, "Unable to finalize page", section_slug, revision_slug)
    end
  end

  def transition(conn, %{
        "action" => "mark_completed",
        "attempt_guid" => attempt_guid
      }) do
    case Oli.Delivery.Metrics.mark_progress_completed(attempt_guid) do
      {:ok, _} ->
        json(conn, %{
          result: "success",
          commandResult: "success",
          redirectTo: ""
        })

      {:error, reason} ->
        json(conn, %{
          result: "success",
          commandResult: "failure",
          reason: reason,
          redirectTo: ""
        })
    end
  end

  defp command_failure(conn, reason, section_slug, revision_slug) do
    json(conn, %{
      result: "success",
      commandResult: "failure",
      reason: reason,
      redirectTo:
        with_preview_token(
          conn,
          Routes.page_delivery_path(conn, :page, section_slug, revision_slug)
        )
    })
  end

  defp reject_retired_progress(%{params: %{"attempt_guid" => target}} = conn, _opts)
       when is_binary(target) or is_integer(target) do
    case ProjectPreview.retired_progress?(target) do
      true ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Reopen the preview from the project to continue."})
        |> halt()

      false ->
        conn
    end
  end

  defp reject_retired_progress(conn, _opts), do: conn

  # A preview tab keeps its preview context on the page it is sent to.
  defp with_preview_token(conn, path),
    do: PreviewContext.with_token(path, conn.assigns[:preview_token])

  defp error(reason) do
    error_msg = Kernel.inspect(reason)
    Logger.error("Page finalization error encountered: #{error_msg}")
    Oli.Utils.Appsignal.capture_error(error_msg)
  end
end
