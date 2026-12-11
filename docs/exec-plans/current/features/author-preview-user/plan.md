# Implementation plan: MER-6276 author preview-user backend and MER-6277 settings action

## Scope

- [MER-6276](https://eliterate.atlassian.net/browse/MER-6276): resolver, reset, ownership markers and enrollment-role rule.
- [MER-6220](https://eliterate.atlassian.net/browse/MER-6220): parent story; AC2–AC9 and its Technical Guidance apply at the context level.
- [MER-6221](https://eliterate.atlassian.net/browse/MER-6221) (closed, absorbed): durable classification of current and superseded preview users.

Out of scope for MER-6276: the account settings Reset button (AC1, [MER-6277](https://eliterate.atlassian.net/browse/MER-6277), see the section at the end). Out of scope overall: preview launch and delivery integration ([MER-6225](https://eliterate.atlassian.net/browse/MER-6225), [MER-6241](https://eliterate.atlassian.net/browse/MER-6241)); removal of the legacy section hidden instructor; cleanup, deletion or retention of preview users (AC9).

## Data model

Only `users` changes; `authors` is not modified. `users.author_id` (real learner/SSO link) and `users.hidden` (legacy section hidden instructor) are not used for preview users.

| Column | Type | Purpose |
|---|---|---|
| `is_preview` | boolean, not null, default false | Marks every generated preview user, current or superseded; kept if the owner is deleted. |
| `preview_owner_author_id` | FK `authors`, `on_delete: :nilify_all`, null | Owning author. |
| `preview_superseded_at` | utc_datetime, null | `nil` marks the author's current preview user; set when a reset replaces it. |

Constraints:

- Partial unique index `users_current_preview_user_per_author_index` on `preview_owner_author_id` where `preview_owner_author_id IS NOT NULL AND preview_superseded_at IS NULL`: at most one current preview user per author.
- Partial index on `preview_owner_author_id` where it is not null.
- Check `preview_owner_requires_is_preview`: `preview_owner_author_id IS NULL OR is_preview`.
- Check `preview_user_without_author_link`: `NOT is_preview OR author_id IS NULL`.

Rollout uses two migrations so `users` is never locked for a table scan: the first adds the columns and the FK/check constraints as `NOT VALID`; the second, outside a transaction, builds the partial indexes `CONCURRENTLY` and validates the constraints.

Classification by direct query:

| Kind | Condition |
|---|---|
| Real user | `NOT is_preview AND NOT hidden` |
| Legacy section hidden instructor | `hidden AND NOT is_preview` |
| Current preview user of author X | `is_preview AND preview_owner_author_id = X AND preview_superseded_at IS NULL` |
| Superseded preview user | `is_preview AND preview_superseded_at IS NOT NULL` |
| Preview user of a deleted author | `is_preview AND preview_owner_author_id IS NULL` |

## Design decisions

- **Ownership on `users` only.** The owner and current/superseded state live on the preview user row, which avoids a circular or redundant FK on `authors` and keeps superseded users classifiable after resets and author deletion.
- **Per-author serialization.** Resolve, reset and enroll lock the author row with `FOR NO KEY UPDATE`, so concurrent operations for the same author run one at a time without blocking inserts that reference the author. The partial unique index is the database backstop.
- **API takes the author, not IDs.** All functions accept an `%Author{}` so callers resolve for the authenticated author. Callers authorize project/section access themselves.
- **No fallback.** Failures return `{:error, reason}` (for example `:author_not_found`); there is never a fallback to a real learner or the hidden instructor.
- **Generated user attributes (D3).** Name "Preview User" (given "Preview", family "User"), random UUID `sub`, no email, `research_opt_out: true`, verified email/age flags, `hidden: false`, and `independent_learner: true` (same as the hidden instructor, which delivery already handles). No session token is created.
- **Never loginable or linkable (D4).** Password login (`get_independent_user_by_email_and_password/2`) excludes preview users, so they stay non-loginable even if an admin sets an email and password. `link_user_author_account/2`, the single writer used by account linking and SSO, returns `{:error, :preview_user}`, and a check constraint forbids `author_id` on preview users.
- **Enrollment role (D1).** Admins (`Accounts.is_admin?/1`: system, account or content admin) get instructor enrollments; regular authors get learner. The role comes from the stored author row, not the caller's struct.
- **Existing enrollments are kept (D2).** `enroll_preview_user/2` only creates missing enrollments and reactivates inactive ones, never replacing roles. A demoted admin keeps existing instructor enrollments; new sections, and a reset, follow the current role. Consumers must base instructor-level access on the author's current role.
- **Promotion upgrade.** When `admin_update_author/3` changes an author from a non-admin to an admin role, the current preview user's enrollments become instructor in the same transaction. Superseded users are untouched and no preview user is created on promotion.

## Implementation

- [x] Migrations and `User` schema fields with brief purpose comments; the new fields are not cast by any public, registration, LTI or SSO changeset.
- [x] `Oli.Accounts.PreviewUsers.resolve_preview_user/1`: returns the current preview user or creates it on first use.
- [x] `reset_preview_user/1`: supersedes the current preview user and creates a new one in one transaction; on failure the previous user stays current. Superseded users keep enrollments, attempts and progress.
- [x] `preview_enrollment_role/1` and `enroll_preview_user/2`.
- [x] `upgrade_on_admin_promotion/2`, called from `Accounts.admin_update_author/3`.
- [x] Guards in `link_user_author_account/2` and password login.
- [x] Consumer contract in the `Oli.Accounts.PreviewUsers` moduledoc.

## Verification

- `test/oli/accounts/preview_users_test.exs`: resolver, reset (including a forced insert failure), role rule, promotion and demotion, linking, login and database constraints.
- `test/oli/accounts/preview_users_concurrency_test.exs`: real connections (`Sandbox.unboxed_run/2`) check that concurrent first use and mixed resolve/reset leave exactly one current preview user.
- Existing suites for accounts, hidden instructor, template preview, products preview launch, remix, account linking, user/author auth and Cognito SSO pass unchanged.
- Migrations verified with migrate, rollback and migrate.
- Full `mix test`: the only failures are in unrelated modules that assert global row counts ("returns all X") and pass in isolation, so they come from rows left by other tests in the shared run.
- Independent security, performance and Elixir reviews ran on the complete deliverable; their findings are resolved or listed under Known limitations.

## Requirements coverage

Tests are in `preview_users_test.exs` (PU) and `preview_users_concurrency_test.exs` (PUC).

| Requirement | Coverage |
|---|---|
| AC2 reset creates a fresh marked, owned user returned by later resolves | PU reset: "replaces the current preview user with a new one", "creates a preview user when the author has none" |
| AC3 identity changes, progress kept, no section changes, other authors unaffected | PU "keeps the superseded user's enrollments and progress", "does not affect other authors' preview users" |
| AC4 classification by direct query | PU "leaves every preview user classifiable after repeated resets"; database constraint tests, including owner deletion |
| AC5 real author and learner linkage untouched | PU "does not use or modify the author's linked learner account", "real users can still be linked" |
| AC6 concurrency, reuse, failed reset keeps prior | PUC; PU "reuses the current preview user", "keeps the previous preview user current when creating the new one fails" |
| AC7 no forged IDs, no fallback, consumer authorizes | API accepts only `%Author{}`; PU "returns an error without falling back…"; authorization contract in the moduledoc |
| AC8 no learner/SSO linking; legacy previews unaffected | PU linking and login tests; existing hidden-instructor, template preview, account linking and SSO suites pass |
| AC9 no cleanup or deletion | No cleanup code; superseded users stay marked |
| Role rule and promotion guidance | PU `preview_enrollment_role/1`, `enroll_preview_user/2` and "promotion to admin" |
| AC1 (settings UI) | MER-6277: `test/oli_web/live/author_settings_live_test.exs` "reset preview user" |

## Known limitations and follow-ups

- Consumers (MER-6225, MER-6241) must exclude `is_preview` users from rosters, analytics and instructor listings (for example the `!u.hidden` instructor filter in `OliWeb.Sections.OverviewView`), and special-case `is_preview` in the enrollment gates that reject independent learners in LTI sections.
- Only `admin_update_author/3` triggers the promotion upgrade; other writers of `system_role_id` do not. The account settings path that can change it is tracked as a security bug in [TRIAGE-2657](https://eliterate.atlassian.net/browse/TRIAGE-2657).
- Preview user creation and reset emit no audit events.
- `resolve_preview_user/1` always takes the author lock; a lock-free read path can be added if consumers call it on hot paths.
- `Oli.Accounts` and `Oli.Accounts.PreviewUsers` call each other at runtime (`Accounts.is_admin?/1`), to keep a single definition of admin.

## MER-6277: Reset Preview User in account settings

Design (no Figma; built from existing Torus components and confirmed with the team before implementation):

- A "Preview User" `Group` at the end of Author Account Settings (`lib/oli_web/live/author_settings_live.ex`), after Preferences, because it is an infrequent action. It explains that a reset starts the next preview with no progress and keeps earlier progress.
- The "Reset Preview User" primary button (same style as Save and Change Password) opens a confirmation `Modal.modal` (same pattern as Regenerate Bearer Token). Confirming pushes `reset_preview_user` and closes the modal.
- The event takes no parameters and always resets `current_author`, so client-sent IDs are ignored.
- Feedback is shown below the button in its own `role="status"` / `aria-live="polite"` region, so it never replaces page notices such as the email change confirmation: success "Preview user reset. Your next preview will use a new preview user."; failure "Couldn't reset your preview user. Please try again." Opening the modal clears it so a repeated result is announced again, and failures are logged with the reason.
- Accessibility: native buttons with visible text and focus rings; the button references the explanation with `aria-describedby`; the modal is a labelled and described `role="dialog"` with focus trapped inside, Escape to close, and focus returned to the button (`JS.push_focus/0` before `show_modal`).

Implementation:

- [x] Preview User section, confirmation modal and `reset_preview_user` event.
- [x] LiveView tests: rendering and accessibility attributes, reset through the confirm button, client-sent IDs ignored, failure message and log, success replacing an earlier error.

Verification:

- `mix test test/oli_web/live/author_settings_live_test.exs test/oli/accounts/preview_users_test.exs`: all pass; `mix compile --warnings-as-errors` clean.
- Manual check in the dev server with Playwright: keyboard Tab reaches the button with a visible focus ring, Enter opens the modal, Escape closes it and returns focus to the button, confirming shows the success message below the button while the email change notice stays visible, and reopening the modal clears it. Dark and light mode contrast was measured from computed colors: every text is at least 4.5:1 and every focus ring and icon at least 3:1, except the shared primary button text in light mode (4.45:1, unchanged across Torus).
- Independent security, performance, Elixir and UI reviews: no blocking findings; the low-severity ones (flash re-announcement and stale error, confirm button style, failure logging, confirm-button test) are fixed. Not addressed: rate limiting and audit events for resets (see Known limitations).
