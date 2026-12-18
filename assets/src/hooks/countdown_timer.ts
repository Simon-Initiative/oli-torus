import type { DeadlineReply } from 'data/persistence/page_lifecycle';
import { delaySubmission } from './delayed_submit';

/**
 * Runs the LiveView countdown for timed and end-date-only assessments.
 * An instructor can extend the exam while this hook still counts down to the
 * original deadline. Clicking Submit Answers at zero would look like a voluntary
 * early submission. Send the auto flag so LessonLive checks the current cutoff
 * and can return updated timing to restore the form and resume the countdown.
 */
export const CountdownTimer = {
  mounted() {
    const { effectiveTimeInMs, gracePeriodInMins, autoSubmit, submitButtonId } = this.el.dataset;
    const grace = Number(gracePeriodInMins || 0) * 60000;
    let destroyed = false;
    let interval: ReturnType<typeof setInterval>;
    let cancel: (() => void) | undefined;

    const start = (deadline: number, automatic: boolean) => {
      const tick = () => {
        const now = Date.now();
        if (now < deadline) {
          const visible =
            gracePeriodInMins === undefined ? deadline - now < 300000 : now < deadline - grace;
          this.el.textContent = visible ? formatTimerMessage(deadline - grace, now) : '';
          return;
        }

        clearInterval(interval);
        this.el.textContent = automatic ? '' : 'This is a late submission';
        const button = document.getElementById(submitButtonId);
        if (!automatic || !(button instanceof HTMLButtonElement) || button.disabled) return;

        cancel = delaySubmission(button, (restore) => {
          this.pushEvent('finalize_attempt', { auto: true }, (reply: DeadlineReply | null) => {
            if (destroyed || !reply || !('deadline' in reply)) return;
            restore();
            cancel = undefined;
            if (reply.deadline !== null) {
              // Translate the remaining duration to the device clock, which may be off.
              start(Date.now() + (reply.deadline - reply.serverTime), reply.autoSubmit);
            }
          });
        });
      };
      interval = setInterval(tick, 1000);
      tick();
    };

    this.stopTimer = () => {
      destroyed = true;
      clearInterval(interval);
      cancel?.();
    };
    if (!effectiveTimeInMs) return;
    // Elixir already accounts for an earlier due date, student exceptions and
    // grace. Recomputing from the original limit can undo an extension on mount.
    start(Number(effectiveTimeInMs), autoSubmit === 'true');
  },
  destroyed() {
    this.stopTimer();
  },
};

export function formatTimerMessage(realDeadlineInMs: number, now: number) {
  const distance = realDeadlineInMs - now;
  const minutes = Math.floor(distance / (1000 * 60));
  const seconds = Math.floor((distance % (1000 * 60)) / 1000);
  return 'Time remaining: ' + minutes + 'm ' + seconds + 's ';
}

export function hasExpired(realDeadlineInMs: number, now: number) {
  const distance = realDeadlineInMs - now;
  return distance < 0;
}
