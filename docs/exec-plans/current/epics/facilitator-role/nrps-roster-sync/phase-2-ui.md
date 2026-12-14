# Phase 2 — Instructor and administrator roster sync UI

An instructor or authorized administrator can open **Roster Synchronization** from Manage, request a full LMS roster, leave, and return to inspect and approve the proposed changes. Another authorized reviewer can pick up the run. Phase 1 already retrieves, validates, reconciles, applies and audits the roster. Phase 2 connects one LiveView to that service and adds historical enrollment filters to the existing roster and gradebook. [Phase 1 operation and headless example](phase-1-infrastructure.md#operating-the-headless-service)

## 1. Close two gaps at the Delivery boundary

Make these two additions in `lib/oli/delivery/roster_sync.ex` and cover them through its public API before wiring the screen.

- [x] **Readable run history.** The authorized projections from `summary/2`, `get_run/3` and `list_runs/3` include requester and approver labels. Names resolve in batches with an actor type and ID fallback when a name is missing. The stored requester also captures linked accounts at request time so unlinking an account later cannot bypass independent approval. Only the primary actor key and display label are exposed to the UI.
- [x] **Refresh a stale preview without approving it.** If an enrollment changes during review, `get_run/3` returns `can_confirm?: false` and `approval: {:error, :stale_preview}`. Reading the run leaves it stale. `request/2` returns the existing open run. Use the authorized `refresh_preview/3` command accepting the run ID and displayed reference, plus a `can_refresh?` capability for the viewer. Reuse the existing locked requeue path for a stale, unexpired preview with the same verified scope. A duplicate or superseded click reloads the current run. The replacement preview requires a separate approval. For an expired preview, show the expiry, let maintenance close it, and offer a new request when the section reports `can_request?`. A changed LMS binding goes to administrator review.

**Gate.** Service tests prove that a mixed user/author history page displays the correct actors and that two reviewers refreshing an obsolete preview cannot approve it, replace a newer preview or queue duplicate work. The existing headless request → preview → confirm → apply test remains the reference for the screen.

## 2. Add the Manage entry and page

- [x] Add **Roster Synchronization** to the Manage group in `lib/oli_web/live/sections/overview_view.ex`. Add `/sections/:section_slug/manage/roster_sync` to the `:manage_section` live session in `lib/oli_web/router.ex`, backed by `OliWeb.Sections.RosterSyncLive`. Reuse the dashboard layout, Manage breadcrumbs, browser timezone and unauthorized redirect used by `OliWeb.Grades.GradebookView`.
- [x] Resolve the actor from the authenticated session for both the link and direct visits. The Manage mount accepts content and account administrators as well as system administrators. The sync service accepts a system-admin author, an eligible active section instructor or context administrator, or an appropriately scoped LMS administrator. Use the service's authorization for the actual identity. For dual user/author sessions give a genuine system-admin author precedence, otherwise use the signed-in delivery user when present. Check preview-session restrictions before choosing the actor. On an unauthorized summary, omit the entry from Manage and deny direct visits. This also covers Direct Delivery, blueprints, and viewers whose only role is learner or Facilitator.
- [x] Manage calls `availability/2` for the link. The sync page reads `summary/2` for availability and counts. `capability: {:ok, "preview"}` permits retrieval and inspection. `{:ok, "apply"}` also permits eligible approvals. Show **Synchronize Roster** when `can_request?` is true and link to the current run when one is open. For authorized LTI sections with `{:error, :unavailable}`, explain that an administrator can check the LMS connection and scope configuration. `:scope_changed` calls for verification of the course binding. Keep previous runs reachable in both cases. These codes are the available diagnostic detail.

## 3. Wire the LiveView to the implemented API

| Interaction | Implementation |
| --- | --- |
| Open, bookmark or reconnect | On connected mount, `subscribe(actor, section.id)` returns `:ok` on success. Subscribe before the first connected read. Load `summary/2` and the initial `list_runs/3` history page. Honor a validated positive integer `?run_id=` via `get_run/3`, otherwise select the open run or latest attempt. Handle a missing or cross-section run as unavailable. Keep a selected historical run on screen when another run starts. |
| Request or approve | `request/2` and `confirm/3` return `{:ok, %Run{}}`, including a duplicate accepted command. Use the ID and reload the authorized projection. Bind **Apply changes** to the run ID and exact `preview_ref` rendered with the review button. Send `%{run_id: id, preview_ref: ref}` to `confirm/3`. A stale click must lead to a fresh review. The worker reports when application actually commits. |
| Progress and access | Handle `{:roster_sync_updated, section_id, run_id}` as an invalidation. Coalesce page-by-page notifications and reload the visible run's progress. On a state change refresh history, and on completion refresh the section counts and latest success. Use one low-frequency refresh while a run is open to recover missed messages and observe expiry. Re-read on reconnect and reauthorize all commands and detail requests. On loss of access clear protected assigns and redirect. |
| Inspect changes | Use `list_changes/4` on demand. Pass the displayed `preview_ref` for proposed rows and the selected primary outcome as a string in the `:outcome` option. Allow only the material outcomes listed below. Preview reads lock the section and recompute the bounded plan. Fetch a page on opening details, changing filter/page or receiving a new preview. Discard displayed rows when the service returns a stale, expired or changed-scope preview. Progress notifications only need the run read. |
| Page through history or changes | Both APIs return `{:ok, rows}`. The last row of every nonempty page carries an opaque `:cursor`. Default size is 50, supported range 1–200. Use a **Next** or **Load more** control with the returned cursor, handle an empty final page, and clear the cursor when run, preview, status or filter changes. On `:invalid_page`, restart that listing. |

Keep socket state to selection, filter, cursors, refresh scheduling and the latest authorized display data. Use Phoenix components for rendering and localized copy. Delivery owns permissions, deadlines, retries, safety decisions, counts and writes. Keep network calls, database queries and job operations in their existing backend modules.

## 4. Display progress, review and results

```text
Manage / Roster Synchronization
Course and connected LMS                         Preview only / Apply enabled
Active enrollments · Unenrolled · Last successful sync · Latest attempt

Review proposed changes                          Expires at 10:45 AM
1 new · 1 to unenroll · 4 unchanged
View proposed changes                            Apply changes

History   Requested by | Started | Finished | Status | Changes | Details
```

Explain that sync can add a student before their first launch. A withdrawal preserves coursework, progress, grades and assigned roles. A returning student can regain access through an active roster entry or a valid LTI launch. Independently managed enrollments retain local access. Manual role overrides retain the assigned roles through synchronization.

| Persisted state | What the instructor sees |
| --- | --- |
| `:queued` or `:running` | Use `step` to distinguish retrieval from application. Show `pages` and `retrieved` as pages and unique memberships observed in the current retrieval attempt. Show `retry_at` when populated. Use accessible progress text while the total is unknown. |
| `:awaiting_confirmation` / `:preview` | Show proposed counts, affected people, expiry, and `approval`. Render **Apply changes** only when `can_confirm?`. Use **Refresh preview** for the stale case described above. `:apply_disabled` explains preview-only operation when the scope is in preview mode. An empty roster with withdrawals or a requester losing management rights requires a different authorized administrator. A last-manager block calls for preserving an eligible manager and reviewing a fresh roster. Use `reason` to explain why and `approval` for what this viewer can do. |
| `:completed` | Show `committed_changes` and the five primary enrollment counts (`new`, `reactivated`, `unenrolled`, `updated`, `unchanged`) from the string-keyed `counts` map. Show the unique LMS membership count separately. Role changes and independent enrollments preserved are separate, overlapping measures. Observation-only changes can count as updated. A zero-write run completes automatically. List committed affected rows from `list_changes/4`. Keep the latest successful run visible even after a later failure. |
| `:failed` | Show the run ID and zero committed changes. Translate the bounded reason into an action, e.g. try again after a communication failure, contact the LMS administrator for credentials or scope, correct invalid roster data, or contact Torus support for an internal error. Distinguish a worker failure recorded as `"unauthorized"` from the current viewer receiving `{:error, :unauthorized}` on a read. The latter ends page access. |

Proposed and committed detail rows contain an outcome, reason and before/after enrollment facts with role IDs. Use the shared context-role labels for display and show changes to status or roles where applicable. New users can lack a Torus ID or name. Give an unnamed member a neutral row label. Use plain names in this table because the API supplies no student-detail permission. Limit filters to material primary outcomes. Unchanged members have a count and no change rows. Render only the listed display fields, including the LMS issuer, course title, course context and requester/approver labels.

## 5. Connect historical roster and gradebook filters

| Surface | Required wiring and acceptance |
| --- | --- |
| **Students** | The dashboard's `do_handle_students_params/3` calls `InstructorDashboard.Helpers.get_students/3`. Both helper paths currently call `Sections.enrolled_students/2`, whose default `:current_roster` excludes withdrawals. Pass the explicit status to `Sections.enrolled_students/3` for the Students view. Update `get_dropdown_options/1`, `Students.decode_params/1`, and the existing component's filters. Offer **Active** (default, `:enrolled`), **Unenrolled** and **All** within the roster's role scope. Pass `:all` only for the explicit All selection. Preserve the existing suspended, invitation, payment and non-student filters and the cohorts used by other dashboard tabs. Use the returned enrollment status for row labels. |
| **Selection and historical links** | Reset paging and prune bulk selection when the filter changes. Use only eligible active rows for select-all, recipient counts and sending. The email worker already rechecks eligibility. `lib/oli_web/live/sections/enrollments_table_model.ex` currently makes every name a student dashboard link. Render plain text for a historical row unless that destination supports an authorized historical read. Keep active-only controls off withdrawn rows. |
| **Assessment Scores and gradebook CSV** | In `lib/oli_web/components/delivery/quiz_scores/quiz_scores.ex`, pass the same allowlisted status to both the paged roster query (`EnrollmentBrowseOptions.status`, `require_learner: true`) and score loading. `Grading.generate_gradebook_for_section/2` already accepts status. The paged view calls `Grading.gradebook_rows/3` with the selected students and assessments. The section-wide CSV uses `Grading.export_csv/2` with an active default and spreadsheet-formula escaping. Pass the selection through the section-wide CSV link and `PageDeliveryController.export_gradebook/2` under its existing authorization. Verify the displayed and exported historical score, status and row count agree. Preserve the individual-student score flow. |

## Verification and handoff

- [x] Cover the two Delivery additions, status-aware queries and CSV selection in backend tests. Reuse the Phase 1 fixtures and commands in `test/oli/delivery/roster_sync/roster_sync_test.exs` for run states. Keep HTTP, reconciliation, safety-policy permutations and worker recovery covered by their existing suites.
- [x] Keep the new LiveView suite to three wiring flows. **Navigation and access** covers Manage, direct URLs, unavailable LTI history and a denied actor. **Request and return** covers an open run from another session, a persisted progress update followed by a notification, reconnect and paged history. **Review and apply** covers preview-only or restricted approval, the reference actually clicked in a stale tab, refresh, and committed results. Seed or drive durable states deterministically.
- [x] Extend the existing `students_tab_test.exs`, `gradebook_view_live_test.exs` and controller tests for filter defaults, historical status, retained scores and active recipients. Exercise keyboard access, focus and status announcements in one Manage → request → leave/return → review → apply smoke flow against a controlled roster.
- [x] Run the focused web tests with the headless contract suite. The same roster and authorized approval must produce the same counts and affected users from Elixir and from the screen.
- [ ] Verify the configured course binding against an institutional LMS in preview mode before enabling applies for that scope.

### Implementation verification

The new page lives at `/sections/:section_slug/manage/roster_sync`. The backend suite reported 26 doctests, 10,962 tests and zero failures (78 excluded). The focused run reported 245 tests with zero failures and included nightly roster cases at 100, 1,000 and 10,000 members. A Chrome smoke test used a local PostgreSQL database and a controlled LMS to exercise Manage navigation, keyboard request and approval, leaving and returning through a bookmarked run, live status announcements, and inspecting the committed member.

The final review covered the UI, Elixir implementation, security and performance. Regression coverage includes linked reviewer accounts (including unlinking after a request), revocation before apply, identity resolution in another course during review, withdrawn learners' recorded interactions and scores, scoped CSV exports with formula escaping, and session invalidation after access changes. The gradebook fetches scores for the displayed page, and a sync only asks users with changed access to recheck their enrollment.
