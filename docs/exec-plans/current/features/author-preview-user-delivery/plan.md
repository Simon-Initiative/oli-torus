# Author-linked preview users in delivery - Delivery Plan

Scope and reference artifacts:
- PRD: `docs/exec-plans/current/features/author-preview-user-delivery/prd.md`
- FDD: `docs/exec-plans/current/features/author-preview-user-delivery/fdd.md`
- Audit: `docs/exec-plans/current/features/author-preview-user-delivery/session-identity-audit.md`
- Requirements: `docs/exec-plans/current/features/author-preview-user-delivery/requirements.yml`

## Scope
MER-6225 is delivered as one ticket and one PR to `master`, built in dependency-ordered phases. Each phase ends in a reviewable commit, and commits are made only when Santiago asks.
- **What changes:** admin section preview and template preview run as the author's preview user, carried by a per-tab signed preview context, and the shared hidden-instructor helpers are removed.
- **Out of scope:** Full Course Preview (MER-6241), the Reset button UI (MER-6277), hiding preview users in rosters and analytics, guards on downstream effects (LMS passback, certificates, xAPI, GenAI), and cleanup of legacy hidden users.

## Clarifications & Default Assumptions
- **Per-tab context (option A):** chosen 2026-12-10 to follow the ticket literally. A tab without a token keeps the real learner identity.
- **Learner-role preview users stay visible** in rosters and analytics. This is an open product question; only the section overview instructor list filters `is_preview`.
- **GenAI dialogue and triggers** follow the section configuration for preview users. This is an open product question and is not blocking.
- **`Oli.Accounts.PreviewUsers` API stays as on `master`.** `PreviewContext.validate/3` loads the user directly so it can tell `:author_mismatch` from `:stale_preview_user`; no helper is added. If MER-6277 changes the API, rebase and adapt in Phase 1.
- **Coordination with Gastón (MER-6235/6236/6241):** if his reply changes the entry points, revisit Phase 2 before it starts. Otherwise proceed.
- **Tests:** each phase runs targeted test files. The full `mix test` suite runs in Phase 7, or earlier only when Santiago asks.
- **Line numbers** in the FDD and the audit are from `b4f5952ef2`; re-locate them before editing.

## Phase 1: Domain preview context
- Goal: a web-independent module that establishes and validates an author's preview context for a section. Covers FR-003, FR-005 and FR-006.
- Tasks:
  - [x] Create `Oli.Delivery.PreviewContext` with a struct and `establish/2`, `validate/3` and `authorize/2`:
    - blueprint section: content admin or author of the blueprint (moved from `TemplatePreview.authorize_author/2`);
    - enrollable section: `Accounts.is_admin?/1`;
    - error atoms with no fallback.
  - [x] `validate/3` re-checks the current (non-superseded) user, author ownership and section access, and enrolls idempotently when the section is reached without an enrollment.
- Testing Tasks:
  - [x] `test/oli/delivery/preview_context_test.exs`:
    - admin gets an instructor enrollment and a regular author a learner one (AC-004);
    - reuse across sections (AC-007);
    - distinct users per author (AC-006);
    - concurrent `establish` (AC-008);
    - a stale user after a reset is rejected and a new entry uses the replacement (AC-012);
    - promotion gives an instructor enrollment (AC-013);
    - author mismatch and foreign user id rejected (AC-014);
    - revoked access, and enrollment alone does not authorize (AC-015);
    - a provisioning failure returns an error and never another user (AC-016).
  - Command(s): `mix test test/oli/delivery/preview_context_test.exs test/oli/accounts/preview_users_test.exs`
- Definition of Done:
  - Module and tests are green, with `@doc` on the public functions. No caller in the web layer yet.
- Gate:
  - Gate A: domain tests pass and `mix compile` shows no warnings.
- Dependencies:
  - None (MER-6276 is on `master`).
- Parallelizable Work:
  - Phase 5's client module (`preview_context.ts`) can be drafted in parallel, since it only needs the agreed header and param names.

