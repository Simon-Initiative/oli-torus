# Torus lookup context for Dataset Runner

Status: Draft for review

## Outcome

An authorized Torus user can start a dataset export on the opt-in Dataset Runner backend. Torus writes the lookup JSON to the private bucket configured for that backend, and the exporter reads the same object when it runs the job. This PRD covers the context handoff and the first staging smoke test.

## Current behavior

Torus builds the lookup from the selected project and sections and includes the user map only when anonymization is disabled. It writes `contexts/<job_id>.json` before submitting to EMR. `EMR_DATASET_CONTEXT_BUCKET` selects the bucket for that write, EMR's result destination, and Torus's manifest and lookup reads. Changing the setting alone would redirect those AWS paths and would still submit to EMR.

The Dataset Runner API takes a caller-supplied `output_id` and a separate `request_id`. Spark loads `contexts/<output_id>.json` from the job's `results_bucket`. The runner-generated job ID identifies the execution in the status API.

## Scope

- Keep `EMR_DATASET_CONTEXT_BUCKET` as the AWS EMR setting. Give the opt-in Runner backend its own environment-specific storage configuration. The Runner context bucket must be the same private bucket that the API accepts as `results_bucket`. Select the storage client and credentials using the job's recorded backend and storage provenance. Keep shared Torus S3 configuration and the AWS default intact.
- Reuse Torus's lookup query and anonymization behavior. Persist the export intent before remote work. Use a Runner-compatible output identity that stays fixed across retries and pass it as `output_id`. Write the lookup under that identity before submitting the typed request. Reuse identical context bytes on retry and surface a conflict if the key holds different bytes.
- Use the existing Torus authorization and dataset job lifecycle. Qualify the handoff with one bounded, anonymized CSV export in staging. The broader provider follow-up owns the full provider implementation, legacy backfill, mixed-provider status and result routing, notification and download parity, and both-format qualification. This milestone depends on the provider's submission, status, and per-job storage routing.

## Staging validation and rollout

Once the staging Runner and Torus provider are ready, confirm that both point to the same MinIO instance and that the fixture inputs use the Runner's approved source bucket. Give the Torus staging identity scoped context access and the exporter identity read access to the same objects. Confirm the bucket is private. Use a single approved section with known events and a lookup that matches them.

Create the first export through Torus. Record the Torus job ID, Runner job ID, output ID, bucket, key, and a digest of the staged JSON. Verify the actual exporter can read that object under its runtime identity, then confirm the Runner succeeds and produces a private manifest and a CSV chunk with an expected fixture row. Keep lookup bodies, student data, credentials, and signed URLs out of the evidence.

Any production enablement requires separate approval after staging acceptance. Disable opt-in routing for new submissions during rollback and preserve the recorded backend and storage for jobs already submitted.

## Acceptance criteria and implementation decisions

[Canonical requirements](requirements.yml) define the acceptance criteria. During design, name the Runner-specific Torus settings and confirm the staging MinIO credential reference for the Torus workload.

## References

- [Torus dataset lifecycle](../../../../../lib/oli/analytics/datasets.ex), [EMR arguments](../../../../../lib/oli/analytics/datasets/emr_serverless.ex), and [Torus runtime configuration](../../../../../config/runtime.exs).
- In the sibling `dataset-runner` repository, see `docs/exec-plans/current/dataset-runner-mvp/plan.md` for the handoff, `docs/exec-plans/current/dataset-runner-mvp/api-contract/fdd.md` for the context key and submission contract, and `docs/product-specs/dataset-runner-mvp.md` for the deferred Torus provider integration.
