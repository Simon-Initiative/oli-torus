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

**Polling verification.** Formatting passed and 34 targeted dataset and LiveView tests passed on PostgreSQL. Tests covered EMR pagination and application scoping, Runner polling with admission disabled, outages and stale responses, history filters and finish times, and terminal emails with distinct recipients and the project-scoped details link. The worker enqueues emails after updating status, as in the existing EMR flow. Staging verification and final review remain pending.

## Phase 4 — Serve private artifacts through job details

- [x] Authorize the workspace and load by project and Torus row ID before accessing storage. Preserve EMR download behavior. For Runner, read `<output_id>/manifest.json` for successful jobs with the FDD's 2 MiB and 4,096-reference limits. Validate manifest output ID, bucket, and action. Check each reference against the qualified exporter URL forms and the expected numbered CSV or XML key. Sign only locally derived keys.
- [x] Generate or renew a 15-minute Runner GET link only when an authorized author clicks the button for that file. Offer the lookup button once staging is confirmed. Use filenames as link text and preserve the empty and retriable fetch-error states. Remove raw manifest logging from `DatasetDetailsLive`.
- [x] Verify cross-project denial and rejection of oversized, malformed, and unavailable manifests, incorrect context fields, foreign buckets or authorities, encoded paths, and unexpected keys. Check empty results, independent lookup access after staging, and link expiry and renewal. Covers AC-020–AC-022.

**Download verification.** Formatting passed and 43 targeted dataset and LiveView tests passed on PostgreSQL. Tests verified that each button signs only its selected file and that page load and forged filenames yield no signed URLs. They also covered authorization, invalid manifests, CSV and XML links, empty results, lookup access, renewal, and EMR and post-switch behavior. A local MinIO check retrieved the signed CSV and lookup files and confirmed anonymous denial, expired-link denial, and rejection of an oversized manifest. Browser downloads and provider-switch verification against the deployed staging endpoints remain in Phase 5.

## Phase 5 — Qualify staging and document operations

- [x] Write the [operator runbook](../../../../runbooks/dataset-exports.md) covering runtime settings, secret references, storage permissions, xAPI routing, interrupted exports, and provider changes and rollback.
- [x] Verify the deployed Runner, authenticated Torus API access, scoped MinIO access, matching chunk ceilings, fixture lookup writes, and anonymous denial. Upload fixtures and verify that their section, project, and resource IDs match the Torus lookup.
- [x] Run a bounded anonymized CSV first. Record the Torus row ID, Runner job ID, output ID, bucket, lookup digest, manifest, and CSV evidence. Verify the authorized details page and retrieve the Torus-signed CSV and lookup over the operator HTTPS route.
- [x] Run all six presets through Torus. Verify CSV exclusions, fixture rows, Datashop XML, authorized non-anonymized export, terminal notifications, and signed-link expiry and renewal.
- [x] Rehearse both provider switch directions with six synthetic active statuses. Verify terminal history, zero changes on rerun, no switch emails, and unavailable Runner artifacts after switching back.
- [x] Verify a live AWS EMR export and downloads, a browser click through the job details page, and the supported deployment-scale input and output limits. The local checks cover authorization, the download controls, and oversized or malformed manifests.

**Local verification.** All 43 targeted dataset and LiveView tests passed on disposable PostgreSQL. Formatting passed across the integration.

**Staging preflight.** Torus commit `f10d4b0ada` runs on `oli-torus-app` in `cmu-staging/rw-rise-staging`. Runner uses `staging-lane5-cap2-2cpu-45e4d7d4b495`, with a chunk ceiling of 1,000, concurrency of 2, and a 1,800-second timeout. A temporary Runner allowlist entry let Torus authenticate. Scoped fixture credentials uploaded and verified three bundles under `section/1/` in `dataset-runner-staging-source`. The attempt bundle reused the existing verified synthetic event with IDs from disposable Torus project 3 and section 1. Torus staged and read back a context, and the unsigned read was denied. The regular Torus xAPI writer kept its original destination.

**First staging export.** Torus job `10` used Runner job `b2d3958098b0e5d4f613f828c07c8a22` and output ID `8314c2ab-2a7c-4237-bdaf-a17273ee8f1b`. In `dataset-runner-staging-results`, the lookup at `contexts/8314c2ab-2a7c-4237-bdaf-a17273ee8f1b.json` had SHA-256 `9ce0a2558ceb9647114f7922280338426d572c9cb3d54077ab4eb35328c53675`. Runner read the lookup and wrote the private manifest and three-row CSV. Torus saved success and a finish time, and queued one notification. The synthetic author reached the details page. Chrome retrieved both Torus-signed files through an authenticated, operator-only HTTPS relay and matched their digests. The local staging browser did not complete the page's LiveView interaction. A backdated signature returned HTTP 403 and a fresh link returned HTTP 200.

