# PR-07 Audit Log Query Evidence

Work item: `docs/exec-plans/current/features/audit-log-expansion`, phase 7 (MER-6117). Design: `design/pr-07-audit-log-ui-and-search.md`. Storage baseline: `evidence/pr-01-storage.md`.

All measurements come from disposable databases on a developer machine (PostgreSQL 14.19, Homebrew, Apple silicon, local SSD), created and dropped by the scripts, never `oli_dev` or `oli_ng_dev`. They show relative behavior and orders of magnitude, not production latencies. The goal is a list and search that stay fast when production history is very large; 10M rows is about ten times five years of the expected rate (`evidence/pr-01-storage.md`).

## Early measurement of the text search (checkpoint B, 2026-12-07)

Decision D3 of the design matches text against the stored search text and also against the IDs of accounts, projects, and sections whose current name, email, slug, or title matches. Before building on it, checkpoint B measured candidate query shapes.

### Data set

- Partitioned `audit_log_events` created by the PR-01 migration (six-month partitions over five years plus future ones), loaded in time order with the PR-01 benchmark's event mix. A fifth of the section events go to one section, so the data has a section with 200,000 events at 1M rows and 2,000,000 at 10M.
- Lookup tables with the production indexes the identity match uses:
  - 200,000 users, with a GIN index on `to_tsvector('english', name)` and no general index on `email`, as in production;
  - 2,000 authors, with a unique index on `email`;
  - 3,000 projects and 10,000 sections, with unique slugs and GIN title indexes.
- Conditions:
  - `VACUUM (ANALYZE)` after loading.
  - Load average about 2 on 8 cores.
  - Single client, warm cache, custom plans.
  - Median of 5 runs after one warm-up, from `EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)`.
- The measurement script was temporary and is not part of the repository. The final benchmark (checkpoint E) extends `test/support/audit_log_partition_benchmark.exs`.

### Cases

| Case | What it represents |
| --- | --- |
| Broad section term | "chemistry" matches 50 sections (capped), including the 200,000-event section, and no stored search text |
| Sparse IDs, no text match | The resolved IDs have few or no events, and the text matches nothing: a typo, or a small or inactive section |
| No match at all | Nothing matches |
| Person | "jane lastname4242": one user, and prefix matches in the search text |
| Email | "user4242@school.edu": one user, found by an email prefix scan of `users` |
| Dense text | "jane" matches about 40% of all events |
| Family | `event_type` in a list of types: dense (50%), 10%, or with no events |

### Shapes tried

1. **One query with OR.** `search_vector @@ q OR user_id = ANY(ids) OR affected_user_id = ANY(ids) OR section_id = ANY(ids) OR project_id = ANY(ids)`, ordered by `inserted_at DESC, id DESC`, `LIMIT 26`.
2. **Merged branches.** One branch per predicate: the text branch, and for each resolved ID a `LATERAL` subquery that reads the newest 26 rows through that column's `(column, inserted_at)` index. The branches are combined with `UNION ALL`, deduplicated, and ordered.
3. **Adaptive text branch** (merged branches plus a probe).
   - A capped count of text matches through the GIN index (`LIMIT 10001`) chooses the text branch's path.
   - With 10,000 matches or fewer, the matches are collected through the GIN index in a `MATERIALIZED` CTE, so the planner cannot walk the time index instead, and then sorted.
   - With more matches, the branch walks the time index and stops at 26.
4. **Family filter.** `event_type = ANY(list)`, against one `LATERAL` branch per type.

### Results

Median execution time:

| Case | OR, 1M | OR, 10M | Merged, 10M | **Adaptive, 1M** | **Adaptive, 10M** |
| --- | --- | --- | --- | --- | --- |
| Broad section term | 0.05 ms | 0.05 ms | 25.1 s | 1.0 ms | **1.1 ms** |
| Sparse IDs, no text match | 181 ms | 24.4 s | 22.7 s | 0.4 ms | **0.4 ms** |
| No match at all | | | | 0.13 ms | **0.12 ms** |
| Person | 3.8 ms | 52 ms | 51 ms | 3.7 ms | **49 ms** |
| Email | 0.08 ms | 0.13 ms | 373 ms | 0.17 ms | **0.2 ms** |
| Dense text | | | | 0.6 ms | **0.7 ms** |

