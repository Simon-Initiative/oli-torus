defmodule OliWeb.Sections.RosterSyncLive do
  use OliWeb, :live_view

  alias Oli.Delivery.Sections.RoleDesignation
  alias Oli.Delivery.RosterSync
  alias OliWeb.Common.{Breadcrumb, FormatDateTime}
  alias OliWeb.Components.DesignTokens.Primitives.Button
  alias OliWeb.Delivery.Student.Utils, as: StudentUtils
  alias OliWeb.Sections.{Mount, OverviewView}
  alias Lti_1p3.Roles.ContextRoles

  @page_size 20
  @outcomes ~w(new reactivated unenrolled updated)
  @roles Map.new(ContextRoles.list_roles(), &{&1.id, List.last(String.split(&1.uri, "#"))})

  @impl true
  def mount(_, _, socket) do
    section = socket.assigns.section
    actor = Mount.roster_sync_actor(socket)

    case if(connected?(socket), do: RosterSync.subscribe(actor, section.id), else: :ok) do
      :ok ->
        type = if match?(%Oli.Accounts.Author{}, actor), do: :admin, else: :user

        breadcrumbs =
          OverviewView.set_breadcrumbs(type, section) ++
            [Breadcrumb.new(%{full_title: gettext("Roster Synchronization")})]

        {:ok,
         assign(socket,
           actor: actor,
           summary: nil,
           roles:
             Map.merge(
               @roles,
               Map.new(RoleDesignation.options(section), fn {label, role} -> {role.id, label} end)
             ),
           breadcrumbs: breadcrumbs,
           run: nil,
           params: %{},
           history: [],
           changes: [],
           refresh_timer: nil,
           poll_timer: nil
         )}

      {:error, :unauthorized} ->
        Mount.handle_error(socket, {:error, :unauthorized})
    end
  end

  @impl true
  def handle_params(params, _, socket) do
    params = Map.take(params, ~w(run_id history changes details outcome))
    {:noreply, load_page(assign(socket, :params, params))}
  end

  @impl true
  def handle_event("request", _, socket) do
    %{actor: actor, section: section} = socket.assigns
    {:noreply, command_result(socket, RosterSync.request(actor, section.id))}
  end

  def handle_event(event, %{"id" => raw_id, "ref" => ref}, socket)
      when event in ["confirm", "refresh"] do
    %{actor: actor, section: section} = socket.assigns

    with {:ok, id} <- run_id(raw_id) do
      command = %{run_id: id, preview_ref: ref}

      result =
        case event do
          "confirm" -> RosterSync.confirm(actor, section.id, command)
          "refresh" -> RosterSync.refresh_preview(actor, section.id, command)
        end

      {:noreply, command_result(socket, result)}
    else
      _ -> {:noreply, put_flash(socket, :error, gettext("Run unavailable."))}
    end
  end

  @impl true
  def handle_info({:roster_sync_updated, id, _}, %{assigns: %{section: %{id: id}}} = socket) do
    # Several pages can arrive in one burst. Read the latest persisted progress once.
    timer = socket.assigns.refresh_timer || Process.send_after(self(), :refresh_progress, 200)
    {:noreply, assign(socket, :refresh_timer, timer)}
  end

  def handle_info(:refresh_progress, socket),
    do: {:noreply, progress(assign(socket, :refresh_timer, nil))}

  def handle_info(:poll_roster, socket),
    do: {:noreply, progress(assign(socket, :poll_timer, nil))}

  defp progress(%{assigns: %{actor: actor, section: section, summary: %{open: open}}} = socket) do
    case open && RosterSync.get_run(actor, section.id, open.id) do
      {:ok, run}
      when run.status == open.status and run.step == open.step and run.approval == open.approval and
             run.preview_ref == open.preview_ref ->
        socket =
          if socket.assigns.run && socket.assigns.run.id == run.id,
            do: assign(socket, :run, run),
            else: socket

        schedule_poll(socket)

      {:error, :unauthorized} ->
        deny(socket)

      _ ->
        load_page(socket)
    end
  end

  defp load_page(%{assigns: %{actor: actor, section: section, params: params}} = socket) do
    with {:ok, summary} <- RosterSync.summary(actor, section.id),
         {:ok, run} <- selected_run(actor, section.id, params, summary),
         {:ok, history} <-
           RosterSync.list_runs(actor, section.id, limit: @page_size, cursor: params["history"]),
         {:ok, changes} <- changes(actor, section.id, run, params) do
      socket
      |> assign(summary: summary, run: run, history: history, changes: changes)
      |> schedule_poll()
    else
      {:error, :unauthorized} ->
        deny(socket)

      {:error, :not_found} ->
        socket
        |> put_flash(:error, gettext("Run unavailable."))
        |> push_patch(to: roster_path(section, %{}))

      {:error, :invalid_page} ->
        socket
        |> put_flash(:info, gettext("The list has changed. Showing the first page."))
        |> push_patch(to: roster_path(section, Map.drop(params, ["history", "changes"])))

      {:error, reason} ->
        socket
        |> assign(changes: [])
        |> put_flash(:info, reason_text(reason))
        |> push_patch(
          to: roster_path(section, Map.drop(params, ["details", "changes", "outcome"]))
        )
    end
  end

  defp selected_run(actor, section_id, %{"run_id" => raw}, _) do
    with {:ok, id} <- run_id(raw), do: RosterSync.get_run(actor, section_id, id)
  end

  defp selected_run(_, _, _, summary), do: {:ok, summary.open || summary.latest}

  defp run_id(raw) when is_binary(raw) and byte_size(raw) <= 19 do
    case Integer.parse(raw) do
      {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :not_found}
    end
  end

  defp run_id(_), do: {:error, :not_found}

  defp changes(actor, section_id, run, %{"details" => "1"} = params) do
    if run && run.can_inspect? do
      outcome = if params["outcome"] in @outcomes, do: params["outcome"]

      RosterSync.list_changes(actor, section_id, run.id,
        limit: @page_size,
        status: run.status,
        preview_ref: run.preview_ref,
        cursor: params["changes"],
        outcome: outcome
      )
    else
      {:ok, []}
    end
  end

  defp changes(_, _, _, _), do: {:ok, []}

  defp schedule_poll(socket) do
    if connected?(socket) && socket.assigns.summary.open && is_nil(socket.assigns.poll_timer) do
      assign(socket, :poll_timer, Process.send_after(self(), :poll_roster, 10_000))
    else
      socket
    end
  end

  defp command_result(socket, {:ok, run}),
    do: push_patch(socket, to: roster_path(socket.assigns.section, %{"run_id" => run.id}))

  defp command_result(socket, {:error, :unauthorized}), do: deny(socket)

  defp command_result(socket, {:error, reason}),
    do: socket |> put_flash(:info, reason_text(reason)) |> load_page()

  defp deny(socket),
    do:
      socket
      |> assign(run: nil, summary: nil, history: [], changes: [])
      |> redirect(to: ~p"/unauthorized")

  defp roster_path(section, params),
    do: ~p"/sections/#{section.slug}/manage/roster_sync?#{params}"

  defp previous_cursor(rows), do: rows |> List.first(%{}) |> Map.get(:previous_cursor)
  defp next_cursor(rows), do: rows |> List.last(%{}) |> Map.get(:cursor)
  defp display_time(nil, _ctx), do: "—"
  defp display_time(value, ctx), do: FormatDateTime.date(value, ctx)
  defp status(:awaiting_confirmation), do: gettext("Awaiting confirmation")
  defp status(:running), do: gettext("Running")
  defp status(:queued), do: gettext("Queued")
  defp status(:failed), do: gettext("Failed")
  defp status(:completed), do: gettext("Completed")
  defp outcome("new"), do: gettext("New")
  defp outcome("reactivated"), do: gettext("Reactivated")
  defp outcome("unenrolled"), do: gettext("Unenrolled")
  defp outcome("updated"), do: gettext("Updated")
  defp outcome("unchanged"), do: gettext("Unchanged")

  defp reason_text(reason) when reason in [:stale_preview, "stale_preview"],
    do: gettext("The roster changed. Review a fresh preview before applying changes.")

  defp reason_text(reason) when reason in [:preview_expired, "preview_expired"],
    do: gettext("This preview expired. Request a new sync when the current run closes.")

  defp reason_text(reason) when reason in [:last_manager, "last_manager"],
    do:
      gettext(
        "This would remove the last course manager. Retain an eligible manager and refresh the roster."
      )

  defp reason_text("self_demotion"),
    do: gettext("The requester would lose course management access.")

  defp reason_text("empty_roster"),
    do: gettext("The LMS returned an empty roster with proposed withdrawals.")

  defp reason_text(:independent_admin_required),
    do: gettext("A different authorized administrator must approve these changes.")

  defp reason_text(reason) when reason in [:scope_changed, "scope_changed"],
    do: gettext("Ask an administrator to verify the LMS course binding.")

  defp reason_text(reason)
       when reason in [
              :unavailable,
              "unavailable",
              "credentials",
              "expired_token",
              "untrusted_destination"
            ],
       do: gettext("Ask an administrator to check the LMS connection and roster configuration.")

  defp reason_text(reason) when reason in ["communication", "database_busy", "job_abandoned"],
    do: gettext("The sync was interrupted. Try again.")

  defp reason_text(reason)
       when reason in [
              "invalid_roster",
              "invalid_pagination",
              "invalid_member",
              "conflicting_member",
              "ambiguous_identity",
              "roster_too_large",
              "invalid_response",
              "response_too_large"
            ],
       do:
         gettext(
           "The full LMS roster could not be verified. Ask your LMS administrator to review it."
         )

  defp reason_text("unauthorized"),
    do: gettext("The requester or approver lost permission to synchronize this course.")

  defp reason_text(reason) when reason in [:not_stale, :not_reviewable],
    do: gettext("The run has changed. Check its current status.")

  defp reason_text(_), do: gettext("Contact Torus support with the run ID.")

  defp lms_membership("active"), do: gettext("Active")
  defp lms_membership("inactive"), do: gettext("Inactive")
  defp lms_membership("absent"), do: gettext("Absent")
  defp lms_membership(_), do: gettext("Unknown")

  defp membership(nil, _roles), do: "—"

  defp membership(facts, labels) do
    roles = Enum.map_join(facts["roles"], ", ", &Map.get(labels, &1, gettext("Unknown role")))
    status = StudentUtils.parse_enrollment_status(facts["status"])
    Enum.join(Enum.reject([status, roles], &(&1 == "")), " · ")
  end
end
