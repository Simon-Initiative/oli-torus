# Gating Preview Bypass - Product Requirements Document

## 1. Overview
In Student Preview, instructors and admins first see a gated page exactly as a restricted student would, together with an Instructor preview note that lets them reveal the page content for their own preview and switch back to the restricted view. In Instructor View, a page with gating conditions shows an informational banner with links to the existing Assessment settings and Advanced gating tool.

Jira: MER-6213 (epic MER-6158, User Preview November 2026). Prerequisites: MER-6211 (Instructor View / Student Preview routes and selector) and MER-6212 (shared `OliWeb.Components.Delivery.InstructorPreviewNote`). Design source: Figma "User Preview Overhaul" nodes `484-15826` (restricted view), `529-11932` (bypassed view) and `484-15942` (Instructor View banner).

## 2. Background & Problem Statement
Gating is evaluated per user through `Oli.Delivery.Gating.blocked_by/3`, which also applies conditions set on the page's unit and module ancestors. Today the three delivery gates behave inconsistently for previewers:

- Admins bypass gating silently in `lib/oli_web/live_session_plugs/init_page.ex`, `lib/oli/delivery/page/prologue_state.ex` and `lib/oli_web/plugs/maybe_gated_resource.ex`. They never see what a restricted student sees.
- Instructors who are not admins are blocked exactly like students and have no way to reach the content behind the gate, including pages gated at the Unit or Module level.
- Instructor View gives no indication that a page has access conditions, nor a path to the settings that control them.

Instructors therefore cannot both verify the student-facing restriction and review the gated content, and cannot quickly reach the settings that define the restriction.

Removing the admin bypass must not gate admins or instructors when they review another user's attempt: gates apply to the attempt owner, so reviewing an attempt that belongs to another user on the same section and page skips the reviewer's own gating (the review action keeps authorizing the reviewer).

## 3. Goals & Non-Goals
### Goals
- Show instructors and admins in Student Preview the same restriction message a student sees on a gated page, plus an Instructor preview note explaining it.
- Let them reveal the page content for their own preview and return to the restricted view, on basic, graded and adaptive pages, whether the gate is on the page or on its Unit or Module.
- Identify gated pages in Instructor View and link to Assessment settings and the Advanced gating tool.
- Keep student access, gate configuration, student exceptions and prerequisite completion unchanged by any preview action.
- Meet the ticket's keyboard, semantics, focus and assistive-technology requirements.

### Non-Goals
- Changes to the existing output of the MER-6212 note or the activity bank note work it owns. Additive, opt-in extensions (a rich message slot and an option to hide the preview label) are in scope for the Instructor View banner.
- Changes to how gates are configured, evaluated for learners, or to the Assessment settings and Advanced gating tool screens.
- Temporary attempt storage, automatic reset, or any new persistence for preview visits and activity interactions.
- Changes to the Learn outline, schedule or other non-page surfaces (pending open question on the Eli comment).
- Remembering the revealed state across page loads or pages (the full-screen adaptive entry keeps it only while `preview_gating=revealed` stays in its URL).

## 4. Users & Use Cases
- Section instructor in Student Preview: opens a gated page, reads the restriction message students see, selects Preview Page to review the content, and selects Show Restricted View to return to the restriction.
- Admin in Student Preview: same as the instructor; the current silent admin bypass is replaced by the restricted view with the reveal control.
- Section instructor or admin in Instructor View: sees that a page has access conditions and follows links to Assessment settings or the Advanced gating tool.
- Learner: sees the existing restriction message only; never sees the note or the reveal control and cannot invoke the bypass.
- Keyboard and assistive-technology users: perform all of the above with keyboard only and hear state changes announced.

## 5. UX / UI Requirements
- Restricted view (Figma `484-15826`): the page header and the student-facing restriction message as students see them, with an Instructor preview note above the page header titled "Page Access Conditions", message "There are gating conditions applied to this page. You can bypass them to preview the content.", and a secondary "Preview Page" button.
- Revealed view (Figma `529-11932`): the page content as an unrestricted student would see it, with the note titled "Access conditions bypassed for preview", message "Student access is unchanged." and a "Show Restricted View" button in place of "Preview Page".
- The note reuses `InstructorPreviewNote.note/1` from MER-6212 and its `:actions` slot; no new note label or styling.
- Instructor View banner (Figma `484-15942`): informational banner titled "Page Access Conditions" with "There are gating conditions applied to this page. View condition details in the assessment settings or advanced gating tool.", where both phrases link to the existing destinations. No reveal control.
- Exact Figma fidelity in light and dark mode, following the repo `ui_workflow`.

## 6. Functional Requirements
Requirements are found in requirements.yml

## 7. Acceptance Criteria (Testable)
Requirements are found in requirements.yml

## 8. Non-Functional Requirements
- Security: eligibility for the note and the reveal is decided server-side from the Student Preview perspective (`OliWeb.Delivery.Instructor.PreviewViewSwitch.preview_view/1 == :student`, outside a secure assessment session). A learner request that tries to reveal content (event or request parameter) is ignored or rejected and returns no gated content.
- Integrity: revealing content changes display only. It does not create, update or delete gating conditions, student exceptions, or records that satisfy prerequisites. Normal preview visits and activity interactions keep their existing persistence.
- Accessibility: semantic buttons for the reveal actions and links for settings; keyboard operable with logical focus order and visible focus indicators; the note label is programmatically associated with its content; restriction identified by text, not color or icon alone; focus stays on the toggle as its label changes; content hidden by either state contains no focusable elements; a polite status announcement when content is revealed or the restricted view restored, without reading the whole page; note and banner stay in normal reading order and do not use an alert role.
- Performance: no additional gating queries for learners beyond today's; previewers compute the restriction once per page load as learners already do. A blocked request on the full-screen adaptive entry adds one instructor-role lookup to decide whether the requester is a previewer (non-admins only), and a blocked attempt-review request adds one lookup of the attempt's owner.