- Probe (capped count of text matches): 0.03 to 3.9 ms at 1M, and 0.03 to 48 ms at 10M (person). The person case costs about 100 ms in all at 10M (probe plus rows), against a 300 ms budget.
- Planning: 1 to 2 ms for one query, 4 to 5 ms for merged or adaptive branches, 13 to 15 ms for merged branches at 10M.
- **Identity resolution:**
  - users by name: 0.2 to 0.3 ms;
  - sections by title or slug: 0.5 ms;
  - users by email prefix: 5 ms at 200,000 users, a sequential scan, because `users.email` has no general index.
- **Family filter:**

| Family | `ANY(list)`, 1M | `ANY(list)`, 10M | One branch per type, 1M |
| --- | --- | --- | --- |
| Dense | 0.02 ms | 0.02 ms | 83 ms |
| 10% | 0.04 ms | 0.03 ms | 161 ms |
| No events | 0.03 ms | 0.03 ms | 163 ms |

### Findings

- **The OR query is fast only when matches are dense.** With dense matches the planner walks `(inserted_at, id)` and stops at 26 rows. With sparse matches it reads the whole history: 181 ms at 1M and 24 s at 10M.
- **Merged branches fixed the ID branches, but not the text branch.** At 10M the planner walked the time index for a prefix term that matches nothing, because it cannot estimate prefix `tsquery` selectivity, and read every partition (25 s). At 1M the same query chose the GIN index.
- **The adaptive text branch removes the guess.** The probe's capped count, which the page needs anyway, tells the query which path is cheap: at most 10,000 rows to sort, or a dense match that the time index finds quickly. Every case stayed under 50 ms of execution at 10M.
- **Families use the planner's statistics.** With a literal list of types, the planner knows each type's frequency and picks well. A `LATERAL` branch per type hides the value from the planner, which then walked the time index and read every partition for a type with no events.
- **Generic plans are a risk.** The same blindness applies when a prepared statement switches to a generic plan, which plans without the values. The list and search queries must run with custom plans.

### Consequences for the implementation

- Text search runs the probe, then one of the two text paths, merged with one branch per resolved ID.
- Family and event filters use `event_type = ANY(list)`.
- The list and search queries run with custom plans.
- All of this lives in `Oli.Auditing.Browse`, whose documentation explains the paths and links to this file.

## Final benchmark (checkpoint E, 2026-12-07)

`test/support/audit_log_browse_benchmark.exs` runs the real `Oli.Auditing.browse_events/2` and `count_events/2` end to end (identity resolution, probe, rows, and capped count) on a disposable database, 20 rows per page, median of 5 runs after a warm-up. Machine load average was under 4 when the run started; nothing else ran during it. The data follows the checkpoint B mix, with 200,000 users.

### 1,000,000 rows (loaded in 43 s)

| Case | Rows query median (min-max) | Count median | Count |
| --- | --- | --- | --- |
| All history, first page | 1.0 ms (0.9-4.1) | 1.0 ms | {:at_least, 10000} |
| All history, last page under the cap | 2.2 ms (2.2-2.3) | 0.9 ms | {:at_least, 10000} |
| Oldest first | 0.9 ms (0.9-1.0) | 0.9 ms | {:at_least, 10000} |
| Last 30 days | 0.9 ms (0.9-1.1) | 1.1 ms | {:at_least, 10000} |
| One day two years ago | 0.7 ms (0.7-0.9) | 0.4 ms | {:exact, 548} |
| Family with 40% of events (student exceptions) | 1.7 ms (1.6-3.7) | 2.1 ms | {:at_least, 10000} |
| Family with 10% of events (learner intervention) | 2.4 ms (2.4-2.5) | 2.3 ms | {:at_least, 10000} |
| Family with no events (payments) | 2.1 ms (2.1-2.2) | 1.7 ms | {:exact, 0} |
| One event type | 2.3 ms (2.1-2.5) | 2.2 ms | {:at_least, 10000} |
| System actors | 2.5 ms (2.3-2.7) | 7.5 ms | {:at_least, 10000} |
| The largest section | 2.4 ms (2.3-2.5) | 2.0 ms | {:at_least, 10000} |
| A small section | 2.3 ms (2.0-2.6) | 1.5 ms | {:exact, 100} |
| One instructor | 1.9 ms (1.7-2.1) | 1.4 ms | {:exact, 5} |
| One affected learner | 1.8 ms (1.7-2.1) | 1.4 ms | {:exact, 5} |
| Largest section, last 30 days | 1.6 ms (1.6-2.0) | 1.0 ms | {:exact, 3361} |
| Search: broad section title (chemistry) | 10.6 ms (8.7-13.0) | 8.3 ms | {:at_least, 10000} |
| Search: person (jane lastname4242) | 15.7 ms (15.6-17.3) | 7.9 ms | {:exact, 25} |
| Search: email (user4242@school42.edu) | 24.4 ms (22.8-26.5) | 20.3 ms | {:exact, 10} |
| Search: dense text (jane) | 11.6 ms (11.0-12.8) | 8.1 ms | {:at_least, 10000} |
| Search: no match | 5.4 ms (5.4-6.9) | 3.8 ms | {:exact, 0} |
| Search: section slug (sections-4242) | 7.0 ms (6.9-8.8) | 4.2 ms | {:exact, 100} |
| Search with a family (jane, account) | 111.5 ms (106.6-131.8) | 57.0 ms | {:exact, 0} **over budget** |
| Search: chemistry, last page under the cap | 13.1 ms (12.2-13.8) | 7.1 ms | {:at_least, 10000} |
| Search: jane, last page under the cap | 16.6 ms (16.1-16.9) | 7.9 ms | {:at_least, 10000} |
### 10,000,000 rows (loaded in 466 s)

