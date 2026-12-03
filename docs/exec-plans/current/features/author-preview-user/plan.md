# Implementation plan: MER-6276 author preview-user backend

## Scope

Authoritative inputs:

- [MER-6276](https://eliterate.atlassian.net/browse/MER-6276): resolver, reset, ownership markers and enrollment-role rule (backend part of MER-6220).
- [MER-6220](https://eliterate.atlassian.net/browse/MER-6220): parent story; AC2–AC9, Technical Guidance and Suggested QA Steps apply at the context level.
- [MER-6221](https://eliterate.atlassian.net/browse/MER-6221) (closed, absorbed): durable classification of current and superseded preview users.

Out of scope: account settings Reset button (AC1, [MER-6277](https://eliterate.atlassian.net/browse/MER-6277)); preview launch/delivery integration ([MER-6225](https://eliterate.atlassian.net/browse/MER-6225), [MER-6241](https://eliterate.atlassian.net/browse/MER-6241)); removal of the legacy hidden instructor; cleanup, deletion or retention of preview users (AC9).

Deliverable base for review: `master`.

### Data model

Only `users` changes; `authors` is not modified. `users.author_id` (learner/SSO link) and `users.hidden` (legacy shared hidden instructor) are not used for preview users.

| Column | Type | Purpose |
|---|---|---|
| `is_preview` | boolean, not null, default false | Marks every generated author preview user, current or superseded; survives owner deletion. |
| `preview_owner_author_id` | FK `authors`, `on_delete: :nilify_all`, null | Owning author. |
| `preview_superseded_at` | utc_datetime, null | `nil` = the author's current preview user; set when a reset replaces it. |

Constraints:

- Partial unique index on `preview_owner_author_id` where `preview_owner_author_id IS NOT NULL AND preview_superseded_at IS NULL` (at most one current preview user per author).
- Check constraint `preview_owner_author_id IS NULL OR is_preview`.
- Check constraint `NOT is_preview OR author_id IS NULL` (preview users are never linked through `author_id`).
- Rollout in two migrations: columns plus `NOT VALID` FK/check constraints, then partial indexes built `CONCURRENTLY` and constraints validated outside a transaction, so `users` is not locked for a table scan.

Classification by direct query:

| Kind | Condition |
|---|---|
| Real user | `NOT is_preview AND NOT hidden` |
| Legacy shared hidden instructor | `hidden AND NOT is_preview` |
| Current preview user of author X | `is_preview AND preview_owner_author_id = X AND preview_superseded_at IS NULL` |
| Superseded preview user | `is_preview AND preview_superseded_at IS NOT NULL` |
| Preview user of a deleted author | `is_preview AND preview_owner_author_id IS NULL` |

Schema comments must explain each field's purpose briefly and neutrally (what it is for, not how it was chosen).

### Open decisions

Present each to the user when its phase starts; record the outcome under Final completion.

- **D1 (phase 4):** Which roles count as "admin" for the enrollment-role rule and promotion upgrade. Default: `Accounts.is_admin?/1` (system, account and content admin). **Resolved:** `Accounts.is_admin?/1` (all three admin roles).
- **D2 (phase 4):** Demotion from admin to a regular author. Default: no change to existing preview-user enrollments; new enrollments follow the current role. **Resolved:** existing enrollments are kept; `enroll_preview_user/2` only creates missing enrollments (never replaces roles), so new sections follow the current role and a reset after demotion yields a learner preview user.
- **D3 (phase 2):** Generated preview-user attributes (display name, given/family name, email, research opt-out, `independent_learner`). Default: mirror the hidden-instructor synthetic user with a "Preview" display name, no email, research opt-out on, `hidden: false`. **Resolved:** name "Preview User" (given "Preview", family "User"), random UUID `sub`, no email, `research_opt_out: true`, `email_verified`/`age_verified: true` with `email_confirmed_at`, `independent_learner` default (`true`, same as the hidden instructor, so delivery treats it the same way), `hidden: false`. Review follow-up: password login (`get_independent_user_by_email_and_password/2`) excludes preview users, so they cannot become loginable even if an admin sets an email and password.
- **D4 (phase 5):** How `link_user_author_account/2` and SSO/learner linking flows reject preview users (error tuple vs. no-op) and which entry points need the guard. **Resolved:** single guard in `Accounts.link_user_author_account/2` returning `{:error, :preview_user}`; it is the only writer used by all three linking paths (author login after link request, `LinkAccountLive`, SSO setup), which already handle `{:error, _}`.

## Phase 1: Schema and migration

- [x] Generate the migration with `mix ecto.gen.migration add_author_preview_user_fields`; explicit `up/0` and `down/0` (columns, partial unique index, owner index, check constraint; reverse order on down).
- [x] Add `is_preview`, `belongs_to :preview_owner` (`foreign_key: :preview_owner_author_id`) and `preview_superseded_at` to `lib/oli/accounts/schemas/user.ex` with brief purpose comments.
- [x] Keep the new fields out of public, registration, LTI and SSO changesets; only the preview-user context sets them.

Verification: `mix ecto.migrate`, `mix ecto.rollback`, `mix ecto.migrate`; `mix compile` without warnings; existing `test/oli/accounts*` tests pass.

Evidence: migrate/rollback/migrate clean; `mix compile --warnings-as-errors` clean; `test/oli/accounts_test.exs` + `test/oli/accounts/` 144 tests, 0 failures. Note: with Elixir 1.19.7 `mix ecto.gen.migration <name>` fails ("Unknown dependency"); generated with `mix do app.config + ecto.gen.migration <name>`.

## Phase 2: Resolver

- [x] Create `Oli.Accounts.PreviewUsers` with documented public API.
- [x] `resolve_preview_user(%Author{})`: in a transaction, lock the author row (`FOR UPDATE`), return the current preview user or insert one (`is_preview: true`, owner set, attributes per D3, no session token).
- [x] Partial-unique-index violation surfaces as `{:error, changeset}` via `unique_constraint/3` (deviation: no re-read; the author row lock serializes resolve/reset per author, so the index is a backstop; concurrency tests in phase 3 confirm).
- [x] Return `{:error, reason}` on failure; never fall back to a real learner or hidden instructor.
- [x] Accept only an `%Author{}` (no raw IDs) so callers resolve for the authenticated author.

Verification: tests for first use creates, repeat use reuses, distinct authors get distinct users, `users.author_id` and real linked learner accounts untouched, no user session token created.

Evidence: `test/oli/accounts/preview_users_test.exs` 9 tests, 0 failures (also covers deleted author → `{:error, :author_not_found}`, partial unique index, check constraint, owner nilified on author delete); accounts tests still pass.

## Phase 3: Reset and concurrency

- [x] `reset_preview_user(%Author{})`: in one transaction with the author lock, set `preview_superseded_at` on the current user (if any) and insert a new current user.
- [x] On any failure roll back so the previous user stays current.
- [x] Superseded users keep enrollments, attempts and progress; no section is recreated or modified.

Verification: tests for new identity returned by later resolves; old user's enrollments/progress intact; other author unaffected; failure (forced insert error) keeps the previous current user; repeated resets classify correctly with the queries above; concurrent first-use resolves (`Task.async`, shared sandbox) yield one current user; concurrent resolve/reset leaves exactly one current user.

Evidence: `preview_users_test.exs` reset tests (insert failure forced with a temporary `NOT VALID` check constraint inside the sandbox transaction; previous user stays current) and `preview_users_concurrency_test.exs` (real connections via `Sandbox.unboxed_run/2`, 10 concurrent operations; fails when the author `FOR UPDATE` lock is removed). Accounts tests: 162 tests, 0 failures; compile clean.

## Phase 4: Enrollment-role rule and promotion upgrade

- [x] `preview_enrollment_role(%Author{})`: `:context_instructor` for admins (per D1), `:context_learner` otherwise.
- [x] `enroll_preview_user(%Author{}, section)`: under the author lock, resolve the current preview user and, only if not already enrolled, enroll it via `Sections.enroll/4` with the role computed from the stored (locked) author row.
- [x] In `Accounts.admin_update_author/3`, inside its transaction, when the role changes from non-admin to admin and a current preview user exists, set that user's section enrollments to instructor. Do not create a preview user on promotion; do not touch superseded users. Apply D2 for demotion.

Verification: tests for regular author → learner, admin → instructor, no global system role granted to the user; promotion with a preview user upgrades existing enrollments and preserves progress; promotion without one creates none; reset after promotion enrolls new sections as instructor; role-change audit still recorded.

Evidence: `preview_users_test.exs` 28 tests, 0 failures (role rule for all admin roles, idempotency, stale author struct, demotion keeps existing enrollments, promotion upgrade incl. superseded untouched and progress kept, non-promotion role change no-op, audit recorded); mutation removing the `admin_update_author/3` hook fails the promotion test. Related suites (`accounts*`, `author_detail_view_test`, `sections_test`) 321 tests, 0 failures. `admin_update_author/3` is the only role-change entry point used by the UI.

## Phase 5: Isolation and documentation

- [x] Guard `Accounts.link_user_author_account/2` and learner/SSO linking entry points against preview users (per D4).
- [x] Confirm the legacy hidden-instructor lookup, Page/Question Preview and Section Reset Preview are unchanged.
- [x] Document the consumer contract in `Oli.Accounts.PreviewUsers` moduledoc: consumers receive the preview user struct/ID, authorize the project or section themselves, never log the preview user in, and exclude preview users from real-learner listings with `is_preview`.

Verification: linking tests reject preview users; existing hidden-instructor, template preview and linking tests pass.

Evidence: `preview_users_test.exs` 30 tests, 0 failures (preview user link rejected, real user link unchanged). Existing suites for hidden instructor, template preview, products preview launch, remix, instructor workspace, link account, user auth/settings, accounts: 511 tests, 0 failures; Cognito SSO and author auth: 75 tests, 0 failures. No changes to legacy preview code paths.

## Final completion

- [x] `mix format`; full `mix test` run.

  Final run after review fixes: 10834 tests, 9 failures, all in modules unrelated to this change that assert on global row counts ("returns all X": course, course browse, brands, publishers, projects CSV) plus one GenAI dialogue test. Those 6 modules pass in isolation together with the unboxed preview concurrency test (77 tests, 0 failures), so the failures come from rows committed by other tests in the shared run, not from this branch. An earlier full run showed a different set of the same kind (23), also passing in isolation (253 tests). Not compared against a `master` full run.
- [x] Requirements coverage: AC2–AC9 of MER-6220 and the enrollment-role/promotion guidance mapped to tests.

  Tests are in `test/oli/accounts/preview_users_test.exs` (PU) and `test/oli/accounts/preview_users_concurrency_test.exs` (PUC).

  | Requirement | Coverage |
  |---|---|
  | AC2 reset creates fresh marked user, owned, returned by later resolves | PU `reset_preview_user/1` "replaces the current preview user with a new one", "creates a preview user when the author has none" |
  | AC3 identity changes, progress kept, no section changes, other author unaffected | PU "keeps the superseded user's enrollments and progress", "does not affect other authors' preview users" |
  | AC4 classification by direct query | PU "leaves every preview user classifiable after repeated resets"; DB constraint tests incl. owner deletion |
  | AC5 real author/learner linkage untouched | PU "does not use or modify the author's linked learner account", "real users can still be linked"; author records are only locked, never written |
  | AC6 concurrency, reuse, failed reset keeps prior | PUC both tests; PU "reuses the current preview user", "keeps the previous preview user current when creating the new one fails", partial unique index test |
  | AC7 no raw IDs, no fallback, consumer authorizes | API accepts only `%Author{}`; PU "returns an error without falling back…" (resolve/reset/enroll); authorization contract in moduledoc |
  | AC8 no learner/SSO linking; legacy previews unaffected | PU "a preview user cannot be linked…"; existing hidden-instructor, template preview, products, link account, Cognito suites pass unchanged |
  | AC9 no cleanup/deletion | No cleanup code added; superseded users stay marked (PU classification test) |
  | Role rule / promotion guidance | PU `preview_enrollment_role/1`, `enroll_preview_user/2` and "promotion to admin" describes |
  | AC1 (UI feedback) | Out of scope: MER-6277 |
- [x] Complete deliverable reviewed independently after all phases (security and performance review included).

  Separate reviewers ran for `.review/security.md`, `.review/performance.md` and `.review/elixir.md` (no PRD, so requirements review not applicable). Resolved:
  - Migration locking on `users` (performance, high): split into an instant migration and a concurrent index/validation migration; indexes made partial to preview rows.
  - Author lock changed to `FOR NO KEY UPDATE` so it does not block inserts referencing the author.
  - `enroll_preview_user/2` reactivates an inactive existing enrollment (roles kept).
  - Promotion upgrade made set-based (no ids loaded in memory).
  - DB check constraint prevents `author_id` on preview users; password login excludes preview users.
  - D2 kept after re-confirmation; consumer contract states instructor-level access must be based on the author's current role.

  Accepted / deferred:
  - `Oli.Accounts` ↔ `PreviewUsers` runtime call cycle (via `Accounts.is_admin?/1`): kept to avoid duplicating the admin definition.
  - Role changes outside `admin_update_author/3` (`update_author/2`, `insert_or_update_author/1` also cast `system_role_id`) do not trigger the upgrade; only `admin_update_author/3` is the admin role-change flow.
  - No audit events for preview user create/reset (not required by the ticket).
  - Lock-free fast path for resolve: revisit when consumers (MER-6225/6241) land.
- [x] Open decisions D1–D4 resolved and recorded (see Open decisions).
- [ ] Reminder at PR time: post heads-up comments on MER-6225 and MER-6241 about `is_preview` filtering.

Record concise verification results, material deviations and remaining blockers here.
