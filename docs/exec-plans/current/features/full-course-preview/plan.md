# Implementation plan: Full Course Preview (MER-6217)

## Scope

- Story: [MER-6217](https://eliterate.atlassian.net/browse/MER-6217).
- Inputs: [prd.md](prd.md), [requirements.yml](requirements.yml) (FR and AC ids below refer to it) and [fdd.md](fdd.md).
- Integration branch: `story/MER-6217-full-course-preview`. Each sub-task gets a working branch and a PR into it. The final `[INTEGRATION]` PR goes to `master`.
- Deliverable base for the final review: `master` at the time of the integration PR.

How to read this plan:

- **Phases 1 to 4 are MER-6235** and are detailed.
- **Later phases are one per sub-task** and stay coarse. Each one is refined in this file when its sub-task starts, keeping the AC mapping.

Sub-task order and dependencies:

```
6235 (phases 1-4) ──> 6236 ──> 6237
                        │
       MER-6225 ──> 6241 ┤
                        └──> 6238 ──> 6239
```

6236 can be built and tested up to the redirect to Learn before 6241 lands. The end-to-end launch as the preview user needs 6241.

## MER-6235: shared preview section

Delivered as a single PR, with one commit per phase (decided 2026-12-10). The worker timeout starts at 30 minutes and is re-evaluated against measured major-update timings.

### Phase 1: data model and structural-update validation (FR-002; validates the central FDD assumption)

Goal: settle the riskiest assumption before building on it. The assumption is that the existing major-update path correctly applies hierarchy changes to a section of type `:preview`.

- [x] Add `:preview` to `Section.type`.
- [x] Add a migration with `mix ecto.gen.migration add_preview_section_unique_index`. In explicit `up/0`/`down/0`, add and drop the partial unique index `sections_one_active_preview_per_project` on `base_project_id` where `type = 'preview' AND status = 'active'`.
- [x] ~~Extract the publication-to-section projection steps from `Blueprint.do_create_blueprint/6` into one public function.~~ Dropped (see deviations): phase 2 composes the existing public steps directly, as `Delivery.create_from_publication/3` and `Blueprint` already do.
- [x] Refactor `Updates.apply_publication_update/2` into a public transactional core and a post-commit finisher, as in FDD section 4.3. `apply_publication_update/2` composes both with no behavior change.
- [x] In `do_update/4`, route `type == :preview` (base project, no blueprint) through `do_major_update/5`.
- [x] Validation test: build a preview section from publication 1, then apply a series of publications that add, remove and move units, modules and pages. After each step, compare the section hierarchy, numbering, previous/next index and contained pages with a section freshly created from the same publication.

Verification:

- The validation test passes, and the existing `Updates`, `Blueprint` and section-creation tests pass unchanged.
- The migration runs, rolls back and runs again cleanly.

**Decision point:** if the validation test shows structural drift that cannot be fixed with small changes, switch to the FDD fallback (`rebuild_section_curriculum/3` under the same lock) and record the deviation here before phase 2.

Phase 1 results (2026-12-10):

- **Validation** (`test/oli/delivery/sections/preview_section_updates_test.exs`): across three publications adding a unit, module and pages, then moving, reordering and deleting pages, then removing the unit, the preview section's hierarchy and numbering, previous/next index and contained pages equal a section freshly created from each publication. Its section resources equal those of an ordinary section that received the same updates. No fallback needed.
- **Existing bug found and fixed** (affects ordinary sections too): when a publication deletes a page and also reorders or inserts siblings in the same container, `update_container_children/3` translated the deleted child to `nil`. The three-way merge then classified the change as "other" and kept the old order, appending new items at the end. The fix drops unresolvable children before merging. Regression test: `apply_publication_update/2 applies a reorder published together with a page deletion` in `test/oli/sections_test.exs`. Both tests fail without the fix.
- **Creation finding for phase 2:** `create_section_resources/3` followed by `PostProcessing.apply(:all)` does not build contained pages or objectives. The preview creation must also call `Sections.rebuild_contained_pages/1` and `rebuild_contained_objectives/1`, as `Delivery.create_from_publication/3` does.
- **Deviation:** the Blueprint extraction was dropped. The two existing creation paths already compose these public steps differently, and a third composition in `ProjectPreview` is simpler than a shared helper that only two callers would use.
- **Migration:** built `CONCURRENTLY` (no DDL transaction), as in the MER-6276 migrations, so `sections` is not write-locked. Verified rollback and re-run on the test database; the index definition is as designed.
- **Checks:** `mix compile --warnings-as-errors` is clean. 511 tests pass across `sections_test.exs`, `major_updates_test.exs`, `test/oli/delivery/sections`, the LTI external-tool scenarios, `publishing_test.exs` and the projects LiveViews.

### Phase 2: `Oli.Delivery.ProjectPreview` context and worker (FR-001, FR-004, FR-005)

- [x] `ProjectPreview` query helpers: `current_section/1`, `preview_sections/0` (current and retired) and `exclude_preview/1`.
- [x] `ProjectPreview.Worker`, as in FDD section 4.1:
  - Queue `:updates`, `max_attempts: 3`, explicit `timeout/1`.
  - Args `project_id` and `mode` (`ensure` or `sync`), unique on both keys for the `available`, `scheduled` and `retryable` states.
  - `perform/1` runs one transaction: advisory lock on the project, resolve the latest publication and the current section, then create, update or do nothing. Post-commit cache clearing and broadcast follow.
- [x] Preview creation with the AC-004 attributes: `create_section_from_source/2`, `create_section_resources/3`, resource migration, deep links, contained pages and objectives, and post-processing (phase 1 findings).
- [x] `status/1`: one consistent snapshot (a single SQL statement, see deviations) that returns `:unpublished`, `ready`, `updating` or `failed`, including the age cutoff for `executing` jobs.
- [x] `request/1`: returns `{:error, :unpublished}` for a never-published project. Otherwise it inserts an `ensure` job when there is neither a section nor a live job, then returns `status/1`.
- [x] Module and function docs, including the consumer contract for MER-6236 and MER-6237.

Verification (ExUnit, Oban `:manual`, `perform_job/2`):

- **Creation:** AC-001, AC-003, AC-004. AC-002 covers repeated `ensure` runs, two concurrent `ensure` runs in separate processes, and the partial index rejecting a direct duplicate insert.
- **Update and robustness:** AC-010 reuses the phase 1 scenario through the worker. AC-011 injects a failure mid-update, checks that pinned publication and section resources are unchanged, then checks that a retry succeeds. AC-012 checks that progress and an active graded attempt keep their revision after an update. AC-013 checks that an older or duplicate job is a no-op and that a retired section is never modified.
- **Readiness (AC-014):**
  - Ready with the job pruned.
  - Updating with an available job and with a retryable job.
  - Failed with a discarded or pruned job and a stale section.
  - Failed when creation failed and no section exists.
  - Failed with an aged `executing` job.

Phase 2 results (2026-12-10):

- **Implemented:** `lib/oli/delivery/project_preview.ex` (`current_section/1`, `preview_sections/0`, `exclude_preview/1`, `request/1`, `status/1`, `bring_up_to_date/2`) and `lib/oli/delivery/project_preview/worker.ex`. The section changeset now declares the partial unique index, so a duplicate insert returns a changeset error instead of raising.
- **Tests:** 19 in `test/oli/delivery/project_preview_test.exs`, covering:
  - Creation: AC-001, AC-003 and AC-004, plus reuse of the section and the index rejecting a duplicate (AC-002).
  - Updates: AC-010 through the worker; AC-011 with a database trigger that fails the update after section resources and the pinned publication were written, so nothing is kept, and a retry then succeeds; AC-012, where an attempt keeps its revision; AC-013, with no-op jobs, no regression and an untouched retired section.
  - Every readiness case listed above (AC-014).
- **Deviation:** `status/1` reads the latest publication, the section's pinned publication and the live jobs in one SQL statement instead of a `REPEATABLE READ` transaction. A single statement already sees one snapshot. Setting the isolation level is impossible inside the test sandbox's outer transaction, and the statement is simpler.
- **Coverage gap:** two creations racing on separate database connections cannot run inside the Ecto sandbox, which shares one connection. Concurrency safety rests on the advisory lock (both runs serialize; the second finds and reuses the section) and on the partial unique index, which is tested directly. The manual pass in the final completion section should include two near-simultaneous first launches.
- **Checks:** `mix compile --warnings-as-errors` is clean. 113 tests pass across `project_preview_test.exs`, `preview_section_updates_test.exs`, `sections_test.exs` and `section_test.exs`.

### Phase 3: Publish integration (FR-003)

- [x] Inside the `publish_project/3` transaction, after the publication update succeeds, call `ProjectPreview.schedule_sync/1`, which runs `Oban.insert` in the same transaction. Call it unconditionally (FDD section 4.4).
- [x] Exclude `:preview` from `Publishing.fetch_products_and_sections_eligible_for_update/3`.
- [x] Exclude `:preview` from the Publish view's section lists and counts: `Sections.get_active_sections_by_project/1` and `get_push_force_affected_sections/2`. No change needed: the first requires an end date, which a preview never has, and the second counts only `blueprint` and `enrollable`. A test pins both.
- [x] Run the full suite and fix tests that assert exact enqueued-job counts after a publish.

Verification:

- AC-007: a `sync` job is enqueued when auto-push is off.
- AC-008: a publish rolled back after the hook leaves no job.
- AC-009: auto-push enqueues no `Updates.Worker` job for the preview section, and Publish counts exclude it.
- End to end: `ensure`, then Publish, then `perform` the `sync` job, then the section is Ready at the new publication.
- Race: a creation still running while a Publish commits converges to the latest publication.

Phase 3 results (2026-12-10):

- **Implemented:** `ProjectPreview.schedule_sync/1`, called in the `publish_project/3` transaction, and the `:preview` exclusion in `fetch_products_and_sections_eligible_for_update/3`.
- **Bug found by the tests and fixed:** Publish leaves a live `sync` job even when no preview section exists. `request/1` treated that as "updating" and did not enqueue the creation, so after the no-op sync the preview would show Failed. `request/1` now enqueues `ensure` whenever there is no current section (FDD section 4.6).
- **Tests:** 23 in `project_preview_test.exs`, covering AC-007, AC-008 (an outer transaction rolled back after a publish leaves no job), AC-009 (only the ordinary section is pushed and counted) and Publish followed by draining the queue leaving the preview Ready. Five phase 2 tests were adapted because publishing now enqueues a job.
- **Race:** not reproducible inside the sandbox. It is covered by design: the unconditional `sync` runs after the publish commits and waits for the advisory lock. It is included in the final manual pass.
- **Full suite (`mix test`, seed 317959):** 10,972 tests, 7 failures. All are order-dependent tests outside this work, such as `list_projects`, `list_resources`, `list_brands`, the publishers API and one LTI launch, which see rows left by other tests. They pass in isolation. The base commit `b4f5952ef2` with the same seed has 24 failures of the same kind, so they predate this work.

### Phase 4: exclusion from listings and section management (FR-006)

- [x] Re-run the listing audit from FDD section 5 against the current code and update the inventory there if it changed.
- [x] Reject `:preview` in `OliWeb.Sections.Mount.for/2` with the existing not-found or unauthorized response. Confirm that remix and the instructor dashboard are covered through it.
- [x] Add type constraints to the "must change" queries in FDD section 5: insights selectors, transfer-enrollment targets, experiments eligible sections, and admin course-section versions. Prefer `type == :enrollable` where products are already excluded.
- [x] Resolve the "review for intent" items and record the outcome in FDD section 5.

Verification:

- AC-015: tests show a preview section absent from each changed listing, plus "my courses" and the open-and-free catalog, which are safe through the creation attributes.
- AC-016: management mounts reject a preview section for an admin and for an instructor-enrolled user.
- Learner delivery mounts (`SetSection`, `RequireSection`) still load the section.

Phase 4 results (2026-12-10):

- **Audit:** the FDD section 5 inventory was collected on the same code base and is unchanged; "review for intent" outcomes are recorded there.
- **Gate:** `Mount.for/2` returns `{:error, :not_found}` for `:preview`, which covers about 30 management LiveViews, remix (through its fallback) and the instructor dashboard (`InitialAssigns` calls `Mount.for/2`).
- **Queries:** `type != :preview` added to `get_sections_containing_resources_of_given_project/1` (insights selectors), `Transfer.get_sections_to_transfer_data/1`, `Experiments.eligible_sections_query/1` and the admin course-section versions query. `!= :preview` was used instead of `== :enrollable` because these lists intentionally include products or product-seeded sections.
- **Tests:**
  - `test/oli/delivery/project_preview_exclusion_test.exs` (6) covers the four changed queries, plus admin and author browsing, the open-and-free catalog and "my courses", which were already safe through the creation attributes. The four changed-query tests fail without the change.
  - `test/oli_web/live/sections/preview_section_management_test.exs` (7) covers `Mount.for/2` for an admin and for an enrolled instructor, the overview, edit, remix and schedule screens redirecting an admin to not found, and `RequireSection` still resolving the preview for delivery. The gate tests fail without the change.
- **Checks:** 2,360 tests across `test/oli/experiments`, `test/oli/delivery`, `test/oli_web/live/sections`, `test/oli_web/live/admin`, insights, the course author workspace, remix and `sections_test.exs` pass except one Google Docs import test, which passes when rerun in isolation (unrelated, order-dependent).
- **Residual:** controller routes that check section access without `Mount.for/2` (for example instructor CSV downloads under `/sections/:slug/instructor_dashboard/downloads`) are not gated. A preview has no real instructors; only an admin who types the URL could reach them, and they are read-only exports.

### MER-6235 final review and verification (2026-12-10)

Independent reviewers ran for security, performance, Elixir and requirements (`docs/CODEREVIEW.md`). Fixed:

- **Security:** `Section.changeset/2` casts `type`, so a crafted edit form could turn a section into the preview section (or back). A changeset validation now rejects any type change to or from `:preview` on an existing section.
- **Performance / Elixir:** a waiting job blocked on the advisory lock while holding one of the two shared `updates` queue slots and a pooled connection. The worker now uses `pg_try_advisory_xact_lock` and snoozes for 30 seconds when the lock is held. Unknown modes are cancelled, and `request/1` returns `{:error, reason}` when the insert fails.
- **Requirements (AC-014):** without a section, a `sync` job made `status/1` report updating although it never creates one. Only `ensure` jobs count now. The job lookup uses JSONB containment, which can use the `args` index.
- **Requirements (AC-016):** instructor dashboard downloads (`DeliveryController.ensure_instructor_access/1`) now return not found for a preview section. This closes the phase 4 residual.

Verification:

- New tests cover all four fixes, plus the instructor dashboard redirect.
- `mix format --check-formatted` and `mix compile --warnings-as-errors` are clean.
- The related suites (`test/oli/delivery`, `sections_test.exs`, `publishing_test.exs`, `test/oli_web/live/sections`, the delivery controller, products and the course author workspace) ran 2,198 tests with 0 failures.
- The full suite before the review fixes ran 10,985 tests with 2 failures (`Oli.GenAI.Dialogue.ServerTest`, `OliWeb.DeploymentControllerTest`). Both pass when rerun in isolation; they are order-dependent and unrelated.
- AC-001..AC-016 evidence is recorded in `requirements.yml` and validated.

Residual risks and gaps:

- Truly concurrent creations on separate connections can't be reproduced in the sandbox. The manual pass should cover two near-simultaneous first launches and a Publish during a long creation.
- Some ACs are covered weakly:
  - AC-011: automatic retry relies on `max_attempts: 3`, which no test exercises end to end.
  - AC-012: no test uses a graded active attempt.
  - AC-010: cache clearing is not asserted.
- `InviteController.create_bulk/2` (`POST /sections/:slug/instructor_dashboard/enrollments`) is not gated. Its form is only reachable from gated screens, and only an admin could post directly. Revisit it in MER-6241, together with preview users.
- The 30-minute timeout and how long locks are held have not been measured on a large course.
- `request/1` and `status/1` don't authorize; the MER-6236 launch route must.

## MER-6236: launch view and readiness (FR-007)

- [ ] Authorized launch route and LiveView used by Review and Publish. It calls `ProjectPreview.request/1` once on mount, then polls `status/1` while connected, with no overlapping checks. Polling is optionally accelerated by `Updates.Broadcaster` messages.
- [ ] Ready and Updating states with automatic redirect to Learn. Failed state with reason, Reset (wired by 6237) and Exit, which closes the tab. Temporary check-failure feedback.
- [ ] Accessible status announcements, and protection against duplicate submissions.
- [ ] Verification: AC-017 to AC-021, including reconnect, missed notifications and pruned jobs.

## MER-6237: Reset Preview (FR-008)

- [ ] A `reset` worker mode, as in FDD section 7: recheck failed state under the lock, soft-delete the old section and build the replacement in one transaction.
- [ ] An authorized, CSRF-protected action that rechecks authorization and state, wired into the 6236 Failed state.
- [ ] Rejection of retired-section contexts, including admin bypass paths.
- [ ] Verification: AC-022 to AC-024, including a reset concurrent with Publish and a failed reset that keeps the old association.

## MER-6241: preview identity (FR-009; needs MER-6225)

- [ ] Enroll the author's current preview user in the current preview section using the role rule.
- [ ] Carry the validated author, preview-user and section context through Learn, pages and activities, reusing MER-6225's delivery-context handling.
- [ ] Audit delivery paths that branch on `type: :enrollable` or `:blueprint` for `:preview` (Jira note of 2026-12-10).
- [ ] Verification: AC-025 to AC-027.

## MER-6238: Publish entry point and preview shell (FR-010)

- [ ] Run `ui_workflow` with the Figma screenshots and nodes the user shares.
- [ ] Add Preview published course beside the latest version, opening in an announced new tab.
- [ ] Full Course Preview banner with a primary Exit. Student-only shell with no draft content or instructor controls.
- [ ] Bypass learner flows that don't apply, such as surveys, onboarding and schedule-dependent views (AC-030).
- [ ] Decide the title shown in Learn (open decision in the FDD).
- [ ] Verification: AC-028 to AC-030, and browser checks of banner, focus and tab close.

## MER-6239: Review card (FR-011)

- [ ] Run `ui_workflow` with the Review screenshots and nodes.
- [ ] Card with the three publication states, version and excluded draft-change count, reusing Publish's version and diff helpers.
- [ ] Opens the 6236 launch view in an announced new tab. Existing QA checks, warnings and chart are preserved.
- [ ] Verification: AC-031 to AC-033.

## Final completion

- [ ] Integration checks on the integration branch, synced with `master`:
  - full `mix test` with clean ExUnit output;
  - frontend tests for touched assets;
  - migration run, rollback and re-run;
  - a manual pass of first launch, Publish while previewing, a forced failure followed by Reset, and two tabs (real learner and preview).
- [ ] Requirements coverage: every AC in `requirements.yml` has recorded evidence, and `requirements_trace.py --action validate` passes.
- [ ] Independent review of the complete deliverable before the `[INTEGRATION]` PR, following `.review/` (security, performance, Elixir, UI, requirements).

Record concise verification results, material deviations and remaining blockers here.
