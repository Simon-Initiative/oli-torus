# Phase 7 Execution Record

Work item: `docs/exec-plans/current/features/audit-log-expansion`
Phase: `7` (MER-6117, PR-07), design `design/pr-07-audit-log-ui-and-search.md`

## Scope from plan.md
- Audit Log UI and search: human-readable new and historical events; actor, entity, action, date, project, and section search; deleted identities; safe details; administrator-only access; and measured paging and query performance.
- Authorization: checkpoints after design approval, each committed after owner review. No push or publication authorized.
- Branch: `sub-task/MER-6117-audit-log-ui-and-search`, created from PR-06's tip `88444fb01e`; not pushed.

## Implementation Blocks
- [x] Scope aligned with MER-6066 on 2026-12-07, with these owner decisions:
  - `plan.md` phase 7 and the PR-07 section of `jira-subtasks.md` trimmed to the story; the event family filter is explored in the design.
  - TRIAGE-2569 is fixed for the Audit Log only, with a mount check.
  - Each event explains itself in a tooltip built from its catalog contract, opened from an info icon next to its label.
  - Filter bar built from existing components (Students tab controls, `FilterPanel` date markup), with removable chips; the chip of `RecipientChipList` becomes a shared component used by both.
  - Asynchronous loading, efficient queries, and search and filter state in the URL.
- [x] Design approved by the owner on 2026-12-07, with decisions D1 (numbered pages with a count capped at 10,000), D2 (sort by timestamp only), D3 (query-time identity match for text search, measured early at checkpoint B), and the budgets of section 7.

- [x] Checkpoint A implementation (2026-12-07):
  - New `on_mount` clause `OliWeb.AuthorAuth.on_mount(:ensure_system_admin, ...)`: runs `:ensure_authenticated`, then halts with the flash "You must be a system admin to access this page." and a redirect to `/workspaces/course_author` unless the author is a system admin, as the `require_system_admin` plug does. Documented in the module's `on_mount` list.
  - `OliWeb.Admin.AuditLogLive` mounts with `:ensure_system_admin` instead of `:ensure_authenticated`. The router pipeline is unchanged.
  - Tests:
    - `audit_log_live_test.exs`: an account admin on `/admin/products` navigates live to `/admin/audit_log` and is redirected with the flash.
    - `author_auth_test.exs`: `:ensure_system_admin` continues for a system admin, redirects another author with the flash, and redirects to the login page without a session token.
  - Pre-existing defect confirmed (TRIAGE-2569, fixed here for the Audit Log only): with the previous `on_mount`, the account admin's live navigation mounted the Audit Log (`{:ok, view, html}`).
  - Each new assertion was confirmed red: the LiveView test with the previous `on_mount`, and the `on_mount` test with the role check bypassed; the code was then restored.
  - Verification (2026-12-07): `test/oli_web/author_auth_test.exs` and `test/oli_web/live/admin/audit_log_live_test.exs` (44 tests) with no failures; `mix format`.
