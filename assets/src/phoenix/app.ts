import * as React from 'react';
import * as ReactDOM from 'react-dom';
import 'react-phoenix';
import {
  Alert,
  Button,
  Carousel,
  Collapse,
  Dropdown,
  Modal,
  Offcanvas,
  Popover,
  ScrollSpy,
  Tab,
  Toast,
  Tooltip,
} from 'bootstrap';
import { Hooks } from 'hooks';
import NProgress from 'nprogress';
import { Socket } from 'phoenix';
import 'phoenix_html';
import { LiveSocket } from 'phoenix_live_view';
import { mountConsentPersistenceStatus } from 'components/cookies/ConsentPersistenceStatus';
import { selectCookieConsent } from 'components/cookies/CookieConsent';
import { selectCookiePreferences } from 'components/cookies/CookiePreferences';
import { retrieveCookies } from 'components/cookies/utils';
import { CreateAccountPopup } from 'components/messages/CreateAccountPopup';
import { HtmlTooltip } from 'hooks/html_tooltip';
import { PreviewAlternativesTabs } from 'hooks/preview_alternatives_tabs';
import { initializeStaticPreviewViewSelectors } from 'hooks/preview_view_selector';
import { initializeStaticScoreAsYouGoSavedWorkNotice } from 'hooks/score_as_you_go_saved_work_notice';
import { commandButtonClicked } from '../components/editing/elements/command_button/commandButtonClicked';
import { initActivityBridge, initPreviewActivityBridge } from './activity_bridge';
import { BANK_QUESTION_PREVIEW_BANNER_ID, initBankQuestionPreview } from './bank_question_preview';
import { finalize } from './finalize';
import { showModal } from './modal';
import { enableSubmitWhenTitleMatches } from './package_delete';
import {
  keepPreviewContextInLiveRedirects,
  keepPreviewContextInNavigation,
  previewContextParams,
} from './preview_context';
import { onReady } from './ready';
import './timezone';

(window as any).Alert = Alert;
(window as any).Button = Button;
(window as any).Dropdown = Dropdown;
(window as any).Carousel = Carousel;
(window as any).Collapse = Collapse;
(window as any).Offcanvas = Offcanvas;
(window as any).Modal = Modal;
(window as any).Popover = Popover;
(window as any).ScrollSpy = ScrollSpy;
(window as any).Tab = Tab;
(window as any).Toast = Toast;
(window as any).Tooltip = Tooltip;

keepPreviewContextInNavigation();

const csrfToken = (document as any)
  .querySelector('meta[name="csrf-token"]')
  .getAttribute('content');
const liveSocket = new LiveSocket('/live', Socket, {
  hooks: Hooks,
  params: () => ({
    _csrf_token: csrfToken,
    ...previewContextParams(),
    analytics_enabled: !!window.TorusAnalytics,
    analytics_page_path: window.TorusAnalytics?.pagePath,
  }),
  debug: false,
  timeout: 60000,
  metadata: {
    keydown: (e: any, _el: any) => {
      return {
        key: e.key,
        shiftKey: e.shiftKey,
      };
    },
  },
});

// Show progress bar on live navigation and form submits
// this only shows the topbar if it's taking longer than 200 msec to receive the phx:page-loading-stop event
let topBarScheduled: NodeJS.Timeout | undefined;
// NProgress's default template uses its selectors as invalid ARIA roles.
NProgress.configure({
  showSpinner: false,
  barSelector: '.bar',
  template: '<div class="bar" aria-hidden="true"><div class="peg"></div></div>',
});

window.addEventListener('phx:page-loading-start', () => {
  if (!topBarScheduled) {
    topBarScheduled = setTimeout(() => NProgress.start(), 200);
  }
});
window.addEventListener('phx:page-loading-stop', () => {
  topBarScheduled && clearTimeout(topBarScheduled);
  topBarScheduled = undefined;
  NProgress.done();
});

type LearningObjectivesScrollDetail = {
  id?: unknown;
  fallback_id?: unknown;
  selector?: unknown;
};

const LEARNING_OBJECTIVES_SCROLL_TIMEOUT = 3000;

// Only one scroll request can be pending: a stale one (a deep link whose panel is still
// loading) must not yank the page away from a newer one.
let pendingScrollFrame: number | null = null;

