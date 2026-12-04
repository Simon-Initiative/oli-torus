# Operations

## Observability

Torus relies on standard Phoenix and Elixir operational signals plus application-specific telemetry.

- logging is part of the normal operational workflow, with logger truncation and structured runtime output used to keep logs useful and bounded
- telemetry events are emitted across core runtime paths and are used to support operational visibility
- Phoenix LiveDashboard is available in development-oriented environments for runtime inspection
- AppSignal is the main APM and error-monitoring integration used for production-oriented observability

## Performance

Performance-sensitive work should be observable through telemetry and APM rather than guessed at after the fact.

- use telemetry and AppSignal to inspect latency, error, and background-processing behavior
- prefer existing caches, aggregated data paths, and scoped feature rollout strategies when introducing operationally risky changes

## Rollout

Rollout is primarily controlled through normal deployment flow plus selective feature enablement where appropriate.

- scoped feature flags are available for staged rollout and controlled exposure
- GitHub Actions drives CI and deployment packaging
- merged `master` changes flow to the test environment through the normal deployment pipeline
- tagged releases drive production deployment

## LKT-AOA Proficiency

LKT-AOA incorporates each evaluated response into the attempt count and decayed
success/failure state before calculating the prediction added to its running
average. The current response therefore affects proficiency immediately.
Direct objectives require three attempts on that objective; page/container/course
scopes require three attempts in total. Parent objectives require at least one
sub-objective with three attempts. Once eligible, the parent's score includes all
available sub-objective states, weighted by their attempt counts.

| Environment variable | Default | Constraint |
| --- | --- | --- |
| `LKT_AOA_LOW_MEDIUM_CUTOFF` | `40` | Finite percentage from 0 through 100 |
| `LKT_AOA_MEDIUM_HIGH_CUTOFF` | `70` | Finite percentage from 0 through 100, greater than the lower cutoff |

These settings are loaded by `config/runtime.exs` at startup; restart the
application after changing them. Invalid settings prevent startup. Internal
probabilities use the corresponding 0–1 values. Low is below the lower cutoff,
Medium includes both cutoffs, and High is above the upper cutoff. Fresh learner,
parent, page, container, course, and class-distribution reads use these settings.
The legacy model and confidence buckets retain their existing 0.4/0.8 boundaries.

No historical recalculation is needed: this transition change precedes the first
release of LKT-AOA.

## Proficiency Confidence

LKT-AOA confidence uses the Hill curve `n^s / (n^s + m^s)`, where `n` is the
number of unique activity parts attempted for the learner/objective, `m` is the
midpoint (confidence 0.5), and `s` controls steepness. Repeated attempts on the
same part do not increase `n`.

| Environment variable | Default | Constraint |
| --- | --- | --- |
| `PROFICIENCY_CONFIDENCE_MIDPOINT` | `5.0` | Finite and greater than zero |
| `PROFICIENCY_CONFIDENCE_STEEPNESS` | `3.0` | Finite and greater than zero |

These settings are loaded at startup; restart the application after changing them.
They replace the exponential curve's `LKT_AOA_CONFIDENCE_SATURATION` setting,
which is no longer used. The Low/Medium/High thresholds remain 0.4 and 0.8;
the defaults first reach Medium at 5 unique parts and High at 8.

Confidence is calculated on read from the persisted unique-part count, before
parent or class aggregation. No confidence value is stored in `learning_states`.
After a restart, fresh reads use the new settings for existing learners without
a backfill or another attempt; already-loaded dashboard views need refreshing.

Deploy the confidence-column removal with the corresponding application version;
older versions still reference that column. Stop older instances before applying
the migration. For rollback, restore the column before starting the older version;
the down migration reconstructs confidence using the active Hill parameters.

## Canonical References

- Deployment process: `guides/process/deployment.md`
- Development and integration branch process: `guides/process/development.md`
- Development and QA PR approvals: `guides/process/pull-request-approvals.md`
- PR review labels workflow: `guides/process/pull-request-review-labels.md`
- feature rollout and scoped flags: `docs/design-docs/scoped_feature_flags.md`
- experiment reward-handoff monitoring: `docs/runbooks/appsignal/experiment-reward-handoff.md`
- runtime configuration: `config/runtime.exs`

