# Author-linked preview users in delivery - Functional Design Document

## 1. Executive Summary
Admin section preview and template preview stop logging a shared hidden instructor into the browser. When a tab enters a preview, the server creates a **preview context**:
- The context is the authenticated author plus that author's current preview user (MER-6276).
- It travels as a signed, per-tab token: in the URL query (`preview_ctx`), in a request header on API calls (`x-torus-preview-context`), and in the LiveView connect params.

On every request, a single resolver (plug and `on_mount` hook):
1. verifies the token,
2. re-checks against the database that the token's author is the logged-in author and its user is that author's *current* preview user,
3. authorizes the author for the requested section,
4. sets `current_user` to the preview user, while the real login stays in `real_user` / `current_author`.

Delivery code already reads `current_user`, so ownership of enrollment, attempts, progress, grading and events moves with that one swap. The few places that read the session's `:current_user_id` directly are changed to read the assign.

A tab without a token keeps the real learner identity. An admin with no real learner login gets their own preview user without needing a token. No session token is ever created for a preview user.

The shared hidden-instructor helpers and every branch that depends on them are then removed. The context is generic (author, preview user, section from the URL plus a per-section authorization rule), so MER-6241 can add project preview sections as one more authorization clause.

## 2. Requirements & Assumptions
- Functional requirements:
  - FR-001: admin section preview (controller, LiveView, adaptive) uses the admin's preview user with instructor enrollment.
  - FR-002: template preview uses the author's preview user under the role rule, without logging it in.
  - FR-003: one preview user per author, reused across sections; idempotent provisioning.
  - FR-004: per-tab preview context through navigation, refresh, reconnect and activity requests.
  - FR-005: Reset Preview User and admin promotion are honored.
  - FR-006: the real actor and the section are authorized on every request; no fallback identity.
  - FR-007: session-derived identity audit, with ownership moved to the preview user.
  - FR-008: removal of the shared hidden-instructor helpers.
  - FR-009: unrelated identities and previews unchanged.
- Non-functional requirements:
  - The preview user is never trusted from the client: every request revalidates against the database.
  - No session token for preview users.
  - At most a few indexed queries per request.
  - No new tables.
  - Clean ExUnit output.
- Assumptions:
  - Per-tab context is required, including an admin whose real learner is enrolled in the same section (decided 2026-12-10, following the ticket literally).
  - Learner-role preview users stay visible in rosters and analytics (open question parked for product). Only the section overview instructor list is filtered.
  - `Oli.Accounts.PreviewUsers` (MER-6276) is the only provisioning API. It gains one read-only helper (§5).
  - Template preview keeps its existing session keys (`template_preview_mode`, `template_preview_section_slug`, `template_preview_return_to`) for the banner and the exit return. They no longer carry identity.

## 3. Repository Context Summary
- What we know:
  - **Shared-user entry points:**
    - `OliWeb.UserAuth.auto_enroll_admin/2` (`:delivery_protected`) writes the hidden user's `:user_token` into the session. The hidden user then sticks to the browser across sections.
    - `Oli.Delivery.TemplatePreview.prepare_launch/3` enrolls the logged-in real learner, or ensures a hidden instructor.
    - `ProductsController.preview_launch/2` calls `UserAuth.log_in_user` for the hidden user, and `preview_exit/2` logs it out.
  - **Identity loading:**
    - HTTP: `UserAuth.fetch_current_user` loads it from the session token.
    - LiveView: `UserAuth.mount_current_user` re-reads `session["user_token"]` on the connected mount and on reconnect. The conn assign is only reused on the disconnected render.
  - **Route families:**
    - Student Preview uses the ordinary delivery routes, where `PreviewViewSwitch.preview_view/1` derives `preview_view: :student` from the actor.
    - Instructor View lives under `/sections/:slug/instructor/...`.
    - The view switch keeps query params except `request_path`, `instructor_view` and `return_to`.
  - **Raw session `:current_user_id` readers:**
    - `Api.AttemptController` (triggers and LLM feedback, lines 514, 635, 746, 751)
    - `Dialogue.WindowLive` (line 156)
    - `CollabSpaceConfigView` (line 69) and `TechSupportLive` (lines 404, 416): AUTH, these keep the real actor.
  - **Delivery routes with no section in the path:** `/api/v1/state` (global state), `/api/v1/xapi/delivery`, `/api/v1/page_lifecycle`, `/api/v1/blob`, `/api/v1/activity/report`, `/jcourse/superactivity/*`.
  - **Client transport points:**
    - Shared helpers: `makeRequest` (`assets/src/data/persistence/common.ts`) and `assets/src/phoenix/activity_bridge.ts`.
    - Raw `fetch` in `discussion-service.ts`, `OliEmbeddedDelivery.tsx` and `lti_platform.ts`.
    - `LiveSocket` params (`assets/src/phoenix/app.ts:55`) and `UserSocket` params (`socket.ts`, `discussion-channel.ts`).
    - Around 150 server-rendered `/sections/...` links that drop extra query params.
  - **Code that branches on `hidden`:** remix (`RemixSection`, `Remix.init/2`), template preview, products exit, section overview instructor list, instructor workspace panel, `Oli.Scenarios.SectionOps`.
  - **Data that leaves Torus with no preview or hidden guard:** LMS grade passback (`Grading.send_score_to_lms`), certificate emails, xAPI, GenAI.
