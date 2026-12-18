import { DropdownListFocus } from '../../src/hooks/dropdown_list_focus';

let hooks: any[] = [];

const mount = ({ open }: { open: boolean }) => {
  document.body.innerHTML = `
    <div id="dropdown">
      <button id="trigger">Status: All</button>
      <div id="list" style="display: ${open ? 'block' : 'none'}">
        <button id="first">All</button>
        <button id="second">Unused</button>
      </div>
    </div>
    <button id="outside">Clear All Filters</button>`;

  const el = document.getElementById('list') as HTMLElement;
  const js = { hide: jest.fn() };
  const hook = Object.assign(Object.create(DropdownListFocus), { el, js: () => js });
  hook.mounted();
  hooks.push(hook);

  const byId = (id: string) => document.getElementById(id) as HTMLElement;
  return { el, js, byId };
};

const moveFocus = (from: HTMLElement, to: HTMLElement | null) =>
  from.dispatchEvent(new FocusEvent('focusout', { bubbles: true, relatedTarget: to }));

describe('DropdownListFocus', () => {
  afterEach(() => {
    hooks.forEach((hook) => hook.destroyed());
    hooks = [];
  });

  test('focus moving from the list to a control outside its dropdown closes the list', () => {
    const { el, js, byId } = mount({ open: true });

    moveFocus(byId('second'), byId('outside'));

    expect(js.hide).toHaveBeenCalledWith(el);
  });

  test('focus moving from the trigger to a control outside closes the open list too', () => {
    const { el, js, byId } = mount({ open: true });

    moveFocus(byId('trigger'), byId('outside'));

    expect(js.hide).toHaveBeenCalledWith(el);
  });

  test('focus moving inside the dropdown keeps the list open, so Tab walks its options', () => {
    const { js, byId } = mount({ open: true });

    moveFocus(byId('first'), byId('second'));
    moveFocus(byId('first'), byId('trigger'));

    expect(js.hide).not.toHaveBeenCalled();
  });

  test('focus leaving to no element, as a click on an option in Safari does, keeps the list open', () => {
    const { js, byId } = mount({ open: true });

    moveFocus(byId('first'), null);

    expect(js.hide).not.toHaveBeenCalled();
  });

  test('a closed list is left alone', () => {
    const { js, byId } = mount({ open: false });

    moveFocus(byId('trigger'), byId('outside'));

    expect(js.hide).not.toHaveBeenCalled();
  });

  test('an option taking focus is scrolled into view inside the list', () => {
    const { byId } = mount({ open: true });
    const second = byId('second');
    second.scrollIntoView = jest.fn();

    second.dispatchEvent(new FocusEvent('focusin', { bubbles: true }));

    expect(second.scrollIntoView).toHaveBeenCalledWith({ block: 'nearest' });
  });
});
