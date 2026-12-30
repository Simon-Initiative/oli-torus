defmodule OliWeb.Sections.AssessmentSettings.TimeReductionNotice do
  @moduledoc """
  What the assessment settings pages show when a change would take time away from students
  who have an assessment open: the rule in one sentence, and the assessments and students
  behind a collapsed "Show details".
  """
  use Phoenix.Component

  alias Oli.Delivery.Settings.TimeReductionGuard
  alias OliWeb.Common.Utils
  alias OliWeb.Components.DesignTokens.Primitives.Button
  alias OliWeb.Components.Modal
  alias Phoenix.LiveView.JS

  @name_limit 10
  @rule "You can't take time away from students while they are taking an exam."

  @doc """
  Turns the guard's conflicts into what is shown: per assessment, its name and the names of
  the students who would be cut off earlier or marked late, up to #{@name_limit} of each.
  """
  def exams(conflicts, assessment_names) do
    students = TimeReductionGuard.students(Enum.flat_map(conflicts, &ids/1))
    Enum.map(conflicts, &exam(&1, assessment_names, students))
  end

  @doc "Turns a bulk apply preview into the sections of its confirmation dialog."
  def preview(%{extended: extended, skipped: skipped}, assessment_names) do
    ids = Enum.flat_map(extended, & &1.user_ids) ++ Enum.flat_map(skipped, &ids/1)
    students = TimeReductionGuard.students(ids)

    %{
      extended:
        Enum.map(extended, fn exam ->
          %{name: name(assessment_names, exam), students: names(exam.user_ids, students)}
        end),
      extended_count: extended |> Enum.flat_map(& &1.user_ids) |> Enum.uniq() |> length(),
      skipped: Enum.map(skipped, &exam(&1, assessment_names, students))
    }
  end

  defp ids(conflict), do: conflict.cut_off ++ conflict.marked_late

  defp name(assessment_names, %{resource_id: id}),
    do: Map.get(assessment_names, id, "This assessment")

  defp exam(conflict, assessment_names, students) do
    %{
      name: name(assessment_names, conflict),
      cut_off: names(conflict.cut_off, students),
      marked_late: names(conflict.marked_late, students)
    }
  end

  defp names(ids, students) do
    names = ids |> Enum.map(&Utils.name(Map.fetch!(students, &1))) |> Enum.sort()

    case Enum.split(names, @name_limit) do
      {shown, []} -> shown
      {shown, rest} -> shown ++ ["and #{length(rest)} more"]
    end
  end

  attr :title, :string, required: true
  attr :exams, :list, required: true
  attr :on_close, JS, required: true

  @doc "The dialog of a change that was refused."
  def rejection_modal(assigns) do
    ~H"""
    <Modal.modal
      id="time_reduction_modal"
      show={true}
      class="max-w-lg"
      header_level={2}
      on_cancel={@on_close}
    >
      <:title>{@title}</:title>
      <div id="time_reduction_modal-description">
        <.section title="Time settings cannot change on this exam" text={rule()}>
          <.conflicts exams={@exams} />
        </.section>
      </div>
      <:custom_footer>
        <div class="flex justify-end px-6 pb-6">
          <Button.button
            id="time_reduction_modal-close"
            type="button"
            variant={:primary}
            phx-click={@on_close}
          >
            Close
          </Button.button>
        </div>
      </:custom_footer>
    </Modal.modal>
    """
  end

  @doc "The sentence that explains why something was not changed."
  def rule, do: @rule

  attr :mark, :string, default: "✗"
  attr :title, :string, required: true
  attr :text, :string, required: true
  slot :inner_block, required: true, doc: "the details, collapsed until asked for"

  @doc "One outcome: a title, a sentence that explains it and collapsed details."
  def section(assigns) do
    ~H"""
    <section class="flex flex-col gap-2">
      <h3 class="flex items-center gap-2 text-sm font-semibold uppercase">
        <span aria-hidden="true">{@mark}</span> {@title}
      </h3>
      <p>{@text}</p>
      <details class="group">
        <summary class="cursor-pointer text-Text-text-link focus-visible:outline focus-visible:outline-2 focus-visible:outline-Text-text-link">
          <span class="group-open:hidden">Show details</span>
          <span class="hidden group-open:inline">Hide details</span>
        </summary>
        <%!-- Focusable, so the keyboard can scroll a long list --%>
        <div
          tabindex="0"
          role="group"
          aria-label={"#{@title}: details"}
          class="mt-2 flex max-h-64 flex-col gap-3 overflow-y-auto focus-visible:outline focus-visible:outline-2 focus-visible:outline-Text-text-link"
        >
          {render_slot(@inner_block)}
        </div>
      </details>
    </section>
    """
  end

  attr :exams, :list, required: true
  attr :note, :string, default: nil

  @doc "The students who would lose time, per assessment."
  def conflicts(assigns) do
    ~H"""
    <div :for={exam <- @exams}>
      <p class="font-semibold">{exam.name}</p>
      <p :if={@note}>{@note}</p>
      <.students label="Would be cut off earlier" names={exam.cut_off} />
      <.students label="Would be marked late" names={exam.marked_late} />
    </div>
    """
  end

  attr :label, :string, default: nil
  attr :names, :list, required: true

  @doc "A list of student names, one per line."
  def students(assigns) do
    ~H"""
    <div :if={@names != []} class="mt-1">
      <p :if={@label}>{@label}:</p>
      <ul class="ml-5 list-disc">
        <li :for={name <- @names}>{name}</li>
      </ul>
    </div>
    """
  end
end
