# Operate dataset exports in Torus

Torus uses one dataset provider per deployment. AWS EMR Serverless remains the default. Dataset Runner uses a private API and MinIO buckets. Use the Runner repository's staging deployment, storage seeding, and export diagnostics runbooks to prepare those services.

## Runtime settings

Set environment variables on every Torus web and worker instance and restart them. Set `DATASET_ENABLED` to `true` to admit new jobs. Replace the old `EMR_DATASET_ENABLED` deployment setting when upgrading. Admission can be disabled while the same provider continues to poll existing jobs and serve downloads.

| Torus setting | Value |
| --- | --- |
| `DATASET_PROVIDER` | `AWS_EMR` (default) or `OLI_DATASET_RUNNER` |
| `DATASET_RUNNER_API_URL` | Private HTTPS Runner API base URL reachable from Torus. Control Plane workloads can use the mesh-encrypted `http://<workload>.<gvc>.cpln.local:<port>` endpoint. |
| `DATASET_RUNNER_API_TOKEN` | Deployment secret reference for the bearer token configured as Runner's `DATASET_API_TOKEN` |
| `DATASET_RUNNER_SOURCE_BUCKET`, `DATASET_RUNNER_RESULTS_BUCKET` | Match the Runner deployment's `DATASET_SOURCE_BUCKET` and `DATASET_RESULTS_BUCKET` |
| `DATASET_RUNNER_CHUNK_CEILING` | Positive integer matching the Runner's `DATASET_CHUNK_CEILING` |
| `DATASET_RUNNER_S3_ENDPOINT`, `DATASET_RUNNER_S3_REGION` | Torus's private MinIO base URL and signing region |
| `DATASET_RUNNER_S3_ACCESS_KEY_ID`, `DATASET_RUNNER_S3_SECRET_ACCESS_KEY` | Deployment secret references for the Torus MinIO identity |
| `DATASET_RUNNER_MANIFEST_ENDPOINT` | Match the exporter's `DATASET_MANIFEST_ENDPOINT` when it writes path-style manifest URLs. Leave unset for the exporter's default AWS-style URLs. |
| `DATASET_RUNNER_DOWNLOAD_ENDPOINT` | Browser-reachable HTTPS base URL for path-style MinIO downloads. The route must preserve the signed host, port, object path, and query string. |

MinIO base URLs use no path prefix. Store references in deployment configuration and values in the environment's secret store. On Control Plane, Runner staging's API token is sourced from `dataset-runner-app.apiToken`. Give Torus access to its own secret containing the approved API token and its own MinIO credentials. The Runner driver, Spark worker, and Torus each use their own storage identity. Record the approved references with the deployment configuration.

EMR uses its existing application, execution role, entry point, log destination, Spark arguments, and AWS credentials. Keep `EMR_DATASET_SOURCE_BUCKET` for its inputs and `EMR_DATASET_CONTEXT_BUCKET` for lookup writes and artifact reads. Runner settings apply only to dataset export operations.

## Verify storage and xAPI inputs

- Keep both Runner buckets private. In the results bucket, Torus needs `PutObject` and `GetObject` for `contexts/*.json` and `GetObject` for `*/manifest.json`, `*/chunk_*.csv`, and `*/chunk_*.xml`. The browser uses the Torus signing identity's GET permission. Check the effective policy with a disposable staging fixture.
- The exporter driver must read the staged lookup and write the result chunks and manifest. Retain the Runner deployment's required result verification and diagnostic permissions. Runner workers need to list and read xAPI bundles under `section/` in the approved source bucket.
- Torus's xAPI uploader still writes to `S3_XAPI_BUCKET_NAME` using its configured AWS client. Runner reads `section/<section_id>/<category>/<bundle>.jsonl` in its own configured source bucket. Compare the storage endpoints as well as bucket names. If they differ, arrange deployment-level copy or replication that preserves keys and bytes while keeping AWS ingestion in place.
- Check both historical coverage and a newly ingested fixture. Compare object keys and digests across stores, check project, section, and resource IDs and event categories against the Torus lookup, and record the observed replication delay. Use the Torus environment that produced the records.

## Switch providers or destinations

Use this procedure for provider changes, execution or results destination changes that affect active work, and rollback. Record the current release and configuration references so the previous destination can be restored.

1. Drain and gracefully stop all Torus web and worker instances using the deployment's maintenance controls. Confirm they have stopped before running the update on the target Torus PostgreSQL database. This prevents submissions and polling from racing the update.
2. Run the update below. Save the returned row IDs and confirm they now have finish times. Commit if running in an explicit transaction. Run it again while Torus is stopped and confirm it returns zero rows.

   ```sql
   UPDATE dataset_jobs
   SET status = 'failed',
       finished_on = CURRENT_TIMESTAMP,
       updated_at = CURRENT_TIMESTAMP
   WHERE status IN ('submitted', 'pending', 'scheduled', 'running', 'cancelling', 'queued')
   RETURNING id, job_id, status, finished_on;
   ```

3. Apply the selected configuration consistently across nodes and restart Torus. Verify a new fixture export uses the selected provider. For a staging switch rehearsal, use synthetic job records in both directions with all six active statuses and existing success, failed, and cancelled rows. Verify the old active rows show **failed** with finish times and receive no further provider calls or completion email. Verify terminal history stays visible and test the details page with the current storage configuration.

This update changes Torus status only. Work already accepted by the former provider can still finish remotely. Its artifacts can remain at the former destination. When earlier files are unavailable, details show an unavailable lookup or a results fetch error, and a previously issued link may return 404. Switching back uses the same procedure and leaves administrative failures in history.

## Investigate an interrupted export

Use the Torus row ID and provider run ID when available. For Runner, the output ID maps to `contexts/<output_id>.json` and the corresponding result prefix. If Torus failed before it saved the provider receipt, look for a staged object and correlate the output ID with provider records using approved operator access. A staged lookup can exist without a remote run, and a remote run can exist without a Torus row. Follow the provider's operating and retention procedures for any orphaned work or artifacts. A fresh author submission creates a fresh output ID. Torus does not replay the interrupted request.
