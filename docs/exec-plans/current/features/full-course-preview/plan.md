# Implementation plan: Full Course Preview (MER-6217)

## Scope

- Story: [MER-6217](https://eliterate.atlassian.net/browse/MER-6217).
- Inputs: [prd.md](prd.md), [requirements.yml](requirements.yml) (FR and AC ids below refer to it) and [fdd.md](fdd.md).
- Integration branch: `story/MER-6217-full-course-preview`. Each sub-task gets a working branch and a PR into it. The final `[INTEGRATION]` PR goes to `master`.
- Deliverable base for the final review: `master` at the time of the integration PR.

How to read this plan:

- Phases 1 to 4 cover MER-6235, phases 5 and 6 cover MER-6236, phases 7 and 8 cover MER-6237, phases 9 and 10 cover MER-6238, phases 11 and 12 cover MER-6239, and phases 13 to 15 cover MER-6241.
- The remaining sub-tasks are outlined below. Refine each in this file when it starts, keeping the AC mapping.

Sub-task order and dependencies:

```
6235 (phases 1–4) → 6236 → 6237 → 6238 → 6239
6236 and MER-6225 → 6241 → 6238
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

Refined on 2026-12-15 from [MER-6236](https://eliterate.atlassian.net/browse/MER-6236), the MER-6217, MER-6238 and MER-6239 Jira descriptions and FDD sections 4.5 to 4.6 and 7. Delivered as one PR into the integration branch, with one commit per phase.

Decisions (2026-12-15):

- **Only launch mechanism.** Review and Publish open this LiveView in a new tab and show no preview status of their own (Jira: "do not build a separate Publish status mechanism", "Do not create another launch, polling, or reset mechanism in Review"). The Review card states are publication states, owned by MER-6239.
- **Route.** One LiveView route, `/workspaces/course_author/:project_id/full_course_preview`, in the existing `:protected_authoring_workspaces` live session, so it reuses the workspace's authentication, project and `OliWeb.LiveSessionPlugs.AuthorizeProject` mounts. The view turns the workspace sidebar off (`disable_sidebar?`), because the page lives in its own tab and usually redirects at once. No new delivery routes: the destination is the existing Learn route, `/sections/:slug/learn`.
- **No Figma.** The page is built with existing Torus components and Tailwind, without `ui_workflow`. Its UI is validated with design before the `[INTEGRATION]` PR (listed in the final completion section).
- **States.**
  - Ready: redirect to Learn at once.
  - Updating, including the first creation: "Preview is updating. You will be taken to the course when it is ready." Redirect automatically in the same tab when ready. No Check Again button.
  - Failed: a reason derived from the section's presence, "The preview couldn't be created." (no section) or "The preview couldn't be updated to the latest publication." (stale section), plus Exit Preview, which closes the tab. Exit is not tracked and has no fallback redirect, as the ticket and PRD require.
  - Temporary check failure: feedback that the status couldn't be checked, with automatic retry. It never produces a Ready or Failed result.
  - Never published: a message that publishing is required, with a link to Publish (PRD use case). No job is enqueued.
  - Unauthorized: `AuthorizeProject` redirects with its existing flash.
- **One rule for a missing preview: opening it creates it.** Oban prunes discarded jobs after 60 seconds, so "never created" and "creation failed" are indistinguishable without a persisted marker. `request/1` therefore enqueues `ensure` whenever no section exists, and reopening the tab after a failed creation retries it. It is unchanged.
- **Reset belongs to MER-6237.** The Reset Preview action, its shared-progress explanation and its duplicate-submit protection are built in MER-6237. Both Failed cases offer the same Reset Preview action. Without a section, Reset simply requests creation again, and the shared-progress explanation is shown only when a section exists. This view leaves a slot for it in the Failed state, and AC-019 and AC-020 record those parts as pending MER-6237.
- **Identity belongs to MER-6241.** This view redirects to the plain Learn URL. MER-6241 adds MER-6225's preview context (the signed `preview_ctx` token, PR #7103 to `master`) on the same redirect. Until then, entering Learn as the author is expected to be denied on the integration branch. The end-to-end launch and the identity parts of the Jira ACs (real learner tab, several previews, no learner login) are verified in MER-6241. The "new tab" part of AC-017 is verified in MER-6238 and MER-6239.
- **Polling.** `request/1` runs on the first mount of a page load (a new tab or a reload). A socket reconnect remounts with a `status/1` check instead (the client's `_mounts` connect param is above zero), so a reconnect never retries a failed creation on its own (PR review). While connected, each check is started with `start_async/3` only after the previous one finished, so checks never overlap. Updating is checked every 3 seconds; Failed and Never published every 15 seconds, so a Publish or a reset made elsewhere is detected (Jira: "Recovery initiated elsewhere is also detected"); Never published keeps using `request/1` so a later Publish starts the creation. Failed checks are retried with a doubling delay capped at 30 seconds. Polling stops on redirect and with the LiveView process. `status/1` never enqueues. `Updates.Broadcaster` acceleration is not used: creation does not broadcast, and the update broadcast is sent before the job completes, when `status/1` still reports Updating, so it would not shorten the wait. No other notification (email or in-app) is added: the open tab already takes the author to the course.
- **Authorization before redirect.** Each check reloads the author (denied when locked) and the project, and rechecks access (`Accounts.can_access?/2`) and that the project is active. Revoked access stops polling and denies the redirect.

### Phase 5: launch route, authorization and readiness flow (AC-017, AC-018, AC-021)

Goal: a working launch LiveView that resolves the state, polls and redirects, with plain markup.

- [x] Run `EXPLAIN (ANALYZE, BUFFERS)` on the latest-publication subquery of `status/1` (PR #7094 follow-up). No production data is available, so use synthetic local data (about 200k publications across thousands of projects). Add a `(project_id, published)` index, built `CONCURRENTLY`, only if the plan scans publications. Record the result here.
- [x] Remove the extra `Repo.get(Section, id)` from `status/1` (PR #7094 follow-up): select the fields the consumers need (at least `id` and `slug`) in the same statement. Keep the `status()` shape unless MER-6237's needs justify changing it, and update the module docs and existing tests.
- [x] Add the route, reusing the workspace's authentication, `SetProjectOrSection` and `AuthorizeProject` mounts.
- [x] Add the LiveView, for example `OliWeb.Workspaces.CourseAuthor.FullCoursePreviewLive`:
  - On mount, call `ProjectPreview.request/1` only when connected. Map `{:error, :unpublished}` to the unpublished state, and any other `{:error, _}` to the temporary check-failure state with retry.
  - Ready: revalidate access, then `redirect/2` to `/sections/:slug/learn`.
  - Updating and temporary failure: schedule the next check (`start_async`). Handle `{:exit, _}` from a check as a temporary failure and retry.
  - Failed and unpublished: keep checking at a slower interval, so a recovery started elsewhere is detected (changed in final review).
- [x] Module docs explaining the state handling and the handoff point for MER-6241's preview context.

Verification (ExUnit, `Phoenix.LiveViewTest`, Oban `:manual`):

- AC-017: a ready preview redirects to Learn on mount. An updating preview stays on the page, then redirects after the job runs and the next check sees Ready.
- AC-018: a job completed before mount gives Ready. A pruned completed job gives Ready. A pruned discarded `ensure` gives Failed. A Publish while waiting keeps Updating until the sync runs. A remount after the state changed resolves correctly. No duplicate or overlapping checks run (one pending async at a time).
- AC-021: an author outside the project is redirected by `AuthorizeProject`, and the redirect is denied after access is revoked mid-wait. A never-published project shows the unpublished state, and no job is enqueued. Repeated checks enqueue nothing: only the mount's `request/1` may insert an `ensure`.
- `mix compile --warnings-as-errors` and `mix format --check-formatted` are clean. The `project_preview` tests pass.

### Phase 6: states UI and accessibility (AC-019, AC-020)

Goal: the full set of states with existing components, accessible announcements and Exit.

- [x] Render each state with existing components (for example `loading_spinner/1` and the common button), consistent with the template preview's Preview Mode styling where it helps, and Tailwind only.
- [x] Failed: the reason from section presence, Exit Preview closing the tab (the existing inline `window.close()` pattern of `page_preview.html.heex`; see deviations) and an empty slot for MER-6237's Reset.
- [x] Temporary check failure: inline feedback that the status could not be checked and is being retried, cleared on the next successful check.
- [x] Unpublished: an explanation and a link to the project's Publish page.
- [x] Accessibility: one polite `aria-live` status region whose text changes only when the state changes, so announcements are not repeated; focus is never moved; Exit is keyboard operable with visible focus; status is conveyed by text, not color alone.

Verification:

- AC-019 (6236 part): the two failed reasons render, and Exit is present and keyboard operable. The Reset parts are pending MER-6237.
- AC-020 (6236 part): the live region text is unchanged across repeated Updating checks and changes on a state transition. A check that raises shows the temporary feedback, then recovers to the real state. Duplicate reset submission is pending MER-6237.
- A manual browser pass on `localhost:4002`: first launch of a published project (Updating, then redirect), a launch while ready, a forced failure, Exit closing a script-opened tab, and two near-simultaneous first launches (MER-6235 residual risk).
- `requirements.yml` evidence for AC-017 to AC-021 updated with the 6236 parts and the parts pending 6237, 6238, 6239 and 6241.

Phases 5 and 6 results (2026-12-15):

- **EXPLAIN:** production has no index that serves the latest-publication lookup. The 2021 index on `publications (published, project_id)` was dropped with the boolean `published` column in 2021-08, so only the primary key remains. On 200k synthetic publications across 5,000 projects, the query ran a sequential scan (16.6 ms, 3,847 pages read). With an index on `(project_id, published)` it became a backward index scan (0.05 ms). Added `publications_project_id_published_index`, built `CONCURRENTLY` (`priv/repo/migrations/20261215175059_add_publications_project_published_index.exs`). Migration, rollback and re-run verified on the test database.
- **`status/1`:** returns `%{id, slug}` (`t:section_ref/0`) selected in the same statement, instead of loading the full section with a second query. The `status()` shape is otherwise unchanged; its tests were adapted.
- **Launch view:** `lib/oli_web/live/workspaces/course_author/full_course_preview_live.ex`, route `/workspaces/course_author/:project_id/full_course_preview`. Each check runs in `start_async/3` and also rechecks project access; the next check is scheduled with a reference, so a stale timer never starts a second chain. The interval is 3 seconds, configurable through `:full_course_preview_check_interval_ms` (20 ms in `config/test.exs`).
- **Tests:** 11 (13 after the final review) in `test/oli_web/live/workspaces/course_author/full_course_preview_live_test.exs`, covering a non-member author, access revoked while waiting, a never-published project, ready on mount, waiting then entering Learn after creation, repeated checks enqueuing nothing, a Publish while open, creation failed (discarded job), update failed (pruned sync on a stale section), a reopened launch requesting creation again, and a temporary check failure (jobs table renamed inside the test transaction) that recovers. Tests that leave the view polling end by completing the creation, so no check outlives the test.
- **Deviations:**
  - No new `live_session`: the route sits in the existing workspace session and the view disables the sidebar. Same mounts, less code.
  - Exit uses the existing inline `onclick="window.close()"` pattern instead of a hook; the repository has no CSP that forbids it, and a hook would add JavaScript for one call.
  - Phases 5 and 6 were implemented together because the view is one small module. Proposed commits: the readiness follow-ups (index and `status/1`), then the launch view.
- **Checks:** `mix format` and `mix compile --warnings-as-errors` are clean. `project_preview_test.exs`, `project_preview_exclusion_test.exs`, `preview_section_updates_test.exs`, `test/oli_web/live/workspaces/course_author/`, `preview_section_management_test.exs` and `publishing_test.exs`: 473 tests, 0 failures (1 excluded). The launch view module ran three times in a row with clean ExUnit output. `requirements_trace.py --action validate` passes.
- **Manual QA:** done (2026-12-15).
- **Pending:** end to end through Learn needs MER-6241.

MER-6236 final review (2026-12-15):

Five reviewers ran in parallel (security, performance, Elixir, UI and requirements, following `docs/CODEREVIEW.md`). Fixed:

- **Requirements (AC-018):** Failed and Never published stopped checking, so a Publish or a reset made elsewhere was never detected. They now keep checking at a slower interval. Tests: a creation failure followed by a new request, an update failure followed by a Publish, and a never-published project published while open all end in Learn.
- **UI (AC-020):** the retry note lived inside the status region, so showing or hiding it re-announced the whole status. It now has its own region, always rendered. The decorative spinner is hidden from assistive technology.
- **Performance and Elixir:** failed checks retried every 3 seconds forever. They now back off (doubling, capped at 30 seconds), and settled states check every 15 seconds.
- **Security:** each check reused the author loaded at mount, so an admin demoted while waiting kept access. The author is now reloaded (and denied when locked). Test added.
- **Elixir:** an interrupted concurrent index build leaves an invalid index. `up` now drops any leftover before creating it, and `down` uses `drop_if_exists`. Verified rollback, re-run, and recovery from a leftover index on the test database.
- **Requirements (evidence):** the Publish-while-open test now publishes after the view is open, and tests were added for a remount after the preview became ready and for an unchanged status region across repeated checks.

Not taken:

- A fallback redirect when `window.close()` is refused (UI review): the PRD and Jira require Exit to close the tab "assuming success, without return tracking or fallback redirect". The entry points in MER-6238 and MER-6239 open the tab from a script, so the browser allows closing it.
- Exposing `aria-busy` for the Reset action: owned by MER-6237.

Residual risks:

- The `oban_jobs` part of `status/1` was not measured with production-size job history; the query plan there is unverified.
- The temporary-failure test renames `oban_jobs` inside its sandbox transaction, so its module must stay synchronous (commented in the file).
- The end-to-end launch through Learn is pending MER-6241.

Checks after the fixes: `mix format --check-formatted` and `mix compile --warnings-as-errors` are clean. The launch view tests (13) passed three runs in a row with clean output. The related suites: 475 tests, 0 failures (1 excluded).

## MER-6237: Reset Preview (FR-008)

Scope: [MER-6237](https://eliterate.atlassian.net/browse/MER-6237) under [MER-6217](https://eliterate.atlassian.net/browse/MER-6217), refining [FDD section 7](fdd.md#7-provisional-boundaries-for-later-sub-tasks) and the completed MER-6236 launch flow. Jira's Blocks links place it after MER-6236 and before MER-6238. Deliver one PR to the integration branch with one tested commit per phase. Review both phases against the recorded branch base `8f31602ab5fd20758b42759c8524e465dccc8e6a`.

**Interaction decision (2026-12-16):** One click on **Reset Preview** starts recovery. When a failed section exists, the visible notice beside the button explains that everyone using the shared project preview starts fresh in the replacement and that anyone with the old preview open may need to reopen it from the project. When initial creation failed and there is no section, the same action retries creation and the shared-progress notice is omitted.

### Phase 7: recover the failed preview atomically (AC-013, AC-014, AC-022 to AC-024)

- [x] Add the reset request to `ProjectPreview`. Re-read the persisted readiness and verify that the failure still matches the current section shown in the view (or the absence of one). Enqueue `ensure` for a failed first creation. Scope a replacement job to the project and expected failed section, and deduplicate repeat requests. Ready, unpublished, changed and actively updating previews cannot enqueue a replacement.
- [x] Extend the preview worker with `reset` under the existing per-project advisory lock. Before replacing, verify that the expected section is still current, readiness is still failed, and no other applicable work is live. Count an applicable reset as Updating for consumers, exclude the executing reset itself from its eligibility check, and ignore obsolete work when deriving readiness. Use the existing retry and lock-contention behavior. A job for a previous section cannot reset the replacement, even if the replacement fails later.
- [x] Resolve the latest published version under the lock and reuse the full section-creation path. Soft-delete the old section before inserting the new active row to satisfy the partial unique index, as described in the FDD. Both writes and the full build happen in the same transaction, so the externally visible switch happens only at commit, after the replacement is complete. A failure restores the old active association. Preserve the retired row's preview marker, project link and attempts, and let the new section start with fresh progress.
- [x] Preserve transactional Publish scheduling and check that Publish, updates and competing resets converge to one complete preview of the latest publication. An earlier job must leave the retired section and the replacement untouched when its work is obsolete.

Verification:

- Exercise real worker and database paths for failed, cancelled, exhausted and pruned work, including the missing-section case. Verify the replacement has a new identity, the latest publication and a complete hierarchy. Check that the old section remains queryable as a retired preview with its attempts and that other sections are untouched.
- Reject Ready, unpublished, changed or arbitrary targets, and cover available, scheduled, retryable and executing work. Exercise duplicate submissions, retries and delayed jobs against an already-replaced section. Check the status sequence through completion and after terminal history is pruned.
- Inject a failure during the build, after retirement, and verify that the previous association is recoverable and no partial replacement is visible. Verify Reset against Publish and competing work on separate database connections using existing test patterns, with explicit synchronization and cleanup of committed test data.

Phase 7 verification: all 40 preview context tests passed in the focused run. The automated lock test uses a second PostgreSQL connection to hold the project lock and verifies that Reset snoozes and yields to a newer Publish. In a separate scratch database, Publish committed while the reset transaction was paused before retirement. A second connection still observed the old active section, competing jobs snoozed, and the next sync brought the only active replacement to the latest publication.

### Phase 8: expose recovery and reject retired preview access (AC-018 to AC-024)

- [x] Wire Reset into the existing authenticated, CSRF-protected launch LiveView. Resolve the project and current failure from server-side state. Require the click to match the failure rendered to the tab. At submission, reload the author and active project and reuse the project-access check before asking `ProjectPreview` to reset. Use the same readiness path when a race makes the rendered failure stale.
- [x] Render the agreed action and notice in the Failed states. Make the button keyboard operable, associate the notice with it, and expose the pending reset with disabled submission and accessible busy/status feedback. Reuse the authorized readiness snapshot for the same-tab redirect to Learn. Delivery revalidates the section on entry. Keep Exit and the existing focus behavior. A request that fails to enqueue shows recoverable feedback and can be retried.
- [x] Gate retired `:preview` sections in the affected delivery and request paths before any enrollment or admin bypass. Check requests from an already-open preview, including navigation or activity requests that could reuse stale context. Keep active preview and ordinary learner/template access working. Verify the replacement works with ordinary enrollment where needed for delivery coverage. MER-6241 owns the preview-user context and its end-to-end launch.

Verification:

- LiveView tests cover authorized regular authors and admins, unauthorized and revoked access, stale Failed actions, both failure states, visible notice and duplicate submissions across tabs. Check that polling observes recovery started elsewhere, that enqueue failure allows retry, and that completion redirects to the replacement slug in the same tab.
- Exercise retired-section denial on affected delivery boundaries, including an admin and a request from a stale tab. Run the relevant delivery, template-preview and ordinary learner regressions. Check the one-click flow, focus and status announcements in the browser.

Before the MER-6237 PR, run format, compile and the affected preview, Publish, launch and delivery test suites. Record evidence in `requirements.yml` for AC-022 to AC-024 and complete the pending MER-6237 evidence for AC-018 to AC-020. Update AC-013 with the obsolete-work coverage and validate the trace. Run one final review of the complete MER-6237 diff using the applicable `.review/` guidelines and record the results here. The shared integration checks below still apply.

Phase 8 browser verification: Chromium activated Reset with Enter, kept focus on the disabled button while the status announced the wait, and requested Learn for the replacement in the same tab. The isolated test also committed Publish while the reset transaction was open.

Manual Orca QA found that opening the retired Learn URL as an author could fail while mounting the authoring layout. The retired-preview 404 now uses the static access-restriction layout. QA confirmed that the old URL shows the reopen message and that launching the preview again goes straight to the student login for the replacement. The launch and delivery regression run passed (161 tests, 0 failures (39 excluded), seed 534361).

Final review: independent security, performance, Elixir and UI reviews. The follow-ups keep the recovery controls mounted during Updating, keep readiness checks asynchronous, and reject retired previews on page lifecycle requests, in the graded-question component and in LTI continuations. Browser requests to the retired section explain how to reopen the preview. The end-to-end launch as the author’s preview user remains a MER-6241 check.

Final MER-6237 verification: 839 tests, 0 failures (43 excluded), seed 948423. The related suites cover preview creation and updates, Publish, the author workspace, delivery, template previews, activity and page lifecycle, graded questions and LTI. ExUnit output was clean. `mix format --check-formatted`, `MIX_ENV=test mix compile --warnings-as-errors` and requirements trace validation all passed.

## MER-6241: preview identity (FR-009; needs MER-6225)

Refined on 2026-12-29 from [MER-6241](https://eliterate.atlassian.net/browse/MER-6241), its Jira note on `type: :enrollable`, [FDD section 7](fdd.md#7-provisional-boundaries-for-later-sub-tasks) and MER-6225's [design](../author-preview-user-delivery/fdd.md) and [session-identity audit](../author-preview-user-delivery/session-identity-audit.md). Deliver one PR to the integration branch with one tested commit per phase, reviewed against base `95ee840e86`.

Decisions (2026-12-29):

- **Reuse MER-6225.** The signed `preview_ctx` token, the plug, the LiveView hook, the client transport and `PreviewAttemptOwner` carry the context. Project previews only add their own rules to them; there is no second mechanism.
- **Authorization.** A preview section requires an active section, an active project and an unlocked author with access to the project (`Accounts.can_access?/2`), checked on every request. An enrollment never grants access.
- **A project preview always runs as a preview user.** Without a valid context, a page load starts one for the logged-in author when authorized. Everything else (other people, real learners even if enrolled, API requests) is rejected. This closes the case of a lost token in a browser with a real learner.
- **The token belongs to its section.** In a project preview, a token issued for another section is a mismatch: pages re-enter with a fresh context and APIs return 403. Attempts of a preview section are accepted only with that section's context.
- **Student-only by section type.** The enrollment keeps the role rule (instructor for admins), but role lookups inside a preview section always answer learner, and admin bypasses for reviews do not apply. One rule covers audience content, reviews, LTI roles and activities.

### Phase 13: preview context for project previews (AC-026, AC-027)

- [x] Add the project-preview rule to `Oli.Delivery.PreviewContext.authorize/2`, and make the section match part of `OliWeb.PreviewContext.validate/3` for preview sections.
- [x] Make `OliWeb.PreviewContext.resolve/5` require a context in preview sections, with or without a real login. `SetSection` refuses a preview section mounted without one.
- [x] Bind attempts of preview sections to the context's section in `PreviewAttemptOwner`.
- [x] Establish the context in the launch view's readiness check and add it to the Learn redirect. A provisioning failure is retried like any other temporary failure.

Verification: domain, transport, plug, hook and launch tests for authors, admins, members removed, inactive projects, retired sections, foreign, forged, stale and mismatched tokens, with and without a real learner. Existing shell tests enter as the author instead of as a directly enrolled learner.

### Phase 14: student-only presentation for every role (AC-025)

- [x] Answer learner for role lookups in preview sections (`Sections.delivery_context_roles/2`, used by `get_context_roles`, `get_user_roles` and the superactivity enrollment).
- [x] Drop the admin bypass for attempt reviews and the gradebook and enrollment exports in preview sections.
- [x] Audit the delivery paths that branch on `:enrollable` or `:blueprint`, and the session-identity paths, for project previews. Record the result here.

Verification: the enrollment role stays as MER-6220 defines, including after a reset; instructor-only content, other users' attempts and exports stay closed to an admin's preview user; ordinary and template sections keep their roles.

Audit results (2026-12-29). MER-6225's [session-identity audit](../author-preview-user-delivery/session-identity-audit.md) still covers the shared paths; these are the ones specific to project previews:

| Path | Finding | Handling |
|---|---|---|
| Student delivery paths matching `type: :enrollable` | None. The remaining matches are authoring, listings, remix, creation and paywall, which MER-6235 already closes to preview sections or which never apply to them | No change. `:preview` follows the default (non-blueprint) branch |
| `ContextRoles` / `Sections` role lookups (audience, page context, review policy, paywall, account labels, LTI claims, superactivity) | An admin's preview user acted as an instructor | Fixed in one rule, `Sections.delivery_context_roles/2` |
| `PageDeliveryController.review_attempt/2`, `ReviewLive` | The author's admin role bypassed the student's review rules | Fixed for preview sections |
| LTI delivery launch (`LtiController.authorize_redirect/2`) | An invalid preview user in the login hint fell back to the learner logged in to the browser, and admins launched with administrator roles | Fixed: the launch is refused, and tools always see a learner |
| LTI deep-link configuration, `AuthorizeSection` (exports, bulk enrollment), scheduling API | Open to admins in a preview section | Closed, as management features. This resolves MER-6235's note on `InviteController.create_bulk/2` |
| Activity documents with `mode=preview` (`Api.ActivityController`) | Returned the authoring model, with the answers, to admins | Closed in preview sections (final review) |
| Direct reads of session `current_user_id` / `user_token` | Only login, invitations and tech support remain | Kept: they concern the real account |
| Activity, state, blob, discussion and trigger requests, the user socket | Read `current_user` or the socket's validated user | No change |
| xAPI video events keyed by section and activity reports | Their routes have no section slug, so an enrolled learner without a context was accepted | Closed: they require the section's own context (final review) |
| Student header (account menu, logo link) | An admin got the authoring menu and a link to the authoring workspace | Fixed: same header as the preview user (final review) |
| `Sections.fetch_instructors/1` (AI assistant, superactivity context) | Listed an admin's preview user as an instructor | Fixed: a preview section has no instructors (final review) |

### Phase 15: end-to-end coverage and final review (AC-025 to AC-027)

- [x] Integration tests over real preview sections: launch to Learn, page and activity for an author and an admin; two project previews, a learner tab and an admin section preview in one browser session; attempts, progress and grading; reset of the preview user.
- [x] Run the affected suites, format, compile and frontend preview-context tests. Record evidence for AC-025 to AC-027 and the pending identity parts of AC-017, and validate the trace.
- [x] Final review of the complete diff following `.review/`.

Tests: `test/oli_web/live/delivery/student/full_course_preview_identity_test.exs` runs the flows above through the router. A graded attempt is started one level below its request, because `PageLifecycle.start/6` sets a transaction isolation level that the test sandbox refuses. The full backend suite, run in two halves: 12,306 tests and 40 doctests, one failure (`Oli.Utils.JSONValidationTest`, a 5-second task timeout under load that passes on its own).

Final review (2026-12-29), with separate Elixir and performance, and security and requirements reviewers. No critical or high findings.

- **Fixed:** the admin's account menu and logo link, the two APIs that name the section only by id, the instructor list and `mode=preview` activity documents (see the phase 14 table).
- **Accepted:**
  - When Reset Preview finds the preview already up to date and the preview user cannot be created, the launch view shows the failed-reset message. The next status check recovers by itself.
  - Authors without a token cost one more section query on each delivery LiveView mount, needed to know that the section is a project preview.
- **Changed after PR review (2026-12-30):**
  - An already open LiveView in a project preview checks the author's access, the preview user and the section before each event, through `PreviewContext.revalidate/3`. Previews of other sections keep MER-6225's rule (its FDD section 10), which checks on the next mount.
  - An LTI launch from a project preview uses the preview user of its single validation.
  - xAPI video events keyed by page attempt require the section's own context, like the ones keyed by section.
- **Existing behavior outside this ticket:**
  - `DirectedDiscussionChannel` does not authorize joins, in any section.
  - Sign Out in the student menu ends the browser's learner login, in every preview that uses a preview user.

## MER-6238: Publish entry point and preview shell (FR-010)

Refined on 2026-12-18 from [MER-6238](https://eliterate.atlassian.net/browse/MER-6238), the MER-6217 description, FDD sections 7 and 8 and the design brief [design/publish-entry-and-preview-banner.md](design/publish-entry-and-preview-banner.md). Deliver one PR to the integration branch with one tested commit per phase.

Decisions (2026-12-18):

- **Design.** The brief is the visual contract. The Publish page keeps its tables, flash and LTI button. Only the Latest Publication badge is restyled, and the new button is added beside it. The banner says "Preview Mode", reuses MER-6215's visuals and scrolls with the page (non-sticky). Dark mode uses semantic tokens and MER-6215's dark Exit treatment. Template and product previews keep their current banner and `DELETE` exit.
- **Mode detection.** Full course preview mode is derived on the server from `section.type == :preview`, not from a session key. The existing assign points are `OliWeb.Plugs.SetTemplatePreview` and `OliWeb.LiveSessionPlugs.SetPreviewMode`. Retired sections are already rejected by `RequireSection` and `SetSection`.
- **Opening the tab.** The tab is opened by client-side script inside the click handler, so Exit can close it later. The existing `phx:template-preview-open` listener runs after a server round trip, which popup blockers may refuse; a client-side `JS.dispatch` with a small listener avoids that. Whether `noopener` still lets the opened tab close itself is checked in the browser before the choice is final.
- **Identity stays in MER-6241.** Until MER-6241 lands, an author entering Learn is denied on the integration branch. Tests and browser checks of the shell use a learner enrolled directly in a preview section. The end-to-end check as an ordinary author is recorded as pending MER-6241 in the PR.
- **Title shown in Learn (decided 2026-12-18).** The project title, which the preview section already gets at creation, as in Figma. The banner identifies the mode.

### Phase 9: Publish entry point (AC-028)

Goal: Publish shows the restyled badge and Preview published course, which opens the launch view in a new tab.

- [x] In `OliWeb.Projects.PublicationDetails`, restyle the Latest Publication badge with tokens and add a `flex flex-wrap` row with the `Button` `:secondary` `:sm` "Preview published course" and a chevron. The button renders only when a latest publication exists. Both `PublishLive` and the legacy `Projects.PublishView` render the component, so both get the button.
- [x] The button's accessible name announces the new tab (sr-only "(opens in a new tab)"). Activation opens `/workspaces/course_author/:project_id/full_course_preview` from script without changing the Publish tab.
- [x] Add the client-side listener, or reuse an existing one if it already fits, with a short module comment on why the tab must be script-opened.

Verification:

- AC-028: extend `test/oli_web/live/workspaces/course_author/publish_live_test.exs` and `test/oli_web/live/publish_live_test.exs`. The button and badge show for a published project with and without pending changes, and nothing shows for a never-published project. The accessible name includes the new-tab text, and the button targets the launch route for that project. The existing changes table and active-sections table still render. Unauthorized and unpublished launches are already covered by the MER-6236 launch view tests; reference them in the evidence.
- Browser on `localhost:4002`: keyboard activation, visible focus, a new tab opening while Publish stays intact, light and dark mode, 200% zoom.

Phase 9 results (2026-12-18):

- The button dispatches the existing `phx:template-preview-open` window event on the client (`JS.dispatch`), so `window.open(url, "_blank", "noopener")` runs inside the click. No new listener was needed. A comment on the listener in `assets/src/phoenix/app.ts` records both uses.
- `noopener` check: in a standalone Chrome check, a tab opened this way, then redirected (history length 2), closed itself with `window.close()`. Firefox and Safari were not available to automate. They remain a residual risk until the browser pass.
- Tests: two tests in each Publish test module, covering the badge, the button, its new-tab text and launch URL with the tables intact, and nothing shown before the first publication. Both modules pass (54 tests, 0 failures). `mix format --check-formatted` and `MIX_ENV=test mix compile --warnings-as-errors` are clean.
- The browser pass (keyboard, focus, light and dark mode, 200% zoom, Firefox and Safari closing) runs once at the end of MER-6238, together with phase 10's (user decision, 2026-12-18).

### Phase 10: preview shell (AC-029, AC-030)

Goal: every student page of an active preview section shows the banner and the student-only shell, and learner flows that don't apply are skipped.

- [x] Assign full course preview mode for `:preview` sections in `SetTemplatePreview` and `SetPreviewMode`. Extend `Layouts.template_preview_banner/1` with the full-course variant from the brief (`role="region"`, label as text, primary Exit with `onclick="window.close()"`). Pass the assign in `student_delivery.html.heex`, `student_delivery_lesson.html.heex` and `page.html.heex`.
- [x] Student-only presentation: `PreviewViewSwitch.preview_view/1` returns `nil` for `:preview` sections, so admins (enrolled as instructors by the MER-6220 role rule) get no instructor header, view selector or Return link. Keep MER-6223's My Notes and learner Class Notes.
- [x] Bypass learner flows that don't apply, by section type:
  - the welcome or onboarding redirect in `EnsureUserSectionVisit`;
  - the research consent redirect in `EnsureResearchConsent`;
  - the paywall: confirm that preview sections never require payment, and bypass it like template preview if they can;
  - the required survey: already skipped while `required_survey_resource_id` is nil; add a test to keep it that way.
- [x] Schedule-dependent views must not fail without dates. Check `ScheduleLive`'s unscheduled-agenda fallback (`hd/1` on a possibly empty map) and the Home `section_start_date` attribute with a nil start date. Fix only what fails.
- [x] Decide the Learn title with the user and apply it.

Verification:

- AC-029: extend `test/oli_web/components/delivery/layouts_test.exs` for the variant: label, Exit button with `type="button"` and the close handler, and the region label. Template preview output is unchanged. Delivery tests on Home, Learn, a lesson and a page of a preview section show the banner and no instructor header, including for an admin enrolled as instructor. Ordinary and template-preview sections are unchanged.
- AC-030: a learner in a preview section reaches Learn without the welcome, consent, survey or paywall redirects. The Schedule and Home pages render without dates. Ordinary sections keep every gate.
- Browser on `localhost:4002` with a learner enrolled directly in a preview section: banner on every page, keyboard focus on Exit, Exit closing a script-opened tab, light and dark mode, reflow at 200 to 400% zoom.

Phase 10 results (2026-12-18):

- Full course preview mode is assigned from `section.type == :preview` in `SetTemplatePreview` and `SetPreviewMode`, and the three delivery layouts pass it to `template_preview_banner/1`, which has a Full Course Preview clause (MER-6215 visuals, `role="region"`, Exit preview with `onclick="window.close()"`). The template banner is unchanged.
- `PreviewViewSwitch.preview_view/1` returns `nil` for preview sections, so no instructor header or view selector appears, even for instructors and admins.
- Bypasses by section type: the onboarding redirect (`EnsureUserSectionVisit`) and research consent (`Delivery.user_research_consent_pending?/2`, used by both the plug and the LiveView hook). The required survey and paywall need no change: the preview section is created without a survey or payment, and a test keeps it that way. Schedule, Assignments and Home render without section dates, so no fix was needed.
- Tests: `test/oli_web/live/delivery/student/full_course_preview_shell_test.exs` (5 tests over a real preview section created by `ProjectPreview`), plus one test each in `layouts_test.exs` and `preview_view_switch_test.exs`. Without the bypasses and the switch rule, 4 of the 5 shell tests fail.
- Regression run (`requirements.yml` command for AC-028 to AC-030): 1350 tests, 0 failures (42 excluded), seed 136346, with clean ExUnit output. An earlier run had one failure in `discussions_live_test.exs:749`, which passed three times in isolation and in the rerun; it is unrelated to this change. `mix format --check-formatted` and `MIX_ENV=test mix compile --warnings-as-errors` are clean.

Publish header alignment (2026-12-18, after the manual pass): the whole header block now follows Figma node `546:55564` (see the brief). "Publication Details" was removed, the title, description, status sentence, Connect with LTI 1.3 and the button's background match the design, and the Publish tests were updated (`publish_live_test.exs` in both locations and `course_author_test.exs`: 81 tests, 0 failures).

MER-6238 final review (2026-12-18), with separate security, performance, Elixir and UI reviewers following `.review/`:

- Security and performance: no findings. The new checks only read the already-loaded `section.type`, and the bypasses grant no access.
- Elixir: no blocking findings. Two shell test names promised more than they asserted; they were renamed or completed, and the helper moved to the end of the module. The consent test does exercise the bypass: it fails when the bypass is removed.
- UI: the banner region is now labelled by its visible "Preview Mode" text (`aria-labelledby`). Not taken: a fallback when `window.close()` is refused (a tab not opened by the button), because the PRD and Jira require Exit to close the tab "assuming success" with no fallback redirect.
- Rerun after the fixes: shell and layout tests, 33 tests, 0 failures.
- Left for the browser pass at the end of MER-6238: dark-mode contrast of the badge and the banner text, the focus ring of the secondary button, `window.close()` with `noopener` in Firefox and Safari, and the badge and button wrapping at 320px.

PR #7127 review follow-ups (2026-12-21):

- Full-screen adaptive lessons and their attempt reviews render outside the delivery layouts, so `Layouts.adaptive_full_course_preview_banner/1` shows the banner fixed at the top and pushes the adaptive header, tools and stage down, like the instructor preview header does. `advanced_delivery.html.eex` and `LessonLive`'s chromeless view render it, except for pages with `displayApplicationChrome`, whose iframe sits inside a lesson layout that already shows the banner, and inside the secure assessment shell.
- Both `AuthorizeSectionPreview` hooks (HTTP and LiveView) redirect a preview section to student delivery, so instructors and admins cannot open Instructor View in it.
- Tests: the shell, page delivery controller and lesson tests cover both changes. Regression run (`requirements.yml` command for AC-029, now also with `test/oli_web/live/delivery/instructor`): 1436 tests, 0 failures (42 excluded), seed 173373.

Before the MER-6238 PR, run format, `mix compile --warnings-as-errors` and the affected Publish, launch, delivery, template-preview and layout suites. Record evidence in `requirements.yml` for AC-028 to AC-030, plus the Publish entry-point part of AC-017, and validate the trace. Run one final review of the complete MER-6238 diff using the applicable `.review/` guidelines (security, performance, Elixir, UI) and record the results here.

## MER-6239: Review card (FR-011)

Refined on 2026-12-22 from [MER-6239](https://eliterate.atlassian.net/browse/MER-6239), the MER-6217 description and the design brief [design/review-card.md](design/review-card.md). Deliver one PR to the integration branch with one tested commit per phase.

Decisions (2026-12-22):

- **Scope.** The brief is the visual contract: page title, Automated Review card and Full Course Preview card. The review logic, events, subscriptions and results area (filters, warnings list and details) keep their behavior and styles. Neither Review page has a chart, so "the chart" in Jira is read as that results area.
- **Both Review pages.** `Workspaces.CourseAuthor.ReviewLive` and the legacy `Qa.QaLive` render the same cards component, as Publish does with `PublicationDetails`. The working-content "Preview Course" link is removed from both. Page previews from the editor are unchanged.
- **Draft-change count.** Review needs only the number, so it uses a count query instead of `Publishing.diff_publications/2`, which loads every revision of both publications plus their links. On the four largest published projects of a local database (5,200 to 7,400 resources) the diff took 1.6 to 2.3 s and the SQL count 0.04 to 0.19 s, with equal results (0, 8, 0 and 0 changes).
- **Loaded on mount, not asynchronously.** With that cost, the card is complete on first render. It needs no loading state, layout shift or live announcement. The card does not subscribe to publications: a stale card is harmless because the launch view resolves the latest publication itself.
- **Identity stays in MER-6241.** Entering Learn as an ordinary author remains pending there, as in MER-6238.

### Phase 11: draft-change count (AC-031)

Goal: the number of draft changes is available without loading the content of both publications.

- [x] Add a documented function to `Oli.Publishing` that counts, in one query, the resources that differ between a published and a working publication: added, deleted, or pointing to another revision. Ignore deleted revisions on both sides, as `get_resource_revisions_for_publication/1` does.

Verification:

- `test/oli/publishing_test.exs`: no changes, a changed, an added and a deleted resource, a combination of them, and a resource deleted in both publications. Each case also asserts that the count equals `map_size(diff_publications(...).changes)`, so Review and Publish cannot show different numbers.

### Phase 12: Review cards (AC-031 to AC-033, Review entry point of AC-017)

Goal: both Review pages show the two cards in the three publication states, with the existing review intact.

- [x] Add the cards component next to `PublicationDetails`, following the brief: labelled sections with `h3` headings, badge, description, draft notice (singular and plural), supporting text and actions. It receives the project, the publication state and the Publish path of the page that renders it.
- [x] Resolve the publication state on mount from the latest published publication, the working publication and the phase 11 count. Skip the count when the project was never published.
- [x] Open full course preview reuses the client-side `phx:template-preview-open` dispatch from Publish, with the sr-only new-tab text. Go to Publish navigates in the same tab.
- [x] Render the component in `ReviewLive`, with the title styled as on Publish, and in `QaLive`. Keep the "Run review" event, id and `phx-disable-with`.

Verification:

- AC-031: LiveView tests for both pages cover never published (no preview action), published without drafts, and published with one and with several draft changes. They check version, count, text and which actions are present.
- AC-032 and AC-017: the action targets the project's launch route and announces the new tab, and "Preview Course" is gone. Running a review, filtering, selecting and dismissing a warning still work and leave the card in place. Update the "Preview Course" and "Run Review" assertions in `test/oli_web/live/workspaces/course_author_test.exs`.
- AC-033: section and heading association, action names, and the draft notice as text. The card has no dynamic updates, so there is nothing to announce.
- Regression: `test/oli/publishing_test.exs`, `test/oli_web/live/qa_logic_test.exs`, `test/oli_web/live/publish_live_test.exs`, `test/oli_web/live/workspaces/course_author_test.exs` and `test/oli_web/live/workspaces/course_author/`.
- Browser, once at the end of MER-6239: the three states against Figma, light and dark mode (including the "Publish to unlock" badge), stacked layout, 200 to 400% zoom, keyboard and focus, the results area below the cards, and the load time of Review on a large project.

Before the MER-6239 PR, run format, `mix compile --warnings-as-errors` and the suites above. Record evidence in `requirements.yml` for AC-031 to AC-033 and the Review part of AC-017, and validate the trace. Run one final review of the complete MER-6239 diff using the applicable `.review/` guidelines (security, performance, Elixir, UI) and record the results here.

MER-6239 results (2026-12-22):

- The legacy Review page crashed as soon as a review had warnings, because its filter components had no `id`. The new tests exposed it, and it is fixed here.
- The "Publish to unlock" badge blended into the dark card, so it uses a translucent white fill (`white/20`) in dark mode.
- Regression run (`requirements.yml` command for AC-031 to AC-033): 502 tests, 0 failures (1 excluded), seed 127502, with clean ExUnit output. `mix format --check-formatted` and `MIX_ENV=test mix compile --warnings-as-errors` are clean.
- Final review, with separate security, performance, Elixir and UI reviewers following `.review/`: no blocking findings. The only finding, the dark badge, is fixed.
- The three buttons use a white focus ring in dark mode, like Exit preview, because the default ring of `Button` has 2.79:1 contrast on the dark card. The primitive itself is unchanged.

## Final completion

- [ ] Integration checks on the integration branch, synced with `master`:
  - full `mix test` with clean ExUnit output;
  - frontend tests for touched assets;
  - migration run, rollback and re-run;
  - a manual pass of first launch, Publish while previewing, a forced failure followed by Reset, and two tabs (real learner and preview).
- [ ] Requirements coverage: every AC in `requirements.yml` has recorded evidence, and `requirements_trace.py --action validate` passes.
- [ ] Independent review of the complete deliverable before the `[INTEGRATION]` PR, following `.review/` (security, performance, Elixir, UI, requirements).
- [ ] Validate the MER-6236 launch view UI with design: it was built without a Figma frame (decided 2026-12-15).

Record concise verification results, material deviations and remaining blockers here.
