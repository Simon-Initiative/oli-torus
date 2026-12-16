defmodule OliWeb.Workspaces.CourseAuthor.FullCoursePreviewLive do
  @moduledoc """
  Launch view for a project's Full Course Preview.

  Review and Publish open this view in a new tab. It requests the preview once per mount
  (`Oli.Delivery.ProjectPreview.request/1`, which creates the preview section when it does
  not exist yet) and then follows its readiness:

    * Ready: redirects to Learn in the same tab.
    * Updating: shows a waiting message and checks `Oli.Delivery.ProjectPreview.status/1`
      again at a fixed interval while connected, redirecting as soon as it is ready.
    * Failed: shows why, with Exit Preview, which closes the tab.
    * Never published: explains that publishing is required.

  Checks run one at a time (`start_async/3`), and the next one is scheduled only after the
  previous one finished. Failed and Never published keep checking at a slower interval, so a
  recovery started elsewhere (a Publish, or a reset from another tab) is still detected. A
  check that fails unexpectedly shows temporary feedback and is retried with a growing delay;
  it never produces a Ready or Failed result. Only a fresh page load requests the preview; a
  socket reconnect remounts the view with a read-only `status/1` check, so it never retries a
  failed creation on its own. Each check reloads the author and the project and rechecks access, so
  revoked access stops the preview.

  `OliWeb.LiveSessionPlugs.AuthorizeProject` authorizes the author on mount. MER-6241 adds
  the author's preview-user context to the Learn redirect in `redirect_to_learn/2`.
  """

  use OliWeb, :live_view

  alias Oli.Accounts
  alias Oli.Accounts.Author
  alias Oli.Authoring.Course
  alias Oli.Authoring.Course.Project
  alias Oli.Delivery.ProjectPreview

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
  def handle_async(:check, {:ok, :denied}, socket) do
    {:noreply,
     socket
     |> put_flash(:error, "You don't have access to that project")
     |> redirect(to: ~p"/workspaces/course_author")}
  end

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
      end
    else
      _ -> :denied
    end
  end

  # A never-published project keeps using `request/1`, so a later Publish starts the creation.
  defp apply_result(socket, {:error, :unpublished}),
    do: settle(socket, :unpublished, :request, @settled_interval_factor)

  defp apply_result(socket, :unpublished),
    do: settle(socket, :unpublished, :request, @settled_interval_factor)

  defp apply_result(socket, {:error, _reason}), do: retry_later(socket)
  defp apply_result(socket, {:ready, section}), do: redirect_to_learn(socket, section)
  defp apply_result(socket, {:updating, _section}), do: settle(socket, :updating, :status, 1)

  defp apply_result(socket, {:failed, nil}),
    do: settle(socket, :creation_failed, :status, @settled_interval_factor)

  defp apply_result(socket, {:failed, _section}),
    do: settle(socket, :update_failed, :status, @settled_interval_factor)

  defp settle(socket, state, next_check, interval_factor) do
    socket
    |> assign(state: state, next_check: next_check, check_failed?: false, failed_checks: 0)
    |> schedule_check(interval_factor)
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

  defp redirect_to_learn(socket, %{slug: slug}),
    do: redirect(socket, to: ~p"/sections/#{slug}/learn")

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

      <div :if={@state in [:checking, :updating]} aria-hidden="true">
        <.loading_spinner size_px={48} />
      </div>

      <div class="max-w-xl space-y-2">
        <p id="preview-status" role="status" aria-live="polite">{status_message(@state)}</p>
        <%!-- A separate region, always rendered, so the retry note never re-announces the status. --%>
        <p id="preview-check-status" role="status" aria-live="polite" class="text-sm">
          <span :if={@check_failed?} id="preview-check-failed">
            We couldn't check the preview status. Trying again…
          </span>
        </p>
      </div>

      <div
        :if={@state in [:creation_failed, :update_failed]}
        class="flex flex-wrap justify-center gap-3"
      >
        <%!-- MER-6237 adds Reset Preview here. --%>
        <%!-- Closes the tab; when the browser blocks closing it, the link opens the project. --%>
        <.button
          id="exit-preview"
          variant={:primary}
          href={~p"/workspaces/course_author/#{@project.slug}/overview"}
          onclick="window.close()"
        >
          Exit Preview
        </.button>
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