## GenAI health, capacity and rollout

Configuration/transport semantics: `docs/design-docs/genai.md`. The initial migration
`20261027183342_add_genai_providers_and_tier_capacity` creates exactly
one **OpenAI production** Provider, copies the lowest-ID keyed model's encrypted
credentials and endpoint, and links every existing model. It removes model-level
credentials, adapter and endpoint columns; old routing-policy columns remain. Missing initial keys and heterogeneous adapters/endpoints
require an explicit administrative audit, not guessed credentials or automatic
Provider splitting. Existing same-Provider backups require reassignment.

### Node settings and diagnosis

| Environment | Default | Meaning |
| --- | --- | --- |
| `GENAI_ROUTING_PRIMARY_ONLY` | false | Emergency primary-only routing; bypasses health, tier selection and backup retries |
| `GENAI_HEALTH_CHECKS_ENABLED` | true | Probes/observed gating only; capacity and administrative enablement remain |
| `GENAI_PROBE_INTERVAL_MS` | 180000 | Regular and unavailable recovery interval |
| `GENAI_PROBE_FAILURE_INTERVAL_MS` | 30000 | Suspected failure interval |
| `GENAI_PROBE_DEADLINE_MS` | 10000 | Total synthetic inference deadline |
| `GENAI_PROBE_FAILURE_THRESHOLD` | 3 | Consecutive probe failures to mark unavailable |
| `GENAI_PROBE_RECOVERY_THRESHOLD` | 2 | Consecutive probe successes to recover |
| `GENAI_MAX_CONCURRENT_PROBES` | 4 | Maximum probe tasks per node |

All positive integers are startup configuration; invalid values fail startup rather
than silently disabling safety. Provider policy fields override individual defaults.
Restart to change environment settings. Unknown startup health is eligible only for
structurally valid configuration; stale previously available health is ineligible
after two regular intervals plus deadline. Administrative disablement is distinct
from disabling checks. Request failures never accelerate or mutate probes.

Use authorized GenAI administration to inspect each node's state. For release-console
diagnostics, `Oli.GenAI.Runtime.snapshot()` is credential-free and
`Oli.GenAI.PoolManager.snapshot()` reports current and retiring real pools. Do not dump
`Runtime.routing_configuration/2`, `administrative_configuration/2`, schemas,
changesets, or connection structures into logs; these internal inputs contain secrets.
`Oli.GenAI.Operations.audit()` returns a secret-free persistent audit. `mix oli.genai.audit`
starts the application normally; background probes may run. Use
`GENAI_HEALTH_CHECKS_ENABLED=false mix oli.genai.audit` for probe-free maintenance.

Capacity is per node. Review the sum of configured tier capacities multiplied by
application node count, plus separate probes (one per Provider) and administrative
capacity (four per Provider/resolved origin). Retiring generations temporarily add
connections after resize/endpoint changes. These are connection limits, not global
upstream request/token quotas. Do not use in-place Hackney shrink: fresh generations
become current immediately while old bounded work finishes.

### Staged cutover with deployment controls

1. Preserve an immutable pre-redesign release and a recoverable database backup.
   Stop old nodes before applying the migration; mixed-version operation is unsupported.
2. Apply the migration before any new node starts. It copies credentials to Provider
   and removes API key columns from registered models. Never roll down the schema
   while a new node or administrative maintenance process is running.
3. Start the new release as a canary **excluded from production ingress**. It can run
   independent probes and reconcile actual pools while receiving no ordinary production
   inference. This deployment state supplies observe-first behavior without a new
   scoped routing flag. `Runtime.snapshot().observe_only` remains false because the
   code is capable of routing; ingress exclusion is the control. Restrict direct canary
   access to operators and use explicit administrative test calls.
4. Run the persistent audit and resolve every missing Provider/key, incompatible adapter,
   invalid primary/secondary/backup relationship. Confirm
   Provider ownership, endpoints, node allocations and upstream quotas.
   Claude inference is unsupported; it cannot fall back to the removed legacy adapter.
