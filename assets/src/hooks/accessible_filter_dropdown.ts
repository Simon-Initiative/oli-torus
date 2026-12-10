import type { Hook } from 'phoenix_live_view/assets/js/types/view_hook';

type AccessibleFilterDropdownState = {
  onTriggerClick?: () => void;
  onTriggerKeydown?: EventListener;
  onPanelKeydown?: EventListener;
  onPanelHide?: EventListener;
  onPanelShow?: EventListener;
  onDocumentKeydown?: EventListener;
  onTabChange?: () => void;
  onPageLoadingStart?: () => void;
  onTabClick?: (event: MouseEvent) => void;
  closePanel?: () => void;
  syncExpanded?: () => void;
  activeTabHref?: string | null;
  observer?: MutationObserver;
};

const FOCUSABLE_SELECTOR =
  'button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';

let activeFilterPanel: HTMLElement | null = null;

export const AccessibleFilterDropdown: Hook<AccessibleFilterDropdownState> = {
  mounted() {
    const trigger = this.el.querySelector('[data-filter-trigger]') as HTMLElement | null;
    const panel = this.el.querySelector('[data-filter-panel]') as HTMLElement | null;
    if (!trigger || !panel) return;

    panel.tabIndex = -1;

    const panelIsOpen = () => window.getComputedStyle(panel).display !== 'none';
    const syncChevron = (expanded: boolean) => {
      const panelId = panel.getAttribute('id') || '';
      const triggerId = panelId.replace(/(_form|-options-container)$/, '');
      document.getElementById(`${triggerId}-up-icon`)?.classList.toggle('hidden', !expanded);
      document.getElementById(`${triggerId}-down-icon`)?.classList.toggle('hidden', expanded);
    };
    const syncExpanded = () => {
      const expanded = panelIsOpen();
      trigger.setAttribute('aria-expanded', expanded ? 'true' : 'false');
      syncChevron(expanded);
    };
    const focusableElements = () =>
      Array.from(panel.querySelectorAll<HTMLElement>(FOCUSABLE_SELECTOR)).filter((element) => {
        let currentElement: HTMLElement | null = element;

        while (currentElement && currentElement !== this.el.parentElement) {
          const styles = window.getComputedStyle(currentElement);
          if (styles.display === 'none' || styles.visibility === 'hidden') return false;
          currentElement = currentElement.parentElement;
        }

        return true;
      });
    const focusFirstControl = () => {
      const focusTarget = focusableElements()[0] || panel;
      focusTarget.focus({ preventScroll: true });
    };
    const syncExpandedAndFocus = () => {
      syncExpanded();

      if (panelIsOpen() && activeFilterPanel && activeFilterPanel !== panel) {
        closePanel();
        return;
      }

      if (panelIsOpen() && !activeFilterPanel) activeFilterPanel = panel;

      if (
        panelIsOpen() &&
        (document.activeElement === trigger || document.activeElement === panel)
      ) {
        focusFirstControl();
      }
    };
    const closePanel = () => {
      panel.style.display = 'none';
      panel.classList.add('hidden');

      if (activeFilterPanel === panel) activeFilterPanel = null;
      syncExpanded();
    };
    const activeTabHref = () =>
      document.querySelector('[data-insights-tab].active')?.getAttribute('href') || null;
    const closeOtherPanels = () => {
      document.querySelectorAll<HTMLElement>('[data-filter-panel]').forEach((otherPanel) => {
        if (otherPanel === panel) return;

        otherPanel.style.display = 'none';
        otherPanel.classList.add('hidden');

        const otherRoot = otherPanel.closest('[phx-hook="AccessibleFilterDropdown"]');
        otherRoot?.querySelector('[data-filter-trigger]')?.setAttribute('aria-expanded', 'false');

        const panelId = otherPanel.getAttribute('id') || '';
        const triggerId = panelId.replace(/(_form|-options-container)$/, '');
        document.getElementById(`${triggerId}-up-icon`)?.classList.add('hidden');
        document.getElementById(`${triggerId}-down-icon`)?.classList.remove('hidden');
      });
    };
    this.closePanel = closePanel;
    this.syncExpanded = syncExpanded;

    this.onTriggerClick = () => {
      closeOtherPanels();
      activeFilterPanel = panel;
      requestAnimationFrame(() => {
        syncExpanded();
        if (trigger.getAttribute('aria-expanded') === 'true') {
          focusFirstControl();
        }
      });
    };
    this.onTriggerKeydown = (event: Event) => {
      const keyboardEvent = event as KeyboardEvent;
      if (keyboardEvent.key !== 'Enter' && keyboardEvent.key !== ' ') return;

      closeOtherPanels();
      activeFilterPanel = panel;
      requestAnimationFrame(() => {
        syncExpanded();
        if (trigger.getAttribute('aria-expanded') === 'true') focusFirstControl();
      });
    };
    this.onPanelKeydown = (event: Event) => {
      const keyboardEvent = event as KeyboardEvent;
      const target = keyboardEvent.target as HTMLElement | null;
      const usesNativeArrowNavigation =
        target instanceof HTMLInputElement || target instanceof HTMLTextAreaElement;
      const shouldUseCustomArrowNavigation =
        !usesNativeArrowNavigation && !(target instanceof HTMLSelectElement);

      const elements = focusableElements();
      const currentIndex = elements.indexOf(document.activeElement as HTMLElement);
      switch (keyboardEvent.key) {
        case 'ArrowDown':
        case 'ArrowRight':
          if (shouldUseCustomArrowNavigation && currentIndex >= 0) {
            keyboardEvent.preventDefault();
            elements[(currentIndex + 1) % elements.length]?.focus();
          }
          break;
        case 'ArrowUp':
        case 'ArrowLeft':
          if (shouldUseCustomArrowNavigation && currentIndex >= 0) {
            keyboardEvent.preventDefault();
            elements[(currentIndex - 1 + elements.length) % elements.length]?.focus();
          }
          break;
        case 'Escape':
          keyboardEvent.preventDefault();
          closePanel();
          syncExpanded();
          trigger.focus();
          break;
        default:
          break;
      }
    };
    this.onPanelHide = () => {
      closePanel();
    };
    this.onPanelShow = () => {
      if (activeFilterPanel && activeFilterPanel !== panel) {
        closePanel();
        return;
      }

      activeFilterPanel = panel;
      syncExpandedAndFocus();
    };
    this.onDocumentKeydown = (event: Event) => {
      const keyboardEvent = event as KeyboardEvent;
      const eventTarget = keyboardEvent.target;
      const activeElement = document.activeElement;
      const focusIsInFilter =
        (eventTarget instanceof Node &&
          (panel.contains(eventTarget) || trigger.contains(eventTarget))) ||
        panel.contains(activeElement) ||
        trigger.contains(activeElement);

      if (keyboardEvent.key !== 'Escape' || !panelIsOpen() || !focusIsInFilter) return;

      keyboardEvent.preventDefault();
      keyboardEvent.stopPropagation();
      closePanel();
      syncExpanded();
      trigger.focus({ preventScroll: true });
    };
    this.onTabChange = closePanel;
    this.onPageLoadingStart = closePanel;
    this.onTabClick = (event: MouseEvent) => {
      if (event.target instanceof Element && event.target.closest('[data-insights-tab]')) {
        closePanel();
      }
    };

    trigger.addEventListener('click', this.onTriggerClick);
    trigger.addEventListener('keydown', this.onTriggerKeydown);
    panel.addEventListener('keydown', this.onPanelKeydown);
    panel.addEventListener('phx:hide-end', this.onPanelHide);
    panel.addEventListener('phx:show-end', this.onPanelShow);
    document.addEventListener('keydown', this.onDocumentKeydown, true);
    document.addEventListener('click', this.onTabClick, true);
    document.addEventListener('phx:close-filter-dropdowns', this.onTabChange);
    window.addEventListener('phx:close-filter-dropdowns', this.onTabChange);
    window.addEventListener('phx:page-loading-start', this.onPageLoadingStart);
    this.observer = new MutationObserver(syncExpandedAndFocus);
    this.observer.observe(panel, { attributes: true, attributeFilter: ['class', 'style'] });
    this.activeTabHref = activeTabHref();
    syncExpanded();
  },

  updated() {
    this.syncExpanded?.();
    const panel = this.el.querySelector('[data-filter-panel]') as HTMLElement | null;
    const currentTabHref =
      document.querySelector('[data-insights-tab].active')?.getAttribute('href') || null;

    if (panel && window.getComputedStyle(panel).display !== 'none' && activeFilterPanel !== panel) {
      this.closePanel?.();
    }

    if (this.activeTabHref !== undefined && currentTabHref !== this.activeTabHref) {
      this.closePanel?.();
    }

    this.activeTabHref = currentTabHref;
  },

  destroyed() {
    const trigger = this.el.querySelector('[data-filter-trigger]');
    const panel = this.el.querySelector('[data-filter-panel]');
    if (trigger && this.onTriggerClick) trigger.removeEventListener('click', this.onTriggerClick);
    if (trigger && this.onTriggerKeydown)
      trigger.removeEventListener('keydown', this.onTriggerKeydown);
    if (panel && this.onPanelKeydown) panel.removeEventListener('keydown', this.onPanelKeydown);
    if (panel && this.onPanelHide) panel.removeEventListener('phx:hide-end', this.onPanelHide);
    if (panel && this.onPanelShow) panel.removeEventListener('phx:show-end', this.onPanelShow);
    if (this.onDocumentKeydown)
      document.removeEventListener('keydown', this.onDocumentKeydown, true);
    if (this.onTabChange)
      document.removeEventListener('phx:close-filter-dropdowns', this.onTabChange);
    if (this.onTabChange)
      window.removeEventListener('phx:close-filter-dropdowns', this.onTabChange);
    if (this.onPageLoadingStart)
      window.removeEventListener('phx:page-loading-start', this.onPageLoadingStart);
    if (this.onTabClick) document.removeEventListener('click', this.onTabClick, true);
    this.closePanel = undefined;
    this.syncExpanded = undefined;
    if (activeFilterPanel === panel) activeFilterPanel = null;
    this.observer?.disconnect();
  },
};
