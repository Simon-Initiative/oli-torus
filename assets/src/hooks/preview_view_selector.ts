// View selector for the instructor preview header (Instructor View / Student Preview).
//
// Implements the listbox pattern: the trigger exposes aria-expanded and controls a listbox whose
// options expose aria-selected. Choosing the other view navigates with a full page load, so the
// announcement and the focus restore happen on the next page via sessionStorage.
//
// It also handles the first-use guidance next to the selector, which stays on the page until its
// dismissal is saved.
import { withPreviewContextHeader, withPreviewContextUrl } from '../phoenix/preview_context';

const SWITCHED_VIEW_KEY = 'torus-preview-view-switched';
const ANNOUNCEMENT_DELAY_MS = 500;

type Cleanup = () => void;

const readSwitchedView = (): string | null => {
  try {
    const value = window.sessionStorage.getItem(SWITCHED_VIEW_KEY);
    window.sessionStorage.removeItem(SWITCHED_VIEW_KEY);
    return value;
  } catch (_error) {
    return null;
  }
};

const rememberSwitchedView = (label: string) => {
  try {
    window.sessionStorage.setItem(SWITCHED_VIEW_KEY, label);
  } catch (_error) {
    // Storage can be unavailable (privacy modes); the switch still works without the announcement.
  }
};

// Returns true only when the server confirms the write. A followed redirect (for example, to log in
// after the session expired) also ends in a successful response, so only 204 counts.
const saveGuidanceDismissal = async (path: string): Promise<boolean> => {
  const csrfToken = document.querySelector('meta[name="csrf-token"]')?.getAttribute('content');

  try {
    const response = await fetch(path, {
      method: 'POST',
      credentials: 'same-origin',
      // Completes the write when the user leaves the page right after dismissing.
      keepalive: true,
      headers: withPreviewContextHeader(csrfToken ? { 'X-CSRF-Token': csrfToken } : {}),
    });

    return response.status === 204;
  } catch (_error) {
    return false;
  }
};

const initGuidance = (guidance: HTMLElement, trigger: HTMLElement): Cleanup => {
  const dismissButton = guidance.querySelector('[data-preview-view-guidance-dismiss]');

  const dismiss = async () => {
    const saved = await saveGuidanceDismissal(guidance.dataset.dismissPath || '');
    if (!saved) return;

    const hadFocus = guidance.contains(document.activeElement);
    guidance.remove();
    trigger.removeAttribute('aria-describedby');
    if (hadFocus) trigger.focus();
  };

  const onKeyDown = (event: KeyboardEvent) => {
    if (event.key !== 'Escape') return;

    event.preventDefault();
    // The page's side panels also close with Escape, through listeners on the window.
    event.stopPropagation();
    dismiss();
  };

  dismissButton?.addEventListener('click', dismiss);
  guidance.addEventListener('keydown', onKeyDown);

  return () => {
    dismissButton?.removeEventListener('click', dismiss);
    guidance.removeEventListener('keydown', onKeyDown);
  };
};

