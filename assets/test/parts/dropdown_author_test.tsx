import React from 'react';
import { useSelector } from 'react-redux';
import { fireEvent, render, screen } from '@testing-library/react';
import { OptionsCorrectPicker } from '../../src/apps/authoring/components/PropertyEditor/custom/OptionsCorrectPicker';
import { OptionsCustomErrorFeedbackAuthoring } from '../../src/apps/authoring/components/PropertyEditor/custom/OptionsCustomErrorFeedbackAuthoring';
import DropdownAuthor from '../../src/components/parts/janus-dropdown/DropdownAuthor';
import { DropdownRichSelect } from '../../src/components/parts/janus-dropdown/DropdownRichSelect';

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

// The canvas trigger is read-only, so it has no combobox role to query by.
const canvasTrigger = (container: HTMLElement) =>
  container.querySelector('.janus-dropdown-rich-trigger') as HTMLElement;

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
    const trigger = canvasTrigger(container);
    expect(trigger.textContent).toBe('Pick');
    expect(container.innerHTML).not.toContain('&lt;');

    fireEvent.click(trigger);
    fireEvent.keyDown(trigger, { key: 'ArrowDown' });
    fireEvent.keyDown(trigger, { key: 'Enter' });
    expect(screen.queryByRole('listbox')).toBeNull();
  });

  it('renders the read-only trigger as a plain element with no role or focus', () => {
    const { container } = renderAuthor({ optionLabels: [RICH, 'two'] });
    const trigger = canvasTrigger(container);
    expect(trigger.tagName).toBe('DIV');
    expect(screen.queryByRole('button')).toBeNull();
    expect(screen.queryByRole('combobox')).toBeNull();
    expect(container.querySelector('button, [tabindex]')).toBeNull();
    expect(trigger.tabIndex).toBe(-1);
    expect(
      trigger.getAttributeNames().filter((a) => a === 'role' || a.startsWith('aria-')),
    ).toEqual([]);
    // same id, styling hook and content as the interactive trigger
    expect(trigger.id).toBe('dd1-select');
    expect(trigger.style.display).toBe('flex');
    expect(trigger.querySelector('.janus-rich-dropdown-option-inner')?.textContent).toBe(
      'Select one',
    );
  });

  it('lets mouse events on the read-only trigger reach the canvas for drag and select', () => {
    const onMouseDown = jest.fn();
    const onClick = jest.fn();
    const { container } = render(
      <div onMouseDown={onMouseDown} onClick={onClick}>
        <DropdownRichSelect
          id="dd3"
          optionLabels={[RICH]}
          selectedIndex={1}
          disabled={false}
          readOnly
          onChange={jest.fn()}
        />
      </div>,
    );
    const trigger = canvasTrigger(container);
    expect(fireEvent.mouseDown(trigger)).toBe(true);
    expect(fireEvent.click(trigger)).toBe(true);
    expect(onMouseDown).toHaveBeenCalledTimes(1);
    expect(onClick).toHaveBeenCalledTimes(1);
  });
});

describe('DropdownAuthor closed canvas text', () => {
  it('shows the first option, formatted, when there is rich text and no prompt', () => {
    const { container } = renderAuthor({ prompt: '', optionLabels: [RICH, 'two'] });
    const trigger = canvasTrigger(container);
    expect(trigger.querySelector('sup')?.textContent).toBe('3');
    expect(trigger.textContent).toBe('that3');
    expect(container.innerHTML).not.toContain('&lt;');
    expect(screen.queryByRole('listbox')).toBeNull();
  });

  it('shows the prompt, not the first option, when a prompt is set', () => {
    const { container } = renderAuthor({ prompt: 'Select one', optionLabels: [RICH, 'two'] });
    expect(canvasTrigger(container).textContent).toBe('Select one');
  });

  it('treats an empty rich prompt as no prompt', () => {
    const { container } = renderAuthor({ prompt: '<p></p>', optionLabels: [RICH, 'two'] });
    expect(canvasTrigger(container).textContent).toBe('that3');
  });

  it('matches the native select for plain options with no prompt: first option shows', () => {
    const { container } = renderAuthor({ prompt: '', optionLabels: ['one', 'two'] });
    const select = container.querySelector('select') as HTMLSelectElement;
    // no prompt option, defaultValue -1 matches nothing, so the browser shows the first option
    expect(Array.from(select.options).map((o) => o.textContent)).toEqual(['one', 'two']);
    expect(select.selectedIndex).toBe(0);
  });
});

