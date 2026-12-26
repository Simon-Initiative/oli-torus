defmodule OliWeb.Delivery.Student.GatingPreview do
  @moduledoc """
  Lets instructors and admins in Student Preview temporarily reveal a page that gating conditions
  restrict.

  The calculated restriction (`show_blocking_gates?`) is never changed. The revealed state
  (`gating_preview_revealed?`) only selects what the previewer's view renders and lives in the
  LiveView process, so it does not change gate configuration, student exceptions or prerequisite
  completion. Eligibility is decided server-side at mount and checked on every toggle; learners can
  neither see the note nor change the revealed state.
  """

  use Phoenix.Component

  import Phoenix.LiveView, only: [push_event: 3]

  alias OliWeb.Components.Delivery.InstructorPreviewNote
  alias OliWeb.Components.DesignTokens.Primitives.Button
  alias OliWeb.Components.SecureAssessment
  alias Phoenix.LiveView.JS

  @restricted_copy %{
    title: "Page Access Conditions",
    message:
      "There are gating conditions applied to this page. You can bypass them to preview the content.",
    action: "Preview Page",
    status: "Restricted view restored."
  }

  @revealed_copy %{
    title: "Access conditions bypassed for preview",
    message: "Student access is unchanged.",
    action: "Show Restricted View",
    status: "Page content shown for preview."
  }

  @doc """
  LiveView `on_mount` hook that starts a page visit in the restricted view with no announcement
  and stores whether the visit is eligible for the toggle.

  It must run after `InitPage` (`show_blocking_gates?`) and `SetInstructorPreviewReturn`
  (`preview_view`).
  """
  def on_mount(:default, _params, _session, socket) do
    {:cont,
     assign(socket,
       gating_preview_eligible?: eligible?(socket.assigns),
       gating_preview_revealed?: false,
       gating_preview_status: ""
     )}
  end

  @doc """
  Returns true when the assigns belong to a Student Preview of a page restricted by gating
  conditions, outside a secure assessment session (whose chromeless views have no place for the
  note).
  """
  def eligible?(assigns),
    do:
      assigns[:preview_view] == :student and assigns[:show_blocking_gates?] == true and
        not SecureAssessment.restrict_navigation?(assigns[:user_session])

  @doc """
  Switches between the restricted and the revealed view, sets the matching announcement and moves
  focus back to the toggle.

  Each view is a different render, so the toggle is re-created; focus is restored with a
  `js-exec` event, which runs after the patch and after any `phx-mounted` focus of the new view.

  Returns the socket unchanged when it is not eligible, so a learner's forged event has no effect.
  """
  def toggle(socket) do
    case socket.assigns[:gating_preview_eligible?] do
      true ->
        revealed? = not socket.assigns.gating_preview_revealed?

        socket
        |> assign(
          gating_preview_revealed?: revealed?,
          gating_preview_status: copy(revealed?).status
        )
        |> push_event("js-exec", %{to: "#gating-preview-toggle", attr: "data-focus"})

      _ ->
        socket
    end
  end

  attr :revealed, :boolean, required: true, doc: "Whether the page content is revealed."

  attr :class, :string, default: nil, doc: "Extra classes for placement, e.g. outer spacing."

  attr :action, :string,
    default: nil,
    doc:
      "Path of a controller page. When set, the toggle is a GET form that reloads it with the " <>
        "next `preview_gating` value; otherwise it sends `toggle_gating_preview`."

  attr :return_to, :string,
    default: nil,
    doc: "The request's `return_to`, kept by the GET form so the Return destination survives."

  attr :autofocus, :boolean,
    default: false,
    doc: "Focuses the toggle on load, used after a controller toggle reload."

  @doc """
  Renders the Instructor preview note with the Preview Page / Show Restricted View toggle.

  The toggle is described by the note's label and message, so focusing it (after a LiveView toggle
  or the autofocus of a controller reload) also reads the current state. After a controller reload
  it is also described by the status text ("Page content shown for preview." or "Restricted view
  restored.").
  """
  def note(assigns) do
    assigns = assign(assigns, :copy, copy(assigns.revealed))

    ~H"""
    <InstructorPreviewNote.note
      id="gating-preview-note"
      title={@copy.title}
      message={@copy.message}
      class={@class}
    >
      <:actions>
        <%= case @action do %>
          <% nil -> %>
            <Button.button
              id="gating-preview-toggle"
              variant={:secondary}
              size={:sm}
              phx-click="toggle_gating_preview"
              data-focus={JS.focus()}
              aria-describedby="gating-preview-note-label gating-preview-note-message"
            >
              {@copy.action}
            </Button.button>
          <% action -> %>
            <form action={action} method="get">
              <input
                type="hidden"
                name="preview_gating"
                value={preview_gating_param(not @revealed)}
              />
              <input :if={is_binary(@return_to)} type="hidden" name="return_to" value={@return_to} />
              <Button.button
                id="gating-preview-toggle"
                type="submit"
                variant={:secondary}
                size={:sm}
                autofocus={@autofocus}
                aria-describedby={form_toggle_description(@autofocus)}
              >
                {@copy.action}
              </Button.button>
            </form>
        <% end %>
      </:actions>
    </InstructorPreviewNote.note>
    """
  end

  @doc """
  Returns the reveal state a controller request asks for through its `preview_gating` parameter:
  `:revealed`, `:restored` (back from a reveal) or `:restricted` (a plain visit).

  The caller decides eligibility; this only reads the parameter.
  """
  def requested_state(%{"preview_gating" => "revealed"}), do: :revealed
  def requested_state(%{"preview_gating" => "restricted"}), do: :restored
  def requested_state(_params), do: :restricted

  @doc """
  Adds the reveal parameter to the `path` of a gated controller page that is embedded in an iframe.

  It grants no access by itself: the controller's plug ignores it unless the request comes from an
  eligible previewer. `path` must not have a query string.
  """
  def revealed_path(path), do: path <> "?preview_gating=" <> preview_gating_param(true)

  @doc """
  Returns the announcement for a controller page in the given state, pre-filled in the status
  region after a toggle reload.
  """
  def status_text(:revealed), do: @revealed_copy.status
  def status_text(:restored), do: @restricted_copy.status
  def status_text(:restricted), do: ""

  # After a toggle reload the focused toggle is also described by the status text, because a status
  # region that is already filled when the page loads is usually not announced.
  defp form_toggle_description(true),
    do: "gating-preview-status gating-preview-note-label gating-preview-note-message"

  defp form_toggle_description(false), do: "gating-preview-note-label gating-preview-note-message"

  defp preview_gating_param(true), do: "revealed"
  defp preview_gating_param(false), do: "restricted"

  attr :status, :string, required: true

  @doc """
  Renders the polite live region that announces toggle results.

  It must be rendered outside the toggled content so it persists across both views.
  """
  def status(assigns) do
    ~H"""
    <p id="gating-preview-status" role="status" aria-live="polite" class="sr-only">{@status}</p>
    """
  end

  defp copy(true), do: @revealed_copy
  defp copy(false), do: @restricted_copy
end
