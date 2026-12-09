# Activity Bank Preview - Delivery Plan

Scope and reference artifacts:
- PRD: `docs/exec-plans/current/features/activity-bank-preview/prd.md`
- FDD: `docs/exec-plans/current/features/activity-bank-preview/fdd.md`
- Requirements: `docs/exec-plans/current/features/activity-bank-preview/requirements.yml`

## Scope
Deliver MER-6215 as a single PR from `feature/MER-6215-activity-bank-preview` to `master`:

- the single-question bank preview route and domain function;
- the student-styled preview shell with a sticky banner and Exit;
- the bank Preview link with focus restoration;
- the bank-only restyle of Edit, Edit title, View revision history, Copy, and Delete.

Guardrails:
- No schema changes, migrations, feature flags, or telemetry.
- No changes to bank filters, editor layout, tags, objectives, or other inline editors.
- No change to `InlineActivityEditor` or `TextEditor` output outside the bank, and no change to the existing section selection preview (`ActivityBankController.preview/2`).
- UI work follows the repo-local `ui_workflow` (`.agents/ui-workflow/README.md`): a governed brief before UI implementation, then layout and visual QA against Figma.

## Clarifications & Default Assumptions
- Toolbar states missing from Figma `534-12632` (Edit as "Done", disabled Edit title and Delete, title editing with Save and Cancel) were confirmed by design on 2026-12-09 (Figma `534-12632` updated): Done is green, the rest as implemented. Figma wins over the dev design system where they differ.
- Labels use sentence case as in Figma ("Edit title", "View revision history", "Exit preview"), per design on 2026-12-09.
- Delete is restyled to match the Figma toolbar with unchanged behavior.
- The React button primitive placement (`components/common/Buttons` vs. a new `assets/src/components/design_tokens/primitives/`) and the banner placement (feature-local vs. generalizing `template_preview_banner/1`) are decided in the Phase 2 brief.
- The preview URL uses the activity resource id; the route accepts only banked, non-deleted activities of the authorized project.
- The Exit fallback destination is `/workspaces/course_author/:project_id/activity_bank`.
- Commits follow the `[MER-6215]` convention and are created only when requested.

## Phase 1: Backend Single-Question Preview
- Goal: an authorized author can load `GET /authoring/project/:project_id/bank/preview/:activity_id` and get the selected banked question rendered in `:author_preview` mode inside a minimal delivery-layout template. Every invalid case returns the safe not-found page, and nothing is persisted.
- Tasks:
  - [x] Add `Oli.Authoring.Editing.ActivityBank.preview_activity/3` with `@doc` and `@spec`: parse the id, authorize with `Utils.authorize_user/2`, resolve with `AuthoringResolver.from_resource_id/2`, and require an activity resource type with `scope == :banked` and `deleted == false` (FR-002: AC-003, AC-004, AC-005).
  - [x] Add the route `get("/:project_id/bank/preview/:activity_id", ActivityBankController, :question_preview)` in the existing `/authoring/project` scope, next to the bank index route.
  - [x] Render inside `preview_activity/3`: build the transient one-activity content, assemble the bibliography with `BibUtils`, and render with `PageEditor.render_page_html/4` (`preview: true`, `graded: false`) (AC-006, AC-007).
  - [x] Add `ActivityBankController.question_preview/2`: call the domain function, use the `:delivery` root layout, and fall back to `ResourceController.render_not_found/2` on any error.
  - [x] Add a functional `question_preview.html.heex`: the `#eventIntercept` container, bibliography references, activity scripts, and `OLI.initPreviewActivityBridge('eventIntercept')`, plus a placeholder banner region with an Exit control. Final styling comes in Phase 3. No delivery header or navigation (AC-006, AC-008).
