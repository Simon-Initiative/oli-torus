defmodule OliWeb.Delivery.Student.UtilsTest do
  use OliWeb.ConnCase

  import Oli.Factory
  import Phoenix.LiveViewTest

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.Page.PageContext
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.PostProcessing
  alias Oli.Delivery.Sections.SectionResourceDepot
  alias Oli.Resources
  alias OliWeb.Delivery.Student.Utils

  test "page headers retain operative dates for removed assignments" do
    settings = %Oli.Delivery.Settings.Combined{
      removed_from_schedule: true,
      scheduling_type: :due_by,
      start_date: ~U[2027-01-01 00:00:00Z],
      end_date: ~U[2027-06-01 00:00:00Z]
    }

    context =
      struct(PageContext,
        page: %Oli.Resources.Revision{title: "Optional page"},
        effective_settings: settings
      )

    html =
      render_component(&Utils.page_header/1,
        page_context: context,
        ctx: %OliWeb.Common.SessionContext{
          local_tz: "Etc/UTC",
          browser_timezone: "Etc/UTC",
          author: nil,
          user: nil,
          is_liveview: true
        },
        objectives: [],
        index: nil,
        container_label: nil,
        has_assignments?: false
      )

    assert html =~ "Optional page"
    assert html =~ ~s(data-role="page schedule")
    assert html =~ ~s(data-role="page start schedule")
    assert context.effective_settings.end_date == ~U[2027-06-01 00:00:00Z]
  end

  describe "reset_attempts_button/1" do
    test "shows Refresh Activities for an empty attempt whose authored page has activities" do
      html =
        render_component(&Utils.reset_attempts_button/1,
          activity_count: 0,
          advanced_delivery: false,
          page_context: page_context_with_content(activity_content()),
          section_slug: "section"
        )

      assert html =~ ~s(id="reset_answers")
      assert html =~ "Refresh Activities"
      refute html =~ "Reset Answers"
    end

    test "shows Reset Answers when the attempt has realized activities" do
      html =
        render_component(&Utils.reset_attempts_button/1,
          activity_count: 1,
          advanced_delivery: false,
          page_context: page_context_with_content(activity_content()),
          section_slug: "section"
        )

      assert html =~ ~s(id="reset_answers")
      assert html =~ "Reset Answers"
      refute html =~ "Refresh Activities"
    end

    test "does not show a reset action for a content-only page" do
      html =
        render_component(&Utils.reset_attempts_button/1,
          activity_count: 0,
          advanced_delivery: false,
          page_context: page_context_with_content(%{"model" => []}),
          section_slug: "section"
        )

      refute html =~ ~s(id="reset_answers")
      refute html =~ "Refresh Activities"
    end
  end

  describe "go_to_course_button/1" do
    test "links to the student course home" do
      html =
        render_component(&Utils.go_to_course_button/1,
          section_slug: "math"
        )

      assert html =~ ~s(id="go_to_course_button")
      assert html =~ ~s(href="/sections/math")
      assert html =~ "Go to Course"
    end

    test "links to the instructor course home in preview" do
      html =
        render_component(&Utils.go_to_course_button/1,
          section_slug: "math",
          instructor_view: true
        )

      assert html =~ ~s(href="/sections/math/instructor")
    end
  end

  describe "required_survey_submitted?/1" do
    test "recognizes a submitted standalone activity on the current page" do
      page_context = %{
        resource_attempts: [
          %{content: %{"model" => [%{"type" => "activity-reference", "activity_id" => 1}]}}
        ],
        activities: %{1 => %{lifecycle_state: :evaluated}}
      }

      assert Utils.required_survey_submitted?(page_context)
    end

    test "requires every current page activity to be submitted" do
      page_context = %{
        resource_attempts: [
          %{
            content: %{
              "model" => [
                %{"type" => "activity-reference", "activity_id" => 1},
                %{"type" => "activity-reference", "activity_id" => 2}
              ]
            }
          }
        ],
        activities: %{1 => %{lifecycle_state: :evaluated}, 2 => %{lifecycle_state: :active}}
      }

      refute Utils.required_survey_submitted?(page_context)
    end
  end

  describe "build_html/3" do
    test "renders Learning Objectives elements with objectives from the current container" do
      %{section: section, resources: resources, revisions: revisions, project: project} =
        create_full_project_with_objectives()

      author = hd(project.authors)
      user = insert(:user)

      {:ok, _enrollment} =
        Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, _} =
        Resources.update_revision(revisions.page_revision_2, %{
          author_id: author.id,
          content: learning_objectives_content(),
          activity_refs: [resources.act_resource_y.id, resources.act_resource_z.id]
        })

      PostProcessing.apply(section, :related_activities)
      SectionResourceDepot.process_table_creation(section.id)

      page_context =
        PageContext.create_for_visit(section, revisions.page_revision_2.slug, user, UUID.uuid4())

      html =
        Utils.build_html(
          %{
            section: section,
            page_context: page_context,
            request_path: nil,
            selected_view: nil
          },
          :delivery,
          is_liveview: true
        )
        |> IO.iodata_to_binary()

      assert html =~ "Learning Objectives"
      assert html =~ "Objective C"
      assert html =~ "Objective C1"
      assert html =~ "Objective D"
    end

    test "renders Learning Objectives Summary base section in LiveView delivery" do
      %{section: section, resources: resources, revisions: revisions, project: project} =
        create_full_project_with_objectives()

      author = hd(project.authors)
      user = insert(:user)

      {:ok, _enrollment} =
        Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])

      {:ok, section} = put_section_fields(section, %{assistant_enabled: true})

      {:ok, _} =
        Resources.update_revision(revisions.page_revision_2, %{
          author_id: author.id,
          content: learning_objectives_summary_content(resources),
          activity_refs: [resources.act_resource_y.id, resources.act_resource_z.id]
        })

      section_resource =
        Sections.get_section_resource(section.id, revisions.page_revision_2.resource_id)

      {:ok, section_resource} =
        put_section_resource_fields(section_resource, %{ai_enabled: true})

      SectionResourceDepot.update_section_resource(section_resource)

      PostProcessing.apply(section, :related_activities)
      SectionResourceDepot.process_table_creation(section.id)

      page_context =
        PageContext.create_for_visit(section, revisions.page_revision_2.slug, user, UUID.uuid4())

      html =
        Utils.build_html(
          %{
            section: section,
            page_context: page_context,
            request_path: nil,
            selected_view: nil
          },
          :delivery,
          is_liveview: true
        )
        |> IO.iodata_to_binary()

      assert html =~ "learning-objectives-element learning-objectives-summary"
      assert html =~ "What is proficiency and how is it estimated?"
      refute html =~ "Recommended Review"
      refute html =~ "Objective C"
      refute html =~ "Show next steps"
    end
  end

  defp page_context_with_content(content) do
    %{
      review_mode: false,
      page: %{slug: "page", content: content},
      resource_attempts: [%{attempt_guid: "attempt-guid"}]
    }
  end

  defp activity_content do
    %{
      "model" => [
        %{"type" => "activity-reference", "activity_id" => 1, "id" => "activity-reference"}
      ]
    }
  end

  describe "week_range/2" do
    test "calculates the correct week range based on week number and start date" do
      section_start_date = ~U[2024-01-01 00:00:00Z]
      {start_date, end_date} = Utils.week_range(5, section_start_date)

      assert start_date == ~D[2024-01-28]
      assert end_date == ~D[2024-02-03]
    end

    test "returns the first week when week number is 1" do
      section_start_date = ~U[2024-01-01 00:00:00Z]
      {start_date, end_date} = Utils.week_range(1, section_start_date)

      assert start_date == ~D[2023-12-31]
      assert end_date == ~D[2024-01-06]
    end

    test "adjusts for weeks later in the year" do
      section_start_date = ~U[2024-01-01 00:00:00Z]
      {start_date, end_date} = Utils.week_range(10, section_start_date)

      assert start_date == ~D[2024-03-03]
      assert end_date == ~D[2024-03-09]
    end

    test "handles leap year adjustments" do
      section_start_date = ~U[2020-01-01 00:00:00Z]
      {start_date, end_date} = Utils.week_range(10, section_start_date)

      assert start_date == ~D[2020-03-01]
      assert end_date == ~D[2020-03-07]
    end
  end

  describe "days_difference/3" do
    setup do
      stub_real_current_time()

      [
        context: %OliWeb.Common.SessionContext{
          browser_timezone: "America/Montevideo",
          local_tz: "America/Montevideo",
          author: nil,
          user: nil,
          is_liveview: false
        }
      ]
    end

    test "returns the correct label when the resource end date is today", %{context: ctx} do
      today = Oli.DateTime.utc_now()
      assert Utils.days_difference(today, :due_by, ctx) == "Due Today"
      assert Utils.days_difference(today, :read_by, ctx) == "Suggested for Today"
    end

    test "returns '1 day left' when the resource end date is tomorrow", %{context: ctx} do
      tomorrow = Oli.DateTime.utc_now() |> Timex.shift(days: 1)
      assert Utils.days_difference(tomorrow, :due_by, ctx) == "1 day left"
    end

    test "returns the correct label when the resource end date was yesterday", %{context: ctx} do
      yesterday = Oli.DateTime.utc_now() |> Timex.shift(days: -1)
      assert Utils.days_difference(yesterday, :due_by, ctx) == "Past Due by a day"
      assert Utils.days_difference(yesterday, :read_by, ctx) == "Past suggested date by a day"
    end

    test "returns the correct label when the resource end date was X days ago", %{context: ctx} do
      days_ago = 5
      past_date = Oli.DateTime.utc_now() |> Timex.shift(days: -days_ago)
      assert Utils.days_difference(past_date, :due_by, ctx) == "Past Due by #{days_ago} days"

      assert Utils.days_difference(past_date, :read_by, ctx) ==
               "Past suggested date by #{days_ago} days"
    end

    test "returns 'X days left' when the resource end date is X days in the future", %{
      context: ctx
    } do
      days_ahead = 7
      future_date = Oli.DateTime.utc_now() |> Timex.shift(days: days_ahead)
      assert Utils.days_difference(future_date, :due_by, ctx) == "#{days_ahead} days left"
    end

    test "still returns the correct label when the resource end date was yesterday but less than 24 hours ago",
         %{
           context: ctx
         } do
      # Stub the current time to 3:00:00 AM in UTC, which is 12:00:00 AM the 24th in Montevideo
      stub_current_time(~U[2024-06-24 03:00:00Z])

      # The end date is 2:59:59 AM in UTC, which is 11:59:59 PM the 23th in Montevideo
      previous_day = ~U[2024-06-24 02:59:59Z]
      assert Utils.days_difference(previous_day, :due_by, ctx) == "Past Due by a day"
      assert Utils.days_difference(previous_day, :read_by, ctx) == "Past suggested date by a day"
    end

    test "still returns 'X days left' when the resource end date cannot be localized" do
      ctx = nil
      days_ahead = 7
      future_date = Oli.DateTime.utc_now() |> Timex.shift(days: days_ahead)
      assert Utils.days_difference(future_date, :due_by, ctx) == "#{days_ahead} days left"
    end
  end

  describe "parse_score/1" do
    test "rounds a score to two decimal places and returns a float if not a whole number" do
      assert Utils.parse_score(84.236) == 84.24
    end

    test "rounds a score to two decimal places and returns an integer if a whole number" do
      assert Utils.parse_score(85.00) == 85
    end

    test "returns an integer if the score is already a whole number" do
      assert Utils.parse_score(90.0) == 90
    end

    test "handles negative numbers correctly" do
      assert Utils.parse_score(-85.555) == -85.56
      assert Utils.parse_score(-42.0) == -42
    end

    test "handles zero correctly" do
      assert Utils.parse_score(0.0) == 0
    end

    test "handles small floating-point numbers correctly" do
      assert Utils.parse_score(0.004) == 0.00
      assert Utils.parse_score(0.005) == 0.01
    end
  end

  describe "attempt_expires?/4" do
    test "returns false when an attempt does not expire" do
      refute Utils.attempt_expires?(:submitted, 0, :allow, ~U[2024-05-12 00:15:00Z])
      refute Utils.attempt_expires?(:submitted, 0, :allow, nil)
      refute Utils.attempt_expires?(:submitted, 10, :allow, ~U[2024-05-12 00:15:00Z])
      refute Utils.attempt_expires?(:submitted, 10, :disallow, ~U[2024-05-12 00:15:00Z])
      refute Utils.attempt_expires?(:active, 0, :allow, ~U[2024-05-12 00:15:00Z])
    end

    test "returns true when an attempt expires" do
      assert Utils.attempt_expires?(:active, 0, :disallow, ~U[2024-05-12 00:15:00Z])
      assert Utils.attempt_expires?(:active, 10, :disallow, ~U[2024-05-12 00:15:00Z])
      assert Utils.attempt_expires?(:active, 10, :allow, ~U[2024-05-12 00:15:00Z])
    end
  end

  describe "effective_attempt_expiration_date/4" do
    setup do
      stub_current_time(~U[2024-05-12 10:00:00Z])
      :ok
    end

    test "returns the end date when late submit is disallowed and there is no time limit" do
      assert Utils.effective_attempt_expiration_date(
               ~U[2024-05-12 09:30:00Z],
               0,
               :disallow,
               ~U[2024-05-20 09:30:00Z]
             ) == ~U[2024-05-20 09:30:00Z]
    end

    test "returns the calculated end date (inserted at + time limit) when late submit is allowed and there is a time limit" do
      assert Utils.effective_attempt_expiration_date(
               ~U[2024-05-12 09:30:00Z],
               15,
               :allow,
               ~U[2024-05-20 09:30:00Z]
             ) == ~U[2024-05-12 09:45:00.000000Z]
    end

    test "returns end date if the calculated end date (inserted at + time limit) is later than the end date" do
      assert Utils.effective_attempt_expiration_date(
               ~U[2024-05-12 09:30:00Z],
               15,
               :disallow,
               ~U[2024-05-12 09:40:00Z]
             ) == ~U[2024-05-12 09:40:00Z]
    end

    test "returns the calculated end date (inserted at + time limit) if the end date is later than the calculated one" do
      assert Utils.effective_attempt_expiration_date(
               ~U[2024-05-12 09:30:00Z],
               15,
               :disallow,
               ~U[2024-05-12 10:00:00Z]
             ) == ~U[2024-05-12 09:45:00.000000Z]
    end
  end

  describe "format_time_remaining/1" do
    setup do
      stub_current_time(~U[2024-05-12 10:00:00Z])
      :ok
    end

    test "returns an hour time remaining format if the remaining time is minor than a day" do
      assert Utils.format_time_remaining(~U[2024-05-12 11:30:03Z]) == "01:30:03"
    end

    test "returns an day time remaining format if the remaining time is bigger than a day" do
      assert Utils.format_time_remaining(~U[2024-05-14 11:30:20Z]) == "02:01:30:20"
    end

    test "returns zero time left in hour format if time remaining is negative" do
      assert Utils.format_time_remaining(~U[2024-05-10 11:30:20Z]) == "00:00:00"
    end
  end

  describe "parse_minutes/1" do
    test "parses the minutes into a human-readable format" do
      assert Utils.parse_minutes(1) == "1 minute"
      assert Utils.parse_minutes(5) == "5 minutes"
      assert Utils.parse_minutes(60) == "60 minutes"
      assert Utils.parse_minutes(90) == "1 hour and 30 minutes"
      assert Utils.parse_minutes(120) == "2 hours"
      assert Utils.parse_minutes(125) == "2 hours and 5 minutes"
    end
  end

  describe "preview-aware route helpers" do
    test "builds preview and normal section home paths" do
      assert Utils.section_home_path("math") == "/sections/math"
      assert Utils.section_home_path("math", true) == "/sections/math/instructor"
    end

    test "builds preview-aware learn and lesson paths without leaking instructor_view into query params" do
      assert Utils.learn_live_path("math",
               instructor_view: true,
               request_path: "/sections/math/instructor"
             ) ==
               "/sections/math/instructor/learn?request_path=%2Fsections%2Fmath%2Finstructor"

      assert Utils.lesson_live_path("math", "intro",
               instructor_view: true,
               request_path: "/sections/math/instructor"
             ) ==
               "/sections/math/instructor/lesson/intro?request_path=%2Fsections%2Fmath%2Finstructor"

      assert Utils.prologue_live_path("math", "intro",
               instructor_view: true,
               request_path: "/sections/math/instructor/learn"
             ) ==
               "/sections/math/instructor/lesson/intro?request_path=%2Fsections%2Fmath%2Finstructor%2Flearn"

      assert Utils.lesson_live_path("math", "intro",
               instructor_view: true,
               request_path: "/sections/math/instructor/learn",
               return_to: "/sections/math/instructor_dashboard/overview/course_content"
             ) ==
               "/sections/math/instructor/lesson/intro?return_to=%2Fsections%2Fmath%2Finstructor_dashboard%2Foverview%2Fcourse_content&request_path=%2Fsections%2Fmath%2Finstructor%2Flearn"

      assert Utils.prologue_live_path("math", "intro",
               instructor_view: true,
               request_path: "/sections/math/instructor/learn",
               return_to: "/sections/math/instructor_dashboard/overview/course_content"
             ) ==
               "/sections/math/instructor/lesson/intro?return_to=%2Fsections%2Fmath%2Finstructor_dashboard%2Foverview%2Fcourse_content&request_path=%2Fsections%2Fmath%2Finstructor%2Flearn"

      assert Utils.learn_live_path("math", request_path: "/sections/math") ==
               "/sections/math/learn?request_path=%2Fsections%2Fmath"

      assert Utils.lesson_live_path("math", "intro", request_path: "/sections/math") ==
               "/sections/math/lesson/intro?request_path=%2Fsections%2Fmath"
    end

    test "builds preview-aware section surfaces" do
      assert Utils.schedule_live_path("math", instructor_view: true) ==
               "/sections/math/instructor/student_schedule"

      assert Utils.assignments_live_path("math", instructor_view: true) ==
               "/sections/math/instructor/assignments"

      assert Utils.explorations_live_path("math", instructor_view: true) ==
               "/sections/math/instructor/explorations"

      assert Utils.practice_live_path("math", instructor_view: true) ==
               "/sections/math/instructor/practice"
    end
  end

  defp learning_objectives_content do
    %{
      "model" => [
        %{
          "type" => "learning_objectives",
          "id" => "lo-introduction",
          "mode" => "introduction",
          "include_sub_objectives" => true,
          "learning_objectives" => []
        }
      ]
    }
  end

  defp learning_objectives_summary_content(resources) do
    %{
      "model" => [
        %{
          "type" => "learning_objectives",
          "id" => "lo-summary",
          "mode" => "summary",
          "include_sub_objectives" => true,
          "learning_objectives" => [
            %{
              "resource_id" => resources.obj_resource_c.id,
              "enabled" => true,
              "revisit_pages" => [resources.page_resource_1.id],
              "practice_pages" => [resources.page_resource_3.id]
            }
          ]
        }
      ]
    }
  end
end
