import { expect, Locator, Page } from '@playwright/test';
import { Verifier } from '@core/verify/Verifier';
import { Waiter } from '@core/wait/Waiter';

export class NewCourseSetupPO {
  private readonly stepperContent: Locator;
  private readonly searchInput: Locator;
  private readonly courseNameInput: Locator;
  private readonly sectionNumberInput: Locator;
  private readonly nextStepButton: Locator;
  private readonly startDateInput: Locator;
  private readonly endDateInput: Locator;
  private readonly createSectionButton: Locator;

  constructor(private readonly page: Page) {
    this.stepperContent = page.locator('#stepper_content');
    this.searchInput = page.getByRole('textbox', { name: 'Search course sources', exact: true });
    this.courseNameInput = page.locator('#section_title');
    this.sectionNumberInput = page.locator('#section_course_section_number');
    this.nextStepButton = page.getByRole('button', { name: 'Next step' });
    this.startDateInput = page.locator('#section_start_date');
    this.endDateInput = page.locator('#section_end_date');
    this.createSectionButton = page.getByRole('button', { name: 'Create section' });
  }

  get step1() {
    return {
      searchProject: async (name: string) => {
        await Waiter.waitForLiveView(this.page);
        await this.searchInput.fill(name);
        await expect(this.page).toHaveURL((url) => url.searchParams.get('query') === name);
      },
      clickOnCardProject: async (projectName: string) => {
        const projectCard = this.page.getByRole('button', {
          name: `Select ${projectName} to create this course section`,
          exact: true,
        });
        const templateCard = this.page.getByRole('button', {
          name: `Select Template ${projectName} to create this course section`,
          exact: true,
        });
        await projectCard.or(templateCard).click();
      },
    };
  }

  get step2() {
    return {
      fillCourseName: async (courseName: string) => await this.courseNameInput.fill(courseName),
      fillCourseSectionNumber: async (sectionNumber: string) =>
        await this.sectionNumberInput.fill(sectionNumber),
      selectSelfPaced: async () =>
        await this.page.getByText("Never, it's a self paced course", { exact: true }).click(),
      goToNextStep: async () => await this.nextStepButton.click(),
    };
  }

  get step3() {
    return {
      fillStartDate: async (dateTime: Date) =>
        await this.startDateInput.fill(dateTime.toISOString().slice(0, 16)),
      fillEndDate: async (dateTime: Date) =>
        await this.endDateInput.fill(dateTime.toISOString().slice(0, 16)),
      submitSection: async () => {
        await this.createSectionButton.click();
        await expect(
          this.page.getByRole('heading', { name: 'Section created successfully!', exact: true }),
        ).toBeVisible();
      },
    };
  }

  async verify(str: string) {
    await Verifier.expectContainText(this.stepperContent, str);
  }
}
