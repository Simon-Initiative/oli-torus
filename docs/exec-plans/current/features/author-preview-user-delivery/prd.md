# Author-linked preview users in delivery - Product Requirements Document

## 1. Overview
Admin section preview (Instructor View and Student Preview) and author/admin template (product) preview stop using a shared, logged-in hidden instructor. Each preview runs as the requesting author's own preview user from `Oli.Accounts.PreviewUsers` (MER-6276), passed to delivery in a validated per-request preview context. The preview user is never logged in, and the real author and learner logins stay as they are. Once no caller remains, the shared hidden-instructor helpers are removed.

Ticket: [MER-6225](https://eliterate.atlassian.net/browse/MER-6225) (Story, epic MER-6158). It is worked as one ticket with no split.

## 2. Background & Problem Statement
Today an admin without a real learner login gets a per-section shared hidden instructor (`Sections.fetch_hidden_instructor/1`). `UserAuth.auto_enroll_admin/2` creates it and writes its session token into the browser session. Template preview either logs the same kind of user in (`ProductsController.preview_launch/2`) or enrolls the logged-in real learner as a student (`TemplatePreview.resolve_launch_identity/2`). As a result:

- All admins previewing a section share one user, so their attempts and progress mix.
- Template preview can write a real learner's enrollment and progress.
- Preview replaces the browser's real login, so entering and leaving preview changes who is authenticated.
- The admin-without-learner adaptive Instructor View shows "not supported" instead of the page.

MER-6276 already provides an author-linked preview user (resolver, reset, enrollment-role rule, `is_preview` ownership markers), but nothing in delivery uses it yet.

## 3. Goals & Non-Goals
### Goals
- Every admin section preview and template preview runs as the requesting author's current preview user: instructor enrollment for admins, learner enrollment for regular authors.
- The real actor keeps authenticating and authorizing every request, while delivery ownership (enrollment, attempts, progress, grading and activity effects) belongs to the validated preview user.
- The preview context survives navigation, refresh, LiveView reconnect and activity requests, independently per tab, without a browser-wide identity switch.
- The mechanism can be reused by Full Course Preview (MER-6241, MER-6217) without project-specific code in this ticket.
- The shared hidden-instructor helpers and every caller of them are removed.

### Non-Goals
- Full Course Preview launch and its project-specific paths (MER-6241).
- The Reset Preview User button (MER-6277); only the backend reset behavior is consumed.
- Deleting, cleaning up or migrating existing shared hidden users or their progress.
- Changing ordinary instructor or learner delivery, author page previews or question previews.
- Hiding learner-role preview users from rosters and analytics outside the section overview instructor list (see Open Questions).

## 4. Users & Use Cases
- Admin (system, account or content admin): opens a course section from admin tooling, switches between Instructor View and Student Preview, navigates lessons (including adaptive pages) and submits activities without touching other admins' data or their own learner account.
- Regular author of a template: launches the template preview, works through pages and activities as a learner, and exits back to the template.
- Admin previewing a template: does the same with an instructor enrollment.
- Author with a real learner account: keeps a learner tab and a preview tab open in the same browser without either one changing the other's identity or progress.
- Ordinary instructor: uses Instructor View with their own logged-in identity, unchanged.

## 5. UX / UI Requirements
- No new screens or controls. Entry, the view selector (MER-6224), navigation and exit look as they do today.
- Template exit returns to the template's existing return destination.
- A provisioning or authorization failure shows the existing error flash or redirect pattern, never a silent identity fallback.
- The adaptive Instructor View for an admin without a learner login renders the page through the preview user instead of the "not supported" message.

## 6. Functional Requirements
Requirements are found in requirements.yml

## 7. Acceptance Criteria (Testable)
Requirements are found in requirements.yml

## 8. Non-Functional Requirements
- Security: the preview user id is never trusted from the client. Every request revalidates that the real author owns the current preview user and can access the section or template. Accepted exception: APIs with no section in the request (page lifecycle, state API, user socket) check ownership only, so an author whose access is revoked keeps writing to their own preview user until the token expires (24 h). A generated enrollment alone is never authorization. No session token is generated for a preview user.
- Privacy: preview activity never writes to a real learner's records. Preview users keep `research_opt_out: true`.
- Reliability: provisioning is idempotent and safe under concurrent entry, relying on MER-6276's per-author lock and partial unique index. Failures return errors with no fallback identity.
- Performance: resolving and validating the preview context adds at most a small, bounded number of indexed queries per request, with no N+1 queries on navigation or activity APIs.
- Accessibility: unchanged, since there is no new UI.

## 9. Data, Interfaces & Dependencies
- Consumes `Oli.Accounts.PreviewUsers` from MER-6276: `resolve_preview_user/1`, `preview_enrollment_role/1`, `enroll_preview_user/3` (with an audit context since MER-6066; reset is `Oli.Accounts.Audited.reset_preview_user/2`), and the `users.is_preview`, `preview_owner_author_id` and `preview_superseded_at` fields. No schema changes are expected.
- Entry points to replace:
  - `OliWeb.UserAuth.auto_enroll_admin/2` (the `:delivery_protected` pipeline)
  - `Oli.Delivery.TemplatePreview.prepare_launch/3` and `resolve_launch_identity/2`
  - `OliWeb.ProductsController.preview_launch/2` and `preview_exit/2`
  - the adaptive branch of `OliWeb.PageDeliveryController.page_preview/2`
- Identity readers to audit:
  - LiveView `on_mount` hooks (`UserAuth :mount_current_user`, `RequireEnrollment`, `AuthorizeSectionPreview`)
  - `OliWeb.Common.SessionContext`
  - `OliWeb.Api.AttemptController` (session `:current_user_id` reads)
  - legacy superactivity and adaptive activity endpoints
  - downstream progress, grading, xAPI/event and trigger code
- Current consumers of the `hidden` flag that act on the shared preview user: `Oli.Delivery.Remix.init/2`, `OliWeb.Delivery.RemixSection`, `OliWeb.Workspaces.Instructor.IndexLive`, `OliWeb.Sections.OverviewView` instructor list, `ProductsController.preview_exit/2`.
- Code to remove: `Sections.fetch_hidden_instructor/1`, `Sections.ensure_hidden_instructor/1` and their creation/token helpers. Callers to update: `Oli.Scenarios.SectionOps` and tests (template preview, hidden instructor, remix, legacy superactivity controller).
- Downstream: MER-6241 (Full Course Preview) reuses the preview context, and MER-6218 is blocked by this ticket.

## 10. Repository & Platform Considerations
- Domain rules (resolving, authorizing and enrolling) live in `lib/oli/` contexts. Transport (plugs, `on_mount`, request context) lives in `lib/oli_web/`.
- The same identity handling must cover HTTP pipelines and LiveView mount/reconnect, because LiveView does not run the HTTP plugs.
- Tests use ExUnit with factories or explicit fixtures. Scenario tests (`Oli.Scenarios`) must supply explicit actors: `SectionOps` acts as the scenario's author. The ExUnit output stays clean.
- Code review applies `.review/elixir.md`, `.review/security.md` and `.review/performance.md`, and `.review/ui.md` only if templates change.
- Issue tracking: Jira MER-6225. The PR description must include the session-identity audit table.

## 11. Feature Flagging, Rollout & Migration
No feature flags present in this work item

There is no data migration. Existing shared hidden users stay in place, and in-flight sessions holding a shared-user token keep working until they expire.

## 12. Telemetry & Success Metrics
N/A

## 13. Risks & Mitigations
- Identity propagation through LiveView reconnect and activity APIs is the main uncertainty: design and spike it first, in the FDD, before migrating entry points.
- A missed session-derived identity read could attribute preview activity to a real learner: exhaustive audit table, plus regression tests with a real learner logged in on every audited path.
- A preview context that is forged or replayed after a reset could grant access: revalidate the owner, current/superseded status and section access on every request; never accept a raw user id.
- Removing the hidden-instructor helpers could break scenario and remix flows: replace callers first, then delete, and keep the general `hidden` flag.
- Rework for MER-6241 if the context is section-specific: keep the context generic (author, preview user, section) and agree the interface with Gastón before the FDD is finalized.

## 14. Open Questions & Assumptions
### Open Questions
- Do learner-role preview users have to be hidden from learner rosters and analytics? In this ticket they are only enrolled in template (blueprint) sections, but MER-6276's QA notes leave this open. Confirm whether it belongs here or in a follow-up.
- Does MER-6217/6235 change the same identity entry points, and what interface does MER-6241 need from the preview context? (Pending answer from Gastón.)

### Assumptions
- Preview context is per browser tab: a tab that entered a preview (admin section entry, including the links from the section's management pages such as "Preview Course as Student", Instructor View, Student Preview switch, template launch) uses the preview user on every request, even when the same browser has a real learner logged in who is enrolled in the same section. A tab without a preview context keeps the real learner's identity. (Decided 2026-12-10, following the ticket literally.)
- Admins without a real learner login who open ordinary section delivery routes keep being served as a preview, now with their own preview user instead of the shared one.
- MER-6276's API stays stable. MER-6277 only adds the account-settings button on top of `reset_preview_user/1`.
- Existing sessions that still carry a shared hidden-user token are not forcibly logged out.

## 15. QA Plan
- Automated validation:
  - Context tests for the preview-context resolver and validator: owner, superseded user, section access, forged ids.
  - Controller and LiveView tests for admin section preview, template preview launch and exit, view switching and the adaptive page entry, each with and without a real learner logged in.
  - Activity API tests (`AttemptController`, legacy superactivity, adaptive) showing attempts, progress and triggers land on the preview user and section, with real learner records unchanged.
  - Concurrency and idempotency tests for repeated entry, plus reset tests (replacement user, superseded context rejected).
  - Removal check: no references to the deleted helpers. Updated scenario, remix and template tests use explicit fixtures.
- Manual validation:
  - Admin in a section that already has a shared hidden instructor: enter, switch views, navigate, submit an activity, refresh, then check the progress owner.
  - Same browser with a real learner tab and a preview tab of the same section, and with two preview tabs of different sections.
  - Regular author and admin template preview, launch and exit, checking that the real logins are intact.
  - Reset Preview User, then re-enter and check fresh progress.

## 16. Definition of Done
- [x] PRD sections complete
- [x] requirements.yml captured and valid
- [x] validation passes
