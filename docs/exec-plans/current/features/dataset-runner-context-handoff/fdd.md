# Torus integration with Dataset Runner

**Proposed design for review**

[PRD](prd.md) · [Canonical requirements](requirements.yml)

## Integration boundary

Keep the Datasets workspace, job history and filters, and details route. `Oli.Analytics.Datasets` owns submission, recovery, status transitions, and artifact access. Extend the existing EMR adapter and add a Runner adapter for typed requests and status responses. Dispatch through the deployment’s configured provider. Both adapters use the existing Torus HTTP boundary. Use provider-specific ExAws settings for artifact access.

The current Torus code inserts the job after staging and submission. It reads artifacts from the current EMR context bucket and joins poll results by remote run ID alone. The Runner source already implements idempotent acceptance and direct status lookup. Its exporter reads `contexts/<output_id>.json` from the results bucket, and the Runner CLI checks that manifest entries resolve to the expected numbered chunk keys before signing them. These interfaces allow Torus to adopt the same object layout and recover acceptance through the existing Runner API.

Torus references are the [dataset lifecycle](../../../../../lib/oli/analytics/datasets.ex), [job schema](../../../../../lib/oli/analytics/datasets/dataset_job.ex), [EMR adapter](../../../../../lib/oli/analytics/datasets/emr_serverless.ex), [export presets](../../../../../lib/oli_web/live/workspaces/course_author/datasets/job_shortcuts.ex), and [xAPI uploader](../../../../../lib/oli/analytics/xapi/s3_uploader.ex). Runner references in the sibling `dataset-runner` checkout are `src/dataset_runner/jobs/job_request.gleam`, `src/dataset_runner_web/controllers/jobs/jobs_json.gleam`, and `scripts/dataset_job.py`.

## Configuration and job identity

Rename `EMR_DATASET_ENABLED` to `DATASET_ENABLED`. Use `DATASET_ENABLED` as the sole admission flag for both providers and default to disabled when it is unset. Rename the setting in deployment configuration when deploying the updated release. Add an entry to [CHANGELOG.md](../../../../../CHANGELOG.md) documenting the rename and its application to both providers. Add `DATASET_PROVIDER`, defaulting to `AWS_EMR`, with `OLI_DATASET_RUNNER` as the opt-in value. The provider setting selects the deployment backend. Disabling admission leaves recovery and polling running while the deployment stays on that backend.

Proposed settings for the first Runner backend:

| Settings | Purpose |
| --- | --- |
| `DATASET_RUNNER_API_URL`, `DATASET_RUNNER_API_TOKEN` | Private API base URL and bearer secret |
| `DATASET_RUNNER_SOURCE_BUCKET`, `DATASET_RUNNER_RESULTS_BUCKET`, `DATASET_RUNNER_CHUNK_CEILING` | Runner-approved buckets and operator-configured chunk ceiling |
| `DATASET_RUNNER_S3_ENDPOINT`, `DATASET_RUNNER_S3_REGION`, `DATASET_RUNNER_S3_ACCESS_KEY_ID`, `DATASET_RUNNER_S3_SECRET_ACCESS_KEY` | Private, path-style MinIO access for Torus staging and manifest reads |
| `DATASET_RUNNER_MANIFEST_ENDPOINT`, `DATASET_RUNNER_DOWNLOAD_ENDPOINT` | Optional path-style base used by the exporter in manifest references, and required browser-reachable HTTPS base used for signing |

Resolve credentials from runtime configuration. Treat a change to the execution or storage destination for active work as a provider switch. Apply storage overrides per operation and preserve Torus's shared S3 settings. Invalid or missing Runner configuration produces an actionable error.

Keep the database primary key for Torus routes, `job_id` as the output ID, `job_run_id` as the provider-issued ID, and `application_id` for EMR. Add the request ID and durable submission fields. Derive lookup and output keys from the persisted output ID. Match EMR responses within each application and apply database updates by Torus row ID. Preserve EMR's use of its output ID as its client token and generate separate UUIDs for Runner request and output IDs.

Existing rows keep their IDs, application IDs, statuses, and timestamps. They continue to use the existing AWS configuration on deployments that stay on EMR. Existing active EMR rows with remote IDs can keep polling. Test the additive migration and its down path on disposable data.

### Changing providers

A deployment normally selects its dataset provider during setup and keeps it for the life of the deployment. If a provider change is required, follow the maintenance procedure below. During implementation, include this procedure in the operator runbook.

Drain and gracefully stop all Torus web and worker instances using the deployment's normal maintenance controls. While Torus is stopped and before changing `DATASET_PROVIDER`, run the following SQL against its PostgreSQL database.