| Case | Rows query median (min-max) | Count median | Count |
| --- | --- | --- | --- |
| All history, first page | 2.2 ms (1.1-6.2) | 1.1 ms | {:at_least, 10000} |
| All history, last page under the cap | 2.8 ms (2.5-3.4) | 1.1 ms | {:at_least, 10000} |
| Oldest first | 1.1 ms (0.9-1.3) | 1.0 ms | {:at_least, 10000} |
| Last 30 days | 1.0 ms (0.9-1.5) | 1.1 ms | {:at_least, 10000} |
| One day two years ago | 0.7 ms (0.6-1.0) | 0.7 ms | {:exact, 5477} |
| Family with 40% of events (student exceptions) | 1.8 ms (1.7-4.1) | 1.8 ms | {:at_least, 10000} |
| Family with 10% of events (learner intervention) | 1.8 ms (1.8-2.0) | 1.9 ms | {:at_least, 10000} |
| Family with no events (payments) | 1.3 ms (1.3-1.5) | 1.5 ms | {:exact, 0} |
| One event type | 1.9 ms (1.8-2.1) | 1.6 ms | {:at_least, 10000} |
| System actors | 1.9 ms (1.7-2.1) | 9.1 ms | {:at_least, 10000} |
| The largest section | 1.7 ms (1.6-1.9) | 1.5 ms | {:at_least, 10000} |
| A small section | 1.6 ms (1.4-1.6) | 1.3 ms | {:exact, 1000} |
| One instructor | 1.7 ms (1.6-1.9) | 1.3 ms | {:exact, 50} |
| One affected learner | 1.7 ms (1.5-2.0) | 1.2 ms | {:exact, 50} |
| Largest section, last 30 days | 1.2 ms (1.2-1.7) | 1.1 ms | {:at_least, 10000} |
| Search: broad section title (chemistry) | 11.1 ms (8.1-13.1) | 7.2 ms | {:at_least, 10000} |
| Search: person (jane lastname4242) | 110.9 ms (108.5-113.2) | 55.2 ms | {:exact, 250} |
| Search: email (user4242@school42.edu) | 22.8 ms (22.1-25.3) | 18.8 ms | {:exact, 100} |
| Search: dense text (jane) | 10.9 ms (10.2-12.2) | 6.7 ms | {:at_least, 10000} |
| Search: no match | 4.9 ms (4.8-5.4) | 3.5 ms | {:exact, 0} |
| Search: section slug (sections-4242) | 6.4 ms (6.2-7.7) | 3.9 ms | {:exact, 1000} |
| Search with a family (jane, account) | 2284.7 ms (2004.7-3618.4) | 1083.4 ms | {:exact, 0} **over budget** |
| Search: chemistry, last page under the cap | 38.8 ms (36.8-40.9) | 6.6 ms | {:at_least, 10000} |
| Search: jane, last page under the cap | 15.7 ms (15.5-16.9) | 6.7 ms | {:at_least, 10000} |

### Reading