describe('OptionsCorrectPicker', () => {
  const mockPart = (optionLabels: string[]) =>
    (useSelector as jest.Mock).mockImplementation((selector: any) =>
      selector === 'selectCurrentSelection'
        ? 'dd1'
        : [{ content: { partsLayout: [{ id: 'dd1', custom: { optionLabels } }] } }],
    );

  it('shows rich options formatted and keeps the selection behavior', () => {
    mockPart([RICH, 'two']);
    const onChange = jest.fn();
    const onBlur = jest.fn();
    const { container } = render(
      <OptionsCorrectPicker label="Correct" id="x" value={1} onChange={onChange} onBlur={onBlur} />,
    );
    expect(container.querySelector('select')).toBeNull();

    const trigger = screen.getByRole('combobox');
    // current value (1-based) is shown formatted, without raw tags
    expect(trigger.querySelector('sup')?.textContent).toBe('3');
    expect(container.innerHTML).not.toContain('&lt;');

    fireEvent.click(trigger);
    const options = screen.getAllByRole('option');
    expect(options).toHaveLength(2);
    expect(options[0].querySelector('sup')?.textContent).toBe('3');
    fireEvent.click(options[1]);
    expect(onChange).toHaveBeenCalledWith(2);

    fireEvent.blur(trigger);
    expect(onBlur).toHaveBeenCalledWith('x', 1);
  });

  it('gives the rich picker the label as its accessible name', () => {
    mockPart([RICH, 'two']);
    render(
      <OptionsCorrectPicker
        label="Correct Answer"
        id="x"
        value={1}
        onChange={jest.fn()}
        onBlur={jest.fn()}
      />,
    );
    // named by the label, not just by the selected option text
    expect(screen.getByRole('combobox', { name: 'Correct Answer' })).toBeTruthy();
  });

  it('gives the native picker the label as its accessible name', () => {
    mockPart([PLAIN_WRAPPED, 'two']);
    render(
      <OptionsCorrectPicker
        label="Correct Answer"
        id="x"
        value={1}
        onChange={jest.fn()}
        onBlur={jest.fn()}
      />,
    );
    expect(screen.getByRole('combobox', { name: 'Correct Answer' })).toBeTruthy();
  });

  it('only reports blur when focus leaves the whole rich widget', () => {
    mockPart([RICH, 'two']);
    const onBlur = jest.fn();
    render(
      <OptionsCorrectPicker
        label="Correct Answer"
        id="x"
        value={1}
        onChange={jest.fn()}
        onBlur={onBlur}
      />,
    );
    const trigger = screen.getByRole('combobox');
    const insideWidget = screen.getByText('Correct Answer'); // the label lives inside the widget wrapper

    fireEvent.blur(trigger, { relatedTarget: insideWidget });
    expect(onBlur).not.toHaveBeenCalled();

    fireEvent.blur(trigger, { relatedTarget: document.body });
    expect(onBlur).toHaveBeenCalledTimes(1);
    expect(onBlur).toHaveBeenCalledWith('x', 1);

    fireEvent.blur(trigger, { relatedTarget: null });
    expect(onBlur).toHaveBeenCalledTimes(2);
  });

  it('anchors the open menu to a positioned wrapper right under the toggle', () => {
    mockPart([RICH, 'two']);
    render(
      <OptionsCorrectPicker
        label="Correct"
        id="x"
        value={1}
        onChange={jest.fn()}
        onBlur={jest.fn()}
      />,
    );
    const anchor = screen.getByTestId('correct-answer-rich-anchor');
    expect(anchor.style.position).toBe('relative');
    fireEvent.click(screen.getByRole('combobox'));
    // the menu is rendered inside the positioned anchor (its top: 100% is the anchor's bottom)
    expect(anchor.contains(screen.getByRole('listbox'))).toBe(true);
  });

  it('keeps the native select, with plain text, when no option is rich', () => {
    mockPart([PLAIN_WRAPPED, 'two']);
    const onChange = jest.fn();
    const { container } = render(
      <OptionsCorrectPicker
        label="Correct"
        id="x"
        value={2}
        onChange={onChange}
        onBlur={jest.fn()}
      />,
    );
    const select = container.querySelector('select') as HTMLSelectElement;
    expect(Array.from(select.options).map((o) => o.textContent)).toEqual(['plain', 'two']);
    expect(select.value).toBe('2');
    fireEvent.change(select, { target: { value: '1' } });
    expect(onChange).toHaveBeenCalledWith(1);
  });
});