```sql
UPDATE dataset_jobs
SET status = 'failed',
    finished_on = CURRENT_TIMESTAMP,
    updated_at = CURRENT_TIMESTAMP
WHERE status IN ('submitted', 'pending', 'scheduled', 'running', 'cancelling', 'queued')
RETURNING id, job_id, status, finished_on;
```

Commit the update if running inside an explicit transaction. Verify a second run returns zero rows. Apply the new provider setting consistently across nodes and start Torus. Use the same steps when switching back.

These administrative failures bypass the application lifecycle, so they have no stored provider-change reason or completion email. Work already accepted remotely can finish under the previous service's own lifecycle. Completed rows stay in history. If their artifacts are absent from the newly configured storage, details show the existing fetch-error state and links may return 404.

## Export preparation and durable submission

At the existing create action, revalidate the project and selected sections against the current author. Enforce the existing active-job limit during reservation, serializing the check and insert for the same author and project and preserving the admin exception. Resolve required-survey resource IDs in Torus and reject a selection with none. Validate and deduplicate admin-selected notification addresses server-side and persist them with the job. Reuse existing ignored-student calculation and lookup SQL. Build the lookup with the user map only for an authorized non-anonymized export.

Reuse `JobConfig` and the preset mappings through preprocessing. For Runner, send the saved IDs, buckets, section/project IDs, anonymization and ignored-student IDs in the request. For CSV, translate the existing event, subtype, page-ID, and exclusion values to `event_type`, `sub_types`, `page_ids`, and `exclude_fields`. For Datashop, send `format: datashop` and omit the CSV-only fields. The operator caps the effective chunk size by setting Torus’s `DATASET_RUNNER_CHUNK_CEILING` to match Runner’s `DATASET_CHUNK_CEILING`. Torus sends the smaller of the export’s effective chunk size and the configured ceiling. Verify that the two settings agree before enabling Runner. Validate request size and list limits before staging. Preserve the existing EMR argument builder, application discovery, signing, and chunk sizes.

1. Prepare the export locally and persist a pending intent before staging or remote submission. Store the encoded lookup snapshot and its SHA-256 digest, and the stable submission inputs, including the source and results buckets. Keep the snapshot in a temporary nullable field on the job row so the database commit covers both intent and bytes. Restrict access to it as student data. For EMR, bind the discovered application and persist the complete request body before the first POST, including execution role, entry point, Spark parameters, and log URI. Discovery is read-only and runs after the initial intent commit.
2. Stage the saved bytes at the derived context key using a conditional create. If the key already exists, verify the existing bytes against the stored digest and continue on a match. Leave a mismatched object intact and surface a conflict. A storage failure blocks POST. Clear the pending byte snapshot after durable acceptance or definitive abandonment, preserving the digest for verification.
3. Use the existing periodic Oban dataset worker to recover pending submissions and poll accepted jobs. The initial create path may trigger the worker after commit for prompt pickup. Use bounded work per tick and retry transient errors with backoff. Replay the original request and lookup on the configured backend after a lost response or failed receipt write. Runner returns a committed receipt on HTTP 202 or 200. Verify its output ID, record its generated ID, and apply its state in the same transaction. On EMR use the stored token, application, region, and body on every attempt.
4. Configuration, request validation, and identity conflicts need an actionable job error. Treat ambiguous transport failures, malformed acceptance responses, and remote outages as pending reconciliation. If automatic replay reaches the provider's qualified idempotency horizon, stop replaying and retain the row for operator reconciliation. A fresh export reserves fresh IDs and follows the existing authorization and admission checks.

Keeping a temporary snapshot in PostgreSQL costs an additional write and briefly duplicates private data. It closes the gap between reserving the job and staging the original lookup, including a crash before the first upload. Use the staging workload to bound snapshot size and replay volume. Retain unresolved intents and their snapshots only for the supported recovery period, with an explicit operator disposition when acceptance remains uncertain.

### xAPI input routing

The current uploader writes to `S3_XAPI_BUCKET_NAME` through the configured Torus AWS client. Runner reads the configured source bucket under `section/`. Verify the storage namespace as well as the bucket name. A deployment already writing matching bundles to the approved source can read them directly. Where AWS exports and Runner use different stores, provision a deployment-level copy or replication that preserves object keys and bundle contents, and keep the AWS ingestion route intact. Verify coverage for historical and current data and document any replication delay before enabling Runner. Changing the export default leaves ingestion routing intact.

## Status and notification

