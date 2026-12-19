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
      assert Floki.attribute(input, "name") == ["text_search"]
      assert Floki.attribute(input, "value") == ["92QT"]
      assert Floki.attribute(input, "phx-debounce") == ["300"]
      assert Floki.attribute(input, "aria-label") == ["Search code or batch"]
      assert Floki.attribute(input, "placeholder") == ["Search code or batch"]

      [clear] = Floki.find(form, "button#payment-batches-search-input-clear")
      assert Floki.attribute(clear, "aria-label") == ["Clear search."]
      assert Floki.attribute(clear, "phx-click") == ["clear_search"]
      [focus] = Floki.attribute(input, "data-focus")
      assert focus =~ ~s(["focus",{}])

      # Fluid below `sm` (the primitive's own w-56 would overflow a narrow column), 296 px above.
      assert Floki.attribute(form, "class") == ["flex w-full sm:w-auto"]
      [bar] = Floki.find(form, "div.group")
      assert bar |> Floki.attribute("class") |> hd() =~ "min-w-0 flex-1 sm:w-[296px] sm:flex-none"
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
  end

  describe "the tables" do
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

  describe "status_filter/1" do
    test "a button named by its visible Status label and the chosen status opens a list of every status a code can be filtered by" do
      for {value, key, current} <- [
            {"deactivated", "deactivated", "Deactivated"},
            {"", "none", "All"}
          ] do
        doc =
          render_component(&PaymentCodes.status_filter/1,
            id: "payment-codes-status",
            key: "7",
            value: value,
            change: "filter_status"
          )
          |> Floki.parse_document!()

        [root] = Floki.find(doc, "#payment-codes-status")
        assert Floki.attribute(root, "phx-hook") == ["AccessibleFilterDropdown"]

        assert root |> Floki.attribute("phx-click-away") |> hd() |> Jason.decode!() ==
                 [["hide", %{"to" => "#payment-codes-status-options"}]]

        [trigger] = Floki.find(root, "button#payment-codes-status-trigger[data-filter-trigger]")
        assert Floki.attribute(trigger, "type") == ["button"]
        assert trigger |> Floki.text() |> String.trim() |> String.starts_with?("Status:")

        text = "payment-codes-status-text-7-#{key}"

        shown =
          for span <- Floki.find(trigger, "##{text} > span"),
              Floki.attribute(span, "hidden") == [],
              do: Floki.text(span)

        assert shown == [current]
        assert length(Floki.find(trigger, "##{text} > span")) == 5
        assert Floki.attribute(trigger, "aria-expanded") == ["false"]
        assert Floki.attribute(trigger, "aria-controls") == ["payment-codes-status-options"]

        assert trigger |> Floki.attribute("data-focus") |> hd() |> Jason.decode!() ==
                 [["focus", %{}]]

        assert trigger |> Floki.attribute("phx-click") |> hd() |> Jason.decode!() ==
                 [["toggle", %{"to" => "#payment-codes-status-options"}]]

        [list] = Floki.find(root, "#payment-codes-status-options[data-filter-panel]")

        options =
          for option <- Floki.find(list, "button"),
              do: {hd(Floki.attribute(option, "id")), String.trim(Floki.text(option))}

        assert options == [
                 {"payment-codes-status-options-none", "All"},
                 {"payment-codes-status-options-unused", "Unused"},
                 {"payment-codes-status-options-redeemed", "Redeemed"},
                 {"payment-codes-status-options-deactivated", "Deactivated"},
                 {"payment-codes-status-options-invalidated", "Invalidated"}
               ]

        for option <- Floki.find(list, "button"),
            do: assert(Floki.attribute(option, "type") == ["button"])

        assert list
               |> Floki.find(~s(button[aria-current="true"]))
               |> Floki.text()
               |> String.trim() ==
                 current

        for {status, id} <- [
              {"", "none"},
              {"unused", "unused"},
              {"redeemed", "redeemed"},
              {"deactivated", "deactivated"},
              {"invalidated", "invalidated"}
            ] do
          [click] = Floki.attribute(list, "#payment-codes-status-options-#{id}", "phx-click")

          assert Jason.decode!(click) == [
                   ["set_attr", %{"attr" => ["hidden", "hidden"], "to" => "##{text} > span"}],
                   ["remove_attr", %{"attr" => "hidden", "to" => "##{text}-#{id}"}],
                   ["push", %{"event" => "filter_status", "value" => %{"status" => status}}],
                   ["hide", %{"to" => "#payment-codes-status-options"}],
                   ["focus", %{"to" => "#payment-codes-status-trigger"}]
                 ]
        end

        assert Floki.attribute(list, "phx-hook") == ["DropdownListFocus"]
      end
    end
  end

  describe "filter_chips/1" do
    test "one chip per applied filter, each removed by a button named after it" do
      doc =
        render_component(&PaymentCodes.filter_chips/1,
          id: "payment-batches-chips",
          remove: "remove_filter",
          chips: [
            %{key: "created_after", label: "After: Mar 1, 2026 9:00 AM"},
            %{key: "created_by", label: "Created by: Hal Turner"}
          ]
        )
        |> Floki.parse_document!()

      buttons = Floki.find(doc, "#payment-batches-chips button")

      assert Floki.attribute(buttons, "aria-label") == [
               "Remove filter After: Mar 1, 2026 9:00 AM",
               "Remove filter Created by: Hal Turner"
             ]

      assert Floki.attribute(buttons, "phx-click") == ["remove_filter", "remove_filter"]
      assert Floki.attribute(buttons, "phx-value-filter") == ["created_after", "created_by"]

      assert doc |> Floki.find("#payment-batches-chips-created_by") |> Floki.text() =~
               "Created by: Hal Turner"

      [command] = Floki.attribute(doc, "#payment-batches-chips-created_by", "data-focus")

      assert Jason.decode!(command) == [
               ["focus", %{"to" => "#payment-batches-chips-created_by button"}]
             ]

      assert render_component(&PaymentCodes.filter_chips/1,
               id: "payment-batches-chips",
               remove: "remove_filter",
               chips: []
             ) =~ ~r/\A\s*\z/
    end
  end

  describe "clear_filters_button/1" do
    test "sends its event, and is disabled while no filter is active" do
      for active? <- [true, false] do
        html =
          render_component(&PaymentCodes.clear_filters_button/1,
            id: "payment-codes-clear-filters",
            active: active?,
            clear: "clear_filters"
          )

        [button] =
          html |> Floki.parse_document!() |> Floki.find("button#payment-codes-clear-filters")

        assert Floki.attribute(button, "type") == ["button"]
        assert Floki.attribute(button, "phx-click") == ["clear_filters"]
        assert button |> Floki.text() |> String.trim() == "Clear All Filters"
        assert Floki.attribute(button, "[aria-hidden=true] svg", "class") != []
        assert Floki.attribute(button, "disabled") == if(active?, do: [], else: ["disabled"])
      end
    end
  end

  describe "filter_panel/1" do
    defp render_filter_panel(attrs) do
      render_component(
        &PaymentCodes.filter_panel/1,
        Keyword.merge(
          [
            id: "payment-batches-filters",
            open: false,
            form_key: "3",
            values: %{"created_after" => "", "created_before" => "", "created_by" => ""},
            errors: %{},
            creator_options: [{"Hal Turner", "author-7"}, {"API", "api"}],
            active_count: 0,
            toggle: "toggle_filters",
            cancel: "cancel_filters",
            apply: "apply_filters",
            clear: "clear_filters"
          ],
          attrs
        )
      )
      |> Floki.parse_document!()
    end

    test "a Filter button controlling a dialog with the creation date range and the creators" do
      for open? <- [false, true] do
        doc =
          render_filter_panel(
            open: open?,
            values: %{
              "created_after" => "2026-03-01T09:00",
              "created_before" => "",
              "created_by" => "api"
            }
          )

        [button] = Floki.find(doc, "button#payment-batches-filters-button")
        assert Floki.attribute(button, "aria-expanded") == [to_string(open?)]
        assert Floki.attribute(button, "aria-controls") == ["payment-batches-filters-panel"]
        assert Floki.attribute(button, "phx-click") == ["toggle_filters"]
        assert Floki.attribute(button, "aria-label") == []
        assert button |> Floki.text() |> String.trim() == "Filter"

        [panel] = Floki.find(doc, "#payment-batches-filters-panel")
        assert Floki.attribute(panel, "role") == if(open?, do: ["dialog"], else: [])

        [wrapper] = Floki.find(doc, "#payment-batches-filters")
        assert Floki.attribute(wrapper, "phx-click-away") != [] == open?
        assert Floki.attribute(panel, "phx-window-keydown") != [] == open?
        assert Floki.attribute(panel, "phx-key") == ["Escape"]
        assert Floki.attribute(panel, "aria-label") == if(open?, do: ["Filters"], else: [])

        assert "hidden" in (Floki.attribute(panel, "class") |> hd() |> String.split()) ==
                 not open?

        [form] = Floki.find(panel, "form#payment-batches-filters-form-3")
        assert Floki.attribute(form, "phx-submit") == ["apply_filters"]

        assert form |> Floki.find("fieldset legend") |> Floki.text() |> String.trim() ==
                 "Creation Date"

        [hint] = Floki.find(form, "#payment-batches-filters-hint")

        assert hint |> Floki.text() |> String.trim() ==
                 "If both dates are specified, they will be interpreted as a range."

        for {name, label, value} <- [
              {"created_after", "After", "2026-03-01T09:00"},
              {"created_before", "and/or before", ""}
            ] do
          [input] = Floki.find(form, ~s(input[name="#{name}"]))
          assert Floki.attribute(input, "type") == ["datetime-local"]
          assert Floki.attribute(input, "value") == [value]
          [id] = Floki.attribute(input, "id")
          assert Floki.find(form, ~s(label[for="#{id}"])) |> Floki.text() == label

          assert input |> Floki.attribute("aria-describedby") |> hd() |> String.split() ==
                   ["payment-batches-filters-hint"]

          assert Floki.attribute(input, "aria-invalid") == []
        end

        assert Floki.attribute(form, ~s(input[type="hidden"][name="created_by"]), "value") ==
                 ["api"]

        [creator] = Floki.find(form, "#payment-batches-filters-created_by-3")
        assert Floki.attribute(creator, "phx-hook") == ["AccessibleFilterDropdown"]

        assert creator |> Floki.attribute("phx-click-away") |> hd() |> Jason.decode!() ==
                 [["hide", %{"to" => "#payment-batches-filters-created_by-3-options"}]]

        [trigger] =
          Floki.find(
            creator,
            "button#payment-batches-filters-created_by-3-trigger[data-filter-trigger]"
          )

        assert Floki.attribute(trigger, "type") == ["button"]
        assert Floki.attribute(trigger, "aria-expanded") == ["false"]

        assert Floki.attribute(trigger, "aria-controls") == [
                 "payment-batches-filters-created_by-3-options"
               ]

        assert Floki.attribute(trigger, "aria-labelledby") == [
                 "payment-batches-filters-created_by-3-label payment-batches-filters-created_by-3-text"
               ]

        assert form
               |> Floki.find("#payment-batches-filters-created_by-3-label")
               |> Floki.text()
               |> String.trim() == "Created by"

        shown =
          for span <- Floki.find(trigger, "#payment-batches-filters-created_by-3-text span"),
              Floki.attribute(span, "hidden") == [],
              do: Floki.text(span)

        assert shown == ["API"]

        list =
          Floki.find(creator, "#payment-batches-filters-created_by-3-options[data-filter-panel]")

        assert for(o <- Floki.find(list, "button"), do: String.trim(Floki.text(o))) ==
                 ["Select option", "Hal Turner", "API"]

        for option <- Floki.find(list, "button"),
            do: assert(Floki.attribute(option, "type") == ["button"])

        assert list
               |> Floki.find(~s(button[aria-current="true"]))
               |> Floki.text()
               |> String.trim() ==
                 "API"

        assert trigger |> Floki.attribute("phx-click") |> hd() |> Jason.decode!() ==
                 [["toggle", %{"to" => "#payment-batches-filters-created_by-3-options"}]]

        assert Floki.attribute(list, "phx-hook") == ["DropdownListFocus"]

        assert [_input] =
                 Floki.find(
                   form,
                   ~s(input#payment-batches-filters-created_by-3-value[name="created_by"])
                 )

        for key <- ["none", "author-7", "api"] do
          assert [_span] =
                   Floki.find(trigger, "#payment-batches-filters-created_by-3-text-#{key}")
        end

        for {value, key} <- [{"author-7", "author-7"}, {"api", "api"}, {"", "none"}] do
          [click] =
            Floki.attribute(
              list,
              "#payment-batches-filters-created_by-3-options-#{key}",
              "phx-click"
            )

          assert Jason.decode!(click) == [
                   [
                     "set_attr",
                     %{
                       "attr" => ["value", value],
                       "to" => "#payment-batches-filters-created_by-3-value"
                     }
                   ],
                   [
                     "set_attr",
                     %{
                       "attr" => ["hidden", "hidden"],
                       "to" => "#payment-batches-filters-created_by-3-text > span"
                     }
                   ],
                   [
                     "remove_attr",
                     %{
                       "attr" => "hidden",
                       "to" => "#payment-batches-filters-created_by-3-text-#{key}"
                     }
                   ],
                   [
                     "remove_attr",
                     %{
                       "attr" => "aria-current",
                       "to" => "#payment-batches-filters-created_by-3-options [aria-current]"
                     }
                   ],
                   [
                     "set_attr",
                     %{
                       "attr" => ["aria-current", "true"],
                       "to" => "#payment-batches-filters-created_by-3-options-#{key}"
                     }
                   ],
                   ["hide", %{"to" => "#payment-batches-filters-created_by-3-options"}],
                   ["focus", %{"to" => "#payment-batches-filters-created_by-3-trigger"}]
                 ]
        end

        refute Floki.text(form) =~ "Template"

        [cancel] =
          form |> Floki.find("button") |> Enum.filter(&(String.trim(Floki.text(&1)) == "Cancel"))

        assert Floki.attribute(cancel, "phx-click") != []
        assert Floki.attribute(cancel, "type") == ["button"]
        [apply] = Floki.find(form, ~s(button[type="submit"]))
        assert apply |> Floki.text() |> String.trim() == "Apply"
      end
    end

    test "the panel is kept inside a narrow or zoomed window" do
      [panel] = Floki.find(render_filter_panel(open: true), "#payment-batches-filters-panel")
      assert Floki.attribute(panel, "phx-hook") == ["KeepInViewport"]
    end

    test "the Filter button says inside its name how many filters are applied; a search is not one" do
      for {count, text} <- [{2, "2 filters applied"}, {1, "1 filter applied"}, {0, nil}] do
        doc = render_filter_panel(active_count: count)
        [button] = Floki.find(doc, "button#payment-batches-filters-button")
        assert Floki.attribute(button, "aria-label") == []

        case text do
          nil ->
            assert Floki.find(button, ".sr-only") == []
            assert Floki.find(button, "[data-filters-applied]") == []

            assert Floki.attribute(doc, "#payment-batches-filters-clear", "disabled") == [
                     "disabled"
                   ]

          text ->
            assert button |> Floki.find(".sr-only") |> Floki.text() == text
            assert [_dot] = Floki.find(button, "[data-filters-applied]")
            assert Floki.attribute(doc, "#payment-batches-filters-clear", "disabled") == []
        end
      end
    end

    test "each rejected field shows its error under it, announced, and is marked invalid" do
      message = "The before date must be later than the after date."
      doc = render_filter_panel(open: true, errors: %{created_before: message})

      [before] = Floki.find(doc, ~s(input[name="created_before"]))
      assert Floki.attribute(before, "aria-invalid") == ["true"]
      [described_by] = Floki.attribute(before, "aria-describedby")
      [error_id] = String.split(described_by) -- ["payment-batches-filters-hint"]
      assert doc |> Floki.find("##{error_id}") |> Floki.text() |> String.trim() == message
      assert [alert] = Floki.find(doc, ~s(#payment-batches-filters-panel [role="alert"]))
      assert Floki.text(alert) =~ message

      [after_input] = Floki.find(doc, ~s(input[name="created_after"]))
      assert Floki.attribute(after_input, "aria-invalid") == []
    end
  end

  describe "the code table under a filter" do
    test "a settled empty result names the criteria and offers to clear the filters, and the search when there is one" do
      for {search, buttons} <- [
            {"", [{"clear_filters", "Clear All Filters"}]},
            {"zz", [{"clear_filters", "Clear All Filters"}, {"clear_search", "Clear Search"}]}
          ] do
        html =
          render_component(&PaymentCodes.code_table/1,
            codes: AsyncResult.ok(AsyncResult.loading(), %{model: nil, total_count: 0}),
            offset: 0,
            limit: 20,
            retry: "retry_load",
            search: search,
            clear: "clear_search",
            filtered: true,
            clear_filters: "clear_filters"
          )

        [no_match] = html |> Floki.parse_document!() |> Floki.find("#payment-codes-no-match")
        assert Floki.text(no_match) =~ "No codes match the current search or filters."
        refute Floki.text(no_match) =~ "No codes in this batch match"

        assert for(
                 button <- Floki.find(no_match, "button"),
                 do: {hd(Floki.attribute(button, "phx-click")), String.trim(Floki.text(button))}
               ) == buttons

        refute html =~ "This batch has no codes."
      end
    end
  end
end
