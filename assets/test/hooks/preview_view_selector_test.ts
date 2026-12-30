import { initPreviewViewSelector } from 'hooks/preview_view_selector';

const render = () => {
  document.body.innerHTML = `
    <div id="preview-view-selector">
      <button id="trigger" data-preview-view-trigger aria-expanded="false">Instructor view</button>
      <ul role="listbox" class="hidden">
        <li id="instructor" role="option" tabindex="-1" aria-selected="true" data-label="Instructor view"></li>
        <li id="student" role="option" tabindex="-1" aria-selected="false" data-label="Student preview" data-href="/sections/math/learn"></li>
      </ul>
      <span data-preview-view-status></span>
    </div>
  `;

  const root = document.getElementById('preview-view-selector') as HTMLElement;
  const cleanup = initPreviewViewSelector(root);

  return {
    cleanup,
    trigger: document.getElementById('trigger') as HTMLButtonElement,
    listbox: root.querySelector('[role="listbox"]') as HTMLElement,
    status: root.querySelector('[data-preview-view-status]') as HTMLElement,
  };
};

const key = (el: HTMLElement, keyName: string) =>
  el.dispatchEvent(new KeyboardEvent('keydown', { key: keyName, bubbles: true }));

describe('PreviewViewSelector', () => {
  afterEach(() => window.sessionStorage.clear());

  it('opens from the keyboard on the selected option and moves with the arrow keys', () => {
    const { trigger, listbox, cleanup } = render();

    key(trigger, 'ArrowDown');

    expect(listbox.classList.contains('hidden')).toBe(false);
    expect(trigger.getAttribute('aria-expanded')).toBe('true');
    expect(document.activeElement?.id).toBe('instructor');

    key(listbox, 'ArrowDown');
    expect(document.activeElement?.id).toBe('student');

    key(listbox, 'Home');
    expect(document.activeElement?.id).toBe('instructor');

    cleanup();
  });

  it('closes with Escape and returns focus to the trigger', () => {
    const { trigger, listbox, cleanup } = render();

    key(trigger, 'Enter');
    key(listbox, 'Escape');

    expect(listbox.classList.contains('hidden')).toBe(true);
    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    expect(document.activeElement).toBe(trigger);

    cleanup();
  });

  it('choosing the active view only closes the listbox', () => {
    const { trigger, listbox, cleanup } = render();

    key(trigger, 'Enter');
    key(listbox, 'Enter');

    expect(listbox.classList.contains('hidden')).toBe(true);
    expect(document.activeElement).toBe(trigger);
    expect(window.sessionStorage.getItem('torus-preview-view-switched')).toBeNull();

    cleanup();
  });

  it('announces the new view and focuses the selector after switching', () => {
    jest.useFakeTimers();
    window.sessionStorage.setItem('torus-preview-view-switched', 'Student preview');

    const { trigger, status, cleanup } = render();

    expect(document.activeElement).toBe(trigger);
    expect(window.sessionStorage.getItem('torus-preview-view-switched')).toBeNull();

    // The announcement lands after the focus change, so screen readers do not skip it.
    expect(status.textContent).toBe('');
    jest.advanceTimersByTime(500);
    expect(status.textContent).toBe('Now viewing Student preview');

    cleanup();
    jest.useRealTimers();
  });

  describe('choosing the other view', () => {
    const originalLocation = window.location;
    const assign = jest.fn();

    beforeEach(() => {
      Object.defineProperty(window, 'location', {
        configurable: true,
        value: { ...originalLocation, assign },
      });
    });

    afterEach(() => {
      Object.defineProperty(window, 'location', { configurable: true, value: originalLocation });
      assign.mockReset();
    });

    it('remembers the new view for the announcement and navigates to it', () => {
      const { trigger, listbox, cleanup } = render();

      key(trigger, 'Enter');
      key(listbox, 'ArrowDown');
      key(listbox, 'Enter');

      expect(window.sessionStorage.getItem('torus-preview-view-switched')).toBe('Student preview');
      expect(assign).toHaveBeenCalledWith('/sections/math/learn');

      cleanup();
    });

    it("keeps the tab's preview context in the URL it navigates to", () => {
      const meta = document.createElement('meta');
      meta.name = 'preview-context';
      meta.content = 'tok';
      document.head.appendChild(meta);
      const { listbox, cleanup } = render();

      (listbox.querySelector('#student') as HTMLElement).click();

      const url = new URL(assign.mock.calls[0][0]);
      expect(url.pathname).toBe('/sections/math/learn');
      expect(url.searchParams.get('preview_ctx')).toBe('tok');

      document.head.innerHTML = '';
      cleanup();
    });

    it('still navigates when sessionStorage is unavailable', () => {
      const setItem = jest.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
        throw new Error('storage disabled');
      });
      const { listbox, cleanup } = render();

      (listbox.querySelector('#student') as HTMLElement).click();

      expect(assign).toHaveBeenCalledWith('/sections/math/learn');

      setItem.mockRestore();
      cleanup();
    });
  });

  it('renders without an announcement when sessionStorage is unavailable', () => {
    const getItem = jest.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
      throw new Error('storage disabled');
    });
    const { trigger, status, cleanup } = render();

    expect(document.activeElement).not.toBe(trigger);
    expect(status.textContent).toBe('');

    getItem.mockRestore();
    cleanup();
  });

  it('closes on a click outside, and stops listening after cleanup', () => {
    const { trigger, listbox, cleanup } = render();

    trigger.click();
    expect(listbox.classList.contains('hidden')).toBe(false);

    document.body.click();
    expect(listbox.classList.contains('hidden')).toBe(true);

    trigger.click();
    cleanup();
    document.body.click();
    expect(listbox.classList.contains('hidden')).toBe(false);
  });

  it('moves with End, wraps around with ArrowUp and closes with Tab from the trigger', () => {
    const { trigger, listbox, cleanup } = render();

    key(trigger, 'Enter');
    key(listbox, 'End');
    expect(document.activeElement?.id).toBe('student');

    key(listbox, 'Home');
    key(listbox, 'ArrowUp');
    expect(document.activeElement?.id).toBe('student');

    key(listbox, 'Tab');
    expect(listbox.classList.contains('hidden')).toBe(true);
    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    // Focus is back on the trigger, so the browser's own Tab move continues from the selector.
    expect(document.activeElement).toBe(trigger);

    cleanup();
  });

  describe('first-use guidance', () => {
    const fetchMock = jest.fn();
    const originalFetch = global.fetch;

    const renderGuidance = () => {
      document.head.innerHTML = `
        <meta name="csrf-token" content="csrf" />
        <meta name="preview-context" content="tok" />
      `;
      document.body.innerHTML = `
        <div id="preview-view-selector">
          <button id="trigger" data-preview-view-trigger aria-expanded="false" aria-describedby="message">Instructor view</button>
          <ul role="listbox" class="hidden">
            <li role="option" tabindex="-1" aria-selected="true"></li>
          </ul>
          <div data-preview-view-guidance data-dismiss-path="/dismiss">
            <button id="dismiss" data-preview-view-guidance-dismiss>Dismiss</button>
          </div>
        </div>
      `;
      const root = document.getElementById('preview-view-selector') as HTMLElement;

      return {
        cleanup: initPreviewViewSelector(root),
        trigger: document.getElementById('trigger') as HTMLButtonElement,
        dismiss: document.getElementById('dismiss') as HTMLButtonElement,
        listbox: root.querySelector('[role="listbox"]') as HTMLElement,
      };
    };

    const guidance = () => document.querySelector('[data-preview-view-guidance]');
    const settle = () => new Promise((resolve) => setTimeout(resolve, 0));

    beforeEach(() => {
      fetchMock.mockReset().mockResolvedValue({ status: 204 });
      global.fetch = fetchMock;
    });

    afterEach(() => {
      global.fetch = originalFetch;
      document.head.innerHTML = '';
    });

    it('does not move focus or save anything when it is displayed', () => {
      const { cleanup } = renderGuidance();

      expect(document.activeElement).toBe(document.body);
      expect(fetchMock).not.toHaveBeenCalled();

      cleanup();
    });

    it('saves the dismissal, removes the guidance and focuses the selector', async () => {
      const { trigger, dismiss, cleanup } = renderGuidance();

      dismiss.focus();
      dismiss.click();
      expect(guidance()).not.toBeNull();
      expect(trigger.hasAttribute('aria-describedby')).toBe(true);
      await settle();

      expect(fetchMock).toHaveBeenCalledTimes(1);
      expect(fetchMock).toHaveBeenCalledWith(
        '/dismiss',
        expect.objectContaining({
          method: 'POST',
          headers: { 'X-CSRF-Token': 'csrf', 'x-torus-preview-context': 'tok' },
        }),
      );
      expect(guidance()).toBeNull();
      expect(trigger.hasAttribute('aria-describedby')).toBe(false);
      expect(document.activeElement).toBe(trigger);

      cleanup();
    });

    it('dismisses with Escape only while focus is within the guidance', async () => {
      const { trigger, dismiss, cleanup } = renderGuidance();

      trigger.focus();
      key(trigger, 'Escape');
      await settle();
      expect(fetchMock).not.toHaveBeenCalled();
      expect(guidance()).not.toBeNull();

      const onWindowKeyDown = jest.fn();
      window.addEventListener('keydown', onWindowKeyDown);
      dismiss.focus();
      key(dismiss, 'Escape');
      await settle();
      window.removeEventListener('keydown', onWindowKeyDown);
      expect(onWindowKeyDown).not.toHaveBeenCalled();
      expect(guidance()).toBeNull();
      expect(document.activeElement).toBe(trigger);

      cleanup();
    });

    it.each([
      ['the server fails', () => Promise.resolve({ status: 500 })],
      ['the request is redirected to a page', () => Promise.resolve({ status: 200 })],
      ['the network fails', () => Promise.reject(new Error('offline'))],
    ])('stays available to retry when %s', async (_name, response) => {
      fetchMock.mockImplementationOnce(response);
      const { dismiss, cleanup } = renderGuidance();

      dismiss.focus();
      dismiss.click();
      await settle();
      expect(guidance()).not.toBeNull();
      expect(document.activeElement).toBe(dismiss);

      dismiss.click();
      await settle();
      expect(guidance()).toBeNull();

      cleanup();
    });

    it('leaves the selector usable and does not take focus from elsewhere', async () => {
      const { trigger, dismiss, listbox, cleanup } = renderGuidance();

      trigger.click();
      expect(listbox.classList.contains('hidden')).toBe(false);
      expect(guidance()).not.toBeNull();

      dismiss.click();
      expect(listbox.classList.contains('hidden')).toBe(true);
      (document.activeElement as HTMLElement).blur();
      await settle();
      expect(guidance()).toBeNull();
      expect(document.activeElement).toBe(document.body);

      cleanup();
    });
  });
});