- Unknowns to confirm:
  - GenAI dialogue and triggers run for preview users and follow the section's configuration like any learner. Confirmed by product (Jess, 2026-12-15).
  - Whether MER-6235/6236 touch the same entry points (question sent to Gastón).

## 4. Proposed Design
### 4.1 Component Roles & Interactions
- **`Oli.Delivery.PreviewContext` (new, domain).** Builds and validates contexts with no web dependencies.
  - `establish(author, section)`:
    1. authorizes the author for the section (rule below),
    2. calls `PreviewUsers.resolve_preview_user/1` and `enroll_preview_user/3`,
    3. returns `{:ok, %PreviewContext{author, preview_user, section}}`.
  - `validate(author, preview_user_id, section)`:
    - checks that the id is the author's *current* preview user (not superseded),
    - re-authorizes the section,
    - ensures the enrollment exists (idempotent, for sections reached by navigation).
  - **Authorization rule** (one function, extended later by MER-6241):
    - blueprint section: content admin, or author of the blueprint (today's `TemplatePreview.authorize_author/2`);
    - enrollable section: `Accounts.is_admin?/1`.
  - Errors are atoms (`:unauthorized`, `:stale_preview_user`, `:author_mismatch`, `:provisioning_failed`) with no fallback.
- **`OliWeb.PreviewContext` (new, transport).**
  - Signs and verifies the token: `Phoenix.Token` with salt `"preview context"`, claims `%{"a" => author_id, "u" => preview_user_id, "s" => section_id}` (the section the context was established for) and a `max_age` of 24 h.
  - Reads the token from the header, the `preview_ctx` query param or the LiveView connect params.
  - Applies the context to the conn or socket:
    - `current_user` becomes the preview user,
    - `real_user` holds the previous `current_user`,
    - `preview_context` and `preview_token` are set,
    - `ctx` is rebuilt.
- **`OliWeb.Plugs.PreviewContext` (new plug), replacing `auto_enroll_admin`.** It decides the request's identity:
  1. **Token present:** verify and `validate`. Valid → apply the context. Invalid, expired or stale → an HTML GET re-enters with a fresh context for the logged-in author (when still authorized for the section) and applies it; otherwise 403. APIs return 403. It never falls back.
  2. **No token, no real user, admin author, section known:** `establish` and apply. A browser that the removed admin entry left logged in as a section's shared hidden instructor counts as having no real user, so it is never kept as that shared user. There is no redirect: the rule is re-derived on every request, and LiveViews patch `preview_ctx` into the URL (so non-LiveView routes such as Manage downloads still answer directly).
  3. **No token, Instructor View route or preview entry link, admin who is not a real instructor of the section:** same as 2. Links from the section's management pages into its delivery ("Preview Course as Student" on Manage, the lesson links of LTI External Tools, the course logo of the instructor dashboard and of a student's report) are preview entry links (`OliWeb.PreviewContext.entry_path/1`, the `preview_entry=true` param), so an admin with a real learner logged in enters their preview from them. The management pages themselves keep the logged-in identities.
  4. **No token, real user present:** unchanged (real learner or instructor tab).
  5. **API request carrying a guid (activity attempt, resource attempt, page lifecycle, superactivity) whose attempt belongs to a preview user, without a valid context for that same user:** reject (403). This enforces "reject missing or invalid preview context rather than using the session's learner identity".
