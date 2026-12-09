# Activity Bank Preview - Functional Design Document

## 1. Executive Summary
Add a server-rendered, read-only preview for a single activity bank question and restyle the bank question toolbar.

The bank's React toolbar gains a **Preview** link that opens a new tab at a new project-scoped route (`GET /authoring/project/:project_id/bank/preview/:activity_id`). A new domain function in `Oli.Authoring.Editing.ActivityBank` resolves the question from the project's working publication. The same function wraps that activity in a transient, in-memory one-activity page and renders it through the existing authoring preview renderer (`PageEditor.render_page_html/4` in `:author_preview` mode). The controller serves the result in a minimal delivery-styled shell: sticky "Student Preview" banner, Exit control, the question, bibliography, activity scripts, and `initPreviewActivityBridge`. Nothing is persisted.

The bank tab stays mounted, which preserves search, filters, paging, and scroll for free. Exit notifies the bank tab over a same-origin `BroadcastChannel` so the bank can restore focus to that question's Preview link; when the bank acknowledges, the preview tab closes. If no bank tab answers, Exit navigates to the workspace activity bank.

The toolbar controls (Edit title, View revision history, Edit, Copy, Delete) are restyled only when rendered by the bank, through bank-scoped props on the shared `InlineActivityEditor` and `TextEditor`. Their handlers stay the same.

## 2. Requirements & Assumptions
- Functional requirements:
  - FR-001 (AC-001, AC-002): per-question Preview link with a question-specific accessible name; opens a new tab while the bank stays mounted.
  - FR-002 (AC-003, AC-004, AC-005): project-authorized single-question resolution from the working publication; denial and safe not-found for unauthorized, forged, cross-project, non-banked, missing, or deleted questions.
  - FR-003 (AC-006, AC-007, AC-008): question-only, student-styled rendering with no persistence and the existing author-preview interaction support.
  - FR-004 (AC-009, AC-010, AC-011, AC-012): sticky banner and Exit; entry focus; exit focus restoration with the bank state intact; fallback to the bank route.
  - FR-005 (AC-013, AC-014, AC-015, AC-016): bank-only restyle of Edit, Copy, View revision, Edit title, and Delete with unchanged behavior and permissions.
  - FR-006 (AC-017, AC-018, AC-019): keyboard, semantics, naming, and reflow requirements.
- Non-functional requirements:
  - The preview route enforces project authorization at both the plug and domain layers and never discloses content for invalid identifiers.
  - No writes to any table during preview load or interaction.
  - No change to shared components outside the bank.
- Assumptions:
  - Preview shows the latest saved revision in the working publication.
  - Any author who can access the project can preview its bank questions (same rule as `ActivityBank.query/4`).
  - LTI activities never appear in the bank (`ActivityBank.context/2` already drops `isLtiActivity` editors), so the author-preview limits that remain relevant are file upload, directed discussion, Logic Lab scoring, and activity reports (Figma note `554-15342`).
  - The fallback Exit destination is `/workspaces/course_author/:project_id/activity_bank`, the current bank entry point.
  - Figma `484-13190` defines the banner: centered "Student Preview" heading and a primary "Exit preview" button with a trailing exit icon on a light blue bar. Figma `803-12386` defines the dark mode banner. Figma `534-12550` (multi-question "Activity Bank Preview Selection") belongs to the section selection preview and is out of scope.

