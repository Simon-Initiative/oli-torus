import { Waiter } from '@core/wait/Waiter';
import { expect, Locator, Page } from '@playwright/test';

type SectionDetails = {
  title: string;
  description: string;
  encouragingSubtitle: string;
};

export class SectionDetailsPO {
  private readonly form: Locator;
  private readonly title: Locator;
  private readonly description: Locator;
  private readonly encouragingSubtitle: Locator;

  constructor(private readonly page: Page) {
    this.form = page.locator('#section-edit-form');
    this.title = this.form.getByLabel('Title', { exact: true });
    this.description = this.form.getByLabel('Description', { exact: true });
    this.encouragingSubtitle = this.form.getByLabel('Encouraging Subtitle', { exact: true });
  }

  async save(details: SectionDetails) {
    await Waiter.waitForLiveView(this.page);
    await this.title.fill(details.title);
    await this.description.fill(details.description);
    await this.encouragingSubtitle.fill(details.encouragingSubtitle);
    // The first Save button belongs to Settings. Each group submits the same form.
    await this.form.getByRole('button', { name: 'Save', exact: true }).first().click();
    await expect(this.page.getByText('Section changes saved', { exact: true })).toBeVisible();
  }

  async expectDetails(details: SectionDetails) {
    await expect(this.title).toHaveValue(details.title);
    await expect(this.description).toHaveValue(details.description);
    await expect(this.encouragingSubtitle).toHaveValue(details.encouragingSubtitle);
  }
}
