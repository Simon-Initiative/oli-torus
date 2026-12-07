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
