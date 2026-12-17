import { configureCaptcha } from '@core/captcha';
import { getBaseUrl } from '@core/runtimeConfig';
import { test as base } from '@fixture/my-fixture';
import { expect, type Page } from '@playwright/test';
import { CourseManagePO } from '@pom/course/CourseManagePO';
import { SectionDetailsPO } from '@pom/course/SectionDetailsPO';
import { AdminSectionsPO } from '@pom/dashboard/AdminSectionsPO';
import { InstructorDashboardPO } from '@pom/dashboard/InstructorDashboardPO';
import { CredentialAccountPO } from '@pom/home/CredentialAccountPO';
import { randomBytes } from 'node:crypto';

const password = 'changeme123456';

const test = base.extend<{
  lifecycle: { runId: string; projectTitle: string; sectionTitle: string; sectionSlug: string };
  adminPage: Page;
}>({
  lifecycle: async ({ seedScenario }, use) => {
    const runId = randomBytes(8).toString('hex');
    const { outputs } = await seedScenario('./section-lifecycle.scenario.yaml', { RUN_ID: runId });
    const sections = outputs?.sections as Record<string, string> | undefined;
    const sectionSlug = sections?.lifecycle_section ?? '';
    expect(sectionSlug, 'Seeded section slug').not.toBe('');

    await use({
      runId,
      projectTitle: `Section Lifecycle Source ${runId}`,
      sectionTitle: `Section Lifecycle Fixture ${runId}`,
      sectionSlug,
    });
  },
  adminPage: async ({ browser }, use) => {
    const baseURL = getBaseUrl();
    const context = await browser.newContext({
      baseURL,
      ignoreHTTPSErrors: true,
      viewport: { width: 1920, height: 1080 },
    });
    try {
      await configureCaptcha(context, baseURL);
      await use(await context.newPage());
    } finally {
      await context.close();
    }
  },
});

test.describe('Section lifecycle across instructor and admin views @pr', () => {
  test('instructor-created section appears in admin search', async ({
    adminPage,
    curriculumTask,
    lifecycle,
    page,
  }) => {
    const title = `Section Lifecycle Created ${lifecycle.runId}`;
    const startDate = new Date();
    const endDate = new Date(startDate.getTime() + 7 * 24 * 60 * 60 * 1000);

    await signInAsInstructor(page, lifecycle.runId);
    await curriculumTask.createNewCourseSection(
      title,
      startDate,
      endDate,
      '001',
      lifecycle.projectTitle,
    );
    await expect(page).toHaveURL((url) => /^\/sections\/[^/]+\/manage$/.test(url.pathname));
    const [, , slug] = new URL(page.url()).pathname.split('/');

    const adminSections = await openAdminSections(adminPage, lifecycle.runId);
    await adminSections.search(title);
    await adminSections.expectSectionStatus(title, slug, 'Active');
  });

  test('instructor-deleted section is listed with Deleted status in admin', async ({
    adminPage,
    lifecycle,
    page,
  }) => {
    const { sectionTitle, sectionSlug } = lifecycle;

    await signInAsInstructor(page, lifecycle.runId);
    const manage = await openInstructorManage(page, sectionTitle, sectionSlug);
    await manage.deleteSection();

    const adminSections = await openAdminSections(adminPage, lifecycle.runId);
    await test.step('Apply the admin filter Status → Deleted', async () => {
      await adminSections.filterToDeletedSections();
    });
    await adminSections.search(sectionTitle);
    await expect(adminPage).toHaveURL((url) => url.searchParams.get('filter_status') === 'deleted');
    await adminSections.expectSectionStatus(sectionTitle, sectionSlug, 'Deleted');
  });

  test('admin edits persist and appear in instructor section details', async ({
    adminPage,
    lifecycle,
    page,
  }) => {
    const { sectionTitle, sectionSlug } = lifecycle;
    const updated = {
      title: `Section Lifecycle Updated ${lifecycle.runId}`,
      description: 'Updated section description for the instructor.',
      encouragingSubtitle: 'Start with the first lesson.',
    };

    const adminSections = await openAdminSections(adminPage, lifecycle.runId);
    await adminSections.search(sectionTitle);
    await adminSections.expectSectionStatus(sectionTitle, sectionSlug, 'Active');
    await adminSections.openSection(sectionTitle);

    const adminManage = new CourseManagePO(adminPage);
    const adminDetails = new SectionDetailsPO(adminPage);
    await adminManage.openSectionDetails();
    await adminDetails.save(updated);
    await adminPage.goBack();
    await adminManage.openSectionDetails();
    await adminDetails.expectDetails(updated);

    await signInAsInstructor(page, lifecycle.runId);
    const instructorManage = await openInstructorManage(page, updated.title, sectionSlug);
    await instructorManage.openSectionDetails();
    await new SectionDetailsPO(page).expectDetails(updated);
  });
});

async function openAdminSections(page: Page, runId: string) {
  const account = new CredentialAccountPO(page, 'author');
  await account.login(`section-admin-${runId}@example.com`, password);
  await account.expectLoginSuccess();

  const sections = new AdminSectionsPO(page);
  await sections.open();
  return sections;
}

async function signInAsInstructor(page: Page, runId: string) {
  const account = new CredentialAccountPO(page, 'user');
  await account.login(`section-instructor-${runId}@example.com`, password, '/instructors/log_in');
  await account.expectLoginSuccess('/workspaces/instructor');
}

async function openInstructorManage(page: Page, title: string, slug: string) {
  await new InstructorDashboardPO(page).clickViewCourse(title);

  const manage = new CourseManagePO(page);
  await manage.enterManage();
  await expect(page).toHaveURL((url) => url.pathname === `/sections/${slug}/manage`);
  return manage;
}