- Testing Tasks:
  - [x] Domain tests in `test/oli/authoring/editing/activity_bank_test.exs`:
    - a collaborator gets `{:ok, revision}` for a banked activity used by no page (AC-003);
    - a non-collaborator gets `{:error, {:not_authorized}}` (AC-004);
    - each of these gets `{:error, {:not_found}}`: an activity from another project, a page-scoped activity, a deleted activity, a non-activity resource, a non-integer id, and a missing id (AC-005).
  - [x] Controller tests in `test/oli_web/controllers/activity_bank_controller_test.exs`:
    - a collaborator gets 200 with the activity element, banner region, and Exit control, and no delivery header or navigation markers (AC-003, AC-006);
    - an unauthorized author or unknown project is redirected (AC-004);
    - forged or missing ids render not-found (AC-005);
    - row counts for revisions, sections, enrollments, resource accesses, and activity attempts are unchanged (AC-007).
  - Command(s): `mix test test/oli/authoring/editing/activity_bank_test.exs test/oli_web/controllers/activity_bank_controller_test.exs`, `mix format --check-formatted`
- Definition of Done:
  - The new domain function and controller action are documented, tested, formatted, and compile without warnings.
  - The existing bank controller and LiveView tests still pass.
- Gate:
  - Targeted ExUnit tests green; manual load of the route in the browser shows the question and can submit, show hints, and reset.
- Dependencies:
  - None.
- Parallelizable Work:
  - Phase 2 (UI brief) can run at the same time.

## Phase 2: Governed UI Brief (`ui_workflow`)
- Goal: produce the canonical UI brief for the preview shell and the bank toolbar from Figma `484-13190`, `484-13119`, and `534-12632`, mapped to Torus tokens, icons, and components.
- Tasks:
  - [x] Run `ui_workflow` `ui-plan` for scope `MER-6215`, with runtime state under `~/.codex/memories/oli-torus-ng/ui-work/MER-6215/`.
  - [x] Decide and record:
    - the banner placement (feature-local vs. generalizing `template_preview_banner/1`);
    - the React button primitive placement per `docs/design_tokens.md`;
    - the icon sources (exit icon, eye, clock, lock, copy, trash) from the existing icon catalogs;
    - the variants for the toolbar states missing from Figma.
  - [x] Append any new design decision to the running decisions log for design review.
- Testing Tasks:
  - [x] Validate that the brief covers every Figma node in scope and lists file targets for Phases 3 to 5.
  - Command(s): none (document artifact outside the repo).
- Definition of Done:
  - The brief exists, names the file targets, and records each ambiguity with its default.
- Gate:
  - Brief reviewed with the user before Phase 3 starts.
- Dependencies:
  - PRD and FDD (done).
- Parallelizable Work:
  - Phase 1.

## Phase 3: Preview Shell UX (Banner, Focus, Exit)
- Goal: the preview page matches Figma `484-13190`. The banner stays visible while scrolling, focus moves to the preview context on entry, and Exit returns to the bank or falls back to the bank route.
- Tasks:
  - [x] Implement the banner component per the brief: "Student Preview" heading (`tabindex="-1"`, question title available to assistive technology) and an "Exit preview" primary button with a decorative trailing icon (AC-009, AC-010, AC-018).
  - [x] Make the banner sticky and add `scroll-padding-top` matching its height on the scroll container, so focused content is never obscured (AC-009, AC-019).
  - [x] Add the preview script:
    - focus the heading on load (AC-010);
    - on Exit, send `{type: 'exit', activityId, bankTabId}` (from the `bank_tab` query parameter) on the same-origin `oli:bank-question-preview` `BroadcastChannel`; when the bank acknowledges, call `window.close()`, and navigate to `bank_path` if no bank answers or the tab is still open after a short delay (AC-011, AC-012);
    - start it from `app.ts` on `DOMContentLoaded` when the banner is present, with no inline script in the template (review follow-up).
  - [x] Ensure the banner and Exit reflow at increased zoom and narrow widths (AC-019).
