defmodule OliWeb.Components.DesignTokens.Primitives.ToolbarTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest

  alias OliWeb.Components.DesignTokens.Primitives.Toolbar

  describe "toolbar/1" do
    test "wraps its content in the token-styled box and keeps the caller's layout classes" do
      assigns = %{}

      document =
        ~H"""
        <Toolbar.toolbar id="batches-toolbar" class="w-full sm:w-auto">
          <input id="batches-search" type="search" aria-label="Search batches" />
        </Toolbar.toolbar>
        """
        |> rendered_to_string()
        |> Floki.parse_fragment!()

      assert [box] = Floki.find(document, "div#batches-toolbar")
      assert [_search] = Floki.find(box, "input#batches-search")

      for class <- [
            "border-Border-border-default",
            "bg-Background-bg-secondary",
            "shadow-[0px_2px_6.099999904632568px_0px_rgba(0,0,0,0.10)]",
            "w-full",
            "sm:w-auto"
          ] do
        assert class in class_list(box)
      end
    end
  end

  defp class_list(element) do
    element
    |> Floki.attribute("class")
    |> Enum.flat_map(&String.split/1)
  end
end
