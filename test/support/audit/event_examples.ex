defmodule Oli.Auditing.EventExamples do
  @moduledoc """
  One realistic version 2 row per catalog event, with every column set as its contract expects.

  These examples are the single source for the contract tests and for the generated reference
  `docs/design-docs/audit-log-events.md`. A catalog event without an example fails the suite.
  Values are fixed so the generated reference is stable.
  """

  alias Oli.Auditing.{Changes, Context, EntityId, Snapshot}

  @occurred_at ~U[2026-10-29 14:05:08.123456Z]
  @operation_id "6f1c2a9e-4b7d-4c1e-9a53-2d8e7f0b1c34"
  @parent_operation_id "0b7e4d2a-91c3-4f6e-8d25-7a1f3c9e5b40"

  @project %{id: 88, title: "Intro Biology", slug: "intro_biology"}
  @section %{id: 301, title: "Biology 101 - Fall 2026", slug: "bio_101_fall_2026"}
  @product %{id: 290, title: "Intro Biology Product", slug: "intro_bio_product"}
  @resource %{id: 4512, title: "Unit 1 Quiz"}
  @institution %{id: 9, name: "State University"}
  @learner %{id: 77, name: "Ada Student", email: "ada.student@example.edu"}
  @instructor %{id: 41, name: "Grace Hopper", email: "grace.hopper@example.edu"}
  @admin %{id: 5, name: "Alan Admin", email: "alan.admin@example.edu"}
  @author %{id: 12, name: "Katherine Author", email: "katherine.author@example.edu"}

  @doc """
  Returns the example row of an event name. Every example is a version 2 row except names
  marked `v1_only`, which are documented as migrated history.
  """
  @spec example(atom()) :: map()
  def example(name), do: name |> spec() |> build(name)

  @doc "Returns the event names that have an example."
  @spec names() :: [atom()]
  def names, do: Oli.Auditing.EventCatalog.names() |> Enum.filter(&has_example?/1)

  @doc "Returns true when the event has an example."
  @spec has_example?(atom()) :: boolean()
  def has_example?(name) do
    spec(name)
    true
  rescue
    FunctionClauseError -> false
  end

  # Authentication

  defp spec(:user_logged_in),
    do: [
      actor: :learner,
      entity: {:user, @learner},
      affected: {:user, 77},
      key: "session:user:started",
      details: %{"auth_method" => "lti", "session_ref" => 90_211}
    ]

  defp spec(:author_logged_in),
    do: [
      actor: :author,
      entity: {:author, @author},
      affected: {:author, 12},
      key: "session:author:started",
      details: %{"auth_method" => "password", "session_ref" => 4410}
    ]

  defp spec(:user_logged_out),
    do: [
      actor: :learner,
      entity: {:user, @learner},
      affected: {:user, 77},
      key: "session:user:ended",
      details: %{"session_ref" => 90_211}
    ]

  defp spec(:author_logged_out),
    do: [
      actor: :author,
      entity: {:author, @author},
      affected: {:author, 12},
      key: "session:author:ended",
      details: %{"session_ref" => 4410}
    ]

  defp spec(:session_revoked),
    do: [
      actor: :admin,
      entity: {:user, @learner},
      affected: {:user, 77},
      key: "session:user:revoked",
      details: %{"revoked_count" => 3}
    ]

  # Account

  defp spec(:account_created),
    do: [
      actor: {:system, :provider_provisioning},
      source: :system,
      entity: {:user, @learner},
      affected: {:user, 77},
      key: "account:primary:created",
      changes: %{
        "email" => %{"operation" => "set", "after" => "ada.student@example.edu"},
        "name" => %{"operation" => "set", "after" => "Ada Student"}
      },
      details: %{"creation_source" => "lti_launch"}
    ]

  defp spec(:account_updated),
    do: [
      actor: :admin,
      entity: {:user, @learner},
      affected: {:user, 77},
      key: "account:primary:updated",
      changes: %{
        "family_name" => %{"operation" => "set", "before" => "Studnet", "after" => "Student"},
        "password" => Changes.secret_record(),
        "email_verified" => %{"operation" => "set", "before" => false, "after" => true}
      }
    ]

  defp spec(:account_locked),
    do: [
      actor: :admin,
      entity: {:user, @learner},
      affected: {:user, 77},
      key: "account:primary:locked",
      changes: %{
        "locked_at" => %{"operation" => "set", "before" => nil, "after" => "2026-10-29T14:05:08Z"}
      }
    ]

  defp spec(:account_unlocked),
    do: [
      actor: :admin,
      entity: {:user, @learner},
      affected: {:user, 77},
      key: "account:primary:unlocked",
      changes: %{
        "locked_at" => %{"operation" => "set", "before" => "2026-10-01T09:00:00Z", "after" => nil}
      }
    ]

  defp spec(:author_account_link_changed),
    do: [
      actor: :instructor,
      entity: {:user, @instructor},
      affected: {:user, 41},
      key: "account:primary:author_link_changed",
      refs: [ref(:linked, :author, 12, "katherine.author@example.edu")],
      changes: %{"author_id" => %{"operation" => "set", "before" => nil, "after" => 12}}
    ]

  defp spec(:account_identity_linked),
    do: [
      actor: :learner,
      entity: {:user, @learner},
      affected: {:user, 77},
      key: "account:primary:account_identity_linked:google",
      details: %{"provider" => "google"}
    ]

  defp spec(:account_identity_unlinked),
    do: [
      actor: :learner,
      entity: {:user, @learner},
      affected: {:user, 77},
      key: "account:primary:account_identity_unlinked:google",
      details: %{"provider" => "google"}
    ]

  defp spec(:account_permissions_changed),
    do: [
      actor: :admin,
      entity: {:user, @learner},
      affected: {:user, 77},
      key: "account:primary:permissions_changed",
      changes: %{
        "independent_learner" => %{"operation" => "set", "before" => false, "after" => true}
      }
    ]

  defp spec(:section_creation_rights_changed),
    do: [
      actor: :admin,
      entity: {:user, @instructor},
      affected: {:user, 41},
      key: "account:primary:section_creation_rights_changed",
      changes: %{
        "can_create_sections" => %{"operation" => "set", "before" => false, "after" => true}
      }
    ]

  defp spec(:account_recovery_requested),
    do: [
      actor: {:system, :provider_provisioning},
      source: :system,
      entity: {:author, @author},
      affected: {:author, 12},
      key: "account:primary:recovery_requested",
      details: %{"recovery_kind" => "password_reset"}
    ]

  defp spec(:account_credential_recovered),
    do: [
      actor: :author,
      entity: {:author, @author},
      affected: {:author, 12},
      key: "account:primary:credential_recovered",
      changes: %{"password" => Changes.secret_record()}
    ]

  defp spec(:user_deleted),
    do: [
      actor: :admin,
      entity: {:user, @learner},
      affected: {:user, 77},
      key: "account:primary:deleted",
      details: %{
        "email" => "ada.student@example.edu",
        "name" => "Ada Student",
        "deleted_by" => "alan.admin@example.edu"
      }
    ]

  defp spec(:author_deleted),
    do: [
      actor: :admin,
      entity: {:author, @author},
      affected: {:author, 12},
      key: "account:primary:deleted",
      details: %{
        "email" => "katherine.author@example.edu",
        "name" => "Katherine Author",
        "deleted_by" => "alan.admin@example.edu"
      }
    ]

  defp spec(:author_role_changed),
    do: [
      actor: :admin,
      entity: {:author, @author},
      affected: {:author, 12},
      key: "account:primary:author_role_changed",
      changes: %{"system_role_id" => %{"operation" => "set", "before" => 1, "after" => 2}},
      details: %{
        "previous_role" => "author",
        "new_role" => "admin",
        "preview_user_id" => 501,
        "preview_enrollment_ids" => [9001, 9002],
        "preview_enrollment_count" => 2
      }
    ]

  defp spec(:preview_user_reset),
    do: [
      actor: :author,
      entity: {:author, @author},
      affected: {:author, 12},
      key: "author:12:preview_user_reset",
      details: %{"previous_preview_user_id" => 501, "preview_user_id" => 502}
    ]

  defp spec(:account_internal_flag_changed),
    do: [
      actor: :admin,
      entity: {:user, @instructor},
      affected: {:user, 41},
      key: "account:primary:account_internal_flag_changed",
      changes: %{"is_internal" => %{"operation" => "set", "before" => false, "after" => true}},
      details: %{"account_type" => "user", "previous" => false, "is_internal" => true}
    ]

  # Project

  defp spec(:project_created),
    do: [
      actor: :author,
      entity: {:project, @project},
      scope: [project_id: 88],
      affected: {:author, 31},
      key: "project:88:created",
      details: %{"project_title" => "Intro Biology"}
    ]

  defp spec(:project_duplicated),
    do: [
      actor: :author,
      entity: {:project, %{id: 93, title: "Copy of Intro Biology", slug: "copy_intro_biology"}},
      scope: [project_id: 93],
      affected: {:author, 12},
      key: "project:93:duplicated",
      refs: [ref(:source, :project, 88, "Intro Biology")],
      details: %{
        "project_title" => "Copy of Intro Biology",
        "source_project_id" => 88,
        "copied_lti_deployment_ids" => ["d4a76322-55d6-4f9a-a99c-baa35cbaa201"],
        "copied_activity_registration_statuses" => %{"41" => "enabled", "52" => "disabled"}
      }
    ]

  defp spec(:project_imported),
    do: [
      actor: :admin,
      entity: {:project, @project},
      scope: [project_id: 88],
      affected: {:author, 31},
      key: "project:88:imported",
      details: %{"project_title" => "Intro Biology"}
    ]

  defp spec(:project_deleted),
    do: [
      actor: :author,
      entity: {:project, @project},
      scope: [project_id: 88],
      key: "project:88:deleted"
    ]

  defp spec(:project_collaborator_changed),
    do: [
      actor: :author,
      entity: {:project, @project},
      scope: [project_id: 88],
      affected: {:author, 31},
      key: "project:88:collaborator:31:changed",
      changes: %{"status" => %{"operation" => "added", "after" => "accepted"}}
    ]

  defp spec(:project_published),
    do: [
      actor: :author,
      entity: {:project, @project},
      scope: [project_id: 88],
      key: "project:88:published",
      refs: [ref(:resulting, :publication, 1204, "1.4.0")],
      details: %{
        "project_title" => "Intro Biology",
        "publication_id" => 1204,
        "version" => "1.4.0",
        "description" => "Fix quiz feedback"
      }
    ]

  # Assessment settings

  defp spec(:assessment_settings_changed),
    do: [
      actor: :instructor,
      entity: {:resource, @resource},
      scope: [section_id: 301, resource_id: 4512],
      key: "assessment:4512:settings_changed",
      details: %{
        "in_progress_attempts" => %{"extended" => 0, "shortened" => 12, "unchanged" => 3}
      },
      changes: %{
        "max_attempts" => %{"operation" => "set", "before" => 1, "after" => 3},
        "time_limit" => %{"operation" => "set", "before" => 0, "after" => 45, "unit" => "minutes"}
      }
    ]

  defp spec(:assessment_setting_changed),
    do: [
      actor: :instructor,
      entity: {:resource, @resource},
      scope: [section_id: 301, resource_id: 4512],
      key: "assessment:4512:setting_changed",
      changes: %{"max_attempts" => %{"operation" => "set", "before" => 1, "after" => 2}},
      v1: [legacy_source: "settings_changes", legacy_id: 120_331]
    ]

  defp spec(:in_progress_time_extended),
    do: [
      actor: :instructor,
      entity: {:resource, @resource},
      scope: [section_id: 301, resource_id: 4512],
      key: "assessment:4512:time_extended",
      details: %{
        "minutes" => 20,
        "in_progress_attempts" => %{"extended" => 28, "shortened" => 0, "unchanged" => 2}
      }
    ]

  # Student exceptions

  defp spec(:student_exception_created),
    do: [
      actor: :instructor,
      entity: student_exception_entity(),
      scope: [section_id: 301, resource_id: 4512],
      affected: {:user, 77},
      key: "exception:77:created",
      details: %{
        "in_progress_attempt" => %{
          "change" => "extended",
          "previous_cutoff" => "2026-11-05T20:10:00Z",
          "cutoff" => "2026-11-06T00:09:00Z"
        }
      },
      changes: %{"end_date" => %{"operation" => "set", "after" => "2026-11-05T23:59:00Z"}}
    ]

  defp spec(:student_exception_updated),
    do: [
      actor: :instructor,
      entity: student_exception_entity(),
      scope: [section_id: 301, resource_id: 4512],
      affected: {:user, 77},
      key: "exception:77:updated",
      details: %{
        "in_progress_attempt" => %{
          "change" => "unchanged",
          "previous_cutoff" => "2026-11-05T20:10:00Z",
          "cutoff" => "2026-11-05T20:10:00Z"
        }
      },
      changes: %{
        "max_attempts" => %{"operation" => "set", "before" => 2, "after" => 3},
        "password" => Changes.secret_record()
      }
    ]

  defp spec(:student_exception_deleted),
    do: [
      actor: :instructor,
      entity: student_exception_entity(),
      scope: [section_id: 301, resource_id: 4512],
      affected: {:user, 77},
      key: "exception:77:deleted",
      details: %{
        "in_progress_attempt" => %{
          "change" => "shortened",
          "previous_cutoff" => nil,
          "cutoff" => "2026-11-05T20:10:00Z"
        }
      },
      changes: %{"max_attempts" => %{"operation" => "set", "before" => 3}}
    ]

  # DOT and activation points

  defp spec(:dot_settings_changed),
    do: [
      actor: :instructor,
      entity: {:section, @section},
      scope: [section_id: 301],
      key: "section:301:dot_settings_changed",
      changes: %{
        "assistant_enabled" => %{"operation" => "set", "before" => false, "after" => true},
        "page_prompt_template" => %{
          "operation" => "set",
          "before" => nil,
          "after" => "You are a tutor for this course..."
        }
      },
      details: %{"prompt_truncated" => true}
    ]

  defp spec(:activation_settings_changed),
    do: [
      actor: :author,
      entity: {:project, @project},
      scope: [project_id: 88],
      key: "project:88:activation_settings_changed",
      changes: %{"allow_triggers" => %{"operation" => "set", "before" => false, "after" => true}}
    ]

  defp spec(:instructor_ai_recommendation_changed),
    do: [
      actor: :instructor,
      entity: {:section, @section},
      scope: [section_id: 301],
      key: "section:301:instructor_ai_recommendation_changed",
      changes: %{
        "instructor_recommendations_enabled" => %{
          "operation" => "set",
          "before" => true,
          "after" => false
        }
      }
    ]

  # Remix

  defp spec(:section_remix_saved),
    do: [
      actor: :instructor,
      entity: {:curriculum_entry, EntityId.compose(section: 301, resource: 4512), @resource},
      scope: [section_id: 301, resource_id: 4512],
      key: "remix:4512:saved",
      refs: [ref(:source, :publication, 1204, "Intro Biology 1.4.0")],
      changes: %{
        "position" => %{"operation" => "set", "before" => 2, "after" => 5},
        "source_publication_id" => %{"operation" => "added", "after" => 1204}
      }
    ]

  # Authoring content

  defp spec(:authoring_content_removed),
    do: [
      actor: :author,
      entity: {:resource, @resource},
      scope: [project_id: 88, resource_id: 4512],
      key: "resource:4512:removed",
      refs: [
        ref(:previous, :revision, 90311, "Unit 1 Quiz"),
        ref(:resulting, :revision, 90342, "Unit 1 Quiz")
      ],
      changes: %{"deleted" => %{"operation" => "set", "before" => false, "after" => true}},
      details: %{"removed_activity_ids" => [5120, 5121]}
    ]

  defp spec(:authoring_content_replaced),
    do: [
      actor: :author,
      entity: {:resource, @resource},
      scope: [project_id: 88, resource_id: 4512],
      key: "resource:4512:replaced",
      refs: [
        ref(:previous, :revision, 99_100, "Unit 1 Quiz"),
        ref(:resulting, :revision, 99_101, "Unit 1 Quiz")
      ],
      details: %{"reason" => "repair", "remapped_activity_count" => 2}
    ]

  defp spec(:authoring_activity_restored),
    do: [
      actor: :admin,
      entity: {:resource, %{id: 5120, title: "Cell membrane check"}},
      scope: [project_id: 88, resource_id: 5120],
      key: "resource:5120:restored",
      refs: [
        ref(:previous, :revision, 90311, "Cell membrane check"),
        ref(:resulting, :revision, 90342, "Cell membrane check")
      ],
      changes: %{"deleted" => %{"operation" => "set", "before" => true, "after" => false}},
      details: %{"reason" => "repair"}
    ]

  defp spec(:bank_question_deleted),
    do: [
      actor: :author,
      entity: {:resource, %{id: 5120, title: "Cell membrane question"}},
      scope: [project_id: 88, resource_id: 5120],
      key: "resource:5120:removed",
      refs: [
        ref(:previous, :revision, 90120, "Cell membrane question"),
        ref(:resulting, :revision, 90343, "Cell membrane question")
      ],
      changes: %{"deleted" => %{"operation" => "set", "before" => false, "after" => true}}
    ]

  defp spec(:media_deleted),
    do: [
      actor: :author,
      entity: {:media_item, %{id: 703, title: "mitosis.png"}},
      scope: [project_id: 88],
      key: "media:703:deleted",
      changes: %{"deleted" => %{"operation" => "set", "before" => false, "after" => true}},
      details: %{"file_name" => "mitosis.png", "mime_type" => "image/png"}
    ]

  defp spec(:google_doc_imported),
    do: [
      actor: :author,
      entity: {:project, @project},
      scope: [project_id: 88, resource_id: 4600],
      key: "project:88:google_doc_imported",
      details: %{
        "page_title" => "Week 2 Reading",
        "page_resource_id" => 4600,
        "page_revision_id" => 99_230,
        "warning_count" => 1,
        "warning_codes" => %{"unsupported_table" => 1},
        "uploaded_media_count" => 2
      }
    ]

  # Post

  defp spec(:post_deleted),
    do: [
      actor: :instructor,
      entity: {:post, %{id: 5501}},
      scope: [section_id: 301, resource_id: 4512],
      affected: {:user, 77},
      key: "post:5501:deleted",
      details: %{
        "post_kind" => "discussion",
        "cascade_count" => 2,
        "reply_ids" => [5503, 5504],
        "moderation" => "rejected"
      }
    ]

  defp spec(:thread_deleted),
    do: [
      actor: :instructor,
      entity: {:thread, %{id: 5500}},
      scope: [section_id: 301, resource_id: 4512],
      affected: {:user, 77},
      key: "thread:5500:deleted",
      details: %{"post_kind" => "note", "cascade_count" => 3, "reply_ids" => [5501, 5502, 5507]}
    ]

  defp spec(:post_moderated),
    do: [
      actor: :instructor,
      entity: {:post, %{id: 5502}},
      scope: [section_id: 301, resource_id: 4512],
      affected: {:user, 77},
      key: "post:5502:moderated",
      details: %{"post_kind" => "discussion"},
      changes: %{
        "status" => %{"operation" => "set", "before" => "submitted", "after" => "approved"}
      }
    ]

  # Learner intervention

  defp spec(:resource_attempt_deleted),
    do: [
      actor: :instructor,
      entity: {:resource_attempt, "attempt-3f9c2d", %{}},
      scope: [section_id: 301, resource_id: 4512],
      affected: {:user, 77},
      key: "attempt:attempt-3f9c2d:deleted",
      details: %{
        "attempt_guid" => "attempt-3f9c2d",
        "attempt_number" => 2,
        "resource_access_id" => 66_010,
        "grade_sync_triggered" => false
      }
    ]

  defp spec(:learner_progress_merged),
    do: [
      actor: :admin,
      entity: {:enrollment, "8812", %{}},
      scope: [section_id: 301],
      affected: {:user, 77},
      key: "enrollment:8812:progress_merged:8840",
      refs: [ref(:source, :user, 91, "Ana (second account)")],
      details: %{
        "source_enrollment_id" => 8840,
        "page_count" => 2,
        "pages" => %{
          "4600" => %{
            "action" => "reassigned",
            "resource_access_id" => 66_020,
            "score" => 8.0,
            "out_of" => 10.0
          },
          "4700" => %{
            "action" => "score_copied",
            "from_access_id" => 66_030,
            "to_access_id" => 66_005,
            "score_before" => nil,
            "score_after" => 7.0,
            "out_of" => 10.0,
            "attempts_moved" => 2
          }
        }
      }
    ]

  defp spec(:enrollment_transferred),
    do: [
      actor: :admin,
      entity: {:enrollment, "9020", %{}},
      scope: [section_id: 302],
      affected: {:user, 77},
      key: "enrollment:9020:enrollment_transferred:8812",
      refs: [
        ref(:source, :user, 77, "Ana"),
        ref(:source, :section, 301, "Intro Biology, Fall")
      ],
      details: %{"moved_count" => 14, "deleted_count" => 3, "payment_moved" => true}
    ]

  defp spec(:learner_score_overridden),
    do: [
      actor: :instructor,
      entity: {:resource_access, "66010", %{}},
      scope: [section_id: 301, resource_id: 4512],
      affected: {:user, 77},
      key: "access:66010:score_overridden",
      changes: %{
        "score" => %{"operation" => "set", "before" => 6.0, "after" => 8.0},
        "out_of" => %{"operation" => "set", "before" => 10.0, "after" => 10.0}
      }
    ]

  defp spec(:manual_scoring_applied),
    do: [
      actor: :instructor,
      entity: {:part_attempt, "part-attempt-81ad0e", %{}},
      scope: [section_id: 301, resource_id: 4512],
      affected: {:user, 77},
      key: "part_attempt:part-attempt-81ad0e:manual_scoring_applied",
      changes: %{
        "score" => %{"operation" => "set", "before" => nil, "after" => 8.5},
        "out_of" => %{"operation" => "set", "before" => nil, "after" => 10.0}
      },
      details: %{"attempt_guid" => "attempt-3f9c2d", "resource_access_id" => 66_010}
    ]

  defp spec(:stale_attempt_resolved),
    do: [
      actor: :instructor,
      entity: {:resource_attempt, "attempt-3f9c2d", %{}},
      scope: [section_id: 301, resource_id: 4512],
      affected: {:user, 77},
      key: "attempt:attempt-3f9c2d:stale_attempt_resolved",
      changes: %{
        "score" => %{"operation" => "set", "before" => nil, "after" => 7.5},
        "out_of" => %{"operation" => "set", "before" => nil, "after" => 10.0},
        "lifecycle_state" => %{
          "operation" => "set",
          "before" => "submitted",
          "after" => "evaluated"
        }
      },
      details: %{
        "attempt_guid" => "attempt-3f9c2d",
        "attempt_number" => 2,
        "resource_access_id" => 66_010
      }
    ]

  defp spec(:attempt_submitted_for_learner),
    do: [
      actor: :instructor,
      entity: {:resource_attempt, "attempt-3f9c2d", %{}},
      scope: [section_id: 301, resource_id: 4512],
      affected: {:user, 77},
      key: "attempt:attempt-3f9c2d:attempt_submitted_for_learner",
      changes: %{
        "score" => %{"operation" => "set", "before" => nil, "after" => 7.5},
        "out_of" => %{"operation" => "set", "before" => nil, "after" => 10.0},
        "lifecycle_state" => %{"operation" => "set", "before" => "active", "after" => "evaluated"}
      },
      details: %{
        "attempt_guid" => "attempt-3f9c2d",
        "attempt_number" => 2,
        "resource_access_id" => 66_010
      }
    ]

  # Project settings

  defp spec(:project_settings_changed),
    do: [
      actor: :author,
      entity: {:project, @project},
      scope: [project_id: 88],
      key: "project:88:settings_changed",
      changes: %{
        "visibility" => %{"operation" => "set", "before" => "authors", "after" => "global"},
        "allow_duplication" => %{"operation" => "set", "before" => false, "after" => true}
      }
    ]

  # Authoring configuration

  defp spec(:authoring_settings_changed),
    do: [
      actor: :author,
      entity: {:resource, @resource},
      scope: [project_id: 88, resource_id: 4512],
      key: "resource:4512:authoring_settings_changed",
      changes: %{
        "graded" => %{"operation" => "set", "before" => false, "after" => true},
        "selection_rules" => %{
          "operation" => "set",
          "before" => [%{"id" => "s1", "count" => 2, "logic" => %{"conditions" => nil}}],
          "after" => [%{"id" => "s1", "count" => 3, "logic" => %{"conditions" => nil}}]
        }
      }
    ]

  defp spec(:learning_objectives_changed),
    do: [
      actor: :author,
      entity: {:objective, %{id: 4700, title: "Explain diffusion"}},
      scope: [project_id: 88, resource_id: 4700],
      key: "objective:4700:changed",
      changes: %{"children" => %{"operation" => "added", "after" => [4701]}}
    ]

  defp spec(:curriculum_changed),
    do: [
      actor: :author,
      entity: {:container, %{id: 4400, title: "Unit 1"}},
      scope: [project_id: 88, resource_id: 4400],
      key: "container:4400:curriculum_changed",
      changes: %{
        "children" => %{"operation" => "set", "before" => [4512, 4600], "after" => [4600, 4512]}
      }
    ]

  # Section lifecycle and settings

  defp spec(:section_created),
    do: [
      actor: :instructor,
      entity: {:section, @section},
      scope: [section_id: 301, project_id: 88, institution_id: 9],
      key: "section:301:created",
      details: %{
        "section_title" => "Biology 101 - Fall 2026",
        "type" => "enrollable",
        "base_project_id" => 88,
        "creation_source" => "lti_launch",
        "blueprint_id" => 290
      }
    ]

  defp spec(:section_deleted),
    do: [
      actor: :admin,
      entity: {:section, @section},
      scope: [section_id: 301],
      key: "section:301:deleted"
    ]

  defp spec(:section_archived),
    do: [
      actor: :admin,
      entity: {:section, @section},
      scope: [section_id: 301],
      key: "section:301:archived",
      changes: %{"status" => %{"operation" => "set", "before" => "active", "after" => "archived"}}
    ]

  defp spec(:section_settings_changed),
    do: [
      actor: :instructor,
      entity: {:section, @section},
      scope: [section_id: 301],
      key: "section:301:settings_changed",
      changes: %{
        "end_date" => %{
          "operation" => "set",
          "before" => "2026-12-15T23:59:00Z",
          "after" => "2026-12-20T23:59:00Z"
        },
        "passcode" => Changes.secret_record()
      }
    ]

  defp spec(:product_created),
    do: [
      actor: :admin,
      entity: {:product, @product},
      scope: [section_id: 290, project_id: 88],
      key: "product:290:created",
      details: %{"section_title" => "Intro Biology Product", "base_project_id" => 88}
    ]

  defp spec(:product_deleted),
    do: [
      actor: :admin,
      entity: {:product, @product},
      scope: [section_id: 290],
      key: "product:290:deleted"
    ]

  defp spec(:product_archived),
    do: [
      actor: :admin,
      entity: {:product, @product},
      scope: [section_id: 290],
      key: "product:290:archived",
      changes: %{"status" => %{"operation" => "set", "before" => "active", "after" => "archived"}}
    ]

  defp spec(:product_settings_changed),
    do: [
      actor: :admin,
      entity: {:product, @product},
      scope: [section_id: 290],
      key: "product:290:settings_changed",
      changes: %{
        "title" => %{
          "operation" => "set",
          "before" => "Intro Bio Product",
          "after" => "Intro Biology Product"
        }
      }
    ]

  # Enrollment and access

  defp spec(:invitation_created),
    do: [
      actor: :instructor,
      entity: {:enrollment, "8812", %{}},
      scope: [section_id: 301],
      affected: {:user, 77},
      key: "enrollment:8812:invitation_created",
      changes: %{
        "status" => %{"operation" => "set", "after" => "pending_confirmation"},
        "context_roles" => %{"operation" => "set", "after" => ["learner"]}
      }
    ]

  defp spec(:invitation_revoked),
    do: [
      actor: :instructor,
      entity: {:invitation, "1907", %{}},
      scope: [section_id: 301],
      key: "invitation:1907:invitation_revoked",
      changes: %{
        "date_expires" => %{"operation" => "set", "before" => "2026-11-05T14:05:08Z"}
      }
    ]

  defp spec(:invitation_accepted),
    do: [
      actor: :learner,
      entity: {:enrollment, "8812", %{}},
      scope: [section_id: 301],
      affected: {:user, 77},
      key: "enrollment:8812:invitation_accepted",
      changes: %{
        "status" => %{
          "operation" => "set",
          "before" => "pending_confirmation",
          "after" => "enrolled"
        }
      }
    ]

  defp spec(:enrollment_changed),
    do: [
      actor: :instructor,
      entity: {:enrollment, "8812", %{}},
      scope: [section_id: 301],
      affected: {:user, 77},
      key: "enrollment:8812:enrollment_changed",
      changes: %{
        "status" => %{"operation" => "set", "before" => "enrolled", "after" => "suspended"}
      }
    ]

  defp spec(:instructor_access_changed),
    do: [
      actor: :admin,
      entity: {:enrollment, "8813", %{}},
      scope: [section_id: 301],
      affected: {:user, 41},
      key: "enrollment:8813:instructor_access_changed",
      changes: %{
        "context_roles" => %{
          "operation" => "set",
          "before" => ["learner"],
          "after" => ["instructor"]
        }
      }
    ]

  # Publication application

  defp spec(:publication_applied),
    do: [
      actor: {:system, :scheduled_maintenance},
      source: :job,
      parent_operation_id: @parent_operation_id,
      entity: {:section, @section},
      scope: [section_id: 301, project_id: 88],
      key: "section:301:publication:1204:applied",
      refs: [
        ref(:previous, :publication, 1190, "1.3.2"),
        ref(:resulting, :publication, 1204, "1.4.0")
      ],
      changes: %{"publication_id" => %{"operation" => "set", "before" => 1190, "after" => 1204}}
    ]

  defp spec(:publication_update_policy_changed),
    do: [
      actor: :instructor,
      entity: {:section, @section},
      scope: [section_id: 301, project_id: 88],
      key: "section:301:publication_update_policy_changed",
      changes: %{
        "apply_major_updates" => %{"operation" => "set", "before" => false, "after" => true}
      }
    ]

  # Gating and scheduling

  defp spec(:gating_changed),
    do: [
      actor: :instructor,
      entity: {:gating_condition, %{id: 702}},
      scope: [section_id: 301, resource_id: 4512],
      affected: {:user, 77},
      key: "gating:702:changed",
      changes: %{
        "end_datetime" => %{
          "operation" => "set",
          "before" => "2026-11-01T23:59:00Z",
          "after" => "2026-11-03T23:59:00Z"
        }
      }
    ]

  defp spec(:prerequisite_changed),
    do: [
      actor: :instructor,
      entity: {:gating_condition, %{id: 703}},
      scope: [section_id: 301, resource_id: 4512],
      key: "gating:703:prerequisite_changed",
      changes: %{"minimum_percentage" => %{"operation" => "set", "before" => 0.5, "after" => 0.7}}
    ]

  defp spec(:curriculum_schedule_changed),
    do: [
      actor: :instructor,
      entity: {:section_resource, EntityId.compose(section: 301, resource: 4512), @resource},
      scope: [section_id: 301, resource_id: 4512],
      key: "schedule:4512:changed",
      details: %{
        "in_progress_attempts" => %{"extended" => 8, "shortened" => 0, "unchanged" => 2}
      },
      changes: %{
        "scheduling_type" => %{"operation" => "set", "before" => "read_by", "after" => "due_by"}
      }
    ]

  # Support configuration

  defp spec(:discussion_settings_changed),
    do: [
      actor: :instructor,
      entity: {:section, @section},
      scope: [section_id: 301],
      key: "section:301:discussion_settings_changed",
      changes: %{
        "anonymous_posting" => %{"operation" => "set", "before" => false, "after" => true}
      }
    ]

  defp spec(:notes_settings_changed),
    do: [
      actor: :instructor,
      entity: {:section, @section},
      scope: [section_id: 301],
      key: "section:301:notes_settings_changed",
      changes: %{
        "status" => %{"operation" => "set", "before" => "disabled", "after" => "enabled"}
      },
      details: %{"page_count" => 24}
    ]

  # Payments

  defp spec(:payment_settings_changed),
    do: [
      actor: :admin,
      entity: {:product, @product},
      scope: [section_id: 290],
      key: "product:290:payment_settings_changed",
      changes: %{
        "grace_period_days" => %{
          "operation" => "set",
          "before" => 7,
          "after" => 14,
          "unit" => "days"
        }
      }
    ]

  defp spec(:pricing_changed),
    do: [
      actor: :admin,
      entity: {:product, @product},
      scope: [section_id: 290],
      key: "product:290:pricing_changed",
      changes: %{
        "amount" => %{
          "operation" => "set",
          "before" => "25.00",
          "after" => "30.00",
          "currency" => "USD"
        }
      }
    ]

  defp spec(:discount_changed),
    do: [
      actor: :admin,
      entity: {:discount, %{id: 61}},
      scope: [section_id: 290, institution_id: 9],
      key: "discount:61:changed",
      changes: %{"percentage" => %{"operation" => "set", "before" => 10.0, "after" => 20.0}}
    ]

  defp spec(:payment_codes_generated),
    do: [
      actor: {:system, :api_client},
      source: :api,
      entity: {:payment_code_batch, %{id: 512, name: "API codes created 2026-10-29 14:05 UTC"}},
      scope: [section_id: 290, project_id: 88],
      key: "product:290:payment_codes_generated",
      refs: [ref(:credential, :api_key, 7, "Bookstore integration")],
      details: %{"code_count" => 50}
    ]

  defp spec(:payment_codes_transferred),
    do: [
      actor: :admin,
      entity: {:product, @product},
      scope: [section_id: 290, project_id: 88],
      key: "product:290:payment_codes_transferred:291",
      refs: [ref(:destination, :product, 291, "Intro Biology (Fall)")],
      details: %{"transferred_count" => 120, "transferred_batch_count" => 3}
    ]

  defp spec(:payment_code_owner_inferred),
    do: [
      actor: {:system, :payment_code_backfill},
      source: :system,
      entity: {:payment, "4242", %{}},
      scope: [section_id: 310],
      key: "payment:4242:owner_inferred",
      details: %{
        "migration" => "20261201193540",
        "payment_id" => 4242,
        "section_id" => 310,
        "generation_date" => "2024-03-04T15:20:00",
        "template_id" => 290,
        "rule" => "same_second"
      }
    ]

  defp spec(:payment_status_changed),
    do: [
      actor: :admin,
      entity: {:enrollment, "8812", %{}},
      scope: [section_id: 301],
      affected: {:user, 77},
      key: "enrollment:8812:payment_status_changed",
      changes: %{"type" => %{"operation" => "set", "before" => nil, "after" => "bypass"}}
    ]

  # Certificates

  defp spec(:certificate_settings_changed),
    do: [
      actor: :instructor,
      entity: {:certificate, %{id: 41, title: "Biology Certificate"}},
      scope: [section_id: 301],
      key: "certificate:41:settings_changed",
      changes: %{
        "min_percentage_for_completion" => %{"operation" => "set", "before" => 70, "after" => 75}
      }
    ]

  defp spec(:certificate_decision_changed),
    do: [
      actor: :instructor,
      entity: {:granted_certificate, %{id: 3301}},
      scope: [section_id: 301],
      affected: {:user, 77},
      key: "granted_certificate:3301:decision_changed",
      changes: %{"state" => %{"operation" => "set", "before" => "pending", "after" => "earned"}}
    ]

  # Organizations

  defp spec(:institution_settings_changed),
    do: [
      actor: :admin,
      entity: {:institution, @institution},
      scope: [institution_id: 9],
      key: "institution:9:settings_changed",
      changes: %{
        "research_consent" => %{
          "operation" => "set",
          "before" => "oli_form",
          "after" => "no_form"
        }
      }
    ]

  defp spec(:community_settings_changed),
    do: [
      actor: :admin,
      entity: {:community, %{id: 14, name: "Biology Educators"}},
      key: "community:14:settings_changed",
      refs: [ref(:scope, :community, 14, "Biology Educators")],
      changes: %{"members" => %{"operation" => "added", "after" => [%{"author_id" => 12}]}}
    ]

  defp spec(:publisher_settings_changed),
    do: [
      actor: :admin,
      entity: {:publisher, %{id: 3, name: "Open Learning Press"}},
      key: "publisher:3:settings_changed",
      changes: %{
        "available_via_api" => %{"operation" => "set", "before" => false, "after" => true}
      }
    ]

  defp spec(:research_consent_settings_changed),
    do: [
      actor: :admin,
      entity: {:research_consent, "global", %{}},
      key: "research_consent:global:changed",
      changes: %{
        "research_consent" => %{
          "operation" => "set",
          "before" => "oli_form",
          "after" => "no_form"
        }
      }
    ]

  # Integrations

  defp spec(:lms_registration_declined),
    do: [
      actor: :admin,
      entity: {:pending_registration, %{id: 23, name: "Example State University"}},
      key: "pending_registration:23:declined",
      details: %{
        "institution_url" => "https://example.edu",
        "country_code" => "US",
        "issuer" => "https://lms.example.edu",
        "client_id" => "10000000000042",
        "deployment_id" => "1:abc"
      }
    ]

  defp spec(:lms_settings_changed),
    do: [
      actor: :admin,
      entity: {:registration, %{id: 17}},
      scope: [institution_id: 9],
      key: "registration:17:changed",
      changes: %{
        "auth_login_url" => %{
          "operation" => "set",
          "before" => "https://lms.example.edu/old",
          "after" => "https://lms.example.edu/login"
        }
      }
    ]

  defp spec(:sso_settings_changed),
    do: [
      actor: :admin,
      entity: {:institution, @institution},
      scope: [institution_id: 9],
      key: "institution:9:sso_settings_changed",
      refs: [ref(:provider, :identity_provider, "cognito", "Cognito")],
      changes: %{"private_key" => Changes.secret_record()}
    ]

  defp spec(:lti_settings_changed),
    do: [
      actor: :admin,
      entity: {:deployment, %{id: 23}},
      scope: [institution_id: 9],
      key: "deployment:23:changed",
      changes: %{
        "deployment_id" => %{"operation" => "set", "before" => "dep-1", "after" => "dep-2"}
      }
    ]

  defp spec(:external_tool_settings_changed),
    do: [
      actor: :admin,
      entity: {:external_tool, %{id: 8, name: "Lab Simulator"}},
      scope: [institution_id: 9],
      key: "external_tool:8:changed",
      changes: %{
        "status" => %{"operation" => "set", "before" => "enabled", "after" => "disabled"}
      }
    ]

  defp spec(:roster_settings_changed),
    do: [
      actor: :instructor,
      entity: {:section, @section},
      scope: [section_id: 301],
      key: "section:301:roster_settings_changed",
      changes: %{"nrps_enabled" => %{"operation" => "set", "before" => false, "after" => true}}
    ]

  defp spec(:grade_passback_settings_changed),
    do: [
      actor: :instructor,
      entity: {:section, @section},
      scope: [section_id: 301],
      key: "section:301:grade_passback_settings_changed",
      changes: %{
        "grade_passback_enabled" => %{"operation" => "set", "before" => true, "after" => false}
      }
    ]

  # AI and credentials

  defp spec(:ai_service_settings_changed),
    do: [
      actor: :admin,
      entity: {:ai_service, "provider:3", %{id: 3, label: "OpenAI main"}},
      key: "ai_service:provider:3:updated",
      changes: %{
        "api_key" => Changes.secret_record(),
        "organization_key" => Changes.secret_record(),
        "base_url" => Changes.secret_record(),
        "base_url_host" => %{
          "operation" => "set",
          "before" => "https://old-gateway.example",
          "after" => "https://new-gateway.example:8443"
        },
        "enabled" => %{"operation" => "set", "before" => true, "after" => false}
      }
    ]

  defp spec(:credential_lifecycle_changed),
    do: [
      actor: :admin,
      entity: {:mcp_token, %{id: 52}},
      affected: {:author, 12},
      key: "mcp_token:52:revoked",
      changes: %{
        "lifecycle" => %{"operation" => "set", "before" => "enabled", "after" => "revoked"}
      },
      details: %{"hint" => "…a91f"}
    ]

  # Feature flags

  defp spec(:feature_flag_enabled),
    do: [
      actor: :admin,
      entity: {:feature_flag, "mcp_authoring", %{}},
      scope: [project_id: 88],
      key: "flag:mcp_authoring:feature_flag_enabled",
      details: %{
        "feature_name" => "mcp_authoring",
        "enabled" => true,
        "resource_type" => "project",
        "project_title" => "Intro Biology"
      }
    ]

  defp spec(:feature_flag_disabled),
    do: [
      actor: :admin,
      entity: {:feature_flag, "mcp_authoring", %{}},
      scope: [section_id: 301],
      key: "flag:mcp_authoring:feature_flag_disabled",
      details: %{
        "feature_name" => "mcp_authoring",
        "enabled" => false,
        "resource_type" => "section",
        "section_title" => "Biology 101 - Fall 2026"
      }
    ]

  defp spec(:feature_flag_removed),
    do: [
      actor: :admin,
      entity: {:feature_flag, "mcp_authoring", %{}},
      scope: [project_id: 88],
      key: "flag:mcp_authoring:feature_flag_removed",
      details: %{"feature_name" => "mcp_authoring", "resource_type" => "project"}
    ]

  defp spec(:feature_rollout_stage_changed),
    do: [
      actor: :admin,
      entity: {:feature_rollout, "adaptive_dot", %{}},
      key: "rollout:adaptive_dot:global:stage_changed",
      refs: [ref(:scope, :global, "global", "All institutions")],
      details: %{
        "feature_name" => "adaptive_dot",
        "scope_type" => "global",
        "stage" => "five_percent",
        "rollout_percentage" => 5,
        "previous" => %{"stage" => "internal_only", "effect" => nil}
      }
    ]

  defp spec(:feature_rollout_stage_deleted),
    do: [
      actor: :admin,
      entity: {:feature_rollout, "adaptive_dot", %{}},
      key: "rollout:adaptive_dot:global:stage_deleted",
      refs: [ref(:scope, :global, "global", "All institutions")],
      details: %{"feature_name" => "adaptive_dot", "scope_type" => "global", "stage" => "full"}
    ]

  defp spec(:feature_rollout_exemption_upserted),
    do: [
      actor: :admin,
      entity: {:rollout_exemption, "adaptive_dot:publisher:3", %{}},
      key: "rollout:adaptive_dot:publisher_3:exemption_upserted",
      refs: [ref(:scope, :publisher, 3, "Open Learning Press")],
      details: %{"feature_name" => "adaptive_dot", "publisher_id" => 3, "effect" => "deny"}
    ]

  defp spec(:feature_rollout_exemption_deleted),
    do: [
      actor: :admin,
      entity: {:rollout_exemption, "adaptive_dot:publisher:3", %{}},
      key: "rollout:adaptive_dot:publisher_3:exemption_deleted",
      refs: [ref(:scope, :publisher, 3, "Open Learning Press")],
      details: %{"feature_name" => "adaptive_dot", "publisher_id" => 3, "effect" => "deny"}
    ]

  # Administrative operations

  defp spec(:clickhouse_schema_change_requested),
    do: [
      actor: :admin,
      entity: {:clickhouse_operation, @operation_id, %{label: "Migrate up"}},
      key: "clickhouse:migrate_up:schema_change_requested",
      outcome: :initiated,
      details: %{
        "operation_id" => @operation_id,
        "kind" => "migrate_up",
        "operation_label" => "Migrate up",
        "message" => "Migrate up requested.",
        "actor_name" => "Ada Admin"
      }
    ]

  defp spec(:clickhouse_schema_change_finished),
    do: [
      actor: :admin,
      source: :job,
      entity: {:clickhouse_operation, @operation_id, %{label: "Migrate up"}},
      key: "clickhouse:migrate_up:schema_change_finished",
      outcome: :failed,
      details: %{
        "operation_id" => @operation_id,
        "kind" => "migrate_up",
        "operation_label" => "Migrate up",
        "result_summary" => "migration_failed"
      }
    ]

  defp spec(:clickhouse_backfill_scheduled),
    do: [
      actor: :admin,
      entity: {:clickhouse_backfill_run, "inventory_run:42", %{}},
      key: "clickhouse_backfill:inventory:scheduled",
      details: %{
        "run_kind" => "inventory",
        "target_table" => "analytics.raw_events",
        "format" => "JSONAsString",
        "dry_run" => false
      }
    ]

  defp spec(:clickhouse_backfill_canceled),
    do: [
      actor: :admin,
      entity: {:clickhouse_backfill_run, "inventory_run:42", %{}},
      key: "clickhouse_backfill:inventory:canceled",
      details: %{
        "run_kind" => "inventory",
        "target_table" => "analytics.raw_events",
        "format" => "JSONAsString",
        "dry_run" => false
      }
    ]

  defp spec(:clickhouse_backfill_deleted),
    do: [
      actor: :admin,
      entity: {:clickhouse_backfill_run, "backfill_run:17", %{}},
      key: "clickhouse_backfill:backfill:deleted",
      details: %{
        "run_kind" => "backfill",
        "target_table" => "analytics.raw_events",
        "format" => "JSONAsString",
        "dry_run" => true
      }
    ]

  defp spec(:clickhouse_backfill_finished),
    do: [
      actor: :admin,
      source: :job,
      entity: {:clickhouse_backfill_run, "backfill_run:17", %{}},
      key: "clickhouse_backfill:backfill:finished",
      outcome: :failed,
      details: %{
        "run_kind" => "backfill",
        "target_table" => "analytics.raw_events",
        "format" => "JSONAsString",
        "dry_run" => false,
        "error_code" => "query_failed"
      }
    ]

  # Preferences

  defp spec(:preferences_changed),
    do: [
      actor: :author,
      entity: {:author, @author},
      affected: {:author, 12},
      key: "account:primary:preferences_changed",
      changes: %{
        "timezone" => %{"operation" => "set", "before" => "UTC", "after" => "America/New_York"}
      }
    ]

  # Assembly

  defp build(spec, name) do
    {actor_columns, actor_snapshot} = actor(Keyword.fetch!(spec, :actor))
    {entity_type, entity_id, entity_snapshot} = entity(Keyword.fetch!(spec, :entity))
    refs = Keyword.get(spec, :refs, [])
    scope = Keyword.get(spec, :scope, [])

    {affected_user_id, affected_author_id} =
      case Keyword.get(spec, :affected) do
        {:user, id} -> {id, nil}
        {:author, id} -> {nil, id}
        nil -> {nil, nil}
      end

    search_snapshots =
      [actor_snapshot, entity_snapshot] ++
        for(%{"label" => label} <- refs, is_binary(label), do: %{"label" => label})

    actor_columns
    |> Map.merge(%{
      schema_version: 2,
      event_type: name,
      occurred_at: @occurred_at,
      inserted_at: @occurred_at,
      outcome: Keyword.get(spec, :outcome, :succeeded),
      actor_snapshot: actor_snapshot,
      entity_type: entity_type,
      entity_id: entity_id,
      entity_snapshot: entity_snapshot,
      affected_user_id: affected_user_id,
      affected_author_id: affected_author_id,
      project_id: Keyword.get(scope, :project_id),
      section_id: Keyword.get(scope, :section_id),
      resource_id: Keyword.get(scope, :resource_id),
      institution_id: Keyword.get(scope, :institution_id),
      refs: refs,
      changes: Keyword.get(spec, :changes, %{}),
      details: Keyword.get(spec, :details, %{}),
      source: Keyword.get(spec, :source, :ui),
      operation_id: @operation_id,
      parent_operation_id: Keyword.get(spec, :parent_operation_id),
      event_key: Keyword.fetch!(spec, :key),
      legacy_source: nil,
      legacy_id: nil,
      search_text: Snapshot.search_text(search_snapshots)
    })
    |> as_history(Keyword.get(spec, :v1))
  end

  # A v1-only name is documented as migrated history: provenance set, envelope fields unknown.
  defp as_history(row, nil), do: row

  defp as_history(row, provenance) do
    Map.merge(row, %{
      schema_version: 1,
      occurred_at: nil,
      outcome: nil,
      actor_snapshot: %{},
      source: nil,
      operation_id: nil,
      event_key: nil,
      legacy_source: Keyword.fetch!(provenance, :legacy_source),
      legacy_id: Keyword.fetch!(provenance, :legacy_id),
      search_text: Snapshot.search_text([row.entity_snapshot])
    })
  end

  defp actor({:system, key}) do
    {%{actor_type: :system, actor_key: Atom.to_string(key), user_id: nil, author_id: nil},
     %{"key" => Atom.to_string(key), "label" => Context.system_label(key)}}
  end

  defp actor(kind) do
    {type, account} =
      case kind do
        :learner -> {:user, @learner}
        :instructor -> {:user, @instructor}
        :admin -> {:author, @admin}
        :author -> {:author, @author}
      end

    columns =
      case type do
        :user -> %{actor_type: :user, user_id: account.id, author_id: nil, actor_key: nil}
        :author -> %{actor_type: :author, author_id: account.id, user_id: nil, actor_key: nil}
      end

    {columns, Snapshot.of(account)}
  end

  defp entity({type, id, snapshot}), do: {type, to_string(id), Snapshot.of(snapshot)}
  defp entity({type, %{id: id} = snapshot}), do: {type, to_string(id), Snapshot.of(snapshot)}

  defp student_exception_entity,
    do: {:student_exception, EntityId.compose(section: 301, resource: 4512, user: 77), @resource}

  defp ref(role, type, id, label) do
    %{"role" => Atom.to_string(role), "type" => Atom.to_string(type), "id" => id}
    |> put_label(label)
  end

  defp put_label(ref, nil), do: ref
  defp put_label(ref, label), do: Map.put(ref, "label", label)
end
