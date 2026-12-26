# Gating Preview Bypass - Functional Design Document

## 1. Executive Summary
Gating restrictions are always calculated with `Oli.Delivery.Gating.blocked_by/3`, also for admins, and kept separate from a per-view, in-memory "revealed" flag that only Student Preview previewers can turn on.

- LiveView entries (`LessonLive`, `PrologueLive`) keep `show_blocking_gates?` as the calculated restriction and add `gating_preview_revealed?` (default `false`). A shared component renders the MER-6212 `InstructorPreviewNote` with a toggle button; a polite status region in the lesson layout announces each change. The `toggle_gating_preview` event flips the flag only when `preview_view == :student`; otherwise it is a no-op.
- The controller entry for full-screen adaptive pages (`Oli.Plugs.MaybeGatedResource` → `PageDeliveryController.page_fullscreen`) uses a GET form button that reloads the page with `preview_gating=revealed`. The plug honors the parameter only for Student Preview previewers.
- The silent admin bypass in `InitPage`, `PrologueState` and `MaybeGatedResource` is removed, so admins see the restricted view first, like instructors.
- Instructor View (`PreviewLessonLive` and the adaptive instructor preview template) shows a static "Page Access Conditions" banner when the page or an ancestor appears in `section.resource_gating_index`, linking to `/sections/:slug/assessment_settings/settings/all` and `/sections/:slug/gating_and_scheduling`.

Nothing is persisted. Gate configuration, exceptions and prerequisite completion are never touched.

## 2. Requirements & Assumptions
- Functional requirements:
  - FR-001 (AC-001, AC-002, AC-003): restricted view with the student message and the note with Preview Page, for instructors and admins.
  - FR-002 (AC-004, AC-005, AC-006): reveal and restore cycle with the note copy and button label switching.
  - FR-003 (AC-007, AC-008, AC-009, AC-010): basic (`LessonLive`), graded (`PrologueLive`) and adaptive (controller) entries, plus gates inherited from Unit and Module ancestors.
  - FR-004 (AC-011, AC-012): Instructor View banner on gated pages only.
  - FR-005 (AC-013, AC-014, AC-015, AC-016): previewer-only, server-enforced, display-only bypass with no new persistence.
  - FR-006 (AC-017, AC-018, AC-019, AC-020): semantics, focus retention, no focusable hidden content, polite announcements.
- Non-functional requirements:
  - Eligibility is decided server-side when the LiveView mounts (each toggle event checks that decision) and on every controller request. Like other LiveView authorization, a role change applies on the next page load.
  - Learner code paths keep today's queries and output.
  - Tailwind and existing tokens only; Figma fidelity through `ui_workflow`.
- Assumptions (from the PRD):
  - Student Preview eligibility is `OliWeb.Delivery.Instructor.PreviewViewSwitch.preview_view/1 == :student`.
  - Inherited Unit and Module gates are in scope because `blocked_by/3` already resolves them through `resource_gating_index`.
  - Revealing a graded page shows its prologue terms; attempt rules stay as computed with the blocking gates (open question 1).
  - The Instructor View banner shows when the page or any ancestor has gating conditions, with both links (open question 2).
  - Every page load starts restricted, except a controller reload that carries `preview_gating=revealed`.