Keep EMR's paginated status lookup by application and preserve historical cancellation states. Poll Runner through `GET /jobs/{id}` on the configured backend. Map `queued`, `running`, `succeeded`, and `failed` to `:queued`, `:running`, `:success`, and `:failed`. The current Runner response uses `updated_at` for terminal snapshots. Use the terminal snapshot's `updated_at` for Runner and the terminal timestamp for EMR. Record the observation time when no provider finish time is available. An unavailable backend, an unexpected response, or an unrecognized state leaves the job eligible for reconciliation without changing its last recorded status. Bound Runner requests per tick and retry later during an outage.

Condition updates on the current stored state so stale observations cannot regress a job or overwrite terminal data. Apply terminal transitions from submission receipts, polls, and definitive submission failures through the same path. Commit the terminal transition and insert the existing Oban email jobs in one database transaction. Check the enqueue result and roll back on failure. Queue one message per distinct eligible recipient, with the existing project-scoped details URL. Repeated or concurrent observations schedule mail only for the transaction that wins the terminal transition.

## Private downloads

Authorize through the existing project workspace and load the job by project and Torus row ID before resolving storage. Keep the existing AWS download behavior using the configured EMR bucket. For Runner, load the successful job's manifest by its derived key. Bound the read and reference count using the Runner CLI limits as the initial baseline (2 MiB and 4,096 references). Verify manifest context matches the job's output ID, approved bucket, and expected action. Accept only the exporter URL forms qualified for that backend and the exact numbered CSV or XML chunk keys under the job's output prefix. Derive keys locally, then sign them for the approved bucket. A different authority, encoded path, unexpected file, or malformed manifest is a fetch error. Never fetch a manifest-supplied URL.

Generate short-lived GET signatures at the configured browser-facing HTTPS endpoint with the host and path style that MinIO will receive. Start with a 15-minute expiry and renew links when an authorized user reloads the details page. Sign the derived lookup key once staging is confirmed. Render filenames as link text and preserve the existing empty-results and retriable fetch-error states. Keep the bucket private. The deployment needs a browser-reachable endpoint that preserves the signed host and path. Direct downloads keep large files off the Phoenix request path.

Log local job ID, provider, stage, and a bounded error category. Keep lookup bytes, manifest contents, raw provider bodies, credentials, and signed URLs out of logs and emails. Qualify anonymous denial and scope Torus and exporter identities to the prefixes and operations each needs.

## Verification and rollout

| Requirements | Evidence required |
| --- | --- |
| FR-001, FR-002 | Configuration tests for the shared admission gate with both providers, including disabled admission when `DATASET_ENABLED` is unset and only `EMR_DATASET_ENABLED` is set. Test AWS defaults, MinIO isolation, and missing or mismatched Runner settings. Verify recovery and polling continue after disabling admission. Check lookup privacy and exact project/section scope. Inject write failure and conflict. Restart before staging and after staging, and check that recovered bytes and identities match. Verify conditional writes and scoped access on the deployed object stores. |
| FR-003 | Start with a bounded anonymized staging CSV through Torus. Record Torus and Runner job IDs, output ID, bucket/key, and digest. Confirm the runtime exporter identity reads that object, the private manifest and fixture row exist, and an authorized author downloads both the CSV and lookup. |
| FR-004 | Test all six mappings and eligibility, ordinary and admin submission limits, section/project access, opt-outs, non-learners, and anonymization. On staging compare CSV contents and Datashop XML records with fixtures independently of chunk boundaries. Exercise measured input, chunk, and output limits. |
| FR-005 | Test intent failure, lost receipt, timeout, crash after remote acceptance, and successful same-identity replay for both adapters. Test existing EMR history, the switch SQL against each active status and existing terminal rows, a second run that updates zero rows, successful submission to the newly configured provider, a poll outage and recovery, late/concurrent observations, finish time persistence, and terminal mail including authorized extra recipients. |
| FR-006 | Test empty results, malformed and unavailable manifests, cross-project access, foreign buckets and output prefixes, and expired and renewed links. Verify browser downloads on each provider and the unavailable-artifact experience for old jobs after a switch. |

Use provider doubles for failure injection and approved staging fixtures for cross-service proof. Before staging admission, confirm the deployed Runner version and its limits, the private endpoints and workload identities, and the availability of source bundles. Verify AWS compatibility and exercise the provider switch procedure in staging. Production enablement requires separate approval after staging acceptance.

## Open deployment decisions

- Confirm staging secret references, internal and browser-facing endpoints, approved buckets, and identities with the deployment owner. Verify signed downloads through the actual browser endpoint.
- Confirm how staging and each intended deployment populate the Runner source bucket, including historical coverage where replication is needed.
- Qualify the replay window for each provider, snapshot and manifest sizes, and Runner workload ceilings. Use that evidence to set retry and retention bounds before rollout.