- Every list, filter, and family case stays under 10 ms at both volumes, and every count under 10 ms.
- Text search stays under 40 ms at 10M except the person search (111 ms rows, 55 ms count), within its 300 ms budget, and the case below.
- **Over budget: a dense term combined with a filter it does not overlap** ("jane" in the Account family, no results). 112 ms at 1M; 2.3 s rows and 1.1 s count at 10M. The term matches many events and the family holds many events, but none match both. The probe and the count each read every text match through the GIN index and discard them by type, and the few-matches path reads them again for its CTE. Walking the time index instead would read the whole history for nothing, so no plan reads less: one of the two large sides must be read.
- The last page under the cap with text stays under 40 ms at 10M; the deep-offset risk of section 7 of the design did not show in this data, where each person has few events.
- **Owner decision (2026-12-07):** the budget is relaxed for this case only. A dense term with a filter it never overlaps is rare, and 2.3 s at 10M is acceptable for it. No statement timeout is added.

## Benchmark after the local review (2026-12-09)

Run after the local review's changes: search words split on punctuation, the title match keeps its own limit, a search's names are resolved once, and the page's rows leave out `search_text`. Same data set and machine as the final benchmark, machine idle (load under 4, no tests running). Command: `MIX_ENV=test mix run --no-start test/support/audit_log_browse_benchmark.exs`.

The benchmark gained a LiveView phase on the same database, run after the query cases:

- **Data added:** a tenth of the volume copied from the catalog's examples (one per event, with snapshots, changes, and references) over the last 90 days, pointing at the generated accounts, projects, sections, and section resources (about 15,000), plus one operation of 50,000 events in the last hour. Totals: about 1.15M events at 1M, about 11.05M at 10M.
- **What each case runs:** what `OliWeb.Admin.AuditLogLive` runs for one URL, in its order. A new search resolves its names first. The rows then load with their display records, and the table renders to HTML while the capped count runs alongside. The operation sizes of the rows are counted last. Times are medians of 5 runs, measured from the start: when the rows, the total, and the operations would show. The browser and the socket are not measured.

### 1,000,000 rows (loaded in 52 s)

| Case | Rows query median (min-max) | Count median | Count |
| --- | --- | --- | --- |
| All history, first page | 1.0 ms (0.9-3.3) | 0.9 ms | {:at_least, 10000} |
| All history, last page under the cap | 2.2 ms (2.1-2.2) | 1.2 ms | {:at_least, 10000} |
| Oldest first | 0.8 ms (0.8-1.0) | 0.9 ms | {:at_least, 10000} |
| Last 30 days | 0.9 ms (0.9-1.1) | 1.2 ms | {:at_least, 10000} |
| One day two years ago | 0.7 ms (0.6-0.9) | 0.4 ms | {:exact, 547} |
| Family with 40% of events (student exceptions) | 1.6 ms (1.5-3.4) | 1.6 ms | {:at_least, 10000} |
| Family with 10% of events (learner intervention) | 1.6 ms (1.5-1.6) | 1.7 ms | {:at_least, 10000} |
| Family with no events (payments) | 1.5 ms (1.4-1.6) | 1.4 ms | {:exact, 0} |
| One event type | 2.1 ms (1.7-2.3) | 1.8 ms | {:at_least, 10000} |
| System actors | 2.1 ms (1.9-2.3) | 6.4 ms | {:at_least, 10000} |
| The largest section | 2.1 ms (2.0-2.2) | 1.7 ms | {:at_least, 10000} |
| A small section | 2.2 ms (2.0-2.4) | 1.4 ms | {:exact, 100} |
| One instructor | 1.6 ms (1.6-1.9) | 1.4 ms | {:exact, 5} |
| One affected learner | 1.8 ms (1.6-2.0) | 1.4 ms | {:exact, 5} |
| Largest section, last 30 days | 1.6 ms (1.6-2.0) | 1.0 ms | {:exact, 3349} |
| Search: broad section title (chemistry) | 10.8 ms (9.0-13.9) | 7.5 ms | {:at_least, 10000} |
| Search: person (jane lastname4242) | 15.3 ms (14.6-16.9) | 7.3 ms | {:exact, 25} |
| Search: email (user4242@school42.edu) | 22.3 ms (20.9-23.6) | 19.2 ms | {:exact, 10} |
| Search: dense text (jane) | 10.7 ms (9.8-11.9) | 7.2 ms | {:at_least, 10000} |
| Search: no match | 5.5 ms (5.2-6.2) | 3.6 ms | {:exact, 0} |
| Search: section slug (sections-4242) | 6.9 ms (5.9-7.9) | 3.7 ms | {:exact, 100} |
| Search with a family (jane, account) | 103.1 ms (100.3-105.1) | 53.2 ms | {:exact, 0} **over budget** |
| Search: chemistry, last page under the cap | 30.4 ms (29.2-33.8) | 7.1 ms | {:at_least, 10000} |
| Search: jane, last page under the cap | 15.5 ms (14.8-17.3) | 7.3 ms | {:at_least, 10000} |