## 3. Repository Context Summary
- What we know:
  - The bank is a React class app (`assets/src/apps/bank/ActivityBank.tsx`) mounted by `OliWeb.Workspaces.CourseAuthor.ActivityBankLive` and by the legacy `OliWeb.ActivityBankController.index/2`. Each question renders through the shared `InlineActivityEditor` (`assets/src/components/activity/InlineActivityEditor.tsx`). The bank injects its `EditButton` through `customToolbarItems`, and `InlineActivityEditor` renders the title `TextEditor` (with an "Edit Title" affordance), the admin-only revision-history anchor, the Duplicate icon button, and `DeleteButton`. Context rows already carry `activityId` (resource id) and `title`.
  - `ActivityBank.query/4` authorizes with `Oli.Authoring.Editing.Utils.authorize_user/2` (`lib/oli/authoring/editing/util.ex`) and filters `scope = 'banked'` and `deleted = false` (`lib/oli/activities/realizer/query/builder.ex`).
  - `AuthoringResolver.from_resource_id/2` returns the working-publication revision for a resource id, or nil.
  - `ResourceController.preview/2` already implements authoring page preview: `ActivityProvider.provide/6` with `AuthoringResolver` → `PageEditor.render_page_html/4` (`preview: true` → `:author_preview` mode) → `page_preview.html.heex`, under the `:delivery` root layout, plus `Activities.get_activity_scripts()` and `OLI.initPreviewActivityBridge('eventIntercept')`.
  - The preview bridge evaluates through `PUT /project/test/evaluate`, which is stateless; hints and reset are handled client-side.
  - The `/authoring/project` scope runs `[:browser, :authoring_protected, :workspace, :authorize_project]`. `Oli.Plugs.AuthorizeProject` redirects unknown or inaccessible projects to `/workspaces/course_author` with a flash.
  - `OliWeb.Components.Delivery.Layouts.template_preview_banner/1` is an existing, similar (but differently styled) preview banner. HEEx design-system primitives live in `lib/oli_web/components/design_tokens/primitives/` (`button.ex`). React has no `design_tokens/` primitives yet; `components/common/Buttons` is the current React button.
- Unknowns to confirm:
  - Browser behavior for `window.close()` and tab activation when the preview was opened by a `target="_blank" rel="noopener"` link, which is script-closable while its history has a single entry (fallback navigation covers failure).
  - Whether the `ui_workflow` brief chooses to generalize `template_preview_banner` or keep a feature-local banner.

## 4. Proposed Design
### 4.1 Component Roles & Interactions
- **Domain: `Oli.Authoring.Editing.ActivityBank.preview_activity/3`** (new, public, documented). Input: `project_slug`, `author`, `activity_id` (string or integer, bounded to the Postgres bigint range). It loads the project, checks access with `authorize_user/2`, parses the id, and resolves `AuthoringResolver.from_resource_id/2`. It requires an activity resource type with `scope == :banked` and `deleted == false`. It then renders the activity:
  1. Builds a transient page content map: `%{"model" => [%{"type" => "activity-reference", "id" => "bank-question-preview", "activity_id" => revision.resource_id}], "bibrefs" => []}`.
  2. Resolves the integer ids in the activity's `bibrefs` with `AuthoringResolver.from_resource_id/2`, keeps only non-deleted bibliography entries (skipping the query when the question cites nothing), and serializes them with `BibUtils.serialize_revision/2`. `ActivityProvider.provide/6` is not used: with a single fixed activity reference there are no selections to fulfill, and it would only re-query the same revision.
  3. Calls `PageEditor.render_page_html(project_slug, content, author, preview: true, graded: false, bib_app_params: bib_revisions)`.
  Returns `{:ok, %{revision: revision, content_html: html, bib_revisions: bibs}}`, `{:error, {:not_authorized}}`, or `{:error, {:not_found}}` (also for render errors). Keeping rendering in the domain keeps the controller to transport only. Covers AC-003, AC-004, AC-005, AC-006, AC-007.
- **Web: `OliWeb.ActivityBankController.question_preview/2`** (new action). Calls the domain function. On success it renders `question_preview.html` under the `:delivery` root layout with `content_html`, `bib_app_params`, `scripts: Activities.get_activity_scripts()`, `activity_id`, `activity_title`, and `bank_path`. On any `{:error, _}` it calls `OliWeb.ResourceController.render_not_found/2`, which keeps the existing not-found behavior (HTTP 200 page). `{:error, {:not_authorized}}` cannot be reached through this route, because `AuthorizeProject` redirects first; rendering not-found for it is intentional defense in depth (AC-005). Covers AC-006, AC-008.
- **Template: `lib/oli_web/templates/activity_bank/question_preview.html.heex`** (new). Contains:
  - A sticky `<header>` banner labelled by its heading, with a focusable heading "Student Preview" (`tabindex="-1"`, question title in screen-reader-only text) and an Exit preview link styled with the shared HEEx `Button` primitive. The link's `href` is `bank_path`, so it works as the fallback without script.
  - The `#eventIntercept` content container with `phx-update="ignore"`.
  - Bibliography references via `OliWeb.BibliographyView` `_references.html`.
  - The activity scripts. The template has no inline script: on `DOMContentLoaded`, `assets/src/phoenix/app.ts` detects `#bank-question-preview-banner` and calls `initBankQuestionPreview` (`assets/src/phoenix/bank_question_preview.ts`: entry focus, `scroll-padding-top` set to the live banner height, and Exit) and `initPreviewActivityBridge('eventIntercept')`.
  It includes no delivery header, navigation, objectives, or previous/next controls. Covers AC-006, AC-009, AC-010.