## 3. Repository Context Summary
- What we know:
  - `InitPage.on_mount(:set_page_context)` computes `show_blocking_gates?` and `attempt_message` with `blocking_gates/4`, short-circuiting to `[]` for admins (`lib/oli_web/live_session_plugs/init_page.ex`). Graded pages filter by `graded_resource_policy` and `Core.has_any_attempts?/3`.
  - `PrologueState.build/4` repeats the same logic with an `is_admin?` option (`lib/oli/delivery/page/prologue_state.ex`), called from `InitPage.on_mount(:set_prologue_context)`.
  - `LessonLive` mounts fully (HTML, scripts, page-viewed event) even when blocked; `render(%{show_blocking_gates?: true})` is the first clause and replaces the whole content with `Utils.blocking_gates_warning/1`. Activity scripts load through a `load_survey_scripts` push event handled by the `LoadSurveyScripts` hook in the `student_delivery_lesson` layout, which stays mounted, so scripts are loaded even while the page is restricted.
  - Adaptive pages: `RedirectByAttemptState` sends chromeless adaptive pages to `/sections/:slug/adaptive_lesson/:revision_slug` (controller, behind `:maybe_gated_resource`). Adaptive pages with chrome render in `LessonLive` with an iframe to `/page_fullscreen/:revision_slug`, which is behind the same plug (MER-6334) with `visit_only: true`: it never shows an attempt review, so `:allows_review` gates restrict it too, as in `LessonLive`; a revealed `LessonLive` and the attempt review page add `preview_gating=revealed` to the iframe URL.
  - `PrologueLive` switches between `blocking_gates_warning` and `assignment_terms` with `@show_blocking_gates?`.
  - `SetInstructorPreviewReturn` assigns `preview_view` after `InitPage` in the live sessions. `PageDeliveryController` assigns `preview_view` for controller pages (`assign_preview_header/2`).
  - `MaybeGatedResource` halts with `gated_resource_unavailable.html` (403) or assigns `:blocking_gates` for graded pages with attempts; admins pass through.
  - `PreviewLessonLive` renders Instructor View for basic and graded pages; adaptive Instructor View is `PageDeliveryController.page_preview` → `render_advanced_page_preview` (`lib/oli_web/templates/resource/advanced_page_preview.html.heex`).
  - `section.resource_gating_index` maps a resource id (string) to the ids of itself and its ancestors that have gating conditions; a missing key means no conditions.
  - Existing settings destinations: `/sections/:slug/assessment_settings/settings/all` and `/sections/:slug/gating_and_scheduling` (`lib/oli_web/components/delivery/schedule_gating_assessement.ex`).
  - `OliWeb.Components.Delivery.InstructorPreviewNote.note/1` (MER-6212) renders the labelled `role="note"` region with an `:actions` slot.
- Unknowns to confirm:
  - Resolved in Phase 5: `template_preview_mode` is already assigned when `MaybeGatedResource` runs (`SetTemplatePreview` is in the `:require_section` pipeline), so `PreviewViewSwitch.preview_view/1` returns `nil` inside a template preview.

## 4. Proposed Design
### 4.1 Component Roles & Interactions
- **Restriction calculation (unchanged contract, admin short-circuit removed).**
  - `InitPage.blocking_gates` and `PrologueState.blocking_gates` lose their `true = _is_admin` clause (both go from `/4` to `/3`). No `nil`-user guard is needed: `PageContext.create_for_visit/4` already dereferences `user.id` before gating runs. `PrologueState.build/4` drops the now-unused `is_admin?` option and `InitPage` stops passing it. Covers AC-001, AC-003, AC-010.
  - `MaybeGatedResource.enforce_gating/3` stops checking `is_admin` and evaluates gates for everyone.