## Phase 2: Transport, plug and LiveView hook
- Goal: one request-level resolver that applies a validated context to the conn or socket while keeping the real actor. Covers FR-004, FR-006 and FR-007.
- Tasks:
  - [x] Create `OliWeb.PreviewContext` (also `resolve/5`, the shared rule decision, and `with_token/2`):
    - token `sign/1` and `verify/1` (`Phoenix.Token`, salt `"preview context"`, `max_age` 24 h, claims author and user ids);
    - `token_from_conn/1` (header `x-torus-preview-context`, then `preview_ctx`) and `token_from_socket/2` (params, then connect params);
    - `apply_to_conn/2` and `apply_to_socket/2`: set `current_user` to the preview user, move the previous one to `real_user`, set `preview_context` and `preview_token`, rebuild `ctx`.
  - [x] Create `OliWeb.Plugs.PreviewContext` with FDD rules 1–4:
    - valid token → apply;
    - invalid token → re-enter with a fresh context for HTML GET (403 page when not authorized), 403 for APIs;
    - no token, no real user, admin → establish and apply (no redirect; LiveViews patch the token into the URL);
    - Instructor View route with an admin who is not a real instructor → same as the previous rule;
    - real user → unchanged.
  - [x] Create `OliWeb.LiveSessionPlugs.SetPreviewContext` with the same rules. Attach a `handle_params` hook that `push_patch`es `preview_ctx` back into the URL (only on views that implement `handle_params/3`), and halt with a redirect when the context is invalid and cannot be re-entered.
  - [x] Router:
    - replace `plug(:auto_enroll_admin)` in `:delivery_protected`;
    - add the plug to the student shell scope before `:require_enrollment`;
    - run `:delivery_protected` (which now holds the plug) before `:redirect_by_attempt_state` in the lesson scope;
    - add `SetPreviewContext` right before `{UserAuth, :ensure_authenticated}` (moved there in Phase 3) in `:delivery`, `:delivery_preview`, `:delivery_prologue`, `:delivery_lesson`, `:delivery_lesson_review`, `:instructor_preview_lesson`, `:load_section`, and the Manage sessions `auto_enroll_admin` also covered (`:instructor_dashboard`, `:schedule_gating`, `:manage_section`, `:enrolled_students`).
  - [x] `RedirectByAttemptState`: drop the `current_author.id` fallback.
  - [x] Render `<meta name="preview-context">` in the delivery root layout (`layout/delivery.html.heex`) when `@preview_token` is set.
- Testing Tasks:
  - [x] Token round trip, tampering and expiry; header vs query precedence.
  - [x] Plug rules 1–4, each with and without a real learner logged in:
    - no `:user_token` or `:current_user_id` written for the preview user (AC-011);
    - an invalid or forged token never falls back (AC-014, AC-018).
  - [x] LiveView:
    - mount, reconnect via connect params, and `handle_params` keeping the URL (AC-010);
    - learner tab vs preview tab of the same section in separate conns over one session (AC-009);
    - an ordinary instructor keeps their identity in Instructor View (AC-023).
  - Command(s): `mix test test/oli_web/preview_context_test.exs test/oli_web/plugs/preview_context_test.exs test/oli_web/live_session_plugs/set_preview_context_test.exs`
- Definition of Done:
  - Preview requests resolve to the preview user and non-preview requests are unchanged.
  - `auto_enroll_admin` is no longer called from the router. Its removal from `UserAuth` is part of Phase 6.
- Gate:
  - Gate B: transport tests pass, plus the existing delivery LiveView test files touched by the router change (`test/oli_web/live/delivery/student/*`, `test/oli_web/live/delivery/instructor/*`).
- Dependencies:
  - Phase 1.
- Parallelizable Work:
  - Phase 5's client work.

