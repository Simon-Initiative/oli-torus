import { resetRuntimeConfig, setRuntimeConfig } from '@core/runtimeConfig';
import { test } from '@fixture/my-fixture';
import { AdminInstitutionsPO } from '@pom/dashboard/AdminInstitutionsPO';
import { ProductOverviewPO } from '@pom/product/ProductOverviewPO';
import { expect } from '@playwright/test';
import { randomUUID } from 'node:crypto';

const runId = randomUUID().slice(0, 8);
const institution = `Section Test College ${runId}`;
const originalDetails = {
  name: `Editable Test College ${runId}`,
  url: 'https://original.example.edu',
  email: `original-${runId}@example.edu`,
  countryCode: 'US',
};
// Slugs keep only the first 30 characters of a title, so the search words
// after this prefix appear only in titles, never in the generated slugs.
const slugPadding = 'Spring Semester Field Studies —';
const botany = `${slugPadding} Botany Colloquium ${runId}`;
const chemistry = `${slugPadding} Chemistry Workshop ${runId}`;
const astronomy = `${slugPadding} Astronomy Practicum ${runId}`;
const projectTitle = `${slugPadding} Life Sciences Source ${runId}`;
const templateTitle = `${slugPadding} Celestial Observation Template ${runId}`;
const studentEmail = `sofia-patel-${runId}@example.edu`;
const password = 'changeme123456';

test.describe('MER-6160 Manage Institutions', { tag: '@pr' }, () => {
  let institutions: AdminInstitutionsPO;
  let projectSlug: string;
  let templateSlug: string;

  test.beforeAll(async ({ seedScenario }) => {
    const adminEmail = `institutions-admin-${runId}@example.edu`;
    const { outputs } = await seedScenario('./institution-management.scenario.yaml', {
      RUN_ID: runId,
      ADMIN_EMAIL: adminEmail,
      PASSWORD: password,
      INSTITUTION: institution,
      EDIT_INSTITUTION: originalDetails.name,
      EDIT_INSTITUTION_URL: originalDetails.url,
      EDIT_INSTITUTION_EMAIL: originalDetails.email,
      EDIT_INSTITUTION_COUNTRY: originalDetails.countryCode,
      BOTANY: botany,
      CHEMISTRY: chemistry,
      ASTRONOMY: astronomy,
      PROJECT: projectTitle,
      TEMPLATE: templateTitle,
      STUDENT_EMAIL: studentEmail,
    });

    projectSlug = (outputs?.projects as Record<string, string> | undefined)?.life_sciences ?? '';
    templateSlug = (outputs?.products as Record<string, string> | undefined)?.celestial ?? '';
    expect(projectSlug, 'Seeded Life Sciences project slug').toBeTruthy();
    expect(templateSlug, 'Seeded Celestial Observation template slug').toBeTruthy();

    setRuntimeConfig({
      loginData: {
        administrator: {
          type: 'administrator',
          role: 'Course Author',
          pageTitle: 'OLI Torus',
          welcomeText: 'Welcome to OLI Torus',
          welcomeTitle: 'Course Author',
          email: adminEmail,
          pass: password,
        },
      },
    });
  });

  test.afterAll(() => resetRuntimeConfig());

  test.beforeEach(async ({ page, homeTask, administrationTask }) => {
    institutions = new AdminInstitutionsPO(page);
    await homeTask.login('administrator');
    await administrationTask.openInstitutions();
  });

  test('persists changes to the institution name, URL, email, and country', async ({ page }) => {
    const updatedDetails = {
      name: `Renamed Test College ${runId}`,
      url: 'https://updated.example.edu',
      email: `updated-${runId}@example.edu`,
      countryCode: 'CA',
    };

    await institutions.openDetails(originalDetails.name);
    const detailsUrl = page.url();
    await institutions.editDetails();
    await institutions.expectDetails(originalDetails);
    await institutions.fillDetails(updatedDetails);
    await institutions.saveDetails();
    await institutions.returnToList();

    await institutions.openDetails(updatedDetails.name);
    await expect(page).toHaveURL(detailsUrl);
    await institutions.editDetails();
    await institutions.expectDetails(updatedDetails);
  });

  test('filters sections by title, base project, template, and instructor', async () => {
    const allSections = [astronomy, botany, chemistry];
    const searches = [
      { field: 'section title', query: 'Botany Colloquium', matches: [botany] },
      { field: 'base project', query: 'Life Sciences Source', matches: [botany, chemistry] },
      { field: 'template', query: 'Celestial Observation', matches: [astronomy] },
      { field: 'instructor', query: 'Robin Calder', matches: [astronomy, botany] },
    ];

    await institutions.openSections(institution);
    await institutions.expectSections(allSections);

    for (const { field, query, matches } of searches) {
      await test.step(`Search by ${field} and clear the filter`, async () => {
        await institutions.searchSections(query);
        await institutions.expectSections(matches);
        await institutions.searchSections('');
        await institutions.expectSections(allSections);
      });
    }
  });

  test('opens the correct project and template from the Sections view', async ({ page }) => {
    await institutions.openSections(institution);

    await test.step('Open the base project overview', async () => {
      await institutions.openBase(botany, projectTitle);
      await expect(page).toHaveURL(`/workspaces/course_author/${projectSlug}/overview`);
      await expect(page.getByRole('textbox', { name: 'Project Title', exact: true })).toHaveValue(
        projectTitle,
      );
    });

    await test.step('Open the template overview', async () => {
      await page.goBack();
      await institutions.openBase(astronomy, templateTitle);
      await expect(page).toHaveURL(`/authoring/products/${templateSlug}`);
      await new ProductOverviewPO(page).verifyProductTitle(templateTitle);
    });
  });

  test('opens the selected student’s details from the Students view', async ({ page }) => {
    await institutions.openSections(institution);
    await institutions.openStudents();
    await expect(page.getByRole('link', { name: 'Miller, Jonah', exact: true })).toBeVisible();
    await institutions.openStudent('Patel, Sofia');

    await expect(
      page.getByRole('heading', { name: 'Patel, Sofia', exact: true, level: 2 }),
    ).toBeVisible();
    await expect(page.getByRole('textbox', { name: 'Email', exact: true })).toHaveValue(
      studentEmail,
    );
  });

  test('cancels a completed new institution form without creating a record', async ({ page }) => {
    const canceledDetails = {
      name: `Canceled Test College ${runId}`,
      url: 'https://canceled.example.edu',
      email: `canceled-${runId}@example.edu`,
      countryCode: 'US',
    };

    await institutions.startCreation();
    await institutions.fillDetails(canceledDetails);
    await institutions.expectDetails(canceledDetails);
    await institutions.cancelCreation();
    await institutions.expectInstitutionAbsent(canceledDetails.name);

    await page.reload();
    await institutions.expectInstitutionAbsent(canceledDetails.name);
  });
});
