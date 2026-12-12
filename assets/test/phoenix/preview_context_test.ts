import {
  PREVIEW_CONTEXT_HEADER,
  PREVIEW_CONTEXT_PARAM,
  keepPreviewContextInLiveRedirects,
  keepPreviewContextInNavigation,
  previewContextParams,
  withPreviewContextHeader,
  withPreviewContextUrl,
} from 'phoenix/preview_context';

const setPreviewContext = (token: string) => {
  const meta = document.createElement('meta');
  meta.name = 'preview-context';
  meta.content = token;
  document.head.appendChild(meta);
};

describe('preview context', () => {
  afterEach(() => {
    document.head.innerHTML = '';
  });

  describe('without a context', () => {
    it('leaves headers, URLs and socket params unchanged', () => {
      const headers = { 'Content-Type': 'application/json' };

      expect(withPreviewContextHeader(headers)).toBe(headers);
      expect(withPreviewContextUrl('/sections/s/lesson/p')).toBe('/sections/s/lesson/p');
      expect(previewContextParams()).toEqual({});
    });
  });

  describe('with a context', () => {
    beforeEach(() => setPreviewContext('tok'));

    it('adds the header and keeps the caller headers', () => {
      expect(withPreviewContextHeader({ 'Content-Type': 'application/json' })).toEqual({
        'Content-Type': 'application/json',
        [PREVIEW_CONTEXT_HEADER]: 'tok',
      });
    });

    it('adds the param to same-origin delivery URLs and keeps their query', () => {
      const url = new URL(withPreviewContextUrl('/sections/s/lesson/p?a=1'));

      expect(url.origin).toBe(window.location.origin);
      expect(url.pathname).toBe('/sections/s/lesson/p');
      expect(url.searchParams.get('a')).toBe('1');
      expect(url.searchParams.get(PREVIEW_CONTEXT_PARAM)).toBe('tok');
    });

    it('leaves other paths and other origins unchanged', () => {
      expect(withPreviewContextUrl('/authoring/projects')).toBe('/authoring/projects');
      expect(withPreviewContextUrl('https://example.com/sections/s')).toBe(
        'https://example.com/sections/s',
      );
    });

    it('returns the socket param', () => {
      expect(previewContextParams()).toEqual({ [PREVIEW_CONTEXT_PARAM]: 'tok' });
    });

    describe('navigation', () => {
      // jsdom does not navigate; stop the default action after the capture listeners ran.
      const stopNavigation = (event: Event) => event.preventDefault();

      beforeAll(() => {
        keepPreviewContextInNavigation();
        window.addEventListener('click', stopNavigation);
        window.addEventListener('submit', stopNavigation);
      });

      afterAll(() => {
        window.removeEventListener('click', stopNavigation);
        window.removeEventListener('submit', stopNavigation);
      });

      afterEach(() => {
        document.body.innerHTML = '';
      });

      it('adds the param to a delivery link when it is clicked', () => {
        document.body.innerHTML = '<a href="/sections/s/learn">Learn</a><a href="/users">U</a>';
        const [delivery, other] = Array.from(document.querySelectorAll('a'));

        delivery.click();
        other.click();

        expect(
          new URL(delivery.getAttribute('href') as string).searchParams.get(PREVIEW_CONTEXT_PARAM),
        ).toBe('tok');
        expect(other.getAttribute('href')).toBe('/users');
      });

      it('adds a hidden field to a GET form and the param to a POST form action', () => {
        document.body.innerHTML = `
          <form id="get" method="get" action="/sections/s/search"></form>
          <form id="post" method="post" action="/sections/s/page"></form>
          <form id="live" method="post" action="/sections/s/live" phx-submit="save"></form>`;
        const form = (id: string) => document.getElementById(id) as HTMLFormElement;

        ['get', 'post', 'live'].forEach((id) => form(id).requestSubmit());

        const field = form('get').querySelector(
          `input[name="${PREVIEW_CONTEXT_PARAM}"]`,
        ) as HTMLInputElement;
        expect(field.value).toBe('tok');
        expect(
          new URL(form('post').getAttribute('action') as string).searchParams.get(
            PREVIEW_CONTEXT_PARAM,
          ),
        ).toBe('tok');
        expect(form('live').getAttribute('action')).toBe('/sections/s/live');
      });

      it.each(['auxclick', 'contextmenu'])(
        'adds the param to a delivery link opened in a new tab (%s)',
        (type) => {
          document.body.innerHTML = '<a href="/sections/s/learn">Learn</a>';
          const link = document.querySelector('a') as HTMLAnchorElement;

          link.dispatchEvent(new MouseEvent(type, { bubbles: true, button: 1 }));

          expect(
            new URL(link.getAttribute('href') as string).searchParams.get(PREVIEW_CONTEXT_PARAM),
          ).toBe('tok');
        },
      );

      it('adds a hidden field to a GET form without an action on a URL with the param', () => {
        window.history.pushState({}, '', `/sections/s/search?${PREVIEW_CONTEXT_PARAM}=tok`);
        document.body.innerHTML = `
          <form method="get"><input name="method" value="x" /></form>`;
        const form = document.querySelector('form') as HTMLFormElement;

        form.requestSubmit();
        window.history.pushState({}, '', '/');

        const field = form.querySelector(
          `input[name="${PREVIEW_CONTEXT_PARAM}"]`,
        ) as HTMLInputElement;
        expect(field.value).toBe('tok');
      });
    });

    it('keeps the context in live redirects', () => {
      const redirect = jest.fn();
      const historyRedirect = jest.fn();
      const liveSocket = { redirect, historyRedirect };

      keepPreviewContextInLiveRedirects(liveSocket);
      liveSocket.redirect('/sections/s', 'flash');
      liveSocket.historyRedirect('event', '/sections/s/learn', 'push');

      expect(new URL(redirect.mock.calls[0][0]).searchParams.get(PREVIEW_CONTEXT_PARAM)).toBe(
        'tok',
      );
      expect(redirect.mock.calls[0][1]).toBe('flash');
      expect(
        new URL(historyRedirect.mock.calls[0][1]).searchParams.get(PREVIEW_CONTEXT_PARAM),
      ).toBe('tok');
      expect(historyRedirect.mock.calls[0][2]).toBe('push');
    });
  });
});