- **`OliWeb.LiveSessionPlugs.SetPreviewContext` (new `on_mount`).**
  - Runs right before `{UserAuth, :ensure_authenticated}` in every delivery live_session, and mounts the current user itself, so an author with a context and no real login is authenticated as the preview user.
  - Gets the token from URL params, falling back to `get_connect_params(socket)["preview_ctx"]`, and applies the same rules.
  - Attaches a `handle_params` hook that `push_patch`es the token back into the URL when it is missing, so refresh keeps the context. Only views that implement `handle_params/3` get the hook (`push_patch` requires it); the others rely on the connect params and rules 2–3.
  - An invalid token re-enters with a fresh context when the author is still authorized, and halts with a redirect to `/unauthorized` otherwise.
- **Entry points:**
  - **Admin section entry and Instructor View:** rules 2 and 3 of the plug.
  - **Template launch:** `TemplatePreview.prepare_launch/2` checks that the template is active and calls `PreviewContext.establish/2`. `ProductsController.preview_launch/2` signs the context, sets the existing template session keys and redirects to `/sections/:slug?preview_ctx=…`. No `log_in_user`.
  - **Template exit:** `preview_exit/2` clears the template session keys and redirects to the return destination without a token, so the context ends. No `log_out_user`.
  - **View switch:** `PreviewViewSwitch.path/4` already keeps unknown query params, so `preview_ctx` survives. A test pins this.
- **Client (small, generic):**
  - `assets/src/phoenix/preview_context.ts` reads the token from `<meta name="preview-context">`, which the delivery and chromeless (full-screen adaptive) root layouts render when `@preview_token` is set, with `location.search` as a fallback. The meta tag wins, so a page re-entered after a reset or an expiry uses its new token even while the URL still holds the old one.
  - The token is added as a header by `makeRequest`, `activity_bridge.ts` and the raw delivery `fetch` calls (discussion, embedded activity, LTI platform).
  - The token is added as a connect param by `LiveSocket`. `UserSocket` already receives it as `token` (`window.userToken`) and only needs `_csrf_token` so the server gets the session.
  - A capture-phase `click`/`submit` listener in `app.ts` adds `preview_ctx` to same-origin `/sections/...` links and forms when the current page has a token.
  - `liveSocket.redirect` and `historyRedirect` are wrapped, so redirects and live navigation pushed by a connected LiveView keep the token too.
  - Navigation the client builds itself goes through `withPreviewContextUrl`: the adaptive player's Restart, finish, deadline and idle dialogs, the basic page `finalize`, the preview view selector and internal course links of the CAPI iframe (`sourceResolver.ts`).
- **Server redirects:** while a context is applied, a `before_send` hook adds the token to any redirect to a relative `/sections/...` path (for example a new learner sent to the welcome page).
- **Server-built URLs** append the token in the context:
  - the adaptive iframe `src` (`lesson_live.ex`),
  - the page lifecycle `redirectTo` and `restartUrl`,
  - the adaptive player's `previousPageURL`, `nextPageURL` and `overviewURL` (controller and LiveView),
  - the view selector's switch path on controller-rendered pages,
  - the legacy superactivity `command_server_url` (as it already does for review mode).
- **Ownership readers fixed to the assign:**
  - `AttemptController` triggers and LLM feedback use `conn.assigns.current_user`.
  - `Dialogue.WindowLive` receives `current_user_id` explicitly from the layouts' `live_render` session, including the full-screen adaptive template (`advanced_delivery.html.eex`).
  - A delivery LTI launch from a preview tab uses the login hint's user when it is the logged-in author's preview user for the section (`LtiController.authorize_redirect/2`), since the browser session never holds the preview user.
  - `AuthorizeSectionPreview` (plug and hook) reads the instructor role from the real login, never from the preview user, whose instructor enrollment does not follow a later loss of the author's admin role (`OliWeb.PreviewContext.real_user/1`).
  - The browser-session caches of the required survey and the onboarding visit record which user completed them, so a preview never skips them for a learner logged in to the same browser.
  - `RedirectByAttemptState` runs after the preview plug and stops falling back to `current_author.id`.
  - The `*_preview` actions in `PageDeliveryController` use `current_user` instead of `current_author || current_user`. The `page_preview` adaptive branch for an admin without a user ("not supported" message) is removed, with its template: an admin always has a preview user there.
