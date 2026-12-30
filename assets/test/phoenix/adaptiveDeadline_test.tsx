import React from 'react';
import { act, fireEvent, render } from '@testing-library/react';
import { DeadlineTimer } from 'apps/delivery/layouts/deck/DeadlineTimer';
import { makeRequest } from 'data/persistence/common';
import { finalizePageAttempt } from 'data/persistence/page_lifecycle';

let mockGraded = true;

// jsdom implements the dialog element but does not implement showModal or close.
const dialogPrototype = Object.getPrototypeOf(document.createElement('dialog'));
beforeAll(() => {
  dialogPrototype.showModal = function () {
    this.open = true;
  };
  dialogPrototype.close = function () {
    this.open = false;
  };
});

afterAll(() => {
  Reflect.deleteProperty(dialogPrototype, 'showModal');
  Reflect.deleteProperty(dialogPrototype, 'close');
});

jest.mock('react-redux', () => ({ useSelector: (selector: () => unknown) => selector() }));
jest.mock('apps/delivery/store/features/page/slice', () => ({
  selectPreviewMode: () => false,
  selectIsGraded: () => mockGraded,
  selectSectionSlug: () => 'section',
  selectPageSlug: () => 'page',
  selectResourceAttemptGuid: () => 'attempt',
}));
jest.mock('data/persistence/common', () => ({ makeRequest: jest.fn() }));

afterEach(() => {
  mockGraded = true;
  jest.useRealTimers();
  jest.resetAllMocks();
});

it('waits for confirmed expiry before showing the adaptive redirect dialog', async () => {
  jest.useFakeTimers();
  const finalize = makeRequest as jest.Mock;
  finalize
    .mockResolvedValueOnce({
      result: 'success',
      commandResult: 'failure',
      reason: 'deadline_changed',
      serverTime: 5000,
      deadline: 65000,
      autoSubmit: true,
    })
    .mockResolvedValueOnce({ result: 'success', commandResult: 'success' });
  const url = window.location.href;
  const view = render(
    <DeadlineTimer deadline={Date.now() + 1000} lateSubmit="disallow" overviewURL="/overview" />,
  );
  await act(async () => {
    jest.advanceTimersByTime(1000);
  });
  expect(JSON.parse(finalize.mock.calls[0][0].body)).toEqual({
    action: 'finalize',
    section_slug: 'section',
    revision_slug: 'page',
    attempt_guid: 'attempt',
    auto: true,
  });
  expect(view.queryByRole('dialog')).toBeNull();
  expect(window.location.href).toBe(url);
  expect(view.getByText('1:00')).toBeTruthy();
  await act(async () => {
    jest.advanceTimersByTime(60000);
  });
  expect(finalize).toHaveBeenCalledTimes(2);
  expect(view.getByRole('dialog')).toBeTruthy();
});

it('reports the timing of an extension found at zero, so the lesson can announce it', async () => {
  jest.useFakeTimers();
  const reply = { serverTime: 5000, deadline: 65000, autoSubmit: true };
  (makeRequest as jest.Mock).mockResolvedValueOnce({
    result: 'success',
    commandResult: 'failure',
    reason: 'deadline_changed',
    ...reply,
  });
  const onTiming = jest.fn();
  render(
    <DeadlineTimer
      deadline={Date.now() + 1000}
      lateSubmit="disallow"
      overviewURL="/overview"
      onTiming={onTiming}
    />,
  );

  await act(async () => {
    jest.advanceTimersByTime(1000);
  });

  expect(onTiming).toHaveBeenCalledWith(expect.objectContaining(reply));
});

