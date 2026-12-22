import React, { useEffect } from 'react';
import { useSelector } from 'react-redux';
import type { DeadlineTiming } from '../../../../phoenix/deadline_channel';
import { useToggle } from 'components/hooks/useToggle';
import { finalizePageAttempt } from 'data/persistence/page_lifecycle';
import {
  selectIsGraded,
  selectPageSlug,
  selectPreviewMode,
  selectResourceAttemptGuid,
  selectSectionSlug,
} from '../../store/features/page/slice';
import LessonDeadlineDialog from './LessonDeadlineDialog';

const RETRY_DELAYS_MS = [5000, 10000, 20000];
const REQUEST_TIMEOUT_MS = 15000;

// The project's DOM typings omit the native dialog methods.
type ModalDialog = HTMLDialogElement & { showModal(): void; close(): void };

type SubmissionState = 'idle' | 'submitting' | { retry: () => void };

/**
 * A connection loss at zero can leave the attempt active until Oban runs.
 * Keep the lesson inert while the outcome is unknown. The normal completion
 * dialog navigates away on close, even if the student still has time to work.
 */
function SubmissionDialog({ state }: { state: Exclude<SubmissionState, 'idle'> }) {
  const ref = React.useRef<ModalDialog>(null);

  React.useLayoutEffect(() => {
    const dialog = ref.current!;
    const preventDismiss = (event: Event) => event.preventDefault();
    dialog.addEventListener('cancel', preventDismiss);
    dialog.showModal();
    return () => {
      dialog.removeEventListener('cancel', preventDismiss);
      dialog.close();
    };
  }, []);

  return (
    <dialog
      ref={ref}
      aria-labelledby="submission-status"
      className="m-auto w-full max-w-md rounded-lg bg-body p-6 text-center text-body-900 shadow-lg backdrop:bg-black/50"
    >
      <h2 id="submission-status" aria-live="polite" className="text-xl font-semibold">
        {state === 'submitting'
          ? 'Submitting your answers…'
          : "We couldn't confirm your submission."}
      </h2>
      {state !== 'submitting' && (
        <>
          <p className="my-4">Please check your connection and try again.</p>
          <button
            type="button"
            className="rounded bg-blue-700 px-4 py-2 text-white hover:bg-blue-800"
            onClick={state.retry}
          >
            Retry submission
          </button>
        </>
      )}
    </dialog>
  );
}

const MIN_TIME_TO_DISPLAY_SECONDS = 60 * 60; // Only display if less than an hour remaining

/**
 * Tracks the adaptive lesson countdown using the deadline the server sent on load.
 * An instructor can extend an exam from 11:00 to 11:30 while the tab stays open.
 * At 11:00 the original timer can reach zero even though the student still has
 * 30 minutes to work.
 *
 * For graded attempts that disallow late work, request automatic submission and
 * wait for server confirmation before showing the completion dialog. If the
 * deadline changed, keep the lesson open and apply the timing in the reply.
 * When late work is allowed, the dialog is informational and editing can continue.
 */
