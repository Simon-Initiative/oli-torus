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

- [ ] Write the operator runbook. Document runtime settings and secret references, private endpoint and prefix permissions, xAPI source routing, and how operators handle lookup objects or remote runs left by an interrupted submission. Include the FDD's stop, SQL update, verification, and restart procedure for provider or destination changes and rollback. Explain the visible failure state for active jobs, how remote work can continue, and what authors see when earlier artifacts are unavailable.
- [ ] Before enabling Runner admission in staging, verify the deployed version, token and identities, approved endpoints and buckets, matching chunk ceilings, workload bounds, lookup writes, and anonymous denial. Confirm historical and current `section/` bundles match Torus project, section, resource IDs, and event categories. Where copying or replication is needed, verify it preserves keys and contents and record its delay. Preserve AWS ingestion routing.
- [ ] Run a bounded anonymized CSV through Torus first. Record the Torus row ID, Runner job ID, output ID, bucket, context key, and digest. Confirm the runtime exporter reads that exact private object, Runner succeeds, and the private manifest and expected fixture row exist. Download the CSV and lookup from Torus as an authorized author.
- [ ] Run all six presets through Torus and compare CSV fields and Datashop XML records with fixtures independently of chunk boundaries. Exercise qualified input, chunk, and output limits, authorized non-anonymized export, terminal emails, and browser link expiry and renewal. Verify AWS export and downloads. Rehearse the provider switch and switch-back on staging with every active status and existing terminal history. Check the SQL updates zero rows on its second run, old active rows receive no provider calls or emails, new submissions use the selected provider, and old completed jobs stay visible when artifacts are unavailable. Covers AC-003, AC-007–AC-010, AC-013, AC-015–AC-016, and AC-020–AC-022.

## Completion

- [ ] Run formatting checks and the relevant ExUnit suites for dataset lifecycle, provider adapters, and LiveViews. Run the integrated regression checks with both providers and record staging evidence against FR-001–FR-006 and AC-001–AC-022.
- [ ] Obtain a final independent review of the full implementation, tests, and runbook under `docs/CODEREVIEW.md` and the applicable `.review/` guides. Resolve findings before declaring the implementation complete.

Production enablement requires separate approval after staging acceptance.

## Open deployment decisions

- Confirm secret references, internal and browser-facing endpoints, approved buckets, and workload identities with the deployment owner.
- Confirm how staging and each intended deployment populate the Runner source bucket, including historical coverage and any replication delay.
- Qualify the manifest and Runner workload limits before rollout.
