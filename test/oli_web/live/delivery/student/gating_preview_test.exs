defmodule OliWeb.Delivery.Student.GatingPreviewTest do
  use ExUnit.Case, async: true

  alias OliWeb.Delivery.Student.GatingPreview

  defp mounted_socket(assigns) do
    {:cont, socket} =
      GatingPreview.on_mount(:default, %{}, %{}, %Phoenix.LiveView.Socket{
        assigns: Map.put(assigns, :__changed__, %{})
      })

    socket
  end

  describe "eligible?/1" do
    test "is true only for Student Preview of a restricted page" do
      assert GatingPreview.eligible?(%{preview_view: :student, show_blocking_gates?: true})
      refute GatingPreview.eligible?(%{preview_view: :student, show_blocking_gates?: false})
      refute GatingPreview.eligible?(%{preview_view: :instructor, show_blocking_gates?: true})
      refute GatingPreview.eligible?(%{preview_view: nil, show_blocking_gates?: true})
      refute GatingPreview.eligible?(%{show_blocking_gates?: true})
    end

    test "is false in a secure assessment session" do
      refute GatingPreview.eligible?(%{
               preview_view: :student,
               show_blocking_gates?: true,
               user_session: %{scope: %{}}
             })
    end
  end

  describe "on_mount/4" do
    test "starts restricted with no announcement and stores eligibility" do
      socket = mounted_socket(%{preview_view: :student, show_blocking_gates?: true})

      assert socket.assigns.gating_preview_eligible?
      refute socket.assigns.gating_preview_revealed?
      assert socket.assigns.gating_preview_status == ""

      refute mounted_socket(%{preview_view: nil, show_blocking_gates?: true}).assigns.gating_preview_eligible?
    end
  end

  describe "toggle/1" do
    test "reveals and restores the page with matching announcements when eligible" do
      socket = mounted_socket(%{preview_view: :student, show_blocking_gates?: true})

      revealed = GatingPreview.toggle(socket)
      assert revealed.assigns.gating_preview_revealed?
      assert revealed.assigns.gating_preview_status == "Page content shown for preview."

      restored = GatingPreview.toggle(revealed)
      refute restored.assigns.gating_preview_revealed?
      assert restored.assigns.gating_preview_status == "Restricted view restored."
    end

    test "leaves the socket unchanged when not eligible" do
      socket = mounted_socket(%{preview_view: nil, show_blocking_gates?: true})

      assert GatingPreview.toggle(socket) == socket
    end
  end

  describe "requested_state/1" do
    test "reads the preview_gating parameter" do
      assert GatingPreview.requested_state(%{"preview_gating" => "revealed"}) == :revealed
      assert GatingPreview.requested_state(%{"preview_gating" => "restricted"}) == :restored
      assert GatingPreview.requested_state(%{"preview_gating" => "other"}) == :restricted
      assert GatingPreview.requested_state(%{}) == :restricted
    end
  end

  describe "status_text/1" do
    test "announces only after a toggle reload" do
      assert GatingPreview.status_text(:revealed) == "Page content shown for preview."
      assert GatingPreview.status_text(:restored) == "Restricted view restored."
      assert GatingPreview.status_text(:restricted) == ""
    end
  end
end
