defmodule OliWeb.Delivery.ScheduleDisplay do
  @moduledoc """
  Shared schedule display helpers for availability and due dates.
  """

  alias OliWeb.Common.FormatDateTime

  @default_format "{WDshort} {Mshort} {D}, {YYYY}"

  def available_date(date, ctx, format \\ @default_format, opts \\ [])

  def available_date(date, _ctx, _format, _opts) when date in [nil, "", "Not yet scheduled"],
    do: "Now"

  def available_date(date, ctx, format, opts) do
    format_datetime(date, ctx, format, opts)
  end

  def due_date(date, ctx, format \\ @default_format, opts \\ [])

  def due_date(date, _ctx, _format, _opts) when date in [nil, "", "Not yet scheduled"],
    do: "None"

  def due_date(date, ctx, format, opts) do
    format_datetime(date, ctx, format, opts)
  end

  defp format_datetime(date, ctx, format, opts) do
    formatted_date = FormatDateTime.to_formatted_datetime(date, ctx, format)

    case Keyword.get(opts, :show_timezone, false) and date not in [nil, "", "Not yet scheduled"] do
      true ->
        "#{formatted_date} (#{FormatDateTime.timezone_abbreviation_for_datetime(date, ctx)})"

      false ->
        formatted_date
    end
  end
end
