import React from 'react';
import { useSelector } from 'react-redux';
import { fireEvent, render, screen } from '@testing-library/react';
import { OptionsCorrectPicker } from '../../src/apps/authoring/components/PropertyEditor/custom/OptionsCorrectPicker';
import { OptionsCustomErrorFeedbackAuthoring } from '../../src/apps/authoring/components/PropertyEditor/custom/OptionsCustomErrorFeedbackAuthoring';
import DropdownAuthor from '../../src/components/parts/janus-dropdown/DropdownAuthor';

jest.mock('react-redux', () => ({
  useSelector: jest.fn(),
  useDispatch: () => jest.fn(),
}));

jest.mock('../../src/apps/authoring/store/parts/slice', () => ({
  selectCurrentSelection: 'selectCurrentSelection',
  setCurrentPartPropertyFocus: jest.fn(),
}));

jest.mock('../../src/apps/delivery/store/features/groups/selectors/deck', () => ({
  selectCurrentActivityTree: 'selectCurrentActivityTree',
}));

const RICH = '<p>that<sup>3</sup></p>';
const PLAIN_WRAPPED = '<p>plain</p>';

const baseModel = (overrides: any = {}) => ({
  width: 200,
  height: 40,
  showLabel: false,
  label: '',
  prompt: 'Select one',
  optionLabels: ['one', 'two'],
  ...overrides,
});

const renderAuthor = (overrides: any = {}) =>
  render(
    <DropdownAuthor
      id="dd1"
      type="janus-dropdown"
      model={baseModel(overrides) as any}
      state={{} as any}
      configuremode={false}
      editMode={false}
      portal=""
      onInit={jest.fn() as any}
      onReady={jest.fn() as any}
      onSave={jest.fn() as any}
      onSubmit={jest.fn() as any}
      onClick={jest.fn()}
      onConfigure={jest.fn() as any}
      onSaveConfigure={jest.fn() as any}
      onCancelConfigure={jest.fn() as any}
      onResize={jest.fn() as any}
    />,
  );

describe('DropdownAuthor', () => {
  it('uses a native select with plain text when no option has rich formatting', () => {
    const { container } = renderAuthor({ optionLabels: [PLAIN_WRAPPED, 'two'] });
    const select = container.querySelector('select') as HTMLSelectElement;
    expect(select).toBeTruthy();
    expect(container.querySelector('.janus-dropdown-rich')).toBeNull();
    const texts = Array.from(select.options).map((o) => o.textContent);
    expect(texts).toEqual(['Select one', 'plain', 'two']);
    expect(container.innerHTML).not.toContain('&lt;p&gt;');
  });

  it('renders rich options with their formatting in a closed read-only control', () => {
    const { container } = renderAuthor({
      prompt: '<p>Pick</p>',
      optionLabels: [RICH, 'two'],
    });
    expect(container.querySelector('select')).toBeNull();
    expect(container.querySelectorAll('.janus-dropdown-rich')).toHaveLength(1);
    // closed: no listbox, and the prompt is shown without raw tags
    expect(screen.queryByRole('listbox')).toBeNull();
    const trigger = screen.getByRole('combobox');
    expect(trigger.textContent).toBe('Pick');
    expect(container.innerHTML).not.toContain('&lt;');

    fireEvent.click(trigger);
    fireEvent.keyDown(trigger, { key: 'ArrowDown' });
    fireEvent.keyDown(trigger, { key: 'Enter' });
    expect(screen.queryByRole('listbox')).toBeNull();
    expect(trigger.getAttribute('aria-expanded')).toBe('false');
  });
});

describe('OptionsCorrectPicker', () => {
  beforeEach(() => {
    (useSelector as jest.Mock).mockImplementation((selector: any) =>
      selector === 'selectCurrentSelection'
        ? 'dd1'
        : [{ content: { partsLayout: [{ id: 'dd1', custom: { optionLabels: [RICH, 'two'] } }] } }],
    );
  });

  it('shows option text without raw HTML tags', () => {
    const { container } = render(
      <OptionsCorrectPicker
        label="Correct"
        id="x"
        value={1}
        onChange={jest.fn()}
        onBlur={jest.fn()}
      />,
    );
    const texts = Array.from(container.querySelectorAll('option')).map((o) => o.textContent);
    expect(texts).toEqual(['that3', 'two']);
  });
});

describe('OptionsCustomErrorFeedbackAuthoring', () => {
  beforeEach(() => {
    (useSelector as jest.Mock).mockImplementation((selector: any) =>
      selector === 'selectCurrentSelection'
        ? 'dd1'
        : [
            {
              content: {
                partsLayout: [
                  { id: 'dd1', custom: { optionLabels: [RICH, 'two', ''], correctAnswer: 2 } },
                ],
              },
            },
          ],
    );
  });

  it('renders option labels formatted, with a fallback for empty options', () => {
    const { container } = render(
      <OptionsCustomErrorFeedbackAuthoring
        label="Feedback"
        id="x"
        value={[]}
        onChange={jest.fn()}
        onBlur={jest.fn()}
      />,
    );
    const labels = Array.from(container.querySelectorAll('label'));
    // option 2 is the correct answer and has no custom feedback box
    expect(labels).toHaveLength(2);
    expect(labels[0].querySelector('sup')?.textContent).toBe('3');
    expect(labels[0].innerHTML).not.toContain('&lt;');
    expect(labels[1].textContent).toBe('Option 3');
  });
});
