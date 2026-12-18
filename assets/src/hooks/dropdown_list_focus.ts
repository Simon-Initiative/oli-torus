import type { Hook } from 'phoenix_live_view/assets/js/types/view_hook';

type DropdownListFocusState = {
  dropdown?: HTMLElement;
  onFocusOut?: (event: FocusEvent) => void;
  onFocusIn?: (event: FocusEvent) => void;
};

// The list belongs to the dropdown that holds it, its trigger included. Focus moving to a control
// outside that dropdown closes the list; focus leaving to no element is not a move away, because
// Safari clicks a button without focusing it, and a click outside is the click-away's to handle.
// The list keeps its scroll position while hidden, so an option that takes focus scrolls into view.
export const DropdownListFocus: Hook<DropdownListFocusState> = {
  mounted() {
    const list = this.el;
    const dropdown = list.parentElement;
    if (!dropdown) return;

    this.dropdown = dropdown;

    this.onFocusOut = (event: FocusEvent) => {
      const next = event.relatedTarget as Node | null;

      if (!next || dropdown.contains(next)) return;
      if (window.getComputedStyle(list).display === 'none') return;

      this.js().hide(list);
    };

    this.onFocusIn = (event: FocusEvent) => {
      (event.target as HTMLElement).scrollIntoView({ block: 'nearest' });
    };

    dropdown.addEventListener('focusout', this.onFocusOut);
    list.addEventListener('focusin', this.onFocusIn);
  },
  destroyed() {
    if (this.dropdown && this.onFocusOut)
      this.dropdown.removeEventListener('focusout', this.onFocusOut);
    if (this.onFocusIn) this.el.removeEventListener('focusin', this.onFocusIn);
  },
};
