import { CountdownTimer } from 'hooks/countdown_timer';
import { DelayedSubmit } from 'hooks/delayed_submit';
import { EndDateTimer } from 'hooks/end_date_timer';

beforeEach(() => {
  jest.useFakeTimers();
  document.body.innerHTML = `
    <input type="text" value="answer"><textarea disabled></textarea>
    <button id="submit"><span class="button-text">Submit Answers</span><span class="spinner hidden"></span></button>
    <div id="timer" data-submit-button-id="submit" data-auto-submit="true"></div>`;
});

afterEach(() => {
  jest.useRealTimers();
  document.body.innerHTML = '';
});

it.each(['countdown', 'end date'])('restores the page and restarts the %s timer', (kind) => {
  const timer = document.getElementById('timer')!;
  const button = document.querySelector('button')!;
  const input = document.querySelector('input')!;
  const pushEvent = jest.fn();
  const hook = kind === 'countdown' ? CountdownTimer : EndDateTimer;
  if (kind === 'countdown') {
    timer.dataset.gracePeriodInMins = '0';
  }
  timer.dataset.effectiveTimeInMs = String(Date.now() + 1000);
  const instance = { el: timer, pushEvent, handleEvent: jest.fn() };
  hook.mounted.call(instance);
  jest.advanceTimersByTime(3000);
  expect(pushEvent).toHaveBeenCalledWith('finalize_attempt', { auto: true }, expect.any(Function));
  expect(input.disabled).toBe(true);
  expect(button.disabled).toBe(true);
  pushEvent.mock.calls[0][2]({ serverTime: 10000, deadline: 70000, autoSubmit: true });
  expect(input.disabled).toBe(false);
  expect(input.value).toBe('answer');
  expect(document.querySelector('textarea')!.disabled).toBe(true);
  expect(button.disabled).toBe(false);
  expect(button.textContent).toBe('Submit Answers');
  expect(button.querySelector('.spinner.hidden')).toBeTruthy();
  expect(timer.textContent).toContain('1m 0s');
  jest.advanceTimersByTime(62000);
  expect(pushEvent).toHaveBeenCalledTimes(2);
  pushEvent.mock.calls[1][2]({ serverTime: 80000, deadline: null, autoSubmit: false });
  expect(input.disabled).toBe(false);
  jest.advanceTimersByTime(60000);
  expect(pushEvent).toHaveBeenCalledTimes(2);
  hook.destroyed.call(instance);
});

it('keeps an intentional click unflagged', () => {
  const el = document.querySelector('button')!;
  const pushEvent = jest.fn();
  DelayedSubmit.mounted.call({ el, pushEvent });
  el.click();
  jest.advanceTimersByTime(2000);
  expect(pushEvent).toHaveBeenCalledWith('finalize_attempt');
});

it('restores the one-at-a-time confirmation button after an extension', () => {
  const timer = document.getElementById('timer')!;
  const button = document.querySelector('button')!;
  button.id = 'submit_answers';
  button.innerHTML = '<div><div>Yes, Finish The Attempt</div></div>';
  timer.dataset.submitButtonId = button.id;
  timer.dataset.effectiveTimeInMs = String(Date.now() + 1000);
  const pushEvent = jest.fn();
  const instance = { el: timer, pushEvent, handleEvent: jest.fn() };
  CountdownTimer.mounted.call(instance);
  jest.advanceTimersByTime(3000);
  expect(button.disabled).toBe(true);
  expect(pushEvent).toHaveBeenCalledTimes(1);
  expect(pushEvent).toHaveBeenCalledWith('finalize_attempt', { auto: true }, expect.any(Function));
  pushEvent.mock.calls[0][2]({ serverTime: 10000, deadline: 70000, autoSubmit: true });
  expect(button.disabled).toBe(false);
  expect(button.textContent).toBe('Yes, Finish The Attempt');
  expect(timer.textContent).toContain('1m 0s');
  CountdownTimer.destroyed.call(instance);
});

describe('effective deadline on a timed assessment', () => {
  // Simulate a tab with the old timing attributes. The server may have refreshed
  // the deadline after an extension or capped the time limit at an earlier due date.
  function mountTimer(startedMinutesAgo: number, secondsLeft: number, grace = 0, auto = true) {
    const el = document.getElementById('timer')!;
    Object.assign(el.dataset, {
      startTimeInMs: String(Date.now() - startedMinutesAgo * 60000),
      timeOutInMins: '60',
      effectiveTimeInMs: String(Date.now() + secondsLeft * 1000),
      gracePeriodInMins: String(grace),
      autoSubmit: String(auto),
    });
    const instance = { el, pushEvent: jest.fn(), handleEvent: jest.fn() };
    CountdownTimer.mounted.call(instance);
    return instance;
  }

  it('keeps the form editable when an extension wins the race on mount', () => {
    const timer = mountTimer(61, 30 * 60, 1);
    expect(timer.el.textContent).toContain('29m 0s');
    jest.advanceTimersByTime(30 * 60000 - 1);
    expect(document.querySelector('button')!.disabled).toBe(false);
    expect(timer.pushEvent).not.toHaveBeenCalled();
    CountdownTimer.destroyed.call(timer);
  });

  it('starts submission at an earlier due date even when time remains on the limit', () => {
    const timer = mountTimer(10, 60);
    expect(timer.el.textContent).toContain('1m 0s');
    jest.advanceTimersByTime(60000);
    expect(document.querySelector('button')!.disabled).toBe(true);
    jest.advanceTimersByTime(2000);
    expect(timer.pushEvent).toHaveBeenCalledWith(
      'finalize_attempt',
      { auto: true },
      expect.any(Function),
    );
    CountdownTimer.destroyed.call(timer);
  });

  it('hides the countdown during grace and waits for grace to end before submitting', () => {
    const timer = mountTimer(59, 120, 1);
    expect(timer.el.textContent).toContain('1m 0s');
    jest.advanceTimersByTime(60000);
    expect(timer.el.textContent).toBe('');
    jest.advanceTimersByTime(59999);
    expect(document.querySelector('button')!.disabled).toBe(false);
    jest.advanceTimersByTime(2001);
    expect(timer.pushEvent).toHaveBeenCalledTimes(1);
    CountdownTimer.destroyed.call(timer);
  });

  it('marks work late at the effective deadline without submitting when late work is allowed', () => {
    const timer = mountTimer(10, 60, 0, false);
    jest.advanceTimersByTime(60000);
    expect(timer.el.textContent).toBe('This is a late submission');
    jest.advanceTimersByTime(2000);
    expect(timer.pushEvent).not.toHaveBeenCalled();
    CountdownTimer.destroyed.call(timer);
  });
});
