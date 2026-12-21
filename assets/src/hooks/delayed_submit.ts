const EXPIRED_SUBMIT = 'torus:expired-submit';

/** Preserves the traditional assessment's save delay when a timer expires. */
export function submitExpiredAttempt(submitButtonId: string, submitImmediately: () => void) {
  const button = document.getElementById(submitButtonId);
  if (!button) {
    console.error('Submit button not found');
    return;
  }

  if (button.dispatchEvent(new Event(EXPIRED_SUBMIT, { cancelable: true }))) {
    submitImmediately();
  }
}

export const DelayedSubmit = {
  mounted() {
    const submit = (event: Event, source: 'submitted' | 'expired') => {
      event.preventDefault();
      if (this.el.disabled) return;

      const inputs = document.querySelectorAll(
        'input[type="text"], input[type="number"], textarea, select',
      );

      // Loop through each element and disable it.  This prevents students from making any
      // edits in activities while the submission is processing.
      inputs.forEach((input: any) => {
        input.disabled = true;
      });

      // Disable the button to prevent additional clicks
      this.el.disabled = true;

      // Change the button label and show the spinner
      this.el.querySelector('.button-text').textContent = 'Submitting Answers...';
      this.el.querySelector('.spinner').classList.remove('hidden');

      // Delay the phx-click event by two full seconds
      setTimeout(() => {
        // Trigger the Phoenix event after the delay
        this.pushEvent('finalize_attempt', { source });

        // Optionally, remove the spinner and reset button state if needed
      }, 2000);
    };
    this.el.addEventListener('click', (event: Event) => submit(event, 'submitted'));
    this.el.addEventListener(EXPIRED_SUBMIT, (event: Event) => submit(event, 'expired'));
  },
};
