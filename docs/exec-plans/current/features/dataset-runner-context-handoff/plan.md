# Dataset Runner integration implementation plan

Add Dataset Runner as an opt-in backend for the existing Torus Datasets workflow. Keep AWS EMR as the default and let authors submit, track, and download exports through the existing workspace. The [PRD](prd.md), [functional design](fdd.md), and [acceptance criteria](requirements.yml) define the scope.

## Phase 1 — Configure providers

- [x] Select AWS EMR by default and validate Runner configuration at startup. Use `DATASET_ENABLED` as the shared admission flag. Keep Runner MinIO configuration separate from Torus's shared S3 settings. Document the flag rename for deployment.
- [x] Verify both providers' configuration, the disabled default, and isolation from shared S3 settings.

## Phase 2 — Prepare and submit exports in Torus

- [x] Revalidate project and section access and active-job limits at submission. Preserve the admin exception, resolve required survey IDs, and pass validated admin notification addresses to the job record.
- [x] Reuse preset and lookup preparation, preserve anonymization and student exclusions, and map all six presets to Runner requests within the configured limits.
- [x] Use the existing stage → submit → save flow for both providers. Generate fresh Runner IDs for each submission. Stage the private lookup in the configured results bucket, then validate the Runner response before saving the job. Exercise write failures, malformed responses, and fresh IDs. Covers AC-004–AC-006, AC-011–AC-014, AC-018, and AC-019.

**Submission verification.** Formatting passed and 30 targeted dataset and LiveView tests passed on a fresh PostgreSQL database with the existing job schema. Provider doubles verified that the lookup PUT precedes POST and uses the same output ID, that Torus has no job row at either call, and that a failed insert after acceptance does not trigger a second POST. Tests also covered staging rejection, mismatched receipts, fresh IDs after a timeout, and the existing EMR path.

## Phase 3 — Poll submitted jobs

- [x] Poll Runner by saved run ID and map its states to the Torus lifecycle. Preserve existing EMR polling and its application IDs. Leave the current status in place during a polling outage.
- [x] Verify status and finish times in history and details, terminal email behavior, and polling with admission disabled. Covers AC-015 and AC-017–AC-018.

**Polling verification.** Local tests covered EMR pagination and application scoping, concurrent Runner polling with admission disabled, outages and stale responses, history filters and finish times, and terminal emails with distinct recipients and the project-scoped details link. The worker enqueues emails after updating status, as in the existing EMR flow.

## Phase 4 — Serve private artifacts through job details

- [x] Authorize the workspace and load by project and Torus row ID before accessing storage. Preserve EMR download behavior. For Runner, read `<output_id>/manifest.json` for successful jobs with the FDD's 2 MiB and 4,096-reference limits. Validate manifest output ID, bucket, and action. Check each reference against the qualified exporter URL forms and the expected numbered CSV or XML key. Sign only locally derived keys.
- [x] Generate or renew a 15-minute Runner GET link only when an authorized author clicks the button for that file. Offer the lookup button once staging is confirmed. Use filenames as link text and preserve the empty and retriable fetch-error states. Remove raw manifest logging from `DatasetDetailsLive`.
- [x] Verify cross-project denial and rejection of oversized, malformed, and unavailable manifests, incorrect context fields, foreign buckets or authorities, encoded paths, and unexpected keys. Check empty results, independent lookup access after staging, and link expiry and renewal. Covers AC-020–AC-022.

**Download verification.** Formatting passed and 43 targeted dataset and LiveView tests passed on PostgreSQL. Tests verified that each button signs only its selected file and that page load and forged filenames yield no signed URLs. They also covered authorization, invalid manifests, CSV and XML links, empty results, lookup access, renewal, and EMR and post-switch behavior. A local MinIO check retrieved the signed CSV and lookup files and confirmed anonymous denial, expired-link denial, and rejection of an oversized manifest. Browser downloads and provider-switch verification against the deployed staging endpoints remain in Phase 5.

## Phase 5 — Qualify staging and document operations

