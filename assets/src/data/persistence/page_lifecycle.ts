import { SectionSlug } from 'data/types';
import { ServerError, makeRequest } from './common';

export type ActionSuccess = {
  result: 'success';
  commandResult: 'success';
  redirectTo: string;
  restartUrl?: string;
};

export type ActionFailure = {
  result: 'success';
  commandResult: 'failure';
  reason: string;
  redirectTo: string;
  restartUrl?: string;
};

export type ActionResult = ActionSuccess | ActionFailure;

/** Timing shared by LiveView replies and the adaptive page lifecycle API. */
export type DeadlineReply = {
  /** Effective deadline including grace, in Unix milliseconds. Null stops the timer. */
  deadline: number | null;
  /** Server time in Unix milliseconds, used to compensate for device clock skew. */
  serverTime: number;
  /** False when late work is allowed, even if the deadline has already passed. */
  autoSubmit: boolean;
};

type DeadlineChanged = DeadlineReply & {
  result: 'success';
  commandResult: 'failure';
  reason: 'deadline_changed';
};

/** Intentional submissions omit the timer flag and can finish before the cutoff. */
export function finalizePageAttempt(
  sectionSlug: SectionSlug,
  revisionSlug: string,
  attemptGuid: string,
): Promise<ActionResult | ServerError>;
/**
 * Timers must pass auto=true. Omitting it would let a tab that missed an
 * extension submit early through the intentional submission path.
 * A deadline_changed reply leaves the attempt open. Use its timing to resume
 * or stop the countdown and keep the student on the lesson.
 */
export function finalizePageAttempt(
  sectionSlug: SectionSlug,
  revisionSlug: string,
  attemptGuid: string,
  auto: true,
): Promise<ActionResult | DeadlineChanged | ServerError>;
export function finalizePageAttempt(
  sectionSlug: SectionSlug,
  revisionSlug: string,
  attemptGuid: string,
  auto = false,
): Promise<ActionResult | DeadlineChanged | ServerError> {
  const body = {
    action: 'finalize',
    ...(auto && { auto }),
    section_slug: sectionSlug,
    revision_slug: revisionSlug,
    attempt_guid: attemptGuid,
  };
  const params = {
    method: 'POST',
    body: JSON.stringify(body),
    url: `/page_lifecycle`,
  };

  return makeRequest<ActionResult | DeadlineChanged>(params);
}

export function finalizePageProgress(attemptGuid: string): Promise<ActionResult | ServerError> {
  const body = {
    action: 'mark_completed',
    attempt_guid: attemptGuid,
  };
  const params = {
    method: 'POST',
    body: JSON.stringify(body),
    url: `/page_lifecycle`,
  };

  return makeRequest<ActionResult>(params);
}
