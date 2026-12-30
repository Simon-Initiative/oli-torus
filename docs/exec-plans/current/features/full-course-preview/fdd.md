# Full Course Preview - Functional Design Document

Scope: the shared architecture for [MER-6217](https://eliterate.atlassian.net/browse/MER-6217). This document fixes the decisions that every sub-task depends on: the preview-section data model, how the section is kept current, readiness derivation, and exclusion from listings. MER-6235 implements sections 2 to 6. Section 7 gives provisional boundaries for later sub-tasks, which they refine when they start. Requirements live in [requirements.yml](requirements.yml) and product intent in [prd.md](prd.md).

## 1. Summary

A project's preview is an ordinary delivery section with `type: :preview`, built from the project's latest publication. A partial unique index guarantees at most one active preview section per project. A retired section keeps its type and becomes `status: :deleted`.

All writes to a preview section go through one new Oban worker, `Oli.Delivery.ProjectPreview.Worker`, keyed by project. The worker never trusts its arguments about what to apply. Inside one transaction it takes a per-project advisory lock, resolves the current preview section and the latest publication, and creates or updates the section to that publication. It reuses the existing section-creation and major-update code. This makes obsolete, duplicate and out-of-order jobs harmless by construction.

Publish enqueues that worker inside the `publish_project/3` transaction, so a rolled-back Publish leaves no job. Readiness is derived from one consistent snapshot of the latest publication, the section's pinned publication and the live jobs. It does not depend on retained job history.

## 2. Inspected facts

Everything in this section was verified in code on 2026-12-10.

- **`Section.type`** is `Ecto.Enum, values: [:enrollable, :blueprint]` (`lib/oli/delivery/sections/section.ex:30`). It is stored in a `:string` column with a plain index (`priv/repo/migrations/20210920141807_add_paywall_infra.exs`), so adding a value needs no column migration.
- **Retirement:** `status` is `[:active, :deleted, :archived]`, and retiring a section sets `:deleted`. `ProjectPreview` writes it directly, because `Sections.Audited.delete_section/2` owns its transaction and cannot run inside the reset's.
- **Blueprint creation:** `Blueprint.do_create_blueprint/6` (`lib/oli/delivery/sections/blueprint.ex`) runs one transaction with these steps:
  1. `Sections.create_section_from_source/2`
  2. `Sections.create_section_resources/3` with the latest publication, which also inserts the section–project–publication (SPP) row via `add_source_project/3`
  3. `SectionResourceMigration.migrate/1`
  4. `PlatformExternalTools.initialize_section_deep_links/2`
  5. `PostProcessing.apply(section, :all)`
- **Surveys:** `create_section_resources/3` creates the survey's section resource but does not set `sections.required_survey_resource_id`. Only explicit attrs set it (`lib/oli/delivery.ex:136`), so a preview section has no required survey unless we pass one.
- **Updates:** `Updates.apply_publication_update/2` (`lib/oli/delivery/sections/updates.ex:70`) works as follows:
  - It reads the section's current publication *before* its transaction.
  - Inside the transaction it locks the section row (`SectionResourceMigration.lock_section!/1`), runs `do_update/4`, migrates resources, post-processes and initializes deep links.
  - After commit it clears `SectionCache` and the `SectionResourceDepot` and broadcasts progress.
  - Any failure rolls back everything.
- **Major vs minor:** `do_update/4` (`updates.ex:127`) applies a major diff structurally only when `type == :enrollable and is_nil(blueprint_id)` (case 1) or for product-seeded sections whose blueprint allows it. Every other section, including a `:preview` section today, falls to `do_minor_update`, which does not add or remove containers.
- **The existing update worker:** `Oli.Delivery.Updates.Worker` (queue `:updates`, `max_attempts: 3`) applies the publication id in its args. Nothing prevents an older job from running after a newer one.
- **Pushing to ordinary sections:** `Publishing.push_publication_update_to_sections/4` runs outside the publish transaction, only when the Publish UI's auto-push option is on (`publish_view.ex:227`, `publish_live.ex:193`). Its target query, `fetch_products_and_sections_eligible_for_update/3`, does **not** filter by `type`, so it would include a preview section.
- **Callers of `publish_project/3`:** two LiveViews, plus ingest, automation setup, seeders and scenarios.
- **Oban:**
  - Version 2.17.12.
  - The `Pruner` plugin runs with defaults, which delete completed, cancelled and discarded jobs after 60 seconds.
  - No `Lifeline` plugin, so an `executing` job orphaned by a node crash is never rescued.
  - Production `updates` queue concurrency is 2 by default.
  - Tests use `testing: :manual`.
  - `unique: [keys: ..., states: [:available, :scheduled, :retryable], period: :infinity]` is an existing pattern (`check_certification.ex`).
- **Advisory locks:** `pg_advisory_xact_lock` is an existing pattern (`lib/oli/experiments.ex`, `lib/oli/gen_ai/configuration.ex`).
- **Template preview:** `Oli.Delivery.TemplatePreview` handles product and template preview. Its hidden-user login substitution must not be reused (MER-6225 and MER-6241 own identity).

## 3. Data model

- Add `:preview` to `Section.type`. No new column, no change to `projects`.
- Add a migration with an explicit `up/0` and `down/0`, created with `mix ecto.gen.migration`:
  - `up`: `create unique_index(:sections, [:base_project_id], where: "type = 'preview' AND status = 'active'", name: :sections_one_active_preview_per_project)`
  - `down`: drop the index. Rows already typed `preview` would fail to load if the enum value were reverted, but the code rollback is the concern of a deploy revert, not of this migration.
- **Current preview section** = the active `:preview` section whose `base_project_id` is the project. **Retired preview sections** = `:preview` sections with `status: :deleted`. This satisfies AC-005 and AC-006 through plain queries, without a project-side association to keep in sync.
- **Attributes at creation** (AC-004):
  - Identity: `type: :preview`, `base_project_id`, `title` from the project, the project's `learning_model_version` (via `create_section_from_source/3`). The type comes from a `%Section{type: :preview}` base struct, because `Section.changeset/2` never accepts `:preview` from attributes (PR review).
  - Turned off: `registration_open: false`, `open_and_free: false`, `requires_payment: false`, `certificate_enabled: false`, `grade_passback_enabled: false`.
  - Left unset: start and end dates, `required_survey_resource_id`, institution, LTI deployment, `blueprint_id`.
  - Section resources get no scheduling dates by default, so there is no schedule.

## 4. Keeping the section current: `Oli.Delivery.ProjectPreview`

A new context module, `lib/oli/delivery/project_preview.ex`, and a worker, `lib/oli/delivery/project_preview/worker.ex`.

### 4.1 Worker

- Queue `:updates`, shared with ordinary updates so resource limits stay the same. `max_attempts: 3`, as in `Updates.Worker`. An explicit `timeout/1` (proposed 30 minutes) bounds a stuck run.
- Args contain `project_id` and `mode`.
  - `ensure` creates a missing section on launch or after a failed first creation.
  - `sync` carries the `publication_id` from Publish. It updates an existing section if that publication is still the latest. Every Publish enqueues its own job transactionally, so a superseded job can exit without changing the section.
  - `reset` carries the `section_id` shown to the author. It can replace only that failed section.
- Unique: `keys: [:project_id, :mode, :publication_id, :section_id]`, `states: [:available, :scheduled, :retryable]`, `period: :infinity`.
- `perform/1` runs one `Repo.transaction`:
  1. `pg_try_advisory_xact_lock(<preview namespace>, project_id)` serializes all preview work for the project: ensure, sync and reset. When another run holds the lock, the job snoozes for 30 seconds instead of waiting (changed in final review). An unknown mode is cancelled, not retried.
  2. Resolve `latest` (the latest published publication) and `section` (the current preview section).
  3. Decide what to do:
     - no `latest`: no-op, the project is unpublished.
     - no `section`: create it in `ensure` mode (section 4.2); no-op in `sync` mode.
     - applicable `sync`: lock the section row, read its pinned publication *inside* the lock, and if it differs from `latest` apply the update (section 4.3).
     - `reset`: use the transaction in section 7.
  4. Any `{:error, _}` or raise rolls back the whole transaction. Oban retries with its standard backoff, and after the last attempt the job is `discarded`.
- After commit, run the existing cache invalidation and progress broadcast (section 4.3) for the section that changed.

This shape gives the robustness guarantees:

- **No duplicate sections (AC-002):** the advisory lock serializes creators, and the partial unique index is the backstop.
- **Never backward and never touching retired or replacement sections (AC-013):** the worker resolves the current section and latest publication under the lock and checks that the job still applies.
- **No partial state (AC-011):** one transaction.

### 4.2 Creation

Preview creation composes the existing public steps inside the worker's transaction, as `Delivery.create_from_publication/3` and `Blueprint` already do: `create_section_from_source(preview_attrs, project)`, `create_section_resources/3`, `SectionResourceMigration.migrate/1`, `PlatformExternalTools.initialize_section_deep_links/2`, `rebuild_contained_pages/1`, `rebuild_contained_objectives/1` and `PostProcessing.apply(section, :all)`. No shared helper is extracted (decided in phase 1). `create_section_resources/3` plus post-processing alone does not build contained pages or objectives.

### 4.3 Updates

Refactor `Updates.apply_publication_update/2` without changing its behavior. Split it into:

- `apply_update_in_transaction(section, current_publication, new_publication)`: the current transaction body. It is public and must run inside a caller transaction that already holds the section lock.
- `finish_update(section, new_publication, result)`: the post-commit cache clear and broadcast.

`apply_publication_update/2` composes the two exactly as today. The preview worker calls them with `current_publication` read under the lock.

**After the audit log work (MER-6066) merged from `master`:** `Sections.Audited.apply_publication_update/3` replaces `apply_publication_update/2`, and its shared transaction body is `Updates.apply_in_transaction/4`. The preview worker calls that function under its own lock and transaction, and `ProjectPreview` clears the caches and broadcasts after the commit. Publishing moved to `Publishing.Audited.publish_project/4`, which schedules the preview sync in the publication's transaction.

In `do_update/4`, case 1 also accepts `type == :preview` (base project, no blueprint), so major diffs run `do_major_update/5`. That function already handles added, removed and moved containers, culls unreachable pages, rebuilds the previous/next index and contained pages and objectives, and renumbers (AC-010). Attempts are never touched by updates, and graded attempts keep their own revision references (AC-012).

**Validated in phase 1:** `do_major_update/5` applies additions, removals, moves and reorders to a preview section so that it matches a freshly created section. This required fixing an existing bug in `update_container_children/3`, which also affected ordinary sections: a child deleted in the same publication resolved to `nil` and made the three-way merge drop a reorder of its siblings. Unresolvable children are now dropped before the merge.

### 4.4 Publish hook

- Inside the `publish_project/3` transaction, after `update_publication/2` succeeds, call `ProjectPreview.schedule_sync(project.id, publication.id)`, which runs `Oban.insert/1` on the same repo and transaction. It is unconditional:
  - A rollback discards the job (AC-008), and it runs whether or not auto-push is on (AC-007).
  - When no preview section exists, the job is a cheap no-op.
  - Enqueueing unconditionally, rather than only when a section exists, closes a race. A launch-time `ensure` could build the section from publication N while Publish N+1 commits without seeing a section. The `sync` job then runs after N+1 is committed; while the `ensure` holds the advisory lock it snoozes, then updates the new section.
- `fetch_products_and_sections_eligible_for_update/3` adds `s.type != :preview`, so auto-push never targets the preview section (AC-009).

### 4.5 Readiness (FR-005)

`ProjectPreview.status(project_id)` returns `:unpublished | {:ready, section} | {:updating, section | nil} | {:failed, section | nil}`.

It reads three things in a single SQL statement, so they share one snapshot: the latest publication, the current preview section with its pinned publication, and whether a live worker job exists for the project. (A `REPEATABLE READ` transaction was the original design; one statement gives the same guarantee more simply and also works inside the test sandbox.)

- **Updating:** if an applicable live job exists. Live means `available`, `scheduled`, `retryable`, or `executing` with `attempted_at` within the worker timeout plus a margin. An `ensure` targets a missing section, a `sync` targets the latest publication on an existing section, and a `reset` targets the current section.
- **Ready:** otherwise, if a section exists and its pinned publication is the latest. Any applicable live job keeps the preview updating, even for an up-to-date section, because the worker clears the section caches after its transaction commits and only then completes the job (PR review).
- **Failed:** otherwise. This covers a stale section with no live job, and a missing section whose `ensure` job was discarded or pruned.

Why one snapshot is enough:

- Publish commits the new publication and its job together, so any snapshot that sees publication N also sees a job that will bring the section to N.
- Oban marks a job completed after `perform/1` returns, which is after the update commits and the caches are cleared. A snapshot that no longer sees the job therefore already sees the updated section, and Learn reads fresh content. A failed distributed cache clear is ignored, as for ordinary sections (known risk).
- Neither depends on retained job history (pruned after 60 seconds) or on broadcasts.
- The `executing` age cutoff covers orphaned jobs, given that there is no Lifeline (AC-014).

### 4.6 Launch-facing API (consumed by MER-6236)

- `ProjectPreview.request(project)`:
  - Returns `{:error, :unpublished}` for a never-published project (AC-003).
  - If no current section exists, it inserts an `ensure` job (deduplicated while one is pending). A live `sync` job is not enough, because `sync` never creates a section (found in phase 3).
  - It then returns `status/1`.

  Plain `status/1` checks never enqueue (AC-021).
- `ProjectPreview.request_reset(project_id, expected_section_id)` enqueues recovery only for a matching Failed state. With no section, it enqueues `ensure`. The application must authorize the author before calling it.
- `ProjectPreview.current_section(project_id)` and the query helpers `preview_sections/0` (current and retired) and `exclude_preview/1` are composable `Ecto.Query` filters.

## 5. Exclusion from listings and management (FR-006)

The rule: every section listing, selector or bulk operation must constrain `type`. Prefer the existing positive filter `type == :enrollable` where products are already excluded. Where `:blueprint` is intended to be included, use `type != :preview`.

Section-management LiveViews and controllers resolve the section through a few shared mounts (`OliWeb.Sections.Mount`, the instructor dashboard and delivery mounts, `RemixSection`). Those reject `:preview` with the existing not-found or unauthorized response. Delivery mounts for learners stay open, since MER-6241 governs who may enter.

The inventory below sizes the work. MER-6235 must re-run this audit at implementation time; the list is a starting point, not a closed set.

Inventory from 2026-12-10. Line numbers are approximate.

- **Already safe, because they filter `:enrollable` or blueprint-only:**
  - `Browse.browse_sections/3` (admin browse, institution tab, product and tool usage) and `Browse.browse_project_sections` (author overview).
  - `SectionCreation.permitted_sections`.
  - The second-stage insights queries.
  - All product queries.
  - Payment and discount views and `ProductsController` match `%Section{type: :blueprint}`.
- **Safe because of the creation attributes:**
  - `open_and_free: false` keeps the section out of `get_open_and_free_active_sections_by_roles` (student and instructor "my courses") and `list_open_and_free_sections` (open-and-free catalog API).
  - Having no LTI deployment keeps it out of LTI launch lookups.
  - Verify these with tests rather than add redundant filters.
- **Must change:**
  - Management gate: `OliWeb.Sections.Mount.for/2` (`lib/oli_web/live/sections/mount.ex:21`). About 30 management LiveViews use it, including the instructor dashboard, edit, schedule, gating, assessment settings and overview. Reject `:preview` there.
  - Remix: `RemixSection` falls through to `Mount.for`, so it is covered by the gate. Confirm with a test.
  - Publish view: `Publishing.fetch_products_and_sections_eligible_for_update/3`. `Sections.get_active_sections_by_project/1` (`publish_view.ex:85`, `publish_live.ex:50`) and `Sections.get_push_force_affected_sections/2` turned out safe through existing filters (an end date, which a preview never has; raw SQL that counts only blueprint and enrollable), pinned by a test.
  - Instructor dashboard downloads (`DeliveryController.ensure_instructor_access/1`), which do not go through `Mount.for/2` (added in final review).
  - Independent-section `show`, `edit` and `update` in `OpenAndFreeController`, which load sections by id outside `Mount.for/2` (PR review). The controller has no per-section ownership check for any section; that existing gap is outside this feature.
  - `Section.changeset/2` casts `type`, so form input could turn a section into a preview section or back. A changeset validation rejects any type change to or from `:preview`, when creating or updating (final review, extended to creation in PR review).
  - Insights selectors: `Sections.get_sections_containing_resources_of_given_project/1`, used by `insights.ex:36` and `insights_live.ex:33`.
  - Instructor "transfer enrollment" targets: `Oli.Delivery.Transfer.get_sections_to_transfer_data/1`.
  - Experiments: `Oli.Experiments.eligible_sections_query/1` (`experiments.ex:2728`).
  - Admin "course section versions": `course_section_versions/queries.ex:23`, plus its `row_type_label`.
- **Review for intent (resolved in phase 4, left unchanged):**
  - `Sections.get_sections_by_base_project/1`, used by CSV import cache clearing, where including the preview is harmless.
  - The generic `get_sections_by/1`, whose callers pass their own filters.
  - `Sections.apply_publication_update/2` (`sections.ex:4673`) is a legacy duplicate of the `Updates` logic, called only from a scenario test. The preview never uses it.
  - `list_user_enrolled_sections/1` (admin user detail) and `list_user_enrolled_lti_section_titles/1` list a given user's own enrollments; real users are never enrolled in a preview, and preview sections have no LTI context.
  - The "must change" queries use `type != :preview` rather than `== :enrollable`, because they intentionally include products or product-seeded sections.
- **Not gated on purpose:** `SetSection` and `RequireSection` load sections for delivery. The Learn experience needs them, and MER-6241 decides who may enter.

## 6. Verification for MER-6235

The tests cover the following. ExUnit runs with Oban in manual mode; `perform_job/2` is used for the worker.

- **Creation:**
  - The first `ensure` builds from the latest publication with the AC-004 attributes.
  - A second `ensure` reuses the section.
  - While another connection holds the project lock, a run returns `{:error, :locked}` and the worker snoozes. The partial index rejects a manual duplicate. Two truly concurrent `ensure` runs cannot run inside the test sandbox and are part of the manual verification.
  - An unpublished project gets no section.
- **Publish:**
  - A successful Publish inserts a `sync` job with auto-push off.
  - A forced rollback inside `publish_project/3` leaves no job.
  - Auto-push targets exclude the preview section.
- **Structural update:**
  - Across publications, containers and pages are added, removed and moved, and Learn's hierarchy, numbering and previous/next index match a freshly created section.
  - Caches are invalidated after commit.
- **Failure:**
  - An injected failure mid-update leaves the previous pinned publication and section resources unchanged.
  - After a retry, the update succeeds.
- **Attempts:** progress and an active graded attempt survive an update, and the attempt keeps its revision.
- **Ordering:** a `sync` job run after a newer one already applied is a no-op. Jobs never alter a retired section.
- **Readiness:** all three states are covered, including a pruned completed job (Ready), a pruned discarded job (Failed), a retryable job (Updating) and an aged `executing` job (Failed).
- **Listings:** representative listings and management mounts from section 5 exclude or reject a preview section.
- **Regression:** the existing `Updates` and `Blueprint` tests pass unchanged.

## 7. Provisional boundaries for later sub-tasks

These are refined in each sub-task's own work.

- **MER-6236:**
  - The launch LiveView calls `ProjectPreview.request/1` once on mount, then polls `status/1` while connected. Polling can optionally be accelerated by `Updates.Broadcaster` progress messages, which already carry the section id.
  - Authorization is the project-author check used by the Review and Publish pages.
  - A Failed state with no section means initial creation failed, and the view shows the actionable error.
- **MER-6237:**
  - After rechecking authorization, the action requests recovery for the displayed Failed state.
  - Under the advisory lock, a reset job checks that its target is still the current failed section. It ignores reset jobs when checking feasibility, since this lock serializes competing resets and the first successful swap invalidates all their targets.
  - In one transaction it soft-deletes the old section, builds the replacement from the latest publication, and commits. The old row must be set to `deleted` before the new active row is inserted, because the partial unique index is checked per statement. The replacement becomes visible at commit. A failure anywhere rolls back to the old active section.
  - Delivery rejects retired preview sections, including for admins and requests from a tab that already had the section open.
- **MER-6241:** enrolls the author's preview user in the current section. Delivery paths that pattern-match `type: :enrollable` are audited there, as noted in Jira on 2026-12-10.
- **MER-6238 and MER-6239:** UI only. They call MER-6236's launch route and add no state of their own.

## 8. Decisions and tradeoffs

| Decision | Alternative | Why |
|---|---|---|
| `type: :preview` | A new boolean or marker column, or `projects.preview_section_id` | One field gives durable identification, mutual exclusion with products, automatic exclusion wherever lists already filter `:enrollable`, and the "current" association through a partial unique index. A project-side id would duplicate state that a crash could desynchronize. |
| One worker keyed by project that resolves "latest" at run time | Reuse `Updates.Worker` with a publication id | The existing args encode the target publication, which is the root cause of out-of-order regressions. A project-keyed job is idempotent and convergent. It still reuses all of `Updates`' update code, retries and queue. |
| Advisory lock plus partial unique index | `SELECT ... FOR UPDATE` on `projects` | Locking the project row would block unrelated project edits during long updates. The advisory lock is scoped to preview work only. |
| Unconditional `sync` enqueue on Publish | Enqueue only if a section exists | Removes the create-versus-publish race at the cost of one no-op job per Publish. |
| Readiness from one snapshot plus a job-age cutoff | Add `Oban.Plugins.Lifeline` globally | Keeps the change local. Lifeline changes behavior for every queue and can be adopted separately. |
| Queue `:updates` | A dedicated queue | Same resource envelope as ordinary updates. A preview update may wait behind a large ordinary push, which is acceptable for a non-urgent author tool. |

## 9. Material risks

- **Structural correctness of the major path on a preview section.** Validated in phase 1 after a small fix to the shared merge input (section 4.3). Changes that the three-way merge classifies as "other" still keep the section's order for ordinary sections by design; for a preview section, which is never customized, the section order equals the previous publication, so the merge resolves to the new publication. If a case is ever found where it does not, the fallback is `Sections.rebuild_section_curriculum/3` under the same lock.
- **Long transactions on large courses.** The advisory lock and section lock are held for the whole update, as ordinary major updates already do. Readers never see a partial state. A concurrent `ensure` or `sync` that finds the lock taken snoozes (`pg_try_advisory_xact_lock`) instead of waiting, so it never holds one of the shared `updates` queue slots or a pooled connection while idle. Snoozing does not consume an attempt.
- **Missed listing.** A preview section could surface in an unaudited listing. Mitigations: the audit in section 5, the positive `:enrollable` filter as the default, and a review checklist item for future listing code.
- **Rolling back the enum.** If code is reverted after preview rows exist, loading those rows fails. Acceptable on an integration branch. Called out for the final integration PR.

## 10. Resolved and open decisions

- **Resolved: project deleted or archived.** The preview section is left untouched, with no cleanup (consistent with the PRD non-goals). Launch is denied by project authorization.
- **Open: preview title shown in Learn.** Deferred to MER-6238 design review. The default is the project title.
- **Open: worker timeout value.** 30 minutes is proposed, to be confirmed against major-update timings on a large course during MER-6235.
