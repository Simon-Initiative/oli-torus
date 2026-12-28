defmodule OliWeb.Admin.AuditLog.SearchMarksTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias OliWeb.Admin.AuditLog.SearchMarks

  doctest SearchMarks

  defp marked(text, search), do: SearchMarks.parts(text, SearchMarks.regex(search))

  describe "regex/1" do
    test "is nil when nothing is searchable" do
      assert SearchMarks.regex(nil) == nil
      assert SearchMarks.regex("") == nil
      assert SearchMarks.regex("(&!)") == nil
    end
  end

  describe "parts/2" do
    test "marks each word where a word starts, ignoring case" do
      assert marked("Due by, overdue", "by due") ==
               [{"Due", true}, {" ", false}, {"by", true}, {", overdue", false}]
    end

    test "marks a prefix, as the search matches it" do
      assert marked("Test Project", "proj") == [{"Test ", false}, {"Proj", true}, {"ect", false}]
    end

    test "the longest word wins where two start at the same place" do
      assert marked("jane@school.edu", "jane jane@school.edu") == [{"jane@school.edu", true}]
    end

    test "reads the search's dots and dashes literally" do
      assert marked("a.b axb", "a.b") == [{"a.b", true}, {" axb", false}]
    end

    test "without a search, the text is one unmarked part" do
      assert marked("Test Project", nil) == [{"Test Project", false}]
    end
  end

  describe "marked/1" do
    test "renders the marks and escapes the text" do
      html =
        render_component(&SearchMarks.marked/1,
          text: "<b>Ann</b> Smith",
          regex: SearchMarks.regex("ann")
        )

      assert html =~ ~s(&lt;b&gt;<mark class="search-highlight">Ann</mark>&lt;/b&gt; Smith)
    end
  end
end
