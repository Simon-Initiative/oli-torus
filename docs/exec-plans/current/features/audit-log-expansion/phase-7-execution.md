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
- [x] Design approved by the owner on 2026-12-07, with decisions D1 (numbered pages with a count capped at 10,000), D2 (sort by timestamp only), D3 (query-time identity match for text search, measured early at checkpoint B), and the budgets of section 7. Scope alignment and design committed as `e1812dc2c9`.

- [x] Checkpoint A implementation (2026-12-07):
  - New `on_mount` clause `OliWeb.AuthorAuth.on_mount(:ensure_system_admin, ...)`: runs `:ensure_authenticated`, then halts with the flash "You must be a system admin to access this page." and a redirect to `/workspaces/course_author` unless the author is a system admin, as the `require_system_admin` plug does. Documented in the module's `on_mount` list.
  - `OliWeb.Admin.AuditLogLive` mounts with `:ensure_system_admin` instead of `:ensure_authenticated`. The router pipeline is unchanged.
  - Tests:
    - `audit_log_live_test.exs`: an account admin on `/admin/products` navigates live to `/admin/audit_log` and is redirected with the flash.
    - `author_auth_test.exs`: `:ensure_system_admin` continues for a system admin, redirects another author with the flash, and redirects to the login page without a session token.
  - Pre-existing defect confirmed (TRIAGE-2569, fixed here for the Audit Log only): with the previous `on_mount`, the account admin's live navigation mounted the Audit Log (`{:ok, view, html}`).
  - Each new assertion was confirmed red: the LiveView test with the previous `on_mount`, and the `on_mount` test with the role check bypassed; the code was then restored.
  - Verification (2026-12-07): `test/oli_web/author_auth_test.exs` and `test/oli_web/live/admin/audit_log_live_test.exs` (44 tests) with no failures; `mix format`.
  - Reviewed by the owner and committed as `7aac7a8e50`.

- [ ] Checkpoint B implementation (2026-12-07), pending owner review:
  - Early measurement of the text search at 1M and 10M rows in disposable databases, recorded in `evidence/pr-07-audit-log-queries.md`. The OR query and plain merged branches read the whole history for sparse matches (24 to 25 s at 10M), and one branch per event type read every partition for a rare type; the adaptive shape stayed under 50 ms of execution at 10M in every case.
  - `Oli.Auditing.BrowseOptions` rewritten for the new filters: text, families, event, actor type, UTC date range, project, section, actor, affected account, and direction.
  - New query modules, documented in their moduledocs:
    - `Oli.Auditing.Browse`: filters, the rows query without text, the adaptive text search (probe, `MATERIALIZED` CTE or time walk, one `LATERAL` branch per resolved ID, `UNION ALL`, deduplicated and paged keys joined back to the rows), the capped count, and custom plans through `SET LOCAL plan_cache_mode`.
    - `Oli.Auditing.Browse.TextQuery`: search input to a safe prefix `tsquery`.
    - `Oli.Auditing.Browse.Identities`: at most 50 current users, authors, projects, and sections per search.
    - `Oli.Auditing.Browse.Display`: batched lookups of the records on a page. A resource title is looked up only when the event does not carry it, first in the depot for sections it already holds, then in one `section_resources` query; the Audit Log never makes the depot load a section (owner decision, 2026-12-07: the depot serves active sections, and loading sections of past terms for a title would keep them in memory and lock their rows).
  - New `SectionResourceDepot.get_cached_resources_by_ids/2`: reads a section only when this node already holds it, and returns `:not_cached` otherwise.
  - `Oli.Auditing.browse_events/2` and `count_events/2` delegate to `Browse`. The old `browse_events/3` stays until checkpoint C replaces its caller.
  - Tests in `test/oli/auditing/browse_test.exs` (23) and one in `section_resource_depot_test.exs`: hostile search input run against PostgreSQL, each filter, equal timestamps in both directions, paging, inclusive UTC days across the June/July and December/January partition boundaries, stored-text and snapshot search for a deleted account, migrated rows found through the current account, email, author, project title and slug, section title and slug, deduplication across branches, paging a merged search, the count cap, the display lookups, and the resource title order (event, held depot, database) without loading the depot.
  - Confirmed red with the code broken and then restored: without the ID branches (4 tests), with an exclusive end day (2), without deduplication (1), with the count cap off by one (1), ignoring titles the event carries (1), loading the depot on a cached read (2), and skipping the depot (1).
  - The generated SQL has the measured shape: the probe, a `MATERIALIZED` CTE for few matches, and `event_type = ANY(list)`.
  - Not covered by a unit test: the time-walk path, which needs more than 10,000 text matches; the checkpoint E benchmark exercises it.
  - Verification (2026-12-07): `test/oli/auditing/browse_test.exs`, `test/oli/auditing_test.exs`, and `test/oli/delivery/sections/section_resource_depot_test.exs` with no failures; `mix format`.