window.addEventListener('phx:learning-objectives-scroll', (event: Event) => {
  const detail = (event as CustomEvent<LearningObjectivesScrollDetail>).detail ?? {};
  const targetId = typeof detail.id === 'string' ? detail.id : null;
  const fallbackId = typeof detail.fallback_id === 'string' ? detail.fallback_id : null;
  const selector = typeof detail.selector === 'string' ? detail.selector : null;

  const findTarget = selector
    ? () => document.querySelector(selector)
    : targetId
    ? () => document.getElementById(targetId)
    : null;

  if (!findTarget) return;

  if (pendingScrollFrame !== null) {
    cancelAnimationFrame(pendingScrollFrame);
    pendingScrollFrame = null;
  }

  const prefersReducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  const scrollBehavior = prefersReducedMotion ? 'auto' : 'smooth';
  const scrollTo = (target: Element) =>
    target.scrollIntoView({ behavior: scrollBehavior, block: 'center' });

  // Expanded objective panels load asynchronously, so the target may not exist yet. Keep
  // looking until it shows up or the deadline passes; a selector resolves to the first match
  // in document order. On timeout fall back to an element known to be on the page already.
  const deadline = performance.now() + LEARNING_OBJECTIVES_SCROLL_TIMEOUT;

  const attempt = () => {
    const target = findTarget();

    if (target) {
      pendingScrollFrame = null;
      scrollTo(target);
      return;
    }

    if (performance.now() < deadline) {
      pendingScrollFrame = requestAnimationFrame(attempt);
      return;
    }

    pendingScrollFrame = null;
    const fallback = fallbackId ? document.getElementById(fallbackId) : null;
    if (fallback) scrollTo(fallback);
  };

  attempt();
});

// Expose React/Redux APIs to server-side rendered templates
function mount(Component: any, element: HTMLElement, context: any = {}) {
  ReactDOM.render(React.createElement(Component, context), element);
}

function openModal(id: string) {
  document.getElementById(id)?.classList.remove('hidden');
}

function closeModal(id: string) {
  document.getElementById(id)?.classList.add('hidden');
}

const confirmAction = (
  title: string,
  message: string,
  okCallback: () => void,
  cancelCallback: () => void,
  okLabel = 'Ok',
) => {
  const modalTitle = document.getElementById('modalTitle');
  const modalBody = document.getElementById('modalMessage');
  const modalOkButton = document.getElementById('modalOk');
  const modalCancelButton = document.getElementById('modalCancel');

  if (modalTitle && modalBody && modalOkButton && modalCancelButton) {
    modalTitle.innerHTML = title;
    modalBody.innerHTML = message;
    modalOkButton.innerHTML = okLabel;
    modalOkButton.onclick = () => {
      closeModal('modalConfirm');
      okCallback();
    };
    modalCancelButton.onclick = () => {
      closeModal('modalConfirm');
      cancelCallback();
    };

    openModal('modalConfirm');
  }
};

// Function to handle cookie preferences based on device type
const handleCookiePreferences = (privacyPoliciesUrl: string) => {
  // Use server-side device detection for consistent behavior
  const isMobile = (window as any).isMobileOrTablet || window.innerWidth <= 768; // fallback

  if (isMobile) {
    // On mobile/tablet, navigate to LiveView with current page as return_to
    const currentPath = window.location.pathname + window.location.search;
    const encodedReturnTo = encodeURIComponent(currentPath);
    window.location.href = `/cookie-preferences?return_to=${encodedReturnTo}`;
  } else {
    // On desktop, show React modal
    selectCookiePreferences({ privacyPoliciesUrl });
  }
};

// Global functions and objects:
window.OLI = {
  initActivityBridge,
  initPreviewActivityBridge,
  showModal,
  confirmAction,
  enableSubmitWhenTitleMatches,
  selectCookieConsent,
  selectCookiePreferences,
  handleCookiePreferences,
  retrieveCookies,
  onReady,
  finalize,
  CreateAccountPopup: (node: any, props: any) => mount(CreateAccountPopup, node, props),
};

// Covered roots provide the authoritative server decision, including on lessons
// without a footer. Wait until the body is ready before mounting the banner.
onReady(() => {
  const bootstrap = document.getElementById('torus-cookie-consent');
  if (!bootstrap?.dataset.config) return;
  try {
    const config = JSON.parse(bootstrap.dataset.config);
    (window as any).isMobileOrTablet = config.isMobileOrTablet === true;
    mountConsentPersistenceStatus();
    retrieveCookies('/consent/cookie', {
      privacyPoliciesUrl: config.privacyPoliciesUrl,
      preferences: config.preferences,
      isMobileOrTablet: config.isMobileOrTablet === true,
      signedIn: config.signedIn === true,
    });
  } catch {
    // Invalid bootstrap data cannot opt the browser into analytics.
  }
});

keepPreviewContextInLiveRedirects(liveSocket);

// connect if there are any LiveViews on the page
liveSocket.connect();

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)
window.liveSocket = liveSocket;