5. Observe selected probe models, thresholds, failure/recovery, next checks and last
   success on every canary. Test credentials with tiny real inference and a bounded
   streaming request. Verify primary-full selects secondary, both-full busy, backup
   only for outage/eligible pre-output failure, and transport cleanup after cancellation.
   Native checkout timeouts must be local busy, with no health change or second selection.
6. In a production-like test environment, saturate production while probes continue,
   induce main outage and recovery during a backup stream, rotate configuration and
   lower capacity while streams remain active, and confirm retiring work clears.
   The automated local TCP/Hackney suite covers these transitions; it does not replace
   environment-specific connectivity/quota checks or authorize a production outage.
7. Route a limited share of ordinary traffic to verified new canaries, observing per-node
   health, busy/timeouts, request interruption, backup use and retiring pools. Increase
   traffic only while these gates remain satisfactory. Old breaker/counter processes disappear
   with old-node termination; the new release does not supervise them. The primary-only
   emergency override is available as described below. Never use health-check disablement
   to bypass capacity during rollout.

### Emergency primary-only routing

Set `GENAI_ROUTING_PRIMARY_ONLY=true` and restart every serving node. Setting it to
`false` and restarting restores normal dynamic routing. Accepted boolean values are
`true/false`, `1/0`, `on/off`, and `yes/no` (case insensitive).

Primary-only requests read the current primary model and Provider directly from the
database. They ignore secondary/backup configuration, observed health and the routing
cache, and never retry against backup. An independent pool manager reuses the normal
Hackney transport, bounded by each ServiceConfig's `primary_pool_capacity`; it does
not depend on normal tier reconciliation. Provider disablement, credentials,
inference deadlines and stream cancellation still apply. The database and primary
Provider must remain available. Existing requests keep their selected transport;
backup selection is blocked as soon as the override is active.

Startup logs warn when enabled, router decisions report `kill_switch_primary_only`,
and `Oli.GenAI.Diagnostics.snapshot().primary_only` reports the effective node mode.
For an immediate console override without restarting, use
`Application.put_env(:oli, :genai_routing_primary_only, true)` on **each** serving node;
also update deployment environment settings so the override survives restarts.
Health probes continue independently; use `GENAI_HEALTH_CHECKS_ENABLED=false` as well
if probes need to stop. Explicit per-model administrative tests retain their own pools.

### Rollback

Older releases that read credentials from registered models are unsupported. To return
to such a release, stop the new processes and restore the pre-migration database backup
together with the matching release. The migration's `down/0` restores the model key
and connection columns empty; it does not copy Provider settings back into models.

## Payment code batches

The migration `20261201193540_add_payment_code_batches` creates `payment_code_batches`,
adds `payments.payment_code_batch_id` and `payments.code_enabled`, and puts every existing
payment code into one "Legacy Codes" batch for the template (blueprint section) that owns
it. A code whose payment section is a template belongs to that template. A code whose
payment section is not a template (for example, a course section after an enrollment
transfer) belongs to the template that an approved mapping in the
`PAYMENT_CODE_TEMPLATE_MAPPINGS` environment variable names for it; a mapping applies only
while its payment still has the section and generation date written in it, so mappings
written for another database are ignored. The migration then checks that no code is left
without a batch, that every payment row and its existing columns are unchanged, and that
each template has exactly one non-empty legacy batch, and adds the constraint
`payments_code_requires_batch` (a payment with a code must belong to a batch).

`PAYMENT_CODE_TEMPLATE_MAPPINGS` is read by the process that applies the migration. Unset,
empty or `[]` means no mappings. Otherwise it is a JSON array of objects with exactly
`payment_id`, `section_id`, `generation_date` (`"YYYY-MM-DD HH:MM:SS"`, or with a `T` between
the date and the time) and `template_id`,
such as `[{"payment_id": 101, "section_id": 20, "generation_date": "2025-01-24 15:29:18",
"template_id": 7}]`. A value that is not such an array, or that maps a payment twice,
aborts the migration before it changes anything.

Everything runs in one transaction. A failed check, an error or a timeout rolls the whole
migration back: no table, column or batch remains, and the migration is not recorded as
applied.

