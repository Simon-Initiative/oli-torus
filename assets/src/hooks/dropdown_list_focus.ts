// The list belongs to the dropdown that holds it, its trigger included. Focus moving to a control
// outside that dropdown closes the list; focus leaving to no element is not a move away, because
// Safari clicks a button without focusing it, and a click outside is the click-away's to handle.
// The list keeps its scroll position while hidden, so an option that takes focus scrolls into view.
export const DropdownListFocus = {
  mounted(this: any) {
    const list = this.el as HTMLElement;
    this.dropdown = list.parentElement as HTMLElement;

    this.onFocusOut = (event: FocusEvent) => {
      const next = event.relatedTarget as Node | null;

      if (!next || this.dropdown.contains(next)) return;
      if (window.getComputedStyle(list).display === 'none') return;

      this.js().hide(list);
    };

    this.onFocusIn = (event: FocusEvent) => {
      (event.target as HTMLElement).scrollIntoView({ block: 'nearest' });
    };

    this.dropdown.addEventListener('focusout', this.onFocusOut);
    list.addEventListener('focusin', this.onFocusIn);
  },
  destroyed(this: any) {
    this.dropdown.removeEventListener('focusout', this.onFocusOut);
    this.el.removeEventListener('focusin', this.onFocusIn);
  },
};
