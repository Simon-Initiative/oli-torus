import { addLeaveWarning } from 'apps/delivery/Delivery';

const submit = (formId: string) =>
  document
    .getElementById(formId)
    ?.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));

const asksBeforeLeaving = () => {
  const event = new Event('beforeunload', { cancelable: true });
  window.dispatchEvent(event);

  return event.defaultPrevented;
};

describe('Delivery leave warning', () => {
  let removeLeaveWarning: () => void;

  beforeEach(() => {
    document.body.innerHTML = `
      <form id="gating_form"><button id="gating-preview-toggle" type="submit"></button></form>
      <form id="other_form"><button type="submit"></button></form>
    `;
    removeLeaveWarning = addLeaveWarning();
  });

  afterEach(() => removeLeaveWarning());

  it('asks before a refresh or a tab close', () => {
    expect(asksBeforeLeaving()).toBe(true);
  });

  it('does not ask when the gating preview toggle reloads the page', () => {
    submit('gating_form');

    expect(asksBeforeLeaving()).toBe(false);
  });

  it('skips only the toggle reload and keeps asking afterwards', () => {
    submit('gating_form');
    asksBeforeLeaving();

    expect(asksBeforeLeaving()).toBe(true);
  });

  it('asks when another form is submitted', () => {
    submit('other_form');

    expect(asksBeforeLeaving()).toBe(true);
  });

  it('stops asking once it is removed', () => {
    removeLeaveWarning();

    expect(asksBeforeLeaving()).toBe(false);
  });
});
