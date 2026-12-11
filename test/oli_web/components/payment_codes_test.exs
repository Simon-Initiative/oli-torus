defmodule OliWeb.Components.PaymentCodesTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias OliWeb.Components.PaymentCodes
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
end