## Phase 3: Entry points (admin section, Instructor View, template)
- Goal: every preview entry mints or uses the context. Covers FR-001 and FR-002.
- Tasks:
  - [x] `TemplatePreview.prepare_launch/2` (section, author):
    - delegate to `PreviewContext.establish/2` and return the context (the controller signs the token);
    - remove `resolve_launch_identity/2`, the real-learner enrollment and the `:hidden_instructor` branch;
    - update the two product details LiveViews that also call it.
  - [x] `ProductsController.preview_launch/2`: keep the template session keys and redirect to `/sections/:slug?preview_ctx=…`, with no `log_in_user`.
  - [x] `ProductsController.preview_exit/2`: clear the template keys and redirect to the return destination, with no `log_out_user` (AC-005).
  - [x] `PageDeliveryController`:
    - `page_preview` adaptive branch renders through the preview user (AC-002); the "not supported" branch and its template are removed;
    - `*_preview` and `adaptive_screen_preview` use `current_user` instead of `current_author || current_user`.
  - [x] `PreviewViewSwitch`: pin that `preview_ctx` survives switching, with the resource and `return_to` preserved (AC-001).
  - [x] Router: the preview plug runs before `:require_authenticated_user_or_guest` and `SetPreviewContext` before `{UserAuth, :ensure_authenticated}`, so a regular author without a real login reaches the template preview.
  - [x] Server redirects to `/sections/...` keep the token while a context is applied.
- Testing Tasks:
  - [x] Template launch and exit for an admin and a regular author, with and without a real learner:
    - instructor or learner enrollment (AC-004);
    - real login and progress untouched (AC-004, AC-011);
    - return destination kept (AC-005).
  - [x] Admin enters a section that has a legacy hidden instructor, switches views, navigates and opens an adaptive page, all as the preview user (AC-001, AC-002, AC-021).
  - [x] An admin with a real learner logged in previews as the preview user, and the learner's records are unchanged (AC-003).
  - Command(s): `mix test test/oli/delivery/template_preview_test.exs test/oli_web/controllers/products_controller_test.exs test/oli_web/controllers/page_delivery_controller_test.exs test/oli_web/delivery/instructor/preview_view_switch_test.exs`
- Definition of Done:
  - No entry path selects a shared hidden user or substitutes a real learner.
- Gate:
  - Gate C: entry-point tests pass, and a manual smoke test of admin Instructor View to Student Preview and of template launch/exit in the dev server.
  - Done 2026-12-11: smoke test passed for admin entry, view switch, reload, adaptive page, admin with a real learner, and template launch/exit (author, admin, author with a learner). The welcome "Go to course" redirect losing the token moved to Phase 5.
- Dependencies:
  - Phase 2.
- Parallelizable Work:
  - Phase 4 server tasks that do not touch the same controllers.

## Phase 4: API, sockets and session-identity readers
- Goal: activity requests and side effects belong to the preview user, and a missing or invalid context is rejected. Covers FR-007.
- Tasks:
  - [x] `Api.AttemptController`: replace the session `:current_user_id` reads (triggers, LLM feedback) with `conn.assigns.current_user`.
  - [x] Rule 5: a shared check that rejects attempt guids owned by a preview user unless the request carries the matching validated context. Apply it to the activity attempt, resource attempt state, page lifecycle and legacy superactivity endpoints. Done as `OliWeb.Plugs.PreviewAttemptOwner`, backed by `Oli.Delivery.PreviewContext.preview_attempt_owner_ids/2`.
  - [x] Add the preview plug to the section-less delivery API scopes (`/api/v1/state`, `/api/v1/xapi/delivery`, `/api/v1/page_lifecycle`, `/api/v1/blob`, `/api/v1/activity/report`) and to `/jcourse/superactivity/*`. The API scopes already had it through `:delivery_protected` (Phase 2); only the superactivity scope needed `:preview_context`.
  - [x] `LegacySuperactivityController.command_server_url/2`: append `preview_ctx` in a preview.
  - [x] `OliWeb.UserSocket.connect/3` accepts the preview token and checks the author from the `connect_info` session. HTTP and LiveView `SetToken` emit the preview token in a preview and never sign a preview user. The client already sends `window.userToken` as the `token` param, so the preview token arrives there; the endpoint now passes the session in `connect_info`, which Phoenix only fills when the client sends `_csrf_token` (Phase 5).
  - [x] `Dialogue.WindowLive`: the layouts pass `current_user_id` from the assign in the `live_render` session.
