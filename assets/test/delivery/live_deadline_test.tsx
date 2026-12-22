import React from 'react';
import { act, render } from '@testing-library/react';
import { DeadlineTiming } from '../../src/phoenix/deadline_channel';
import { LiveDeadlineOptions, useLiveDeadline } from 'apps/delivery/useLiveDeadline';

const MINUTE = 60000;
const NOW = Date.UTC(2026, 11, 21, 11, 0, 0);
const GUID = 'attempt-1';

const Probe = (props: LiveDeadlineOptions) => {
  const { deadline, lateSubmit, notice } = useLiveDeadline(props);
  return (
    <div>
      <span data-testid="deadline">{deadline}</span>
      <span data-testid="late">{lateSubmit}</span>
      <span role="status">{notice}</span>
    </div>
  );
};

const setup = (overrides: Partial<LiveDeadlineOptions> = {}) => {
  let push: (timing: DeadlineTiming) => void = () => undefined;
  const stop = jest.fn();
  const watch = jest.fn((_guid: string, onTiming: (timing: DeadlineTiming) => void) => {
    push = onTiming;
    return stop;
  });
  const props: LiveDeadlineOptions = {
    attemptGuid: GUID,
    effectiveEndTime: NOW + 20 * MINUTE,
    currentServerTime: NOW,
    lateSubmit: 'disallow',
    enabled: true,
    watch,
    ...overrides,
  };
  const view = render(<Probe {...props} />);

  return {
    view,
    watch,
    stop,
    rerender: (next: Partial<LiveDeadlineOptions>) => view.rerender(<Probe {...props} {...next} />),
    push: (deadline: number | null, extra: Partial<DeadlineTiming> = {}) =>
      act(() => push({ deadline, serverTime: Date.now(), autoSubmit: true, ...extra })),
    deadline: () => Number(view.getByTestId('deadline').textContent),
    late: () => view.getByTestId('late').textContent,
    notice: () => view.getByRole('status').textContent,
  };
};

describe('useLiveDeadline', () => {
  beforeEach(() => {
    jest.useFakeTimers();
    jest.setSystemTime(NOW);
    sessionStorage.clear();
  });

  afterEach(() => jest.useRealTimers());

  it('applies an extension from the server and announces it for ten seconds', () => {
    const live = setup();
    expect(live.watch).toHaveBeenCalledWith(GUID, expect.any(Function));

    live.push(NOW + 50 * MINUTE);

    expect(live.deadline()).toBe(NOW + 50 * MINUTE);
    expect(live.notice()).toBe('Your time has been extended by 30m');
    act(() => {
      jest.advanceTimersByTime(9999);
    });
    expect(live.notice()).toBe('Your time has been extended by 30m');
    act(() => {
      jest.advanceTimersByTime(1);
    });
    expect(live.notice()).toBe('');
  });

  it('keeps the timer and shows nothing when the deadline did not change', () => {
    const live = setup();

    live.push(NOW + 20 * MINUTE);

    expect(live.deadline()).toBe(NOW + 20 * MINUTE);
    expect(live.notice()).toBe('');
  });

  it('places the deadline on a device clock that runs fast', () => {
    // The page loaded with the server at 10:55 while the device read 11:00.
    const live = setup({
      effectiveEndTime: NOW + 15 * MINUTE,
      currentServerTime: NOW - 5 * MINUTE,
    });
    expect(live.deadline()).toBe(NOW + 20 * MINUTE);

    jest.setSystemTime(NOW + MINUTE);
    live.push(NOW + 15 * MINUTE, { serverTime: NOW - 4 * MINUTE });

    expect(live.deadline()).toBe(NOW + 20 * MINUTE);
    expect(live.notice()).toBe('');
  });

  it('follows a change of late policy without moving the deadline', () => {
    const live = setup();

    live.push(NOW + 20 * MINUTE, { autoSubmit: false });

    expect(live.late()).toBe('allow');
    expect(live.notice()).toBe('');
  });

  it('treats a removed deadline as no deadline', () => {
    const live = setup();

    live.push(null);

    expect(live.deadline()).toBe(Number.MAX_SAFE_INTEGER);
  });

  it('announces an extension that happened while the page was reloading', () => {
    setup().view.unmount();
    jest.setSystemTime(NOW + MINUTE);

    const reloaded = setup({
      effectiveEndTime: NOW + 50 * MINUTE,
      currentServerTime: NOW + MINUTE,
    });

    expect(reloaded.notice()).toBe('Your time has been extended by 30m');
  });

  it('applies new timing props from a refreshed page', () => {
    const live = setup();

    live.rerender({ effectiveEndTime: NOW + 35 * MINUTE });

    expect(live.deadline()).toBe(NOW + 35 * MINUTE);
    expect(live.notice()).toBe('Your time has been extended by 15m');
  });

  it('does not watch in review, preview or without an attempt', () => {
    const live = setup({ enabled: false });

    expect(live.watch).not.toHaveBeenCalled();
    expect(live.deadline()).toBe(NOW + 20 * MINUTE);
  });

  it('stops watching when the lesson unmounts', () => {
    const live = setup();

    live.view.unmount();

    expect(live.stop).toHaveBeenCalled();
  });
});