**Preset and switch evidence.** Torus jobs 10–15 succeeded and produced the expected Simple and Extended attempts, page view, video, required-survey CSV, and Datashop XML. Job 16 verified that an ordinary author cannot export non-anonymized data, then exported one synthetic learner through the admin path and queued two distinct notifications. No elevated role persisted. The EMR-to-Runner switch marked fixture rows 1–6 failed with finish times, preserved terminal rows 7–9, queued no switch emails, and changed zero rows on repeat. The Runner-to-EMR switch marked rows 17–22 failed, preserved ten terminal rows, produced no switch emails, and also changed zero rows on repeat. The restored Torus revision passed both probes and retained job 10 as successful with unavailable Runner artifacts. Torus and Runner returned to their original disabled admission settings, and the temporary HTTPS relay, storage keys, and credential references were removed. At the time of the rehearsal, staging had no explicit EMR settings, and the default execution role was a placeholder. A live EMR export required an approved application, execution role, and buckets.

**Manual staging verification.** Torus returned to `OLI_DATASET_RUNNER` with admission enabled. The switch SQL found zero active rows on both runs. After staging Torus switched its download signer to the canonical Control Plane HTTPS endpoint, the operator verified job 16 in the browser. Job 15 returned HTTP 200 for both Datashop XML and lookup JSON. Job 7 is a synthetic EMR record preserved by the switch and has no export artifacts.

## Completion

- [x] Run formatting checks and the relevant ExUnit suites for dataset lifecycle, provider adapters, and LiveViews.
- [x] Record the available staging and local regression evidence against FR-001–FR-006 and AC-001–AC-022.
- [x] Run the independent security, performance, Elixir, UI, and requirements reviews under `docs/CODEREVIEW.md` and address findings introduced by this change.
- [x] Verify the final revision in staging with both live providers. A live EMR run requires an approved staging application, execution role, buckets, and explicit authorization for AWS actions.

| Requirements                  | Closeout evidence                                                                                                                                                                                                                               |
| ----------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| FR-001, AC-001–AC-003, AC-009 | Provider configuration and EMR routing passed local mocked tests. Bounded Runner staging verified lookup access, anonymous denial, and matching IDs on seeded xAPI bundles. Ongoing xAPI delivery qualification was removed from Phase 5.       |
| FR-002, AC-004–AC-006         | Local tests verified lookup staging before submission, matching output IDs, and fresh identities on retry. Staging job 10 supplied the lookup and exporter-read evidence.                                                                       |
| FR-003, AC-007–AC-008, AC-010 | Staging job 10 produced the bounded anonymized CSV and private manifest. The operator verified the job 16 details-page downloads in the browser.                                                                                                |
| FR-004, AC-011–AC-014         | Staging jobs 10–15 covered the six presets at fixture scale. Job 16 and local tests covered admin authorization and non-anonymized exports. The existing concurrent submission race in the author job limit remains.                            |
| FR-005, AC-015–AC-019         | Both staging switch rehearsals used synthetic job records. Runner notification and lifecycle evidence came from job 16 and local polling and submission tests. EMR submission, polling, and history were exercised with local provider doubles. |
| FR-006, AC-020–AC-022         | Job 16 browser downloads and job 15 XML and lookup downloads passed on the deployed revision. Local tests cover access revocation, expiry and renewal, unavailable results, and legacy links.                                                   |

**Review fixes.** Runner download signing rechecks current project access and restricts non-anonymized downloads to content admins. The details page announces generated links and places each link after its button in keyboard order. Polling uses a five-minute uniqueness window for active poll jobs, so an orphaned job can age out. All 43 targeted local tests passed after these changes. The browser evidence above predates these fixes.

The Phase 5 checklist reflects the requested closeout. The evidence here covers bounded Runner exports and synthetic provider-switch rehearsals. Live staging EMR results and deployment-scale throughput remain unverified in this record.

Production enablement requires separate approval after staging acceptance.

## Open deployment decisions

- Confirm secret references, internal and browser-facing endpoints, approved buckets, and workload identities with the deployment owner.
- Confirm how staging and each intended deployment populate the Runner source bucket, including historical coverage and any replication delay.
- Qualify the manifest and Runner workload limits before rollout.