- **Downstream effects** (LMS grade passback, certificates and their emails, xAPI, GenAI) are not changed. They follow `current_user` like any learner, exactly as they already do for the shared hidden user, which has no guard either. The audit records them as pre-existing behavior; adding guards is outside the ticket.

### 4.2 State & Data Flow
1. An admin opens `/sections/s/instructor/learn` with no token. The HTTP pipeline runs `fetch_current_author`/`fetch_current_user` and then `PreviewContext` (rule 3), which establishes the context: the admin's preview user gets an instructor enrollment in `s`, and the dead render runs as that user with token `T`.
2. The connected mount gets `T` from the connect params (or re-derives it by rule 3), sets `current_user` to the preview user, and patches the URL to `…/instructor/learn?preview_ctx=T`. `ctx.user` is then the preview user as well.
3. The page embeds `<meta name="preview-context" content=T>`. The activity bridge and `makeRequest` send `x-torus-preview-context: T`. The API plug validates it, so attempts and triggers are owned by the preview user.
4. Navigation: links are rewritten by the click interceptor, live navigation reuses the connect params, and the `handle_params` hook keeps `T` in the URL. A refresh re-reads it from the URL.
5. Switching to Student Preview goes to `/sections/s/learn?preview_ctx=T&return_to=…`, with the same preview user and no change in identity or enrollment.
6. A real learner tab of `s` in the same browser has no `T`, so it runs as the real learner. A preview attempt guid reached from that tab is rejected by rule 5.
7. After a Reset, the old `T` names a superseded user. `validate` returns `:stale_preview_user`: the page redirects to re-entry, which mints a new context with fresh progress, and APIs return 403.

### 4.3 Lifecycle & Ownership
- **Preview user:** owned by `Oli.Accounts.PreviewUsers` (create, reset, enrollment role).
- **Context:** stateless and owned by `Oli.Delivery.PreviewContext`. It exists only as the signed token in the tab's URL and requests. Nothing is stored server-side. Closing the tab ends it.
- **Real login:** owned by `UserAuth`/`AuthorAuth` and never touched by preview code.
- **Template banner and return destination:** the existing template session keys, owned by `ProductsController`. They describe the UI only, not identity.
- **Removed:** `Sections.fetch_hidden_instructor/1`, `Sections.ensure_hidden_instructor/1`, `create_hidden_instructor/1`, `ensure_hidden_user_research_opt_out/1`, `UserAuth.auto_enroll_admin/2`, the `:hidden_instructor` branches in `TemplatePreview` and `ProductsController`, and the hidden-user branches in `RemixSection` and `Remix.init/2`. Admins remix through the existing `{:admin, author, section}` mount path.
- **Kept:** the `users.hidden` column, the existing hidden users and their data, and the instructor workspace panel for legacy hidden sessions, which can still exist until their tokens expire.

### 4.4 Alternatives Considered
- **Server-only resolution (author + section + route type, no client transport).** Much simpler, but an admin whose real learner is enrolled in the same section cannot run Student Preview there, and a learner tab and a preview tab of that section cannot coexist. That fails AC-001, AC-003 and AC-009. Rejected.
- **Session-stored preview sections (`session[:preview_sections]`).** No link changes, but it is browser-wide: previewing a section would flip a learner tab of the same section. Fails AC-009. Rejected.
- **Keep logging in the preview user (token swap, as today).** This is forbidden by the ticket. Rejected.
- **Server-side propagation of the param through every link helper.** Around 150 raw links would need changes and would be easy to regress. The client interceptor, the server-built URLs and the `handle_params` hook cover this with far fewer touch points. The server helpers are still updated wherever a URL is built outside the browser (iframe `src`, redirects, the superactivity server URL).
- **A separate `delivery_user` assign instead of swapping `current_user`.** Most ownership code reads `current_user`, so this would touch dozens of modules. Swapping `current_user` and keeping `real_user` makes the change minimal. AUTH-only readers keep using `current_author` or the session (TechSupport, CollabSpaceConfig, SecureAssessment).