export const initPreviewViewSelector = (root: HTMLElement): Cleanup => {
  const trigger = root.querySelector<HTMLButtonElement>('[data-preview-view-trigger]');
  const listbox = root.querySelector<HTMLElement>('[role="listbox"]');
  const status = root.querySelector<HTMLElement>('[data-preview-view-status]');
  const guidance = root.querySelector<HTMLElement>('[data-preview-view-guidance]');

  if (!trigger || !listbox) return () => undefined;

  const options = () => Array.from(listbox.querySelectorAll<HTMLElement>('[role="option"]'));
  const isOpen = () => !listbox.classList.contains('hidden');

  const open = (focusIndex?: number) => {
    listbox.classList.remove('hidden');
    trigger.setAttribute('aria-expanded', 'true');
    const all = options();
    const selectedIndex = all.findIndex((o) => o.getAttribute('aria-selected') === 'true');
    all[focusIndex ?? Math.max(selectedIndex, 0)]?.focus();
  };

  const close = (restoreFocus: boolean) => {
    listbox.classList.add('hidden');
    trigger.setAttribute('aria-expanded', 'false');
    if (restoreFocus) trigger.focus();
  };

  const choose = (option: HTMLElement) => {
    const href = option.dataset.href;

    if (option.getAttribute('aria-selected') === 'true' || !href) {
      close(true);
      return;
    }

    rememberSwitchedView(option.dataset.label || '');
    window.location.assign(withPreviewContextUrl(href));
  };

  const onTriggerClick = () => (isOpen() ? close(true) : open());

  const onTriggerKeyDown = (event: KeyboardEvent) => {
    if (['ArrowDown', 'ArrowUp', 'Enter', ' '].includes(event.key)) {
      event.preventDefault();
      open(event.key === 'ArrowUp' ? options().length - 1 : undefined);
    }
  };

  const onListKeyDown = (event: KeyboardEvent) => {
    const all = options();
    const index = all.findIndex((option) => option === document.activeElement);

    switch (event.key) {
      case 'ArrowDown':
        event.preventDefault();
        all[(index + 1) % all.length]?.focus();
        break;
      case 'ArrowUp':
        event.preventDefault();
        all[(index - 1 + all.length) % all.length]?.focus();
        break;
      case 'Home':
        event.preventDefault();
        all[0]?.focus();
        break;
      case 'End':
        event.preventDefault();
        all[all.length - 1]?.focus();
        break;
      case 'Enter':
      case ' ':
        event.preventDefault();
        if (index >= 0) choose(all[index]);
        break;
      case 'Escape':
        event.preventDefault();
        close(true);
        break;
      case 'Tab':
        // Return focus to the trigger before the browser moves it, so Tab continues from the
        // selector instead of from an option that is now hidden.
        close(true);
        break;
      default:
        break;
    }
  };

  const onListClick = (event: MouseEvent) => {
    const option =
      event.target instanceof Element ? event.target.closest<HTMLElement>('[role="option"]') : null;
    if (option) choose(option);
  };

  const onDocumentClick = (event: MouseEvent) => {
    if (!isOpen() || !(event.target instanceof Node)) return;
    if (!root.contains(event.target) || guidance?.contains(event.target)) close(false);
  };

  trigger.addEventListener('click', onTriggerClick);
  trigger.addEventListener('keydown', onTriggerKeyDown);
  listbox.addEventListener('keydown', onListKeyDown);
  listbox.addEventListener('click', onListClick);
  document.addEventListener('click', onDocumentClick);
  const cleanupGuidance = guidance ? initGuidance(guidance, trigger) : undefined;

  // Screen readers tend to skip live-region changes made while the page is still loading and while
  // they read the newly focused trigger, so the announcement is written a moment later.
  let announcement: number | undefined;
  const switchedView = readSwitchedView();
  if (switchedView) {
    trigger.focus();
    announcement = window.setTimeout(() => {
      if (status) status.textContent = `Now viewing ${switchedView}`;
    }, ANNOUNCEMENT_DELAY_MS);
  }

  return () => {
    window.clearTimeout(announcement);
    trigger.removeEventListener('click', onTriggerClick);
    trigger.removeEventListener('keydown', onTriggerKeyDown);
    listbox.removeEventListener('keydown', onListKeyDown);
    listbox.removeEventListener('click', onListClick);
    document.removeEventListener('click', onDocumentClick);
    cleanupGuidance?.();
  };
};

export const PreviewViewSelector = {
  mounted() {
    this.cleanup = initPreviewViewSelector(this.el);
  },

  destroyed() {
    this.cleanup?.();
  },
};

export const initializeStaticPreviewViewSelectors = () => {
  document
    .querySelectorAll<HTMLElement>('[data-preview-view-selector-static="true"]')
    .forEach((el) => initPreviewViewSelector(el));
};
