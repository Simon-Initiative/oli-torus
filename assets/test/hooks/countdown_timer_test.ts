import { CountdownTimer, DeadlineUpdate } from '../../src/hooks/countdown_timer';

const MINUTE = 60000;
const NOW = Date.UTC(2026, 11, 18, 11, 0, 0);
const GUID = 'attempt-1';

// LiveView also dispatches every pushed event on window, even after it removed the hook.
const windowPush = (deadline: number | null) =>
  window.dispatchEvent(
    new CustomEvent('phx:deadline_changed', {
      detail: { deadline, serverTime: Date.now(), autoSubmit: true, attemptGuid: GUID },
    }),
  );

type Hook = {
  el: HTMLElement;
  handleEvent: (name: string, callback: (payload: DeadlineUpdate) => void) => void;
  pushEvent: jest.Mock;
};

const mount = (data: Record<string, string>) => {
  const el = document.createElement('div');
  Object.assign(
    el.dataset,
    { submitButtonId: 'submit_answers', autoSubmit: 'true', attemptGuid: GUID },
    data,
  );
  document.body.appendChild(el);
  const handlers: Record<string, (payload: DeadlineUpdate) => void> = {};

  const hook: Hook = {
    el,
    handleEvent: (name, callback) => (handlers[name] = callback),
    pushEvent: jest.fn(),
  };

  CountdownTimer.mounted.call(hook);

  return {
    el,
    push: (deadline: number | null, extra: Partial<DeadlineUpdate> = {}) =>
      handlers['deadline_changed']({
        deadline,
        serverTime: Date.now(),
        autoSubmit: true,
        ...extra,
      }),
    destroy: () => CountdownTimer.destroyed.call(hook),
    notice: () => el.querySelector('[role="status"]')?.textContent ?? '',
  };
};

