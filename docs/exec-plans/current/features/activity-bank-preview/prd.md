# Activity Bank Preview - Product Requirements Document

## 1. Overview
Authors can open any single activity bank question in a standalone, student-styled preview and return to the bank exactly where they left off. The work also restyles the bank question action controls (Edit, Copy, View revision, Edit title, Delete) with design-system components while preserving their current behavior and permissions.

Jira: MER-6215 (epic MER-6158, User Preview November 2026). Design source: Figma "User Preview Overhaul" nodes `484-13117`, `484-13119`, `484-13190` (question preview), `803-12386` (dark mode banner) and `534-12632` (bank controls).

## 2. Background & Problem Statement
Activity bank questions are only visible inside the bank's authoring editor. `InlineActivityEditor` renders the activity's authoring element even when edit mode is off, so authors never see a banked question as students will see it. The only existing bank preview (`ActivityBankController.preview/2`) previews a delivery selection inside a section, which requires the question to already be used by a course page and a section to exist.

Authors therefore have no way to check a banked question's student-facing appearance and interaction before placing it in a page. In addition, the bank action controls use legacy Bootstrap styling (`btn-warning` lock button, icon-only Duplicate link, plain revision-history anchor) that is inconsistent with the design system used across the User Preview redesign.

## 3. Goals & Non-Goals
### Goals
- Let an author preview one bank question as students will see it, without adding it to a page or creating a section.
- Keep the author's bank context (search, filters, paging, and list position) intact across opening and exiting preview.
- Guarantee that preview is read-only with respect to authoring content and delivery records.
- Bring the bank question action controls in line with the design system with no change to what they do or who can use them.
- Meet the ticket's keyboard, semantics, focus, and reflow accessibility requirements.

### Non-Goals
- Changes to bank filters, search, editor layout, tags, objectives, or other inline editors.
- Redesigning the question card or question types; only the toolbar controls are restyled (design, 2026-12-09).
- Changes to the page editor or any other surface that reuses `InlineActivityEditor`.
- Changes to the existing section-based selection preview (`ActivityBankController.preview/2`).
- New activity capabilities in preview beyond those already supported by the author-preview activity runtime.
- Persisting any temporary page, section, enrollment, or learner attempt.
- A dependency on the authoring page preview redesign (MER-6214).
- A shared preview banner across all authoring previews; deferred to MER-6295 (design, 2026-12-09).

## 4. Users & Use Cases
- Author with access to the project: opens Preview on a bank question, inspects and interacts with it in student styling, then exits and continues working in the bank at the same place.
- Author with access to the project: uses the restyled Edit, Copy, View revision, Edit title, and Delete controls exactly as before.
- Content admin: additionally sees and uses View revision (revision history), as today.
- Keyboard and assistive-technology users: perform all of the above with keyboard only and with descriptive, question-specific accessible names.
- Author without access to the project, or any unauthenticated user: cannot open the preview for that project's questions.

## 5. UX / UI Requirements
- Each bank question shows a secondary **Preview** button alongside the restyled action controls, matching Figma node `534-12632`.
- Preview opens in a separate browser tab or window so the bank stays mounted; the bank's state is not serialized or stored.
- The preview page contains only the selected question rendered with current student delivery styling, plus the preview banner with an exit control (Figma `484-13190`, `484-13119`; dark mode `803-12386`). It contains no course navigation, instructor cards, or answer-key controls.
- The banner and exit control remain visible while scrolling and do not cover the question content or any focused element.
- On entering preview, focus moves to a logical starting point that identifies the question-preview context.
- Exiting preview returns the author to the bank tab and restores focus to that question's Preview button. If the originating bank tab is no longer available, exit sends the author to the project's activity bank.
- Edit, Copy, View revision, Edit title, and Delete use design-system components with consistent styling, sentence case labels as in Figma, and hover, focus, active, and disabled states.
- All controls remain usable at increased zoom and narrow viewport widths.