- Testing Tasks:
  - [x] Extend the controller test to assert the banner heading, Exit control, accessible region label, and `bank_path` fallback data (AC-006, AC-012, AC-018).
  - [x] Jest test for the preview script in `assets/test/phoenix/bank_question_preview_test.ts` (focus, scroll padding, acknowledged Exit, no answer, question no longer listed, no `BroadcastChannel`, modifier clicks).
  - [x] Browser check (manual):
    - entry focus (AC-010);
    - sticky banner while scrolling a long question (AC-009);
    - Exit with no bank tab navigates to the bank (AC-012);
    - keyboard-only operation (AC-017);
    - zoom and narrow width (AC-019).
  - [x] `ui_workflow` layout and visual QA for the preview frame (2026-12-09: light and dark banner match Figma `484-13190` and `803-12386`; stacked layout on narrow screens approved by design).
  - Command(s): `mix test test/oli_web/controllers/activity_bank_controller_test.exs`, `mix format --check-formatted`
- Definition of Done:
  - The preview shell matches the brief, and the manual checks above pass and are recorded in the `ui_workflow` iteration notes.
- Gate:
  - `ui_workflow` reports no open material layout findings for the preview frame.
- Dependencies:
  - Phase 1 (route and template) and Phase 2 (brief).
- Parallelizable Work:
  - Phase 4 client work can start once Phase 1 has fixed the route path.

## Phase 4: Bank Preview Link and Focus Restoration
- Goal: each bank question has a Preview link that opens the preview in a new tab, and exiting the preview restores focus to that link with the bank state intact.
- Tasks:
  - [x] Add the Preview link to the bank custom toolbar in `ActivityBank.tsx#createActivityEditors`, after Edit:
    - an `<a>` with `href` to the preview route, `target="_blank"`, `rel="noopener"`, and `data-bank-preview-id={activityId}`;
    - the visible label "Preview", `aria-label="Preview {title}"`, and styling per the brief (AC-001, AC-002, AC-018).
  - [x] Listen on the `BroadcastChannel` in `ActivityBank` (mount and unmount); validate the message type, id, and that the bank tab id is this tab's, focus the matching `[data-bank-preview-id]` element, and acknowledge only when found. Missing targets are a no-op (AC-011).
  - [x] Keep the helper that builds the preview URL and the message handler small and exported, so they can be unit tested.
- Testing Tasks:
  - [x] Jest:
    - the Preview link has the right attributes and accessible name (AC-001, AC-002, AC-018);
    - the exit handler focuses the matching link only for correctly typed messages and acknowledges only listed questions (AC-011).
  - [x] Browser check (manual):
    - with filters, search, and a non-first page applied, scroll to a question, open Preview, and Exit;
    - focus returns to that Preview link, and filters, page, and scroll are unchanged (AC-002, AC-011).
  - [x] Verify the Preview link appears on both the workspace bank and the legacy `/authoring/project/:project_id/bank` route.
  - Command(s): `yarn --cwd assets test <bank test path>`, `yarn --cwd assets run check-types`, `yarn --cwd assets lint`
- Definition of Done:
  - Jest tests pass, type checks are clean (including `test/`), and the manual bank-state round trip passes.
- Gate:
  - Manual round-trip verification recorded.
- Dependencies:
  - Phase 1 (route) and Phase 3 (Exit messaging).
- Parallelizable Work:
  - Phase 5 can proceed at the same time; it touches `InlineActivityEditor`, `TextEditor`, `EditButton`, and `DeleteButton` usage, not the bank message wiring.

## Phase 5: Bank Toolbar Restyle
- Goal: Edit, Edit title, View revision history, Copy, and Delete use design-system components in the bank only, with unchanged behavior, permissions, and non-bank output.
- Tasks:
  - [x] Restyle `EditButton` (bank-only) per the brief, keeping the lock/Done toggle and the edit-lock behavior (AC-013, AC-014).
  - [x] In `InlineActivityEditor`, when `banked` is true:
    - render the revision-history link, the Copy icon button, and Delete with design-system styling;
    - give them question-specific accessible names ("Copy {title}", "Delete {title}");
    - mark decorative icons `aria-hidden`.
    - When `banked` is false, keep the current markup (AC-013, AC-015, AC-016, AC-018).
  - [x] Add an optional affordance-style prop to `TextEditor` for the bank Edit title button. The default output stays unchanged, and the Save/Cancel flow and edit-mode enablement are preserved (AC-013, AC-014, AC-016).
  - [x] Confirm the keyboard focus order follows the Figma visual order (AC-017).