#### LiveView page, 1,000,000 rows plus varied events (added in 9 s)

| Case | Rows shown | Total shown | Operations shown | Page HTML |
| --- | --- | --- | --- | --- |
| All history, first page (the 50,000-event operation) | 3.6 ms | 1.3 ms | 12.0 ms | 168 KiB |
| The 50,000-event operation | 4.4 ms | 2.0 ms | 12.9 ms | 168 KiB |
| Family: student exceptions | 6.7 ms | 2.7 ms | 17.0 ms | 168 KiB |
| The largest section | 6.5 ms | 2.6 ms | 16.7 ms | 168 KiB |
| One affected learner | 5.9 ms | 2.7 ms | 10.5 ms | 46 KiB |
| New search: jane | 26.6 ms | 10.0 ms | 38.5 ms | 165 KiB |
| Same search, next page (names reused) | 23.8 ms | 5.3 ms | 34.7 ms | 168 KiB |
| New search: chemistry | 14.0 ms | 7.3 ms | 23.1 ms | 169 KiB |
| New search: email (user4242@school42.edu) | 26.3 ms | 18.0 ms | 31.7 ms | 87 KiB |
| New search: no match | 5.6 ms | 4.1 ms | 5.8 ms | 5 KiB |
| Search jane, last page under the cap (names reused) | 38.5 ms | 5.2 ms | 47.7 ms | 168 KiB |

### 10,000,000 rows (loaded in 438 s)

| Case | Rows query median (min-max) | Count median | Count |
| --- | --- | --- | --- |
| All history, first page | 1.8 ms (1.7-5.0) | 1.3 ms | {:at_least, 10000} |
| All history, last page under the cap | 3.0 ms (2.8-3.3) | 1.4 ms | {:at_least, 10000} |
| Oldest first | 1.6 ms (1.5-1.8) | 1.2 ms | {:at_least, 10000} |
| Last 30 days | 1.8 ms (1.5-2.0) | 1.4 ms | {:at_least, 10000} |
| One day two years ago | 1.4 ms (1.2-1.7) | 0.8 ms | {:exact, 5476} |
| Family with 40% of events (student exceptions) | 2.3 ms (2.1-4.3) | 1.7 ms | {:at_least, 10000} |
| Family with 10% of events (learner intervention) | 2.1 ms (2.0-2.1) | 1.8 ms | {:at_least, 10000} |
| Family with no events (payments) | 1.6 ms (1.5-1.7) | 1.4 ms | {:exact, 0} |
| One event type | 2.1 ms (1.9-2.2) | 1.8 ms | {:at_least, 10000} |
| System actors | 2.2 ms (1.9-2.2) | 7.0 ms | {:at_least, 10000} |
| The largest section | 1.4 ms (1.3-1.7) | 1.7 ms | {:at_least, 10000} |
| A small section | 2.2 ms (1.9-2.2) | 1.5 ms | {:exact, 1000} |
| One instructor | 2.1 ms (2.1-2.4) | 1.4 ms | {:exact, 50} |
| One affected learner | 2.2 ms (2.0-2.4) | 1.4 ms | {:exact, 50} |
| Largest section, last 30 days | 1.6 ms (1.4-1.8) | 1.3 ms | {:at_least, 10000} |
| Search: broad section title (chemistry) | 9.6 ms (7.9-12.6) | 5.7 ms | {:at_least, 10000} |
| Search: person (jane lastname4242) | 111.4 ms (107.9-115.1) | 53.3 ms | {:exact, 250} |
| Search: email (user4242@school42.edu) | 22.4 ms (21.6-23.0) | 17.7 ms | {:exact, 100} |
| Search: dense text (jane) | 11.8 ms (10.7-12.2) | 6.5 ms | {:at_least, 10000} |
| Search: no match | 5.6 ms (4.9-6.4) | 3.4 ms | {:exact, 0} |
| Search: section slug (sections-4242) | 7.0 ms (6.5-8.1) | 3.9 ms | {:exact, 1000} |
| Search with a family (jane, account) | 2072.3 ms (1180.6-2598.9) | 827.6 ms | {:exact, 0} **over budget** |
| Search: chemistry, last page under the cap | 38.5 ms (33.4-40.3) | 5.0 ms | {:at_least, 10000} |
| Search: jane, last page under the cap | 15.9 ms (14.7-17.2) | 6.5 ms | {:at_least, 10000} |

