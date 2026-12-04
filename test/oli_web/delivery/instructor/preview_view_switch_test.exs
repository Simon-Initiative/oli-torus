defmodule OliWeb.Delivery.Instructor.PreviewViewSwitchTest do
  use ExUnit.Case, async: true

  alias OliWeb.Delivery.Instructor.{PreviewReturn, PreviewViewSwitch}

  @section "math"
  @return %{path: "/sections/math/remix", label: "Return to Customize Content"}

  describe "path/4 from Instructor View" do
    test "keeps the resource and maps to the ordinary delivery route" do
      for {instructor_path, student_path} <- [
            {"/sections/math/instructor", "/sections/math"},
            {"/sections/math/instructor/learn", "/sections/math/learn"},
            {"/sections/math/instructor/student_schedule", "/sections/math/student_schedule"},
            {"/sections/math/instructor/lesson/intro", "/sections/math/lesson/intro"},
            {"/sections/math/instructor/container/unit-1", "/sections/math/container/unit-1"},
            {"/sections/math/instructor/page/adaptive", "/sections/math/lesson/adaptive"}
          ] do
        assert PreviewViewSwitch.path(instructor_path, @section, :instructor, nil) == student_path
      end
    end

    test "keeps view params, drops local back navigation, and carries the original Return" do
      url =
        "http://localhost/sections/math/instructor/learn?" <>
          URI.encode_query(%{
            "target_resource_id" => "12",
            "request_path" => "/sections/math/instructor",
            "return_to" => "/sections/math/somewhere-else"
          })

      path = PreviewViewSwitch.path(url, @section, :instructor, @return)
      %URI{path: "/sections/math/learn", query: query} = URI.parse(path)

      assert URI.decode_query(query) == %{
               "target_resource_id" => "12",
               "return_to" => "/sections/math/remix"
             }
    end

    test "returns nil for pages without a student equivalent" do
      for path <- [
            "/sections/math/instructor/lesson/intro/selection/selection-1",
            "/sections/math/instructor/page/adaptive/adaptive_screen/screen-1",
            "/sections/other/instructor/lesson/intro"
          ] do
        assert PreviewViewSwitch.path(path, @section, :instructor, nil) == nil
      end
    end
  end

  describe "path/4 from Student Preview" do
    test "keeps the resource and maps to the Instructor View route" do
      for {student_path, instructor_path} <- [
            {"/sections/math", "/sections/math/instructor"},
            {"/sections/math/learn", "/sections/math/instructor/learn"},
            {"/sections/math/lesson/intro", "/sections/math/instructor/lesson/intro"},
            {"/sections/math/lesson/intro/attempt/guid/review",
             "/sections/math/instructor/lesson/intro"},
            {"/sections/math/prologue/intro", "/sections/math/instructor/lesson/intro"},
            {"/sections/math/container/unit-1", "/sections/math/instructor/container/unit-1"},
            {"/sections/math/adaptive_lesson/adaptive", "/sections/math/instructor/page/adaptive"}
          ] do
        assert PreviewViewSwitch.path(student_path, @section, :student, @return) ==
                 instructor_path <> "?return_to=%2Fsections%2Fmath%2Fremix"
      end
    end

    test "returns nil for pages without an Instructor View equivalent" do
      assert PreviewViewSwitch.path("/sections/math/certificate/guid", @section, :student, nil) ==
               nil
    end
  end

  describe "PreviewReturn origins" do
    test "labels Course Content, Overview, and Manage entries" do
      assert %{label: "Return to Course Content"} =
               PreviewReturn.resolve(
                 @section,
                 "/sections/math/instructor_dashboard/overview/course_content"
               )

      assert %{label: "Return to Overview"} = PreviewReturn.resolve(@section, "/sections/math")

      assert %{label: "Return to Manage", path: "/sections/math/manage"} =
               PreviewReturn.resolve(@section, "/sections/math/manage")
    end

    test "return_to_params/1 only carries a resolved destination" do
      assert PreviewReturn.return_to_params(@return) == %{"return_to" => "/sections/math/remix"}
      assert PreviewReturn.return_to_params(nil) == %{}
    end
  end
end
