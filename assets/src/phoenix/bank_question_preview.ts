export const BANK_QUESTION_PREVIEW_BANNER_ID = 'bank-question-preview-banner';

/** Same-origin channel the preview tab and the activity bank use to coordinate Exit. */
export const BANK_QUESTION_PREVIEW_CHANNEL = 'oli:bank-question-preview';
export const BANK_QUESTION_PREVIEW_EXIT = 'exit';
export const BANK_QUESTION_PREVIEW_EXIT_ACK = 'exit-ack';

// Time to wait for an activity bank tab to acknowledge Exit before navigating to the bank.
const ACK_TIMEOUT_MS = 1000;
// Time to wait for window.close() before falling back to navigating to the bank.
const CLOSE_FALLBACK_DELAY_MS = 300;

const isPlainClick = (event: MouseEvent) =>
  event.button === 0 && !event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey;

/** Navigation of the current tab, kept on an object so tests can observe the fallback. */
export const previewNavigation = {
  assign: (href: string) => window.location.assign(href),
};

const reserveBannerSpace = (banner: HTMLElement) => {
  const update = () => {
    document.documentElement.style.scrollPaddingTop = `${banner.offsetHeight}px`;
  };

  update();

  if (typeof ResizeObserver !== 'undefined') {
    new ResizeObserver(update).observe(banner);
  }
};

/**
 * Asks the bank tab that opened this preview, over a same-origin BroadcastChannel, to
 * restore focus to this question's Preview link. Closes the preview tab when that bank tab
 * acknowledges, and otherwise navigates to the bank.
 */
const exitToBank = (activityId: number, bankTabId: string, bankHref: string) => {
  const channel = new BroadcastChannel(BANK_QUESTION_PREVIEW_CHANNEL);

  const noAck = window.setTimeout(() => {
    channel.close();
    previewNavigation.assign(bankHref);
  }, ACK_TIMEOUT_MS);

  channel.onmessage = ({ data }: MessageEvent<unknown>) => {
    const message = data as { type?: unknown; activityId?: unknown } | null;
    if (message?.type !== BANK_QUESTION_PREVIEW_EXIT_ACK || message.activityId !== activityId) {
      return;
    }

    window.clearTimeout(noAck);
    channel.close();
    window.close();
    window.setTimeout(() => previewNavigation.assign(bankHref), CLOSE_FALLBACK_DELAY_MS);
  };

  channel.postMessage({ type: BANK_QUESTION_PREVIEW_EXIT, activityId, bankTabId });
};

/**
 * Wires the activity bank question preview banner: moves focus to the preview heading,
 * keeps focused content clear of the sticky banner, and makes Exit preview return to the
 * bank tab the preview was opened from (identified by the `bank_tab` query parameter). The
 * Exit link navigates to the bank when that tab does not answer, the parameter is missing,
 * or BroadcastChannel is unavailable.
 */
export const initBankQuestionPreview = (bannerId: string = BANK_QUESTION_PREVIEW_BANNER_ID) => {
  const banner = document.getElementById(bannerId);
  if (!banner) return;

  reserveBannerSpace(banner);
  banner.querySelector<HTMLElement>('[data-preview-heading]')?.focus();

  const exitLink = banner.querySelector<HTMLAnchorElement>('[data-preview-exit]');
  const activityId = Number(banner.dataset.activityId);
  const bankTabId = new URLSearchParams(window.location.search).get('bank_tab');

  exitLink?.addEventListener('click', (event) => {
    if (!isPlainClick(event) || !bankTabId) return;
    if (!Number.isInteger(activityId) || typeof BroadcastChannel === 'undefined') return;

    event.preventDefault();
    exitToBank(activityId, bankTabId, exitLink.href);
  });
};
