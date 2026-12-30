/**
 * Extension notice shared by the basic page countdown and the adaptive lesson timer.
 *
 * A student sees how much time an instructor added, measured from the deadline this
 * tab last applied for the attempt. The baseline lives in sessionStorage because
 * pages replace their timer on reconnect or reload, and a new timer would otherwise
 * compare against a deadline that already includes the extension.
 */

export const NOTICE_MS = 10000;

/** "none" records a removed deadline, so one that comes back is new, not an extension. */
const storageKey = (guid: string) => `torus-attempt-deadline:${guid}`;

/** The server-clock deadline this tab last applied, null if removed, undefined if unknown. */
export function recallDeadline(guid: string | undefined): number | null | undefined {
  if (!guid) return undefined;
  try {
    const value = sessionStorage.getItem(storageKey(guid));
    if (value === null) return undefined;
    return value === 'none' ? null : Number(value);
  } catch {
    return undefined;
  }
}

export function rememberDeadline(guid: string | undefined, deadline: number | null) {
  if (!guid) return;
  try {
    sessionStorage.setItem(storageKey(guid), deadline === null ? 'none' : String(deadline));
  } catch {
    // Storage can be unavailable (private mode quotas); the notice is best effort.
  }
}

/**
 * The notice for a deadline that moved from `from` to `to`, or null when it is not an
 * extension. Changes under a second are rounding, not extensions.
 */
export function extensionNotice(from: number | null | undefined, to: number | null) {
  if (from == null || to === null || to - from < 1000) return null;
  return `Your time has been extended by ${formatExtension(to - from)}`;
}

/**
 * Formats an extension in the countdown's units, leaving out a zero part:
 * "30m", "10m 37s" or "30s". Like the countdown, it never switches to hours.
 */
export function formatExtension(distance: number) {
  const minutes = Math.floor(distance / (1000 * 60));
  const seconds = Math.floor((distance % (1000 * 60)) / 1000);
  if (minutes === 0) return seconds + 's';
  if (seconds === 0) return minutes + 'm';
  return minutes + 'm ' + seconds + 's';
}