describe('OptionsCustomErrorFeedbackAuthoring', () => {
  const mockLabels = (optionLabels: string[], correctAnswer: number) =>
    (useSelector as jest.Mock).mockImplementation((selector: any) =>
      selector === 'selectCurrentSelection'
        ? 'dd1'
        : [{ content: { partsLayout: [{ id: 'dd1', custom: { optionLabels, correctAnswer } }] } }],
    );

  beforeEach(() => {
    mockLabels([RICH, 'two', ''], 2);
  });

  it.each([
    '<p><br></p>',
    '<p></p>',
    '<p>   </p>',
    '<p>&nbsp;</p>',
    '<strong><br /></strong>',
    '   ',
    '<script>alert(1)</script>',
  ])('falls back to the option number for a label with no visible text: %s', (empty) => {
    mockLabels(['one', empty], 1);
    const { container } = render(
      <OptionsCustomErrorFeedbackAuthoring
        label="Feedback"
        id="x"
        value={[]}
        onChange={jest.fn()}
        onBlur={jest.fn()}
      />,
    );
    const label = container.querySelector('label') as HTMLLabelElement;
    expect(label.innerHTML).toBe('Option 2');
  });

  it.each([
    ['rich', RICH, 'that3'],
    ['fallback', '<p><br></p>', 'Option 2'],
  ])('links the %s label to its textarea', (_branch, option, name) => {
    mockLabels(['one', option], 1);
    const { container } = render(
      <OptionsCustomErrorFeedbackAuthoring
        label="Feedback"
        id="x"
        value={[]}
        onChange={jest.fn()}
        onBlur={jest.fn()}
      />,
    );
    const label = container.querySelector('label') as HTMLLabelElement;
    const textarea = container.querySelector('textarea') as HTMLTextAreaElement;
    expect(label.textContent).toBe(name);
    expect(textarea.id).toBe('x-option-1-feedback');
    expect(label.htmlFor).toBe(textarea.id);
    // accessible-name computation may add whitespace between the inline and block parts
    expect(screen.getByRole('textbox', { name: /^(that ?3|Option 2)$/ })).toBe(textarea);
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

describe('DropdownRichSelect prompt row', () => {
  const renderOpen = (onChange = jest.fn()) => {
    const utils = render(
      <DropdownRichSelect
        id="dd2"
        prompt="Select one"
        optionLabels={[RICH, 'two']}
        selectedIndex={-1}
        disabled={false}
        onChange={onChange}
      />,
    );
    fireEvent.click(screen.getByRole('combobox'));
    return { ...utils, onChange };
  };

  it('renders the prompt as a disabled row with no hover/highlight background or pointer cursor', () => {
    const { container } = renderOpen();
    const prompt = screen.getAllByRole('option')[0];
    expect(prompt.className).toContain('is-prompt');
    expect(prompt.getAttribute('aria-disabled')).toBe('true');

    const css = container.querySelector('style')?.textContent || '';
    const rule = css.slice(css.indexOf('li.is-prompt'));
    expect(rule).toContain('li.is-prompt:hover');
    expect(rule).toContain('li.is-prompt.is-active');
    expect(rule).toContain('background-color: transparent');
    expect(rule).toContain('cursor: default');
  });

  it('still just closes the menu when the prompt is clicked', () => {
    const { onChange } = renderOpen();
    fireEvent.click(screen.getAllByRole('option')[0]);
    expect(screen.queryByRole('listbox')).toBeNull();
    expect(onChange).not.toHaveBeenCalled();
  });
});

describe('DropdownRichSelect keyboard navigation with a prompt', () => {
  const setup = (selectedIndex = -1, optionLabels = [RICH, 'two', 'three']) => {
    const onChange = jest.fn();
    render(
      <DropdownRichSelect
        id="dd4"
        prompt="Select one"
        optionLabels={optionLabels}
        selectedIndex={selectedIndex}
        disabled={false}
        onChange={onChange}
      />,
    );
    const trigger = screen.getByRole('combobox');
    const press = (key: string) => fireEvent.keyDown(trigger, { key });
    const expectActive = (oneBased: number) => {
      expect(trigger.getAttribute('aria-activedescendant')).toBe(`dd4-option-${oneBased}`);
      expect(screen.getByRole('listbox').getAttribute('aria-activedescendant')).toBe(
        `dd4-option-${oneBased}`,
      );
      expect(document.querySelector('.is-prompt.is-active')).toBeNull();
    };
    return { trigger, press, expectActive, onChange };
  };

  it.each(['ArrowDown', 'ArrowUp', 'Enter', ' '])(
    'opens on the first real option with %j when nothing is selected',
    (key) => {
      const { press, expectActive } = setup();
      press(key);
      expectActive(1);
    },
  );

  it('opens on the first real option when clicked with nothing selected', () => {
    const { trigger, expectActive } = setup();
    fireEvent.click(trigger);
    expectActive(1);
  });

  it('never makes the prompt active while arrowing or using Home/End', () => {
    const { press, expectActive } = setup();
    press('Enter');
    const steps: [string, number][] = [
      ['ArrowUp', 1],
      ['ArrowUp', 1],
      ['ArrowDown', 2],
      ['ArrowDown', 3],
      ['ArrowDown', 3],
      ['Home', 1],
      ['ArrowUp', 1],
      ['End', 3],
      ['ArrowUp', 2],
      ['ArrowUp', 1],
      ['ArrowUp', 1],
    ];
    steps.forEach(([key, expected]) => {
      press(key);
      expectActive(expected);
    });
  });

  it('stays off the prompt when opening upward from the first option', () => {
    const { press, expectActive } = setup(1);
    press('ArrowUp');
    expectActive(1);
  });

  it.each(['ArrowDown', 'ArrowUp', 'Home', 'End'])(
    'has no active row after %s when the prompt is the only row',
    (key) => {
      const { trigger, press } = setup(-1, []);
      press('Enter');
      press(key);
      expect(trigger.getAttribute('aria-activedescendant')).toBeNull();
      expect(document.querySelector('.is-active')).toBeNull();
    },
  );
});

describe('DropdownRichSelect keyboard navigation without a prompt', () => {
  it('opens on option 1 with ArrowDown when nothing is selected', () => {
    render(
      <DropdownRichSelect
        id="dd5"
        optionLabels={[RICH, 'two', 'three']}
        selectedIndex={-1}
        disabled={false}
        onChange={jest.fn()}
      />,
    );
    const trigger = screen.getByRole('combobox');
    fireEvent.keyDown(trigger, { key: 'ArrowDown' });
    expect(trigger.getAttribute('aria-activedescendant')).toBe('dd5-option-1');
  });
});

describe('DropdownAuthor label', () => {
  it('renders the label as plain text for the read-only rich preview', () => {
    const { container } = renderAuthor({
      showLabel: true,
      label: 'Pick one',
      optionLabels: [RICH, 'two'],
    });
    expect(canvasTrigger(container).tagName).toBe('DIV');
    expect(container.querySelector('label, [for]')).toBeNull();
    expect(container.querySelector('.janus-dropdown-label')?.textContent).toBe('Pick one');
  });

  it('keeps the label linked to the native select', () => {
    const { container } = renderAuthor({ showLabel: true, label: 'Pick one' });
    const label = container.querySelector('label') as HTMLLabelElement;
    expect(label.textContent).toBe('Pick one');
    expect(label.control).toBe(container.querySelector('select'));
  });
});
