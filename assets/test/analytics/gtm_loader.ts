/** Simulates a successful GTM script load without making a network request. */
export function mockGtmLoad() {
  const appendChild = document.head.appendChild.bind(document.head);
  return jest.spyOn(document.head, 'appendChild').mockImplementation((node) => {
    const appended = appendChild(node);
    if (
      node instanceof HTMLScriptElement &&
      node.src.startsWith('https://www.googletagmanager.com/')
    ) {
      void Promise.resolve().then(() => node.dispatchEvent(new Event('load')));
    }
    return appended;
  });
}