- Testing Tasks:
  - [x] Attempt requests act for the preview user with a real learner logged in, and the real learner's records are unchanged (AC-017). The trigger and LLM-feedback paths are covered by the same `current_user` assign; no dedicated test fires a trigger.
  - [x] Superactivity, page lifecycle and resource attempt state with a preview-owned guid and no or invalid context return 403, with no fallback to the session learner (AC-018).
  - [x] Global and section extrinsic state are written for the preview user (AC-017).
  - [x] `UserSocket` with a valid, forged or stale preview token (AC-014).
  - Command(s): `mix test test/oli_web/controllers/api/attempt_controller_test.exs test/oli_web/controllers/legacy_superactivity_controller_test.exs test/oli_web/controllers/api/page_lifecycle_controller_test.exs test/oli_web/channels/user_socket_test.exs`
- Definition of Done:
  - Every OWNERSHIP row in `session-identity-audit.md` marked "fix" is done, and the AUTH rows are unchanged.
- Gate:
  - Gate D: API tests pass, and the audit file is updated with the final line numbers.
- Dependencies:
  - Phase 2. It can overlap with Phase 3.
- Parallelizable Work:
  - Phase 5.

## Phase 5: Client transport
- Goal: a preview tab sends its context on every API call, socket connect and navigation. Covers FR-004.
- Tasks:
  - [x] `assets/src/phoenix/preview_context.ts`: `getPreviewContext()` (meta tag, then `location.search`) and `withPreviewContextHeader(headers)`, which keeps the caller's headers.
  - [x] Send the header from `makeRequest` (`assets/src/data/persistence/common.ts`), `activity_bridge.ts`, `discussion-service.ts`, `OliEmbeddedDelivery.tsx` and `lti_platform.ts`.
  - [x] Add `preview_ctx` to the `LiveSocket` params (`assets/src/phoenix/app.ts`), and `_csrf_token` to the `UserSocket` params (`socket.ts`, `discussion-channel.ts`) so the server gets the session to check the author; the preview token already travels as `token`.
  - [x] A capture-phase click/submit listener that adds `preview_ctx` to same-origin `/sections/...` links and forms when the page has a context. GET forms get a hidden field; `phx-submit` forms are left to LiveView.
  - [x] Full-page redirects issued by a connected LiveView (for example "Go to course" on the welcome page) keep `preview_ctx` for same-origin `/sections/...` targets. Found in the Gate C smoke test. Done by wrapping `liveSocket.redirect` and `historyRedirect`.
  - [x] Server-built URLs carry the token: the adaptive iframe `src` (`lesson_live.ex`), the page lifecycle `redirectTo` and `restartUrl`, and the adaptive player's `previousPageURL`, `nextPageURL` and `overviewURL`. `with_token/2` returns the path unchanged without a token.
- Testing Tasks:
  - [x] Jest (`assets/test/phoenix/preview_context_test.ts`): header merge keeps the caller's headers; only same-origin `/sections/` URLs are rewritten; nothing changes without a context; links, forms and live redirects keep the token.
  - [x] LiveView or controller tests for the iframe `src` and `redirectTo` with the token (AC-010).
  - Command(s): `yarn --cwd assets test test/phoenix/preview_context_test.ts`, `yarn --cwd assets run check-types`, `mix test test/oli_web/controllers/api/preview_attempt_owner_test.exs test/oli_web/live/delivery/student/lesson_live_test.exs`
- Definition of Done:
  - A preview tab keeps its context across links, forms, live navigation, the adaptive iframe and finalize redirects, and a tab without a context sends nothing.
- Gate:
  - Gate E: Jest and `check-types` are clean, and a manual two-tab check (learner and preview of the same section) in the dev server passes (AC-009, AC-010).
  - Done 2026-12-11: learner and preview tabs of the same section over one browser session. The preview tab kept its context through links, the view switch, a lesson and a reload; its activity answer was saved for the preview user, and the learner tab stayed the learner and did not see it. The check also found that `'phoenix/preview_context'` resolves to the npm `phoenix` package in webpack, so the imports are relative.