document.addEventListener('DOMContentLoaded', () => {
  initializeStaticScoreAsYouGoSavedWorkNotice();
  initializeStaticPreviewViewSelectors();

  // Activity bank question preview page
  if (document.getElementById(BANK_QUESTION_PREVIEW_BANNER_ID)) {
    initBankQuestionPreview();
    initPreviewActivityBridge('eventIntercept');
  }

  // initialize server-rendered preview limitation tooltips on controller-rendered pages,
  // where their Popover hook cannot mount
  document
    .querySelectorAll<HTMLElement>('[data-preview-limitation="server"] [data-tooltip-mode]')
    .forEach((el) => {
      if (!el.closest('[data-phx-session]')) HtmlTooltip.mounted.call({ el });
    });

  // initialize author page preview alternatives tabs, which are also controller-rendered
  document.querySelectorAll<HTMLElement>('[phx-hook="PreviewAlternativesTabs"]').forEach((el) => {
    if (!el.closest('[data-phx-session]')) PreviewAlternativesTabs.mounted.call({ el });
  });

  // initialize popover elements
  [].slice
    .call(document.querySelectorAll('[data-bs-toggle="popover"]'))
    .map((el: HTMLElement) => new Popover(el));

  // initialize tooltip elements
  [].slice
    .call(document.querySelectorAll('[data-bs-toggle="tooltip"]'))
    .map((el: HTMLElement) => new Tooltip(el));

  // initialize command button elements (delegated so LiveView-patched content works too)
  $(document).on('click', '[data-action="command-button"]', commandButtonClicked);

  // handle direct tab routing via url hash
  if (location.hash !== '') {
    // make tabs navigable by their link's href
    [].slice
      .call(document.querySelectorAll('a[data-bs-toggle="tab"][href="' + location.hash + '"]'))
      .map((el: HTMLElement) => new Tab(el).show());
  }

  // change the url hash when a new tab is selected
  [].slice.call(document.querySelectorAll('a[data-bs-toggle="tab"]')).map((el: HTMLElement) =>
    el.addEventListener('show.bs.tab', (e: any) => {
      return (location.hash = e.target?.getAttribute('href').substr(1));
    }),
  );

  const hljs = (window as any).hljs;

  if (hljs) {
    hljs.configure({
      cssSelector: 'pre code.torus-code',
    });

    hljs.highlightAll();
    hljs.initLineNumbersOnLoad();
  }
});

let currentlyPlaying: HTMLAudioElement | null = null;

window.toggleAudio = (element: HTMLAudioElement) => {
  if (!element) return;

  if (currentlyPlaying && currentlyPlaying !== element) {
    currentlyPlaying.pause();
  }

  if (element.paused) {
    currentlyPlaying = element;
    element.currentTime = 0;
    element.play();
  } else {
    element.pause();
  }
};

window.addEventListener('phx:js-exec', ({ detail }: any) => {
  document.querySelectorAll(detail.to).forEach((el) => {
    liveSocket.execJS(el, el.getAttribute(detail.attr));
  });
});

// Opens a preview in a new tab. Pushed by the server for template previews, and dispatched
// client-side (JS.dispatch) by Full Course Preview entry points so the tab is opened inside the
// click and its Exit Preview can close it.
window.addEventListener('phx:template-preview-open', ({ detail }: any) => {
  if (detail?.url) {
    window.open(detail.url, '_blank', 'noopener');
  }
});

window.addEventListener('mouseover', (e: any) => {
  // if the event's target has the xphx-mouseover attribute,
  // execute the commands on that element
  if (e.target.matches('[xphx-mouseover]')) {
    liveSocket.execJS(e.target, e.target.getAttribute('xphx-mouseover'));
  }
});

window.addEventListener('mouseout', (e: any) => {
  // if the event's target has the xphx-mouseout attribute,
  // execute the commands on that element
  if (e.target.matches('[xphx-mouseout]')) {
    liveSocket.execJS(e.target, e.target.getAttribute('xphx-mouseout'));
  }
});

declare global {
  interface Window {
    liveSocket: typeof liveSocket;
    toggleAudio: (element: HTMLAudioElement) => void;
    OLI: {
      initActivityBridge: typeof initActivityBridge;
      initPreviewActivityBridge: typeof initPreviewActivityBridge;
      showModal: typeof showModal;
      confirmAction: typeof confirmAction;
      enableSubmitWhenTitleMatches: typeof enableSubmitWhenTitleMatches;
      selectCookieConsent: typeof selectCookieConsent;
      selectCookiePreferences: typeof selectCookiePreferences;
      handleCookiePreferences: typeof handleCookiePreferences;
      retrieveCookies: typeof retrieveCookies;
      onReady: typeof onReady;
      finalize: typeof finalize;
      CreateAccountPopup: (node: any, props: any) => void;
    };
  }
}

export { liveSocket };
