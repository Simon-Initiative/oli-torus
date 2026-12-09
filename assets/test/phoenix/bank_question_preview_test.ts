import {
  BANK_QUESTION_PREVIEW_EXIT,
  initBankQuestionPreview,
  previewNavigation,
} from '../../src/phoenix/bank_question_preview';

const BANK_PATH = '/workspaces/course_author/project/activity_bank';

const renderBanner = () => {
  document.body.innerHTML = `
    <header id="banner" data-activity-id="42">
      <h1 tabindex="-1" data-preview-heading>Student Preview</h1>
      <a href="${BANK_PATH}" data-preview-exit>Exit preview</a>
    </header>
  `;
};

// A same-origin opener that is still showing the activity bank.
const bankOpener = (postMessage: jest.Mock, closed = false) => ({
  closed,
  location: window.location,
  document: { querySelector: () => ({}) },
  postMessage,
});

const clickExit = (init: MouseEventInit = {}) => {
  const event = new MouseEvent('click', { bubbles: true, cancelable: true, ...init });
  document.querySelector('[data-preview-exit]')?.dispatchEvent(event);
  return event;
};

describe('initBankQuestionPreview', () => {
  const originalOpener = window.opener;

  beforeEach(() => {
    jest.useFakeTimers();
    renderBanner();
  });

  afterEach(() => {
    jest.useRealTimers();
    jest.restoreAllMocks();
    window.opener = originalOpener;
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

  it('notifies a same-origin opener and closes the preview tab', () => {
    const postMessage = jest.fn();
    window.opener = bankOpener(postMessage);
    const close = jest.spyOn(window, 'close').mockImplementation(() => undefined);

    initBankQuestionPreview('banner');
    const event = clickExit();

    expect(event.defaultPrevented).toBe(true);
    expect(postMessage).toHaveBeenCalledWith(
      { type: BANK_QUESTION_PREVIEW_EXIT, activityId: 42 },
      window.location.origin,
    );
    expect(close).toHaveBeenCalled();
  });

  it('hides the opener from the page and embedded frames', () => {
    window.opener = bankOpener(jest.fn());

    initBankQuestionPreview('banner');

    expect(window.opener).toBeNull();
  });

  it('lets the Exit link navigate to the bank when there is no opener', () => {
    window.opener = null;
    const close = jest.spyOn(window, 'close').mockImplementation(() => undefined);

    initBankQuestionPreview('banner');
    const event = clickExit();

    expect(event.defaultPrevented).toBe(false);
    expect(close).not.toHaveBeenCalled();
  });

  it('ignores a cross-origin opener', () => {
    const postMessage = jest.fn();
    window.opener = {
      closed: false,
      get location(): Location {
        throw new DOMException('Blocked a frame with origin', 'SecurityError');
      },
      postMessage,
    };

    initBankQuestionPreview('banner');
    const event = clickExit();

    expect(event.defaultPrevented).toBe(false);
    expect(postMessage).not.toHaveBeenCalled();
  });

  it('ignores a closed opener', () => {
    const postMessage = jest.fn();
    window.opener = bankOpener(postMessage, true);

    initBankQuestionPreview('banner');
    const event = clickExit();

    expect(event.defaultPrevented).toBe(false);
    expect(postMessage).not.toHaveBeenCalled();
  });

  it('navigates to the bank when the tab stays open after close()', () => {
    window.opener = bankOpener(jest.fn());
    jest.spyOn(window, 'close').mockImplementation(() => undefined);
    const assign = jest.spyOn(previewNavigation, 'assign').mockImplementation(() => undefined);

    initBankQuestionPreview('banner');
    clickExit();

    expect(assign).not.toHaveBeenCalled();
    jest.advanceTimersByTime(300);
    expect(assign).toHaveBeenCalledWith(`${window.location.origin}${BANK_PATH}`);
  });

  it('ignores an opener that no longer shows the activity bank', () => {
    const postMessage = jest.fn();
    window.opener = { ...bankOpener(postMessage), document: { querySelector: () => null } };

    initBankQuestionPreview('banner');
    const event = clickExit();

    expect(event.defaultPrevented).toBe(false);
    expect(postMessage).not.toHaveBeenCalled();
  });

  it('leaves modifier clicks to the browser', () => {
    const postMessage = jest.fn();
    window.opener = bankOpener(postMessage);

    initBankQuestionPreview('banner');
    const event = clickExit({ metaKey: true });

    expect(event.defaultPrevented).toBe(false);
    expect(postMessage).not.toHaveBeenCalled();
  });
});
