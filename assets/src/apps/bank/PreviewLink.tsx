import React from 'react';
import { Button } from 'components/design_tokens/primitives/Button';
import { EyeIcon } from 'components/misc/icons/Icons';
import { ProjectSlug, ResourceId } from 'data/types';
import guid from 'utils/guid';
import {
  BANK_QUESTION_PREVIEW_CHANNEL,
  BANK_QUESTION_PREVIEW_EXIT,
  BANK_QUESTION_PREVIEW_EXIT_ACK,
} from '../../phoenix/bank_question_preview';

/** Identifies this bank tab, so only it answers Exit from the previews it opened. */
export const BANK_TAB_ID = guid();

export const bankQuestionPreviewPath = (
  projectSlug: ProjectSlug,
  activityId: ResourceId,
  bankTabId: string = BANK_TAB_ID,
) =>
  `/authoring/project/${encodeURIComponent(projectSlug)}/bank/preview/${activityId}` +
  `?bank_tab=${encodeURIComponent(bankTabId)}`;

export type PreviewLinkProps = {
  projectSlug: ProjectSlug;
  activityId: ResourceId;
  title: string;
};

/**
 * Opens the standalone student preview of one bank question in a new tab, without an
 * opener. Exit preview reaches this link back over a BroadcastChannel.
 */
export const PreviewLink = ({ projectSlug, activityId, title }: PreviewLinkProps) => (
  <Button
    href={bankQuestionPreviewPath(projectSlug, activityId)}
    target="_blank"
    rel="noopener"
    aria-label={`Preview ${title} (opens in a new tab)`}
    data-bank-preview-id={activityId}
    iconLeft={<EyeIcon width={16} height={16} />}
  >
    Preview
  </Button>
);

type PreviewExitMessage = {
  type: typeof BANK_QUESTION_PREVIEW_EXIT;
  activityId: number;
  bankTabId: string;
};

const isPreviewExitMessage = (data: unknown, bankTabId: string): data is PreviewExitMessage => {
  if (typeof data !== 'object' || data === null) return false;
  const message = data as Record<string, unknown>;

  return (
    message.type === BANK_QUESTION_PREVIEW_EXIT &&
    Number.isInteger(message.activityId) &&
    message.bankTabId === bankTabId
  );
};

/**
 * Handles the message the preview tab sends on Exit: focuses the Preview link of that
 * question. Returns whether a link was focused; other message types, previews opened from
 * another bank tab, and questions no longer listed are ignored.
 */
export const focusPreviewLinkOnExit = (
  data: unknown,
  root: ParentNode = document,
  bankTabId: string = BANK_TAB_ID,
) => {
  if (!isPreviewExitMessage(data, bankTabId)) return false;

  const link = root.querySelector<HTMLElement>(`[data-bank-preview-id="${data.activityId}"]`);
  link?.focus();

  return !!link;
};

/**
 * Listens for Exit from the bank question preview tabs this bank tab opened. When it lists
 * the question, it focuses its Preview link and acknowledges, so the preview tab closes
 * itself. Returns a cleanup function.
 */
export const listenForPreviewExit = (
  root: ParentNode = document,
  bankTabId: string = BANK_TAB_ID,
) => {
  if (typeof BroadcastChannel === 'undefined') return () => undefined;

  const channel = new BroadcastChannel(BANK_QUESTION_PREVIEW_CHANNEL);

  channel.onmessage = ({ data }: MessageEvent<unknown>) => {
    if (focusPreviewLinkOnExit(data, root, bankTabId)) {
      const { activityId } = data as PreviewExitMessage;
      channel.postMessage({ type: BANK_QUESTION_PREVIEW_EXIT_ACK, activityId });
    }
  };

  return () => channel.close();
};