export const DeadlineTimer: React.FC<{
  deadline: number;
  lateSubmit: 'allow' | 'disallow';
  overviewURL: string;
  /** Receives the timing the server returns at zero, so the lesson can announce an extension. */
  onTiming?: (timing: DeadlineTiming) => void;
}> = ({ deadline, lateSubmit, overviewURL, onTiming }) => {
  const isPreviewMode = useSelector(selectPreviewMode);
  const graded = useSelector(selectIsGraded);
  const revisionSlug = useSelector(selectPageSlug);
  const sectionSlug = useSelector(selectSectionSlug);
  const attemptGuid = useSelector(selectResourceAttemptGuid);
  const [submission, setSubmission] = React.useState<SubmissionState>('idle');
  const [popupPolicy, setPopupPolicy] = React.useState(lateSubmit);
  const [remainingSeconds, setRemainingSeconds] = React.useState(Number.MAX_SAFE_INTEGER);
  const [tooltipOpen, , openTooltip, closeTooltip] = useToggle(false);
  const [timerOpen, toggleTimer] = useToggle(true);
  const [latePopupOpen, , showLatePopup, hideLatePopup] = useToggle(false);

  useEffect(() => {
    setSubmission('idle');
    if (isPreviewMode) return;
    let stopped = false;
    let timeout: ReturnType<typeof setTimeout>;
    let due = deadline;
    let policy = lateSubmit;
    hideLatePopup();

    // If the deadline passed before the student opened the lesson, skip the dialog
    // when there is nothing to auto-submit. Students allowed to work late would
    // see the same warning on every visit. On a practice page with late work
    // disabled, closing the dialog reloads the page and would reopen it forever.
    // Graded exams that disallow late work still need tick() to ask the server
    // whether the attempt has expired or the instructor extended it.
    if (deadline <= Date.now() && (!graded || lateSubmit === 'allow')) {
      setRemainingSeconds(0);
      return;
    }

    const showDeadline = () => {
      setSubmission('idle');
      setPopupPolicy(policy);
      showLatePopup();
    };

    const tick = () => {
      const seconds = Math.ceil((due - Date.now()) / 1000);
      setRemainingSeconds(seconds);
      if (due === Number.MAX_SAFE_INTEGER) return;
      if (seconds > 0) {
        timeout = setTimeout(tick, 1000);
      } else if (graded && policy === 'disallow') {
        submit(0);
      } else {
        showDeadline();
      }
    };

    // Retry is a single check of the same automatic submission. Sending a
    // manual submission here would bypass an extension granted while offline.
    const offerRetry = (): void => setSubmission({ retry: () => submit(RETRY_DELAYS_MS.length) });

    const submit = async (retryIndex: number): Promise<void> => {
      setSubmission('submitting');

      // A dropped connection can leave fetch pending. Bound the wait locally.
      // The server can still commit after the timeout, so a later response of
      // already_submitted also confirms success (including an Oban submission).
      const request = finalizePageAttempt(sectionSlug, revisionSlug, attemptGuid, true).catch(
        (error) => {
          const status = error?.status;
          return !status || status >= 500 ? ('retry' as const) : ('failed' as const);
        },
      );
      const expired = new Promise<'retry'>((resolve) => {
        timeout = setTimeout(() => resolve('retry'), REQUEST_TIMEOUT_MS);
      });
      const result = await Promise.race([request, expired]);
      if (stopped) return;
      clearTimeout(timeout);

      if (result === 'retry') {
        const delay = RETRY_DELAYS_MS[retryIndex];
        if (delay === undefined) return offerRetry();
        timeout = setTimeout(() => submit(retryIndex + 1), delay);
        return;
      }
      if (result === 'failed' || result.result === 'failure') return offerRetry();
      if ('deadline' in result) {
        setSubmission('idle');
        if (result.deadline === null) return onTiming?.(result);
        // The instructor can allow late work without moving the deadline.
        // Keeping 'disallow' would immediately trigger another submission.
        const previousDue = due;
        due = Date.now() + (result.deadline - result.serverTime);
        policy = result.autoSubmit ? 'disallow' : 'allow';
        tick();
        // Report only an extension, so the lesson can announce it. A policy-only
        // change stays local: new props would restart this effect, and an overdue
        // restart with late work allowed hides the warning tick() just opened.
        if (due >= previousDue + 1000) onTiming?.(result);
        return;
      }
      if (result.commandResult === 'failure' && result.reason !== 'already_submitted') {
        return offerRetry();
      }
      showDeadline();
    };

    tick();
    return () => {
      stopped = true;
      clearTimeout(timeout);
    };
  }, [
    deadline,
    lateSubmit,
    isPreviewMode,
    graded,
    sectionSlug,
    revisionSlug,
    attemptGuid,
    showLatePopup,
    hideLatePopup,
    onTiming,
  ]);

  if (isPreviewMode) return null;

  if (submission !== 'idle') return <SubmissionDialog state={submission} />;

  if (latePopupOpen) {
    return (
      <LessonDeadlineDialog
        lateSubmit={popupPolicy}
        onClose={hideLatePopup}
        overviewURL={overviewURL}
      />
    );
  }

  if (remainingSeconds > MIN_TIME_TO_DISPLAY_SECONDS) return null;
  if (remainingSeconds <= 0) return null;

  const minutes = Math.floor(remainingSeconds / 60);
  const seconds = Math.floor(remainingSeconds % 60);
  const collapsedWidthClass = 'w-12';
  const expandedWidthClass = 'w-48';
  const widthClass = tooltipOpen ? expandedWidthClass : collapsedWidthClass;
  const commonClassName =
    'cursor-pointer box-content text-sm fixed text-center top-12 right-2 z-[2000] bg-body text-body-900 deadline-timer border-[#d9d9de] border-[1px] transition-[width]';
  const timerClassName = `overflow-hidden p-2 ${widthClass} ${commonClassName}`;
  const collapsedClassName = `overflow-hidden p-1 w-3 ${commonClassName}`;
  const className = timerOpen ? timerClassName : collapsedClassName;
  return (
    <div
      id="deadline-timer"
      onMouseEnter={openTooltip}
      onMouseLeave={closeTooltip}
      className={className}
      onClick={toggleTimer}
    >
      {timerOpen && (
        <div className="whitespace-nowrap">
          {tooltipOpen && <span>Submission Deadline:&nbsp;</span>}
          {minutes}:{seconds < 10 ? `0${seconds}` : seconds}
        </div>
      )}

      {timerOpen || (
        <>
          <i aria-label="Deadline Clock" className="fa fa-clock" />
        </>
      )}
    </div>
  );
};
