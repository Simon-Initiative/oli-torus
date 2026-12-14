defmodule Oli.Scenarios.DiscussionDirectivesTest do
  use Oli.DataCase

  alias Oli.Resources.Collaboration
  alias Oli.Scenarios.DirectiveParser
  alias Oli.Scenarios.Engine

  describe "discussion_post" do
    test "rejects anonymous posts when anonymous posting is disabled" do
      yaml = """
      - project:
          name: "anonymous_disabled_course"
          title: "Anonymous Disabled Course"
          root:
            children:
              - page: "Welcome"

      - product:
          name: "anonymous_disabled_product"
          title: "Anonymous Disabled Product"
          from: "anonymous_disabled_course"

      - discussion_config:
          section: "anonymous_disabled_product"
          enabled: true
          anonymous_posting: false

      - section:
          name: "anonymous_disabled_section"
          title: "Anonymous Disabled Section"
          from: "anonymous_disabled_product"

      - user:
          name: "anonymous_student"
          type: "student"
          email: "anonymous_student@test.edu"

      - enroll:
          user: "anonymous_student"
          section: "anonymous_disabled_section"

      - discussion_post:
          name: "anonymous_post"
          student: "anonymous_student"
          section: "anonymous_disabled_section"
          anonymous: true
          body: "This anonymous post should be rejected."
      """

      result = yaml |> DirectiveParser.parse_yaml!() |> Engine.execute()

      assert [{_, error}] = result.errors
      assert error =~ "Anonymous posting is not enabled"
    end

    test "rejects posts when discussions are disabled" do
      yaml = """
      - project:
          name: "disabled_discussion_course"
          title: "Disabled Discussion Course"
          root:
            children:
              - page: "Welcome"

      - product:
          name: "disabled_discussion_product"
          title: "Disabled Discussion Product"
          from: "disabled_discussion_course"

      - discussion_config:
          section: "disabled_discussion_product"
          enabled: false

      - section:
          name: "disabled_discussion_section"
          title: "Disabled Discussion Section"
          from: "disabled_discussion_product"

      - user:
          name: "disabled_discussion_student"
          type: "student"
          email: "disabled_discussion_student@test.edu"

      - enroll:
          user: "disabled_discussion_student"
          section: "disabled_discussion_section"

      - discussion_post:
          name: "disabled_discussion_post"
          student: "disabled_discussion_student"
          section: "disabled_discussion_section"
          body: "This post should be rejected."
      """

      result = yaml |> DirectiveParser.parse_yaml!() |> Engine.execute()

      assert [{_, error}] = result.errors
      assert error =~ "Discussions are not enabled"
    end

    test "rejects posts by students who are not enrolled in the section" do
      yaml = """
      - project:
          name: "unenrolled_discussion_course"
          title: "Unenrolled Discussion Course"
          root:
            children:
              - page: "Welcome"

      - product:
          name: "unenrolled_discussion_product"
          title: "Unenrolled Discussion Product"
          from: "unenrolled_discussion_course"

      - discussion_config:
          section: "unenrolled_discussion_product"
          enabled: true

      - section:
          name: "unenrolled_discussion_section"
          title: "Unenrolled Discussion Section"
          from: "unenrolled_discussion_product"

      - user:
          name: "unenrolled_discussion_student"
          type: "student"
          email: "unenrolled_discussion_student@test.edu"

      - discussion_post:
          name: "unenrolled_discussion_post"
          student: "unenrolled_discussion_student"
          section: "unenrolled_discussion_section"
          body: "This post should be rejected."
      """

      result = yaml |> DirectiveParser.parse_yaml!() |> Engine.execute()

      assert [{_, error}] = result.errors
      assert error =~ "is not enrolled in section"
    end

    test "defaults posts to approved when auto accept is not configured" do
      yaml = """
      - project:
          name: "auto_accept_default_course"
          title: "Auto Accept Default Course"
          root:
            children:
              - page: "Welcome"

      - product:
          name: "auto_accept_default_product"
          title: "Auto Accept Default Product"
          from: "auto_accept_default_course"

      - discussion_config:
          section: "auto_accept_default_product"
          enabled: true

      - section:
          name: "auto_accept_default_section"
          title: "Auto Accept Default Section"
          from: "auto_accept_default_product"

      - user:
          name: "auto_accept_default_student"
          type: "student"
          email: "auto_accept_default_student@test.edu"

      - enroll:
          user: "auto_accept_default_student"
          section: "auto_accept_default_section"

      - discussion_post:
          name: "auto_accept_default_post"
          student: "auto_accept_default_student"
          section: "auto_accept_default_section"
          body: "This post should be auto-approved."

      - assert:
          discussion:
            section: "auto_accept_default_section"
            post: "auto_accept_default_post"
            student: "auto_accept_default_student"
            status: "approved"
            visible: true
      """

      result = yaml |> DirectiveParser.parse_yaml!() |> Engine.execute()

      assert result.errors == []
      assert Enum.all?(result.verifications, & &1.passed)
    end

    test "rejects replies to posts from another section" do
      yaml = """
      - project:
          name: "cross_section_reply_course"
          title: "Cross Section Reply Course"
          root:
            children:
              - page: "Welcome"

      - product:
          name: "cross_section_reply_product"
          title: "Cross Section Reply Product"
          from: "cross_section_reply_course"

      - discussion_config:
          section: "cross_section_reply_product"
          enabled: true
          auto_accept: true

      - section:
          name: "first_discussion_section"
          title: "First Discussion Section"
          from: "cross_section_reply_product"

      - section:
          name: "second_discussion_section"
          title: "Second Discussion Section"
          from: "cross_section_reply_product"

      - user:
          name: "cross_section_student"
          type: "student"
          email: "cross_section_student@test.edu"

      - enroll:
          user: "cross_section_student"
          section: "first_discussion_section"

      - enroll:
          user: "cross_section_student"
          section: "second_discussion_section"

      - discussion_post:
          name: "first_section_post"
          student: "cross_section_student"
          section: "first_discussion_section"
          body: "This post belongs to the first section."

      - discussion_post:
          name: "cross_section_reply"
          student: "cross_section_student"
          section: "second_discussion_section"
          reply_to: "first_section_post"
          body: "This reply should be rejected."
      """

      result = yaml |> DirectiveParser.parse_yaml!() |> Engine.execute()

      assert [{_, error}] = result.errors
      assert error =~ "Parent discussion post does not belong to section"
    end
  end

  describe "discussion assertions" do
    test "fail when a named post belongs to another section even without visibility asserted" do
      yaml = """
      - project:
          name: "assert_post_scope_course"
          title: "Assert Post Scope Course"
          root:
            children:
              - page: "Welcome"

      - product:
          name: "assert_post_scope_product"
          title: "Assert Post Scope Product"
          from: "assert_post_scope_course"

      - discussion_config:
          section: "assert_post_scope_product"
          enabled: true

      - section:
          name: "assert_first_section"
          title: "Assert First Section"
          from: "assert_post_scope_product"

      - section:
          name: "assert_second_section"
          title: "Assert Second Section"
          from: "assert_post_scope_product"

      - user:
          name: "assert_post_scope_student"
          type: "student"
          email: "assert_post_scope_student@test.edu"

      - enroll:
          user: "assert_post_scope_student"
          section: "assert_first_section"

      - enroll:
          user: "assert_post_scope_student"
          section: "assert_second_section"

      - discussion_post:
          name: "first_section_status_post"
          student: "assert_post_scope_student"
          section: "assert_first_section"
          body: "This post belongs to the first section."

      - assert:
          discussion:
            section: "assert_second_section"
            post: "first_section_status_post"
            status: "approved"
      """

      result = yaml |> DirectiveParser.parse_yaml!() |> Engine.execute()

      assert result.errors == []
      assert [%{passed: false, message: message}] = result.verifications
      assert message =~ "post does not belong to section"
    end
  end

  describe "discussion_moderation" do
    test "rejects moderation by a user without an instructor role in the section" do
      yaml = """
      - project:
          name: "moderation_auth_course"
          title: "Moderation Auth Course"
          root:
            children:
              - page: "Welcome"

      - product:
          name: "moderation_auth_product"
          title: "Moderation Auth Product"
          from: "moderation_auth_course"

      - discussion_config:
          section: "moderation_auth_product"
          enabled: true
          auto_accept: false

      - section:
          name: "moderation_auth_section"
          title: "Moderation Auth Section"
          from: "moderation_auth_product"

      - user:
          name: "post_author"
          type: "student"
          email: "post_author@test.edu"

      - user:
          name: "student_moderator"
          type: "student"
          email: "student_moderator@test.edu"

      - enroll:
          user: "post_author"
          section: "moderation_auth_section"

      - enroll:
          user: "student_moderator"
          section: "moderation_auth_section"

      - discussion_post:
          name: "pending_post"
          student: "post_author"
          section: "moderation_auth_section"
          body: "This post needs a real moderator."

      - discussion_moderation:
          post: "pending_post"
          instructor: "student_moderator"
          action: "approve"
      """

      result = yaml |> DirectiveParser.parse_yaml!() |> Engine.execute()

      assert [{_, error}] = result.errors
      assert error =~ "not authorized to moderate"
    end
  end

  describe "discussion_delete" do
    test "rejects deletion by a user who is neither the post owner nor section instructor" do
      yaml = """
      - project:
          name: "delete_auth_course"
          title: "Delete Auth Course"
          root:
            children:
              - page: "Welcome"

      - product:
          name: "delete_auth_product"
          title: "Delete Auth Product"
          from: "delete_auth_course"

      - discussion_config:
          section: "delete_auth_product"
          enabled: true

      - section:
          name: "delete_auth_section"
          title: "Delete Auth Section"
          from: "delete_auth_product"

      - user:
          name: "delete_post_owner"
          type: "student"
          email: "delete_post_owner@test.edu"

      - user:
          name: "delete_other_student"
          type: "student"
          email: "delete_other_student@test.edu"

      - enroll:
          user: "delete_post_owner"
          section: "delete_auth_section"

      - enroll:
          user: "delete_other_student"
          section: "delete_auth_section"

      - discussion_post:
          name: "owned_post"
          student: "delete_post_owner"
          section: "delete_auth_section"
          body: "Only the owner or instructor can delete this."

      - discussion_delete:
          post: "owned_post"
          actor: "delete_other_student"
      """

      result = yaml |> DirectiveParser.parse_yaml!() |> Engine.execute()

      assert [{_, error}] = result.errors
      assert error =~ "not authorized to delete"
    end
  end

  describe "audited discussion directives" do
    test "moderation and deletion record their events for the acting user" do
      yaml = """
      - project:
          name: "audited_discussion_course"
          title: "Audited Discussion Course"
          root:
            children:
              - page: "Welcome"

      - product:
          name: "audited_discussion_product"
          title: "Audited Discussion Product"
          from: "audited_discussion_course"

      - discussion_config:
          section: "audited_discussion_product"
          enabled: true
          auto_accept: false

      - section:
          name: "audited_discussion_section"
          title: "Audited Discussion Section"
          from: "audited_discussion_product"

      - user:
          name: "audited_instructor"
          type: "instructor"
          email: "audited_instructor@test.edu"

      - user:
          name: "audited_student"
          type: "student"
          email: "audited_student@test.edu"

      - enroll:
          user: "audited_instructor"
          section: "audited_discussion_section"
          role: "instructor"

      - enroll:
          user: "audited_student"
          section: "audited_discussion_section"

      - discussion_post:
          name: "approved_post"
          student: "audited_student"
          section: "audited_discussion_section"
          body: "Approve me."

      - discussion_post:
          name: "rejected_post"
          student: "audited_student"
          section: "audited_discussion_section"
          body: "Reject me."

      - discussion_post:
          name: "deleted_post"
          student: "audited_student"
          section: "audited_discussion_section"
          body: "I will delete this."

      - discussion_moderation:
          post: "approved_post"
          instructor: "audited_instructor"
          action: "approve"

      - discussion_moderation:
          post: "rejected_post"
          instructor: "audited_instructor"
          action: "reject"

      - discussion_delete:
          post: "deleted_post"
          actor: "audited_student"
      """

      result = yaml |> DirectiveParser.parse_yaml!() |> Engine.execute()

      assert result.errors == []

      instructor = Engine.get_user(result.state, "audited_instructor")
      student = Engine.get_user(result.state, "audited_student")
      approved = Engine.get_discussion_post(result.state, "approved_post")
      rejected = Engine.get_discussion_post(result.state, "rejected_post")
      deleted = Engine.get_discussion_post(result.state, "deleted_post")

      assert_audited(:post_moderated,
        entity_id: "#{approved.id}",
        affected_user_id: student.id,
        actor: instructor,
        source: :scenario
      )

      event =
        assert_audited(:thread_deleted,
          entity_id: "#{rejected.id}",
          actor: instructor,
          source: :scenario
        )

      assert event.details["moderation"] == "rejected"

      assert_audited(:post_deleted,
        entity_id: "#{deleted.id}",
        affected_user_id: student.id,
        actor: student,
        source: :scenario
      )
    end
  end

  describe "page_collab_config" do
    test "configures enabled and disabled page collaboration spaces" do
      yaml = """
      - project:
          name: "page_collab_config_project"
          title: "Page Collaboration Config"
          root:
            children:
              - page: "Welcome"

      - publish:
          to: "page_collab_config_project"

      - section:
          name: "page_collab_enabled_section"
          title: "Page Collaboration Enabled"
          from: "page_collab_config_project"

      - page_collab_config:
          section: "page_collab_enabled_section"
          enabled: true
          threaded: false
          auto_accept: false
          show_full_history: false
          anonymous_posting: true
          participation_min_replies: 2
          participation_min_posts: 3

      - section:
          name: "page_collab_disabled_section"
          title: "Page Collaboration Disabled"
          from: "page_collab_config_project"

      - page_collab_config:
          section: "page_collab_disabled_section"
          enabled: false
      """

      result = yaml |> DirectiveParser.parse_yaml!() |> Engine.execute()

      assert result.errors == []

      enabled_section = Engine.get_section(result.state, "page_collab_enabled_section")
      disabled_section = Engine.get_section(result.state, "page_collab_disabled_section")

      assert {:ok, enabled_config} =
               Collaboration.get_collab_space_config_for_page_in_section(
                 "welcome",
                 enabled_section.slug
               )

      assert enabled_config.status == :enabled
      assert enabled_config.threaded == false
      assert enabled_config.auto_accept == false
      assert enabled_config.show_full_history == false
      assert enabled_config.anonymous_posting == true
      assert enabled_config.participation_min_replies == 2
      assert enabled_config.participation_min_posts == 3

      assert {:ok, disabled_config} =
               Collaboration.get_collab_space_config_for_page_in_section(
                 "welcome",
                 disabled_section.slug
               )

      assert disabled_config.status == :disabled
    end

    test "returns an execution error for malformed participation limits" do
      for {field, value} <- [
            {"participation_min_replies", "abc"},
            {"participation_min_posts", "12abc"}
          ] do
        yaml = """
        - project:
            name: "page_collab_invalid_#{field}"
            title: "Page Collaboration Invalid #{field}"
            root:
              children:
                - page: "Welcome"

        - publish:
            to: "page_collab_invalid_#{field}"

        - section:
            name: "page_collab_invalid_#{field}_section"
            title: "Page Collaboration Invalid #{field} Section"
            from: "page_collab_invalid_#{field}"

        - page_collab_config:
            section: "page_collab_invalid_#{field}_section"
            enabled: true
            #{field}: "#{value}"
        """

        result = yaml |> DirectiveParser.parse_yaml!() |> Engine.execute()

        assert [{_, error}] = result.errors
        assert error =~ "#{field} must be an integer"
        assert error =~ value
      end
    end

    test "rejects negative participation limits" do
      for {field, value} <- [
            {"participation_min_replies", -1},
            {"participation_min_posts", "-2"}
          ] do
        value_yaml =
          case value do
            value when is_binary(value) -> "\"#{value}\""
            value -> to_string(value)
          end

        yaml = """
        - project:
            name: "page_collab_negative_#{field}"
            title: "Page Collaboration Negative #{field}"
            root:
              children:
                - page: "Welcome"

        - publish:
            to: "page_collab_negative_#{field}"

        - section:
            name: "page_collab_negative_#{field}_section"
            title: "Page Collaboration Negative #{field} Section"
            from: "page_collab_negative_#{field}"

        - page_collab_config:
            section: "page_collab_negative_#{field}_section"
            enabled: true
            #{field}: #{value_yaml}
        """

        result = yaml |> DirectiveParser.parse_yaml!() |> Engine.execute()

        assert [{_, error}] = result.errors
        assert error =~ "#{field} must be greater than or equal to zero"
      end
    end
  end
end
