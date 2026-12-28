import React from 'react';
import { useSelector } from 'react-redux';
import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import RestartLessonDialog from 'apps/delivery/layouts/deck/RestartLessonDialog';
import {
  selectIsGraded,
  selectPageSlug,
  selectPreviewMode,
  selectSectionSlug,
} from 'apps/delivery/store/features/page/slice';

jest.mock('react-redux', () => ({
  useSelector: jest.fn(),
  useDispatch: () => jest.fn(),
}));

jest.mock('data/persistence/page_lifecycle', () => ({
  finalizePageAttempt: jest.fn(),
}));

describe('RestartLessonDialog', () => {
  const originalLocation = window.location;
  const pagePath = '/sections/s/adaptive_lesson/p';

  beforeEach(() => {
    (useSelector as jest.Mock).mockImplementation((selector) => {
      switch (selector) {
        case selectIsGraded:
          return false;
        case selectPreviewMode:
          return false;
        case selectSectionSlug:
          return 's';
        case selectPageSlug:
          return 'p';
        default:
          return undefined;
      }
    });

    // `window.top.location` cannot be replaced in jsdom; assigning it fails and the dialog falls
    // back to `window.location.href`, which this stub records.
    Object.defineProperty(window, 'location', {
      configurable: true,
      value: {
        href: `${originalLocation.origin}${pagePath}`,
        origin: originalLocation.origin,
        pathname: pagePath,
        search: '',
        reload: jest.fn(),
      },
    });
  });

  afterEach(() => {
    Object.defineProperty(window, 'location', { configurable: true, value: originalLocation });
    document.head.innerHTML = '';
    jest.clearAllMocks();
  });

  const restart = () => {
    render(<RestartLessonDialog onRestart={jest.fn()} />);
    fireEvent.click(screen.getByTitle('OK, Restart Lesson'));
  };

  it("keeps a preview tab's context on the new practice attempt URL", async () => {
    const meta = document.createElement('meta');
    meta.name = 'preview-context';
    meta.content = 'tok';
    document.head.appendChild(meta);

    restart();

    await waitFor(() => expect(window.location.href).toContain('/attempt'));
    const url = new URL(window.location.href);
    expect(url.pathname).toBe('/sections/s/page/p/attempt');
    expect(url.searchParams.get('preview_ctx')).toBe('tok');
  });

  it('navigates to the new practice attempt URL unchanged outside a preview', async () => {
    restart();

    await waitFor(() => expect(window.location.href).toBe('/sections/s/page/p/attempt'));
  });
});
