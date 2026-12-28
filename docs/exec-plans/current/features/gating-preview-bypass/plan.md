# Gating Preview Bypass - Delivery Plan

Scope and reference artifacts:
- PRD: `docs/exec-plans/current/features/gating-preview-bypass/prd.md`
- FDD: `docs/exec-plans/current/features/gating-preview-bypass/fdd.md`
- Requirements: `docs/exec-plans/current/features/gating-preview-bypass/requirements.yml`

## Scope
Deliver MER-6213 as a single PR from `feature/MER-6213-instructor-preview-actions` to `master` (MER-6212 is merged to master):

- restriction calculated for admins too (silent admin bypass removed);
- Student Preview note with Preview Page / Show Restricted View on basic, graded and adaptive pages;
- Instructor View "Page Access Conditions" banner with links to Assessment settings and the Advanced gating tool.

Guardrails:
- No schema changes, migrations, feature flags or telemetry.
- No change to gate configuration, evaluation for learners, student exceptions or the settings screens.
- No change to the `InstructorPreviewNote` label or styling (MER-6212).
- No temporary attempt storage or automatic reset.
- UI work follows the repo-local `ui_workflow` (`.agents/ui-workflow/README.md`).

## Clarifications & Default Assumptions
- Product questions are parked (PRD section 14); the plan follows the PRD assumptions: graded reveal keeps attempt rules, banner shows for page or ancestor gates with both links, Eli's comment is covered by ancestor gates.
- Eligibility is `PreviewViewSwitch.preview_view/1 == :student` on a page restricted by gating, outside a secure assessment session, decided at LiveView mount (each toggle checks that decision) and on every controller request.
- Note placement on the revealed full-screen adaptive page has no Figma frame; decided in the Phase 2 brief (centered max-720 px strip below the Student Preview header).
- Long suites (`mix test` full run) are run by the developer on request; phases list the targeted commands.
- Commits follow `[MER-6213]` and are created only when requested.

## Phase 1: Restriction Calculation For All Previewers
- Goal: admins and instructors get the same calculated restriction as learners on every entry, with no silent bypass.
- Tasks:
  - [x] Remove the `true = _is_admin` clause from `InitPage.blocking_gates/4` (now `/3`); stop passing `is_admin?` to `PrologueState.build/4` (AC-001, AC-003).
  - [x] Remove the admin clause and the `is_admin?` option from `PrologueState.build/4` and its `blocking_gates/4` (now `/3`); update `@doc` (AC-003).
  - [x] Remove the `is_admin` pass-through in `MaybeGatedResource.enforce_gating/3` (AC-003).
  - [x] Confirm gates on a Unit or Module ancestor block the page for a previewer (AC-010).
- Testing Tasks:
  - [x] Update existing tests that assert the admin bypass (none found; existing gating, prologue, lesson and page delivery tests pass unchanged).
  - [x] Add LiveView tests: an admin and an instructor on a gated basic page and a gated graded prologue see the student restriction message (AC-001, AC-003); a gate on the parent Unit blocks the page (AC-010).
  - [x] Plug tests: an instructor and an admin get the 403 restriction page on a gated full-screen adaptive practice page (AC-003, AC-009 groundwork).
  - Command(s): `mix test test/oli_web/live/delivery/student/lesson_live_test.exs test/oli_web/live/delivery/student/prologue_live_test.exs test/oli_web/plugs`, `mix format --check-formatted`
- Definition of Done:
  - No admin short-circuit remains in the three entries; targeted tests green; no compiler warnings.
- Gate:
  - Gate A: restriction tests pass for instructor and admin, learner tests unchanged.
- Dependencies:
  - None.
- Parallelizable Work:
  - Phase 2 (UI brief) can run at the same time.

## Phase 2: Governed UI Brief (`ui_workflow`)
- Goal: an implementation-ready brief mapping Figma `484-15826`, `529-11932` and `484-15942` to tokens and components.
- Tasks:
  - [x] Run the `ui_workflow` brief step: note placement above the page header, toggle button variant, status region, Instructor View banner styling and link tokens, light and dark mode (AC-002, AC-005, AC-011, AC-017).
  - [x] Decide the note placement on the revealed full-screen adaptive page (AC-009).
- Testing Tasks:
  - [x] Review the brief against the three Figma frames and the MER-6212 note component.
  - Command(s): none (document step).
- Decisions (approved 2026-12-16): banner reuses `InstructorPreviewNote.note/1` via a new `:message_content` slot and `preview_label={false}`; revealed full-screen adaptive note is a centered max-720 px strip below the Student Preview header; the student-facing restriction message is not restyled.
- Definition of Done:
  - Brief stored in the `ui_workflow` memory location outside the repo, covering every UI element of Phases 3 to 6.