it('keeps the late warning when the instructor allowed late work without moving the deadline', async () => {
  jest.useFakeTimers();
  // Offline at zero: the reply keeps the same deadline but now allows late work.
  (makeRequest as jest.Mock).mockResolvedValueOnce({
    result: 'success',
    commandResult: 'failure',
    reason: 'deadline_changed',
    serverTime: 5000,
    deadline: 5000,
    autoSubmit: false,
  });
  const deadline = Date.now() + 1000;
  // Like the lesson, follow any timing the timer reports.
  const Lesson = () => {
    const [lateSubmit, setLateSubmit] = React.useState<'allow' | 'disallow'>('disallow');
    return (
      <DeadlineTimer
        deadline={deadline}
        lateSubmit={lateSubmit}
        overviewURL="/overview"
        onTiming={(timing) => setLateSubmit(timing.autoSubmit ? 'disallow' : 'allow')}
      />
    );
  };
  const view = render(<Lesson />);

  await act(async () => {
    jest.advanceTimersByTime(1000);
  });

  expect(view.getByRole('dialog').textContent).toContain('marked as late');
  expect(makeRequest).toHaveBeenCalledTimes(1);
});

it('does not mark manual adaptive submissions as automatic', () => {
  finalizePageAttempt('section', 'page', 'attempt');
  expect(JSON.parse((makeRequest as jest.Mock).mock.calls[0][0].body)).not.toHaveProperty('auto');
});

it('stops the adaptive timer if the deadline was removed', async () => {
  jest.useFakeTimers();
  (makeRequest as jest.Mock).mockResolvedValueOnce({
    result: 'success',
    commandResult: 'failure',
    reason: 'deadline_changed',
    deadline: null,
    serverTime: 5000,
    autoSubmit: true,
  });
  const view = render(
    <DeadlineTimer deadline={Date.now() + 1000} lateSubmit="disallow" overviewURL="/overview" />,
  );
  await act(async () => {
    jest.advanceTimersByTime(1000);
  });
  await act(async () => {
    jest.advanceTimersByTime(60000);
  });
  expect(makeRequest).toHaveBeenCalledTimes(1);
  expect(view.container.childElementCount).toBe(0);
});

it('opens an overdue assessment without a reminder when late work is allowed', () => {
  const view = render(
    <DeadlineTimer deadline={Date.now() - 1000} lateSubmit="allow" overviewURL="/overview" />,
  );
  expect(view.queryByRole('dialog')).toBeNull();
  expect(makeRequest).not.toHaveBeenCalled();
});

it('does not open the reload dialog on entry to an overdue practice page', () => {
  mockGraded = false;
  const view = render(
    <DeadlineTimer deadline={Date.now() - 1000} lateSubmit="disallow" overviewURL="/overview" />,
  );
  expect(view.queryByRole('dialog')).toBeNull();
  expect(makeRequest).not.toHaveBeenCalled();
});

it('still checks an overdue graded attempt on entry when late work is disallowed', async () => {
  (makeRequest as jest.Mock).mockResolvedValueOnce({ result: 'success', commandResult: 'success' });
  const view = render(
    <DeadlineTimer deadline={Date.now() - 1000} lateSubmit="disallow" overviewURL="/overview" />,
  );
  expect(view.getByText('Submitting your answers…')).toBeTruthy();
  expect(await view.findByText('Submission Deadline Passed')).toBeTruthy();
  expect(makeRequest).toHaveBeenCalledTimes(1);
  expect(JSON.parse((makeRequest as jest.Mock).mock.calls[0][0].body).auto).toBe(true);
});

it('warns when the deadline passes during the lesson and late work is allowed', () => {
  jest.useFakeTimers();
  const view = render(
    <DeadlineTimer deadline={Date.now() + 1000} lateSubmit="allow" overviewURL="/overview" />,
  );
  expect(view.queryByRole('dialog')).toBeNull();
  act(() => {
    jest.advanceTimersByTime(1000);
  });
  expect(view.getByRole('dialog').textContent).toContain('marked as late');
  expect(makeRequest).not.toHaveBeenCalled();
});