- [x] Write the [operator runbook](../../../../runbooks/dataset-exports.md) covering runtime settings, secret references, storage permissions, xAPI routing, interrupted exports, and provider changes and rollback.
- [x] Verify the deployed Runner, authenticated Torus API access, scoped MinIO access, matching chunk ceilings, fixture lookup writes, and anonymous denial. Upload fixtures and verify that their section, project, and resource IDs match the Torus lookup.
- [x] Run a bounded anonymized CSV export. Correlate the Torus job, Runner job, staged lookup, manifest, and CSV in the deployment record. Verify that an authorized author can download the CSV and lookup from the details page.
- [x] Run all six presets through Torus. Verify CSV exclusions, fixture rows, Datashop XML, authorized non-anonymized export, terminal notifications, and signed-link expiry and renewal.
- [x] Rehearse both provider switch directions with six synthetic active statuses. Verify terminal history, zero changes on rerun, no switch emails, and unavailable Runner artifacts after switching back.
- [x] Verify Runner downloads in a staging browser and exercise authorization, download controls, and oversized or malformed manifests in local tests.

**Local verification.** All 46 targeted dataset and LiveView tests passed on disposable PostgreSQL. Formatting checks passed.

**Staging preflight.** Verified Torus authentication to Runner, matching chunk ceilings, and xAPI fixture identifiers. Torus staged and read back a lookup, and storage rejected an unsigned request. The regular Torus xAPI writer kept its original destination.

**First staging export.** Runner read the staged lookup and wrote a private manifest and the expected anonymized CSV. Torus saved the success status and finish time and queued a notification. The downloaded CSV and lookup matched the fixture digests. Storage accepted a fresh signature and rejected a backdated signature.

**Preset and switch evidence.** All six Runner presets produced the expected CSV or Datashop XML. Staging verified that an ordinary author could not export non-anonymized data and that a content administrator could, with separate notifications to the eligible recipients. Both provider-switch rehearsals marked active jobs failed with finish times, preserved terminal history, queued no switch emails, and changed zero rows on repeat. Runner history stayed visible with unavailable artifacts when Runner storage was unconfigured.

**Manual staging verification.** The operator verified Runner links from the job details page in a browser. Datashop XML and lookup downloads also returned HTTP 200. Synthetic EMR records were used to verify history preservation during provider switching.

## Completion

- [x] Run formatting checks and the relevant ExUnit suites for dataset lifecycle, provider adapters, and LiveViews.
- [x] Record the available staging and local regression evidence against FR-001–FR-006 and AC-001–AC-022.
- [x] Run the independent security, performance, Elixir, UI, and requirements reviews under `docs/CODEREVIEW.md` and address findings introduced by this change.

| Requirements                  | Closeout evidence                                                                                                                                                                                                                               |
| ----------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| FR-001, AC-001–AC-003, AC-009 | Provider configuration and EMR routing passed local mocked tests. Bounded Runner staging verified lookup access, anonymous denial, and matching IDs on seeded xAPI bundles. Ongoing xAPI delivery qualification was removed from Phase 5.       |
| FR-002, AC-004–AC-006         | Local tests verified lookup staging before submission, matching output IDs, and fresh identities on resubmission. Runner read the staged lookup during a bounded staging export.                                                                |
| FR-003, AC-007–AC-008, AC-010 | Staging produced the expected anonymized CSV and private manifest. The operator verified details-page downloads in the browser.                                                                                                                 |
| FR-004, AC-011–AC-014         | Staging covered all six presets. Staging and local tests covered admin authorization and non-anonymized exports. The existing concurrent submission race in the author job limit remains.                                                       |
| FR-005, AC-015–AC-019         | Staging switch rehearsals used synthetic job records. Staging and local tests covered Runner lifecycle and notifications. Local doubles exercised EMR submission, polling, and history.                                                         |
| FR-006, AC-020–AC-022         | Staging verified CSV, Datashop XML, and lookup downloads. Local tests cover access revocation, expiry and renewal, unavailable results, and legacy links.                                                                                       |

**Review fixes.** Runner download signing rechecks current project access and restricts non-anonymized downloads to content admins. The details page announces generated links and places each link after its button in keyboard order. Polling limits concurrency and uses a five-minute uniqueness window for active poll jobs. Runner API requests require HTTPS or a mesh-encrypted internal endpoint. Local tests cover these changes. The staging browser evidence predates the review fixes.

This work uses local test doubles for EMR compatibility and stages bounded Runner exports and synthetic provider-switch rehearsals. Deployment-scale workload qualification remains a rollout decision.

Production enablement requires separate approval after staging acceptance.

## Open deployment decisions

- Confirm secret references, internal and browser-facing endpoints, approved buckets, and workload identities with the deployment owner.
- Confirm how staging and each intended deployment populate the Runner source bucket, including historical coverage and any replication delay.
- Qualify the manifest and Runner workload limits before rollout.
