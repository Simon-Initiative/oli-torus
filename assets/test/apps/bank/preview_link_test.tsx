import React from 'react';
import { render, screen } from '@testing-library/react';
import {
  PreviewLink,
  bankQuestionPreviewPath,
  focusPreviewLinkOnExit,
} from 'apps/bank/PreviewLink';
import { BANK_QUESTION_PREVIEW_EXIT } from '../../../src/phoenix/bank_question_preview';

const exitMessage = (data: unknown, origin = window.location.origin) =>
  new MessageEvent('message', { data, origin });

describe('PreviewLink', () => {
  it('opens the question preview in a new tab that keeps its opener', () => {
    render(<PreviewLink projectSlug="my_project" activityId={42} title="Photosynthesis" />);

    const link = screen.getByRole('link', { name: 'Preview Photosynthesis (opens in a new tab)' });

    expect(link).toHaveTextContent('Preview');
    expect(link).toHaveAttribute('href', '/authoring/project/my_project/bank/preview/42');
    expect(link).toHaveAttribute('target', '_blank');
    expect(link).toHaveAttribute('rel', 'opener');
    expect(link).toHaveAttribute('data-bank-preview-id', '42');
  });

  it('builds the preview path from the project slug and activity id', () => {
    expect(bankQuestionPreviewPath('a b', 7)).toBe('/authoring/project/a%20b/bank/preview/7');
  });
});

describe('focusPreviewLinkOnExit', () => {
  beforeEach(() => {
    render(
      <>
        <PreviewLink projectSlug="p" activityId={1} title="First" />
        <PreviewLink projectSlug="p" activityId={2} title="Second" />
      </>,
    );
  });

  const second = () => screen.getByRole('link', { name: 'Preview Second (opens in a new tab)' });

  it('focuses the Preview link of the exited question', () => {
    focusPreviewLinkOnExit(exitMessage({ type: BANK_QUESTION_PREVIEW_EXIT, activityId: 2 }));

    expect(second()).toHaveFocus();
  });

  it('ignores messages from another origin', () => {
    focusPreviewLinkOnExit(
      exitMessage({ type: BANK_QUESTION_PREVIEW_EXIT, activityId: 2 }, 'https://evil.example'),
    );

    expect(second()).not.toHaveFocus();
  });

  it('ignores other message types', () => {
    focusPreviewLinkOnExit(exitMessage({ type: 'something-else', activityId: 2 }));

    expect(second()).not.toHaveFocus();
  });

  it('ignores malformed activity ids', () => {
    focusPreviewLinkOnExit(
      exitMessage({ type: BANK_QUESTION_PREVIEW_EXIT, activityId: '2"] , a[href' }),
    );

    expect(document.body).toHaveFocus();
  });

  it('does nothing when the question is no longer listed', () => {
    focusPreviewLinkOnExit(exitMessage({ type: BANK_QUESTION_PREVIEW_EXIT, activityId: 99 }));

    expect(document.body).toHaveFocus();
  });
});
