/**
 * Pause editing for two seconds to give pending answer saves time to finish
 * before a manual or automatic submission. If the timer missed an extension,
 * the submit callback can call restore to let the student resume editing.
 * Only restore previously enabled controls so locked answers stay locked.
 *
 * @returns A cleanup function that cancels the delay and restores the form.
 */
export function delaySubmission(button: HTMLButtonElement, submit: (restore: () => void) => void) {
  const inputs = document.querySelectorAll<HTMLInputElement>(
    'input[type="text"]:enabled, input[type="number"]:enabled, textarea:enabled, select:enabled',
  );
  // The one-at-a-time confirmation button has neither a progress label nor a spinner.
  const label = button.querySelector('.button-text');
  const spinner = button.querySelector('.spinner');
  const original = label?.textContent ?? '';
  inputs.forEach((input) => (input.disabled = true));
  button.disabled = true;
  if (label) label.textContent = 'Submitting Answers...';
  spinner?.classList.remove('hidden');

  const restore = () => {
    inputs.forEach((input) => (input.disabled = false));
    button.disabled = false;
    if (label) label.textContent = original;
    spinner?.classList.add('hidden');
  };
  const timeout = setTimeout(() => submit(restore), 2000);
  return () => {
    clearTimeout(timeout);
    restore();
  };
}

/** A click is intentional. Only timer hooks send the auto flag to LessonLive. */
export const DelayedSubmit = {
  mounted() {
    this.el.addEventListener('click', (event: Event) => {
      event.preventDefault();
      delaySubmission(this.el, () => this.pushEvent('finalize_attempt'));
    });
  },
};
