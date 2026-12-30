defmodule OliWeb.Workspaces.CourseAuthor.FullCoursePreviewLive do
  @moduledoc """
  Launch view for a project's Full Course Preview.

  Review and Publish open this view in a new tab. It requests the preview once per mount
  (`Oli.Delivery.ProjectPreview.request/1`, which creates the preview section when it does
  not exist yet) and then follows its readiness:

    * Ready: redirects to Learn in the same tab.
    * Updating: shows a waiting message and checks `Oli.Delivery.ProjectPreview.status/1`
      again at a fixed interval while connected, redirecting as soon as it is ready.
    * Failed: shows why and offers Reset Preview and Exit Preview.
    * Never published: explains that publishing is required.

  Checks run one at a time (`start_async/3`), and the next one is scheduled only after the
  previous one finished. Failed and Never published keep checking at a slower interval, so a
  recovery started elsewhere (a Publish, or a reset from another tab) is still detected. A
  check that fails unexpectedly shows temporary feedback and is retried with a growing delay;
  it never produces a Ready or Failed result. Only a fresh page load requests the preview; a
  socket reconnect remounts the view with a read-only `status/1` check, so it never retries a
  failed creation on its own. Each check reloads the author and the project and rechecks access, so
  revoked access stops the preview.

  `OliWeb.LiveSessionPlugs.AuthorizeProject` authorizes the author on mount. When the preview
  is ready, the check enrolls the author's preview user in it and the redirect to Learn carries
  the signed preview context (`OliWeb.PreviewContext`). The author's and any learner's logins are
  not changed. If that context cannot be created, the check counts as failed and is retried.
  """

  use OliWeb, :live_view

  alias Oli.Accounts
  alias Oli.Accounts.Author
  alias Oli.Authoring.Course
  alias Oli.Authoring.Course.Project
  alias Oli.Delivery.{PreviewContext, ProjectPreview, Sections}
  alias Oli.Delivery.Sections.Section
  alias OliWeb.Icons
  alias OliWeb.PreviewContext, as: PreviewToken

  @default_check_interval_ms 3_000

  # Failed and Never published are checked this many times slower than Updating.
  @settled_interval_factor 5

  # Retries after failed checks double the delay, up to this many base intervals.
  @max_retry_factor 10

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    socket =
      assign(socket,
        page_title: "Full Course Preview",
        disable_sidebar?: true,
        state: :checking,
        check_failed?: false,
        failed_checks: 0,
        reset_target: {nil, nil},
        recovery_controls?: false,
        resetting?: false,
        reset_failed?: false,
        next_check: initial_check(get_connect_params(socket)),
        check_ref: nil
      )

    case connected?(socket) do
      true -> {:ok, start_check(socket)}
      false -> {:ok, socket}
    end
  end

  @doc """
  Returns the first check a mount runs: `:request` on a fresh page load, `:status` when the
  LiveView client rejoins after a reconnect (its `"_mounts"` connect param is above zero), so
  a reconnect never retries a failed creation on its own.
  """
  @spec initial_check(map() | nil) :: :request | :status
  def initial_check(%{"_mounts" => mounts}) when is_integer(mounts) and mounts > 0, do: :status
  def initial_check(_connect_params), do: :request

  @impl Phoenix.LiveView
  def handle_info({:check, ref}, %{assigns: %{check_ref: ref}} = socket),
    do: {:noreply, start_check(socket)}

  def handle_info({:check, _stale_ref}, socket), do: {:noreply, socket}

  @impl Phoenix.LiveView
  def handle_event(
        "reset_preview",
        %{"target" => target},
        %{
          assigns: %{
            state: state,
            resetting?: false,
            reset_target: {target, section_id}
          }
        } = socket
      )
      when state in [:creation_failed, :update_failed] do
    # Supersede the result of any read-only check in flight and invalidate its timer.
    # Let the superseded task finish so its database checkout can return normally.
    socket =
      socket
      |> assign(
        resetting?: true,
        reset_failed?: false,
        check_failed?: false,
        next_check: {:reset, section_id}
      )
      |> start_check()

    {:noreply, socket}
  end

  def handle_event("reset_preview", _params, socket), do: {:noreply, socket}

  @impl Phoenix.LiveView
  def handle_async(:check, {:ok, :denied}, socket) do
    {:noreply,
     socket
     |> put_flash(:error, "You don't have access to that project")
     |> redirect(to: ~p"/workspaces/course_author")}
  end

  def handle_async(:check, {:ok, {:error, _reason}}, %{assigns: %{resetting?: true}} = socket),
    do: {:noreply, reset_failed(socket)}

  def handle_async(:check, {:exit, _reason}, %{assigns: %{resetting?: true}} = socket),
    do: {:noreply, reset_failed(socket)}

  def handle_async(:check, {:ok, result}, socket), do: {:noreply, apply_result(socket, result)}

  def handle_async(:check, {:exit, _reason}, socket), do: {:noreply, retry_later(socket)}

  defp start_check(socket) do
    %{project: project, current_author: author, next_check: kind} = socket.assigns

    socket
    |> assign(check_ref: nil)
    |> start_async(:check, fn -> check(kind, project, author) end)
  end

  defp check(kind, %Project{} = project, %Author{} = author) do
    with %Author{locked_at: nil} = author <- Accounts.get_author(author.id),
         %Project{status: :active} = project <- Course.get_project_by_slug(project.slug),
         true <- Accounts.can_access?(author, project) do
      case kind do
        :request -> ProjectPreview.request(project)
        :status -> ProjectPreview.status(project.id)
        {:reset, section_id} -> ProjectPreview.request_reset(project.id, section_id)
      end
      |> with_preview_context(author)
    else
      _ -> :denied
    end
  end

  # The section may be retired after its status was read; the next check then resolves the
  # current state.
  defp with_preview_context({:ready, %{id: section_id}}, author) do
    with %Section{} = section <- Sections.get_section_by(id: section_id),
         {:ok, context} <- PreviewContext.establish(author, section) do
      {:enter,
       PreviewToken.with_token(~p"/sections/#{section.slug}/learn", PreviewToken.sign(context))}
    else
      nil -> {:error, :section_unavailable}
      {:error, _reason} = error -> error
    end
  end

  defp with_preview_context(status, _author), do: status

  # A never-published project keeps using `request/1`, so a later Publish starts the creation.
  defp apply_result(socket, {:error, :unpublished}),
    do: settle(socket, :unpublished, :request, @settled_interval_factor)

  defp apply_result(socket, :unpublished),
    do: settle(socket, :unpublished, :request, @settled_interval_factor)

  defp apply_result(socket, {:error, _reason}), do: retry_later(socket)
  defp apply_result(socket, {:enter, learn_path}), do: redirect(socket, to: learn_path)
  defp apply_result(socket, {:updating, _section}), do: settle(socket, :updating, :status, 1)

  defp apply_result(socket, {:failed, nil}),
    do:
      socket
      |> assign(reset_target: {"", nil}, recovery_controls?: true)
      |> settle(:creation_failed, :status, @settled_interval_factor)

  defp apply_result(socket, {:failed, %{id: section_id}}),
    do:
      socket
      |> assign(
        reset_target: {Integer.to_string(section_id), section_id},
        recovery_controls?: true
      )
      |> settle(:update_failed, :status, @settled_interval_factor)

  defp settle(socket, state, next_check, interval_factor) do
    socket
    |> assign(
      state: state,
      next_check: next_check,
      recovery_controls?: socket.assigns.recovery_controls? and state != :unpublished,
      check_failed?: false,
      failed_checks: 0,
      resetting?: false,
      reset_failed?: socket.assigns.reset_failed? and state in [:creation_failed, :update_failed]
    )
    |> schedule_check(interval_factor)
  end

  defp reset_failed(socket) do
    socket
    |> assign(resetting?: false, reset_failed?: true, next_check: :status)
    |> schedule_check(@settled_interval_factor)
  end

  # Keeps the current state, and the kind of check to run, so a temporary failure never
  # turns into a Ready or Failed result. Each consecutive failure doubles the delay.
  defp retry_later(socket) do
    failed_checks = socket.assigns.failed_checks + 1

    socket
    |> assign(check_failed?: true, failed_checks: failed_checks)
    |> schedule_check(min(Integer.pow(2, failed_checks), @max_retry_factor))
  end

  defp schedule_check(socket, interval_factor) do
    ref = make_ref()
    Process.send_after(self(), {:check, ref}, check_interval_ms() * interval_factor)
    assign(socket, check_ref: ref)
  end

  defp check_interval_ms,
    do:
      Application.get_env(
        :oli,
        :full_course_preview_check_interval_ms,
        @default_check_interval_ms
      )

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <div class="flex min-h-[60vh] flex-col items-center justify-center gap-6 px-6 py-12 text-center">
      <h1 class="text-2xl font-semibold">Full Course Preview</h1>

      <div id="preview-spinner" hidden={@state not in [:checking, :updating]} aria-hidden="true">
        <.loading_spinner />
      </div>

      <div class="max-w-xl space-y-2">
        <p
          id="preview-status"
          role="status"
          aria-live="polite"
          class={@state in [:creation_failed, :update_failed] && "text-lg font-semibold"}
        >
          {status_message(@state)}
        </p>
        <%!-- A separate region, always rendered, so the retry note never re-announces the status. --%>
        <p id="preview-check-status" role="status" aria-live="polite" class="text-sm">
          <span :if={@check_failed?} id="preview-check-failed">
            We couldn't check the preview status. Trying again…
          </span>
        </p>
      </div>

      <div
        :if={@recovery_controls?}
        id="preview-recovery"
        class="flex max-w-xl flex-col items-center gap-3"
      >
        <div id="preview-reset-warning" hidden={@state != :update_failed}>
          <div class="flex items-start gap-3 rounded-md border border-amber-300 bg-amber-50 p-4 text-left text-sm text-amber-900 dark:border-amber-700 dark:bg-amber-500/10 dark:text-amber-100">
            <span aria-hidden="true" class="shrink-0">
              <Icons.warning_triangle />
            </span>
            <p>
              Resetting starts progress over for everyone using this project preview.
              Anyone with the old preview open may need to reopen it from the project.
            </p>
          </div>
        </div>
        <div id="preview-recovery-actions" class="flex flex-wrap justify-center gap-3">
          <.button
            id="reset-preview"
            variant={:outline}
            type="button"
            phx-click={
              if @state in [:creation_failed, :update_failed] and not @resetting?,
                do: "reset_preview"
            }
            phx-value-target={elem(@reset_target, 0)}
            aria-describedby={if @state == :update_failed, do: "preview-reset-warning"}
            aria-busy={to_string(@resetting? or @state == :updating)}
            disabled={@resetting? or @state in [:checking, :updating]}
          >
            Reset Preview
          </.button>
          <.button id="exit-preview" variant={:primary} type="button" onclick="window.close()">
            Exit Preview
          </.button>
        </div>
        <p id="preview-reset-status" role="status" class="text-sm">
          <span :if={@resetting?}>Requesting preview reset…</span>
          <span :if={@reset_failed?}>We couldn't start the reset. Try Reset Preview again.</span>
        </p>
      </div>

      <.button
        :if={@state == :unpublished}
        id="go-to-publish"
        variant={:primary}
        href={~p"/workspaces/course_author/#{@project.slug}/publish"}
      >
        Go to Publish
      </.button>
    </div>
    """
  end

  defp status_message(:checking), do: "Opening the course preview…"

  defp status_message(:updating),
    do: "Preview is updating. You will be taken to the course when it is ready."

  defp status_message(:creation_failed), do: "The preview couldn't be created."

  defp status_message(:update_failed),
    do: "The preview couldn't be updated to the latest publication."

  defp status_message(:unpublished),
    do: "This project has not been published yet. Publish it to preview the full course."
end
