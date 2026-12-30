defmodule OliWeb.Delivery.Instructor.PreviewViewSwitchTest do
  use Oli.DataCase, async: true

  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.SystemRole
  alias Oli.Delivery.PreviewContext
  alias Oli.Delivery.Sections
  alias OliWeb.Delivery.Instructor.{PreviewReturn, PreviewViewSwitch}

  @section "math"
  @return %{path: "/sections/math/remix", label: "Return to Customize Content"}

  describe "preview_view/1" do
    setup do
      section = insert(:section)
      instructor = insert(:user)
      learner = insert(:user)
      admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)

      Sections.enroll(instructor.id, section.id, [ContextRoles.get_role(:context_instructor)])
      Sections.enroll(learner.id, section.id, [ContextRoles.get_role(:context_learner)])

      %{section: section, instructor: instructor, learner: learner, admin: admin}
    end

    test "Instructor View routes are always the instructor perspective", %{section: section} do
      assert PreviewViewSwitch.preview_view(%{instructor_view: true, section: section}) ==
               :instructor
    end

    test "ordinary routes are Student Preview for section instructors and admins in a preview", %{
      section: section,
      instructor: instructor,
      admin: admin
    } do
      {:ok, context} = PreviewContext.establish(admin, section)

      assert PreviewViewSwitch.preview_view(%{section: section, current_user: instructor}) ==
               :student

      assert PreviewViewSwitch.preview_view(%{
               section: section,
               current_author: admin,
               current_user: context.preview_user,
               preview_context: context
             }) == :student
    end

    test "an admin's tab without a preview context runs as the real learner and gets no preview perspective",
         %{section: section, learner: learner, admin: admin} do
      assert PreviewViewSwitch.preview_view(%{
               section: section,
               current_author: admin,
               current_user: learner,
               preview_context: nil
             }) == nil
    end

    test "learners get no preview perspective", %{section: section, learner: learner} do
      assert PreviewViewSwitch.preview_view(%{section: section, current_user: learner}) == nil
    end

    test "a template preview gets no preview perspective, even for an admin", %{
      section: section,
      admin: admin
    } do
      assert PreviewViewSwitch.preview_view(%{
               template_preview_mode: true,
               section: section,
               current_author: admin
             }) == nil
    end

    test "a Full Course Preview section gets no preview perspective, even for instructors and admins",
         %{instructor: instructor, admin: admin} do
      preview = insert(:section, type: :preview)
      Sections.enroll(instructor.id, preview.id, [ContextRoles.get_role(:context_instructor)])

      assert PreviewViewSwitch.preview_view(%{section: preview, current_user: instructor}) == nil
      assert PreviewViewSwitch.preview_view(%{section: preview, current_author: admin}) == nil
    end
  end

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

  describe "path/4 with a preview context" do
    test "keeps the preview context in both directions, with the resource and the Return" do
      for {current_view, from, to} <- [
            {:instructor, "/sections/math/instructor/lesson/intro",
             "/sections/math/lesson/intro"},
            {:student, "/sections/math/lesson/intro", "/sections/math/instructor/lesson/intro"}
          ] do
        url = from <> "?" <> URI.encode_query(%{"preview_ctx" => "token"})

        %URI{path: path, query: query} =
          url |> PreviewViewSwitch.path(@section, current_view, @return) |> URI.parse()

        assert path == to

        assert URI.decode_query(query) == %{
                 "preview_ctx" => "token",
                 "return_to" => "/sections/math/remix"
               }
      end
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

    test "falls back to the Instructor Dashboard when there is no known origin" do
      dashboard = %{
        label: "Exit to Instructor Dashboard",
        path: "/sections/math/instructor_dashboard/insights/dashboard"
      }

      assert PreviewReturn.resolve(@section, nil) == dashboard
      assert PreviewReturn.resolve(@section, "https://evil.com") == dashboard
      assert PreviewReturn.resolve(@section, "/sections/other/manage") == dashboard
      assert PreviewReturn.fallback_context(@section) == dashboard
    end

    test "return_to_params/1 only carries a resolved destination" do
      assert PreviewReturn.return_to_params(@return) == %{"return_to" => "/sections/math/remix"}
      assert PreviewReturn.return_to_params(nil) == %{}
    end

    test "put_return_to/2 adds the resolved destination to maps and keyword lists" do
      assert PreviewReturn.put_return_to(%{selected_view: "gallery"}, @return) ==
               %{selected_view: "gallery", return_to: "/sections/math/remix"}

      assert PreviewReturn.put_return_to([request_path: "/back"], @return) ==
               [request_path: "/back", return_to: "/sections/math/remix"]

      assert PreviewReturn.put_return_to([request_path: "/back"], nil) == [request_path: "/back"]
      assert PreviewReturn.put_return_to(%{}, %{path: nil}) == %{}
    end
  end
end