### Deployment

Older releases cannot run on the migrated schema: they create codes without a batch, which
the new constraint rejects, and their template code transfer moves codes without their
batches. Stop older instances before applying the migration; mixed-version operation is
unsupported. This applies to every environment that runs the migration. Merging to `master`
starts the automatic deployment to the test server (`guides/process/deployment.md`,
`.github/workflows/auto-deploy.yml`): before the PR lands, confirm that this deployment stops
older instances before it migrates, or disable it for that merge (the `AUTO_DEPLOY_ENABLED`
Actions variable), deploy the test server by the steps below, and enable it again.

1. Keep a recoverable database backup and the previous release.
2. Run the orphan codes query below. If it returns no rows, no code needs a mapping: leave
   `PAYMENT_CODE_TEMPLATE_MAPPINGS` unset. Otherwise each row is a code the migration cannot
   assign by itself, and it needs an owner approved by the people responsible for that data
   before deploying. `same_second_templates` lists the templates that have codes generated in
   the same second; `suggested_mapping` is filled only when exactly one template does, and it
   is evidence, not an approval. Build the variable's value as a JSON array of the approved
   mappings, run the preflight query below with that value, and confirm it returns no rows.
   A row whose `section_id` or `generation_date` is empty cannot get a mapping: a mapping
   needs both values, and the query suggests none for it. Such a payment comes only from a
   manual change or old data; its row has to be repaired by the people responsible for that
   data before the migration can apply, and until then the migration stops and names it.
3. Stop every instance of the older release.
4. Run the preflight again with the same value (an enrollment transfer made before step 3 can
   add a code); it must still return no rows. Apply the migration (the release's
   `bin/migrate`, with `PAYMENT_CODE_TEMPLATE_MAPPINGS` set to that value when there are
   mappings), then run the invariant query below. It must return no rows.
5. Start the new release.

The migration starts with `SET LOCAL lock_timeout = '5s'` and
`SET LOCAL statement_timeout = '60s'`. Both apply to the migration's own statements, and
either one rolls the whole migration back, so nothing has changed when it fires:

- A lock timeout (`lock_not_available`) means another session holds a lock the migration
  needs, such as an instance that is still running or a long transaction; the migration
  fails after 5 seconds instead of queueing every `payments` query behind it. Find that
  session in `pg_stat_activity`, stop it, and apply the migration again.
- A statement timeout (`query_canceled`) means one statement ran for more than 60 seconds.
  Do not end other sessions to work around it; find out why the statement is slow before
  applying the migration again.

Orphan codes query, before stopping the older release (read-only):

```sql
WITH template_codes AS (
  SELECT sibling.generation_date, sibling.section_id AS template_id, count(*) AS codes
    FROM payments sibling
    JOIN sections t ON t.id = sibling.section_id AND t.type = 'blueprint'
   WHERE sibling.code IS NOT NULL
   GROUP BY sibling.generation_date, sibling.section_id
), same_second AS (
  SELECT generation_date,
         count(*) AS template_count,
         min(template_id) AS only_template_id,
         json_agg(json_build_object('template_id', template_id, 'codes', codes)
                  ORDER BY template_id) AS templates
    FROM template_codes
   GROUP BY generation_date
)
SELECT p.id AS payment_id,
       p.section_id,
       p.generation_date,
       course.blueprint_id AS course_blueprint_id,
       coalesce(c.templates, '[]') AS same_second_templates,
       CASE WHEN c.template_count = 1 AND p.section_id IS NOT NULL THEN
         json_build_object('payment_id', p.id,
                           'section_id', p.section_id,
                           'generation_date', p.generation_date,
                           'template_id', c.only_template_id)
       END AS suggested_mapping
  FROM payments p
  LEFT JOIN sections course ON course.id = p.section_id
  LEFT JOIN same_second c ON c.generation_date = p.generation_date
 WHERE p.code IS NOT NULL
   AND NOT EXISTS (SELECT 1 FROM sections s WHERE s.id = p.section_id AND s.type = 'blueprint')
 ORDER BY p.id;
```

