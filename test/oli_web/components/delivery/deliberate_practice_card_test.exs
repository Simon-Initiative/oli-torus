defmodule OliWeb.Components.Delivery.DeliberatePracticeCardTest do
  use OliWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias OliWeb.Components.Delivery.DeliberatePractice

  describe "practice_card/1" do
    test "uses the instructor preview lesson route in preview mode" do
      assigns = %{
        dark: false,
        practice: %{
          title: "Practice Title",
          slug: "practice-title",
          intro_content: nil,
          poster_image: nil
        },
        section_slug: "test-section",
        instructor_view: true
      }

      html = render_component(&DeliberatePractice.practice_card/1, assigns)

      assert html =~ "/sections/test-section/instructor/lesson/practice-title"
      assert html =~ "request_path=%2Fsections%2Ftest-section%2Finstructor%2Fpractice"
    end
  end
end
