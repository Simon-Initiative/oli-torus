import { CountdownTimer, formatTimerMessage, hasExpired } from 'hooks/countdown_timer';
import { DelayedSubmit } from 'hooks/delayed_submit';
import { EndDateTimer } from 'hooks/end_date_timer';

it('formats the message correctly', () => {
  const now = new Date().getTime();

  let message = formatTimerMessage(now + 1000 * 60 * 5, now);
  expect(message).toEqual('Time remaining: 5m 0s ');

  message = formatTimerMessage(now + 1000 * 60 * 60, now);
  expect(message).toEqual('Time remaining: 60m 0s ');

  message = formatTimerMessage(now + 1000 * 60 * 70, now);
  expect(message).toEqual('Time remaining: 70m 0s ');

  message = formatTimerMessage(now + 1000 * 60 * 1337, now);
  expect(message).toEqual('Time remaining: 1337m 0s ');

  message = formatTimerMessage(now, now);
  expect(message).toEqual('Time remaining: 0m 0s ');

  message = formatTimerMessage(now + 1000 * 60 * 5 + 1000, now);
  expect(message).toEqual('Time remaining: 5m 1s ');

  message = formatTimerMessage(now + 1000 * 60 * 5 + 59000, now);
  expect(message).toEqual('Time remaining: 5m 59s ');

  message = formatTimerMessage(now + 1000 * 60 * 5 + 60000, now);
  expect(message).toEqual('Time remaining: 6m 0s ');
});

it('determines expiration correctly', () => {
  const now = new Date().getTime();
  expect(hasExpired(now + 1000, now)).toEqual(false);
  expect(hasExpired(now, now)).toEqual(false);
  expect(hasExpired(now - 1000, now)).toEqual(true);
});

describe('graded assessment submission source', () => {
  beforeEach(() => {
    jest.useFakeTimers();
    jest.setSystemTime(0);
  });

  afterEach(() => {
    jest.useRealTimers();
  });

  it.each([
    ['countdown', CountdownTimer, true, 3100],
    ['end date', EndDateTimer, false, 2000],
  ] as const)('%s timer identifies an expired submission', (_name, timer, delayed, elapsed) => {
    document.body.innerHTML = `
      <div id="timer"
        data-timer-id="timer"
        data-submit-button-id="submit"
        data-time-out-in-mins="0"
        data-start-time-in-ms="0"
        data-effective-time-in-ms="1000"
        data-grace-period-in-mins="0"
        data-auto-submit="true">
      </div>
      <button id="submit"><span class="button-text"></span><span class="spinner"></span></button>
    `;
    const pushEvent = jest.fn();
    if (delayed) {
      DelayedSubmit.mounted.call({ el: document.getElementById('submit'), pushEvent });
    }
    timer.mounted.call({ el: document.getElementById('timer'), pushEvent });
    jest.advanceTimersByTime(elapsed);

    expect(pushEvent).toHaveBeenCalledTimes(1);
    expect(pushEvent).toHaveBeenCalledWith('finalize_attempt', { source: 'expired' });
  });

  it('keeps the submission delay on a learner click', () => {
    document.body.innerHTML =
      '<button id="submit"><span class="button-text"></span><span class="spinner"></span></button>';
    const el = document.getElementById('submit')!;
    const pushEvent = jest.fn();
    DelayedSubmit.mounted.call({ el, pushEvent });
    el.click();

    expect(pushEvent).not.toHaveBeenCalled();
    jest.advanceTimersByTime(2000);
    expect(pushEvent).toHaveBeenCalledWith('finalize_attempt', { source: 'submitted' });
  });
});
