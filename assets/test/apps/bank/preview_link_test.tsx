import React from 'react';
import { render, screen } from '@testing-library/react';
import {
  BANK_TAB_ID,
  PreviewLink,
  bankQuestionPreviewPath,
  focusPreviewLinkOnExit,
  listenForPreviewExit,
} from 'apps/bank/PreviewLink';
import {
  BANK_QUESTION_PREVIEW_CHANNEL,
  BANK_QUESTION_PREVIEW_EXIT,
  BANK_QUESTION_PREVIEW_EXIT_ACK,
} from '../../../src/phoenix/bank_question_preview';
import { FakeBroadcastChannel } from '../../utils/fake_broadcast_channel';

describe('PreviewLink', () => {
  it('opens the question preview in a new tab without an opener', () => {
    render(<PreviewLink projectSlug="my_project" activityId={42} title="Photosynthesis" />);

    const link = screen.getByRole('link', { name: 'Preview Photosynthesis (opens in a new tab)' });

    expect(link).toHaveTextContent('Preview');
    expect(link).toHaveAttribute(
      'href',
      `/authoring/project/my_project/bank/preview/42?bank_tab=${BANK_TAB_ID}`,
    );
    expect(link).toHaveAttribute('target', '_blank');
    expect(link).toHaveAttribute('rel', 'noopener');
    expect(link).toHaveAttribute('data-bank-preview-id', '42');
  });

  it('builds the preview path from the project slug, activity id, and bank tab', () => {
    expect(bankQuestionPreviewPath('a b', 7, 'tab 1')).toBe(
      '/authoring/project/a%20b/bank/preview/7?bank_tab=tab%201',
    );
  });
});

describe('preview exit handling', () => {
  beforeEach(() => {
    render(
      <>
        <PreviewLink projectSlug="p" activityId={1} title="First" />
        <PreviewLink projectSlug="p" activityId={2} title="Second" />
      </>,
    );
  });

  const second = () => screen.getByRole('link', { name: 'Preview Second (opens in a new tab)' });

  describe('focusPreviewLinkOnExit', () => {
    it('focuses the Preview link of the exited question', () => {
      expect(
        focusPreviewLinkOnExit({
          type: BANK_QUESTION_PREVIEW_EXIT,
          activityId: 2,
          bankTabId: BANK_TAB_ID,
        }),
      ).toBe(true);
      expect(second()).toHaveFocus();
    });

    it('ignores other message types', () => {
      expect(
        focusPreviewLinkOnExit({ type: 'something-else', activityId: 2, bankTabId: BANK_TAB_ID }),
      ).toBe(false);
      expect(second()).not.toHaveFocus();
    });

    it('ignores malformed activity ids', () => {
      expect(
        focusPreviewLinkOnExit({
          type: BANK_QUESTION_PREVIEW_EXIT,
          activityId: '2"] , a[href',
          bankTabId: BANK_TAB_ID,
        }),
      ).toBe(false);
      expect(document.body).toHaveFocus();
    });

    it('ignores previews opened from another bank tab', () => {
      expect(
        focusPreviewLinkOnExit({
          type: BANK_QUESTION_PREVIEW_EXIT,
          activityId: 2,
          bankTabId: 'another-tab',
        }),
      ).toBe(false);
      expect(second()).not.toHaveFocus();
    });

    it('does nothing when the question is no longer listed', () => {
      expect(
        focusPreviewLinkOnExit({
          type: BANK_QUESTION_PREVIEW_EXIT,
          activityId: 99,
          bankTabId: BANK_TAB_ID,
        }),
      ).toBe(false);
      expect(document.body).toHaveFocus();
    });
  });

  describe('listenForPreviewExit', () => {
    beforeEach(() => FakeBroadcastChannel.install());
    afterEach(() => FakeBroadcastChannel.uninstall());

    const previewTab = () => new FakeBroadcastChannel(BANK_QUESTION_PREVIEW_CHANNEL);

    it('focuses the exited question and acknowledges the preview tab', () => {
      const stop = listenForPreviewExit();
      const preview = previewTab();
      const acks: unknown[] = [];
      preview.onmessage = ({ data }) => acks.push(data);

      preview.postMessage({
        type: BANK_QUESTION_PREVIEW_EXIT,
        activityId: 2,
        bankTabId: BANK_TAB_ID,
      });

      expect(second()).toHaveFocus();
      expect(acks).toEqual([{ type: BANK_QUESTION_PREVIEW_EXIT_ACK, activityId: 2 }]);
      stop();
    });

    it('lets only the bank tab that opened the preview answer', () => {
      const stopThis = listenForPreviewExit(document, BANK_TAB_ID);
      const stopOther = listenForPreviewExit(document, 'another-tab');
      const preview = previewTab();
      const acks: unknown[] = [];
      preview.onmessage = ({ data }) => acks.push(data);

      preview.postMessage({
        type: BANK_QUESTION_PREVIEW_EXIT,
        activityId: 2,
        bankTabId: BANK_TAB_ID,
      });

      expect(acks).toEqual([{ type: BANK_QUESTION_PREVIEW_EXIT_ACK, activityId: 2 }]);
      stopThis();
      stopOther();
    });

    it('does not acknowledge questions it does not list', () => {
      const stop = listenForPreviewExit();
      const preview = previewTab();
      const acks: unknown[] = [];
      preview.onmessage = ({ data }) => acks.push(data);

      preview.postMessage({
        type: BANK_QUESTION_PREVIEW_EXIT,
        activityId: 99,
        bankTabId: BANK_TAB_ID,
      });

      expect(acks).toEqual([]);
      stop();
    });

    it('stops listening when cleaned up', () => {
      const stop = listenForPreviewExit();
      stop();

      previewTab().postMessage({
        type: BANK_QUESTION_PREVIEW_EXIT,
        activityId: 2,
        bankTabId: BANK_TAB_ID,
      });

      expect(second()).not.toHaveFocus();
    });
  });
});
