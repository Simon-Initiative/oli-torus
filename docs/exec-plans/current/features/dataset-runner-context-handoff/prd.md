# Torus dataset exports with Dataset Runner

**Draft for review**

## Why this integration is needed

Torus currently uses AWS EMR Serverless as its only dataset execution backend. When an authorized user requests an export, Torus prepares the lookup JSON, stages it in S3, submits and monitors the EMR job, and shows download links on the job details page. A non-AWS or self-hosted installation still needs access to AWS EMR to offer this workflow.

Dataset Runner was created to let those installations generate CSV and Datashop datasets with Spark and private S3-compatible storage such as MinIO. Its MVP supports manual exports through an operator CLI. This project brings the complete dataset export workflow into Torus for installations that opt into Dataset Runner, from selecting an export to downloading it in a browser. AWS EMR remains the default.

## Export options and user workflow

An authorized author uses the existing Datasets workspace to select course sections, choose an export, set anonymization, and submit. Preserve project and section access, research opt-outs, exclusion of non-learners, existing submission limits and admin exceptions, and the ability to view job history and details.

| Export option | Dataset Runner behavior |
| --- | --- |
| Attempt performance data (.csv) | Export evaluated part, activity, and page attempts. Exclude `response`, `feedback`, and `hints`. |
| Attempt performance data, extended fields (.csv) | Export the same attempt types with all three fields included. |
| Video interaction data (.csv) | Export played, paused, seeked, and completed video events. |
| Page view data (.csv) | Export page view events. |
| Required survey data (.csv) | Resolve required survey resource IDs for the selected sections in Torus. Filter part attempts by those IDs and retain `response` while excluding `feedback` and `hints`. A selection with no required survey is ineligible. |
| Datashop (.xml) | Export the existing Datashop XML format with the corresponding lookup data and source categories. |

Translate options into the typed Runner request. Use a chunk size within the target's configured ceiling. Torus's current EMR chunk sizes can exceed the Runner ceiling, so verify output fields and records independently of chunk boundaries. Preserve anonymized and authorized non-anonymized exports.

Authors can browse and filter jobs, see status and timestamps, and open the same job details page from terminal-status email. Preserve notification to the initiator and delivery to permitted additional recipients recorded for a job. The current form accepts additional addresses while the create handler omits them from submission. Carry validated admin selections through to the job and cover authorization and notification in tests.

The details page shows the lookup JSON and the result files for the selected job, including the existing empty-result and fetch-error states. Use authorized, expiring browser-reachable downloads for private Runner artifacts. Issue links from the configured storage after validating manifest references against its approved bucket and the job's output prefix. The email links to the Torus page so users can obtain fresh download links there. The browser workflow covers the current individual file downloads for CSV and Datashop and the separate lookup JSON.

## Providers, persistence, and storage

- Keep `AWS_EMR` on the existing AWS integration for application selection, request signing, execution, and polling. Keep `EMR_DATASET_CONTEXT_BUCKET` as the bucket for EMR lookup, results, and reads. Add opt-in `OLI_DATASET_RUNNER` with its own endpoint, bearer credential, approved source/results buckets, and MinIO connection settings. Preserve the shared Torus S3 configuration. Configure one execution provider per deployment.
- Preserve the existing submission order for both providers. Prepare and stage the lookup, submit the export, then save the provider's run ID in Torus. A crash or lost response can leave a staged object or a remote run without a corresponding Torus job. An interrupted export is not automatically resubmitted.
- Reuse Torus's lookup query. Include the eligible user map only for authorized non-anonymized exports. For Runner, stage `contexts/<output_id>.json` in the approved private results bucket and use the same output ID in the typed request. Generate a separate request ID for each new Runner submission and retain EMR's output ID as its client token.
- Before switching providers, stop Torus and mark active jobs failed with a finish time using the documented SQL. These administrative failures have no stored provider-change reason or completion email. Preserve job history. Earlier artifacts may be unavailable after the switch.
- Use the Runner-generated job ID for `GET /jobs/{id}`. Map Runner queued, running, succeeded, and failed states into the existing Torus lifecycle. Keep historical EMR states, including cancellation states, in job history. Persist terminal state and finish time and prevent repeated status polls from sending duplicate notifications.

## Staging qualification and rollout

1. Prepare the staging Torus and Runner workloads and verify endpoint reachability, credentials, private buckets, eligible inputs, and the Runner's measured workload limits.
2. Start with a bounded anonymized CSV export from Torus. Record its Torus job ID, Runner job ID, output ID, bucket, key, and lookup digest. Verify the actual exporter reads the exact private object using its runtime identity. Confirm the Runner succeeds and the user can download the expected CSV and lookup from Torus.
3. Qualify all six export options through Torus, including a Datashop XML download and CSV content checks for simple attempts, extended attempts, surveys, videos, and page views. Verify authorization, anonymization, empty and failed jobs, terminal emails, link expiry and renewal, and failed submissions and interrupted polling.
4. Verify AWS defaults, EMR submission, polling, and download behavior with local test doubles. In staging, rehearse both switch directions with synthetic job records to verify graceful failure of active jobs and preservation of terminal history. Use a staging Runner fixture to verify successful submission and downloads after switching to Runner.

Production enablement requires separate approval after staging acceptance. Document the operator procedure for switching providers and use the same procedure for rollback.

## Acceptance criteria and implementation decisions

[Canonical requirements](requirements.yml) define acceptance for the full Torus integration. Resolve the Runner-specific setting names, staging credential references, and browser-reachable private download mechanism during design. Qualify and document supported workloads for each deployment.

## References

- [Torus dataset lifecycle](../../../../../lib/oli/analytics/datasets.ex), [job configuration shortcuts](../../../../../lib/oli/analytics/datasets/job_shortcuts.ex), [status poller](../../../../../lib/oli_web/dataset_status_poller.ex), and [job details and downloads](../../../../../lib/oli_web/live/workspaces/course_author/dataset_details_live.ex).
- [EMR arguments](../../../../../lib/oli/analytics/datasets/emr_serverless.ex) and [Torus runtime configuration](../../../../../config/runtime.exs).
- In the sibling `dataset-runner` repository, see `docs/exec-plans/current/dataset-runner-mvp/plan.md` for the context handoff, `docs/exec-plans/current/dataset-runner-mvp/api-contract/fdd.md` for the API, and `docs/product-specs/dataset-runner-mvp.md` for the Torus provider requirements.
