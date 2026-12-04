# PR-06 Coverage: Learner Administration and Administrative Operations - Detailed Design

Source Artifacts:
- PRD: `docs/exec-plans/current/features/audit-log-expansion/prd.md`
- FDD: `docs/exec-plans/current/features/audit-log-expansion/fdd.md` (section 7.4 for asynchronous work)
- Plan: `docs/exec-plans/current/features/audit-log-expansion/plan.md` (Phase 6, MER-6116)
- Scope: `docs/exec-plans/current/features/audit-log-expansion/jira-subtasks.md` (PR-06)
- Inventory: `docs/exec-plans/current/features/audit-log-expansion/coverage-inventory.md` (W08, W12, W15, W18, W22, W27)
- Predecessors: `docs/exec-plans/current/features/audit-log-expansion/design/pr-04-authoring-projects-imports-and-repairs.md`, `docs/exec-plans/current/features/audit-log-expansion/design/pr-05-delivery-and-configuration.md`

Status: approved by the owner on 2026-12-01. Source inspected at `feaf5055a9` (PR-05's tip, with PR-04's review merged in). Scope aligned with MER-6066 on 2026-12-01 (section 7). No code, migration, or database command has run for this design. Implementation evidence belongs in `phase-6-execution.md`, which starts at checkpoint A after approval.

## 1. Slice Summary

Make every supported administrative write that MER-6066 names for learners and operations an audited command: enrollment, invitations, and instructor access; discussion post and thread deletion and moderation; instructor and admin interventions in learner records; payment settings, prices, discounts, payment codes, and manual entitlements; certificate configuration and administrative decisions; ClickHouse administration and backfill outcomes; and persisted preferences changed by the account holder. Each command writes the change and its events in one transaction through an audited facade separate from the domain code it calls. Move `resource_attempt_deleted` and `clickhouse_admin_operation_initiated` off the legacy adapter into their commands, which leaves the adapter empty, and close the payment, pricing, and `certificate_enabled` section columns that PR-05 left open in `SectionFields`.

In scope (internal blocks, implemented in this order):

1. **Enrollment and instructor access (W18).** Invitations and their acceptance or rejection, section invitation links, role changes, suspension and re-enrollment, enrollments created or changed by an LTI launch or by self-enrollment, and the Scenario directives.
2. **Discussion moderation (W15).** Self-deletion and deletion by an instructor or admin, thread deletion with its cascade, approval, rejection, archiving, and unarchiving.
3. **Learner interventions (W12).** Attempt deletion, manual scoring, score overrides, instructor-initiated regrading, progress restoration, and enrollment transfer (decision D3).
4. **Payments (W22).** Payment and pricing settings through the existing section and product settings command, discounts, payment code generation and transfer, and bypass or invalidation of a learner's payment.
5. **Certificates (W22).** The `certificate_enabled` toggle, thresholds, design and logos, the Scenario directive, and grant, revoke, approve, and deny.
6. **ClickHouse (W08).** Setup and migrations with initiation and outcome events; scheduling, cancellation, and deletion of backfill and inventory runs with their terminal outcomes.
7. **Preferences (W27).** Account-holder changes of the persisted user and author preferences.