- Testing Tasks:
  - [x] Jest:
    - with `banked`, the controls call the same handlers: edit toggle, duplicate, delete with confirmation, title save and cancel (AC-014);
    - the revision link renders only with `revisionHistoryLink` (AC-015);
    - without `banked`, `InlineActivityEditor` and `TextEditor` output is unchanged (AC-016);
    - icon-only controls have accessible names (AC-018).
  - [x] Browser check (manual): keyboard focus order and visible focus in the bank (AC-017); zoom and narrow width (AC-019).
  - [x] Browser check (manual): page editor activity toolbars are visually unchanged (AC-016). Checked in Phase 6 on an existing basic page with an inline activity.
  - [x] `ui_workflow` layout and visual QA for the bank controls frame, including the states defined in the brief (AC-013) (2026-12-09: states per updated Figma `534-12632`, Done green, sentence case, controls stay on one row and vertically centered with long titles, light and dark mode).
  - Command(s): `yarn --cwd assets test <changed test paths>`, `yarn --cwd assets run check-types`, `yarn --cwd assets lint`, `yarn --cwd assets format`
- Definition of Done:
  - Restyled controls match the brief, all handlers and permissions behave as before, and non-bank output is unchanged.
- Gate:
  - `ui_workflow` reaches `needs-human-review` with no material findings for the bank controls frame.
- Dependencies:
  - Phase 2 (brief).
- Parallelizable Work:
  - Phase 4.

## Phase 6: Final Verification and Review
- Goal: the whole change is verified end to end and is ready for a PR.
- Tasks:
  - [x] Run the `ui_workflow` human-review checkpoint with the user and close or record its remaining findings (2026-12-09: user browser pass; long-title wrap and Exit preview hover underline fixed; shared banner for other previews deferred to MER-6295).
  - [x] Run `harness-review` over the full diff, with the security and performance checklists plus the Elixir and UI checklists.
  - [x] Update `requirements.yml` proofs and statuses to reflect the tests and manual checks.
  - [x] Hand the running design-decisions log to the user for design confirmation.
- Testing Tasks:
  - [x] Targeted suites: the activity bank domain, controller, and LiveView tests, plus the changed Jest tests.
  - [x] Full frontend gates: type check, lint, and format check.
  - [x] Browser regression pass: bank create, edit, copy, delete, title edit, and revision history (admin) still work; preview flows from both bank routes. Also checked: hints and reset in preview (AC-008), the round trip from bank page 2 (AC-011), and 200-400% zoom equivalents (AC-019). Test questions were removed afterwards.
  - Command(s): `mix test test/oli/authoring/editing/activity_bank_test.exs test/oli_web/controllers/activity_bank_controller_test.exs test/oli_web/live/workspaces/course_author/activity_bank_live_test.exs`, `mix format --check-formatted`, `yarn --cwd assets run check-types`, `yarn --cwd assets lint`
- Definition of Done:
  - All targeted tests pass, no compiler or type warnings, review findings addressed or explicitly deferred by the user, and the requirements proofs are updated.
- Gate:
  - User approval to commit and open the PR.
- Dependencies:
  - Phases 1 to 5.
- Parallelizable Work:
  - None.

## Parallelization Notes
- Phases 1 and 2 are independent and can run at the same time.
- Phases 4 and 5 touch different code paths (bank wiring vs. shared toolbar components) and can run at the same time after Phase 2. Phase 4 also needs the route from Phase 1 and the Exit contract from Phase 3.
- Phase 3 depends on both Phase 1 and Phase 2.
- Phase 6 runs last.

## Phase Gate Summary
- Gate A (Phase 1): backend tests green and the preview route works manually.
- Gate B (Phase 2): UI brief reviewed with the user.
- Gate C (Phase 3): preview shell passes the manual checks and has no material layout findings.
- Gate D (Phase 4): bank Preview round trip preserves state and restores focus.
- Gate E (Phase 5): toolbar restyle passes `ui_workflow` QA with non-bank output unchanged.
- Gate F (Phase 6): full review complete and user approval to commit.
