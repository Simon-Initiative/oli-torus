import { expect, Page } from '@playwright/test';

type InstitutionDetails = {
  name: string;
  url: string;
  email: string;
  countryCode: string;
};

export class AdminInstitutionsPO {
  constructor(private readonly page: Page) {}

  async openDetails(name: string) {
    await this.institutionRow(name).getByRole('link', { name: 'Details', exact: true }).click();
    await expect(this.page).toHaveURL(/\/admin\/institutions\/\d+$/);
  }

  async editDetails() {
    await this.link('Edit Details').click();
  }

  async startCreation() {
    await this.institutions.getByRole('link', { name: 'New Institution', exact: true }).click();
  }

  async fillDetails({ name, url, email, countryCode }: InstitutionDetails) {
    await this.nameInput.fill(name);
    await this.urlInput.fill(url);
    await this.emailInput.fill(email);
    await this.countryCodeSelect.selectOption(countryCode);
  }

  async expectDetails({ name, url, email, countryCode }: InstitutionDetails) {
    await expect(this.nameInput).toHaveValue(name);
    await expect(this.urlInput).toHaveValue(url);
    await expect(this.emailInput).toHaveValue(email);
    await expect(this.countryCodeSelect).toHaveValue(countryCode);
  }

  async saveDetails() {
    await this.page.getByRole('button', { name: 'Save', exact: true }).click();
    await expect(this.page).toHaveURL(/\/admin\/institutions\/\d+$/);
    await expect(
      this.page.getByRole('alert').filter({ hasText: 'Institution updated' }),
    ).toBeVisible();
  }

  async returnToList() {
    await this.link('Institutions').click();
    await expect(this.institutions).toBeVisible();
  }

  async cancelCreation() {
    await this.link('Cancel').click();
    await expect(this.institutions).toBeVisible();
  }

  async expectInstitutionAbsent(name: string) {
    await expect(this.institutions.getByRole('table')).toBeVisible();
    await expect(this.institutionRow(name)).toHaveCount(0);
  }

  async openSections(name: string) {
    await this.institutionRow(name).getByRole('link', { name, exact: true }).click();
    await expect(this.page).toHaveURL(/\/sections_and_students\/sections$/);
    await expect(this.page.locator('[data-phx-main].phx-connected')).toBeAttached();
  }

  async searchSections(query: string) {
    await this.page.getByRole('textbox', { name: 'Search sections and students' }).fill(query);
  }

  async expectSections(titles: readonly string[]) {
    await expect(this.records).toHaveCount(titles.length);
    for (const title of titles) {
      await expect(this.recordRow(title)).toBeVisible();
    }
  }

  async openBase(sectionTitle: string, baseTitle: string) {
    await this.recordRow(sectionTitle).getByRole('link', { name: baseTitle, exact: true }).click();
  }

  async openStudents() {
    await this.link('Students').click();
    await expect(this.page).toHaveURL(/\/sections_and_students\/students$/);
  }

  async openStudent(name: string) {
    await this.recordRow(name).getByRole('link', { name, exact: true }).click();
    await expect(this.page).toHaveURL(/\/admin\/users\/\d+$/);
  }

  private get institutions() {
    return this.page.getByRole('tabpanel', { name: 'Institutions', exact: true });
  }

  private get records() {
    return this.page.getByRole('table').locator('tbody tr');
  }

  private get nameInput() {
    return this.page.getByLabel('Institution Name', { exact: true });
  }

  private get urlInput() {
    return this.page.getByLabel('Institution URL', { exact: true });
  }

  private get emailInput() {
    return this.page.getByLabel('Institution Email', { exact: true });
  }

  private get countryCodeSelect() {
    return this.page.locator('select[name="institution[country_code]"]');
  }

  private institutionRow(name: string) {
    return this.institutions.getByRole('row').filter({ has: this.link(name) });
  }

  private recordRow(name: string) {
    return this.records.filter({ has: this.link(name) });
  }

  private link(name: string) {
    return this.page.getByRole('link', { name, exact: true });
  }
}
