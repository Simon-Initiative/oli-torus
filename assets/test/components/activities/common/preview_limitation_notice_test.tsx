import React from 'react';
import { render, screen } from '@testing-library/react';
import { PreviewLimitationNotice } from 'components/activities/common/delivery/PreviewLimitationNotice';

const settle = async () => {
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
};

describe('PreviewLimitationNotice', () => {
  it('renders a named trigger described by a non-interactive tooltip', () => {
    render(
      <PreviewLimitationNotice
        contentType="File upload"
        message="File uploads are not available in page preview."
      />,
    );

    const trigger = screen.getByRole('button', { name: 'Preview limitation: File upload' });
    const tooltip = document.getElementById(trigger.getAttribute('aria-describedby') as string);

    expect(tooltip).toHaveAttribute('role', 'tooltip');
    expect(tooltip).toHaveTextContent('File uploads are not available in page preview.');
    expect(tooltip?.querySelector('a, button, input')).toBeNull();
    expect(trigger.querySelector('svg')).toHaveAttribute('aria-hidden', 'true');
  });

  it('opens on keyboard focus and dismisses with Escape without moving focus', async () => {
    render(<PreviewLimitationNotice contentType="Logic Lab" message="Scores are not recorded." />);

    const trigger = screen.getByRole('button', { name: 'Preview limitation: Logic Lab' });
    const tooltip = document.getElementById(
      trigger.getAttribute('aria-describedby') as string,
    ) as HTMLElement;

    trigger.focus();
    await settle();
    expect(tooltip.hidden).toBe(false);

    trigger.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
    expect(tooltip.hidden).toBe(true);
    expect(document.activeElement).toBe(trigger);
  });

  it('removes its tooltip listeners when unmounted', () => {
    const { unmount } = render(
      <PreviewLimitationNotice contentType="Survey" message="Cannot reset here." />,
    );
    const removeListener = jest.spyOn(document, 'removeEventListener');

    unmount();

    const removed = removeListener.mock.calls.map(([event]) => event);
    expect(removed).toEqual(expect.arrayContaining(['click', 'keydown']));
    removeListener.mockRestore();
  });

  it('adds extra trigger classes when given', () => {
    render(
      <PreviewLimitationNotice
        contentType="LTI external tool"
        message="You cannot interact with this tool in page preview."
        triggerClassName="dark:text-Text-text-charcoal"
      />,
    );

    expect(
      screen.getByRole('button', { name: 'Preview limitation: LTI external tool' }),
    ).toHaveClass('text-Text-text-high', 'dark:text-Text-text-charcoal');
  });

  it('keeps wrapped content in place after the trigger', () => {
    render(
      <PreviewLimitationNotice contentType="Directed discussion" message="No posting.">
        <p>Discussion content</p>
      </PreviewLimitationNotice>,
    );

    expect(screen.getByText('Discussion content')).toBeInTheDocument();
    expect(
      screen.getByRole('button', { name: 'Preview limitation: Directed discussion' }),
    ).toBeInTheDocument();
  });
});