#### LiveView page, 10,000,000 rows plus varied events (added in 61 s)

| Case | Rows shown | Total shown | Operations shown | Page HTML |
| --- | --- | --- | --- | --- |
| All history, first page (the 50,000-event operation) | 7.0 ms | 1.5 ms | 17.5 ms | 168 KiB |
| The 50,000-event operation | 7.4 ms | 2.6 ms | 18.6 ms | 168 KiB |
| Family: student exceptions | 9.9 ms | 4.0 ms | 24.7 ms | 168 KiB |
| The largest section | 8.3 ms | 3.3 ms | 21.6 ms | 168 KiB |
| One affected learner | 7.2 ms | 1.6 ms | 12.9 ms | 165 KiB |
| New search: jane | 19.9 ms | 7.1 ms | 29.5 ms | 165 KiB |
| Same search, next page (names reused) | 20.7 ms | 4.5 ms | 29.2 ms | 165 KiB |
| New search: chemistry | 13.7 ms | 5.8 ms | 22.1 ms | 169 KiB |
| New search: email (user4242@school42.edu) | 31.2 ms | 19.7 ms | 38.7 ms | 164 KiB |
| New search: no match | 5.6 ms | 4.6 ms | 5.8 ms | 5 KiB |
| Search jane, last page under the cap (names reused) | 39.1 ms | 5.0 ms | 48.7 ms | 169 KiB |

### Reading

- The query cases match the final benchmark: every list, filter, and family case stays under 10 ms at both volumes, and text search stays under 40 ms at 10M except the two cases already recorded (person search 111 ms, within budget; "jane" in the Account family 2.1 s, the accepted exception).
- The LiveView shows the rows within 40 ms at 10M in every case. A new search shows them in 20 to 31 ms, and the deepest search page in 39 ms. The total arrives before the rows in every case.
- **Operation sizes.** The first page, where every row belongs to the 50,000-event operation, shows its operations 10 ms after its rows (17.5 ms at 10M). **Owner decision (2026-12-09):** `operation_sizes/1` stays without a cap.
- **Page HTML.** A page of 20 rows renders about 165 KiB of HTML, mostly the icons and each row's help tooltip. The socket carries less, since LiveView sends a template's static parts once. Noted, not changed.

## Identity cap: 50 against 200 (review, 2026-12-14)

A review noted that a search matching more names than the cap covers an arbitrary subset of them, with no sign of it. The page now says so (`capped`), and the cap was measured at 200 against 50: the same benchmark, run twice back to back on the same machine (load average under 2), changing only `@limit` in `Oli.Auditing.Browse.Identities`.

| Case, 10,000,000 rows | Cap 50 | Cap 200 |
| --- | --- | --- |
| Search: broad section title (chemistry), rows | 10.1 ms | 12.1 ms |
| Search: broad section title (chemistry), count | 5.5 ms | 10.1 ms |
| Search: chemistry, last page under the cap | 33.7 ms | 121.8 ms |
| Search: dense text (jane) | 10.6 ms | 12.6 ms |
| Search: person (jane lastname4242) | 107.5 ms | 106.6 ms |
| Search with a family (jane, account) | 2,593.9 ms | 2,215.3 ms |
| LiveView, new search jane, rows shown | 20.2 ms | 23.0 ms |
| LiveView, new search chemistry, total shown | 6.4 ms | 11.0 ms |

- Cases without a search do not change. The cap-50 run matches the earlier benchmarks.
- Cost grows about linearly with the cap, about 0.6 ms per ID in the deepest page of a broad search. 200 stays within the 300 ms budget at 10M in every case except the accepted exception ("jane" in the Account family), which does not depend on the cap. By the same slope, about 400 would reach the budget.
- **Owner decision (2026-12-14):** the cap is 200. A larger cap still leaves common names past it ("jane" matches thousands of users), so the notice remains the answer for broad searches.
