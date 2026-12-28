// A preview tab carries a signed preview context token (see OliWeb.PreviewContext). The server
// renders it in <meta name="preview-context"> and keeps it in the `preview_ctx` URL param. This
// module sends it with API requests and keeps it in the tab's delivery navigation. A tab without
// a context sends nothing.

export const PREVIEW_CONTEXT_PARAM = 'preview_ctx';
export const PREVIEW_CONTEXT_HEADER = 'x-torus-preview-context';

export function getPreviewContext(): string | null {
  const meta = document.querySelector('meta[name="preview-context"]')?.getAttribute('content');

  return meta || new URLSearchParams(window.location.search).get(PREVIEW_CONTEXT_PARAM) || null;
}

// Returns the caller's headers plus the preview context header when the tab has a context.
export function withPreviewContextHeader<T extends Record<string, string>>(
  headers: T = {} as T,
): T {
  const token = getPreviewContext();

  return token ? { ...headers, [PREVIEW_CONTEXT_HEADER]: token } : headers;
}

// Adds the preview context to a same-origin delivery URL (`/sections/...`). Other URLs, and any
// URL in a tab without a context, are returned unchanged.
export function withPreviewContextUrl(url: string, token = getPreviewContext()): string {
  const parsed = token ? deliveryUrl(url) : null;
  if (!token || !parsed) return url;

  parsed.searchParams.set(PREVIEW_CONTEXT_PARAM, token);

  return parsed.toString();
}

// Parses a same-origin delivery URL (`/sections/...`); returns null for any other URL.
function deliveryUrl(url: string): URL | null {
  try {
    const parsed = new URL(url, window.location.href);
    const delivery =
      parsed.origin === window.location.origin && parsed.pathname.startsWith('/sections/');

    return delivery ? parsed : null;
  } catch {
    return null;
  }
}

function onClick(event: MouseEvent) {
  const link = (event.target as Element | null)?.closest?.('a[href]');
  const href = link?.getAttribute('href');

  if (link && href && !href.startsWith('#')) {
    const url = withPreviewContextUrl(href);
    if (url !== href) link.setAttribute('href', url);
  }
}

function onSubmit(event: SubmitEvent) {
  const form = event.target as HTMLFormElement;
  const token = getPreviewContext();

  if (!token || form.hasAttribute('phx-submit')) return;

  const action = form.getAttribute('action') || window.location.href;
  if (!deliveryUrl(action)) return;

  // A GET form replaces the action's query with its fields, so the token goes in a field.
  // The attribute is read because a control named `method` would shadow `form.method`.
  if ((form.getAttribute('method') || 'get').toLowerCase() === 'get') {
    if (!form.querySelector(`input[name="${PREVIEW_CONTEXT_PARAM}"]`)) {
      const input = document.createElement('input');
      input.type = 'hidden';
      input.name = PREVIEW_CONTEXT_PARAM;
      input.value = token;
      form.appendChild(input);
    }
  } else {
    form.setAttribute('action', withPreviewContextUrl(action, token));
  }
}

// Keeps the context in links (including middle-click and the context menu, which open new tabs)
// and forms. The listeners run in the capture phase, before LiveView's own navigation handlers
// read the link.
export function keepPreviewContextInNavigation() {
  window.addEventListener('click', onClick, true);
  window.addEventListener('auxclick', onClick, true);
  window.addEventListener('contextmenu', onClick, true);
  window.addEventListener('submit', onSubmit, true);
}

// Keeps the context in redirects and live navigation pushed by the server to a connected
// LiveView, which change the location without a link.
export function keepPreviewContextInLiveRedirects(liveSocket: any) {
  const redirect = liveSocket.redirect.bind(liveSocket);
  const historyRedirect = liveSocket.historyRedirect.bind(liveSocket);

  liveSocket.redirect = (to: string, ...rest: any[]) =>
    redirect(withPreviewContextUrl(to), ...rest);

  liveSocket.historyRedirect = (event: Event, href: string, ...rest: any[]) =>
    historyRedirect(event, withPreviewContextUrl(href), ...rest);
}

// Connect params for LiveView sockets.
export function previewContextParams(): Record<string, string> {
  const token = getPreviewContext();

  return token ? { [PREVIEW_CONTEXT_PARAM]: token } : {};
}