Preflight, before stopping the older release and again before applying the migration
(read-only). Replace `[]` with the variable's value when there are mappings; with `[]` it
lists every code that needs one. No rows means every code has an owner; it does not check the
value's format, which the migration validates (an extra key, a repeated key or a payment
mapped twice passes the preflight and aborts the migration):

```sql
WITH m AS (
  SELECT *
    FROM jsonb_to_recordset(CAST('[]' AS jsonb))
         AS m(payment_id bigint, section_id bigint, generation_date timestamp, template_id bigint)
)
SELECT p.id, p.section_id, p.generation_date
  FROM payments p
 WHERE p.code IS NOT NULL
   AND NOT EXISTS (SELECT 1 FROM sections s WHERE s.id = p.section_id AND s.type = 'blueprint')
   AND NOT EXISTS (SELECT 1
                     FROM m
                     JOIN sections t ON t.id = m.template_id AND t.type = 'blueprint'
                    WHERE m.payment_id = p.id
                      AND m.section_id = p.section_id
                      AND m.generation_date = p.generation_date)
 ORDER BY p.id;
```

Invariant, after the migration:

```sql
SELECT 'code payment without a batch' AS problem, p.id
  FROM payments p
 WHERE p.code IS NOT NULL AND p.payment_code_batch_id IS NULL
UNION ALL
SELECT 'constraint payments_code_requires_batch missing or not validated', NULL
 WHERE NOT EXISTS (SELECT 1
                     FROM pg_constraint
                    WHERE conrelid = 'payments'::regclass
                      AND conname = 'payments_code_requires_batch'
                      AND convalidated)
UNION ALL
SELECT 'legacy batch without payments', b.id
  FROM payment_code_batches b
 WHERE b.source = 'legacy'
   AND NOT EXISTS (SELECT 1 FROM payments p WHERE p.payment_code_batch_id = b.id)
UNION ALL
SELECT 'template with more than one legacy batch', b.section_id
  FROM payment_code_batches b
 WHERE b.source = 'legacy'
 GROUP BY b.section_id
HAVING count(*) > 1
UNION ALL
SELECT 'legacy batch not owned by a template', b.id
  FROM payment_code_batches b
  LEFT JOIN sections s ON s.id = b.section_id
 WHERE b.source = 'legacy'
   AND s.type IS DISTINCT FROM 'blueprint';
```

### Rollback

A routine rollback keeps the migrated schema and its batches: stop the new release and start
the older one on the migrated schema, without rolling the migration back. The older release
writes payment codes as it did before batches existed, so on this schema:

- Creating codes (browser, API, create and download) fails: the older release writes a code
  without a batch, and `payments_code_requires_batch` rejects it.
- A template code transfer would move the codes without their batches, leaving a batch on one
  template and its codes on another, and the older release does not refuse a transfer request
  (the project's transfer setting only hides the action). Start the older release only with a
  patch that refuses template code transfers and keeps the payment admin checks (last item).
- Enrollment transfers and code redemption work as before. The older release ignores
  `code_enabled`; nothing in this release sets it to false.
- The older release lets any signed-in author, admin or not, open a template's payments page
  and download its existing codes: the admin checks on those routes came with this release
  (`OliWeb.Products.PaymentsView` mounts with `:ensure_admin`, and the two code download routes
  pipe through `:require_authenticated_admin`). The patch must keep those checks, or the payment
  routes must be blocked while the older release runs.

Rolling the migration back is a destructive rollback for rehearsals and development, not for
routine recovery. Stop the new release and roll the migration back before starting the older
one: `bin/oli eval 'Oli.Release.rollback(Oli.Repo, 20261201193540)'`. Its `down/0` drops the
constraint, the two payment columns and the batch table, and leaves the existing payment
columns as they are. What only the dropped schema records is lost: each code's batch; each
batch's name, source, creator and creation time; the template that owns a code whose payment
an enrollment transfer moved to a course section; and `code_enabled`, so a disabled code is
redeemable again under the older release. Applying the migration again later aborts on every
code whose payment section is not a template and is not covered by
`PAYMENT_CODE_TEMPLATE_MAPPINGS` (the preflight lists them); repeat step 2 before applying it
again.