- **Banner component.** A HEEx function component rendered with the design-system `Button` primitive (`variant={:primary}`, trailing icon). It is feature-local, inline in `lib/oli_web/templates/activity_bank/question_preview.html.heex`. A banner shared by all authoring previews is deferred to MER-6295.
- **Bank client.**
  - `ActivityBank.tsx#createActivityEditors` adds a Preview link to the bank's custom toolbar after Edit, matching the Figma order (Edit title · View revision history · Edit · Preview · Copy · Delete). It is the `PreviewLink` component (`assets/src/apps/bank/PreviewLink.tsx`), an `<a>` rendered by the new React design-token primitive `assets/src/components/design_tokens/primitives/Button.tsx`, with `href={bankQuestionPreviewPath(projectSlug, activityId)}`, `target="_blank"`, `rel="noopener"`, `data-bank-preview-id={activityId}`, a visible "Preview" label, and `aria-label="Preview {title} (opens in a new tab)"`. Covers AC-001, AC-002, AC-018.
  - `ActivityBank` listens on the `oli:bank-question-preview` `BroadcastChannel` on mount (closed on unmount, `listenForPreviewExit` in `PreviewLink.tsx`). Each bank tab has an id (`BANK_TAB_ID`) that its Preview links pass as the `bank_tab` query parameter. For `{type: 'exit', activityId, bankTabId}` with its own id, the bank focuses the matching `[data-bank-preview-id]` element and, only when it found one, replies `{type: 'exit-ack', activityId}`. Other bank tabs, non-integer ids, and missing targets are ignored. Covers AC-011.
- **Bank-scoped restyle.** `InlineActivityEditor` already receives `banked`.
  - When `banked` is true, it renders the revision-history link, the Copy icon button, and Delete with design-system styling and question-specific accessible names ("View revision history of {title}", "Copy {title}", "Delete {title}"). Decorative icons get `aria-hidden`.
  - When `banked` is true it renders a separate header (`renderBankedHeader`) built from the React design-token primitive and the new `ClockIcon`, `CopyIcon`, `LockIcon`, and `CheckIcon` in `components/misc/icons/Icons.tsx`. It passes the new optional `TextEditor` prop `affordanceClassName` so the Edit title affordance uses the primitive's text-button classes. Copy and Delete are icon buttons named "Copy {title}" and "Delete {title}"; Delete keeps the `editMode && canRemove` enablement and the bank's confirmation handler. The other repeated controls also carry the question title in their accessible names: "Edit title of {title}" (new optional `TextEditor` prop `affordanceAriaLabel`), "View revision history of {title}", and "Edit {title}" / "Done editing {title}" (`EditButton` receives `title`).
  - `EditButton` (bank-only) is restyled directly, keeping its lock/Done toggle (Edit orange, Done green).
  - The header keeps the title and the controls on one row; the title column wraps long titles. The controls move to a second, right-aligned row only when the card is too narrow for a 12rem title column (narrow screens and high zoom).
  - When `banked` is false, page-editor rendering is byte-for-byte unchanged.
  - The React button primitive is the new `assets/src/components/design_tokens/primitives/Button.tsx`, following `docs/design_tokens.md`; `components/common/Buttons` is not reused because it uses the old palette and cannot render a link.
  Covers AC-013, AC-014, AC-015, AC-016, AC-017, AC-018, AC-019.