describe('CountdownTimer deadline updates', () => {
  beforeEach(() => {
    jest.useFakeTimers();
    jest.setSystemTime(NOW);
    document.body.innerHTML = '';
    sessionStorage.clear();
  });

  afterEach(() => jest.useRealTimers());

  it('restarts the countdown with the pushed deadline', () => {
    const timer = mount({ effectiveTimeInMs: `${NOW + 10 * MINUTE}`, gracePeriodInMins: '0' });
    expect(timer.el.textContent).toContain('Time remaining: 10m 0s');

    timer.push(NOW + 40 * MINUTE);
    jest.advanceTimersByTime(1000);

    expect(timer.el.textContent).toContain('Time remaining: 39m 59s');
  });

  it('uses the server clock to place the new deadline on a skewed device', () => {
    const timer = mount({ effectiveTimeInMs: `${NOW + 10 * MINUTE}`, gracePeriodInMins: '0' });

    // The device runs five minutes ahead of the server.
    timer.push(NOW + 30 * MINUTE, { serverTime: NOW - 5 * MINUTE });

    expect(timer.el.textContent).toContain('Time remaining: 35m 0s');
  });

  it('corrects a fast device clock with the first push of an unchanged deadline', () => {
    // The device runs five minutes ahead: the server is at 10:55 and the exam ends at 11:25.
    const serverNow = NOW - 5 * MINUTE;
    const deadline = serverNow + 30 * MINUTE;
    const timer = mount({ effectiveTimeInMs: `${deadline}`, gracePeriodInMins: '0' });
    expect(timer.el.textContent).toContain('Time remaining: 25m 0s');

    timer.push(deadline, { serverTime: serverNow });

    expect(timer.el.textContent).toContain('Time remaining: 30m 0s');
    expect(timer.notice()).toBe('');
  });

  it('applies a new grace period to the timed display', () => {
    const timer = mount({ effectiveTimeInMs: `${NOW + 20 * MINUTE}`, gracePeriodInMins: '0' });

    timer.push(NOW + 20 * MINUTE, { gracePeriodInMins: 5 });

    expect(timer.el.textContent).toContain('Time remaining: 15m 0s');
  });

  it('ignores a pushed grace period in the end-date display', () => {
    // Due 11:30 with five minutes of grace: the deadline is 11:35 and only the last five show.
    const deadline = NOW + 35 * MINUTE;
    const timer = mount({ effectiveTimeInMs: `${deadline}` });
    timer.push(deadline, { gracePeriodInMins: 5 });

    jest.advanceTimersByTime(32 * MINUTE);

    expect(timer.el.textContent).toContain('Time remaining: 3m 0s');
  });

  it('announces an extension for about ten seconds', () => {
    const timer = mount({ effectiveTimeInMs: `${NOW + 10 * MINUTE}`, gracePeriodInMins: '0' });

    timer.push(NOW + 40 * MINUTE);

    expect(timer.notice()).toBe('Your time has been extended by 30m');
    jest.advanceTimersByTime(9000);
    expect(timer.notice()).toBe('Your time has been extended by 30m');
    jest.advanceTimersByTime(1000);
    expect(timer.notice()).toBe('');
  });

  it('measures from the last deadline it applied, once, when it missed an update', () => {
    const timer = mount({ effectiveTimeInMs: `${NOW + 60 * MINUTE}`, gracePeriodInMins: '0' });

    // The 11:15 update never reached this browser: 12:00 jumps straight to 12:30.
    timer.push(NOW + 90 * MINUTE);
    expect(timer.notice()).toBe('Your time has been extended by 30m');

    jest.advanceTimersByTime(10000);
    timer.push(NOW + 90 * MINUTE);
    expect(timer.notice()).toBe('');
  });

  it('does not announce an unchanged or earlier deadline', () => {
    const timer = mount({ effectiveTimeInMs: `${NOW + 60 * MINUTE}`, gracePeriodInMins: '0' });

    timer.push(NOW + 60 * MINUTE);
    timer.push(NOW + 45 * MINUTE);

    expect(timer.notice()).toBe('');
    expect(timer.el.textContent).toContain('Time remaining: 45m 0s');
  });

  it('shows the notice while the end-date countdown is still hidden', () => {
    const timer = mount({ effectiveTimeInMs: `${NOW + 60 * MINUTE}` });
    expect(timer.el.textContent).toBe('');

    timer.push(NOW + 120 * MINUTE);

    expect(timer.notice()).toBe('Your time has been extended by 60m');
    expect(timer.el.textContent).toBe('Your time has been extended by 60m');
  });

  it('shows an extension with seconds in the countdown format', () => {
    // A due date moved past the time limit: the cutoff now follows a start at 11:00:37.
    const timer = mount({ effectiveTimeInMs: `${NOW + 20 * MINUTE}`, gracePeriodInMins: '0' });

    timer.push(NOW + 30 * MINUTE + 37000);

    expect(timer.notice()).toBe('Your time has been extended by 10m 37s');
  });

  it('leaves out a zero part of the extension and never switches to hours', () => {
    const timer = mount({ effectiveTimeInMs: `${NOW + 20 * MINUTE}`, gracePeriodInMins: '0' });

    timer.push(NOW + 20 * MINUTE + 30000);
    expect(timer.notice()).toBe('Your time has been extended by 30s');

    timer.push(NOW + 110 * MINUTE + 30000);
    expect(timer.notice()).toBe('Your time has been extended by 90m');
  });

  it('does not announce an extension shorter than a second', () => {
    const timer = mount({ effectiveTimeInMs: `${NOW + 20 * MINUTE}`, gracePeriodInMins: '0' });

    timer.push(NOW + 20 * MINUTE + 500);

    expect(timer.notice()).toBe('');
  });

  it('stops and clears the countdown when the deadline is removed', () => {
    const timer = mount({ effectiveTimeInMs: `${NOW + 10 * MINUTE}`, gracePeriodInMins: '0' });

    timer.push(null);
    jest.advanceTimersByTime(20 * MINUTE);

    expect(timer.el.textContent).toBe('');
    expect(jest.getTimerCount()).toBe(0);
  });

  it('clears its interval and notice when destroyed', () => {
    const timer = mount({ effectiveTimeInMs: `${NOW + 10 * MINUTE}`, gracePeriodInMins: '0' });
    timer.push(NOW + 40 * MINUTE);

    timer.destroy();

    expect(jest.getTimerCount()).toBe(0);
  });

  it('announces an extension missed while LiveView replaced the timer on reconnect', () => {
    const before = mount({ effectiveTimeInMs: `${NOW + 60 * MINUTE}`, gracePeriodInMins: '0' });
    before.destroy();

    // The rejoin renders a new element that already carries the extended deadline.
    const after = mount({ effectiveTimeInMs: `${NOW + 75 * MINUTE}`, gracePeriodInMins: '0' });

    expect(after.notice()).toBe('Your time has been extended by 15m');
  });

  it('does not repeat the notice when the same tab mounts the timer again', () => {
    mount({ effectiveTimeInMs: `${NOW + 60 * MINUTE}`, gracePeriodInMins: '0' }).destroy();
    mount({ effectiveTimeInMs: `${NOW + 75 * MINUTE}`, gracePeriodInMins: '0' }).destroy();

    const again = mount({ effectiveTimeInMs: `${NOW + 75 * MINUTE}`, gracePeriodInMins: '0' });

    expect(again.notice()).toBe('');
  });

  it('treats a deadline that returns after removal as new, not as an extension', () => {
    mount({ effectiveTimeInMs: `${NOW + 60 * MINUTE}` }).destroy();

    // LiveView removed the element first, so only the window event sees the removal.
    windowPush(null);
    const restored = mount({ effectiveTimeInMs: `${NOW + 90 * MINUTE}` });

    expect(restored.notice()).toBe('');
  });
});