## 5. Interfaces
- `Oli.Delivery.PreviewContext`:
  - `establish(Author.t(), Section.t()) :: {:ok, t()} | {:error, :unauthorized | :provisioning_failed | term()}`
  - `validate(Author.t() | nil, pos_integer(), Section.t() | nil) :: {:ok, t()} | {:error, :unauthorized | :author_mismatch | :stale_preview_user | :provisioning_failed}`. With `section = nil` it validates ownership only; the web layer always passes a section (see `OliWeb.PreviewContext.validate/3`).
  - `authorize(Author.t(), Section.t()) :: :ok | {:error, :unauthorized}`
  - `%PreviewContext{author: Author.t(), preview_user: User.t(), section: Section.t() | nil}`
- `Oli.Accounts.PreviewUsers` is unchanged. `validate/3` loads the user by id and classifies it as current, superseded (`:stale_preview_user`) or not owned (`:author_mismatch`).
- `OliWeb.PreviewContext`:
  - `sign(PreviewContext.t()) :: String.t()`
  - `verify(String.t()) :: {:ok, %{author_id, preview_user_id, section_id}} | {:error, :invalid | :expired}`
  - `validate(token, Author.t() | nil, Section.t() | nil) :: {:ok, PreviewContext.t()} | {:error, atom()}`: validates against the request's section or, when the request names none, against the token's section
  - `real_user(assigns) :: User.t() | nil`: the browser's login, whether or not a context is applied
  - `apply_to_conn/2`, `apply_to_socket/2`
  - `token_from_conn/1`: header `x-torus-preview-context`, then query `preview_ctx`
  - `token_from_socket/2`: params, then connect params
- `OliWeb.Plugs.PreviewContext`: added to `:delivery_protected` in place of `auto_enroll_admin`, to the student shell scope before `:require_authenticated_user_or_guest`, before `:redirect_by_attempt_state` in the lesson scope, and to the section-less delivery API and superactivity scopes.
- `OliWeb.LiveSessionPlugs.SetPreviewContext`: added right before `{UserAuth, :ensure_authenticated}` in `:delivery`, `:delivery_preview` and `:instructor_preview_lesson` (both as `{SetPreviewContext, :instructor_view}`), `:delivery_prologue`, `:delivery_lesson`, `:delivery_lesson_review`, `:load_section`, and in the Manage sessions that `auto_enroll_admin` also covered (`:instructor_dashboard`, `:schedule_gating`, `:manage_section`, `:enrolled_students`), so an admin there keeps one identity between the dead render and the connected mount.
- `OliWeb.UserSocket.connect/3` accepts a preview context token in the existing `token` param (the `user_token` that `SetToken` emits in a preview) and resolves `socket.assigns.user` to the validated preview user. It verifies the author through the socket's `connect_info` session, which the endpoint now passes and the client fills by sending `_csrf_token`. It does not create a user session token.
- `OliWeb.Plugs.PreviewAttemptOwner` (rule 5) takes the params that hold activity or resource attempt guids and calls `Oli.Delivery.PreviewContext.preview_attempt_owner_ids/2`. It is plugged in `Api.AttemptController`, `Api.ResourceAttemptStateController`, `Api.PageLifecycleController` and, for `context` and `process`, `LegacySuperactivityController`.
- `TemplatePreview.prepare_launch/2` (section, author) returns `{:ok, %Oli.Delivery.PreviewContext{}}` or `{:error, :section_unavailable | :unauthorized | :provisioning_failed}`. The real user argument and the `launch_identity` and `hidden_instructor_outcome` keys are removed; the web layer signs the token.
- Client: `getPreviewContext(): string | null`, `withPreviewContextHeader(headers)`, `withPreviewContextUrl(url)`, `keepPreviewContextInNavigation()`, `keepPreviewContextInLiveRedirects(liveSocket)` and `previewContextParams()`, all in `assets/src/phoenix/preview_context.ts`.

## 6. Data Model & Storage
- No schema change and no migration. The design reuses the `users.is_preview`, `preview_owner_author_id` and `preview_superseded_at` columns and the enrollments from MER-6276.
- No server-side context storage. The token is signed, not encrypted, and contains only ids.

## 7. Consistency & Transactions
- `establish` relies on `PreviewUsers` transactions: a per-author row lock plus the partial unique index, which give idempotent resolve and enroll under concurrent entry (AC-008).
- `validate` is read-only, except for the idempotent `enroll_preview_user/3` when a section is reached by navigation without an enrollment.
- A reset racing with an in-flight request: the request either validates against the old current user (allowed until the commit) or gets `:stale_preview_user`. Writes never land on the superseded user once the reset commits, because every request revalidates.

