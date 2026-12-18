defmodule OliWeb.Components.Delivery.InstructorPreviewNote do
  @moduledoc """
  Note that explains student-facing behavior or instructor-only controls in Student Preview.

  The note is a static `role="note"` region named by its visible label ("<title> · Instructor
  preview note") through `aria-labelledby`; its message is read as the note's content. It never
  takes focus or announces itself; only actions passed in the `:actions` slot are focusable.

  Callers decide when a note applies and must only render it for authorized instructor or admin
  previews, never for learners.
  """

  use Phoenix.Component

  attr :id, :string, required: true, doc: "Stable, page-unique id."

  attr :title, :string,
    required: true,
    doc: "What the note is about, e.g. \"Activity bank selection\"."

  attr :message, :string, required: true, doc: "Explanation of the student-facing behavior."
  attr :class, :string, default: nil, doc: "Extra classes for placement, e.g. outer spacing."
  slot :actions, doc: "Optional keyboard-operable actions with descriptive accessible names."

  @doc """
  Renders the note.
  """
  def note(assigns) do
    ~H"""
    <div
      id={@id}
      role="note"
      aria-labelledby={"#{@id}-label"}
      data-instructor-preview-note
      class={[
        "flex flex-col gap-1 rounded-lg border-l-2 border-Fill-Accent-fill-accent-blue-bold bg-Specially-Tokens-Fill-fill-dot-message-default p-3 text-Text-text-low",
        @class
      ]}
    >
      <p id={"#{@id}-label"} class="m-0 flex flex-wrap items-center gap-1">
        <span class="text-sm font-bold leading-4">{@title}</span>
        <span class="text-[12px] font-semibold leading-3">
          <span aria-hidden="true">·</span> Instructor preview note
        </span>
      </p>
      <p id={"#{@id}-message"} class="m-0 text-sm font-normal leading-4">{@message}</p>
      <div :if={@actions != []} class="mt-2 flex flex-wrap gap-2">
        {render_slot(@actions)}
      </div>
    </div>
    """
  end

  @doc """
  Renders `note/1` as iodata for the string-based `Oli.Rendering` HTML writers.

  It renders no actions; callers that need actions must use `note/1` from HEEx.
  """
  def note_html(id, title, message, class \\ nil) do
    %{id: id, title: title, message: message, class: class, actions: [], __changed__: nil}
    |> note()
    |> Phoenix.HTML.Safe.to_iodata()
  end
end
