import { Waiter } from '@core/wait/Waiter';
import { MenuDropdownCO } from '@pom/home/MenuDropdownCO';
import { expect, Page } from '@playwright/test';

export class AdminSectionsPO {
  constructor(private readonly page: Page) {}

  async open() {
    const menu = new MenuDropdownCO(this.page);
    await menu.open();
    await menu.goToAdminPanel();
    await this.page.getByRole('link', { name: 'Browse all Course Sections', exact: true }).click();
    await Waiter.waitForLiveView(this.page);
  }

  async filterToDeletedSections() {
    const panel = this.page.locator('#sections-filter-panel');
    await panel.getByRole('button', { name: 'Filter', exact: true }).click();
    await panel.locator('select[name="filters[status]"]').selectOption({ label: 'Deleted' });
    await panel.getByRole('button', { name: 'Apply', exact: true }).click();
    await expect(this.page).toHaveURL((url) => url.searchParams.get('filter_status') === 'deleted');
  }

  async search(title: string) {
    await this.page
      .getByRole('textbox', { name: 'Search course sections', exact: true })
      .fill(title);
    await expect(this.page).toHaveURL((url) => url.searchParams.get('text_search') === title);
  }

  async expectSectionStatus(title: string, slug: string, status: 'Active' | 'Deleted') {
    const row = this.table.getByRole('row').filter({
      has: this.page.getByRole('link', { name: title, exact: true }),
    });
    const link = row.getByRole('link', { name: title, exact: true });
    await expect(link).toHaveAttribute('href', `/sections/${slug}/manage`);
    await expect(row.getByText(`ID: ${slug}`, { exact: true })).toBeVisible();
    await expect(row.getByRole('cell', { name: status, exact: true })).toBeVisible();
  }

  async openSection(title: string) {
    await this.table.getByRole('link', { name: title, exact: true }).click();
  }

  private get table() {
    return this.page.locator('.sections-table');
  }
}
