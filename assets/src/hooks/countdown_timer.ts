import type { DeadlineReply } from 'data/persistence/page_lifecycle';
import { delaySubmission } from './delayed_submit';

/** A pushed deadline change. Grace and the attempt are present when LessonLive pushes it. */
export type DeadlineUpdate = DeadlineReply & {
  gracePeriodInMins?: number | null;
  attemptGuid?: string;
};

const NOTICE_MS = 10000;
const MINUTE_MS = 60000;

/*
 * The last deadline this tab applied, per attempt. LiveView replaces the timer
 * element when it rejoins after a disconnect or switches the timer mode, so the
 * new hook would otherwise compare against a deadline that already includes the
 * extension and miss the notice. "none" records a removed deadline, so one that
 * comes back is treated as new rather than as an extension.
 */
const storageKey = (guid: string) => `torus-attempt-deadline:${guid}`;

function recall(guid: string | undefined): number | null | undefined {
  if (!guid) return undefined;
  try {
    const value = sessionStorage.getItem(storageKey(guid));
    if (value === null) return undefined;
    return value === 'none' ? null : Number(value);
  } catch {
    return undefined;
  }
}

function remember(guid: string | undefined, deadline: number | null) {
  if (!guid) return;
  try {
    sessionStorage.setItem(storageKey(guid), deadline === null ? 'none' : String(deadline));
  } catch {
    // Storage can be unavailable (private mode quotas); the notice is best effort.
  }
}

// LiveView removes the timer element before dispatching the push that removed the
// deadline, so only this window listener sees that change.
if (typeof window !== 'undefined') {
  window.addEventListener('phx:deadline_changed', (event: Event) => {
    const update = (event as CustomEvent<DeadlineUpdate>).detail;
    if (update && update.deadline === null) remember(update.attemptGuid, null);
  });
}

/**
 * Runs the LiveView countdown for timed and end-date-only assessments.
 *
 * An instructor can move the deadline while the page is open. LessonLive pushes
 * `deadline_changed` with the new absolute deadline, and the hook restarts the
 * countdown. The extension shown to the student is measured from the last deadline
 * this hook applied, not from the edit, so a browser that missed an update still
 * shows the full change once. Replaying the same deadline shows nothing.
 *
 * If the countdown still reaches zero before an extension arrives, clicking Submit
 * Answers would look like a voluntary early submission. Send the auto flag so
 * LessonLive checks the current cutoff and can return updated timing to restore
 * the form and resume the countdown.
 */
