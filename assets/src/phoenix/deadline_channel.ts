import { Socket } from 'phoenix';

/** A deadline as the server sends it: instants in server-clock milliseconds. */
export type DeadlineTiming = { deadline: number | null; serverTime: number; autoSubmit: boolean };

/**
 * Follows an open attempt's deadline through `OliWeb.DeadlineSocket`.
 *
 * Adaptive lessons have no LiveView process to push an instructor's change. The
 * socket authenticates with the browser session and its CSRF token, which also works
 * in secure assessment sessions. The server sends the current deadline on join, and
 * Phoenix rejoins after a dropped connection, so a reconnect also catches up.
 *
 * Returns a function that stops watching.
 */
export function watchDeadline(attemptGuid: string, onTiming: (timing: DeadlineTiming) => void) {
  const csrfToken = document.querySelector('meta[name="csrf-token"]')?.getAttribute('content');
  if (!csrfToken) return () => undefined;

  const socket = new Socket('/v1/deadline', { params: { _csrf_token: csrfToken } });
  socket.connect();
  const channel = socket.channel(`deadline:${attemptGuid}`);
  const stop = () => {
    channel.leave();
    socket.disconnect();
  };

  channel.on('deadline_changed', (timing: DeadlineTiming) => onTiming(timing));
  // The server ends the channel when the session or the attempt is no longer valid.
  channel.onClose(() => socket.disconnect());
  // A refused join (attempt submitted, not this student's) will not succeed on retry.
  channel.join().receive('error', stop);

  return stop;
}
