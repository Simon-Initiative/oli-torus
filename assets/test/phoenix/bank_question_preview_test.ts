import {
  BANK_QUESTION_PREVIEW_CHANNEL,
  BANK_QUESTION_PREVIEW_EXIT,
  BANK_QUESTION_PREVIEW_EXIT_ACK,
  initBankQuestionPreview,
  previewNavigation,
} from '../../src/phoenix/bank_question_preview';
import { FakeBroadcastChannel } from '../utils/fake_broadcast_channel';

const BANK_PATH = '/workspaces/course_author/project/activity_bank';
const BANK_URL = `${window.location.origin}${BANK_PATH}`;

const renderBanner = () => {
  document.body.innerHTML = `
    <header id="banner" data-activity-id="42">
      <h1 tabindex="-1" data-preview-heading>Student Preview</h1>
      <a href="${BANK_PATH}" data-preview-exit>Exit preview</a>
    </header>
  `;
};

const clickExit = (init: MouseEventInit = {}) => {
  const event = new MouseEvent('click', { bubbles: true, cancelable: true, ...init });
  document.querySelector('[data-preview-exit]')?.dispatchEvent(event);
  return event;
};

// A bank tab listening on the preview channel; it acknowledges Exit for listed questions.
const bankTab = (listedIds: number[] = [42]) => {
  const channel = new FakeBroadcastChannel(BANK_QUESTION_PREVIEW_CHANNEL);
  const received: unknown[] = [];

  channel.onmessage = ({ data }) => {
    received.push(data);
    const { activityId } = data as { activityId: number };
    if (listedIds.includes(activityId)) {
      channel.postMessage({ type: BANK_QUESTION_PREVIEW_EXIT_ACK, activityId });
    }
  };

  return received;
};

describe('initBankQuestionPreview', () => {
  let close: jest.SpyInstance;
  let assign: jest.SpyInstance;

  beforeEach(() => {
    jest.useFakeTimers();
    FakeBroadcastChannel.install();
    renderBanner();
    close = jest.spyOn(window, 'close').mockImplementation(() => undefined);
    assign = jest.spyOn(previewNavigation, 'assign').mockImplementation(() => undefined);
  });

  afterEach(() => {
    jest.useRealTimers();
    jest.restoreAllMocks();
    FakeBroadcastChannel.uninstall();
    document.documentElement.style.scrollPaddingTop = '';
  });

  it('moves focus to the preview heading', () => {
    initBankQuestionPreview('banner');

    expect(document.activeElement).toBe(document.querySelector('[data-preview-heading]'));
  });

  it('reserves the banner height as scroll padding', () => {
    jest.spyOn(HTMLElement.prototype, 'offsetHeight', 'get').mockReturnValue(73);

    initBankQuestionPreview('banner');

    expect(document.documentElement.style.scrollPaddingTop).toBe('73px');
  });

  it('notifies the bank and closes the preview tab when the bank acknowledges', () => {
    const received = bankTab();

    initBankQuestionPreview('banner');
    const event = clickExit();

    expect(event.defaultPrevented).toBe(true);
    expect(received).toEqual([{ type: BANK_QUESTION_PREVIEW_EXIT, activityId: 42 }]);
    expect(close).toHaveBeenCalled();
    expect(assign).not.toHaveBeenCalled();
  });

  it('navigates to the bank when the tab stays open after close()', () => {
    bankTab();

    initBankQuestionPreview('banner');
    clickExit();

    jest.advanceTimersByTime(299);
    expect(assign).not.toHaveBeenCalled();
    jest.advanceTimersByTime(1);
    expect(assign).toHaveBeenCalledWith(BANK_URL);
  });

  it('navigates to the bank when no bank tab answers', () => {
    initBankQuestionPreview('banner');
    const event = clickExit();

    expect(event.defaultPrevented).toBe(true);
    jest.advanceTimersByTime(200);
    expect(close).not.toHaveBeenCalled();
    expect(assign).toHaveBeenCalledWith(BANK_URL);
    expect(FakeBroadcastChannel.channels).toHaveLength(0);
  });

  it('navigates to the bank when the bank no longer lists the question', () => {
    bankTab([7]);

    initBankQuestionPreview('banner');
    clickExit();
    jest.advanceTimersByTime(200);

    expect(close).not.toHaveBeenCalled();
    expect(assign).toHaveBeenCalledWith(BANK_URL);
  });

  it('ignores acknowledgements for other questions', () => {
    const other = new FakeBroadcastChannel(BANK_QUESTION_PREVIEW_CHANNEL);
    other.onmessage = () =>
      other.postMessage({ type: BANK_QUESTION_PREVIEW_EXIT_ACK, activityId: 7 });

    initBankQuestionPreview('banner');
    clickExit();

    expect(close).not.toHaveBeenCalled();
  });

  it('lets the Exit link navigate when BroadcastChannel is unavailable', () => {
    FakeBroadcastChannel.uninstall();

    initBankQuestionPreview('banner');
    const event = clickExit();

    expect(event.defaultPrevented).toBe(false);
    expect(close).not.toHaveBeenCalled();
  });

  it('leaves modifier clicks to the browser', () => {
    const received = bankTab();

    initBankQuestionPreview('banner');
    const event = clickExit({ metaKey: true });

    expect(event.defaultPrevented).toBe(false);
    expect(received).toEqual([]);
  });
});