Out of scope:
- Routine learning: student posts, edits of one's own post, reactions, read marks, student submissions, student retries and resets, automatic scoring and roll-up, LMS grade passback and its retries, and the certificate qualification worker, PDF generation, and certificate emails.
- A learner's own payment through Stripe or Cashnet and code redemption (owner decision 2026-12-01).
- Discussion and notes configuration (PR-05), the project flag `allow_transfer_payment_codes` (PR-04), and accounts created during an invitation (PR-03's `account_created`).
- The ClickHouse Mix task `mix clickhouse.migrate`: a command-line tool with no application actor.
- Pausing, resuming, retrying, and re-tuning inventory runs and batches (operational control, owner decision 2026-11-30).
- New product behavior. Pre-existing authorization defects are fixed here only where the owner decides so (section 7).

## 2. Requirements Coverage

These are design mappings, not implementation proof. `requirements.yml` gains no evidence entries until real evidence exists. Code and tests carry no requirement or ticket codes.

| Requirement / criteria | This slice's responsibility and planned proof |
| --- | --- |
| FR-005 / AC-015, AC-016 | ClickHouse operations record `clickhouse_schema_change_requested` and a `clickhouse_schema_change_finished` (`succeeded` or `failed`); backfill and inventory runs record scheduling, cancellation, deletion, and a terminal outcome (`succeeded` or `failed`) |
| FR-005 / AC-017 | A failed Oban attempt that will be retried records nothing; a terminal outcome is recorded once per transition into a terminal status under the run lock; a process that ends early leaves only the initiation event |
| FR-005 / AC-018 | Outcomes carry the initiating author with source `:job` (section 4.6); errors are recorded as bounded codes, never ClickHouse bodies, SQL, or credentials |
| FR-014 / AC-039, AC-040 | `post_deleted`, `thread_deleted` with `cascade_count`, and `post_moderated`, with the post author as affected person; self-deletion has the author as both actor and affected person |
| FR-015 / AC-041, AC-042 | `resource_attempt_deleted`, `learner_score_overridden`, `manual_scoring_applied`, `stale_attempt_resolved`, `attempt_submitted_for_learner`, `learner_progress_merged`, `enrollment_transferred` with the instructor or admin as actor and the learner as affected person; automatic scoring and student retries record nothing |
| FR-019 / AC-049, AC-050 | `invitation_created`, `invitation_accepted`, `enrollment_changed`, `instructor_access_changed`; bulk invitations record one event per invited person; LTI and self-enrollment record only creations and role or status changes |
| FR-023 / AC-056, AC-057 | `payment_settings_changed`, `pricing_changed`, `discount_changed`, `payment_codes_generated` and `payment_codes_transferred` (counts only), `payment_status_changed` with the learner as affected person |
| FR-024 / AC-058, AC-059 | `certificate_settings_changed` (including `certificate_enabled` and logos as a change marker), `certificate_decision_changed` with the decision-maker as actor and the learner as affected person |
| FR-027 / AC-066, AC-067 | Progress restoration, enrollment transfer, and attempt deletion as data interventions; ClickHouse administration and backfill outcomes |
| FR-028 / AC-068 | `preferences_changed` for account-holder changes of `Fields.preferences()` keys and of cookie consent; sign-in writes and unchanged values record nothing |
| FR-029 / AC-069, AC-071 | `resource_attempt_deleted` keeps its name and details; `clickhouse_admin_operation_initiated` becomes `clickhouse_schema_change_requested` with the same details and outcome `initiated`, and a migration renames its stored rows, so historical and new requests read as initiation under one name (owner decision 2026-12-03); the legacy adapter becomes empty and is removed |
| FR-035 / AC-092 | Facades add no authorization; they guarantee that every written row belongs to the section, product, or run they received (section 3.2) |
| FR-036 | New facades as independent Boundaries with private implementation modules (section 3.1) |
| FR-037 / AC-097 | Enrollment, discussion, certificate, and discount directives use the represented instructor or author with source `:scenario` |
| FR-039 / AC-102 | Latency evidence at checkpoint I (section 6) |
| FR-040 / AC-104, AC-105 | Explicit `audit_events(...) == []` tests for student posts, submissions, automatic scoring, qualification, sign-in preference writes, and no-op saves |

### 2.1 Caller and write inventory

Gathered at `feaf5055a9` from the callers, changesets, direct `Repo` writes, and route pipelines. Line numbers are indicative. Every checkpoint re-verifies its rows against the diff and records the final mapping in `phase-6-execution.md`. **M** = migrated to an audited command; **C** = composed inside another audited command; **X** = excluded, with the reason. `caller-inventory.tsv` is the planning phase's lexical triage aid and is not regenerated; the final mapping of each checkpoint is recorded in `phase-6-execution.md`.

#### Enrollment, invitations, and instructor access (W18)

| Current path | Today | Class |
| --- | --- | --- |
| `InviteController.create_bulk` (`invite_controller.ex:93`; routes `router.ex:1439,1738`) | One Multi: audited account creation, bulk `Sections.enroll(..., :pending_confirmation)`, `bulk_update_enrollment_status`, token deletion, `Repo.insert_all(UserToken)`, emails sent inside the transaction; no role check in the controller or the pipelines | M: `invite_to_section/4`, one `invitation_created` per invited person (`context_roles`, status); emails after commit; account creation stays C under `account_created` |
| `UsersInviteView` `"accept_invitation"` (`:236`), `"log_in_existing_user"` (`:327`) | `update_enrollment(status: :enrolled)`, result ignored | M: `accept_invitation/3` (`invitation_accepted`, actor = invited user) |
| `UsersInviteView` `"reject_invitation"` (`:250`) | `update_enrollment(status: :rejected)`, no login | M: `reject_invitation/3` (`enrollment_changed`, status to `rejected`, actor = invited user) |
| `Accounts.accept_user_invitation/3`, `accept_user_invitation_via_sso/3` (`accounts.ex:1049,1062`) | Multi: audited account update plus enrollment status | C: the facade's `invitation_accepted` step joins the Multi |
| `UserAuthorizationController.maybe_accept_pending_enrollment` (`user_authorization_controller.ex:326`) | Sets any non-enrolled status to `:enrolled` from a session value | M: `accept_invitation/3` (see P3) |
| `InviteView` `"new"` (`invite_view.ex:117`) → `SectionInvites.create_section_invite`; `"delete"` (`:156`, `Repo.delete` in the LiveView) | Invitation links | M: `create_section_invite/3` (`invitation_created`, entity `:invitation`, slug never recorded), `delete_section_invite/3` (`invitation_revoked`, new event) |
| `SectionInvites.create_default_section_invite` | No caller | Removed |
| `Actions` `"change_user_role"` (`actions.ex:249`) → `Accounts.update_user_context_role/2` | `put_assoc` of one role, result ignored | M: `change_enrollment_role/4` (`instructor_access_changed` when the instructor role is granted or removed, `enrollment_changed` otherwise) |
| `Actions` `"unenroll"` (`:212`) → `Sections.unenroll_learner/2`; `"re_enroll"` (`:227`) → `re_enroll_learner/2` | Single update | M: `suspend_enrollment/3`, `reinstate_enrollment/3` (`enrollment_changed`); an instructor-only enrollment changes nothing and records nothing |
| `LtiController.enroll_user/3` (`lti_controller.ex:320`, inside the launch transaction) | Single-user `Sections.enroll`: replaces roles, resets status; skips suspended | M: `provision_lti_enrollment/4` with `provider_provisioning`, joins the launch transaction; records only a created enrollment or a role or status change |
| `DeliveryController.process_enroll` (`delivery_controller.ex:166`), `LaunchController.auto_enroll_as_guest` (`launch_controller.ex:33`) | Self-enrollment, no transaction, result ignored | M: `self_enroll/3` (actor = the learner, guest included); records only creation or a status change (see P4) |
| `Sections.create_hidden_instructor` via `UserAuth.auto_enroll_admin`, `ProductsController`, `TemplatePreview`, `SectionOps` | Technical hidden account enrolled as instructor | X: technical account (decision D5); the admin's later actions name the admin author |
| `TemplatePreview` → `Sections.ensure_student_enrollment` | The author's linked user enrolled in a template for preview | X: preview of a template (D5) |
| Section creation and open-and-free creation (`enroll:` option) | Creator enrollment | C: `section_created` (PR-05) |
| `Sections.update_enrollment/2` for `state`, `most_recently_visited_resource_id` (`extrinsic_state.ex`, `page_lifecycle.ex`, `learn_live.ex`) | Navigation and state | X: not access fields; `update_enrollment/2` rejects `status` (section 3.3) |
| Scenario `enrollment_handler.ex:59`, `bulk_create_enroll_users.ex:178`, `AttemptSupport.ensure_enrollment`, `PrologueAssertion.ensure_enrollment` | `Sections.enroll` | M: the facade with source `:scenario` and the represented instructor |
| `AutomationSetup.create_section` (`:316`), `create_learner` (`:348`) | Enrollment after creation, result ignored | C (educator, through `enroll:` on creation) and M (learner) with `playwright_setup` |
| Seeders (`seeds.exs`, `db_seeder.ex`, `seeder/section.ex`, `instructor_dashboard.seed.ex`), `test_helpers.ex` | Development and test setup | X |
| Account or section deletion | Database cascade | X: covered by the deletion events |

#### Discussion moderation (W15)

| Current path | Today | Class |
| --- | --- | --- |
| `CollabSpaceView` `"delete_posts"` (`collab_space_view.ex:352`) → `Collaboration.delete_posts/1` | `update_all` of the post, its children, and its thread when it is a root; no transaction | M: `delete_post/3` (`thread_deleted` for a root post, `post_deleted` otherwise, `cascade_count`); self-deletion and moderator deletion both record |
| `CollabSpaceView` `"archive_post"`, `"unarchive_post"`, `"accept_post"` (`:372,392,412`) → `update_post/2` | Status change from a client post ID | M: `moderate_post/4` (`post_moderated`, status before and after) |
| `CollabSpaceView` `"reject_post"` (`:432`) → `delete_posts/1` | Cascade | M: `delete_post/3` with `moderation: :rejected` in details |
| `CollabSpaceView` `"edit_post"` (`:332`), `"create_post"` (`:288`) | Owner edits and new posts | X: routine; `update_post/2` keeps only the content and the `anonymous` flag for the owner path (see P1) |
| `DiscussionActivity` `"accept_post"`, `"reject_post"` (`discussion_activity.ex:164,186`) | Instructor dashboard moderation | M: same commands |
| `DirectedDiscussionController.delete_post` (`directed_discussion_controller.ex:141`) | Owner self-delete with cascade | M: `delete_post/3`, source `:api` |
| `DiscussionsLive` `"delete_post"` (`:490`), `LessonLive` `"delete_post"` (`:828`) → `soft_delete_post/2` | Owner, or a section instructor or admin; single post | M: `delete_post/3` with `cascade: false` |
| `Collaboration.soft_delete_post/1` | No caller; always unauthorized | Removed |
| Scenario `discussion_delete_handler.ex:19`, `discussion_moderation_handler.ex:59,63` | Direct domain calls | M: the facade with source `:scenario` |
| Post creation, reactions, read marks, `create_post_and_verify_qualification` | Routine | X |

#### Learner interventions (W12)

| Current path | Today | Class |
| --- | --- | --- |
| `StudentResourceView` `"do_delete_attempt"` (`student_resource_view.ex:324`) → `Core.delete_resource_attempt/3` | Transaction with access lock; `resource_attempt_deleted` captured after commit through the legacy adapter, failure only logged | M: `delete_attempt/4`, the event inside the transaction; the adapter clause is removed |
| `StudentResourceView` `"save"` (`:511`) → `update_resource_access_and_verify_qualification` | Score and `out_of` override; no transaction | M: `override_score/5` (`learner_score_overridden`, score and `out_of` before and after); the qualification check runs after commit |
| `StudentResourceView` `"do_submit_attempt"` (`:410`) → `PageLifecycle.finalize` | Instructor finalizes a student's open attempt: scoring, roll-up, passback | M: `submit_attempt_for_learner/4` (`attempt_submitted_for_learner`, decision D2) |
| `ScoringLive` `"apply"` (`scoring_live.ex:772`) → `ManualGrading.apply_manual_scoring/3` | One transaction with a lock on the activity attempt; grade passback job inserted inside | M: `apply_manual_scoring/4` appends one `manual_scoring_applied` per scored part attempt in the same transaction |
| `ScoringLive` `"resolve_stale_attempt"` (`:752`) → `ManualGrading.resolve_stale_attempt/2` | Roll-up and finalize in a transaction | M: `resolve_stale_attempt/3` (`stale_attempt_resolved`, D2) |
| `RestoreUserProgress` `"commit"` (`restore_user_progress.ex:224`) → private `process/2` | Direct `Repo.get!`/`Repo.update` with `{:ok, _} =` in the LiveView | M: `merge_progress/3` in the facade, one `learner_progress_merged` per merge; the LiveView keeps only presentation and previews with `ProgressMergePlan` |
| `TransferEnrollment` `"finish_transfer_enrollment"` (`transfer_enrollment.ex:294`) → `Transfer.transfer_enrollment` | One transaction: enrollment update, payment move, target progress deleted, source progress moved | M: `transfer_enrollment/5` (`enrollment_transferred`, new event, D3) |
| `StudentResourceView` `"passback"`, `FailedGradeSyncLive` retries, `GradesLive` `"send_grades"` | LMS grade sync | X: grade transmission, not a change of learner records |
| `StudentResourceView` `"create_access_record"` (`:476`) | Empty access row | X: no learner data changes |
| Student lifecycle (`AttemptController`, `LtiAgsController`, `LegacySuperactivityController`, `PageLifecycleController`, `Graded`, `Ungraded`, `RollUp`, `ActivityLifecycle.reset_*`) | Learning and automatic scoring | X |
| Seeders and Scenario learner simulation (`complete_scored_page_handler.ex`, `seeder/attempt.ex`, `db_seeder.ex`, `instructor_dashboard.seed`) | Simulated learner work | X |

#### Payments (W22)

| Current path | Today | Class |
| --- | --- | --- |
| `EditView` `"save"`, `DetailsView` `"save"`, `DetailsLive` `"save"` → `Sections.Audited.update_section_settings/4` | Payment and pricing keys written, not recorded | C: the same command records `payment_settings_changed` and `pricing_changed` (section 4.4) |
| Scenario `SectionOps.change_section!` | Facade with arbitrary keys | C: same |
| Product and section creation, copy, ingest | Initial payment values | X: part of the creation event |
| `ShowView` `"save"` (`discounts/show_view.ex:163`) → `create_or_update_discount/1`; `"clear"` (`:198`), `ProductsIndexView` `"remove"` (`:85`) → `delete_discount/1` | Direct writes; the remove ID is not scoped to the product | M: `save_discount/3`, `delete_discount/3` (`discount_changed`) |
| Scenario `institution_discount_handler.ex:36` | Direct | M: source `:scenario` |
| `PaymentsView` `"create"` (`payments_view.ex:148`), `PaymentController.download_codes` (`payment_controller.ex:176`, GET) → `create_payment_codes/2` | Transaction; codes returned to the caller | M: `generate_payment_codes/4` (`payment_codes_generated`, `code_count`; codes never recorded) |
| `Api.PaymentController.new` (`api/payment_controller.ex:83`) | API key, no account | M: same command with the system actor `api_client` (decision D6) |
| `DetailsView`, `DetailsLive` `"submit_transfer_payment_codes"` → `transfer_payment_codes/2` | `update_all` of every payment of the product to a client-chosen product | M: `transfer_payment_codes/3` (`payment_codes_transferred`, `destination` product reference, `transferred_count`) |
| `Actions` `"bypass_payment"` (`actions.ex:320`) → `create_payment/1` | `enrollment_id` and `bypassed_by_user_id` from client params | M: `bypass_payment/4` (`payment_status_changed`, type to `bypass`); enrollment and `bypassed_by_user_id` from the socket (P2) |
| `Actions` `"invalidate_payment"` (`:192`) → `update_payment/2` | Read then update, no lock | M: `invalidate_payment/4` (`payment_status_changed`, type to `invalidated`), lock on the payment row |
| Stripe and Cashnet flows, `redeem_code/3`, `create_pending_payment/3`, provider `update_payment/2` | Learner and provider | X (owner decision 2026-12-01) |
| `Transfer.transfer_enrollment` payment move (`update_payments_for_enrollment/3`) | Inside the transfer transaction | C: part of `enrollment_transferred` (`payment_moved` detail, D3) |

#### Certificates (W22)

| Current path | Today | Class |
| --- | --- | --- |
| `CertificateSettingsLive` `"toggle_certificate"` (`certificate_settings_live.ex:294`) → `Sections.update_section/2` | Generic writer; no read-only guard | M: `set_certificate_enabled/3` in `Sections.Audited` (`certificate_settings_changed`); `certificate_enabled` leaves `SectionFields.open/0` |
| `ThresholdsTab` `"save_certificate"` (`thresholds_tab.ex:268`) | `Repo.insert_or_update` in the component; `section_id` from a hidden field | M: `save_certificate_settings/4`; the section comes from the facade argument |
| `DesignTab` `"save"` (`design_tab.ex:309`), `"remove_logo"` (`:346`) | Direct writes; `remove_logo` persists the pending changeset and takes the field name from the client | M: `save_certificate_settings/4`, `remove_certificate_logo/4` (only `logo1`..`logo3`) |
| Scenario `certificate_handler.ex:17,43,46` | Generic writer and domain writers | M: source `:scenario` |
| `StateApprovalComponent` (`state_approval_component.ex:135,191,232`) | Create, edit, approve, deny of granted certificates; PDF job inserted after the write, not atomic; a decided certificate reported as pending is denied without invalidating its PDF | M: `decide_certificate/6` (`certificate_decision_changed`) with the branch the component takes today; the pending branch requires a pending certificate; the PDF job joins the transaction |
| Scenario `certificate_action_handler.ex:49,65` | Result ignored | M: source `:scenario`, errors returned |
| `CheckCertification` worker, `has_qualified`, `create_granted_cert_and_notify`, `update_granted_certificate_with_distinction`, `GeneratePdf`, `Mailer`, `email_notification_modals.ex` | Automatic qualification, PDF, email | X (owner decision 2026-11-30) |
| `Certificates.switch_certificate_to_custom_assessments`, `purge_deleted_assessments_from_certificate` (from `rebuild_section_curriculum`) | Derived by remix and publication updates | X: system-derived |
| Creation, copy, ingest of certificates | Initial values | X: part of the creation event |

#### ClickHouse (W08)

| Current path | Today | Class |
| --- | --- | --- |
| `ClickHouseAnalyticsView` → `AdminOperations.start/2` (`admin_operations.ex:27`) | Initiation captured through the legacy adapter outside any transaction, result ignored; `Task.start` | M: `Oli.Clickhouse.Audited.start_operation/3`: the initiation event is inserted before the task starts and its failure starts nothing |
| `AdminOperations.finalize_operation` (`:95`) | Completion and failure only broadcast | M: `clickhouse_schema_change_finished` recorded by the task with the carried context |
| `mix clickhouse.migrate` | Command line | X |
| `ClickhouseBackfillLive` `"schedule"` (`clickhouse_backfill_live.ex:141`) → `Backfill.schedule_backfill/2` | Multi: run insert plus `Oban.insert` | M: `schedule_backfill/3` (`clickhouse_backfill_scheduled`) in the same Multi |
| `"inventory_schedule"` (`:420`) → `Inventory.schedule_run/2` | Multi: run insert, orchestrator job, job ID | M: `schedule_inventory_run/3` |
| `"cancel_inventory_run"` (`:503`) → `Inventory.cancel_run/1` | Transaction; broadcasts inside it | M: `cancel_inventory_run/2` (`clickhouse_backfill_canceled`); broadcasts after commit |
| `"delete_backfill_run"` (`:197`), `"delete_inventory_run"` (`:531`) | Terminal runs only | M: `delete_backfill_run/2`, `delete_inventory_run/2` (`clickhouse_backfill_deleted`) |
| `Backfill.Worker` terminal transitions (`worker.ex:109,165,194,213,222,259`), `refresh_run_status` (`backfill.ex:471,486`), `complete_optimization`, `fail_optimization` | `transition_to/3`; a failed attempt returns `{:error, _}` and Oban retries up to 3 times | M: `clickhouse_backfill_finished` recorded with the transition, section 4.6 |
| Inventory terminal transitions (`recompute_run_aggregates`, `orchestrator_worker.ex:50,303`) | Derived run status | M: same rule |
| Pause, resume, retry, settings update, batch pause and resume (`:222,250,332,559`) | Operational control | X (owner decision 2026-11-30) |

#### Preferences (W27)

| Current path | Today | Class |
| --- | --- | --- |
| `AuthorSettingsLive` `update_preference` (`author_settings_live.ex:372,380`) → `set_author_preference/3` | `show_relative_dates`, `editor` | M: `Accounts.Audited.update_preferences/3` |
| `StaticPageController.update_timezone` (`static_page_controller.ex:84`) | Author and user timezone in two separate updates | M: one transaction, one event per account changed |
| `StaticPageController.update_user_preference` (`:111`) | `show_math_previews?` | M |
| `WorkspaceController` `POST /api/v1/account/preferences` (`workspace_controller.ex:31`) | Any author preference key; no JavaScript caller | M: source `:api` |
| `ProjectsLive` (`projects_live.ex:150,162`), `course_author/index_live.ex:109,121` | `admin_show_all_projects`, `admin_show_deleted_projects` written from URL parameters | M with no-op skip (decision D7) |
| `SettingsLive` (`assessment_settings/settings_live.ex:260,264`) | Warning dismissal | M (D7) |
| `LessonLive` (`:371`), `PreviewLessonLive` (`:786`) | `page_outline_panel_active?` on each sidebar toggle | M (D7) |
| `ContainerLive` (`:735`), `CurriculumLive` (`:1307`) | `curriculum_view`, which is not a schema field and is dropped | X: writes nothing today; the dead write is removed |
| `UserAuth.maybe_sync_cookie_preferences`, `author_auth.ex`, `user_auth.ex` | System writes at sign-in | X (owner decision 2026-11-30) |
| `CookieConsentController.persist_cookies` (`cookie_consent_controller.ex:7`), driven by the consent banner and `CookiePreferencesLive` | One `cookies_consents` upsert per submitted cookie, any client-supplied name, signed-in users only | M: `Accounts.Audited.update_cookie_consent/3` (`preferences_changed`, `cookie_consent` change, D7); only known consent cookie names are written |

## 3. Responsibilities & Boundaries

### 3.1 Facade and Boundary topology

PR-05's criterion applies: one facade per context that owns the written data.

| Facade | Private modules | Data it writes |
| --- | --- | --- |
| `Oli.Delivery.Sections.Audited` (extended) | `Enrollments`, `Invitations`, `Certificates` (toggle only), and `SectionSettings` extended with payment and pricing | `enrollments`, `enrollments_context_roles`, `users_tokens` (section invitations), `section_invites`, `sections` payment, pricing, and `certificate_enabled` columns |
| `Oli.Resources.Collaboration.Audited` (new) | `Moderation` | `posts` status |
| `Oli.Delivery.Attempts.Audited` (new) | `AttemptDeletion`, `Scoring`, `ProgressRestore`, `Transfer`, `Support` | `resource_attempts`, `resource_accesses`, `activity_attempts`, `part_attempts`, the transfer's enrollment and payment rows |
| `Oli.Delivery.Paywall.Audited` (new) | `Discounts`, `PaymentCodes`, `Entitlements`, `Support` | `discounts`, `payments` |
| `Oli.Delivery.Certificates.Audited` (new) | `Settings`, `Decisions`, `Support` | `certificates`, `granted_certificates` |
| `Oli.Clickhouse.Audited` (new) | `AdminOperations` | No table; the initiation and outcome events |
| `Oli.Analytics.Backfill.Audited` (new) | `Runs`, `Events` | `clickhouse_backfill_runs`, `clickhouse_inventory_runs` and batches (cancel and delete) |
| `Oli.Accounts.Audited` (PR-03, extended) | Preferences in the facade module itself, which holds the lock, transaction, and event helpers they reuse | `users.preferences`, `authors.preferences`, `cookies_consents` |

Each new facade declares `use Boundary, top_level?: true, exports: [], check: [out: false]` and is added to `deps` in `lib/oli.ex`, `lib/oli_web.ex`, `lib/oli/constellation.ex`, and `test/support/live_component_tests.ex`. The first checkpoint that adds each facade verifies it with a temporary forbidden reference after `MIX_ENV=test mix compile --force` (recorded, not committed). Each public module keeps its commands' `@doc`, `@spec`, guards, and `{:error, :invalid_request}` fallback, and delegates to its private modules; each private module's header names where each moved write came from.

| Module | Moves into a facade | Stays public |
| --- | --- | --- |
| `Oli.Delivery.Sections` | `unenroll`, `unenroll_learner`, `re_enroll_learner`, `bulk_update_enrollment_status`, `ensure_student_enrollment` (kept as preview helper, D5); a private enrollment writer that reports created, changed, or unchanged per user | `enroll/4` (both forms; 126 test files and seeders), `create_hidden_instructor`, `fetch_hidden_instructor`, reads; `update_enrollment/2` restricted (section 3.3) |
| `Oli.Accounts` | `update_user_context_role/2`, `delete_enrollment_invitation_tokens/2`, the invitation token insert from `InviteController`, `set_user_preference/3`, `set_author_preference/3` | `accept_user_invitation*` (they call the facade's step), `update_user/2` and `update_author/2` restricted to non-preference fields |
| `Oli.Delivery.Sections.SectionInvites` | `create_section_invite/1`, the delete; `create_default_section_invite` removed | reads |
| `Oli.Resources.Collaboration` | `delete_posts/1`, `soft_delete_post/2`, the status branch of `update_post/2`; `soft_delete_post/1` removed | `create_post`, reactions, read marks, an owner-edit function that casts content and `anonymous` only, reads |
| `Oli.Delivery.Attempts.Core` | `delete_resource_attempt/3`, `delete_resource_accesses_by_section_and_user/2`, `update_resource_accesses_by_section_and_user/4` | `update_resource_access/2` (roll-up, grading, metrics), `track_access`, reads |
| `Oli.Delivery.Attempts.ManualGrading` | `apply_manual_scoring/3`, `resolve_stale_attempt/2` | reads |
| `Oli.Delivery.Transfer` | `transfer_enrollment/…` | reads |
| `Oli.Delivery.Paywall` | `create_or_update_discount`, `create_discount`, `update_discount`, `delete_discount`, `create_payment_codes`, `transfer_payment_codes` | `create_payment/1`, `update_payment/2` (providers, redemption, tests), `create_pending_payment`, `redeem_code`, `update_payments_for_enrollment/3` (composed by the transfer), reads |
| `Oli.Delivery.Certificates` | the tab writes (moved out of the components) | `create/1`, `update_certificate/2` (creation, copy, ingest, purge), reads |
| `Oli.Delivery.GrantedCertificates` | `update_granted_certificate/2` for decisions (removed; test fixtures use `update/2`) | `create_granted_certificate/2` (qualification worker; the facade composes it with its own actor), `update/2`, `generate_pdf/1`, `update_granted_certificate_with_distinction/2` |
| `Oli.Clickhouse.AdminOperations` | `record_audit` and the outcome recording | `start` logic moves behind the facade; progress, capabilities, PubSub stay |
| `Oli.Analytics.Backfill`, `Backfill.Inventory` | `schedule_backfill`, `schedule_run`, `cancel_run`, `delete_run` (both) | `transition_to/3` and `transition_run/3` stay, and call the facade's outcome recorder for terminal statuses (section 4.6); pause, resume, retry, settings |

`Sections.enroll/4`, `Paywall.create_payment/1`, `update_payment/2`, `Certificates.create/1`, `update_certificate/2`, `GrantedCertificates.create_granted_certificate/2`, and `Core.update_resource_access/2` stay public as generic writers. The final caller inventory greps every use and classifies each.

### 3.2 Responsibilities

- **Facade:** owns the transaction (or joins the caller's: the LTI launch, the invitation acceptance Multis), locks, the before-state read, the diff, event construction, and safe errors. Adds no authorization. Guarantees integrity: every row it writes belongs to the section, product, post's section, or run it received; otherwise it returns `:not_found` (for example a discount of another product, an enrollment of another section, a post of another section, a logo field that is not `logo1`..`logo3`).
- **Private modules:** the moved writes, unchanged except for taking the transaction from the facade and the integrity checks.
- **Domain modules:** reads, learning and automatic paths, creation helpers, and system-derived writes.
- **Transport:** builds the `Context` from its assigns (never from client parameters), calls the facade, and runs broadcasts, emails, PDF and qualification jobs that are not part of the command, cache invalidation, and redirects after commit. Every caller handles non-changeset errors with a flash (to the parent for components) and renders failed controls from the saved value.

### 3.3 Restricted generic writers

- `Sections.update_section/2`: `SectionFields.open/0` becomes empty and is removed; payment, pricing, and certificate columns join the audited set, so the generic writer rejects them with `:protected`. The classification test keeps four sets (audited, LMS-supplied, system-derived, and nothing open).
- `Sections.update_enrollment/2`: rejects `status` and `context_roles` with `:protected`; `state` and navigation fields stay.
- `Collaboration.update_post/2` becomes an owner-edit writer that casts only the content and the `anonymous` flag the edit form offers; status goes through `moderate_post/4`. Client attributes never reach `status`, `user_id`, `section_id`, or thread fields.
- `Accounts.update_user/2` rejects `preferences` with `:protected`; `update_author/2`, which accepted only preferences, is removed with `Author.unprotected_changeset/2`.
- A test per writer covers the rejection.

## 4. Interfaces & Signatures

Commands follow the PR-02 shape: a wrapper that owns the transaction and returns `{:error, :nested_transaction}` inside one, plus a `*_multi` variant only where a caller composes it (LTI launch, invitation acceptance, ingest is not affected). Function-style transactions append with `Auditing.build/2` and `Auditing.insert/1` or `insert_all/1`, rolling back on error. Every command calls a raw write and then records; side effects run after commit.

```elixir
@type command_error ::
        :invalid_request | :not_found | :nested_transaction | :protected | :not_latest
        | Ecto.Changeset.t() | Oli.Auditing.Error.t() | term()
```

### 4.1 Enrollment and invitations (`Oli.Delivery.Sections.Audited`)

```elixir
@spec invite_to_section(Context.t(), Section.t(), [String.t()], :student | :instructor) :: {:ok, map()} | {:error, command_error()}
@spec accept_invitation(Context.t(), Section.t(), User.t()) :: {:ok, Enrollment.t()} | {:error, command_error()}
@spec accept_invitation_multi(Ecto.Multi.t(), Context.t(), Section.t(), User.t()) :: Ecto.Multi.t()
@spec reject_invitation(Context.t(), Section.t(), User.t()) :: {:ok, Enrollment.t()} | {:error, command_error()}
@spec create_section_invite(Context.t(), Section.t(), map()) :: {:ok, SectionInvite.t()} | {:error, command_error()}
@spec delete_section_invite(Context.t(), Section.t(), pos_integer()) :: {:ok, SectionInvite.t()} | {:error, command_error()}
@spec change_enrollment_role(Context.t(), Section.t(), pos_integer(), atom()) :: {:ok, Enrollment.t()} | {:error, command_error()}
@spec suspend_enrollment(Context.t(), Section.t(), pos_integer()) :: {:ok, Enrollment.t()} | {:error, command_error()}
@spec reinstate_enrollment(Context.t(), Section.t(), pos_integer()) :: {:ok, Enrollment.t()} | {:error, command_error()}
@spec provision_lti_enrollment(Context.t(), Section.t(), User.t(), [atom()]) :: {:ok, Enrollment.t() | :suspended} | {:error, command_error()}
@spec self_enroll(Context.t(), Section.t(), User.t()) :: {:ok, Enrollment.t()} | {:error, command_error()}
@spec set_certificate_enabled(Context.t(), Section.t(), boolean()) :: {:ok, Section.t()} | {:error, command_error()}
```

- Every enrollment command locks the existing enrollment rows it changes (`FOR NO KEY UPDATE`, in ID order), reads status and roles under the lock, writes, reads them again, and records only when something changed. The section row is not locked, so launches of different learners do not wait for each other; the unique index on `(user_id, section_id)` serializes concurrent creations. Email invitations use the enrollment as entity; invitation links use the `:invitation` entity. Scenarios and automation setup use `enroll_users/4`. Bulk invitations lock the existing enrollments of the submitted emails in ID order, deduplicate emails, and insert all events with one `insert_all`.
- `invite_to_section`: one transaction for accounts (composing PR-03's `invite_users_multi`), enrollments, token rotation, and events; emails are sent after commit. Re-inviting a pending, rejected, or suspended learner records `invitation_created` with the status change. The token is never recorded.
- `provision_lti_enrollment` joins the launch transaction (`*_multi` style); actor `provider_provisioning`, affected = the launching user; it keeps today's suspension skip and role replacement, and records `enrollment_changed` or `instructor_access_changed` only for a new enrollment or a role or status change.
- `self_enroll`: actor = the learner (`for_actor(user, source: :ui)`), records only creation or a status change.
- Role mapping: a change that adds or removes the instructor role records `instructor_access_changed`; any other role or status change records `enrollment_changed`.
- `set_certificate_enabled` locks the section, writes the column, and records `certificate_settings_changed` (section scope, entity `:section` or `:product` by type) through the settings command; an unchanged value records nothing.

### 4.2 Post moderation (`Oli.Resources.Collaboration.Audited`)

```elixir
@spec delete_post(Context.t(), Section.t(), pos_integer(), keyword()) :: {:ok, non_neg_integer()} | {:error, command_error()}
@spec moderate_post(Context.t(), Section.t(), pos_integer(), :approved | :archived) :: {:ok, Post.t()} | {:error, command_error()}
```

- The command loads the post with `section_id` equal to the section received (otherwise `:not_found`), locks it and, for a cascade, the affected rows in ID order, applies the existing deletion rule (`cascade: true` for `delete_posts` callers, `false` for `soft_delete_post` callers, which keep `authorized_to_delete?` inside the transaction as today), and records one event: `thread_deleted` for a root post deleted with its replies, `post_deleted` otherwise (a reply, or a root post deleted alone), with `cascade_count` = replies changed beyond the post and `reply_ids` = their IDs (at most 1,000, then `reply_ids_truncated`), so the deletion of a reply removed with its parent can be traced to its event. A post already deleted records nothing. The post author is `affected_user_id`; a self-deletion has the same person as actor and affected person. The message body is never recorded.
- `moderate_post` records `post_moderated` with status before and after; an unchanged status records nothing. Every event carries `post_kind` (`discussion` or `note`, decision D9). Rejection is `delete_post` with `moderation: "rejected"` in details.
- Broadcasts run after commit.

### 4.3 Learner interventions (`Oli.Delivery.Attempts.Audited`)

```elixir
# attempt_target :: %{user_id: pos_integer(), resource_id: pos_integer(), attempt_guid: String.t()}
@spec delete_attempt(Context.t(), Section.t(), attempt_target(), pos_integer() | nil) :: {:ok, ResourceAccess.t()} | {:error, command_error()}
@spec override_score(Context.t(), Section.t(), pos_integer(), pos_integer(), map()) :: {:ok, ResourceAccess.t()} | {:error, command_error()}
@spec apply_manual_scoring(Context.t(), Section.t(), map(), map()) :: {:ok, [String.t()]} | {:error, command_error()}
@spec resolve_stale_attempt(Context.t(), Section.t(), map()) :: {:ok, ResourceAccess.t()} | {:error, command_error()}
@spec submit_attempt_for_learner(Context.t(), Section.t(), attempt_target(), String.t()) :: {:ok, term()} | {:error, command_error()}
@spec merge_progress(Context.t(), pos_integer(), pos_integer()) :: {:ok, non_neg_integer()} | {:error, command_error()}
@spec transfer_enrollment(Context.t(), Section.t(), pos_integer(), Section.t(), pos_integer()) :: {:ok, Enrollment.t()} | {:error, command_error()}
```

- `delete_attempt` keeps today's transaction (access lock, latest-attempt check, dependent deletes, access recompute) and appends `resource_attempt_deleted` with the current details inside it. The attempt GUID must belong to the section, learner, and resource the view shows (integrity, see P5). The legacy adapter clause is removed.
- `override_score` locks the resource access, records `learner_score_overridden` (score and `out_of`), and runs the qualification check after commit.
- `apply_manual_scoring` appends one `manual_scoring_applied` per scored part attempt (entity `:part_attempt`) inside the existing transaction, with score and `out_of` before and after. It returns the errors it ignores today (`restore_original_responses`, `maybe_finalize_resource_attempt`), so a failed roll-up rolls back with no event (P6). The grade passback job stays inside the transaction, as today.
- `resolve_stale_attempt` records `stale_attempt_resolved` and `submit_attempt_for_learner` records `attempt_submitted_for_learner`, both with the resource score, `out_of`, and the page attempt state before and after (D2).
- `override_score` writes only the score and `out_of`; the view passed every form parameter to `ResourceAccess.changeset/2`, which also casts the learner, section, resource, and access count.
- `merge_progress` takes the two enrollment IDs, locks both enrollments and the two learners' resource accesses in the section, plans the merge again with the public read module `Oli.Delivery.Attempts.ProgressMergePlan` (which the view also uses for the preview, so a stale preview is never applied), applies today's updates without `{:ok, _} =` matches, and records one `learner_progress_merged` per merge (decided with the owner on 2026-12-02): entity the target enrollment, the other account as a `source` user reference, and details `source_enrollment_id`, `page_count`, and `pages`, a map by resource ID of what happened to each page (`reassigned` with the access, score, and `out_of`; `score_copied` with both accesses, score before and after, `out_of`, and `attempts_moved`), at most 80 pages with `pages_truncated` so the 16 KiB details cap never blocks a merge. A merge that changes no page records nothing.
- `transfer_enrollment` checks that the target section is one the view lists for the source section (`Oli.Delivery.Transfer.transfer_target?/2`: another section of the same base project with compatible publications), keeps today's single transaction (state copy, payment move, target progress deleted, source progress moved), locks both enrollments in ID order (a missing enrollment, or the source enrollment as its own target, is `:not_found`), and records one `enrollment_transferred` (D3): scope = the target section, affected = the target learner, references to the source learner and source section, details `moved_count`, `deleted_count`, and `payment_moved`. The payment's ID and provider data are never recorded, and no separate payment event is written.

### 4.4 Payments (`Oli.Delivery.Paywall.Audited` and the section settings command)

```elixir
@spec save_discount(Context.t(), {:product, Section.t()} | {:institution, Institution.t()}, map()) :: {:ok, Discount.t()} | {:error, command_error()}
@spec delete_discount(Context.t(), {:product, Section.t()} | {:institution, Institution.t()}, pos_integer()) :: {:ok, Discount.t()} | {:error, command_error()}
@spec generate_payment_codes(Context.t(), String.t(), integer(), keyword()) :: {:ok, [Payment.t()]} | {:error, command_error()}
@spec transfer_payment_codes(Context.t(), Section.t(), pos_integer() | String.t()) :: {:ok, non_neg_integer()} | {:error, command_error()}
@spec bypass_payment(Context.t(), Section.t(), pos_integer(), integer() | nil) :: {:ok, Payment.t()} | {:error, command_error()}
@spec invalidate_payment(Context.t(), Section.t(), pos_integer(), integer() | nil) :: {:ok, Payment.t()} | {:error, command_error()}
```

- `Sections.Audited.update_section_settings/4` records `payment_settings_changed` for `Fields.payment_settings()` keys and `pricing_changed` for `amount` (with currency), in the same transaction as the other settings families, entity `:section` or `:product` by type.
- `save_discount` and `delete_discount` load the discount within the received product or institution, lock it, and record `discount_changed` (type, percentage, amount, `bypass_paywall`; creation without empty fields; deletion as a removal).
- `generate_payment_codes` keeps today's product slug lookup and batch-size errors, and records one `payment_codes_generated` with `code_count`, entity `:payment_code_batch` (the operation ID); the codes are returned to the caller and never recorded or logged. The API passes the matched key as `api_key:` (D6).
- `transfer_payment_codes` verifies that the target product is one the source may transfer to (another product of the same base project, as the UI lists; otherwise `:not_found`), moves every payment of the product, as before (in practice its payment codes), and records one `payment_codes_transferred`: entity the source product, the target product as a `destination` reference, and `transferred_count`. Moving none records nothing (P8).
- `bypass_payment` takes the enrollment ID from the socket's enrollment, locks it within the section (otherwise `:not_found`), and records `payment_status_changed` (type of the active payment, usually none, to `bypass`), with the learner as affected person. `bypassed_by_user_id` and `invalidated_by_user_id` keep today's value from the socket (the signed-in user, or the author when there is none), never from client parameters (P2).
- `invalidate_payment` locks the enrollment within the section and its active payment, and records `payment_status_changed` (the payment's type to `invalidated`); without an active payment it is `:not_found`.
- Provider identifiers, payloads, codes, and the certificate GUID and URL are never recorded (already excluded in `fields.ex`).

### 4.5 Certificates (`Oli.Delivery.Certificates.Audited`)

```elixir
@spec save_certificate_settings(Context.t(), Section.t(), map(), [atom()]) :: {:ok, Certificate.t()} | {:error, command_error()}
@spec remove_certificate_logo(Context.t(), Section.t(), :logo1 | :logo2 | :logo3) :: {:ok, Certificate.t()} | {:error, command_error()}
@spec decide_certificate(Context.t(), Section.t(), pos_integer(), :create | :edit | :pending, :earned | :denied, keyword()) :: {:ok, GrantedCertificate.t()} | {:error, command_error()}
```

- `save_certificate_settings` locks the section row (the certificate has no unique index on `section_id`, so the section serializes its writers), reads the section's certificate or inserts one, writes only the fields the tab offers (thresholds or design; any `section_id` from the client is ignored), and records `certificate_settings_changed`; logos are `:secret` in `Fields.certificate_settings/0`, so they record only that they changed. Today's overwrite of `title` and `description` from the section on every threshold save is kept but records only real changes. A design save without a certificate keeps today's result: the required-field errors, with nothing written.
- `remove_certificate_logo` writes only that logo field on the persisted row; unsaved form changes are not persisted and stay in the form, and a field other than `logo1`..`logo3` is `:invalid_request` (P7).
- `decide_certificate` takes the branch each caller takes today (owner decision 2026-12-03: keep today's behavior): `:create` composes `GrantedCertificates.create_granted_certificate/2` (no email) with `issued_by` and `issued_by_type` from the Context's account, which the component builds with today's rule (the session's author, otherwise its user); `:edit` sets the state with a new GUID, no URL, and the email marked as not sent, and schedules the PDF when approved unless `generate_pdf?: false` (the Scenario directive, which never scheduled it); `:pending` changes only the state and schedules the PDF when approved. Edits and pending decisions lock the student's granted certificate of the section's certificate (otherwise `:not_found`). The PDF job is inserted in the same transaction. It records `certificate_decision_changed` (owner decision 2026-12-03: one event for every instructor decision) with the decision-maker as actor and the learner as affected person; a write that leaves `state` and `with_distinction` unchanged records nothing. System actors are `:invalid_request`. Fixed per D8 (owner decision 2026-12-03): the pending branch requires a persisted pending certificate, otherwise `:invalid_request`; a crafted `current_state` of `pending` used to deny a decided certificate without invalidating its PDF.
- Automatic qualification composes `GrantedCertificates.create_granted_certificate/2` directly and records nothing.

### 4.6 ClickHouse administration and backfills

```elixir
# Oli.Clickhouse.Audited
@spec start_operation(Context.t(), Author.t(), :setup | :migrate_up | :migrate_down) :: {:ok, map()} | {:error, command_error()}

# Oli.Analytics.Backfill.Audited
@spec schedule_backfill(Context.t(), Author.t(), map() | keyword()) :: {:ok, BackfillRun.t()} | {:error, command_error()}
@spec schedule_inventory_run(Context.t(), Author.t(), map() | keyword()) :: {:ok, InventoryRun.t()} | {:error, command_error()}
@spec cancel_inventory_run(Context.t(), InventoryRun.t()) :: {:ok, InventoryRun.t()} | {:error, command_error()}
@spec delete_backfill_run(Context.t(), BackfillRun.t()) :: {:ok, BackfillRun.t()} | {:error, command_error()}
@spec delete_inventory_run(Context.t(), InventoryRun.t()) :: {:ok, InventoryRun.t()} | {:error, command_error()}
@spec record_transition(BackfillRun.t() | InventoryRun.t(), previous_status :: atom() | nil, keyword()) :: :ok | {:error, command_error()}
```

- **Admin operations.** `start_operation` takes the author as well as the Context, because the admin check and the operation's `initiated_by_id` and `actor_name` need the account; an author who is not the Context's account is `:invalid_author`, as a missing author is today. It keeps today's admin and capability checks, inserts `clickhouse_schema_change_requested` (source `:ui`, same details) and only then starts the task; an insert failure returns the error and starts nothing. The task receives `Context.to_job_args/1` and records `clickhouse_schema_change_finished` (`succeeded` or `failed`) with `Context.from_job_args/1` (actor = initiating author, source `:job`, parent = the initiation operation) before broadcasting the finish. The outcome's `result_summary` is a bounded code (`setup_failed` or `migration_failed` for a task that returns an error, `exception` for one that raises), never the error text, which can contain SQL, hosts, or account names; `clickhouse_unreachable` stays a capability error that starts nothing, since the tasks do not report it apart from other failures. If the outcome insert fails, the failure is logged with the error code only and broadcast as today; the operation's result does not change. `AdminOperations` keeps the kinds and the PubSub topic; the start, execution, and finish moved into the facade's private module unchanged.
- **Context storage for runs.** `schedule_*` store `Context.to_job_args/1` in the run's `metadata["audit_context"]` and record `clickhouse_backfill_scheduled` in the scheduling Multi (run kind, target table, format, dry run; never `s3_pattern` values with credentials, `clickhouse_settings`, SQL, or manifest URLs). Every terminal transition rebuilds the context with `from_job_args/1`, so the worker, the status poll that runs in an admin's LiveView, and boot recovery all name the initiating author with source `:job`, without a query. A run without stored context (scheduled before deployment) records `scheduled_maintenance`.
- **Scheduling takes the author.** As in `start_operation`, `schedule_*` take the author as well as the Context (the run's `initiated_by_id` needs the account); an author who is not the Context's account is `:invalid_author`. Cancel and delete accept only author contexts.
- **Terminal outcomes.** Every run write (`Backfill.update_run/3`, which `transition_to/4` and the optimization steps use, and `Inventory.transition_run/4`, `update_run/2`, and `recompute_run_aggregates/2`, which derives most inventory terminal statuses from the batches) locks the run's previous status and calls `record_transition` in the same transaction. Entering `completed` records `succeeded`, entering `failed` records `failed`, a run that already had the status records nothing, and `cancelled` records no outcome. An outcome that cannot be recorded rolls the transition back. Rules:
  - A manual backfill or inventory orchestration attempt that fails and will be retried does not record an outcome: the worker passes `final_attempt: job.attempt >= job.max_attempts`; intermediate failures keep writing `:failed` to the run as today, without an event. A later success records `succeeded`.
  - An inventory run records each entry into a terminal status; a human batch retry that revives a failed run and then completes records a later `succeeded` (pausing and retrying themselves record nothing).
  - Cancellation records `clickhouse_backfill_canceled` in the cancel transaction (the human actor) and no separate outcome.
  - Errors are bounded codes: `query_failed` or `optimization_failed` for a manual backfill, `batch_failed` or `orchestration_failed` for an inventory run.
- `cancel_run` moves its broadcasts after commit: `cancel_batch/2`, `transition_batch/4`, `transition_run/4`, and `recompute_run_aggregates/2` take `notify: false`, and the command broadcasts each cancelled batch and the run after commit.
- New events (section 4.8): `clickhouse_backfill_scheduled`, `clickhouse_backfill_canceled`, `clickhouse_backfill_deleted`, `clickhouse_backfill_finished`, entity `:clickhouse_backfill_run` (ID `backfill_run:<id>` or `inventory_run:<id>`) with details `run_kind` (`backfill` or `inventory`), `target_table`, `format`, `dry_run`, and `error_code` on a failure.

### 4.7 Preferences (`Oli.Accounts.Audited`)

```elixir
@spec update_preferences(Context.t(), User.t() | Author.t(), map()) :: {:ok, User.t() | Author.t()} | {:error, command_error()}
@spec update_timezone(Context.t(), [User.t() | Author.t()], String.t()) :: {:ok, [User.t() | Author.t()]} | {:error, command_error()}
@spec update_cookie_consent(Context.t(), User.t(), [map()]) :: {:ok, non_neg_integer()} | {:error, command_error()}
```

- Locks the account row, reads the persisted preferences, writes only the submitted keys of `Fields.preferences()` (unknown keys are rejected), and records `preferences_changed` with the changed keys; an unchanged value records nothing, so navigation that re-sends the same flag records nothing. The actor is the account holder; source `:ui` or `:api`.
- `update_timezone` writes the user and author accounts of the session in one transaction, one event per account changed. The Context belongs to one of the accounts; each event names its own account as the actor, under the Context's operation.
- Callers that ignored or crashed on a failed write (the admin project-list flags, the settings page) keep the previous value or show a flash; the outline toggle ignores the result, as before. The API returns its existing 500 response for an unknown key.
- `update_cookie_consent(ctx, user, cookies)` (users only, as today) locks the user's consent rows, upserts only the known consent cookie names (`_cky_opt_in`, `_cky_opt_choices`, `_cky_opt_in_dismiss`; any other submitted name is ignored), and records `preferences_changed` with a `cookie_consent` change: the accepted categories before and after, parsed from `_cky_opt_choices` as a sorted list of the keys set to true, without a fixed list of categories, so a new category in the banner needs no code change (a new cookie name would). Expiration renewals and unchanged choices record nothing. `cookie_consent` is listed in `Fields.not_secret/0`: it holds category names only. A failed write returns a 500 JSON response instead of raising. The sign-in sync in `UserAuth.maybe_sync_cookie_preferences` keeps writing directly and records nothing.

### 4.8 Catalog, field policy, and context changes

- New events: `invitation_revoked` (enrollment family); `enrollment_transferred` (learner intervention family, entity `:enrollment`, reference roles `source_user` and `source_section`); `clickhouse_backfill_scheduled`, `clickhouse_backfill_canceled`, `clickhouse_backfill_deleted` (author actors), and `clickhouse_backfill_finished` (outcomes `succeeded` and `failed`, actor kinds `[:author, :system]`) in the administrative operations family, entity `:clickhouse_backfill_run`.
- `clickhouse_admin_operation_initiated` becomes `clickhouse_schema_change_requested`, with migration `20261203182252_rename_clickhouse_admin_operation_events` renaming its stored version 1 and 2 rows (and `down/0` restoring them before any rollback of `20261030155349`); the never-emitted `clickhouse_admin_operation_outcome` becomes `clickhouse_schema_change_finished` with outcomes `[:succeeded, :failed]` (owner decision 2026-12-03). The never-emitted `administrative_operation` event is removed, `learner_attempt_reset`, `manual_grade_changed`, and `learner_regraded` are removed, and `learner_progress_restored` becomes `learner_progress_merged` (D2). The `administrative_operation` entity type is removed with it, since no other event uses it. Names never emitted are removed from `released_event_names.txt` too, as PR-04 and PR-05 did.
- New system actor `api_client` (D6); `payment_codes_generated` admits it and the `credential` reference role (owner decision 2026-12-03: reference roles name the relationship, not the record type). `payment_code_administered` becomes `payment_codes_generated` and `payment_codes_transferred` (`destination` reference role), and `entitlement_changed` becomes `payment_status_changed`; none was ever written, so the old names are removed.
- The `discussion` family becomes `post`; its details gain `post_kind`, `reply_ids`, `reply_ids_truncated`, and `moderation`; `enrollment_transferred` has the details `moved_count`, `deleted_count`, and `payment_moved`, and `learner_progress_merged` the details `source_enrollment_id`, `page_count`, `pages`, and `pages_truncated`, both with the `source` reference role; `preferences` change fields gain `cookie_consent` (accepted categories only), with `Oli.Consent.CookiesConsent` added to `Fields.schema_sources/0`; `payments` details gain `transferred_count`; `administrative_operations` details gain `run_kind`, `target_table`, `format`, `dry_run`, `error_code`.
- `Oli.Auditing.LegacyAdapter` loses its last clause and is removed with `Auditing.log_admin_action`, `capture/4`, and `capture!/4`, which nothing else uses; its tests move to the facades. `released_event_names.txt` admits comment lines, and one documents why the written `clickhouse_admin_operation_initiated` left it. The `audit_log_migration_rehearsal.exs` expectation keeps the old name: it rehearses only `20261030155349`, which still produces it.
- `SectionFields.open/0` removed; `audited/0` gains the payment, pricing, and certificate columns.
- The certificates family admits the `:section` and `:product` entities, for `certificate_enabled`.
- `certificate_granted` and `certificate_revoked`, never written, become `certificate_decision_changed` (owner decision 2026-12-03); the old names are removed.
- Regenerate `docs/design-docs/audit-log-events.md` at every checkpoint that changes the catalog.

## 5. Data Flow & Edge Cases

Main flow: the transport builds `Context.for_actor(actor, source: :ui | :api | :scenario)` (or `for_system/2`); the facade opens or joins the transaction, locks, reads the before-state, runs the moved write, diffs under the field policy, appends events (any failure rolls everything back), and the transport runs emails, broadcasts, jobs that are not part of the command, and redirects after commit.

| Situation | Required result |
| --- | --- |
| Audit insert failure | Mutation rolled back; flash; controls render the saved value |
| LTI launch of an already enrolled learner with the same roles | No event |
| LTI launch of a suspended learner | Skipped as today; no event |
| Bulk invitation with duplicate or already-enrolled emails | One event per person whose enrollment changed |
| Student deletes own post | `post_deleted`, actor = affected person = the student |
| Instructor deletes a root post with replies | One `thread_deleted` with `cascade_count` |
| Post of another section sent by the client | `:not_found`; nothing written |
| Manual scoring whose roll-up fails | Rolled back; no event |
| Attempt GUID of another learner or resource | `:not_found`; nothing written |
| Discount ID of another product | `:not_found` |
| Bypass with a client-supplied enrollment ID | Ignored; the socket's enrollment is used |
| Payment codes generated | One event with the count; no code in the event, log, or error |
| Certificate threshold save with unchanged values | No event |
| Logo removal with unsaved design edits | Only the logo changes |
| Automatic qualification, PDF, or email | No event |
| ClickHouse operation fails | `failed` outcome with an error code; no SQL or host in the event |
| Node restarts during a ClickHouse operation or a backfill | Only the initiation or scheduling event remains |
| Backfill attempt fails and Oban retries | No outcome event until the last attempt or a success |
| Status poll completes a run while another admin views the page | Outcome names the initiating author, source `:job` |
| Run scheduled before deployment | Outcome with `scheduled_maintenance` |
| Preference toggled to its current value | No event |
| Sign-in syncs cookie preferences | No event |
| Learner changes cookie consent categories | `preferences_changed` with the categories before and after |
| Consent submitted with an unknown cookie name | That cookie is ignored; nothing recorded for it |
| Enrollment transfer | One `enrollment_transferred` in the target section with counts and `payment_moved` |

**Behavior changes callers will see:** the audited writes fail when the audit insert fails; `update_section/2` rejects payment, pricing, and certificate keys; `update_enrollment/2` rejects status and roles; `update_post/2` no longer changes status; invitation emails are sent after commit; bulk invitations, bypass and invalidation, discount writes, certificate tab saves, progress restoration, and the timezone update become transactional or lock their rows; payment-code transfer moves payments only to an allowed product (P8); the consent endpoint ignores unknown cookie names; ClickHouse initiation is written before the task and its failure starts nothing.

## 6. Test Plan

Same policy as PR-03 to PR-05: each command gets tests of its mutation-and-event transaction; every migrated caller (LiveView, controller, API, worker, Scenario directive, seeder, automation) gets a test asserting its event, actor, and source with `assert_audited/2` or `audit_events/2`, added to the existing test that exercises the path. Paths that must record nothing get an explicit `audit_events(...) == []` scoped to their entities. Rollback tests use `reject_audit_inserts/0` (`async: false`, `capture_log`) and assert `{:error, %Oli.Auditing.Error{code: :insert_failed}}`; each facade has one `invalid_audit_context/1` test asserting `{:error, %Ecto.Changeset{valid?: false}}` with nothing written; actor-versus-affected tests use two records that must name the same person; each new test is confirmed red by temporarily breaking the recording.

- Unit:
  - `SectionFields` with no open set; the four restricted writers' rejections.
  - Enrollment writer outcome classification (created, role changed, status changed, unchanged) for both enroll forms.
  - Backfill outcome rule: intermediate failure, last-attempt failure, success after failure, repeated terminal transition, cancel, missing stored context.
  - Error-code mapping for ClickHouse errors containing SQL, hosts, and credentials.
  - Catalog examples and contracts for new and changed events; field-policy drift; `released_event_names.txt`.
- Integration, per block:
  - **Enrollment:** bulk invitation (new, pending, rejected, suspended, enrolled, duplicates), acceptance through the three paths and SSO, rejection, invitation links, role change granting and removing instructor, suspension and reinstatement, LTI launch (new, same roles, changed roles, suspended), self-enrollment and guest enrollment, Scenario directives, automation setup, rollback.
  - **Discussions:** self-deletion, moderator deletion, thread cascade, approve, archive, unarchive, reject, dashboard moderation, directed-discussion API, cross-section post, Scenarios; post creation and reactions record nothing.
  - **Interventions:** attempt deletion (legacy adapter test moved), score override, manual scoring with several parts, roll-up failure rollback, stale attempt resolution, instructor submit, progress restoration, enrollment transfer; student submission and automatic scoring record nothing.
  - **Payments:** settings forms with payment and price changes, discounts for products and institutions, code generation from the view, the GET download, and the API, code transfer, bypass and invalidation; learner payment and redemption record nothing; no code in any event or log.
  - **Certificates:** toggle, thresholds, design, logo removal, Scenario, decisions through the three component branches and the Scenario; qualification worker, PDF, and mailer record nothing.
  - **ClickHouse:** initiation with success and failure in `:sync` mode, initiation audit failure starts nothing, backfill and inventory scheduling, cancel, delete, worker success, last-attempt failure, intermediate failure without event, poll-driven completion, no credentials or SQL in events.
  - **Preferences:** settings page, timezone for author and user, math previews, API, admin flags with repeated navigation, outline toggle, cookie consent from the banner and the preferences page (changed, unchanged, unknown name); sign-in sync records nothing.
  - The regression command in `plan.md` phase 6, plus the test files listed in section 2.1's sources.
- Manual checks: Boundary forbidden-reference check for each new facade; latency at checkpoint I (bulk invitation of 200 emails, LTI launch, manual scoring of a multi-part attempt, progress restoration of a large change list, payment code generation of a full batch, preference toggle); full `mix test` with the leak check.

Database safety: `mix test` targets `oli_test` after checking `DATABASE_URL` is unset. One migration replaces the event names in `audit_events_v2_learner_check` and `audit_events_v2_progress_restore_check` (D2); it runs against `oli_dev` only with owner approval and a prior `pg_dump -Fc` backup under `~/db_backups/`.

## 7. Risks & Open Questions

- Risks:
  - **Size.** Five new facades, two extended facades, many LiveViews, and the LTI launch path. Checkpoints A to I keep review incremental; checkpoint order follows the story's priority.
  - **LTI launch latency and locking.** The launch adds an enrollment lock and a before-state read on every launch; measured at checkpoint I.
  - **Generic writers.** `Sections.enroll/4`, `create_payment/1`, `update_payment/2`, `Certificates.create/1`, `create_granted_certificate/2`, and `update_resource_access/2` stay public; the final caller inventory greps every use.
  - **Outcome attribution from the poll.** Terminal transitions found by a LiveView poll are recorded with the stored initiator context, not the viewing admin.
  - **TRIAGE-2569:** the ClickHouse, backfill, discount, and restore views are under `/admin` and inherit it.
- Pre-existing defects found in the caller inventory on 2026-12-01 (P1, P2, P3's invite authorization, and P7's toggle read in the code; each is confirmed with a temporary test before its fix or ticket; owner decides fix here or TRIAGE, decision D8):
  - **P1.** `CollabSpaceView` moderation handlers act on any client post ID without checking the instructor role or the post's section, and `edit_post` passes client attributes (including `status`, `user_id`, `section_id`) to the changeset. The facade's section integrity check and the content-only owner writer close the cross-section and field cases; the missing instructor check remains a caller defect.
  - **P2.** `bypass_payment` takes `enrollment_id` and `bypassed_by_user_id` from client parameters, and neither handler checks the admin role server-side. The facade ignores the client values; the missing admin check remains a caller defect.
  - **P3.** `InviteController.create_bulk` has no instructor or admin check (any signed-in user of the section can invite instructors); `maybe_accept_pending_enrollment` and the invitation page can return a suspended enrollment to enrolled.
  - **P4.** Self-enrollment and guest enrollment re-enroll a suspended learner.
  - **P5.** `StudentResourceView` deletes and submits client-chosen attempt GUIDs without checking the learner and resource shown; the facade's integrity check closes it.
  - **P6.** `apply_manual_scoring` ignores roll-up and response-restore errors; the command returns them.
  - **P7.** `toggle_certificate` has no read-only guard; `ThresholdsTab` takes `section_id` from a hidden field; `remove_logo` persists pending edits and takes the field from the client. The facade closes the section and field cases; the read-only guard remains a caller defect.
  - **P8.** Payment code views and downloads check no product access; `download_codes` creates codes on a GET; `transfer_payment_codes` moves every payment of the product to a client-chosen product.
  - **P9** (found at checkpoint C2). `TransferEnrollment` takes the target section and student IDs from the client without checking them against the sections it lists, so a crafted event replaces the progress of a learner in any section, or names the source enrollment as its own target, which deletes the learner's progress.
  - **P10** (found at checkpoint C2). `RestoreUserProgress` commits the change list of an earlier preview with `{:ok, _} =` matches, so a page the target opened in between crashes the view on the unique index.
- Owner decisions (2026-11-30 and 2026-12-01, scope check):
  - A learner's own payment and code redemption record nothing; only an instructor's or admin's bypass and invalidation are manual entitlements.
  - LTI launch enrollments use the system actor `provider_provisioning` with the learner as affected person; self-enrollment uses the learner as actor.
  - Asynchronous outcomes (ClickHouse operations and backfills) name the initiating author with source `:job`; a failure is recorded only when terminal.
  - The MER-6116 Jira description is not modified.
- Owner decisions (2026-12-01, design review):
  - **D1 (decided 2026-12-01). Facade topology** as in section 3.1: five new facades by owning context, plus `Sections.Audited` and `Accounts.Audited` extended.
  - **D2 (decided 2026-12-01, names revised the same day). Instructor scoring actions.** No instructor attempt-reset or regrade feature exists. Each scoring action records its own event: the page score override `learner_score_overridden`, manual scoring of a part `manual_scoring_applied`, the stale attempt resolution (`ScoringLive`) `stale_attempt_resolved`, and the submission of a student's open attempt (`StudentResourceView`) `attempt_submitted_for_learner`. `manual_grade_changed`, `learner_regraded`, and `learner_attempt_reset`, never emitted, are removed; this PR adds no reset feature. The progress restoration records `learner_progress_merged` instead of `learner_progress_restored`: it brings into a student's account, page by page, the progress the student made with another of their accounts, and never overwrites what the account already has. A migration replaces the names in `audit_events_v2_learner_check` and `audit_events_v2_progress_restore_check`, so the database still requires the section, the affected learner, and, on the page-scoped events, the resource.
  - **D3 (decided 2026-12-01). Enrollment transfer** (admin action that moves one learner's progress and payment to another enrollment and deletes the target's progress) records one new event, `enrollment_transferred`, in the learner intervention family: scope = the target section, affected = the target learner, references to the source learner and section, details with the counts moved and deleted and `payment_moved`. No separate payment event.
  - **D4 (decided 2026-12-01). Backfill events** as four new events in the administrative operations family (section 4.6), and the outcome rules of section 4.6.
  - **D5 (decided 2026-12-01). Technical enrollments.** The hidden instructor created when an admin enters a section, and the author's preview enrollment in a template, record nothing.
  - **D6 (decided 2026-12-01). API client actor.** The payments API authenticates an API key with no account. A new system actor `api_client` records its code batches, with the API key as a `credential` reference (type `:api_key`, its ID and `hint` as the label; never the key or its hash). The key validation returns the matched key record instead of a boolean so the controller can build the context.
  - **D7 (decided 2026-12-01). Preferences.** Every account-holder change of a `Fields.preferences()` key records `preferences_changed`, including the outline panel toggle and the admin project-list flags; unchanged values record nothing. Cookie consent changed by the learner (banner or preferences page) is a persisted preference and records `preferences_changed` with the accepted categories; the sign-in sync records nothing (section 4.7).
  - **D8 (decided 2026-12-01; P9 and P10 added 2026-12-02). Pre-existing defects P1 to P10.** Fixed in this PR through the facade integrity checks, as part of the commands: P1's cross-section and client-field cases, P2's client parameters, P5, P6, P7's hidden `section_id` and logo removal, P8's transfer target and scope, P9, and P10. Sent to TRIAGE tickets, because they decide who may act and facades do not authorize: P1's instructor check, P2's admin check, P3, P4, P7's read-only guard, and P8's product access and code creation on a GET. Each defect is confirmed with a temporary test before its fix or ticket; fixed ones go to the PR description's "Bug fixed along the way" note.
  - **D9 (decided 2026-12-04). Post event names.** Course discussion posts and page notes share the moderation commands, so their events are named `post_deleted`, `thread_deleted`, and `post_moderated` (family `post`) instead of `discussion_*`, which would mislabel a note. Every event carries `post_kind`: `discussion` for a post on the section's root container and `note` for a post on a page. The names had not shipped, so no stored row is renamed.

## 8. Definition of Done

### Design gate

- [x] Requirement coverage is explicit (section 2), with excluded scope distinguished.
- [x] Interfaces are concrete (section 4), including actor rules, event mapping, and composition inside existing transactions.
- [x] Test plan covers main and edge paths (section 6).
- [x] Validation passes (`validate_work_item.py --check design`).
- [x] Owner decides D1 to D8 (2026-12-01).
- [x] Owner approves the design before checkpoint A (2026-12-01).

### Implementation checkpoints after approval

Each checkpoint pauses for owner review, keeps `phase-6-execution.md` current, and is not permission to commit.

1. **A — Enrollment.** `Sections.Audited` enrollment and invitation modules, restricted `update_enrollment/2`, catalog additions, every W18 caller including LTI, self-enrollment, Scenarios, and automation.
2. **B — Discussions.** `Oli.Resources.Collaboration.Audited` with the Boundary check; all W15 callers and Scenarios.
3. **C — Learner interventions.** `Oli.Delivery.Attempts.Audited` with the Boundary check; attempt deletion off the legacy adapter, scoring, regrading, restoration, transfer.
4. **D — Payments.** `Oli.Delivery.Paywall.Audited` with the Boundary check; payment and pricing events in the settings command, discounts, codes, entitlements, API actor.
5. **E — Certificates.** `Oli.Delivery.Certificates.Audited` with the Boundary check; toggle, tabs, decisions, Scenarios; `SectionFields.open/0` removed.
6. **F — ClickHouse administration.** `Oli.Clickhouse.Audited` with the Boundary check; initiation off the legacy adapter, outcomes, error codes; legacy adapter removed.
7. **G — Backfills.** `Oli.Analytics.Backfill.Audited` with the Boundary check; scheduling, cancel, delete, terminal outcomes.
8. **H — Preferences.** `Oli.Accounts.Audited` preferences module; all W27 callers.
9. **I — Final verification.** Format; `mix compile --warnings-as-errors` in dev, test, and playwright; affected and full suites with the leak check; latency evidence; `harness-review` (security, performance, Elixir, UI); work-item validation; event reference regenerated; caller inventory closed against the diff.

No commit, push, PR, Jira change, or change to `handoff.md` is part of this design. PR-06's draft base is `sub-task/MER-6115-audit-log-coverage-delivery-and-configuration`, opened with the caution block naming #7064.
