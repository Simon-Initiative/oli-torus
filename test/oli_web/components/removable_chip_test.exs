defmodule OliWeb.Components.RemovableChipTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias OliWeb.Components.RemovableChip

  test "renders the label, the remove event with its values, and extra attributes" do
    html =
      render_component(&RemovableChip.removable_chip/1,
        label: "student@example.edu",
        remove_label: "Recipient: student@example.edu, remove",
        on_remove: "remove_recipient",
        target: "#modal",
        values: %{student_id: 12},
        "data-overflow-chip": true
      )

    assert html =~ ~s(data-overflow-chip)
    assert html =~ ~s(phx-click="remove_recipient")
    assert html =~ ~s(phx-target="#modal")
    assert html =~ ~s(phx-value-student_id="12")
    assert html =~ ~s(aria-label="Recipient: student@example.edu, remove")
    assert html =~ ~s(title="student@example.edu")
  end

  test "leaves out the target when none is given" do
    html =
      render_component(&RemovableChip.removable_chip/1,
        label: "Family: Account",
        remove_label: "Remove filter Family: Account",
        on_remove: "remove_filter"
      )

    refute html =~ "phx-target"
  end
end