describe('automatic submission when connectivity is interrupted', () => {
  const request = makeRequest as jest.Mock;
  const renderTimer = () =>
    render(
      <DeadlineTimer deadline={Date.now() + 1000} lateSubmit="disallow" overviewURL="/overview" />,
    );
  const advance = async (ms: number) => {
    await act(async () => {
      jest.advanceTimersByTime(ms);
    });
  };

  beforeEach(() => {
    jest.useFakeTimers();
  });

  it('blocks editing through three retries and lets a single manual retry confirm a lost response', async () => {
    const url = window.location.href;
    request.mockRejectedValue({ status: undefined });
    const view = renderTimer();
    await advance(1000);
    const modal = view.getByRole('dialog');
    expect(modal.hasAttribute('open')).toBe(true);
    expect(fireEvent(modal, new Event('cancel', { cancelable: true }))).toBe(false);
    for (const [index, delay] of [5000, 10000, 20000].entries()) {
      await advance(delay - 1);
      expect(request).toHaveBeenCalledTimes(index + 1);
      expect(view.getByText('Submitting your answers…')).toBeTruthy();
      await advance(1);
    }
    await advance(60000);
    expect(request).toHaveBeenCalledTimes(4);
    const retry = () => view.getByRole('button', { name: 'Retry submission' });
    fireEvent.click(retry());
    expect(view.queryByRole('button')).toBeNull();
    await advance(0);
    await advance(60000);
    expect(request).toHaveBeenCalledTimes(5);
    request.mockResolvedValueOnce({
      result: 'success',
      commandResult: 'failure',
      reason: 'already_submitted',
    });
    fireEvent.click(retry());
    await advance(0);
    expect(request).toHaveBeenCalledTimes(6);
    for (const [params] of request.mock.calls) expect(JSON.parse(params.body).auto).toBe(true);
    expect(view.getByText('Submission Deadline Passed')).toBeTruthy();
    expect(window.location.href).toBe(url);
  });

  it.each([null, 65000])(
    'unblocks after a 503 and a corrected deadline of %s',
    async (deadline) => {
      request.mockRejectedValueOnce({ status: 503 }).mockResolvedValueOnce({
        result: 'success',
        commandResult: 'failure',
        reason: 'deadline_changed',
        deadline,
        serverTime: 5000,
        autoSubmit: true,
      });
      const view = renderTimer();
      await advance(1000);
      expect(view.getByRole('dialog')).toBeTruthy();
      await advance(5000);
      expect(request).toHaveBeenCalledTimes(2);
      expect(view.queryByRole('dialog')).toBeNull();
      expect(view.container.textContent).toBe(deadline === null ? '' : '1:00');
    },
  );

  it('offers Retry immediately for a command failure', async () => {
    request.mockResolvedValue({
      result: 'success',
      commandResult: 'failure',
      reason: 'Unable to finalize page',
    });
    const view = renderTimer();
    await advance(1000);
    expect(view.getByText('Retry submission')).toBeTruthy();
    await advance(60000);
    expect(request).toHaveBeenCalledTimes(1);
  });

  it('times out a stalled request and ignores its late response', async () => {
    let resolveLate!: (value: unknown) => void;
    request
      .mockReturnValueOnce(
        new Promise((resolve) => {
          resolveLate = resolve;
        }),
      )
      .mockResolvedValueOnce({
        result: 'success',
        commandResult: 'failure',
        reason: 'deadline_changed',
        deadline: null,
        serverTime: 5000,
        autoSubmit: true,
      });
    const view = renderTimer();
    await advance(1000);
    await advance(15000);
    await advance(4999);
    expect(request).toHaveBeenCalledTimes(1);
    await advance(1);
    expect(request).toHaveBeenCalledTimes(2);
    await act(async () => {
      resolveLate({ result: 'success', commandResult: 'success' });
    });
    expect(view.queryByRole('dialog')).toBeNull();
  });

  it('cancels scheduled retries when the lesson unmounts', async () => {
    request.mockRejectedValue({ status: 502 });
    const view = renderTimer();
    await advance(1000);
    view.unmount();
    await advance(60000);
    expect(request).toHaveBeenCalledTimes(1);
  });
});