### 4.2 State & Data Flow
1. The author activates Preview in the bank. The browser opens a new tab at `/authoring/project/:project_id/bank/preview/:activity_id?bank_tab=<bank tab id>`, without an opener (`rel="noopener"`).
2. The request runs the `/authoring/project` pipeline. `AuthorizeProject` validates the author and project, then the controller calls `ActivityBank.preview_activity/3`.
3. The working-publication revision is wrapped in transient content, rendered to HTML in `:author_preview` mode, and returned. No database writes occur.
4. In the preview tab, `initBankQuestionPreview` (started from the bundle) focuses the banner heading after load (AC-010). `initPreviewActivityBridge` handles submit (`/project/test/evaluate`), hints, and reset client-side (AC-008).
5. When the author activates Exit:
   - On a plain click (no modifier keys), the script sends `{type: 'exit', activityId, bankTabId}` on the `BroadcastChannel`, with the `bank_tab` value from its URL. When the originating bank tab acknowledges, it calls `window.close()`; if the tab is still open shortly after, it navigates to `bank_path`.
   - If the originating bank tab does not acknowledge within 200 ms, the URL has no `bank_tab`, or `BroadcastChannel` is unavailable, Exit navigates to `bank_path` (AC-012).
6. The bank tab receives the message and focuses the Preview link for that question. Its search, filters, paging, and scroll position were never unmounted (AC-011).

### 4.3 Lifecycle & Ownership
- Bank list state stays owned by the mounted `ActivityBank` component; this feature adds no storage.
- Preview page state is ephemeral and lives only in the preview tab's DOM and activity elements; reload starts fresh.
- The message listener is owned by `ActivityBank` and is removed in `componentWillUnmount`.
- Domain resolution is owned by `Oli.Authoring.Editing.ActivityBank`; transport and rendering by `OliWeb.ActivityBankController`.

### 4.4 Alternatives Considered
- **In-page modal preview inside the bank.** Rejected: the ticket requires a standalone preview without surrounding content, and delivery CSS and activity delivery elements conflict with the authoring page.
- **Same-tab navigation with bank state in the URL or session.** Rejected: it needs new state serialization for filters, paging, and scroll, which the ticket guidance explicitly avoids.
- **A LiveView for the preview.** Rejected: there is no server-driven interaction, and the existing preview pipeline is a plain controller render. A controller keeps it simpler and matches `ResourceController.preview/2`.
- **Reusing `ResourceController.preview/2` with a temporary page revision.** Rejected: it requires a persisted page revision, which the ticket forbids.
- **Opening the preview with `window.open` from a button.** Rejected: the ticket's accessibility section requires links for navigation. A link keeps link semantics (open in new tab, copy link).
- **Keeping an opener reference (`rel="opener"` plus `postMessage`).** Rejected after review: it gives the preview page, and frames embedded in the question, access to the bank tab. A same-origin `BroadcastChannel` coordinates Exit without exposing any window reference.

## 5. Interfaces
- Route (in the existing `/authoring/project` scope, next to `get("/:project_id/bank", ...)`): `get("/:project_id/bank/preview/:activity_id", ActivityBankController, :question_preview)`.
- Domain:
  ```elixir
  @spec preview_activity(String.t(), Author.t(), String.t() | integer()) ::
          {:ok, %{revision: Revision.t(), content_html: iodata(), bib_revisions: [map()]}}
          | {:error, {:not_authorized}}
          | {:error, {:not_found}}
  def preview_activity(project_slug, author, activity_id)
  ```
- Controller assigns for `question_preview.html`: `content_html`, `bib_app_params` (`%{bibReferences: bib_revisions}`), `scripts`, `activity_id`, `activity_title`, `bank_path` (`~p"/workspaces/course_author/#{project_slug}/activity_bank"`), `title` (`"Preview | #{activity_title}"`, safe when the title is nil).
- `BroadcastChannel` contract on `oli:bank-question-preview` (same-origin by construction): the preview sends `{type: "exit", activityId: number, bankTabId: string}`; only the bank tab with that id, and only when it lists the question, replies `{type: "exit-ack", activityId: number}`.
- Bank DOM contract: each Preview link carries `data-bank-preview-id="{activityId}"`.
- `TextEditor`: new optional affordance-style prop; default preserves current output.
- `InlineActivityEditor`: no new required props; bank styling keys off the existing `banked` prop.