## 9. Data, Interfaces & Dependencies
- Restriction source: `Oli.Delivery.Gating.blocked_by/3` and `Oli.Delivery.Gating.details/2`, including the existing graded-page policy filtering (`graded_resource_policy`, `Core.has_any_attempts?/3`).
- Entry points in Student Preview: `LessonLive` via `InitPage` `:set_page_context` (basic pages), `PrologueLive` via `PrologueState` (graded pages), and `PageDeliveryController.page_fullscreen` behind `Oli.Plugs.MaybeGatedResource` (adaptive pages, controller rendering `gated_resource_unavailable.html`).
- Instructor View entry points: `Delivery.Instructor.PreviewLessonLive` and `PageDeliveryController.page_preview` under `/sections/:section_slug/instructor`.
- Settings destinations: section Assessment settings (`/sections/:section_slug/assessment_settings/settings/all`; the banner also appears on practice pages and pages under gated containers, which have no assessment id) and Advanced gating tool (`/sections/:section_slug/gating_and_scheduling`).
- UI dependency: `OliWeb.Components.Delivery.InstructorPreviewNote` (MER-6212, merged to master).
- No schema or migration changes.

## 10. Repository & Platform Considerations
- Phoenix LiveView for basic and graded pages; controller rendering for adaptive pages. The reveal state lives in the request or LiveView state, never in the database; the exact local mechanism is an engineering choice for the FDD.
- Keep the calculated restriction separate from the revealed state so the restricted view and the bypass reuse one computation.
- Tailwind utility classes and existing design tokens only; no new Sass or Bootstrap.
- Tests: ExUnit (LiveView and controller tests) for behavior and authorization; Jest only if client-side code is added.
- Code review policy from `docs/CODEREVIEW.md`; Jira MER-6213 is the issue of record.

## 11. Feature Flagging, Rollout & Migration
No feature flags present in this work item

## 12. Telemetry & Success Metrics
N/A

## 13. Risks & Mitigations
- Removing the silent admin bypass changes current admin behavior and existing tests: update the tests intentionally and cover admins explicitly in the new tests.
- A reveal parameter or event could leak gated content to learners: decide eligibility server-side on every reveal and add negative tests for learners on every entry point.
- Adaptive pages render through a controller, which makes focus retention and announcements harder than in LiveView: the FDD must choose a mechanism that keeps focus on the toggle and keeps hidden content unfocusable.
- Graded pages: a revealed prologue could let an attempt start against a gate: keep attempt rules unchanged until open question 1 is answered.

## 14. Open Questions & Assumptions
### Open Questions
- Graded pages: once content is revealed in Student Preview, can the instructor start an attempt? Today `Settings.new_attempt_allowed` refuses when blocking gates exist.
- Instructor View banner: does it also count gates inherited from Unit and Module ancestors? Does it show the Assessment settings link on practice (ungraded) pages?
- Eli's comment ("bypass Unit and Module level gating restrictions in order to reach the learn page"): does it mean reaching the lesson page, which ancestry-based gating already covers, or something in the Learn outline?

### Assumptions
- "Student Preview" eligibility is the MER-6211 rule (section instructor or admin on ordinary delivery routes, never in template preview), excluding secure assessment sessions, whose chromeless views have no place for the note.
- Gates inherited from Unit and Module ancestors trigger the restricted view and the reveal in Student Preview, because `blocked_by/3` already includes them.
- Until open question 1 is answered, revealing a graded page shows its prologue but keeps the existing attempt rules; the reveal does not by itself allow starting an attempt. Decided 2026-12-20 (Jess and Eli away): this follows the ticket text ("displays the page's content in place of the restriction message"); the handoff image that shows the questions of a revealed scored page is left as a possible follow-up.
- Button copy uses Title Case ("Preview Page", "Show Restricted View") per the handoff's shared requirement and the ticket's technical guidance, although the Figma frames show "Show restricted view".
- Until open question 2 is answered, the Instructor View banner appears when the page or any ancestor has gating conditions, and shows both links on every gated page.
- Each page load starts in the restricted view; the revealed state is not remembered, except that a full-screen adaptive reload carrying `preview_gating=revealed` stays revealed.

## 15. QA Plan
- Automated validation:
  - LiveView tests for basic and graded pages: restricted → revealed → restricted for an instructor and an admin, toggle keeps its id and focus target, status announcement text updates, hidden state renders no focusable content.
  - Controller tests for adaptive pages: same cycle for instructor and admin.
  - Negative tests: a learner sees only the restriction message, no note or reveal control, and a forged reveal event or parameter returns no gated content, on each entry point.
  - Integrity tests: after revealing, gating conditions, exceptions and `blocked_by/3` results for the previewer and for a student are unchanged.
  - Gate on Unit or Module ancestor triggers the restricted view and reveal.
  - Instructor View banner renders on gated pages with correct links and does not render on ungated pages.
- Manual validation:
  - `ui_workflow` comparison against Figma `484-15826`, `529-11932` and `484-15942`, light and dark mode.
  - Keyboard-only pass and screen-reader check of announcements on basic, graded and adaptive pages (keyboard and ARIA inspection done; the screen-reader pass was not run).

## 16. Definition of Done
- [x] PRD sections complete
- [x] requirements.yml captured and valid
- [x] validation passes
