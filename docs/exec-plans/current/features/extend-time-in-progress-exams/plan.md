# Implementation plan: extend time for in-progress timed exams (MER-6275)

## Scope

- Ticket: [MER-6275](https://eliterate.atlassian.net/browse/MER-6275) (implements TRIAGE-2644).
- Scope agreed beyond the ticket text, and proposed to the reporter in a ticket comment:
  - Extensions apply to in-progress attempts from every writer that can move a deadline: assessment
    settings (single and bulk apply), the scheduler, and student exception create/delete.
  - The server checks the real deadline before any automatic submission.
  - Open browsers are updated: live on basic pages and on
    adaptive pages. Students see a short "Your time has been extended by 30m" notice.
  - Bulk "Extend time" action for students currently taking an exam.
  - **Blocking time reductions** for in-progress attempts (pending reporter confirmation). It must
    stay revertible on its own; see the guard design below.
- Delivery: a single PR to `master` from `MER-6275-extend-time-for-in-progress-timed-exams` (base
  `394f295c5a`, `origin/master`). Each phase below is one commit (or a contiguous run of commits) that
  compiles and passes its own tests, so reviewers can read the PR commit by commit.

### Definitions

- **Open attempt:** a graded `resource_attempts` row with `lifecycle_state = :active`.
- **Deadline** is when the student's work is due. `Settings.determine_effective_deadline/2`
  applies the student's time limit and any binding due date, then adds the grace period.
  With neither limit, the deadline is `nil`.
- **Cutoff** is when the student must stop working. It equals the deadline when late
  submissions are disallowed. If late submissions are allowed or there is no deadline,
  the cutoff is `nil` (unbounded).
- **`was_late`** records whether Torus marked the attempt as late at submission.
  `Settings.was_late?/3` returns `true` only when the policy allows late submissions
  and the student submits strictly after the effective deadline. When late submissions
  are disallowed, it always returns `false`, even if the auto-submit job runs after the cutoff.
- **Impact of a change:** for each open attempt, the cutoff before vs. after the change. An attempt is
  *extended* (later cutoff), *shortened* (earlier cutoff, including unbounded to bounded) or
  *unchanged*. With late submissions allowed before and after there is no cutoff, so the deadline
  decides: it is also *extended* when it moves later, or is removed, while still ahead of now.
  (Added in Phase 9, so that giving time is judged like taking it away.)

For example, Bruno's exam is due at 11:00 with five minutes of grace and no earlier
individual limit. His deadline stays at 11:05 under either policy.

| Late submissions | Deadline | Cutoff | Submission | `was_late` |
|---|---|---|---|---|
| Allowed | 11:05 | `nil` | Bruno submits at 11:05 | `false` |
| Allowed | 11:05 | `nil` | Bruno submits at 11:10 | `true` |
| Disallowed | 11:05 | 11:05 | The server auto-submits at 11:06 | `false` |

The extra minute gives the browser time to submit. It does not extend Bruno's cutoff.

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

- [x] Add a domain module in `lib/oli/delivery/settings/` (for example
  `InProgressDeadlines`) that, given a section, a resource and the before/after settings, loads the
  open attempts and their student exceptions in a bounded number of queries and computes the impact
  per attempt with `Settings.combine/3` and `Settings.determine_effective_deadline/2`. Include
  attempts that have no job (late submit allowed, or no deadline before the change).
- [x] Add reconciliation in the same module. Per impacted attempt, it cancels stale jobs, inserts jobs
  at the new cutoff plus the existing one-minute slack, and links the new job IDs. It handles attempts
  whose stored job ID is stale or whose job is not scheduled. Job writes are batched; replace the
  quadratic list building in `AutoSubmitCustodian.update_job_ids/2`.
- [x] Return a summary (`extended`, `shortened`, `unchanged` counts and the attempt GUIDs with their
  new cutoffs) to support the confirmation, the guard and the broadcasts.
- [x] Use it from `Oli.Delivery.Settings.Audited.AssessmentSettings.update/5` for `time_limit`,
  `grace_period`, `end_date`, `late_submit` and `scheduling_type` changes. Replace
  `maybe_cancel_auto_submit/3` and `maybe_adjust_auto_submit/3`. This fixes
  `AutoSubmitCustodian.adjust/5`, which today reschedules every job to exactly the new end date plus
  one minute. That ignores the grace period (the server cuts students off before the deadline their
  page shows), ignores per-attempt time limits, and does not check whether that time is already past
  (a past due date submits open attempts right after the instructor saves).
- [x] Switching late submit from allow to disallow creates jobs for open attempts that now have a
  cutoff. Today no job is created, so the attempt stays active, and a later submit is recorded as not
  late.
- [x] Graded starts (including prologue and retakes) and revision rollover read the section
  resource with `FOR SHARE` and combine student exceptions inside the transaction. Rereading
  alone leaves a gap before insertion. The writer's `FOR NO KEY UPDATE` waits for starts
  without serializing starts against each other. Lock order when needed is section, section
  resources by ID, then attempts by ID. Rollover locks before closing the previous attempt.
  A serializable start retries the entire transaction up to twice on serialization failure.
- [x] Include extended, shortened and unchanged cutoff counts in
  `assessment_settings_changed.details.in_progress_attempts` for single-assessment timing
  changes, including changes to `scheduling_type` alone. Record zero counts when there are
  no open attempts. Omit the summary for unrelated edits and exclude individual attempt data.
- [x] After commit, broadcast an attempt-scoped "deadline changed" message for Phases 6 and 7. The
  payload carries what the browser needs, not only the cutoff: the effective deadline (from
  `determine_effective_deadline/2`, possibly nil), whether the page should auto-submit
  (`late_submit == :disallow`), and a monotonically increasing version. Broadcast whenever either
  value changes for an open attempt. With late submit allowed, the cutoff stays unbounded, but the
  displayed deadline can still move, and allow↔disallow flips the auto-submit flag.

### Why we replace auto-submit jobs

Keep correctly scheduled jobs. When a cutoff moves, cancel the old job through Oban and
link a replacement in the same transaction. If the cutoff disappears, clear the link.
Updating `scheduled_at` in place would save
writes, but it cannot delay a worker that has already picked up the job. Cancellation
can also race with execution. A fresh job ID lets the Phase 2 worker detect that its job
has been superseded by comparing its ID with the attempt's `auto_submit_job_id`. It must
also check the current cutoff under the attempt lock before submitting.

Replacement costs an insert and an update to the attempt link. We batch these writes
and use the same insertion path when the original job is missing or already cancelled.

### Phase 1 verification criteria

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

Phase 1 verification:

- The four permanent regression tests failed on the original implementation (16 tests, 4 failures)
  and passed after reconciliation. The targeted delivery, settings, LiveView and scenario run
  reported 492 tests, 0 failures (41 excluded). The deadline version sequence was migrated, rolled back and migrated again.
- A permanent stale-settings regression covers start and revision rollover. Two temporary
  multi-connection PostgreSQL checks verified both lock orders. A blocked start used the new
  limit after the writer committed. A blocked writer replaced the newly committed start's job.
- Local PostgreSQL, ExUnit SQL sandbox, five consecutive audited single-assessment saves per size.
  Each save raised the binding time limit by one minute for distinct students, replacing every
  existing job. Timings include audit, cache refresh and PubSub without connected browsers.
  Fixture creation, warm-up and verification of job count and schedule were outside the timer.
  At 500 open attempts the median was 41.4 ms (32.0–47.1 ms). At 5,000 it was 513.7 ms
  (454.6–576.7 ms). These are local measurements without concurrent starts or production commit I/O.
- An elapsed cutoff retains its actual timestamp plus one minute. Once that instant has passed,
  the job is immediately eligible. The worker's independent deadline check belongs to Phase 2.

## Phase 2: Server-side deadline checks before automatic submission

Goal: no automatic submission happens before the attempt's current cutoff, whatever the browser or a
stale job believes.

- [x] `AutoSubmit.Worker.perform/1`: under the attempt's lock, check that the job is still the
  attempt's linked job and that the current cutoff has passed. Otherwise exit without finalizing, and
  reschedule if the attempt is unlinked.
- [x] Distinguish an automatic (timer) submission from an intentional one in both entry points.
  Before this phase the two actions were indistinguishable.
  - The basic timer hooks clicked `#submit_answers`, whose `DelayedSubmit` hook
    (`assets/src/hooks/delayed_submit.ts`) disabled the inputs, showed "Submitting Answers..." and
    pushed `finalize_attempt` with no params.
  - Adaptive `LessonDeadlineDialog` called `finalizePageAttempt` without a marker, ignored the result
    and redirected.

  Changes:
  - The timer hooks push their own event (`finalize_attempt` with `%{"auto" => true}`)
    instead of clicking the button.
  - `finalizePageAttempt` (`assets/src/data/persistence/page_lifecycle.ts`) and
    `OliWeb.Api.PageLifecycleController` accept an `auto` flag.
  - The server rejects only flagged requests made before the cutoff, and returns the current
    deadline. Intentional submit, instructor submit, restart and embedded completion keep their
    current behavior.
  - On rejection, the basic page re-enables its inputs and button and restarts the timer with the
    returned deadline. The adaptive page takes the new deadline, stays on the page and does not
    redirect.
- [x] Mount-time auto-submit of expired attempts (`lesson_live` and the adaptive mount check) uses
  the same cutoff check.
- [x] Use the server's effective deadline when mounting the basic countdown (moved from Phase 6).
  Recalculating from the original time limit could undo an extension during mount or miss an
  earlier due date. Keep the countdown hidden during grace. When late work is allowed, show
  the late notice at the effective deadline and leave the attempt open.
- [x] Chromeless adaptive pages route active attempts through the fullscreen controller.
  After access checks, the controller rechecks expiry through the same finalization path before
  returning the student to the prologue. If an extension wins the lock, it reloads the lesson.

### Phase 2 verification

- Before the fix, a temporary Phoenix LiveView reproduction followed the redirect to the prologue
  and clicked Begin. It returned "You already have an active attempt" for an overdue attempt
  without a job. The permanent regression follows the fullscreen route and checks the persisted
  submission state. This was exercised through the test harness, without a graphical browser.
- The first regression run had 8 failures in 241 tests. The expanded ExUnit run reported 598 tests,
  0 failures (39 excluded), covering stale, early, unlinked and expired jobs, automatic and
  intentional submissions, late policy and re-entry. A secure reconnect test failed once and
  passed on the repeat run with the same seed (851736).
- The Phoenix and delivery Jest suites passed (63 tests). Fake clocks verify control restoration,
  timer restart, removal of a deadline, and the adaptive dialog waiting for confirmed submission.
  Three of four additional basic countdown cases failed before switching to the server deadline.
  All four passed afterward, covering an extension during mount, an earlier due date, the hidden
  grace period and the late notice without automatic submission. The project type check, ESLint
  and formatting checks passed.

## Phase 3: Instructor confirmation on extension (single setting edits)

Goal: when a single setting edit extends open attempts, the instructor confirms first.

- [x] Add a dry-run of the Phase 1 impact for the assessment settings table, computed when saving.
- [x] In `OliWeb.Sections.AssessmentSettings.SettingsTable`, show "This change will extend the time for
  N students currently taking this exam. Continue?" only when `extended > 0`. Use the
  count from the save-time impact, and report the applied count after saving.
- [x] Reuse `OliWeb.Components.Modal` to focus Cancel on entry and keep keyboard navigation
  inside the dialog. Restore focus by selector because cancellation replaces the form.

The single-edit command computes impact under the section resource lock before writing.
When confirmation is needed, it releases the locks without saving or scheduling jobs.
Confirming replays the proposed edit in a new transaction. The dialog counts open attempts
whose cutoff would move later or disappear. The success message reports how many actually
received the extension.

For example, Ana, Bruno and Carla are taking an exam with a 30-minute limit, no due date
and late submissions disabled. The instructor raises the limit to 45 minutes. Carla has
a 60-minute individual override, so her cutoff stays the same. The dialog counts Ana and
Bruno (2). Ana submits while the dialog is open. When the instructor confirms, only Bruno
receives more time, so the success message reports 1.

An instructor can edit a second field while waiting for the first change to reach the
server and open the dialog. Moving focus into the dialog triggers `blur`, which can send
the second field's pending change immediately. While confirmation is pending, the table
keeps the first edit and remounts the form with saved values. The instructor must reapply
the second edit after resolving the first.

### Phase 3 verification

The new time-limit regression test failed before the fix because the edit saved without
prompting. It now verifies that a reduction saves directly, cancellation preserves the
setting and scheduled job, and confirmation replaces the job. A second LiveView test
covers a student submitting while the instructor considers a due date extension.
It verifies that the preview writes no audit event and the final message reports zero
extensions after the student submits.

An isolated Chrome check used the rendered dialog and Phoenix LiveView's focus helpers.
Focus started on Cancel, Tab and Shift+Tab cycled between the buttons, and focus returned
to the replacement input on close. The LiveView suite also covers cancellation by Escape.

With a simulated 400 ms server response, Chrome reproduced the second change firing as
the dialog opened. A separate LiveView regression test replayed both events. Before the
fix, confirming saved a 30-minute limit and 10 minutes of grace. After the fix, it saves
the requested 45-minute limit and preserves the original 5 minutes of grace. The Chrome
checks ran independently of the server tests and are outside the automated suite.

The following three suites passed together (118 tests, 0 failures, 6.4 seconds).

```sh
mix test test/oli_web/live/sections/assessment_settings/settings_live_test.exs \
  test/oli/delivery/sections/assessment_settings_test.exs \
  test/oli/delivery/settings/audited_test.exs
```

## Phase 4: Bulk apply reconciliation

Goal: bulk apply moves the auto-submits of open attempts on every target assessment.

- [x] In `Oli.Delivery.Settings.Audited.AssessmentSettings.bulk_apply/3`, compute the impact per target assessment inside the
  existing transaction and reconcile, batching across assessments.
- [x] Broadcast after commit as in Phase 1.

- [x] Warn instructors in the existing Bulk Apply dialog without querying open attempts
  before confirmation. The dialog says “Changes to time settings will also apply to
  students currently taking these exams.” Phase 9 covers restrictions on reductions.

The transaction compares the locked targets with their persisted settings. One query
locks active attempts in ID order across all targets with timing changes. Each attempt
uses its own assessment settings and student exception. Job repairs share batches of
up to 500 across assessments. Each audit event carries only that assessment's counts.
A failed audit rolls back the settings and jobs together and publishes nothing.

### Phase 4 review decisions

- Keep the existing lock order and timeout behavior. A slow finalization can delay
  bulk apply while it holds the section and target locks. Starts on other targets
  may wait too. The measurements below exclude this contention.
- Keep audit validation in the existing write path. The UI builds the context from
  the authenticated actor. Prevalidating it would only save work on invalid contexts
  and would still require rollback if the audit insert failed.
- After commit, request the depot refresh before broadcasting deadlines, as for
  individual edits. The distributed coordinator updates ETS asynchronously. A failure
  in that background update does not interrupt the caller. An exception during the
  post-commit read or dispatch can still prevent a deadline notification. Phase 2
  rechecks the cutoff before automatic submission even if a timer misses the update.

### Phase 4 verification

The regression initially failed because the old job was still scheduled. Tests now
cover an extension and a reduction in one operation, rollback, the untouched source,
repeat application, and a student whose exception preserves a mandatory cutoff on
only one target. The audit assertions verify that removing a mandatory cutoff counts
as an extension and that a timing change with no open attempts records three zeros.
The LiveView test checks the warning in the confirmation dialog.

A permanent regression test creates 300 attempts on one target and 250 on another
with `Repo.insert_all`. The first batch includes both targets, leaving 50 attempts
for the second. The test verifies cancellation of all 550 original jobs, each new
job's attempt GUID and schedule, and separate audit counts of 300 and 250.
Across five local runs with matching ExUnit seeds, the audit suite median rose
from 1.7 s to 1.8 s. The test itself took a median of 109.5 ms (96.3–136.9 ms).

The following suites passed together (131 tests, 0 failures, 7.2 seconds).

```sh
mix test test/oli/delivery/settings/audited_test.exs \
  test/oli_web/live/sections/assessment_settings/settings_live_test.exs \
  test/oli/delivery/sections/assessment_settings_test.exs \
  test/oli/delivery/attempts/auto_submit/worker_test.exs
```

### Bulk apply timings for the PR

Local PostgreSQL in the ExUnit SQL sandbox, ten target assessments with equal numbers
of distinct students. After a warm-up at 30 minutes, five consecutive bulk saves raised
the time limit by one minute each. Every save replaced every target job. Setup and
verification of the linked job count and schedule were outside the timer.

| Open attempts | Section lock interval, median (range) | Full command, median (range) |
| ---: | ---: | ---: |
| 500 | 40.1 ms (26.0–60.7) | 41.8 ms (27.5–65.1) |
| 5,000 | 496.2 ms (358.6–647.2) | 509.9 ms (367.4–660.0) |

Ecto query telemetry measured the interval from completion of the section lock query
through the command's commit event. This approximates the critical section. The sandbox
uses an outer transaction, so this does not measure physical lock release or production
commit I/O. Full command timings include cache refresh and PubSub without connected
browsers. There were no concurrent writers.

## Phase 5: Scheduler and student exception create/delete

Goal: every other writer that moves a cutoff reconciles open attempts.

- [x] `Oli.Delivery.Sections.Audited.Schedule.update/4` and `clear/2`: reconcile the affected
  resources, including end dates moved by a start-date shift.
- [x] `StudentExceptions` create and delete: reconcile the student's open attempt. Edit already does
  this, so move it onto the shared core.

Verification:
- [x] ExUnit for scheduler moves (later, earlier, cleared) and for exception create/delete with open
  attempts.

### Phase 5 implementation notes

- The scheduler compares the locked rows before the write with the rows the update
  actually returns. An end date moved by a start-date shift therefore counts even when
  the request did not name it. Clearing a schedule recomputes the cutoff from any remaining
  time limit or student exception, and cancels the job when no cutoff remains.
- `StudentExceptions.set/6` and `remove/4` lock the section resource first, even when the
  exception does not exist yet. The order is section resource, exceptions, then attempts.
  This is the same order as starts and section edits.
- The previous edit-only maintenance code was removed. Create, edit, and delete use
  `InProgressDeadlines.reconcile_exceptions/3`. It filters open attempts to students whose
  timing overrides changed. It uses the locked old exception (nil on creation) for the
  old deadline and the written row for the new deadline.
- Exceptions live in their own table. A SERIALIZABLE start whose snapshot predates the
  exception could wait for the lock and then read the stale override. When timing changed,
  the write touches the section resource row (`updated_at` set to itself). The start's
  `FOR SHARE` then sees a newer row version and retries through the existing retry path,
  and no setting changes.
- Broadcasts run only after commit, and only when at least one open attempt changed.
- Audit events record the effect on open attempts, as `assessment_settings_changed` does.
  Both writers now reconcile before recording, in the same transaction, so a failed audit
  still rolls back the jobs.
  - `curriculum_schedule_changed.details.in_progress_attempts` carries extended, shortened
    and unchanged counts per assessment when its timing changed, zeros included. A change
    that cannot move a cutoff, such as a start-date-only shift on a `read_by` item, omits it.
  - `student_exception_created`, `_updated` and `_deleted` carry
    `details.in_progress_attempt` with `change` (`extended`, `shortened` or `unchanged`),
    `previous_cutoff` and `cutoff` (ISO 8601, `null` when unbounded). Each event covers one
    student, so a count would always be 0 or 1. The two cutoffs give the net extension, which
    `changes` alone cannot show: a created exception has no recorded inherited value. The
    impact query already computed them, so no extra read is needed. The key is present only
    when the student's timing changed while they had an open attempt.
  - Section-level events (settings and schedule) keep aggregate counts only. Each student's
    net change depends on their start time, and individual attempt data stays out of those
    events. Their `changes` show the nominal before and after.
  - Both keys are registered in the event catalog with examples.
    `docs/design-docs/audit-log-events.md` was regenerated.

### Phase 5 verification

The five new regressions failed before the fix because the old job was still scheduled
or linked. They covered moving the due date later and earlier, clearing the schedule,
creating and editing an exception, and deleting exceptions. Each test checks the job's
`scheduled_at` and the link on the attempt. The exception tests also check that other
students' attempts keep their jobs.

The same tests assert the audit details. Moving the due date to 2 hours records one
shortened attempt and moving it to 2 days records one extended. Clearing the schedule
counts as an extension. The exception events record the change and both cutoffs:
`shortened` from 1,450 to 40 minutes after the start (a 30-minute limit plus grace), then
`extended` to 70 minutes. Both deletions record `shortened` from no cutoff (late submission
allowed) to 1,450 minutes. A student without an open attempt gets no detail.

`mix format --check-formatted` and `mix compile --warnings-as-errors` are clean.
A run of every test file that touches scheduling, gating, settings, exceptions,
auto-submit, or the audit catalog and UI passed (1,626 tests, 0 failures).
`Oli.Auditing.PartitionsTest` failed once in an earlier run but passed alone and in the
final run. It creates audit table partitions and does not exercise this change.

## Phase 6: Live deadline update on basic pages

Goal: an open basic page picks up a new cutoff without a reload and tells the student.

- [x] `lesson_live` subscribes to the attempt-scoped topic and forwards the deadline and the
  auto-submit flag with `push_event`. Ignore versions older than the last one applied.
- [x] Handle a deadline that disappears (nil: stop the timer and hide it) and one that appears where
  there was none. Today the timer element is only rendered when `@effective_end_time` is set
  (`lesson_live.ex`), so render a hook container that can start a timer later.
- [x] Refactor `assets/src/hooks/countdown_timer.ts` and `end_date_timer.ts`: keep the interval on
  the hook, restart it on `handleEvent`, clear it in `destroyed()`, and refresh from current data on
  reconnect.
- [x] Calculate the extension in the browser from the last effective deadline applied for this
  attempt and the new absolute deadline from the server. Compare instants before replacing
  local state. A server delta would describe only the last edit if the browser missed updates.
  Show a numeric extension only when both deadlines exist and the new one is later. Handle
  an added or removed deadline separately. Initial load establishes the baseline.
- [x] Show the notice "Your time has been extended by 30m" for about 10 seconds in an
  `aria-live="polite"` region. It must be visible even when the countdown itself is hidden (end-date
  timer above 5 minutes). Choosing between the inline notice and a toast is a UI decision to make on a
  live preview.

Verification:
- Jest tests for both hooks: restart, notice lifetime, cleanup. If the browser goes from
  11:00 to 11:30 after missing 11:15, show 30 minutes once. Replaying 11:30 shows no notice.
- LiveView test: the broadcast results in a `push_event` with the new cutoff.
- Manual check with two tabs and a reconnect.

### Phase 6 implementation notes

- The timer stays conditionally rendered instead of always rendering an empty container.
  The broadcast updates the LiveView assigns. When a deadline appears, LiveView inserts the
  element and the hook mounts with fresh data. When it disappears, LiveView removes the
  element and `destroyed()` clears the interval. Each mode has its own element id
  (`countdown_timer_display` for a time limit, `end_date_timer_display` for a due date only),
  so a change of mode replaces the element and mounts the right hook.
- While the element exists, `phx-update="ignore"` keeps the hook in place. A
  `deadline_changed` push carries the absolute deadline, `serverTime`, `autoSubmit`, and
  `gracePeriodInMins`.
- The broadcast payload now includes `time_limit` and `grace_period`, which choose the
  display mode and the timed countdown. Both come from the settings already combined for
  the impact, so there is no extra query. A change to either one now notifies the attempt
  even when the cutoff does not move. Audit counts still compare cutoffs only.
- LessonLive ignores a version lower than or equal to the last one it applied. It also
  pushes the current deadline on every connected mount. After a reconnect, a hook that
  survived the disconnect catches up on a missed change. On first load, the hook ignores
  the unchanged deadline.
- Initial deadlines now use milliseconds, like pushed updates. Second precision could
  make a time-limit deadline look about a second later and show a false extension.
- The hook measures the extension from the last server deadline it applied. It shows
  "Your time has been extended by 30m" in the countdown's units: minutes and seconds,
  never hours, leaving out a zero part ("30m", "10m 37s", "30s", "90m"). An extension
  under one second is ignored. The notice sits in a
  `role="status"` `aria-live="polite"` span next to the countdown, so the notice stays
  visible while the end-date countdown is hidden. The notice clears after 10 seconds.
  The recovery reply from `finalize_attempt` uses the same path.

### Phase 6 verification

- LiveView tests (failing before the change):
  - a real single-assessment extension pushes the new deadline and updates the element;
  - a lower version after a higher one is ignored;
  - a timer appears from no deadline, switches to the time-limit mode with the pushed
    grace, switches back, and disappears.
- Jest tests for the hook (all failing before the rewrite):
  - restarting with a pushed deadline;
  - device clock skew;
  - a new grace period;
  - the notice lasting 10 seconds;
  - a missed 11:15 update showing 30 minutes once, and a replay showing nothing;
  - no notice for an unchanged or earlier deadline;
  - the notice while the end-date countdown is hidden;
  - the singular form;
  - removal;
  - cleanup on destroy.
- Results:
  - `yarn jest test/hooks`: 128 tests passed.
  - Prettier, ESLint, and `tsc` are clean for the changed files.
  - Backend suites for settings, attempts, lesson LiveView, page delivery, the assessment
    settings LiveView, and section updates passed (543 tests, 0 failures).
- Manual check on a local dev server with two student tabs. Deadline changes used the
  audited settings write that the instructor page performs.
  - Both tabs showed a 30-minute extension at once, and the notice cleared after 10 seconds.
  - A tab disconnected during a second extension showed it after reconnecting. This found
    that LiveView replaces the timer element on rejoin, so the hook now keeps the last
    applied deadline per attempt in `sessionStorage`. A Jest test covers this case.
  - Switching to a time limit changed the timer mode without a notice for the shorter
    cutoff, and removing every deadline removed the timer.
- UI decision: the notice stays inline under the countdown, right-aligned with it on wider
  screens (`sm:text-right`), and visible for 10 seconds.


## Phase 7: Adaptive pages

Goal: adaptive delivery never auto-submits on a stale deadline and shows the extension.

- [x] Move the adaptive deadline and `lateSubmit` (`Delivery.tsx`, `effectiveEndTime`) into state
  that can be updated, including a deadline that disappears or appears. `DeadlineTimer.tsx` already
  restarts when `deadline` changes.
- [x] Before showing `LessonDeadlineDialog` and auto-finalizing, ask the server for the current
  cutoff (the Phase 2 response). If it was extended, update the deadline, show the notice and
  continue.
- [x] Use the Phase 6 browser calculation for the notice. Compare the last applied deadline for this
  attempt with the server's absolute deadline so multiple edits produce one notice for the full
  extension.
- [x] Push changes to open lessons instead of polling (see below).
- [x] Cover the "with chrome" (iframe), chromeless and secure assessment variants.

Implementation notes:
- Graded adaptive lessons are controller pages (`PageDeliveryController.page_fullscreen`), including
  secure assessments and the iframe inside the "with chrome" LiveView. Secure pages with course
  chrome render the same React app inside LiveView. No LiveView process can push to the controller
  pages, so the lesson joins `deadline:<guid>` on a new read-only socket
  (`OliWeb.DeadlineSocket`, `/v1/deadline`). It forwards the Phase 6 broadcast in every variant.
  The channel topic differs from the PubSub topic `attempt_deadline:<guid>`: Phoenix subscribes a
  channel to its own topic, so a shared name would deliver each change twice.
- The socket authenticates with the browser session, which Phoenix loads only with a valid CSRF
  token. `OliWeb.UserSocket` cannot be used: secure assessment sessions deliberately get no client
  token (MER-6005). The socket id is the session's live socket id, so signing out and
  `POST /secure-assessment/exit` disconnect it.
- `OliWeb.AttemptDeadlineChannel` joins only the session user's open graded attempt, through the same
  `SecureAssessments.authorize/4` policy as the attempt's other requests: a secure session may only
  watch the exam it was admitted to, and an ordinary session cannot watch a secure exam. It sends the
  current deadline on join (correcting clock skew and catching up after a reconnect), forwards newer
  versions only, and ignores browser input. Like the secure assessment LiveView hook, it reloads the
  session by token id and re-authorizes the attempt on join and before every push; a revoked
  session, a submitted attempt, or an exam made secure under an ordinary session closes the
  channel, and the client then closes its socket.
- `useLiveDeadline` (`assets/src/apps/delivery/useLiveDeadline.ts`) owns the deadline for
  `DeadlineTimer`. It applies pushes, refreshed props and the timing `DeadlineTimer` gets at zero,
  ignores a repeated deadline so a reconnect cannot cancel a submission in flight, and shows the
  notice for 10 seconds below the timer, even while the timer hides with over an hour left. Review,
  preview and attempts without a GUID do not connect. Student Preview attempts are real attempts and
  connect.
- The notice text, format and sessionStorage baseline moved to `assets/src/utils/deadline_notice.ts`,
  shared with the basic page countdown.
- Secure basic pages (Phase 6) redirected the student to `/secure-assessment/restricted` on a deadline
  change, because the secure LiveView hook denies unlisted messages. The hook now allows
  `deadline_changed` only for the attempt the session is taking.
- Initial props stay in whole seconds: attempt start times and dates are stored as `:utc_datetime`,
  so deadlines never carry milliseconds.

Verification:
- Channel tests: session connect and socket id, join of the student's own open graded attempt with
  the current deadline, newer versions forwarded and older ignored, other students', submitted,
  ungraded and unknown attempts rejected, secure scope enforced both ways, browser input ignored.
- Jest tests for the deadline state, the notice, clock skew, a late-policy change, a removed
  deadline, a reload after an extension, refreshed props, disabled modes, the channel client
  (CSRF, refused join, cleanup) and the timing reported by `DeadlineTimer` at zero.
- LiveView tests for the secure basic page: an extension reaches the timer without leaving the exam,
  and a change for another attempt is still denied.

## Phase 8: Bulk "Extend time" action

Goal: an instructor adds X minutes to every student currently taking an exam.

- [x] Migration created with `mix ecto.gen.migration`, with explicit `up/0` and `down/0`: an integer column
  `resource_attempts.extended_minutes`, `null: false, default: 0`. A constant default is stored in
  the catalog, so the large table is not rewritten.
- [x] `Settings.determine_effective_deadline/2` adds the attempt's extension on top of the effective
  deadline, whichever cap binds, so a due-date-bound student can submit after the due date.
  Extensions accumulate.
- [x] `Settings.was_late?/3` also includes the extension. Its `read_by` + late-submit-allowed clause
  computes its own `inserted_at + time_limit + grace_period` instead of calling
  `determine_effective_deadline/2`, so without this, extended students would be marked late inside
  their extension.
- [x] Domain action: in one transaction, apply the extension to the open attempts at confirm time,
  reconcile, record an audit event, and broadcast after commit. Expose it as a public command on the
  `Oli.Delivery.Settings.Audited` facade taking an `Oli.Auditing.Context`; the LiveView must not call
  it directly.
- [x] Audit catalog work:
  - classify the new column for `ResourceAttempt` in
    `lib/oli/auditing/event_catalog/fields.ex` (otherwise
    `test/oli/auditing/field_policy_drift_test.exs` fails),
  - add the event (for example `in_progress_time_extended`) to
    `lib/oli/auditing/event_catalog/definitions.ex` with its example in
    `Oli.Auditing.EventExamples`,
  - regenerate `docs/design-docs/audit-log-events.md`.
- [x] UI: an "N in progress" indicator and an "Extend time" button on the settings row, visible only
  with open attempts, and a confirmation "Add [15] minutes to the N students currently taking this
  exam." Report the applied count after confirmation.

Decisions (agreed before implementation):
- Phase 8 stays in this ticket. The reporter confirmed the Phase 9 blocking on the ticket
  (2026-12-22).
- The indicator and button sit under the assessment name ("N in progress · Extend time"), not in
  a new column, and only when N > 0. N comes from one grouped count on load; the applied count
  is recomputed at confirm time and reported.
- Minutes: a whole number from 1 to 1440, default 15.
- Once time has been added, the row and the dialog show it ("up to +N min added") while students
  are still taking the exam. N is the largest extension among open attempts, from the same grouped
  query as the count. A permanent history of extensions for instructors is out of scope.
- A help tooltip on the row (`OliWeb.Components.Tooltip`, hover, focus and touch) explains extra
  time; the dialog repeats that it adds up, cannot be undone and skips later or submitted students.
- Every open attempt is extended, including one whose cutoff passed while its auto-submit has not
  run yet (a student offline at zero gets time back if the new cutoff is in the future). A
  submitted attempt is not reopened.
- Students are notified only after the transaction commits, with the extension, the job repair
  and the audit event in it.

Verification:
- Migration up and down verified locally.
- ExUnit for the deadline math (time-limit-bound, due-date-bound, repeated extensions, retakes
  unaffected), the action and its audit event.
- ExUnit: `read_by` + late submit allowed + extended → not late within the extension.
- Audit catalog tests pass, including the field policy drift test.
- LiveView test for the button and modal.

### Phase 8 review fixes

- "Extend time" checks the instructor's permission again at confirm time, because the role can
  change while the page is open and an extension cannot be undone. The other settings actions of
  that table still check only at mount.
- The adaptive deadline channel subscribes before it reads the attempt, so a change committed
  during the join is not lost. No automated test: the window cannot be forced reliably.
- The home's latest assignments take the last attempt from the current section only. Sections can
  share revisions, so state, start time and extension could come from another section.
- The home's latest assignments use the student's effective due date (with exceptions), and a
  timed exam that disallows late submissions but has no due date no longer fails to render.
- If the last student submits while the dialog is open, focus moves to the assessment link, since
  the "Extend time" button is gone.

### Phase 8 verification

- Migration run, rolled back and run again locally.
- Manual check on a local server: the instructor adds 20 minutes, the student's open exam shows
  the notice and the new time, and the home's "Time Remaining" includes it.
- Accessibility checked by hand in Chrome: keyboard path, focus trap, Escape, focus return
  (including to the assessment link) and AA contrast in light and dark mode. Not tested with a
  screen reader.

## Phase 9: Block time reductions for in-progress attempts (revertible guard)

Goal: a change cannot shorten the cutoff of any open attempt. Last commit of the PR, self-contained
so that it can be reverted on its own.

- [x] Add the guard module. Given a Phase 1 impact, it returns `:ok` or
  `{:error, {:shortens_in_progress, count}}`.
- [x] Wire it at one hook point per writer, inside the transaction: single assessment settings
  update, scheduler update/clear, and student exceptions: `StudentExceptions.set/6` for both the
  create and the edit branch, and delete. Creating an exception with an earlier due date or a smaller
  time limit for a student mid-exam also shortens their cutoff.
- [x] Bulk apply: following the existing scoring-mode pattern, skip the time settings (time limit,
  grace period, late start and late submit) on target assessments where they would shorten an open attempt, apply
  the rest, and report which assessments were skipped. Add the matching warning to the bulk apply
  confirmation.
- [x] UI messages: "This change would reduce the time of N students currently taking this exam."
  Define how a blocked scheduler change is shown (the scheduler moves many dates at once).

Decisions (agreed before implementation; they replace the bullets above where they differ):

- **What is blocked**, per open attempt:
  - its cutoff appears, or moves earlier than a cutoff still in the future;
  - its deadline is still in the future and moves earlier, even with late submissions allowed,
    because the work would be marked late.
  Adding a deadline where there was none, with late submissions allowed, is permitted: abandoned
  attempts stay open forever and would otherwise block the assessment's settings. A deadline that
  already passed does not count.
- **Single setting and student exceptions** (create, edit, delete): the whole change is rejected.
- **Scheduler:** nothing is saved. The dialog names the exams and students, keeps the unsaved
  changes on screen and offers to undo only the blocked date changes; the instructor then saves
  again.
- **Bulk apply:** time limit, grace period and late submission are all skipped on an affected
  assessment; everything else applies. A dry run when the dialog opens reports who gets more time
  and which assessments are skipped, and it is recomputed on confirm.
- The guard returns the conflicts per assessment with the affected user ids, not only a count.
  Names are read only when there is something to report, up to 10 students and then "and N more".

Dialog copy (both use collapsed "Show details" sections):

- Bulk apply, "Confirm Bulk Apply": "Apply the {name} settings to all other assessments?", then up
  to three sections, each shown only when it applies:
  - "Will get more time": "{n} students taking an exam right now will get more time as soon as you
    apply."
  - "Time settings will not change on {n} exam(s)": "You can't take time away from students while
    they are taking an exam." Details: "Time limit, grace period and late submission stay as they
    are." and "Would be cut off earlier" or "Would be marked late", with names.
  - "Scoring mode will not change on {n} exam(s)": "It can't change once students have started an
    exam." Details: exam names.
  - "All other selected settings will be applied." only when a "will not change" section shows.
- Bulk apply, message after confirming, only when something was skipped: "Settings applied. Time
  settings were not changed for {n} exam(s) that students are taking." No names: the dialog lists
  them. The dialog lists every exam; the cap of 10 applies to student names only.
- Scheduler, "Your schedule was not saved": section "Due date cannot change on {n} exam(s)" with
  the same rule sentence; details per exam: current due date, new date, consequence and names.
  Footer: "Your other changes are still on screen, but nothing has been saved yet." Buttons:
  "Close" and "Undo all changes to this exam only" (plural: "Undo all changes to these {n}
  exams only"). Undo restores the whole saved exam, not only its due date, so its dates can never
  end up crossed; the label says so.
- Both show the consequence that matches the exam's late submission policy.

Verification:
- ExUnit for every guarded writer: shortened (blocked), extended or unchanged (allowed), no open
  attempts (allowed), late submit allowed (adding a limit allowed), creating a shortening student
  exception (blocked).
- Revert check: on a scratch branch, revert this commit and run the suite. Phases 1–8 must stay green.

Results:
- Full `mix test`: 12,071 tests, 1 intermittent failure in `JSONValidationTest` (passes alone).
  Full Jest: 2,208 tests passed. Formatting, ESLint and the scheduler type check are clean.
- Revert check: without this commit the tree is the previous commit, run on its own: 12,050
  tests, 1 intermittent secure reconnect failure in `PrologueLiveTest` (passes alone).
- Manual browser pass: every blocked and allowed flow, and secure assessments launched from a
  local Moodle with the plugin's diagnostic bypass. Not run inside Safe Exam Browser.
- Independent review: eight findings; six fixed, the screen-wide permission re-check (preexisting)
  and gates and enrollment transfers (out of the ticket's scope) left as they are.
- Secure adaptive exams do not load their content in a secure session (preexisting, not changed);
  their countdown and extensions work.

## Final completion

- [ ] Integration checks: full `mix test` (clean ExUnit output), `yarn test` for the changed hooks
  and adaptive delivery, and an end-to-end manual pass on a preview: extend, reduce (blocked),
  bulk apply, scheduler, basic and adaptive pages with open tabs.
- [x] Requirements coverage assessed against the ticket and the agreed scope above. Everything
  requested, including both nice-to-haves, is implemented. The confirmation before an extension
  appears in assessment settings and bulk apply only; the schedule and student exceptions extend
  without asking, which is accepted.
- [x] Complete deliverable reviewed independently after all phases, applying `.review/` guidelines
  (security, performance, Elixir, UI, audit). Four findings:
  - Fixed: tabs opened before the deploy would submit the exam at once, because their old timer
    needs two attributes the page no longer sent. They are sent again and can be removed in a later
    release.
  - Fixed: the adaptive channel could push an outdated snapshot after a newer change.
  - Accepted: a change saved while the lesson page loads is missed until the timer reaches zero,
    where the server check corrects it.
  - Accepted: an exception saved while an attempt is starting can be read stale; the auto-submit
    job checks the current cutoff again. The race predates this branch.

Record concise verification results, material deviations and remaining blockers here.

## Unresolved decisions

- Inline notice versus toast for students (Phase 6), decided on a live preview.