## 8. Caching Strategy
- N/A. No caching of the validation. Every request reads the preview user row and the authorization data, which are indexed lookups. If profiling shows a cost, the per-request result can be memoized in assigns. There is no cross-request cache, so a reset takes effect immediately.

## 9. Performance & Scalability Posture
- Per preview request: one token verification (CPU only), one indexed `users` lookup (`id`, owner, superseded), an authorization check (for an admin, the author row is already loaded; for a blueprint, `is_author_of_blueprint?`) and an enrollment existence check. A request that names no section adds one `sections` lookup by primary key. Non-preview requests pay only a missing-header/param check.
- No new N+1 queries, because the check runs once per request or mount, not per item.

## 10. Failure Modes & Resilience
- **Invalid, expired or forged token:** HTML GET redirects to re-entry or shows the existing unauthorized redirect; APIs and LiveView events return 403 or halt. Never a fallback.
- **Stale preview user after a reset:** same as above. Re-entry mints a context for the new user (AC-012).
- **Provisioning failure:** an error flash with the current redirect (template: `/authoring/products/:slug`; section: the existing unauthorized path). No shared, learner or foreign user (AC-016).
- **Revoked access:** `authorize` fails on the next request (AC-015). Requests that name a section are checked against it. Requests that name none (page lifecycle, the `state` API, xAPI, activity report, blob, legacy superactivity and the user socket) are checked against the section the token was issued for, at the cost of one section lookup by primary key.
- **Revoked access with a LiveView already open:** the LiveView rechecks the context on its next mount, which includes every reconnect and live navigation. Events within an open LiveView are not rechecked; every HTTP and API request is.
- **Token lost on some link the interceptor misses:** with no real user, rule 2 re-establishes the same user, so nothing breaks. With a real learner present, the page renders as the learner, and any attempt guid of the preview user is rejected by rule 5. Tests cover the main navigation surfaces. Such a tab shows no Student Preview header: an admin gets it only with a preview context (`PreviewViewSwitch.preview_view/1`), so the header never labels the learner's own page as a preview.
- **Routes that never start a preview** (student dashboard, instructor dashboard preview): a token is checked against the section in the path, and an invalid one is rejected instead of re-entering.
- **Leftover token without an author login:** a URL that still carries `preview_ctx` (history, a copied link) gives a 403 instead of the learner's page. This fails closed on purpose: the request never falls back to another user.
- **Legacy sessions still holding a hidden-user token:** the hidden user is never treated as a real login in a section (rule 2), so an admin entering any delivery route gets their own preview user. Outside delivery the session keeps working until it expires.

## 11. Observability
- `Logger.info` for context rejections, with the reason atom and ids only (author id, section id): no tokens, no PII.
- No new telemetry or AppSignal changes. Failures surface as 403s and redirects in the existing request metrics.

## 12. Security & Privacy
- **Token reuse:** the token is bound to its author, and every request revalidates that author against the authenticated author session. A leaked URL is useless without that author's login.
- **Stale context:** the token names the preview user and is checked against the current user (not superseded), which defeats replay after a reset.
- **Authorization:** the real author is authorized for the section on every request. A generated enrollment alone never grants access.
- **No login for preview users:** no `log_in_user`, no `generate_user_session_token`, no `:user_token`/`:current_user_id` writes. The real author and learner sessions are untouched (AC-011).
- **Rejection instead of fallback:** attempt-guid endpoints reject preview-owned attempts unless the request carries the matching validated context (AC-018).
- **Privacy:** preview users keep `research_opt_out: true`. Downstream effects (grade passback, certificates, xAPI, GenAI) behave as they do today for the shared hidden user; no new guards.
- **CSRF:** the token header adds no CSRF surface. It is only honored together with the author session cookie, and the API pipeline keeps its current posture.
- The full classified audit is in `session-identity-audit.md` (AC-019) and goes into the PR description.

## 13. Testing Strategy
- **Domain** (`test/oli/delivery/preview_context_test.exs`):
  - `establish`/`validate` for admins, regular authors and blueprint authors;
  - stale user after a reset; author mismatch; revoked access;
  - provisioning failure with no fallback;
  - concurrent `establish` (no duplicates);
  - promotion to admin gives an instructor enrollment.
