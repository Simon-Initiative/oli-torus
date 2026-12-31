# Torus integration with Dataset Runner

**Proposed design for review**

[PRD](prd.md) · [Canonical requirements](requirements.yml)

## Integration boundary

Keep the Datasets workspace, job history and filters, and details route. `Oli.Analytics.Datasets` owns submission, status transitions, and artifact access. Extend the existing EMR adapter and add a Runner adapter for typed requests and status responses. Dispatch through the deployment’s configured provider. Both adapters use the existing Torus HTTP boundary. Use provider-specific ExAws settings for artifact access.

The current Torus code inserts the job after staging and submission. It reads artifacts from the current EMR context bucket and joins poll results by remote run ID alone. The Runner source already implements idempotent acceptance and direct status lookup. Its exporter reads `contexts/<output_id>.json` from the results bucket, and the Runner CLI checks that manifest entries resolve to the expected numbered chunk keys before signing them. Torus uses that object layout and polls the run ID returned by the Runner API.

Torus references are the [dataset lifecycle](../../../../../lib/oli/analytics/datasets.ex), [job schema](../../../../../lib/oli/analytics/datasets/dataset_job.ex), [EMR adapter](../../../../../lib/oli/analytics/datasets/emr_serverless.ex), [export presets](../../../../../lib/oli/analytics/datasets/job_shortcuts.ex), and [xAPI uploader](../../../../../lib/oli/analytics/xapi/s3_uploader.ex). Runner references in the sibling `dataset-runner` checkout are `src/dataset_runner/jobs/job_request.gleam`, `src/dataset_runner_web/controllers/jobs/jobs_json.gleam`, and `scripts/dataset_job.py`.

## Configuration and job identity

Rename `EMR_DATASET_ENABLED` to `DATASET_ENABLED`. Use `DATASET_ENABLED` as the sole admission flag for both providers and default to disabled when it is unset. Rename the setting in deployment configuration when deploying the updated release. Add an entry to [CHANGELOG.md](../../../../../CHANGELOG.md) documenting the rename and its application to both providers. Add `DATASET_PROVIDER`, defaulting to `AWS_EMR`, with `OLI_DATASET_RUNNER` as the opt-in value. The provider setting selects the deployment backend. Disabling admission leaves polling running while the deployment stays on that backend.

Proposed settings for the first Runner backend:

| Settings | Purpose |
| --- | --- |
| `DATASET_RUNNER_API_URL`, `DATASET_RUNNER_API_TOKEN` | Private API base URL and bearer secret |
| `DATASET_RUNNER_SOURCE_BUCKET`, `DATASET_RUNNER_RESULTS_BUCKET`, `DATASET_RUNNER_CHUNK_CEILING` | Runner-approved buckets and operator-configured chunk ceiling |
| `DATASET_RUNNER_S3_ENDPOINT`, `DATASET_RUNNER_S3_REGION`, `DATASET_RUNNER_S3_ACCESS_KEY_ID`, `DATASET_RUNNER_S3_SECRET_ACCESS_KEY` | Private, path-style MinIO access for Torus staging and manifest reads |
| `DATASET_RUNNER_MANIFEST_ENDPOINT`, `DATASET_RUNNER_DOWNLOAD_ENDPOINT` | Optional path-style base used by the exporter in manifest references, and required browser-reachable HTTPS base used for signing |

Resolve credentials from runtime configuration. Treat a change to the execution or storage destination for active work as a provider switch. Apply storage overrides per operation and preserve Torus's shared S3 settings. Invalid or missing Runner configuration produces an actionable error.

Keep the database primary key for Torus routes, `job_id` as the output ID, `job_run_id` as the provider-issued ID, and `application_id` for EMR. Derive lookup and output keys from the persisted output ID. Match EMR responses within each application and apply database updates by Torus row ID. Preserve EMR's use of its output ID as its client token and generate separate UUIDs for Runner request and output IDs.

The integration uses the existing dataset jobs schema. Existing EMR jobs keep their IDs, application IDs, statuses, and timestamps, and active jobs with remote IDs continue polling on deployments that stay on EMR.

### Changing providers

A deployment normally selects its dataset provider during setup and keeps it for the life of the deployment. If a provider change is required, follow the maintenance procedure below. The [operator runbook](../../../../runbooks/dataset-exports.md) includes this procedure.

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

## Export preparation and submission

At the create action, revalidate project access and selected sections. Apply the existing active-job limit and admin exception, resolve required survey IDs, and validate permitted admin notification addresses. Reuse the existing ignored-student calculation and lookup SQL. Include the eligible user map only for an authorized non-anonymized export.

Reuse `JobConfig` and the presets. Generate a fresh Runner request ID and output ID for each attempt. Map CSV configuration to `event_type`, `sub_types`, `page_ids`, and `exclude_fields`. Send Datashop as `format: datashop` without CSV fields. Cap the effective chunk size at `DATASET_RUNNER_CHUNK_CEILING` and validate request and list limits before staging.

1. Encode the lookup in memory and stage it at `contexts/<output_id>.json` in the selected provider's results bucket. A storage failure prevents submission.
2. Submit the typed Runner request, using the same output ID as the lookup key. Accept HTTP 202 or 200 with a valid run ID, matching output ID, and recognized state. Preserve EMR application discovery, arguments, signing, and client token.
3. Save the job record with the provider run ID and status. Use the existing failure path when an operation returns an error. If Torus stops or loses the reply, a lookup or remote run may remain without a tracked job. Torus does not persist an intent, lookup snapshot, or replay data. A new author submission uses fresh IDs.