- Gate:
  - Gate B: brief agreed before UI markup in Phases 3 to 6 is finalized.
- Dependencies:
  - None.
- Parallelizable Work:
  - Phase 1.

## Phase 3: Shared Toggle And Basic Pages (`LessonLive`)
- Goal: restricted → revealed → restricted works on basic pages and adaptive pages with chrome, for previewers only.
- Tasks:
  - [x] Add `OliWeb.Delivery.Student.GatingPreview` with `@moduledoc`, `eligible?/1`, `note/1` (both copies, stable `gating-preview-toggle` id), `status/1` (`role="status"` region rendered in the layout) and `toggle/1` (AC-002, AC-005, AC-017, AC-018, AC-020).
  - [x] Assign `gating_preview_eligible?`, `gating_preview_revealed?: false` and `gating_preview_status: ""` in `GatingPreview.on_mount/4`, added to the lesson and prologue live_sessions after `SetInstructorPreviewReturn`.
  - [x] `LessonLive`: restricted clause matches `show_blocking_gates?: true` with a guard that fails closed (only `gating_preview_revealed?: true` skips it) and falls back to `[]` objectives because the adaptive-with-chrome mount never assigns them (pre-existing crash for learners on a gated adaptive page with chrome); render the note in the restricted, practice, graded and adaptive-with-chrome clauses when eligible (AC-001, AC-002, AC-004, AC-005, AC-006, AC-019).
  - [x] `handle_event("toggle_gating_preview", ...)` via `GatingPreview.toggle/1`; focus returns to the re-created toggle through the existing `js-exec` push event and a `data-focus={JS.focus()}` attribute (a `phx-mounted` focus lost to the outline panel's own `phx-mounted` focus when the panel was open); status region in `student_delivery_lesson.html.heex` (AC-004, AC-014, AC-018, AC-020). No `load_survey_scripts` re-push needed: the layout hook already loads activity scripts.
- Testing Tasks:
  - [x] Instructor and admin cycle on a basic page: note copy, button label, same toggle id, status text, warning and content never together (AC-002, AC-004, AC-005, AC-006, AC-007, AC-018, AC-019, AC-020).
  - [x] Learner: no note, forged event keeps the warning (AC-013, AC-014).
  - [x] Revealing a page under a gated Unit (AC-010).
  - [x] Unit tests for `GatingPreview.eligible?/1`, `on_mount/4` and `toggle/1`.
  - [x] Instructor cycle and learner restriction on a gated adaptive page with chrome (AC-001, AC-013).
  - Command(s): `mix test test/oli_web/live/delivery/student/lesson_live_test.exs test/oli_web/live/delivery/student/gating_preview_test.exs`
- Definition of Done:
  - Basic-page cycle works in the browser with activities loading after reveal; tests green; public functions documented.
- Gate:
  - Gate C: basic-page cycle verified in tests and manually.
- Dependencies:
  - Phase 1, Phase 2.
- Parallelizable Work:
  - Phase 6 (Instructor View banner).

## Phase 4: Graded Pages (`PrologueLive`)
- Goal: the same cycle on graded pages, with attempt rules unchanged.
- Tasks:
  - [x] Assign the reveal state in the prologue live_session through `GatingPreview.on_mount/4`.
  - [x] `PrologueLive`: warning when `@show_blocking_gates? and not @gating_preview_revealed?`, terms otherwise; note above the header when eligible; same event handler (AC-008). `page_context` is a temporary assign, so the terms take `page` and `effective_settings` from the kept `@page_revision` and `@effective_settings` (the terms are first rendered on reveal).
- Testing Tasks:
  - [x] Instructor and admin cycle on a gated graded page; `allow_attempt?` unchanged after reveal (AC-008).
  - [x] Learner sees no note; forged event is a no-op (AC-013, AC-014).
  - Command(s): `mix test test/oli_web/live/delivery/student/prologue_live_test.exs`
- Definition of Done:
  - Graded cycle works; tests green.
- Gate:
  - Gate D: graded cycle verified.
- Dependencies:
  - Phase 3 (`GatingPreview`).
- Parallelizable Work:
  - Phase 5, Phase 6.

## Phase 5: Full-Screen Adaptive Pages (Controller)
- Goal: the cycle on `/adaptive_lesson/:revision_slug`, enforced in `MaybeGatedResource`.
- Tasks:
  - [x] `MaybeGatedResource`: previewer with `preview_gating=revealed` continues and gets `gating_preview` assigned; previewer without it gets the restriction page with the note; everyone else keeps today's 403 (AC-009, AC-013, AC-014).
  - [x] `gated_resource_unavailable.html` and the adaptive full-screen page render `GatingPreview.note/1` with the form toggle, `autofocus` after a toggle reload, and pre-filled status text (AC-009, AC-017, AC-018, AC-020).
  - [x] Confirm `template_preview_mode` is excluded at plug time (confirmed: `SetTemplatePreview` runs in `:require_section`).
  - [x] `MaybeGatedResource`: once gates block, attempt reviews are classified by the attempt's resource access: another user's attempt on the same section and page skips the reviewer's own gating for admins and section instructors (others get the plain restriction); the requester's own attempt follows the graded policy and can be revealed; an attempt from another section or page always gets the plain restriction (no policy, no reveal) (AC-003, AC-014).
- Testing Tasks:
  - [x] Controller tests: previewer restricted page has the note and Preview Page form; `preview_gating=revealed` renders the adaptive app with Show Restricted View; learner with the parameter gets the 403 restriction page (AC-009, AC-013, AC-014).
  - [x] Attempt review tests: an admin reviews a learner's attempt on a gated graded adaptive page; attempts from another page or another section keep the gate, also with `preview_gating=revealed` (instructors and admins) and under an `allows_review` gate; a previewer can reveal the review of their own attempt; a learner's own review stays restricted (AC-003, AC-014).
  - Command(s): `mix test test/oli_web/plugs/maybe_gated_resource_test.exs`
- Definition of Done:
  - Adaptive cycle works in the browser; tests green.
- Gate:
  - Gate E: adaptive cycle verified; learner negative test green.
- Dependencies:
  - Phase 3 (`GatingPreview`).
- Parallelizable Work:
  - Phase 4, Phase 6.

## Phase 6: Instructor View Banner
- Goal: gated pages in Instructor View show the "Page Access Conditions" banner with both links.
- Tasks:
  - [x] Extend `InstructorPreviewNote.note/1` with an optional `:message_content` slot and `preview_label` attr (default `true`), keeping existing output; update its tests.
  - [x] Add `OliWeb.Components.Delivery.PageAccessConditionsBanner` with `@moduledoc` and `banner/1` (reuses `note/1` with `preview_label={false}`) (static `role="note"`, links to `/sections/:slug/assessment_settings/settings/all` and `/sections/:slug/gating_and_scheduling`) (AC-011, AC-017).
  - [x] Render it in both `PreviewLessonLive` render clauses and the adaptive instructor preview template when `resource_gating_index` has the page (AC-011, AC-012).
- Testing Tasks:
  - [x] `PreviewLessonLive` tests: banner and both hrefs on a gated page and on a page under a gated Unit; no banner on an ungated page (AC-011, AC-012).
  - Command(s): `mix test test/oli_web/live/delivery/instructor/preview_lesson_live_test.exs`
- Definition of Done:
  - Banner matches the brief; tests green.
- Gate:
  - Gate F: banner verified.
- Dependencies:
  - Phase 2.
- Parallelizable Work:
  - Phases 3, 4 and 5.

## Phase 7: Integrity, Visual QA And Review
- Goal: prove no student-facing change and close UI fidelity and review.
- Tasks:
  - [x] Integrity tests: after revealing, `Gating.blocked_by/3` for the previewer and a student returns the same gates, and gating condition, exception and attempt row counts are unchanged (AC-015, AC-016).
  - [x] `ui_workflow` visual QA against the three Figma frames, light and dark; keyboard-only and screen-reader pass on basic, graded and adaptive pages (AC-017, AC-018, AC-019, AC-020). Done in Chrome with keyboard and ARIA/focus inspection; a real screen-reader (VoiceOver) pass was not run (developer decision).
  - [x] `harness-review` over the full diff with the security, performance, Elixir and UI guides.
  - [x] Update `requirements.yml` proofs.
- Testing Tasks:
  - [x] Full suite, run by the developer: `mix test`; ExUnit output clean. Passed.
  - Command(s): `mix test`, `mix format --check-formatted`, `mix compile --warnings-as-errors`
- Definition of Done:
  - All ACs have proofs; review findings resolved or explicitly deferred.
- Gate:
  - Gate G: full suite green and review clean; ready for PR.
- Dependencies:
  - Phases 1 to 6.
- Parallelizable Work:
  - Integrity tests can start after Phase 3.

## Parallelization Notes
- Phase 1 and Phase 2 run together.
- After Phase 3, Phases 4, 5 and 6 are independent (Phase 6 only needs Phase 2).
- Single developer: run in order 1 → 2 → 3 → 4 → 5 → 6 → 7.

## Phase Gate Summary
- Gate A: restriction calculated for instructors and admins, learners unchanged.
- Gate B: UI brief agreed.
- Gate C: basic-page cycle verified.
- Gate D: graded cycle verified.
- Gate E: adaptive cycle verified with learner enforcement.
- Gate F: Instructor View banner verified.
- Gate G: integrity, visual QA, full suite and review complete.