- Dependencies:
  - The token and header names from Phase 2. The end-to-end check needs Phases 2–4.
- Parallelizable Work:
  - It can start alongside Phase 1.

## Phase 6: Remove the shared hidden-instructor helpers
- Goal: no caller relies on the shared-user helpers, and existing records are preserved. Covers FR-008 and FR-009.
- Tasks:
  - [x] Remove `UserAuth.auto_enroll_admin/2`.
  - [x] Remove `Sections.fetch_hidden_instructor/1`, `ensure_hidden_instructor/1`, `create_hidden_instructor/1` and `ensure_hidden_user_research_opt_out/1`.
  - [x] Remove the hidden-user branches in `RemixSection` and `Remix.init/2` (including `maybe_include_hidden_instructor_product_sources/3`). Check that admin remix through `{:admin, author, section}` lists the same sources. `Mount.for` prefers the admin, so admin remix (which lists all active templates) is unchanged with a preview user present; the community-only source helpers went with the hidden branch.
  - [x] `Sections.OverviewView`: also exclude `is_preview` from the instructor list (AC-022).
  - [x] `Oli.Scenarios.SectionOps`: assessment-setting updates act as the scenario's default author, passed in by `ManipulateHandler`.
  - [x] Update `test/oli/delivery/hidden_instructor_test.exs` (replaced by preview-context coverage), `test/oli/delivery/template_preview_test.exs`, `test/oli_web/live/remix_section_test.exs`, `test/oli/delivery/remix/init_test.exs` and `test/oli_web/controllers/legacy_superactivity_controller_test.exs`. `hidden_instructor_test.exs` and the two hidden-instructor community-source tests are deleted (the behavior is gone); the superactivity tests use a regular instructor.
- Testing Tasks:
  - [x] `rg "fetch_hidden_instructor|ensure_hidden_instructor|auto_enroll_admin" lib test` returns nothing (AC-020).
  - [x] Existing hidden users and their enrollments are untouched and never selected for a new preview (AC-021).
  - [x] Overview instructor list excludes preview users (AC-022, `test/oli_web/live/sections/overview_view_test.exs`); admin remix works (AC-022).
  - Command(s): `mix test test/oli/delivery test/oli_web/live/remix_section_test.exs test/oli_web/live/sections test/scenarios`
- Definition of Done:
  - The shared-user code is gone, scenario and remix tests pass, and the general `hidden` flag and the instructor workspace panel are kept.
- Gate:
  - Gate F: removal checks and the affected suites are green.
  - Done 2026-12-11: the removal grep is empty; `mix test test/oli/delivery test/oli_web/live/remix_section_test.exs test/oli_web/live/sections test/scenarios` plus the touched controller tests ran 2290 tests, with one missing test alias fixed and its file rerun green.
- Dependencies:
  - Phases 3 and 4 (every caller replaced first).
- Parallelizable Work:
  - None (it touches shared code that the earlier phases depend on).