## 6. Data Model & Storage
- No schema changes, migrations, or new tables.
- The transient page content map exists only in the request process.

## 7. Consistency & Transactions
- Preview is read-only: one working-publication lookup plus the existing provider/render reads. No transaction is opened and nothing is written (AC-007).
- Concurrent edits: preview reflects whatever revision is current in the working publication at request time; reloading the preview shows newer saves.

## 8. Caching Strategy
- N/A. No new cache. Existing resolver and registration lookups are reused as-is.

## 9. Performance & Scalability Posture
- One request per Preview activation: project lookup, one resolver query, a provider pass over a single activity reference, and one render. This is lighter than the existing page preview and needs no budget beyond it.

## 10. Failure Modes & Resilience
- Unknown or inaccessible project: `AuthorizeProject` redirects to `/workspaces/course_author` with a flash (existing behavior, AC-004).
- Non-integer, missing, deleted, non-activity, non-banked, or other-project activity id: safe not-found page via `render_not_found/2` (AC-005).
- Render error (`{:error, :not_found}` from `render_page_html/4`): mapped to `{:error, {:not_found}}` by the domain function, then the safe not-found page.
- Activity id outside the bigint range: rejected during parsing, so it returns not-found instead of a database error.
- Activity type with limited author-preview support (file upload, directed discussion, Logic Lab scoring, reports): renders with the existing author-preview behavior. No new capability is added (AC-008).
- Opener closed, cross-origin, or `window.close()` blocked: Exit navigates to `bank_path` (AC-012).
- The bank list changed so the question is no longer rendered when the message arrives: the focus lookup finds nothing and is a no-op. The bank keeps its state.

## 11. Observability
- No new telemetry, per the PRD. `AuthoringResolver` already emits `[:oli, :resolvers, :authoring]` duration events. Not-found paths use the existing not-found rendering.

## 12. Security & Privacy
- Authorization is layered: `authoring_protected` (authenticated author), then `AuthorizeProject` (`Accounts.can_access?/2` and active project), then `authorize_user/2` inside the domain function, so the domain contract is safe for other callers.
- Identifier forging: the activity is resolved only inside the authorized project's working publication and must be a banked, non-deleted activity. Any other id yields the same not-found response, so existence in other projects is not disclosed.
- The Preview link uses `rel="noopener"`, so the preview page holds no reference to the bank tab. `BroadcastChannel` only reaches same-origin pages, and both ends validate the message type and activity id.
- The preview template has no inline script; initialization lives in the bundle.
- The preview exposes nothing beyond what the author can already see in the bank editor. No learner data is involved.