- **Transport** (`test/oli_web/preview_context_test.exs`, plug tests):
  - token round trip, expiry, tampering;
  - header vs query precedence;
  - rules 1–5, each with and without a real learner logged in.
- **Controllers:**
  - template launch and exit for an admin and a regular author, with and without a real learner: no session token written, real login kept, return destination kept;
  - `page_preview` adaptive entry for an admin with no learner renders through the preview user;
  - the products controller no longer logs in or out.
- **LiveView:**
  - Instructor View and Student Preview mount, reconnect (connect params) and the `handle_params` URL keep;
  - two sections;
  - learner tab vs preview tab of the same section (separate conns over the same session);
  - invalid token halts.
- **APIs:**
  - `AttemptController` submit, evaluate, trigger and LLM-feedback paths attribute to the preview user, and real learner records stay unchanged;
  - superactivity and page lifecycle with a preview attempt guid and no or invalid context → 403;
  - global and section extrinsic state.
- **Removal:**
  - updated `template_preview_test`, `hidden_instructor_test` (replaced), remix tests, `legacy_superactivity_controller_test`;
  - `Oli.Scenarios.SectionOps` acts as the scenario's current author, passed in by `ManipulateHandler` (scenarios have no guaranteed instructor, and none sets `secure_delivery`, the only setting that needs an admin);
  - a grep check in review: no references to the removed functions.
- **Client** (Jest): `preview_context.ts` header merge (keeps caller headers) and link/form rewriting limited to same-origin `/sections/` URLs.
- **Manual:** the PRD QA plan, including two tabs in one browser.

## 14. Backwards Compatibility
- Existing hidden users, their enrollments and progress remain. Browsers holding a hidden-user token keep it until it expires, behaving as a plain hidden instructor. The new code never selects or creates hidden users.
- Old URLs without `preview_ctx` still work: admins without a learner get a context minted automatically, and learners are unaffected.
- `TemplatePreview.prepare_launch` changes its arity and return value; its callers (`ProductsController` and the two product details LiveViews) are updated in the same change.
- MER-6241 extends `PreviewContext.authorize/2` and the entry points with no transport changes.

## 15. Risks & Mitigations
- **Missed identity reader** (ownership leaks to the real learner): the audit table, rule 5 at the attempt layer, and regression tests with a real learner logged in on every audited path.
- **The client interceptor misses a navigation path** (form, `push_navigate`, iframe): connect-params fallback, the `handle_params` URL keep, server-built URLs carry the token, and a test sweep over the main navigation surfaces.
- **Token in URLs leaks through history or referer:** it is useless without the author's session, invalidated by a reset, and expires in 24 h.
- **Swapping `current_user` changes something that should stay the real actor** (account menu, tech support): `real_user` stays available; the AUTH readers in the audit are pinned; the account menu showing "Preview User" while in preview is accepted.
- **Large diff in one PR:** the plan phases it (domain → transport → entry points → API/downstream → client → removal), with a review gate per phase.

## 16. Open Questions & Follow-ups
- Product: should learner-role preview users be hidden from rosters and analytics? Parked; ask Jess or Eli.
- Decided (Jess, 2026-12-15): GenAI dialogue and triggers stay available in previews, following the section configuration, so Student Preview shows what a learner sees. Pinned by the lesson LiveView test "AI assistant in an admin preview".
- Coordination: the MER-6241 interface (`PreviewContext.authorize/2` clause for project preview sections) and any overlap with MER-6235/6236 (pending reply from Gastón).
- Follow-up (out of scope): cleaning up the legacy hidden users and the instructor workspace hidden-session panel once old sessions have expired.

## 17. References
- `docs/exec-plans/current/features/author-preview-user-delivery/prd.md`, `requirements.yml`, `session-identity-audit.md`
- `docs/exec-plans/current/features/author-preview-user/plan.md` (MER-6276 backend contract)
- `lib/oli/accounts/preview_users.ex`, `lib/oli_web/user_auth.ex`, `lib/oli/delivery/template_preview.ex`, `lib/oli_web/controllers/products_controller.ex`, `lib/oli_web/delivery/instructor/preview_view_switch.ex`, `lib/oli_web/router.ex`
- `assets/src/data/persistence/common.ts`, `assets/src/phoenix/activity_bridge.ts`, `assets/src/phoenix/app.ts`
- Jira MER-6225, MER-6241, MER-6276
