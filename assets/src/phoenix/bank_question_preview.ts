export const BANK_QUESTION_PREVIEW_EXIT = 'oli:bank-question-preview-exit';

// Time to wait for window.close() before falling back to navigating to the bank.
const CLOSE_FALLBACK_DELAY_MS = 300;

// The opener counts only while it is still a same-origin activity bank, which lists its
// questions' Preview links. Otherwise Exit falls back to navigating to the bank.
const bankOpener = (opener: Window | null): Window | null => {
  try {
    return opener &&
      !opener.closed &&
      opener.location.origin === window.location.origin &&
      opener.document.querySelector('[data-bank-preview-id]')
      ? opener
      : null;
  } catch {
    // Accessing a cross-origin opener's location throws.
    return null;
  }
};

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
 * Wires the activity bank question preview banner: moves focus to the preview heading,
 * keeps focused content clear of the sticky banner, and makes Exit preview return to the
 * bank tab that opened the preview. The Exit link navigates to the bank when there is no
 * same-origin opener or the tab cannot be closed.
 */
export const initBankQuestionPreview = (bannerId: string) => {
  const banner = document.getElementById(bannerId);
  if (!banner) return;

  reserveBannerSpace(banner);
  banner.querySelector<HTMLElement>('[data-preview-heading]')?.focus();

  // Keep the opener privately and clear window.opener, so third-party frames embedded in
  // the question cannot reach (and redirect) the bank tab.
  const savedOpener = window.opener as Window | null;
  window.opener = null;

  const exitLink = banner.querySelector<HTMLAnchorElement>('[data-preview-exit]');
  const activityId = Number(banner.dataset.activityId);

  exitLink?.addEventListener('click', (event) => {
    if (!isPlainClick(event)) return;

    const opener = bankOpener(savedOpener);
    if (!opener) return;

    event.preventDefault();
    opener.postMessage({ type: BANK_QUESTION_PREVIEW_EXIT, activityId }, window.location.origin);
    window.close();
    window.setTimeout(() => previewNavigation.assign(exitLink.href), CLOSE_FALLBACK_DELAY_MS);
  });
};
