import React from 'react';
import { Button } from 'components/design_tokens/primitives/Button';
import { EyeIcon } from 'components/misc/icons/Icons';
import { ProjectSlug, ResourceId } from 'data/types';
import { BANK_QUESTION_PREVIEW_EXIT } from '../../phoenix/bank_question_preview';

export const bankQuestionPreviewPath = (projectSlug: ProjectSlug, activityId: ResourceId) =>
  `/authoring/project/${encodeURIComponent(projectSlug)}/bank/preview/${activityId}`;

export type PreviewLinkProps = {
  projectSlug: ProjectSlug;
  activityId: ResourceId;
  title: string;
};

/**
 * Opens the standalone student preview of one bank question in a new tab. The opener is
 * kept so Exit preview can return focus to this link.
 */
export const PreviewLink = ({ projectSlug, activityId, title }: PreviewLinkProps) => (
  <Button
    href={bankQuestionPreviewPath(projectSlug, activityId)}
    target="_blank"
    rel="opener"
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
 * Handles the message the preview tab posts on Exit: focuses the Preview link of that
 * question. Ignores other origins, other message types, and questions no longer listed.
 */
export const focusPreviewLinkOnExit = (
  event: MessageEvent<unknown>,
  root: ParentNode = document,
) => {
  if (event.origin !== window.location.origin) return;
  if (!isPreviewExitMessage(event.data)) return;

  root.querySelector<HTMLElement>(`[data-bank-preview-id="${event.data.activityId}"]`)?.focus();
};
