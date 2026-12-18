import { submitExpiredAttempt } from './delayed_submit';

export const CountdownTimer = {
  mounted() {
    const {
      timerId,
      submitButtonId,
      timeOutInMins,
      startTimeInMs,
      effectiveTimeInMs,
      gracePeriodInMins,
      autoSubmit,
    } = this.el.dataset;

    // Parse the dataset values
    const parsedTimeOutInMs = parseInt(timeOutInMins, 10) * 60 * 1000;
    const parsedStartTimeInMs = parseInt(startTimeInMs, 10);
    const parsedEffectiveTimeInMs = parseInt(effectiveTimeInMs, 10);
    const parsedGracePeriodInMs = parseInt(gracePeriodInMins, 10) * 60 * 1000;
    const parsedAutoSubmit = autoSubmit === 'true';

    countdownTimer(
      timerId,
      submitButtonId,
      parsedTimeOutInMs,
      parsedStartTimeInMs,
      parsedEffectiveTimeInMs,
      parsedGracePeriodInMs,
      parsedAutoSubmit,
      () => this.pushEvent('finalize_attempt', { source: 'expired' }),
    );
  },
};

function countdownTimer(
  timerId: string,
  submitButtonId: string,
  timeOutInMs: number,
  startTimeInMs: number,
  effectiveTimeInMs: number,
  gracePeriodInMs: number,
  autoSubmit: boolean,
  submitImmediately: () => void,
) {
  const endTimeInMs = startTimeInMs + timeOutInMs; // Calculates the end of the time limit period
  const graceEndTimeInMs = endTimeInMs + gracePeriodInMs; // Calculates grace period end time
  const now = new Date().getTime();

  if (now < effectiveTimeInMs) {
    const interval = setInterval(function () {
      const now = new Date().getTime();

      if (now < endTimeInMs) {
        // We are still within the time limit
        const timerMessage = formatTimerMessage(endTimeInMs, now);
        update(timerId, timerMessage);
      } else if (now >= endTimeInMs && now < graceEndTimeInMs) {
        // We are within the grace period
        update(timerId, '');
      } else {
        // Both the time limit and grace period have expired
        clearInterval(interval);
        update(timerId, '');

        autoSubmit
          ? submitExpiredAttempt(submitButtonId, submitImmediately)
          : update(timerId, 'This is a late submission');
      }
    }, 1000);
  } else {
    autoSubmit
      ? submitExpiredAttempt(submitButtonId, submitImmediately)
      : update(timerId, 'This is a late submission');
  }
}

function update(id: string, content: string) {
  const element = document.getElementById(id);
  element ? (element.innerHTML = content) : console.error('Element with id ' + id + ' not found');
}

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