export const CountdownTimer = {
  mounted() {
    const { effectiveTimeInMs, gracePeriodInMins, autoSubmit, submitButtonId, attemptGuid } =
      this.el.dataset;
    // The end-date timer has no grace attribute and only shows the final five minutes.
    const timed = gracePeriodInMins !== undefined;
    let grace = Number(gracePeriodInMins || 0) * MINUTE_MS;
    let automatic = autoSubmit === 'true';
    // Server-clock deadline last applied, for comparing instants across updates
    let applied: number | null = effectiveTimeInMs ? Number(effectiveTimeInMs) : null;
    let running = false;
    // Whether a server push has placed the deadline on this device's clock yet
    let synced = false;
    let interval: ReturnType<typeof setInterval> | undefined;
    let noticeTimeout: ReturnType<typeof setTimeout> | undefined;
    let cancel: (() => void) | undefined;
    let destroyed = false;

    // The notice lives beside the countdown so it is announced and visible even
    // while the end-date countdown is hidden.
    const display = document.createElement('span');
    const notice = document.createElement('span');
    notice.setAttribute('role', 'status');
    notice.setAttribute('aria-live', 'polite');
    notice.className = 'block text-base';
    this.el.replaceChildren(display, notice);

    const stop = () => {
      clearInterval(interval);
      running = false;
      cancel?.();
      cancel = undefined;
    };

    // Minutes and seconds like the countdown, so the notice compares with it at a glance.
    const announceExtension = (from: number | null | undefined, to: number | null) => {
      if (from == null || to === null || to - from < 1000) return;
      clearTimeout(noticeTimeout);
      notice.textContent = `Your time has been extended by ${formatExtension(to - from)}`;
      noticeTimeout = setTimeout(() => (notice.textContent = ''), NOTICE_MS);
    };

    const start = (deadline: number) => {
      stop();
      running = true;

      const tick = () => {
        const now = Date.now();
        if (now < deadline) {
          const visible = timed ? now < deadline - grace : deadline - now < 300000;
          display.textContent = visible ? formatTimerMessage(deadline - grace, now) : '';
          return;
        }

        clearInterval(interval);
        running = false;
        display.textContent = automatic ? '' : 'This is a late submission';
        const button = document.getElementById(submitButtonId);
        if (!automatic || !(button instanceof HTMLButtonElement) || button.disabled) return;

        cancel = delaySubmission(button, (restore) => {
          this.pushEvent('finalize_attempt', { auto: true }, (reply: DeadlineReply | null) => {
            if (destroyed || !reply || !('deadline' in reply)) return;
            restore();
            cancel = undefined;
            apply(reply);
          });
        });
      };
      interval = setInterval(tick, 1000);
      tick();
    };

    const apply = (update: DeadlineUpdate) => {
      // The end-date timer counts down to the deadline with grace already included,
      // as it always has, so a pushed grace only applies to the timed display.
      const newGrace =
        !timed || update.gracePeriodInMins == null ? grace : update.gracePeriodInMins * MINUTE_MS;
      const same =
        update.deadline === applied && update.autoSubmit === automatic && newGrace === grace;
      // Edge case: the device clock is off. The initial data attribute is a server
      // instant, so mounting counts down against the device clock: with a clock two
      // minutes fast, a 30-minute exam shows 28 minutes and auto-submits two minutes
      // early. The first push carries serverTime, so apply it even when the deadline
      // is unchanged; that corrects the countdown. Later identical pushes are replays.
      if (same && running && synced) return;
      synced = true;

      announceExtension(applied, update.deadline);
      applied = update.deadline;
      remember(attemptGuid, applied);
      automatic = update.autoSubmit;
      grace = newGrace;

      if (update.deadline === null) {
        stop();
        display.textContent = '';
        return;
      }

      // Translate the remaining duration to the device clock, which may be off.
      start(Date.now() + (update.deadline - update.serverTime));
    };

    this.handleEvent('deadline_changed', apply);

    this.stopTimer = () => {
      destroyed = true;
      stop();
      clearTimeout(noticeTimeout);
    };
    // A replaced element starts from fresh data; compare with what this tab last showed.
    announceExtension(recall(attemptGuid), applied);
    remember(attemptGuid, applied);
    if (applied === null) return;
    // Elixir already accounts for an earlier due date, student exceptions and
    // grace. Recomputing from the original limit can undo an extension on mount.
    start(applied);
  },
  destroyed() {
    this.stopTimer();
  },
};

export function formatTimerMessage(realDeadlineInMs: number, now: number) {
  return 'Time remaining: ' + formatDuration(realDeadlineInMs - now) + ' ';
}

/**
 * Formats an extension in the countdown's units, leaving out a zero part:
 * "30m", "10m 37s" or "30s". Like the countdown, it never switches to hours.
 */
export function formatExtension(distance: number) {
  const minutes = Math.floor(distance / (1000 * 60));
  const seconds = Math.floor((distance % (1000 * 60)) / 1000);
  if (minutes === 0) return seconds + 's';
  if (seconds === 0) return minutes + 'm';
  return minutes + 'm ' + seconds + 's';
}

/** Formats a duration as the countdown shows it, for example "28m 5s". */
export function formatDuration(distance: number) {
  const minutes = Math.floor(distance / (1000 * 60));
  const seconds = Math.floor((distance % (1000 * 60)) / 1000);
  return minutes + 'm ' + seconds + 's';
}

export function hasExpired(realDeadlineInMs: number, now: number) {
  const distance = realDeadlineInMs - now;
  return distance < 0;
}
