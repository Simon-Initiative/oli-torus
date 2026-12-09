import React from 'react';
import { Button } from 'components/design_tokens/primitives/Button';
import { EyeIcon } from 'components/misc/icons/Icons';
import { ProjectSlug, ResourceId } from 'data/types';
import {
  BANK_QUESTION_PREVIEW_CHANNEL,
  BANK_QUESTION_PREVIEW_EXIT,
  BANK_QUESTION_PREVIEW_EXIT_ACK,
} from '../../phoenix/bank_question_preview';

export const bankQuestionPreviewPath = (projectSlug: ProjectSlug, activityId: ResourceId) =>
  `/authoring/project/${encodeURIComponent(projectSlug)}/bank/preview/${activityId}`;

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

type PreviewExitMessage = { type: typeof BANK_QUESTION_PREVIEW_EXIT; activityId: number };

const isPreviewExitMessage = (data: unknown): data is PreviewExitMessage => {
  if (typeof data !== 'object' || data === null) return false;
  const message = data as Record<string, unknown>;

  return message.type === BANK_QUESTION_PREVIEW_EXIT && Number.isInteger(message.activityId);
};

/**
 * Handles the message the preview tab sends on Exit: focuses the Preview link of that
 * question. Returns whether a link was focused; other message types and questions no
 * longer listed are ignored.
 */
export const focusPreviewLinkOnExit = (data: unknown, root: ParentNode = document) => {
  if (!isPreviewExitMessage(data)) return false;

  const link = root.querySelector<HTMLElement>(`[data-bank-preview-id="${data.activityId}"]`);
  link?.focus();

  return !!link;
};

/**
 * Listens for Exit from bank question preview tabs. When this bank lists the question, it
 * focuses its Preview link and acknowledges, so the preview tab closes itself. Returns a
 * cleanup function.
 */
export const listenForPreviewExit = (root: ParentNode = document) => {
  if (typeof BroadcastChannel === 'undefined') return () => undefined;

  const channel = new BroadcastChannel(BANK_QUESTION_PREVIEW_CHANNEL);

  channel.onmessage = ({ data }: MessageEvent<unknown>) => {
    if (focusPreviewLinkOnExit(data, root)) {
      const { activityId } = data as PreviewExitMessage;
      channel.postMessage({ type: BANK_QUESTION_PREVIEW_EXIT_ACK, activityId });
    }
  };

  return () => channel.close();
};
