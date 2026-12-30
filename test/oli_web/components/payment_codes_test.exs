defmodule OliWeb.Components.PaymentCodesTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias OliWeb.Common.SessionContext
  alias OliWeb.Components.PaymentCodes
  alias OliWeb.Components.PaymentCodes.{BatchTableModel, CodeTableModel}
  alias Phoenix.LiveView.AsyncResult

  describe "batch_table/1 and code_table/1" do
    test "announce loading while the first page loads" do
      html =
        render_component(&PaymentCodes.batch_table/1,
          batches: AsyncResult.loading(),
          offset: 0,
          limit: 20,
          retry: "retry_load"
        )

      assert html =~ ~s(role="status")
      assert html =~ "Loading batches…"
      assert html =~ ~s(aria-busy="true")
      refute html =~ "Retry"
    end

    test "show an error with a retry action when loading fails" do
      for {component, key, message} <- [
            {&PaymentCodes.batch_table/1, :batches, "The batches could not be loaded."},
            {&PaymentCodes.code_table/1, :codes, "The codes could not be loaded."}
          ] do
        html =
          render_component(component, [
            {key, AsyncResult.failed(AsyncResult.loading(), {:exit, :boom})},
            offset: 0,
            limit: 20,
            retry: "retry_load"
          ])

        assert html =~ ~s(role="alert")
        assert html =~ message
        assert html =~ ~s(phx-click="retry_load")
        assert html =~ "Retry"
        refute html =~ "<table"
      end
    end

    test "distinguish an empty result from a failure" do
      html =
        render_component(&PaymentCodes.batch_table/1,
          batches: AsyncResult.ok(AsyncResult.loading(), %{model: nil, total_count: 0}),
          offset: 0,
          limit: 20,
          retry: "retry_load"
        )

      assert html =~ "No batches have been created for this template yet."
      refute html =~ ~s(role="alert")
      refute html =~ "<table"
    end
  end

  describe "code_status/1" do
    test "labels every status in text" do
      for {status, label} <- [
            unused: "Unused",
            redeemed: "Redeemed",
            deactivated: "Deactivated",
            invalidated: "Invalidated",
            inconsistent: "Inconsistent"
          ] do
        assert render_component(&PaymentCodes.code_status/1, status: status) =~ ">#{label}<"
      end
    end
  end

  describe "helpers" do
    test "format counts with thousands separators" do
      assert PaymentCodes.format_count(0) == "0"
      assert PaymentCodes.format_count(999) == "999"
      assert PaymentCodes.format_count(1_000) == "1,000"
      assert PaymentCodes.format_count(2_500) == "2,500"
      assert PaymentCodes.format_count(1_234_567) == "1,234,567"
    end

    test "name code quantities" do
      assert PaymentCodes.codes_label(1) == "1 code"
      assert PaymentCodes.codes_label(2_500) == "2,500 codes"
      assert PaymentCodes.codes_label(2_500, :title) == "2,500 Codes"
      assert PaymentCodes.codes_label(nil, :title) == "Codes"
    end

    test "show the template's current cost, or that it is not available" do
      assert PaymentCodes.template_cost(%{template: %{amount: Money.new(10, "USD")}}) == "$10.00"
      assert PaymentCodes.template_cost(%{template: %{amount: nil}}) == "Not available"
      assert PaymentCodes.template_cost(%{template: nil}) == "Not available"
    end

    test "link redemptions only to sections that still exist" do
      code = %{student: %{id: 7}, section: %{slug: "coffee", status: :active}}

      assert PaymentCodes.student_profile_path(code) ==
               "/sections/coffee/student_dashboard/7/content"

      assert PaymentCodes.section_manage_path(code) == "/sections/coffee/manage"

      deleted = put_in(code.section.status, :deleted)
      assert PaymentCodes.student_profile_path(deleted) == nil
      assert PaymentCodes.section_manage_path(deleted) == nil

      assert PaymentCodes.student_profile_path(%{student: nil, section: nil}) == nil
      assert PaymentCodes.section_manage_path(%{student: nil, section: nil}) == nil
    end
  end

  describe "search_form/1" do
    test "submits and changes through one event, debounced, named after its visible text" do
      html =
        render_component(&PaymentCodes.search_form/1,
          id: "payment-batches-search",
          value: "92QT",
          label: "Search code or batch",
          change: "search",
          clear: "clear_search"
        )

      [form] = html |> Floki.parse_document!() |> Floki.find("form#payment-batches-search")
      assert Floki.attribute(form, "phx-change") == ["search"]
      assert Floki.attribute(form, "phx-submit") == ["search"]

      [input] = Floki.find(form, "input#payment-batches-search-input")
      assert Floki.attribute(input, "name") == ["payment_code_search"]
      assert Floki.attribute(input, "value") == ["92QT"]
      assert Floki.attribute(input, "phx-debounce") == ["300"]
      assert Floki.attribute(input, "aria-label") == ["Search code or batch"]

      assert Floki.text(Floki.find(form, ~s(label[for="payment-batches-search-input"]))) ==
               "Search code or batch"

      [clear] = Floki.find(form, "button#payment-batches-search-input-clear")
      assert Floki.attribute(clear, "aria-label") == ["Clear search."]
      assert Floki.attribute(clear, "phx-click") == ["clear_search"]
      [focus] = Floki.attribute(input, "data-focus")
      assert focus =~ ~s(["focus",{}])

      # Fluid below `sm` (the primitive's own w-56 would overflow a narrow column), 296 px above.
      [bar] = Floki.find(form, "div.group")
      assert bar |> Floki.attribute("class") |> hd() =~ "!w-full min-w-0 sm:!w-[296px]"
    end
  end

  describe "highlight_segments/2" do
    test "marks every match of the code text, a separator inside a match included" do
      assert PaymentCodes.highlight_segments("H7K4-92QT", "49") ==
               [{"H7K", false}, {"4-9", true}, {"2QT", false}]

      assert PaymentCodes.highlight_segments("ABCD-ABEF", "ab") ==
               [{"AB", true}, {"CD-", false}, {"AB", true}, {"EF", false}]

      assert PaymentCodes.highlight_segments("H7K4-92QT", "h7k4-92qt") == [{"H7K4-92QT", true}]

      assert PaymentCodes.highlight_segments("A01B-CDEF", "aolb") == [
               {"A01B", true},
               {"-CDEF", false}
             ]
    end

    test "marks nothing without a text that can match a code" do
      for text <- [nil, "", "fall 2026", "ZZZZ"] do
        assert PaymentCodes.highlight_segments("H7K4-92QT", text) == [{"H7K4-92QT", false}]
      end
    end

    test "marks the same parts with a pattern built once from the text" do
      for {code, text} <- [{"H7K4-92QT", "49"}, {"ABCD-ABEF", "ab"}, {"A01B-CDEF", "aolb"}] do
        pattern = PaymentCodes.highlight_pattern(text)

        assert %Regex{} = pattern

        assert PaymentCodes.highlight_segments(code, pattern) ==
                 PaymentCodes.highlight_segments(code, text)
      end

      for text <- [nil, "", "fall 2026"], do: assert(PaymentCodes.highlight_pattern(text) == nil)
    end
  end

  describe "the tables during a search" do
    test "a settled empty result names the search and offers to clear it" do
      for {component, key, message} <- [
            {&PaymentCodes.batch_table/1, :batches, "No batches match “zz&lt;b&gt;”."},
            {&PaymentCodes.code_table/1, :codes, "No codes in this batch match “zz&lt;b&gt;”."}
          ] do
        html =
          render_component(component, [
            {key, AsyncResult.ok(AsyncResult.loading(), %{model: nil, total_count: 0})},
            offset: 0,
            limit: 20,
            retry: "retry_load",
            search: "zz<b>",
            clear: "clear_search"
          ])

        assert html =~ message
        assert html =~ ~s(phx-click="clear_search")
        assert html =~ "Clear Search"
        refute html =~ "have been created"
        refute html =~ "This batch has no codes."
      end
    end

    test "a previous empty result shows no empty message while the next search loads or fails" do
      previous = AsyncResult.ok(AsyncResult.loading(), %{model: nil, total_count: 0})

      for result <- [AsyncResult.loading(previous), AsyncResult.failed(previous, {:exit, :boom})],
          search <- [nil, "quokka"] do
        html =
          render_component(&PaymentCodes.batch_table/1,
            batches: result,
            offset: 0,
            limit: 20,
            retry: "retry_load",
            search: search,
            clear: "clear_search"
          )

        refute html =~ "No batches match"
        refute html =~ "No batches have been created"
      end
    end

    test "keep one polite live region holding the result announcement" do
      for announcement <- [nil, "1 batch matches “quokka”."] do
        html =
          render_component(&PaymentCodes.batch_table/1,
            batches: AsyncResult.loading(),
            offset: 0,
            limit: 20,
            retry: "retry_load",
            announcement: announcement
          )

        [region] =
          html |> Floki.parse_document!() |> Floki.find("#payment-code-batches-announcement")

        assert Floki.attribute(region, "aria-live") == ["polite"]
        assert Floki.text(region) == (announcement || "")
      end
    end
  end

  describe "table cells during a search" do
    test "a batch found by its codes says how many match" do
      render = fn matching_codes ->
        BatchTableModel.render_name(
          %{batch_path: fn _ -> "/batch" end, focus_batch_id: nil},
          %{id: 7, name: "Zephyr <b>Bookstore</b>", matching_codes: matching_codes},
          nil
        )
        |> rendered_to_string()
      end

      assert render.(1) =~ "1 matching code<"
      assert render.(3) =~ "3 matching codes"

      refute render.(0) =~ "matching code"
      assert render.(0) =~ "Zephyr &lt;b&gt;Bookstore&lt;/b&gt;"
    end

    test "a code cell marks the matching characters with an underline as well as a color" do
      html =
        CodeTableModel.render_code(%{highlight: "92qt"}, %{code: "H7K4-92QT"}, nil)
        |> rendered_to_string()

      [mark] = html |> Floki.parse_document!() |> Floki.find("mark")
      assert Floki.text(mark) == "92QT"
      assert "underline" in (mark |> Floki.attribute("class") |> hd() |> String.split())
      assert Floki.text(Floki.parse_document!(html)) == "H7K4-92QT"

      plain = CodeTableModel.render_code(%{highlight: nil}, %{code: "H7K4-92QT"}, nil)
      refute rendered_to_string(plain) =~ "<mark"
    end

    test "the code table builds the highlight pattern once, for all of its rows" do
      new = fn highlight ->
        {:ok, model} =
          CodeTableModel.new([],
            student_path: fn _ -> nil end,
            section_path: fn _ -> nil end,
            highlight: highlight
          )

        model.data.highlight
      end

      pattern = new.("92qt")
      assert %Regex{} = pattern
      assert Regex.source(pattern) == "9-?2-?Q-?T"

      [mark] =
        CodeTableModel.render_code(%{highlight: pattern}, %{code: "H7K4-92QT"}, nil)
        |> rendered_to_string()
        |> Floki.parse_document!()
        |> Floki.find("mark")

      assert Floki.text(mark) == "92QT"
      assert new.(nil) == nil
      assert new.("fall 2026") == nil
    end
  end

  describe "the tables" do
    test "format UTC dates when the session or its time zone is missing or unknown" do
      for ctx <- [nil, SessionContext.init(), %{SessionContext.init() | local_tz: "Unknown/Zone"}] do
        assert PaymentCodes.format_date(~U[2026-12-05 03:30:00Z], ctx) == "Dec 5, 2026"
      end
    end

    test "show dates with a short month, on the day of the session's time zone" do
      ctx = %{SessionContext.init() | local_tz: "America/New_York"}
      late_evening = ~U[2026-12-15 03:30:00Z]

      created = fn created_at ->
        BatchTableModel.render_created(%{ctx: ctx}, %{created_at: created_at}, nil)
        |> rendered_to_string()
      end

      assert created.(late_evening) =~ ">Dec 14, 2026<"
      assert created.(nil) =~ ">Not available<"

      redeemed =
        CodeTableModel.render_redeemed_by(
          %{ctx: ctx, student_path: fn _ -> nil end},
          %{student: %{name: "Joe Smith"}, redeemed_on: late_evening},
          nil
        )

      assert rendered_to_string(redeemed) =~ ">Dec 14, 2026<"
    end

    test "name the download column only for assistive technology" do
      {:ok, model} =
        BatchTableModel.new([],
          scope: {:template, 1},
          batch_path: fn _ -> "/batch" end,
          download_path: fn _ -> "/download" end
        )

      header =
        render_component(&PaymentCodes.batch_table/1,
          batches: AsyncResult.ok(%{model: model, total_count: 1}),
          offset: 0,
          limit: 20,
          retry: "retry_load"
        )
        |> Floki.parse_document!()
        |> Floki.find("#payment-code-batches-table thead th")
        |> List.last()

      assert header |> Floki.text() |> String.trim() == "Download"
      assert header |> Floki.find(".sr-only") |> Floki.text() == "Download"
    end
  end
end
