// Managed by the Ālo Labs site kit: `npx alo-site doctor` fails when this file is edited, and
// `npx alo-site upgrade <version>` rewrites it. The kit's browser checks build and serve the site
// themselves, so there is no web server to start here. ALO_SITE_CHROMIUM names a Chromium to use
// when Playwright's own is not installed.
import { defineConfig } from '@playwright/test';

export default defineConfig({
  testDir: 'e2e',
  outputDir: 'test-results',
  fullyParallel: true,
  forbidOnly: Boolean(process.env.CI),
  reporter: 'list',
  use: {
    browserName: 'chromium',
    screenshot: 'only-on-failure',
    trace: 'off',
    viewport: { width: 1440, height: 900 },
    launchOptions: process.env.ALO_SITE_CHROMIUM ? { executablePath: process.env.ALO_SITE_CHROMIUM } : {},
  },
});