- **Shared Student Preview UI: `OliWeb.Delivery.Student.GatingPreview`** (new, documented):
  - `eligible?(assigns) :: boolean` — `assigns[:preview_view] == :student and assigns[:show_blocking_gates?] == true` and not a secure assessment session (`SecureAssessment.restrict_navigation?(assigns[:user_session])`), whose chromeless views have no place for the note.
  - `on_mount(:default, ...)` — live_session hook placed after `SetInstructorPreviewReturn` in the lesson and prologue sessions; assigns `gating_preview_eligible?` (from `eligible?/1`), `gating_preview_revealed?: false` and `gating_preview_status: ""`. Templates read `@gating_preview_eligible?`, so change tracking is kept.
  - `note/1` function component. Attrs: `revealed` (boolean), `class`, `action` (controller page path; when set the toggle is a GET form with a hidden `preview_gating` input), `return_to` (the request's `return_to`, kept as a hidden input so the Return destination survives the reload) and `autofocus`. In both variants the toggle has `aria-describedby="gating-preview-note-label gating-preview-note-message"`, so focusing it reads the current state; after a controller toggle reload it also references `gating-preview-status`, so the result ("Page content shown for preview." / "Restricted view restored.") is read on focus. Renders `InstructorPreviewNote.note/1` with `id="gating-preview-note"` and:
    - restricted: title "Page Access Conditions", message "There are gating conditions applied to this page. You can bypass them to preview the content.", button "Preview Page";
    - revealed: title "Access conditions bypassed for preview", message "Student access is unchanged.", button "Show Restricted View".
    The button keeps the same `id="gating-preview-toggle"` in both states. Because each state is a different `LessonLive` render clause, the button is re-created on toggle, so `GatingPreview.toggle/1` pushes the existing `js-exec` event targeting the toggle's `data-focus={JS.focus()}` attribute after each toggle. This returns focus to it without stealing focus on page load and runs after other `phx-mounted` focus calls in the re-rendered clause (the outline panel focuses its close button when mounted open).
  - `status/1` renders `<p id="gating-preview-status" role="status" aria-live="polite" class="sr-only">` with the announcement ("Page content shown for preview." / "Restricted view restored."). It lives in `student_delivery_lesson.html.heex` (shared by `LessonLive` and `PrologueLive`) for Student Preview, so it persists across both views. Covers AC-002, AC-005, AC-017, AC-018, AC-020.
  - `toggle(socket)` — returns the socket with `gating_preview_revealed?` flipped and the status text set when `@gating_preview_eligible?`; otherwise returns the socket unchanged. Covers AC-014.
- **`LessonLive`.** `GatingPreview.on_mount/4` assigns `gating_preview_eligible?`, `gating_preview_revealed?: false` and `gating_preview_status: ""`. The restricted clause matches `%{show_blocking_gates?: true}` with a guard that fails closed: it renders unless `gating_preview_revealed?` is explicitly `true` (a missing or non-boolean value keeps the restriction), so only the revealed state falls through to the normal content clauses. The note is rendered above the page header in the restricted clause and in the practice, graded and adaptive-with-chrome clauses when `@gating_preview_eligible?`. `handle_event("toggle_gating_preview", ...)` calls `GatingPreview.toggle/1`. Activity scripts are already loaded by the layout hook, so revealed content renders its activities without extra events. On the adaptive-with-chrome clauses the note is a centered max-720 px strip above the iframe. Covers AC-004, AC-006, AC-007, AC-019.
- **`PrologueLive`.** Same assigns from `GatingPreview.on_mount/4`. Warning shown when `@show_blocking_gates? and not @gating_preview_revealed?`; terms shown otherwise. `allow_attempt?` is unchanged. Same event handler. Because `page_context` is a temporary assign, the terms (first rendered on reveal) receive a map with the kept `@page_revision` and `@effective_settings`; the private terms components type that attr as `:map`. Covers AC-008.
- **`MaybeGatedResource` (adaptive controller entry).** When gates block:
  - previewer (`PreviewViewSwitch.preview_view(conn.assigns) == :student`, outside a secure assessment session) with `params["preview_gating"] == "revealed"`: continue the pipeline and assign `gating_preview: :revealed`; on `/adaptive_lesson`, `page_fullscreen` renders the note in a fixed strip below the Student Preview header (the `gating-preview-revealed` shell modifier moves the adaptive header and `.mainView` down by the strip) with a "Show Restricted View" form button that reloads with `preview_gating=restricted`. The `/page_fullscreen` iframe route renders no note: `LessonLive` shows it around the iframe, and the attempt review page shows none;
  - previewer without the parameter (or with `restricted`): render `gated_resource_unavailable.html` with the note and a "Preview Page" form button that reloads with `preview_gating=revealed`; both controller pages render the shared `delivery/_gating_preview_note.html.heex` partial and pass `@conn.query_params["return_to"]` to the form;
  - anyone else, including previewers in a secure assessment session: today's behavior, the parameter is ignored.
  - attempt reviews (`/adaptive_lesson/:slug/attempt/:guid/review`): once gates block, the plug classifies the attempt by its resource access. Another user's attempt on this section and page skips the reviewer's gating only for an admin or section instructor, the same reviewer rule as the review action (gates apply to the owner); anyone else, such as a learner asking for a classmate's attempt, gets the same plain restriction as a mismatched attempt, so the response does not reveal whether the attempt exists. The requester's own attempt follows the graded-resource policy and can be revealed by a previewer. An attempt from another section or page, or an unknown guid, always gets the plain restriction page: no graded-resource policy and no reveal, even with `preview_gating=revealed`. Without the removed admin bypass, admins would otherwise be gated by their own progress. Covers AC-003, AC-013, AC-014.
  After a reload, the toggle has `autofocus` and the status region carries the state text.
- **Instructor View banner: `OliWeb.Components.Delivery.PageAccessConditionsBanner.banner/1`** (new, documented). Attrs: `section_slug`, `class`. Renders `InstructorPreviewNote.note/1` with `preview_label={false}` (no "· Instructor preview note" suffix) and a `:message_content` slot holding the text with "assessment settings" and "advanced gating tool" links, so the note styling is not duplicated. Rendered by `PreviewLessonLive` (both render clauses, above the page header) and the adaptive Instructor View page (not the single-screen previews embedded in dashboards or manual grading) when `PageAccessConditionsBanner.gated?/2` (`Map.has_key?(section.resource_gating_index, Integer.to_string(resource_id))`) is true. On the adaptive page it sits in the same fixed strip as the revealed Student Preview note (`page-access-conditions` shell modifier, 130px strip). Covers AC-011, AC-012, AC-017.
- **`InstructorPreviewNote.note/1` extension (MER-6212 component).** New optional `:message_content` slot (an attr and a slot cannot share the name `message`), used instead of the `message` attr when present, and `preview_label` boolean (default `true`). Existing callers are unchanged.

### 4.2 State & Data Flow
1. Request reaches a gated page in Student Preview. `InitPage` (LiveView) or `MaybeGatedResource` (controller) calculates `blocked_by/3` for the current user, for admins too.
2. `show_blocking_gates?` is true; `gating_preview_revealed?` starts false. The page renders the student restriction message; when `preview_view == :student` it also renders the note with Preview Page.
3. LiveView: Preview Page sends `toggle_gating_preview`. The server checks the mount-time eligibility, flips the flag, and sets the status text. The patch swaps the warning for content; the re-created toggle keeps its id and receives focus; the layout status region announces the change.
4. Show Restricted View sends the same event; the flag returns to false and the warning replaces the content, so no content focusables remain.
5. Controller: the form button issues `GET ...?preview_gating=revealed` (or `preview_gating=restricted` to restore). The plug re-checks eligibility on each request.
6. Learners never see the note. A forged `toggle_gating_preview` event is a no-op; a forged `preview_gating` parameter is ignored.

### 4.3 Lifecycle & Ownership
- `gating_preview_revealed?` lives in the LiveView process and dies with it; a new mount starts restricted.
- The controller state lives only in the request URL.
- `InitPage` owns the calculated restriction; `GatingPreview` owns eligibility, copy and toggle behavior; the views own placement.

### 4.4 Alternatives Considered
- **Query parameter plus `push_patch` for LiveView too:** one mechanism for all entries, but `set_page_context` runs in `on_mount`, so the flag would need `handle_params` in two LiveViews and the URL would keep the bypass on reload. The event keeps focus with less code.
- **Render both states and toggle client-side with `JS.toggle`:** no server round-trip, but hidden content would sit in the DOM for learners' code paths and the server could not enforce eligibility. Rejected for AC-014 and AC-019.
- **Keep the admin short-circuit:** contradicts AC-003 and the ticket's "Student Preview must still calculate and show their restriction details".

## 5. Interfaces
- `OliWeb.Delivery.Student.GatingPreview.eligible?(assigns :: map) :: boolean`
- `OliWeb.Delivery.Student.GatingPreview.on_mount(:default, params, session, socket) :: {:cont, socket}`
- `OliWeb.Delivery.Student.GatingPreview.note(assigns)` — HEEx component, attrs `revealed`, `class`, `action`, `return_to`, `autofocus`.
- `GatingPreview.requested_state/1` (`:revealed`, `:restored`, `:restricted` from `preview_gating`) and `status_text/1` for controller pages.
- `GatingPreview.revealed_path/1` — adds `preview_gating=revealed` to the `/page_fullscreen` path of an iframe.
- `OliWeb.Delivery.Student.GatingPreview.status(assigns)` — HEEx component, attr `status`.
- `OliWeb.Delivery.Student.GatingPreview.toggle(socket) :: socket`
- LiveView event `"toggle_gating_preview"` (no payload) in `LessonLive` and `PrologueLive`.
- Controller query parameter `preview_gating=revealed|restricted` (plus an optional `return_to` carried by the form) on `/sections/:section_slug/adaptive_lesson/:revision_slug` and `/sections/:section_slug/page_fullscreen/:revision_slug`.
- `OliWeb.Components.Delivery.PageAccessConditionsBanner.banner(assigns)` — attrs `section_slug`, `class`; `gated?/2` decides when to render it.
- `OliWeb.Components.Delivery.InstructorPreviewNote.note(assigns)` — new optional `:message_content` slot and `preview_label` attr (default `true`).
- `Oli.Delivery.Page.PrologueState.build/4` — `is_admin?` option removed.

## 6. Data Model & Storage
- No schema, migration or stored state changes.

## 7. Consistency & Transactions
- No writes are added. Existing preview visit and attempt persistence is unchanged (AC-015, AC-016).

## 8. Caching Strategy
- N/A. `resource_gating_index` is already loaded on the section.

## 9. Performance & Scalability Posture
- Learners: one page lookup and one gating evaluation more on each `/page_fullscreen` request (MER-6334), as `/adaptive_lesson` already does; otherwise unchanged.
- Admins: one `blocked_by/3` evaluation per page load, the same cost learners already pay.
- Instructor View banner: a map lookup, no query.
- Reveal: one LiveView event and patch; the content HTML is already in the socket assigns.

## 10. Failure Modes & Resilience
- Activity scripts after reveal: already loaded by the always-mounted layout hook; verified in manual QA.
- Ineligible toggle event: no-op, no error.
- Malformed or ineligible `preview_gating` value: ignored; normal gating applies.

## 11. Observability
- No new telemetry. Existing page-view and AppSignal instrumentation still applies.

## 12. Security & Privacy
- Eligibility is computed server-side from `preview_view`, which already requires a section instructor or admin and excludes template preview.
- LiveView: the event handler checks the eligibility decided at mount; learners' sockets never change state.
- Controller: the plug re-checks eligibility per request before skipping the halt; learners keep the 403 restriction page.
- No gating condition, exception, attempt or progress record is created or modified by the toggle.

## 13. Testing Strategy
- `test/oli_web/live/delivery/student/lesson_live_test.exs`: instructor and admin cycle restricted → revealed → restricted on a basic page; toggle id stable; status text updates; warning and content never rendered together; learner sees no note and a forged event leaves the warning; gate on the parent Unit or Module triggers the same flow (AC-001 to AC-007, AC-010, AC-013, AC-014, AC-018 to AC-020).
- `test/oli_web/live/delivery/student/prologue_live_test.exs`: same cycle on a graded page; attempt rules unchanged after reveal (AC-008).
- `test/oli_web/plugs/maybe_gated_resource_test.exs`: adaptive restricted page shows the note for previewers; `preview_gating=revealed` renders the app for previewers and the 403 page for learners (AC-009, AC-013, AC-014).
- Integrity: after revealing, `Gating.blocked_by/3` for the previewer and for a student returns the same gates and no gating or exception rows change (AC-015, AC-016).
- `test/oli_web/live/delivery/instructor/preview_lesson_live_test.exs`: banner with both links on a gated page, none on an ungated page (AC-011, AC-012, AC-017).
- Update existing tests that assert the silent admin bypass.
- Manual: `ui_workflow` against Figma `484-15826`, `529-11932`, `484-15942`, light and dark; keyboard and screen-reader pass on basic, graded and adaptive pages.

## 14. Backwards Compatibility
- Admin behavior changes intentionally: admins now land on the restricted view and must select Preview Page.
- `PrologueState.build/4` callers passing `is_admin?` are updated; the option is removed.
- Learner behavior and routes are unchanged.

## 15. Risks & Mitigations
- Admin behavior change surprises users or breaks tests: called out in the PR and covered by updated tests.
- Controller reload loses focus and announcement reliability: `autofocus` on the toggle, `aria-describedby` from the toggle to the note's label and message (so focusing it reads the current state) and a pre-filled status region (`preview_gating=restricted` marks the restore reload); documented as the accepted limitation for the adaptive full-screen entry. The toggle form does not trigger the adaptive app's existing "Leave site?" prompt (`addLeaveWarning` in `assets/src/apps/delivery/Delivery.tsx`); any other exit still does. Known limitation (accepted): the adaptive app positions `.mainView` absolutely and `.headerContainer` fixed, so the note strip reserves a fixed height (152px revealed note, 130px Instructor View banner) instead of pushing content. When the note text wraps (narrow viewports, browser zoom or user text-spacing overrides) the strip overlaps the top of the adaptive content (about 18px at 375px wide, about 2px on desktop), and at 200% zoom on a short screen the fixed header and strip take most of the viewport. Adaptive lessons are not designed for mobile and the overlap is limited to preview surfaces, so measuring the strip at runtime was not added.
- Revealed adaptive full-screen page has no Figma frame: approved placement is a centered strip (max 720 px) below the Student Preview header and above the adaptive app, 24 px vertical spacing.
- Accepted difference until open question 1 is answered: revealing a graded page with an `allows_nothing` gate (full-screen adaptive entry or `LessonLive` graded page) renders the previewer's own active attempt, which can then be submitted; `PrologueLive` keeps Begin disabled. No attempt can be started this way (graded attempts start from the prologue) and learners are unaffected.

## 16. Open Questions & Follow-ups
- Product questions parked in the PRD (attempt after reveal on graded pages, banner scope for inherited gates and practice pages, meaning of "learn page" in Eli's comment); the design follows the PRD assumptions and changes only `GatingPreview` eligibility or the banner condition if answers differ.

## 17. References
- `docs/exec-plans/current/features/gating-preview-bypass/prd.md`
- `lib/oli_web/live_session_plugs/init_page.ex`
- `lib/oli/delivery/page/prologue_state.ex`
- `lib/oli_web/plugs/maybe_gated_resource.ex`
- `lib/oli/delivery/gating.ex`
- `lib/oli_web/live/delivery/student/lesson_live.ex`
- `lib/oli_web/live/delivery/student/prologue_live.ex`
- `lib/oli_web/live/delivery/instructor/preview_lesson_live.ex`
- `lib/oli_web/controllers/page_delivery_controller.ex`
- `lib/oli_web/delivery/instructor/preview_view_switch.ex`
- `lib/oli_web/components/delivery/instructor_preview_note.ex`
- Figma "User Preview Overhaul" nodes `484-15826`, `529-11932`, `484-15942`