### xAPI input routing

The current uploader writes to `S3_XAPI_BUCKET_NAME` through the configured Torus AWS client. Runner reads the configured source bucket under `section/`. Verify the storage namespace as well as the bucket name. A deployment already writing matching bundles to the approved source can read them directly. Where AWS exports and Runner use different stores, provision a deployment-level copy or replication that preserves object keys and bundle contents, and keep the AWS ingestion route intact. Verify coverage for historical and current data and document any replication delay before enabling Runner. Changing the export default leaves ingestion routing intact.

## Status and notification

Keep EMR's paginated status lookup and match runs within each application. Use the existing observation time for terminal EMR statuses. The worker polls each active Runner job once per scheduled run through `GET /jobs/{id}`, using its saved run ID. Validate the returned run ID and output ID. Map `queued`, `running`, `succeeded`, and `failed` to `:queued`, `:running`, `:success`, and `:failed`. Use the Runner snapshot's `updated_at` as the terminal finish time and use the observation time if the timestamp is unavailable. An unavailable backend or unrecognized response leaves the last known status in place until the next scheduled poll. Polling continues when new export admission is disabled.

Apply each status change by Torus row ID only if the stored status still matches the state observed before polling. A queued Runner response cannot move a running job backward. Reuse the existing completion email workflow after a poll applies a terminal transition. Send one email per distinct recipient using the project-scoped details link. Repeated observations of a terminal job do not queue more emails. Status persistence and notification enqueue remain separate operations, as in the existing EMR workflow.

## Private downloads

Authorize through the existing project workspace and load the job by project and Torus row ID before accessing storage. Use the configured EMR bucket for EMR jobs, preserving the manifest URLs and unsigned lookup link. Identify Runner jobs by their UUID output ID and empty EMR application ID. Only content admins can download non-anonymized Runner artifacts. Recheck the author's current project access and role each time Torus signs or renews a Runner link. If Runner storage settings are unavailable after a switch, show the job details with unavailable artifacts.

For a successful Runner job, request up to 2 MiB plus one byte from the derived manifest key. Reject incomplete reads, objects over 2 MiB, and manifests with more than 4,096 chunk references. Match the manifest context against the job's output ID, configured results bucket, and action. Each reference must exactly match the expected numbered CSV or XML key at the exporter’s AWS-style URL or the configured path-style manifest endpoint. Keep the locally derived keys available for signing.

Show a Generate link button for each Runner file. When the author clicks it, sign only that file at the browser-facing HTTPS endpoint and make its filename a download link. The path-style GET link is valid for 15 minutes, and the author can generate a new link from the same page. A saved Runner run ID confirms lookup staging, so the lookup button is available even when the results are unavailable. Render filenames as link text and preserve the empty-results and retriable fetch-error states. The browser downloads files directly from the private bucket through an endpoint that preserves the signed host and path.

Log local job ID, provider, stage, and a bounded error category. Keep lookup bytes, manifest contents, raw provider bodies, credentials, and signed URLs out of logs and emails. Qualify anonymous denial and scope Torus and exporter identities to the prefixes and operations each needs.

## Verification and rollout

| Requirements | Evidence required |
| --- | --- |
| FR-001, FR-002 | Configuration tests for the shared admission gate with both providers, including disabled admission when `DATASET_ENABLED` is unset and only `EMR_DATASET_ENABLED` is set. Test AWS defaults, MinIO isolation, and missing or mismatched Runner settings. Verify polling continues after disabling admission. Check lookup privacy and exact project/section scope. Verify that a storage write failure blocks POST, that the lookup and request carry the same output ID, and that deployed object-store access is scoped. |
| FR-003 | Start with a bounded anonymized staging CSV through Torus. Record Torus and Runner job IDs, output ID, bucket/key, and digest. Confirm the runtime exporter identity reads that object, the private manifest and fixture row exist, and an authorized author downloads both the CSV and lookup. |
| FR-004 | Test all six mappings and eligibility, ordinary and admin submission limits, section/project access, opt-outs, non-learners, and anonymization. On staging compare CSV contents and Datashop XML records with fixtures independently of chunk boundaries. Exercise measured input, chunk, and output limits. |
| FR-005 | Test rejected and malformed receipts, transport failures, a failed job insert, and fresh IDs on a later submission. Test existing EMR history and use synthetic staging records to verify the switch SQL for each active status, preservation of terminal rows, and a second run that updates zero rows. Verify submission to the selected provider with local doubles and a staging Runner fixture. Test polling outages and recovery, late or concurrent observations, finish times, and terminal mail to authorized recipients. |
| FR-006 | Test empty results, malformed and unavailable manifests, cross-project access, foreign buckets and output prefixes, and expired and renewed links. Verify Runner browser downloads in staging, legacy EMR downloads with local doubles, and the unavailable-artifact experience for old jobs after a switch. |

Use local provider doubles for AWS compatibility and failure injection. Before staging admission, confirm the deployed Runner version and its limits, the private endpoints and workload identities, and the availability of source bundles. Use approved fixtures for Runner staging exports and synthetic job records for the staging switch rehearsals. Production enablement requires separate approval after staging acceptance.

## Open deployment decisions

- Confirm staging secret references, internal and browser-facing endpoints, approved buckets, and identities with the deployment owner. Verify signed downloads through the actual browser endpoint.
- Confirm how staging and each intended deployment populate the Runner source bucket, including historical coverage where replication is needed.
- Qualify the manifest size and Runner workload ceilings before rollout.