## Phase 7: Verification and PR readiness
- Goal: end-to-end verification against every AC, and PR material. Covers AC-019 and AC-024.
- Tasks:
  - [x] Manual QA following the PRD QA plan (admin, regular author, admin with a learner, two tabs, Reset), recorded in the PR or Jira. Done 2026-12-11 in the dev server: Gate C and Gate E covered admin entry, view switch, adaptive, a real learner with a preview tab, activity ownership and template launch/exit. This phase added two preview tabs of different sections (each kept its section through navigation and reload) and a reset (`PreviewUsers.reset_preview_user/1`, which has no UI yet): the open tab re-entered with the replacement user, its progress started empty, and the superseded user kept its enrollment and attempt. Views without `handle_params/3` keep the stale token in the URL after a reset; the meta tag, socket and links use the new one, and a reload re-enters.
  - [x] Confirm that no global admin permission, second user store or preview marker on real sections was added, and that Full Course Preview presentation is untouched (AC-024). No migrations, schema or section changes; the only presentation change is the preview-context meta tag.
  - [ ] Copy `session-identity-audit.md` (final line numbers) into the PR description (AC-019).
  - [x] Promote `requirements.yml` statuses with proofs. AC-019 stays at `verified_plan` until the PR description carries the audit.
  - [x] Run `harness-review` over the full diff. Done 2026-12-11 (security, performance, Elixir, TypeScript, requirements). Fixed, as agreed with Santiago:
    - the student dashboard and instructor dashboard preview routes: the plug checks a token against the section in the path, and their live sessions run `{SetPreviewContext, :token_only}`. Without a token they behave as on `master`;
    - `SectionOps` gets `state.current_author`, which is set in ownership mode too;
    - the enrollment check looks up by section id without the section status filter, so archived sections skip the enrollment transaction;
    - client: a GET form keeps the token when the URL already had it, the form method is read from the attribute, and middle-click is rewritten;
    - the first LiveView dead render reuses the plug's context;
    - the unused `Sections.ensure_student_enrollment/2` is removed, and `@doc` is added to the new plugs;
    - proofs added or corrected for AC-004, AC-008, AC-012, AC-014, AC-015, AC-016, AC-017 and AC-021.
    - Accepted exception (AC-015): section-less APIs check only ownership (see `fdd.md`, Failure Modes).
  - [x] Second `harness-review` over the full diff (2026-12-11). Fixed, as agreed with Santiago:
    - `/api/v1/blob` (`:text_api`) now loads the author, so preview tabs can use the new blob API;
    - `:token_only` routes reject an invalid token instead of starting a new preview;
    - `preview_ctx` is filtered from parameter logs;
    - the context menu also rewrites links;
    - new tests: LiveView rejection on connect, a hint trigger fired for the preview user, template exit with a legacy hidden login, blob API in a preview tab;
    - doc fixes (PRD §8 and §10, AC-020, AC-024, audit header, `validate/3` errors).
  - Deferred by Santiago (low, recorded for follow-up):
    - performance: section loaded on LiveView mounts for admins who will not preview; a stale token in a controller page URL repeats the locking establish on reload; `establish/2` always takes the author lock; `Blueprint.is_author_of_blueprint?/2` counts instead of `exists?`;
    - `PreviewAttemptOwner` checks activity and resource guids but not part attempt guids (pre-existing lack of ownership checks on part endpoints);
    - a leftover token in a URL gives a learner without an author login a 403 (fail-closed, see `fdd.md`);
    - `any` types and the header cast in `preview_context.ts`.
- Testing Tasks:
  - [ ] Full backend suite with clean ExUnit output (only with Santiago's go-ahead).
  - [ ] Frontend tests and type check.
  - Command(s): `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix test`, `yarn --cwd assets test`, `yarn --cwd assets run check-types`
- Definition of Done:
  - All ACs have proofs in `requirements.yml`, the review findings are resolved or explicitly deferred by Santiago, and the PR description is ready.
- Gate:
  - Gate G: green suites, review complete, and Santiago approves committing.
- Dependencies:
  - Phases 1–6.
- Parallelizable Work:
  - Drafting the PR description while the suites run.

## Parallelization Notes
- Phase 5 (client) is independent of the server phases once the token, header and param names are fixed. It can start with Phase 1.
- Phases 3 and 4 both depend on Phase 2 and touch mostly different files. They can interleave, except in `PageDeliveryController` (Phase 3 owns it).
- Phase 6 must wait until every caller is replaced (Phases 3 and 4).
- The answer from Gastón on MER-6235/6236 only affects Phase 2's entry rules. If it has not arrived, proceed with the FDD design.

## Phase Gate Summary
- Gate A: domain context tests green, no compile warnings.
- Gate B: transport tests and the affected delivery LiveView tests green.
- Gate C: entry-point tests green, plus a manual smoke test of admin and template preview.
- Gate D: API and socket tests green, audit line numbers updated.
- Gate E: Jest and `check-types` clean, plus a manual two-tab check.
- Gate F: shared helpers gone, remix and scenario suites green.
- Gate G: full suites green, `harness-review` done, Santiago approves the commit.