## 6. Functional Requirements
Requirements are found in requirements.yml

## 7. Acceptance Criteria (Testable)
Requirements are found in requirements.yml

## 8. Non-Functional Requirements
- Security: the preview entry point enforces the same project-level author authorization as the bank. A forged question identifier, a question from another project or not in the bank, or a question that does not exist or is deleted results in the existing safe not-found response and reveals no content. An unknown or inaccessible project follows the existing project-access redirect.
- Integrity: opening, interacting with, and exiting preview do not create or modify revisions, resources, publications, sections, enrollments, page views, or attempts.
- Accessibility: keyboard operable controls with logical focus order and visible focus indicators; semantic buttons for actions and links for navigation; descriptive accessible names that identify the related question when controls repeat; icon-only controls have accessible names and decorative icons are hidden from assistive technology; usable at increased zoom and narrow viewport widths, with the sticky banner never obscuring content or focused elements.

## 9. Data, Interfaces & Dependencies
- Data source: the requested activity's revision from the project's working (unpublished) publication, resolved with the same project-access logic used by `Oli.Authoring.Editing.ActivityBank.query/4`.
- New interface: an author-authorized route under the project scope that renders a single bank question preview. It accepts the project and the activity identifier, and returns HTML only.
- Rendering: reuse the author-preview activity rendering path (`PageEditor.render_page_html/4`, `lib/oli/rendering/activity/html.ex`) and the client preview bridge (`initPreviewActivityBridge` in `assets/src/phoenix/activity_bridge.ts`) for evaluation, hints, and reset, supplying the selected activity's context, delivery scripts, and bibliography.
- Client: `assets/src/apps/bank/ActivityBank.tsx` (`createActivityEditors`, bank state) and the bank toolbar rendered by `assets/src/components/activity/InlineActivityEditor.tsx` and `assets/src/apps/bank/EditButton.tsx`.
- Hosting surfaces: the React bank is mounted by both `OliWeb.Workspaces.CourseAuthor.ActivityBankLive` and `OliWeb.ActivityBankController.index/2`; both receive the new Preview control.
- No database schema changes and no migrations.

## 10. Repository & Platform Considerations
- Domain lookup and authorization logic belong in `lib/oli/authoring/editing/`; the web layer only handles transport and rendering (`docs/BACKEND.md`).
- `InlineActivityEditor` is shared with the page editor; control restyling must be scoped to the bank (for example through the existing `banked` prop) so page-editor controls are unchanged.
- New UI uses Tailwind and existing design-system components; legacy Bootstrap classes on the modified bank controls are migrated away where risk is low (`AGENTS.md`).
- UI fidelity work routes through the repo-local `ui_workflow` (`.agents/ui-workflow/README.md`) because the ticket is Figma-backed.
- Tests: ExUnit controller or LiveView tests for authorization and integrity, Jest for bank control behavior, and browser verification for focus, sticky banner, reflow, and bank-state restoration (`docs/TESTING.md`). Existing references: `test/oli_web/live/workspaces/course_author/activity_bank_live_test.exs`, `test/oli_web/controllers/activity_bank_controller_test.exs`.

## 11. Feature Flagging, Rollout & Migration
No feature flags present in this work item

## 12. Telemetry & Success Metrics
N/A

## 13. Risks & Mitigations
- Restyling shared `InlineActivityEditor` controls leaks into the page editor: gate all control changes on the bank context and verify the page editor toolbar is unchanged.
- The preview renderer or bridge attempts to persist attempts or page state: use a transient one-activity model and assert in tests that no delivery or revision records are created.
- Forged or cross-project identifiers expose content: resolve the activity strictly within the authorized project's working publication and return the safe not-found response otherwise.
- The bank tab is closed or navigated away, so focus cannot be restored: detect that no bank tab answered and fall back to the project's activity bank route.
- Browsers block programmatic tab closing: close only after the bank acknowledges, fall back to navigating to the bank, and verify behavior in the supported browsers.
- Activity types whose delivery element needs runtime context not available outside a page render incorrectly: limit preview to interactions the author-preview runtime already supports, keep the known limits listed in the Figma handoff note (`554-15342`), and verify each activity type available in the bank.
- Restyling regresses edit locks, copy, admin-only revision history, title save/cancel, or Delete: keep existing handlers and add regression tests for each control.

