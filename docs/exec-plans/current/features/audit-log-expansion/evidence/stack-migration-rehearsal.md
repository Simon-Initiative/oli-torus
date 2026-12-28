# Audit Log Migrations Rehearsal

Work item: `docs/exec-plans/current/features/audit-log-expansion`, recorded with phase 7 (MER-6117), the last PR of the stack. Storage baseline: `evidence/pr-01-storage.md`, which rehearses the partitioning migration alone.

The release runs four migrations together, in this order:

1. `20261030155349_migrate_audit_log_events_to_partitioned` partitions `audit_log_events` and converts its legacy rows to version 1.
2. `20261119193918_convert_settings_changes_to_audit_events` converts the assessment settings history to version 1 events and drops `settings_changes`.
3. `20261201204757_rename_learner_intervention_events_in_audit_checks` replaces the event names in two checks, which validates every version 2 row.
4. `20261203182252_rename_clickhouse_admin_operation_events` renames `clickhouse_admin_operation_initiated` to `clickhouse_schema_change_requested` on every row.

This rehearsal runs the four of them up, down, and up again, at production volume and ten times it, and checks the data after each direction.

All measurements come from disposable databases on a developer machine (PostgreSQL 14.19, Homebrew, Apple silicon, local SSD), created and dropped by the script, never `oli_dev` or `oli_ng_dev`. They show relative behavior and orders of magnitude, not production durations. Run on 2026-12-09 with the machine otherwise idle (load average about 2.5, no tests running).

## Reproduce

```bash
MIX_ENV=test mix run --no-start test/support/audit_log_stack_migration_rehearsal.exs
```

`AUDIT_STACK_REHEARSAL` lists the volumes as `legacy_events:settings_changes` pairs (default `6269:440000,62690:4400000`).

## Data set

- **Schema.** Every earlier migration of the repository builds the database, so the tables, foreign keys, indexes, and checks are the real ones.
- **Volumes.** Production on 2026-10-29 had 6,269 legacy audit events and a `settings_changes` history of about 440,000 rows (`evidence/pr-01-storage.md`). The second volume is ten times both: 62,690 events and 4,400,000 settings changes. No version 2 rows: the four migrations release together, before any is written.
- **Legacy events.** Spread from 2025-12-10 to 2026-10-29, with gaps between IDs and about 400 bytes of details each, as in the PR-01 rehearsal. One in 20 is a ClickHouse admin operation under its old name (313 and 3,134 rows).
- **Settings changes.** Spread from 2024-06-20 to 2026-10-29, with foreign keys to 500 real sections and 20,000 real resources. They have the shape the application wrote: always an account and a key. Their mix:
  - 90% instructors, 8% authors, and 2% another account type, which the conversion keeps in `details` for the rollback;
  - one in eight is a password change;
  - one in a hundred has no resource.

## Checks

Each run passes all 16 checks:

- **After each `up`:**
  - `audit_log_events` is partitioned and `settings_changes` is gone;
  - every legacy event and every settings change is exactly one version 1 row;
  - every ClickHouse admin operation has the new name, and none keeps the old one;
  - no converted password change stores a value;
  - both learner checks name the new events and are validated.
- **After the `down`:**
  - `audit_log_events` is a plain table again and `settings_changes` is back;
  - the legacy events are identical to the original (checksum over every column), with the old ClickHouse name;
  - the settings changes are identical to the original (checksum over every column but `updated_at`, which the rollback sets to `inserted_at`), with password values as the documented `[redacted]`.

## Results

"Longest concurrent read" is the longest wait of a `SELECT` on `audit_log_events`, repeated every 10 ms on a separate connection while the step runs.

### Production volume: 6,269 legacy events, 440,000 settings changes

