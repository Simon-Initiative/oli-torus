# PR-07 Audit Log UI and Search - Detailed Design

Source Artifacts:
- PRD: `docs/exec-plans/current/features/audit-log-expansion/prd.md`
- Plan: `docs/exec-plans/current/features/audit-log-expansion/plan.md` (Phase 7, MER-6117)
- Scope: `docs/exec-plans/current/features/audit-log-expansion/jira-subtasks.md` (PR-07)
- Inventory: `docs/exec-plans/current/features/audit-log-expansion/coverage-inventory.md` (W28)
- Storage evidence: `docs/exec-plans/current/features/audit-log-expansion/evidence/pr-01-storage.md`
- Event reference: `docs/design-docs/audit-log-events.md`

Status: draft for owner review; decisions D1 to D3 and the budgets settled on 2026-12-07. Source inspected at `88444fb01e` (PR-06's tip). Scope aligned with MER-6066 on 2026-12-07. No code, migration, or database command has run for this design. Implementation evidence belongs in `phase-7-execution.md`, which starts at checkpoint A after approval.

## 1. Slice Summary

Turn `/admin/audit_log` into an investigation page that loads fast at the history volumes this story brings, explains every event in the catalog, and keeps its search and filter state in the URL.

In scope (internal blocks, implemented in this order):

1. **Access.** The LiveView checks the system-administrator role when it mounts, so live navigation from another `/admin` page cannot skip the router pipeline.
2. **Query layer.** One indexed, partition-pruned query per page, without `count(*) OVER()` or joins; a count capped and loaded separately; a text search that never raises; filters by family, event, actor type, date range, project, section, actor, and affected person.
3. **Page.** Filter bar built from existing components, removable filter chips, URL state, asynchronous loading.
4. **Rendering.** Catalog labels, a tooltip per event that explains it from its catalog contract, actor and affected person as separate columns, scope, a one-line summary of the changes, and a detail modal built on the server.
5. **Measurement.** Query plans and timings over representative multi-partition history.

Out of scope:
- New audited writes or event types. The catalog does not change.
- A detail page or permalink per event.
- Exporting events.
- TRIAGE-2569 for the other `/admin` LiveViews.

## 2. Requirements Coverage

These are design mappings, not implementation proof. `requirements.yml` gains no evidence entries until real evidence exists. Code and tests carry no requirement or ticket codes.

| Requirement / criteria | This slice's responsibility and planned proof |
| --- | --- |
| FR-034 / AC-087 | Every family renders its label, actor, affected person, scope, time, safe changes, and non-default outcome; migrated rows and system actors render without errors. Proof: one LiveView test that renders one example per family (`test/support/audit/event_examples.ex`), a migrated row, and each system actor |
| FR-034 / AC-088 | Text search matches the stored snapshots and reference labels, and also the current name, email, or slug of accounts, projects, and sections (section 4.3), so legacy rows without snapshots stay findable; clicking an actor or affected person filters by their ID, which also finds events about deleted accounts |
| FR-034 / AC-089 | Family, event, actor type, date range, project, section, actor, and affected filters combine with AND; clearing restores the default list; the order is `inserted_at, id`, so equal timestamps page stably; dates are UTC half-open ranges tested at the January and July partition boundaries |
| FR-034 / AC-090 | Tooltip and modal use `OliWeb.Components.Tooltip` and `OliWeb.Components.Modal`, both keyboard operable; empty results, unknown fields, and unavailable links have text; the schema version, operation IDs, and event keys are not primary content |
| FR-035 / AC-091 | Router pipeline plus the new mount check; a LiveView test navigates live from another admin page as a non-system admin and is redirected; manipulated URL parameters are validated and never disclose rows outside the filters an administrator could set |
| FR-039 / AC-102 | Benchmark report of the new list and search queries against the current ones at 440,000, 1M, and 10M rows (section 6) |

## 3. Current State (inspected at `88444fb01e`)

- `lib/oli_web/live/admin/audit_log_live.ex`: mounts with `{OliWeb.AuthorAuth, :ensure_authenticated}` only; loads the page in `mount/3` and again in `handle_params/3`; filters by event type (109 raw atoms in a `<select>`), actor type (user or author), and text; sorts by time, event type, actor name, or resource title.
- `lib/oli/auditing.ex` `browse_events_query/3`: four left joins (users, authors, projects, sections), `count(*) OVER()`, and a text search that ORs `to_tsvector` over the joined names with `search_vector @@ to_tsquery(...)`. `preload_associations/1` then runs up to four more queries.
- The "View Details" button sends the formatted details as a JSON string in `phx-value-details`, and the server runs `Jason.decode!/1` on it: a changed value crashes the LiveView, and the modal shows only `details`, never `changes`.
- `table_model.ex`: the event column shows the raw atom; the affected person appears only for `author_role_changed`; the resource column shows only live projects and sections.
- Measured cost (PR-01): default page 0.50 s and text search 1.83 s at 440,000 rows; 39.5 s and 65.9 s at 10M.
- Stored data in `oli_ng_dev` (4,143 rows): the 3,528 version 1 rows have empty actor snapshots, and the 661 converted assessment-setting rows have an empty `search_text`. Searching those rows by name works today only through the joins.
- Indexes on `audit_log_events`: `(inserted_at DESC, id DESC)`; `(event_type, inserted_at DESC, id DESC)`; partial `(column, inserted_at DESC, id DESC)` for `project_id`, `section_id`, `user_id`, `author_id`, `affected_user_id`, and `affected_author_id`; GIN on `search_vector` and on `refs`.
- `Oli.Auditing.browse_events/3` has no caller other than the Audit Log.

## 4. Interfaces & Signatures

### 4.1 Access

A new `on_mount` clause, `OliWeb.AuthorAuth.on_mount(:ensure_system_admin, ...)`, halts with a redirect to `/workspaces/course_author` and an error flash when the current author is not a system admin (`Accounts.is_system_admin?/1`, the same check as `require_system_admin/2`). `AuditLogLive` declares it after `:ensure_authenticated`. The router pipeline stays.

### 4.2 Browse options and URL parameters

`Oli.Auditing.BrowseOptions` becomes the validated filter state. `OliWeb.Admin.AuditLog.Params` parses URL parameters into it and back; unknown or invalid values are dropped, and no atom is created from input (`EventCatalog.cast_name/1` for events, fixed maps for the rest).

| URL parameter | Field | Accepted values |
| --- | --- | --- |
| `q` | `text_search` | Up to 200 characters |
| `family` | `families` | Comma-separated catalog family names |
| `event` | `event_type` | One catalog event name |
| `actor_type` | `actor_type` | `user`, `author`, `system` |
| `from`, `to` | `date_from`, `date_to` | ISO dates, read as UTC days; `to` is inclusive in the UI and becomes `< to + 1 day` in the query |
| `project`, `section` | `project_id`, `section_id` | Positive integers |
| `actor`, `affected` | `actor`, `affected` | `user:<id>` or `author:<id>` |
| `operation_id` | `operation` | an operation UUID, set from a row of a bulk operation |
| `sort` | `direction` | `desc` (default) or `asc` |
| `offset`, `limit` | paging | `limit` in the table's page sizes (10, 20, 50, 100; default 20); `offset` from 0 to the count cap |

Every filter change is a `push_patch` with the full parameter set, so reload, back, and a copied link reproduce the page. "Clear All Filters" patches to `/admin/audit_log`.

### 4.3 Query layer (`Oli.Auditing.Browse`)

Every query of the list and search lives in one module tree, so the strategy and the reasons for it stay together. The LiveView and the table model run no query.

| Module | Responsibility |
| --- | --- |
| `Oli.Auditing` | Public API: `browse_events/2` and `count_events/2` delegate to `Browse` |
| `Oli.Auditing.BrowseOptions` | The validated filter state (section 4.2) |
| `Oli.Auditing.Browse` | Rows and capped count queries, path selection, custom plans. Its moduledoc explains the paths and links to `evidence/pr-07-audit-log-queries.md` |
| `Oli.Auditing.Browse.TextQuery` | Input to a safe prefix `tsquery` |
| `Oli.Auditing.Browse.Identities` | Current identity resolution for text search |
| `Oli.Auditing.Browse.Display` | Lookups by ID for display (links, "deleted", resource titles through `SectionResourceDepot`) |

```elixir
# Oli.Auditing
@spec browse_events(BrowseOptions.t(), Paging.t()) :: [LogEvent.t()]
@spec count_events(BrowseOptions.t(), cap :: pos_integer()) ::
        {:exact, non_neg_integer()} | {:at_least, pos_integer()}
# Oli.Auditing.Browse.TextQuery
@spec parse(String.t()) :: {:ok, String.t()} | :empty
```

- **Filters.** Every filter is an AND on an indexed column.
  - Families and events become `event_type = ANY(list)`, from `EventCatalog.family_events/1`. With a literal list, the planner uses each type's frequency.
  - Dates bound `inserted_at`, which prunes partitions.
  - Actor filters use `user_id` or `author_id`; actor type `system` uses `actor_type = 'system'`; affected filters use `affected_user_id` or `affected_author_id`.
  - Order is `inserted_at <dir>, id <dir>` with `LIMIT` and `OFFSET`.
- **Without text.** One query over `audit_log_events` only.
- **Text search** (decision D3; measured in `evidence/pr-07-audit-log-queries.md`).
  1. `TextQuery.parse/1` keeps tokens made of letters, digits, and `@ . _ -`, drops tokens without a letter or digit, keeps at most 8, and joins them as `token:*` with `&`. Every remaining token is valid `to_tsquery` input, so malformed input cannot raise. Prefix matching and emails keep working: `'jane@school.edu':*` parses as one email lexeme.
  2. `Identities.resolve/2` returns at most 200 IDs each of:
     - users whose name matches through `users_name_trgm_idx`, or whose email starts with a token containing `@`;
     - authors by name or email;
     - projects and sections by exact slug or by title through their title indexes.

     Each query reads one row past 200, and `capped` lists the kinds where more matched. The page then says that more than 200 of them match and that some of their events may be missing, since past the cap a search covers an arbitrary 200. The cap was 50 until review; 200 was measured against it (`evidence/pr-07-audit-log-queries.md`).
  3. A probe counts the text matches with the other filters through the GIN index, capped at 10,001.
  4. The rows query combines branches with `UNION ALL`, removes duplicates, orders, and applies `LIMIT` and `OFFSET` to the keys, then joins them back to load the page. Every branch carries the other filters.
     - **Text branch, at most 10,000 matches:** the matches are collected through the GIN index in a `MATERIALIZED` CTE and sorted.
     - **Text branch, more matches:** the branch walks the time index and stops at the page's end.
     - **One branch per resolved ID** (`user_id`, `affected_user_id`, `author_id`, `affected_author_id`, `project_id`, `section_id`): a `LATERAL` subquery reads the newest rows through that column's `(column, inserted_at)` index.

  A single OR query, or branches without the probe, read the whole history in the measured cases with sparse matches (24 to 25 s at 10M). The adaptive shape stayed under 50 ms of execution at 10M in every case.
- **Custom plans.** The rows, probe, and count queries run inside a transaction with `SET LOCAL plan_cache_mode = force_custom_plan`. A generic plan does not see the values, which is the blindness that made the slow cases slow.
- **Count query.** `SELECT count(*) FROM (<same filters> LIMIT cap + 1)`, so it stops reading at the cap (decision D1). It runs in its own async task. With text, it counts the same union.
- **Display lookups.**
  - After the rows query, one batched query per kind with IDs on the page (users, authors, projects, sections) loads the live records for links and for the "deleted" mark. There are at most four, skipped when empty.
  - Names come from the event snapshot first, then the live record, then `User #id`.
  - Resource titles come from the entity snapshot or reference labels. Only titles the event does not carry are looked up: first in `SectionResourceDepot`, only for sections the node already holds (`get_cached_resources_by_ids/2`), then in one query on `section_resources` by `(section_id, resource_id)` through its unique index. The Audit Log never makes the depot load a section: a first load takes a cluster-wide lock, locks the section row, may migrate its projection, and keeps the whole section in memory with nothing evicting it, while the depot is meant for active sections and the Audit Log reaches sections of past terms. Resources of events without a section fall back to `Resource #id`.
- **Replaced.** `browse_events/3`, `browse_events_query/3`, the `total_count` virtual field, `LogEvent.actor_name/1`, and `LogEvent.event_description/1`. `list_events/1` and `get_event!/2` stay for their callers, with `preload_associations/1`. The partition benchmark drops its old admin-list cases; the browse benchmark measures the new queries.

### 4.4 LiveView loading

- `mount/3` assigns the static parts (catalog families and events, column specs) and runs no query.
- `handle_params/3` parses the URL, then:
  - with a text search, resolves the accounts, projects, and sections it names once (`start_async(:search, ...)`, `Oli.Auditing.search_identities/1`) and starts the rows and the count with them when they arrive; the result is kept for that search's words, so paging, sorting, and the other filters reuse it, the rows and the count no longer resolve them twice, and every page of a search uses the same names even when more than 200 match;
  - starts the rows load with `start_async(:page, ...)`, keeping the previous rows in the `AsyncResult` and visible while loading;
  - starts the count with `start_async(:count, ...)`;
  - the task returns only the rows and their display records; `handle_async(:page, ...)` builds the table model in the LiveView process, since a task's result is copied into the LiveView and a model built in the task would bring a second copy of the rows;
  - when the rows arrive, `handle_async(:page, ...)` starts `start_async(:operations, ...)`, which counts the events of the page's operations (`Oli.Auditing.operation_sizes/1`), so rows of a bulk operation can say so without delaying the rows;
  - resolves chip labels for `project`, `section`, `actor`, and `affected` with primary-key lookups (`Display.filter_records/1`), only when one of those four filters changed: paging, sorting, and searching reuse the previous names, which a change replaces; a deleted record shows its kind and ID, such as `User #9`.
- A newer `start_async` with the same name makes LiveView ignore the earlier result, so a fast sequence of filter changes cannot show stale rows. The rows and the count also carry the parameters they were loaded for and are dropped when those changed, which covers a search still resolving its names. The earlier task is not killed: it finishes its short query and its result is dropped. Killing it mid-query would also drop its database connection.
- The table shows a loading state on first load and the error text "Could not load audit events." if a task fails. The count shows "1–25 of 10,000+" when it reaches the cap. It is the only total on the page: the pager's own "of N total" is turned off (`show_paging_label`), because the number the pager gets is only a bound for its page links while the count loads or past the cap.

### 4.5 Components (reuse first)

| Element | Component |
| --- | --- |
| Search | `OliWeb.Common.SearchInput` (already in the page) |
| Family filter | A native `<details>` disclosure with one checkbox per catalog family and an Apply button (owner decision 2026-12-07: native controls, reachable by keyboard) |
| Event filter | The existing `<select>`, showing catalog labels; when families are selected it lists only their events |
| Actor type | A native `<select>` (All actors, Users, Authors, System), like the event filter |
| Dates | `<input type="date">` with the markup and token classes of `OliWeb.Components.FilterPanel`'s date row |
| Filter chips | New `OliWeb.Components.RemovableChip.removable_chip/1`, extracted from `RecipientChipList` (below) |
| Table | `StripedPagedTable` with `SortableTableModel` (already in the page) |
| Event tooltip | `OliWeb.Components.Tooltip` in `:tooltip` mode, triggered by an info icon next to the label |
| Detail | `OliWeb.Components.Modal.modal/1` |
| Outcome | `OliWeb.Components.Common.badge/1`, shown only when the outcome is not `succeeded` |
| Clear All Filters | Existing button with `Icons.trash` |

`removable_chip/1` takes `label`, `remove_label` (accessible name), `on_remove`, `target`, `values` (rendered as `phx-value-*`), and `:global` attributes, so `RecipientChipList` keeps its `data-overflow-chip` attribute for the `OverflowChipList` hook. `RecipientChipList` renders its chips through it with unchanged output, including the `aria-label` "Recipient: <email>, remove" (owner decision 2026-12-07).

### 4.6 Rendering (`OliWeb.Admin.AuditLog.TableModel`)

`OliWeb.Admin.AuditLog.EventText` turns an event and the page's display records into text (names, links, filters, summary, change and detail rows); `TableModel` lays it out in the table and `OliWeb.Admin.AuditLog.DetailModal` in the modal. Names are buttons that add their filter, shown as plain text with a filter icon, and a separate "Open" link on the kind line goes to the record's page while it exists.

| Column | Content |
| --- | --- |
| Timestamp | `FormatDateTime` with time zone, as today; the only sortable column (decision D2) |
| Event | Catalog label, info icon with the tooltip, family label below |
| Actor | Name and email with a link while the account exists; system actors by label (`dev_seeds` → "Dev seeds", `api_client` → "API client", and so on); "Unknown" for migrated rows without an actor. Clicking the name adds the `actor` filter |
| Affected | Same rules for `affected_user_id` and `affected_author_id`, with "deleted" when the account no longer exists. Clicking adds the `affected` filter |
| Scope | Section or project title with a link while it exists, and the resource title below; "deleted" when gone. Clicking the scope adds the `section` or `project` filter |
| Summary | Up to two changed fields as "Label before → after", "changed (hidden)" for secret fields, and "+N more"; for lifecycle events without changes, the most relevant detail, otherwise the catalog label; then the outcome badge and "View details" |

- **Tooltip.** One presentation helper, `TableModel.event_help/1`, calls `EventCatalog.fetch/1` and `EventCatalog.family_label/1` and returns the family, label, description, who may act (`actor_kinds`), who is affected (`affected_kinds`, `subject_is_affected`), scope (`required`, `required_one_of`), change fields with secret fields marked as hidden, detail keys, outcomes, and "Historical only" for `v1_only` or deprecated events. Keys are humanized (`deleted_by` → "Deleted by"). No text is added to the catalog.
- **Detail modal.** The button sends only the row's `id`. The server finds the event among the rows already loaded for the page, so no query and no client data are involved. A stale ID shows "This event is no longer on the page." The modal shows the event's label, when (both `inserted_at` and `occurred_at` when they differ), actor, affected person, scope, source, a Before / After table of `changes` (including `effective_*`, `unit`, and `currency`), the `details` as label and value pairs, and references by role and label. Truncated values keep their stored text; secret fields show "changed (hidden)". Fields whose names hide that they hold IDs say so in their label ("Children (resource IDs)"), stored values whose settings screens use different words add the screen's name, as in `global (Open)`, values that differ only in format show it formatted ("One at a time"), fields add their screen's title ("Assessment mode (Presentation)"), and the source says what it means (`api (Web app, through API)`), all from `OliWeb.Admin.AuditLog.ValueLabels`. Operation IDs and event keys appear in a collapsed "Technical details" section, followed by a collapsed "About this event type" section with the same help as the tooltip; the schema version is not shown.

## 5. Data Flow & Edge Cases

Main flow: URL → `handle_params/3` → `Params.parse/1` → async rows (`browse_events/2` plus display lookups) and async count → render. Every control → `push_patch` with the merged parameters → same path.

| Situation | Required result |
| --- | --- |
| Non-system admin navigates live from `/admin/products` | Redirected with an error flash; no event is rendered |
| `event=not_an_event`, `family=x`, `actor=user:abc`, `offset=-5`, `limit=100000` | Each invalid value dropped or clamped; the page renders |
| `q` with `(`, `&`, `!`, `<->`, quotes, backslashes, only punctuation, or 500 characters | No exception; punctuation-only input means no text filter |
| Search by the current name of an account renamed after its events | Found through the identity match |
| Search by the email of a deleted user who is the actor or the entity | Found through snapshots on version 2 rows; legacy rows of a deleted account are found only by clicking a row filter, because nothing stores their identity |
| Search by the email of a deleted user recorded only by ID as the affected account | Not found by name; found through its `user_deleted` or `author_deleted` event, whose entity snapshot keeps the email, then the affected-ID filter lists all its events |
| Two events with the same `inserted_at` across a page boundary | Each appears once, ordered by `id` |
| `from=2026-07-01&to=2026-07-01` | Only events with `inserted_at` in `[2026-07-01, 2026-07-02)` UTC; only the 2026 second-half partition is read |
| Count above the cap | "of 10,000+"; pages beyond the cap are not offered |
| Offset beyond the last page after a filter change | Offset resets to 0 on every filter change |
| A deleted project, section, page, or account shown as the actor, the entity, or a reference label | Name from the snapshot or label, marked "deleted", no link |
| A deleted account recorded only by ID as the affected account | `User #<id>` (or `Author #<id>`), marked "deleted", no link; shown with its live name while it exists |
| Migrated row without actor, entity, or scope | "Unknown" or an em dash; no crash |
| Event type unknown to this binary | `EventCatalog.label/1`'s humanized fallback; tooltip shows "No description available" |
| Secret field changes | "changed (hidden)"; never a value |
| Async task error or timeout | Error text in the table; filters remain usable |
| Section-scoped resource whose section cache is cold | Depot loads it once; titles appear in the same render |

**Behavior changes administrators will see:**
- Only the timestamp column sorts.
- The total is exact up to 10,000.
- Search matches the same text as today: snapshots, reference labels, and the current name, email, or slug of accounts, projects, and sections. It also accepts any input without an error.
- The redirect for a non-system admin uses the same flash and target as the router plug: "You must be a system admin to access this page." and `/workspaces/course_author`.

## 6. Test Plan

- **Unit:**
  - `Params.parse/1` and `to_params/1` round trip, plus every invalid value in section 5.
  - `text_query/1` over a list of hostile inputs, each executed against PostgreSQL.
  - Each filter alone and combined.
  - Equal-timestamp paging, and UTC date bounds at January 1 and July 1.
  - Count below, at, and above the cap.
  - Identity match by current name, email, and slug for a version 1 row with an empty snapshot.
  - Search by the snapshot of a deleted account.
  - `event_help/1` for every catalog event: no crash, and secret fields are never listed with values.
  - The change summary for set, reset, added, removed, secret, and truncated records.
  - `removable_chip/1` attributes.
- **LiveView** (`test/oli_web/live/admin/audit_log_live_test.exs`, using `render_async/1`):
  - Live navigation by a non-system admin from another admin page.
  - URL state restored on a fresh mount.
  - Each filter control produces the right patch.
  - Chip removal.
  - One event per family plus a migrated row and each system actor rendered.
  - Tooltip content for one event.
  - Detail modal for an event with changes, secrets, and references.
  - A stale detail ID.
  - Empty results.
  - Deleted links.
  - Existing tests are kept and adapted. Sorting tests change to timestamp only.
- **Regression:** `test/oli_web/components/delivery/instructor_dashboard/draft_email_modal_test.exs` unchanged and passing after the chip extraction.
- **Benchmark (AC-102).**
  - Extend `test/support/audit_log_partition_benchmark.exs` with the new queries.
  - Run on disposable databases at 440,000, 1M, and 10M rows, with 200,000 users for the identity match. Never `oli_dev` or `oli_ng_dev`.
  - Run with the machine idle, baseline and new queries interleaved, median of 5 after a warm-up.
  - Cases: default page; deep page at offset 9,975; text search; text search with identity match; one event; one family; one section; one actor; one affected person; 30-day range; count with the cap.
  - Record execution time, buffers, partitions read, and plans in `evidence/pr-07-audit-log-queries.md`.
- **Manual:** keyboard pass over the filters, chips, tooltip, and modal; dark mode.
- **Final:**
  - Full `mix test` with the leak check.
  - `--warnings-as-errors` in dev, test, and playwright.
  - `harness-review` with security, performance, Elixir, and UI reviewers.

## 7. Risks & Open Questions

- **Risks:**
  - **Identity match cost.** A broad term can match many events through one resolved section or account, and users' emails have no general index. Measured early at checkpoint B, with the fallbacks of D3.
  - **Generic plans.** Prepared statements may switch to generic plans that prune partitions at execution instead of planning (PR-01 did not measure them). The benchmark records both.
  - **Deep offsets** read and discard up to the cap; the cap bounds the cost. With text search, every branch reads up to the page's end, so a deep page over many resolved IDs costs more; checkpoint E measures the last page under the cap, and if it exceeds the budget the owner decides how far search results page.
  - **Stemmed name and title matches.** Users' names and project and section titles match through their existing `to_tsvector('english', ...)` indexes, so a partly typed word can stem differently from the whole word: `universit` does not find "University Physics" through the current title, while `univers` and `university` do. The event's own stored text (`simple`) still matches. Matching with `simple` would need new indexes on `users`, `projects`, and `sections`, outside this slice.
  - **Shared component change.** `RecipientChipList` is outside the Audit Log; its existing test is the guard.
  - **TRIAGE-2569** stays open for the other `/admin` LiveViews.
- **Budgets (accepted 2026-12-07):** rows query median at most 100 ms at 1M rows and 300 ms at 10M for every benchmark case; capped count at most 500 ms at 10M (it does not block the rows). If the benchmark shows that a case cannot reach its budget without disproportionate work, the owner may relax it, with the measurement and the reason recorded in the evidence.
- **Owner decisions (2026-12-07, scope and UI):**
  - Scope trimmed as in `plan.md` phase 7.
  - TRIAGE-2569 fixed for the Audit Log only, with a mount check.
  - Tooltip per event from the catalog contract through one presentation helper, triggered by an info icon.
  - Mixed filter bar: Students-style inline controls, dates with `FilterPanel` markup, chips for click-to-filter.
  - Family filter through native checkboxes plus the event select narrowed by family.
  - `removable_chip/1` extracted and applied to `RecipientChipList`.
  - Asynchronous loading and URL state.
- **Owner decisions (2026-12-07, design review):**
  - **D1 (decided 2026-12-07). Paging and total.** Numbered pages with offset and an async count capped at 10,000 ("10,000+"). Every filter change returns to the first page, and the count never blocks the rows.
  - **D2 (decided 2026-12-07). Sorting.** By timestamp only, ascending or descending. Sorting by actor, affected person, or scope needs the joins or a sort over every matching row, which is what made the current page slow; the click-to-filter chips cover grouping by a person, event, or scope.
  - **D3 (decided 2026-12-07). Text search.**
    - The query-time identity match of section 4.3 applies to every event. It keeps today's name, email, and slug results for the migrated assessment-setting rows, finds version 2 events by their section or project title (which their `search_text` does not hold), and finds renamed accounts. No stored row changes.
    - Measured early at checkpoint B (2026-12-07, `evidence/pr-07-audit-log-queries.md`). A single OR query and plain merged branches read the whole history when matches were sparse (24 to 25 s at 10M). The owner approved the adaptive shape of section 4.3, which stayed under 50 ms of execution at 10M in every case, with custom plans and families as a literal list of types.

## 8. Definition of Done

### Design gate

- [ ] Requirement coverage is explicit (section 2).
- [ ] Interfaces are concrete (section 4), including URL parameters, queries, loading, components, and rendering.
- [ ] Test plan covers main and edge paths (section 6).
- [x] Validation passes (`validate_work_item.py --check design`).
- [x] Owner decides D1 to D3 (2026-12-07).
- [x] Owner accepts the budgets (2026-12-07).
- [ ] Owner approves the design before checkpoint A.

### Implementation checkpoints after approval

Each checkpoint pauses for owner review, keeps `phase-7-execution.md` current, and is not permission to commit.

1. **A — Access.** `:ensure_system_admin` mount check and the live-navigation test.
2. **B — Query layer.** Early measurement of the identity match (D3) first; then `BrowseOptions`, `text_query/1`, identity match, rows and capped count queries, display lookups, unit tests, first query plans.
3. **C — Page.** `Params`, URL state, async loading, filter bar, `removable_chip/1` with the `RecipientChipList` refactor, chips.
4. **D — Rendering.** Columns, `event_help/1` tooltip, change summary, detail modal, deleted, system, and unknown identities, every-family test.
5. **E — Final verification.** Benchmark report, format, compilation with warnings as errors, full suite with the leak check, `harness-review`, work-item validation.

No commit, push, PR, Jira change, or change to `handoff.md` is part of this design. PR-07's draft base will be `sub-task/MER-6116-audit-log-coverage-learner-administration-and-administrative-operations`, opened with the caution block naming #7079.