## 14. Open Questions & Assumptions
### Open Questions
- None. Design (Jess, 2026-12-09) resolved the toolbar states: Figma `534-12632` now shows them. Done is green (green border and text with a check icon), Edit title and Delete are disabled outside edit mode, and title editing keeps Save and Cancel as they are. Where Figma and the dev design system differ, Figma wins. Labels use sentence case as in Figma.

### Assumptions
- Edit title is the existing title-edit affordance rendered by `TextEditor` (`showAffordances`), shown in Figma as a small link-style button next to the title. It is restyled, not added, keeps its Save/Cancel flow and its edit-mode enablement, and is restyled only in the bank because `TextEditor` is shared. The bank label uses sentence case ("Edit title") as in Figma, per design; the page editor keeps its existing label.
- Delete adopts the Figma toolbar styling (`Trash 2` icon matching the Copy icon) for visual consistency, while keeping its confirmation dialog, its edit-mode enablement, and its permissions.
- Exiting preview returns the author to the originating bank tab and restores focus to that question's Preview control; when that tab is no longer available, exit sends the author to the project's activity bank (ticket Technical Guidance).
- Because opening the preview is navigation, Preview is a link styled as a secondary button, per the ticket's "links for navigation" requirement. The FDD defines how the preview tab keeps a reference to the bank tab, since links that open a new tab drop that reference by default.
- Preview shows the latest saved revision in the working publication; unsaved edits that are still in flight are not shown.
- Any author with access to the project may preview its bank questions; no admin-only restriction applies to Preview.
- Both bank hosting routes (workspace LiveView and legacy controller) get the Preview control, and the fallback exit destination is the workspace activity bank route.
- Preview supports the same activity behavior as the existing authoring preview, as documented in the Figma handoff note (`554-15342`). Ordinary scored activities evaluate in the browser through `/project/test/evaluate` without saving answers, scores, or hints. Known limits remain unchanged: LTI external tools show a non-interactive warning, file upload, directed discussion posting, and Logic Lab scoring do not work, and activity reports show a sample chart.
- No feature flag is needed, per the ticket.

## 15. QA Plan
- Automated validation:
  - ExUnit: authorized author renders the single-question preview; unauthenticated and non-member authors are denied; forged project, cross-project question, and missing or deleted question return safe not-found.
  - ExUnit: opening the preview creates no revisions, sections, enrollments, or attempts and leaves the question unchanged.
  - ExUnit: preview HTML contains only the selected question, the banner, and the exit control; no course navigation or answer-key controls.
  - Jest: Preview control renders per question with a question-specific accessible name and opens the preview target; restyled Edit, Copy, View revision, Edit title, and Delete invoke the same handlers; View revision appears only for content admins.
  - Existing activity bank LiveView and controller tests continue to pass.
- Manual validation:
  - Browser: entering preview moves focus into the preview context; exiting restores focus to the originating Preview button with search, filters, page, and scroll position unchanged; fallback works when the bank tab is closed.
  - Browser: the banner stays visible while scrolling and does not cover focused content; controls and the exit control work at increased zoom and narrow viewport widths.
  - Browser: evaluation, hints, and reset work in preview for representative bank activity types (multiple choice and check all that apply).
  - Browser: page editor activity toolbars look and behave unchanged.
  - UI fidelity against Figma through `ui_workflow` layout and visual QA.

## 16. Definition of Done
- [ ] PRD sections complete
- [ ] requirements.yml captured and valid
- [ ] validation passes
