defmodule OliWeb.Common.FormatDateTimeTest do
  use ExUnit.Case, async: true

  alias OliWeb.Common.FormatDateTime

  describe "tz_preference_or_default/4" do
    test "uses the browser timezone before the section timezone" do
      assert FormatDateTime.tz_preference_or_default(
               nil,
               nil,
               %{timezone: "America/New_York"},
               "America/Los_Angeles"
             ) == "America/Los_Angeles"
    end

    test "uses the section timezone when no browser timezone is available" do
      assert FormatDateTime.tz_preference_or_default(
               nil,
               nil,
               %{timezone: "America/New_York"},
               nil
             ) == "America/New_York"
    end

    test "falls back to UTC when no timezone is available" do
      assert FormatDateTime.tz_preference_or_default(nil, nil, nil, nil) == "Etc/UTC"
    end
  end

  test "timezone_label includes the timezone and its current abbreviation" do
    assert FormatDateTime.timezone_label("Etc/UTC") == "UTC (UTC)"
  end

  test "timezone_label uses a human-readable location" do
    assert FormatDateTime.timezone_label("America/Phoenix") == "Phoenix, AZ (UTC-7)"
  end

  test "timezone labels fall back to UTC consistently for an unknown timezone" do
    assert FormatDateTime.timezone_label("not/a-timezone") == "UTC (UTC)"
    assert FormatDateTime.timezone_name("not/a-timezone") == "UTC"
  end

  test "timezone_label includes the daylight-saving offset at the given instant" do
    assert FormatDateTime.timezone_label("America/New_York", ~U[2026-07-01 12:00:00Z]) ==
             "New York, NY (UTC-4)"
  end

  test "timezone abbreviation uses the displayed datetime's offset" do
    assert FormatDateTime.timezone_abbreviation_for_datetime(
             ~U[2026-07-01 12:00:00Z],
             "America/New_York"
           ) == "EDT"
  end

  test "timezone abbreviation supports date-only values" do
    assert FormatDateTime.timezone_abbreviation_for_datetime(
             ~D[2026-07-01],
             "America/New_York"
           ) == "EDT"
  end

  test "timezone helpers fall back to UTC without a timezone" do
    assert FormatDateTime.timezone_abbreviation(nil) == "UTC"
    assert FormatDateTime.timezone_label(nil) == "UTC (UTC)"
  end

  test "timezone abbreviation falls back to UTC for an unknown timezone" do
    assert FormatDateTime.timezone_abbreviation("not/a-timezone") == "UTC"
  end
end
