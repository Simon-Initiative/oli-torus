defmodule OliWeb.Delivery.Actions.StudentsToTransferTableModel do
  use Phoenix.Component

  alias OliWeb.Common.Table.{ColumnSpec, SortableTableModel}
  alias OliWeb.Common.{FormatDateTime, SessionContext}

  def new(students, target, ctx \\ SessionContext.init()) do
    timezone =
      FormatDateTime.tz_preference_or_default(
        ctx.author,
        ctx.user,
        ctx.section,
        ctx.browser_timezone
      )

    timezone_abbreviation = FormatDateTime.timezone_abbreviation(timezone)

    column_specs = [
      %ColumnSpec{
        name: :name,
        label: "NAME",
        render_fn: &__MODULE__.render_name_column/3,
        th_class: "pl-10"
      },
      %ColumnSpec{
        name: :enrollment_date,
        label: "ENROLLMENT DATE (#{timezone_abbreviation})",
        render_fn: &__MODULE__.render_date/3
      }
    ]

    SortableTableModel.new(
      rows: students,
      column_specs: column_specs,
      event_suffix: "",
      id_field: [:id],
      data: %{target: target, timezone: timezone}
    )
  end

  def render_name_column(assigns, student, _) do
    assigns = Map.merge(assigns, %{name: student.name, student_id: student.id})

    ~H"""
    <div class="pl-9 pr-4 flex flex-col">
      {@name}
    </div>
    """
  end

  def render_date(assigns, student, %ColumnSpec{name: :enrollment_date}) do
    assigns = Map.put(assigns, :enrollment_date, student.enrollment_date)

    ~H"""
    {FormatDateTime.format_datetime(FormatDateTime.convert_datetime(@enrollment_date, @timezone),
      show_timezone: false
    )}
    """
  end
end