| Step | Migration | Duration | WAL | Longest concurrent read |
| --- | --- | --- | --- | --- |
| up | 20261030155349 | 0.57 s | 11 MB | 472 ms |
| up | 20261119193918 | 14.38 s | 580 MB | 9 ms |
| up | 20261201204757 | 0.10 s | 0 MB | 65 ms |
| up | 20261203182252 | 0.03 s | 3 MB | 4 ms |
| down | 20261203182252 | 0.03 s | 0 MB | 4 ms |
| down | 20261201204757 | 0.09 s | 0 MB | 67 ms |
| down | 20261119193918 | 6.04 s | 209 MB | 4 ms |
| down | 20261030155349 | 0.28 s | 13 MB | 174 ms |
| up | 20261030155349 | 0.47 s | 11 MB | 369 ms |
| up | 20261119193918 | 14.68 s | 581 MB | 14 ms |
| up | 20261201204757 | 0.09 s | 0 MB | 65 ms |
| up | 20261203182252 | 0.06 s | 5 MB | 3 ms |

`audit_log_events` after the last step, with indexes: 318 MB.

### Ten times production: 62,690 legacy events, 4,400,000 settings changes

| Step | Migration | Duration | WAL | Longest concurrent read |
| --- | --- | --- | --- | --- |
| up | 20261030155349 | 6.79 s | 102 MB | 6,689 ms |
| up | 20261119193918 | 122.35 s | 6,040 MB | 220 ms |
| up | 20261201204757 | 0.95 s | 0 MB | 900 ms |
| up | 20261203182252 | 2.39 s | 58 MB | 12 ms |
| down | 20261203182252 | 0.12 s | 5 MB | 4 ms |
| down | 20261201204757 | 0.67 s | 0 MB | 630 ms |
| down | 20261119193918 | 77.90 s | 2,602 MB | 17 ms |
| down | 20261030155349 | 4.18 s | 137 MB | 3,790 ms |
| up | 20261030155349 | 3.65 s | 102 MB | 3,550 ms |
| up | 20261119193918 | 123.91 s | 6,038 MB | 159 ms |
| up | 20261201204757 | 1.00 s | 0 MB | 950 ms |
| up | 20261203182252 | 1.92 s | 59 MB | 11 ms |

`audit_log_events` after the last step, with indexes: 3,037 MB.

## Reading

- **The four migrations work together in both directions.** Up, down, and up again pass every data check at both volumes. The rollback restores both legacy tables exactly, except password values, which are not recoverable by design.
- **Production volume.** The four take about 15 seconds up and about 6.5 seconds down. The settings conversion takes almost all of it: about 14 seconds and 580 MB of WAL up.
- **Ten times production.** About 2 minutes 13 seconds up and about 1 minute 23 seconds down, with about 6 GB of WAL from the settings conversion. The conversion grows linearly with the history; the other three stay under 7 seconds.
- **Reads.** Two steps hold a lock that blocks reads of `audit_log_events` for the whole step:
  - the partitioning migration, which holds `ACCESS EXCLUSIVE` from start to swap (0.5 seconds at production volume, as in `evidence/pr-01-storage.md`);
  - the learner checks, which validate every row while the table is locked (65 ms at production volume).

  The settings conversion only inserts, so reads go on while it runs. The ClickHouse rename updates rows in place, which blocks no read. The deployment already stops the application before migrating.
- **WAL.** The settings conversion writes about 1.3 KB of WAL per history row up (index entries, the search vector, and full-page writes included). At production volume that is 580 MB, which replicas and backups must absorb during the release.

## Limitation

The application wrote every `settings_changes` row with an account and a key (`Oli.Delivery.Settings.AssessmentSettings`, `user_id: user.id`, `key: Atom.to_string(key)`), and none of the 661 rows converted in a local development database lacked either. Two shapes the application never wrote do not come back as they were after a rollback:

- a row without `user_id` comes back without its `user_type`;
- a row without `key` comes back without its values.

Both are documented in the migration's moduledoc. The rehearsal loads only the shapes the application wrote. An earlier run that included both shapes failed its rollback check on exactly those rows and passed on every other row.
