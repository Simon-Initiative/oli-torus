import { useCallback, useEffect, useRef, useState } from 'react';
import {
  NOTICE_MS,
  extensionNotice,
  recallDeadline,
  rememberDeadline,
} from 'utils/deadline_notice';
import { DeadlineTiming, watchDeadline } from '../../phoenix/deadline_channel';

type LateSubmit = 'allow' | 'disallow';

export interface LiveDeadlineOptions {
  attemptGuid?: string;
  /** Server-clock deadline in milliseconds; 0 when the assessment has none. */
  effectiveEndTime: number;
  currentServerTime: number;
  lateSubmit: LateSubmit;
  /** False in review, preview, or without an open graded attempt. */
  enabled: boolean;
  watch?: typeof watchDeadline;
}

type Applied = { deadline: number | null; local: number; lateSubmit: LateSubmit };

// DeadlineTimer treats MAX_SAFE_INTEGER as an assessment without a deadline.
const NO_DEADLINE = Number.MAX_SAFE_INTEGER;

// Anchor the server's remaining time to the device clock, which may be off.
const toLocal = ({ deadline, serverTime }: DeadlineTiming) =>
  deadline === null ? NO_DEADLINE : Date.now() + (deadline - serverTime);

const fromProps = (
  effectiveEndTime: number,
  currentServerTime: number,
  lateSubmit: LateSubmit,
): DeadlineTiming => ({
  deadline: effectiveEndTime || null,
  serverTime: currentServerTime,
  autoSubmit: lateSubmit === 'disallow',
});

/**
 * Keeps the adaptive lesson's deadline in step with the server while it is open.
 *
 * An instructor can extend an exam after the page loaded, for example after a power
 * outage. The deadline starts from the page props, then follows the server's pushes
 * and any timing DeadlineTimer receives when it checks the server at zero. An
 * extension shows "Your time has been extended by 30m" for ten seconds, measured
 * from the deadline this tab last showed, even when the timer itself is hidden.
 *
 * Returns the deadline on the device clock and the late policy for DeadlineTimer.
 */
export function useLiveDeadline({
  attemptGuid,
  effectiveEndTime,
  currentServerTime,
  lateSubmit,
  enabled,
  watch = watchDeadline,
}: LiveDeadlineOptions) {
  const [applied, setApplied] = useState<Applied>(() => {
    const initial = fromProps(effectiveEndTime, currentServerTime, lateSubmit);
    return { deadline: initial.deadline, local: toLocal(initial), lateSubmit };
  });
  const current = useRef(applied);
  const [notice, setNotice] = useState<{ text: string } | null>(null);

  const announce = useCallback((text: string | null) => {
    if (text) setNotice({ text });
  }, []);

  const apply = useCallback(
    (timing: DeadlineTiming) => {
      const next: Applied = {
        deadline: timing.deadline,
        local: toLocal(timing),
        lateSubmit: timing.autoSubmit ? 'disallow' : 'allow',
      };
      const previous = current.current;
      // A reconnect sends the deadline again. Restarting the timer for it could
      // cancel an automatic submission in flight, so only a real change applies.
      const same =
        next.deadline === previous.deadline &&
        next.lateSubmit === previous.lateSubmit &&
        Math.abs(next.local - previous.local) < 1000;
      if (same) return;

      if (enabled) {
        announce(extensionNotice(previous.deadline, next.deadline));
        rememberDeadline(attemptGuid, next.deadline);
      }
      current.current = next;
      setApplied(next);
    },
    [attemptGuid, enabled, announce],
  );

  // A reload starts from fresh props; compare with what this tab last showed.
  useEffect(() => {
    if (!enabled) return;
    announce(extensionNotice(recallDeadline(attemptGuid), current.current.deadline));
    rememberDeadline(attemptGuid, current.current.deadline);
  }, [enabled, attemptGuid, announce]);

  // The secure assessment LiveView refreshes these props when it finds a new deadline.
  const mounted = useRef(false);
  useEffect(() => {
    if (!mounted.current) {
      mounted.current = true;
      return;
    }
    apply(fromProps(effectiveEndTime, currentServerTime, lateSubmit));
  }, [effectiveEndTime, currentServerTime, lateSubmit, apply]);

  useEffect(() => {
    if (!enabled || !attemptGuid) return;
    return watch(attemptGuid, apply);
  }, [enabled, attemptGuid, watch, apply]);

  useEffect(() => {
    if (!notice) return;
    const timeout = setTimeout(() => setNotice(null), NOTICE_MS);
    return () => clearTimeout(timeout);
  }, [notice]);

  return {
    deadline: applied.local,
    lateSubmit: applied.lateSubmit,
    notice: notice?.text ?? null,
    apply,
  };
}
