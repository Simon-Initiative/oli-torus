# Implementation plan: extend time for in-progress timed exams (MER-6275)

## Scope

- Ticket: [MER-6275](https://eliterate.atlassian.net/browse/MER-6275) (implements TRIAGE-2644).
- Scope agreed beyond the ticket text, and proposed to the reporter in a ticket comment:
  - Extensions apply to in-progress attempts from every writer that can move a deadline: assessment
    settings (single and bulk apply), the scheduler, and student exception create/delete.
  - The server checks the real deadline before any automatic submission.
  - Open browsers are updated: live on basic pages, check-before-expiry (plus optional polling) on
    adaptive pages. Students see a short "Your time has been extended by X minutes" notice.
  - Bulk "Extend time" action for students currently taking an exam.
  - **Blocking time reductions** for in-progress attempts (pending reporter confirmation). It must
    stay revertible on its own; see the guard design below.
- Delivery: a single PR to `master` from `MER-6275-extend-time-for-in-progress-timed-exams` (base
  `394f295c5a`, `origin/master`). Each phase below is one commit (or a contiguous run of commits) that
  compiles and passes its own tests, so reviewers can read the PR commit by commit.

### Definitions

- **Open attempt:** a graded `resource_attempts` row with `lifecycle_state = :active`.
- **Cutoff:** when an open attempt stops being able to work. It is the effective deadline
  (`Settings.determine_effective_deadline/2`) when late submit is disallowed, and unbounded otherwise
  (no deadline, or late submit allowed).
- **Impact of a change:** for each open attempt, the cutoff before vs. after the change. An attempt is
  *extended* (later cutoff), *shortened* (earlier cutoff, including unbounded to bounded) or
  *unchanged*.

### Design for revertibility of the blocking

- The reconciliation core (Phase 1) handles **both directions**. It reschedules, creates or cancels
  jobs whether the cutoff moves later or earlier. Without the guard, every change still leaves the
  jobs, the server-side checks and the browsers consistent.
- The blocking lives in one module (`TimeReductionGuard`, final name TBD). It reads the impact and
  returns `:ok` or `{:error, {:shortens_in_progress, count}}`. Each writer calls it at one marked hook
  point, inside the writer's transaction.
- All guard wiring, guard UI messages, the bulk-apply "skip time settings" behavior and the guard
  tests ship together in the **last commit** of the PR (Phase 9). No later commit touches it, so
  removing the blocking is a clean `git revert` of that commit (before merge, or as a follow-up PR
  after merge), with no change to the other phases.

## Phase 1: Deadline impact and reconciliation core, applied to single assessment settings updates

Goal: section-level setting changes correctly move the auto-submit of every open attempt.

- [ ] Add a domain module in `lib/oli/delivery/settings/` (for example
  `InProgressDeadlines`) that, given a section, a resource and the before/after settings, loads the
  open attempts and their student exceptions in a bounded number of queries and computes the impact
  per attempt with `Settings.combine/3` and `Settings.determine_effective_deadline/2`. Include
  attempts that have no job (late submit allowed, or no deadline before the change).
- [ ] Add reconciliation in the same module. Per impacted attempt, it cancels stale jobs, inserts jobs
  at the new cutoff plus the existing one-minute slack, and links the new job IDs. It handles attempts
  whose stored job ID is stale or whose job is not scheduled. Job writes are batched; replace the
  quadratic list building in `AutoSubmitCustodian.update_job_ids/2`.
- [ ] Return a summary (`extended`, `shortened`, `unchanged` counts and the attempt GUIDs with their
  new cutoffs) to support the confirmation, the guard and the broadcasts.
- [ ] Use it from `Oli.Delivery.Settings.Audited.AssessmentSettings.update/5` for `time_limit`,
  `grace_period`, `end_date`, `late_submit` and `scheduling_type` changes. Replace
  `maybe_cancel_auto_submit/3` and `maybe_adjust_auto_submit/3`. This fixes
  `AutoSubmitCustodian.adjust/5`, which today reschedules every job to exactly the new end date plus
  one minute. That ignores the grace period (the server cuts students off before the deadline their
  page shows), ignores per-attempt time limits, and does not check whether that time is already past
  (a past due date submits open attempts right after the instructor saves).
- [ ] Switching late submit from allow to disallow creates jobs for open attempts that now have a
  cutoff. Today no job is created, so the attempt stays active, and a later submit is recorded as not
  late.
- [ ] Concurrency: make attempt start (`PageLifecycle.start/6` and the start paths that pass
  pre-read settings: prologue, retake/rollover) read settings consistently with a concurrent settings
  write, so a new attempt either sees the new settings or is reconciled by the write. Decide between
  locking the section resource row at start (`FOR SHARE`) and re-reading settings under the
  transaction. Document the chosen lock order (section, then section resources by ID, then attempts).
- [ ] After commit, broadcast an attempt-scoped "deadline changed" message for Phases 6 and 7. The
  payload carries what the browser needs, not only the cutoff: the effective deadline (from
  `determine_effective_deadline/2`, possibly nil), whether the page should auto-submit
  (`late_submit == :disallow`), and a monotonically increasing version. Broadcast whenever either
  value changes for an open attempt. With late submit allowed, the cutoff stays unbounded, but the
  displayed deadline can still move, and allow↔disallow flips the auto-submit flag.

Verification:
- ExUnit for impact and reconciliation: time-limit-only, due-date-only and both-cap cases, grace
  period, student exceptions overriding each field, late submit allow↔disallow, attempts without
  jobs, stale job IDs, cutoff already past.
- Regression tests for the confirmed current-behavior bugs: an end-date change keeps the grace
  period, an end-date change respects a binding time limit, a due date moved into the past respects
  the grace period, and allow→disallow creates jobs for open attempts. These come from the temporary
  tests that confirmed today's behavior; rebuild them as permanent tests.
- Regression: existing auto-submit, assessment settings and student exception tests pass.
- Measure the save path with many open attempts (for example 500 and 5,000) and record the timings in
  the PR.

## Phase 2: Server-side deadline checks before automatic submission

Goal: no automatic submission happens before the attempt's current cutoff, whatever the browser or a
stale job believes.

- [ ] `AutoSubmit.Worker.perform/1`: under the attempt's lock, check that the job is still the
  attempt's linked job and that the current cutoff has passed. Otherwise exit without finalizing, and
  reschedule if the attempt is unlinked.
- [ ] Distinguish an automatic (timer) submission from an intentional one in both entry points.
  Today they are indistinguishable:
  - The basic timer hooks click `#submit_answers`, whose `DelayedSubmit` hook
    (`assets/src/hooks/delayed_submit.ts`) disables the inputs, shows "Submitting Answers..." and
    pushes `finalize_attempt` with no params.
  - Adaptive `LessonDeadlineDialog` calls `finalizePageAttempt` without a marker, ignores the result
    and redirects.

  Changes:
  - The timer hooks push their own event (for example `finalize_attempt` with `%{"auto" => true}`)
    instead of clicking the button.
  - `finalizePageAttempt` (`assets/src/data/persistence/page_lifecycle.ts`) and
    `OliWeb.Api.PageLifecycleController` accept an `auto` flag.
  - The server rejects only flagged requests made before the cutoff, and returns the current
    deadline. Intentional submit, instructor submit, restart and embedded completion keep their
    current behavior.
  - On rejection, the basic page re-enables its inputs and button and restarts the timer with the
    returned deadline. The adaptive page takes the new deadline, stays on the page and does not
    redirect.
- [ ] Mount-time auto-submit of expired attempts (`lesson_live` and the adaptive mount check) uses
  the same cutoff check.
- [ ] Chromeless adaptive pages: today, when the open attempt's deadline has passed, the redirect plug
  (`redirect_by_attempt_state.ex`) sends the student to the prologue instead of submitting. "Begin"
  then fails with "You already have an active attempt". After a switch to late submit disallow, no
  job exists, so the student stays blocked. Make that path finalize the expired attempt (or route it to
  the same expiry handling as the other page types). First confirm the blocked case manually; so far
  it comes from reading the code only.

Verification:
- ExUnit for the worker (stale job, extended cutoff, unlinked attempt, normal expiry) and for both
  entry points (automatic before/after cutoff, intentional submit unaffected).
- Test for the chromeless adaptive expired-attempt path (finalized, not stuck on the prologue).
- Jest and LiveView tests: a rejected automatic submit restores the page (inputs enabled, timer
  restarted) on basic pages, and keeps the student on the adaptive page.

## Phase 3: Instructor confirmation on extension (single setting edits)

Goal: when a single setting edit extends open attempts, the instructor confirms first.

- [ ] Add a dry-run of the Phase 1 impact for the assessment settings table, computed when saving.
- [ ] In `OliWeb.Sections.AssessmentSettings.SettingsTable`, show "There are N students currently
  taking this exam. The new time will also apply to them. Continue?" only when `extended > 0`. Use the
  count from the save-time impact, and report the applied count after saving.
- [ ] Follow `.agents/ui-workflow` only if a Figma design is provided. Otherwise reuse the existing
  confirmation modal pattern of the table.

Verification:
- LiveView tests: modal shown only with extended open attempts, cancel leaves settings unchanged,
  confirm applies and reschedules.

## Phase 4: Bulk apply reconciliation

Goal: bulk apply moves the auto-submits of open attempts on every target assessment.

- [ ] In `AssessmentSettings.bulk_apply/3`, compute the impact per target assessment inside the
  existing transaction and reconcile, batching across assessments.
- [ ] Broadcast after commit as in Phase 1.

Verification:
- ExUnit for bulk apply across several assessments with open attempts.
- Measure the lock time with a large section and record it in the PR.

## Phase 5: Scheduler and student exception create/delete

Goal: every other writer that moves a cutoff reconciles open attempts.

- [ ] `Oli.Delivery.Sections.Audited.Schedule.update/4` and `clear/2`: reconcile the affected
  resources, including end dates moved by a start-date shift.
- [ ] `StudentExceptions` create and delete: reconcile the student's open attempt. Edit already does
  this, so move it onto the shared core.

Verification:
- ExUnit for scheduler moves (later, earlier, cleared) and for exception create/delete with open
  attempts.

## Phase 6: Live deadline update on basic pages

Goal: an open basic page picks up a new cutoff without a reload and tells the student.

- [ ] `lesson_live` subscribes to the attempt-scoped topic and forwards the deadline and the
  auto-submit flag with `push_event`. Ignore versions older than the last one applied.
- [ ] Handle a deadline that disappears (nil: stop the timer and hide it) and one that appears where
  there was none. Today the timer element is only rendered when `@effective_end_time` is set
  (`lesson_live.ex`), so render a hook container that can start a timer later.
- [ ] Refactor `assets/src/hooks/countdown_timer.ts` and `end_date_timer.ts`: keep the interval on
  the hook, restart it on `handleEvent`, clear it in `destroyed()`, and refresh from current data on
  reconnect.
- [ ] Make the time-limit countdown (`countdown_timer.ts`) count to the effective cutoff. Today it
  counts to start + time limit and compares against the real deadline only once, on load, so an
  earlier due date is never shown while the countdown runs.
- [ ] Show the notice "Your time has been extended by X minutes" for about 10 seconds in an
  `aria-live="polite"` region. It must be visible even when the countdown itself is hidden (end-date
  timer above 5 minutes). Choosing between the inline notice and a toast is a UI decision to make on a
  live preview.

Verification:
- Jest tests for both hooks: restart, notice lifetime, cleanup.
- LiveView test: the broadcast results in a `push_event` with the new cutoff.
- Manual check with two tabs and a reconnect.

## Phase 7: Adaptive pages

Goal: adaptive delivery never auto-submits on a stale deadline and shows the extension.

- [ ] Move the adaptive deadline and `lateSubmit` (`Delivery.tsx`, `effectiveEndTime`) into state
  that can be updated, including a deadline that disappears or appears. `DeadlineTimer.tsx` already
  restarts when `deadline` changes.
- [ ] Before showing `LessonDeadlineDialog` and auto-finalizing, ask the server for the current
  cutoff (Phase 2 response or a light endpoint). If it was extended, update the deadline, show the
  notice and continue.
- [ ] Optional: poll the light endpoint every 1–2 minutes while the attempt is open, so the notice
  shows soon after the extension.
- [ ] Cover the "with chrome" (iframe) and chromeless variants.

Verification:
- Jest tests for the deadline state, the check-before-expiry flow and the notice.
- Controller or API tests for the cutoff endpoint, including authorization (the student's own attempt
  only).

## Phase 8: Bulk "Extend time" action

Goal: an instructor adds X minutes to every student currently taking an exam.

- [ ] Migration created with `mix ecto.gen.migration`, with explicit `up/0` and `down/0`: a nullable
  integer column on `resource_attempts` (for example `extended_minutes`). No default, so the change is
  metadata-only on the large table.
- [ ] `Settings.determine_effective_deadline/2` adds the attempt's extension on top of the effective
  deadline, whichever cap binds, so a due-date-bound student can submit after the due date.
  Extensions accumulate.
- [ ] `Settings.was_late?/3` also includes the extension. Its `read_by` + late-submit-allowed clause
  computes its own `inserted_at + time_limit + grace_period` instead of calling
  `determine_effective_deadline/2`, so without this, extended students would be marked late inside
  their extension.
- [ ] Domain action: in one transaction, apply the extension to the open attempts at confirm time,
  reconcile, record an audit event, and broadcast after commit. Expose it as a public command on the
  `Oli.Delivery.Settings.Audited` facade taking an `Oli.Auditing.Context`; the LiveView must not call
  it directly.
- [ ] Audit catalog work:
  - classify the new column for `ResourceAttempt` in
    `lib/oli/auditing/event_catalog/fields.ex` (otherwise
    `test/oli/auditing/field_policy_drift_test.exs` fails),
  - add the event (for example `in_progress_time_extended`) to
    `lib/oli/auditing/event_catalog/definitions.ex` with its example in
    `Oli.Auditing.EventExamples`,
  - regenerate `docs/design-docs/audit-log-events.md`.
- [ ] UI: an "N in progress" indicator and an "Extend time" button on the settings row, visible only
  with open attempts, and a confirmation "Add [15] minutes to the N students currently taking this
  exam." Report the applied count after confirmation.

Verification:
- Migration up and down verified locally.
- ExUnit for the deadline math (time-limit-bound, due-date-bound, repeated extensions, retakes
  unaffected), the action and its audit event.
- ExUnit: `read_by` + late submit allowed + extended → not late within the extension.
- Audit catalog tests pass, including the field policy drift test.
- LiveView test for the button and modal.

## Phase 9: Block time reductions for in-progress attempts (revertible guard)

Goal: a change cannot shorten the cutoff of any open attempt. Last commit of the PR, self-contained
so that it can be reverted on its own.

- [ ] Add the guard module. Given a Phase 1 impact, it returns `:ok` or
  `{:error, {:shortens_in_progress, count}}`.
- [ ] Wire it at one hook point per writer, inside the transaction: single assessment settings
  update, scheduler update/clear, and student exceptions: `StudentExceptions.set/6` for both the
  create and the edit branch, and delete. Creating an exception with an earlier due date or a smaller
  time limit for a student mid-exam also shortens their cutoff.
- [ ] Bulk apply: following the existing scoring-mode pattern, skip the time settings (time limit,
  grace period, late submit) on target assessments where they would shorten an open attempt, apply
  the rest, and report which assessments were skipped. Add the matching warning to the bulk apply
  confirmation.
- [ ] UI messages: "This change would reduce the time of N students currently taking this exam."
  Define how a blocked scheduler change is shown (the scheduler moves many dates at once).

Verification:
- ExUnit for every guarded writer: shortened (blocked), extended or unchanged (allowed), no open
  attempts (allowed), late submit allowed (adding a limit allowed), creating a shortening student
  exception (blocked).
- Revert check: on a scratch branch, revert this commit and run the suite. Phases 1–8 must stay green.

## Final completion

- [ ] Integration checks: full `mix test` (clean ExUnit output), `yarn test` for the changed hooks
  and adaptive delivery, and an end-to-end manual pass on a preview: extend, reduce (blocked),
  bulk apply, scheduler, basic and adaptive pages with open tabs.
- [ ] Requirements coverage assessed against the ticket and the agreed scope above.
- [ ] Complete deliverable reviewed independently after all phases, applying `.review/` guidelines
  (security, performance, Elixir, UI, audit).

Record concise verification results, material deviations and remaining blockers here.

## Unresolved decisions

- Reporter confirmation of the blocking (Phase 9). If declined, revert or drop the Phase 9 commit. Showing a
  "time reduced" notice to students would then be a follow-up.
- Lock strategy for attempt start versus settings writes (Phase 1).
- Inline notice versus toast for students (Phase 6), decided on a live preview.
- Whether adaptive polling (Phase 7, optional task) ships.
- Whether Phase 8 (bulk "Extend time") stays in this ticket or becomes a follow-up.