## 13. Testing Strategy
- ExUnit, domain (`test/oli/authoring/editing/activity_bank_test.exs`, or the existing module's test file):
  - Collaborator gets `{:ok, revision}` for a banked activity not used by any page (AC-003).
  - A non-collaborator gets `{:error, {:not_authorized}}` (AC-004).
  - An activity from another project, a page-scoped (non-banked) activity, a deleted activity, a non-activity resource, and a non-integer id each get `{:error, {:not_found}}` (AC-005).
- ExUnit, controller (`test/oli_web/controllers/activity_bank_controller_test.exs`):
  - 200 for a collaborator. The body contains the activity element, the banner, and the Exit control, and has no delivery header or navigation markers (AC-003, AC-006).
  - Redirect for a non-collaborator or unknown project (AC-004).
  - Not-found page for forged or missing ids (AC-005).
  - Row counts for revisions, sections, enrollments, resource accesses, and activity attempts are unchanged after the request (AC-007).
- Jest (`assets/test/apps/bank/` or `assets/test/components/activity/`):
  - The Preview link renders per question with `href`, `target`, `rel="noopener"`, `data-bank-preview-id`, and `aria-label` containing the title (AC-001, AC-002, AC-018).
  - The message handler focuses the matching link only for same-origin, correctly typed messages (AC-011).
  - With `banked`, the restyled controls call the same handlers: edit toggle, duplicate, delete with confirmation, title save and cancel (AC-014).
  - The revision link is rendered only when `revisionHistoryLink` is true (AC-015).
  - Without `banked`, `InlineActivityEditor` and `TextEditor` markup is unchanged (AC-016).
  - Icon-only controls have accessible names, and icons are `aria-hidden` (AC-018).
- Existing suites `test/oli_web/live/workspaces/course_author/activity_bank_live_test.exs` and `test/oli_web/controllers/activity_bank_controller_test.exs` must keep passing.
- Browser (manual, via the `ui_workflow` layout and visual QA plus targeted checks):
  - Entry focus (AC-010); Exit focus restoration with filters, paging, and scroll preserved (AC-011); fallback with the bank tab closed (AC-012).
  - Sticky banner while scrolling, without obscuring focused content (AC-009).
  - Evaluate, hints, and reset per bank activity type (AC-008).
  - Keyboard-only pass (AC-017); zoom and narrow widths (AC-019).
  - Visual fidelity and states against Figma (AC-013); page editor toolbar unchanged (AC-016).

## 14. Backwards Compatibility
- `InlineActivityEditor` and `TextEditor` keep their current output when used outside the bank. New props are optional with defaults matching today's behavior.
- The existing section selection preview (`ActivityBankController.preview/2`) and its route are untouched.
- No API, schema, or persisted-data changes; deploy and rollback are code-only.

## 15. Risks & Mitigations
- Bank restyle leaks into the page editor through shared components: gate on `banked` and an explicit optional `TextEditor` prop; add Jest assertions for unchanged non-bank output.
- `window.close()` or tab activation behaves differently across browsers: notify the bank first, close only after it acknowledges, then a timed fallback navigation to `bank_path`; verify in supported browsers.
- Transient content triggers code paths that expect a persisted page (ordinals, groups, bibliography): use the same `render_page_html/4` path the page preview uses (bibliography serialized with the same `BibUtils` helper), with an ungraded, single-activity model; cover with controller tests.
- Sticky banner obscures focused content: the preview script sets `scroll-padding-top` on the document to the banner's live height (it grows when the banner wraps); verify with keyboard navigation at increased zoom.

## 16. Open Questions & Follow-ups
- Resolved (design, 2026-12-09): Figma `534-12632` now shows the toolbar states. Done is green (`Fill-Accent-fill-accent-green-bold` border, `Text-text-accent-green` text), labels use sentence case, and Exit preview uses `Fill-Buttons-fill-primary` as in Figma.
- Resolved (design, 2026-12-09): dark mode follows Figma `803-12386`. The banner and heading use their tokens' dark values, and Exit preview becomes a transparent button with a 50% white border and white text. The stacked banner layout on narrow screens is approved.
- Follow-up (out of scope): retire or redirect the legacy `/authoring/project/:project_id/bank` route if it is no longer linked.

## 17. References
- PRD: `docs/exec-plans/current/features/activity-bank-preview/prd.md`
- Requirements: `docs/exec-plans/current/features/activity-bank-preview/requirements.yml`
- Jira: MER-6215 (epic MER-6158)
- Figma: `484-13190` (preview), `484-13119` (preview section), `534-12632` (bank controls), `803-12386` (dark mode banner), `554-15342` (authoring preview limits note)
- Code: `lib/oli/authoring/editing/activity_bank.ex`, `lib/oli/publishing/authoring_resolver.ex`, `lib/oli/authoring/editing/page_editor.ex`, `lib/oli_web/controllers/resource_controller.ex`, `lib/oli_web/templates/resource/page_preview.html.heex`, `lib/oli_web/controllers/activity_bank_controller.ex`, `lib/oli_web/plugs/authorize_project.ex`, `lib/oli_web/components/delivery/layouts.ex`, `assets/src/apps/bank/ActivityBank.tsx`, `assets/src/apps/bank/EditButton.tsx`, `assets/src/components/activity/InlineActivityEditor.tsx`, `assets/src/components/TextEditor.tsx`, `assets/src/components/misc/DeleteButton.tsx`, `assets/src/phoenix/activity_bridge.ts`
- Guides: `docs/BACKEND.md`, `docs/FRONTEND.md`, `docs/TESTING.md`, `docs/DESIGN.md`, `docs/design_tokens.md`, `.agents/ui-workflow/README.md`
