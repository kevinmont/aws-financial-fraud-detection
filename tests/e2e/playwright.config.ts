import { defineConfig, devices } from '@playwright/test';

const baseURL = process.env.FRAUD_E2E_BASE_URL ?? 'http://127.0.0.1:4200';
if (!/^http:\/\/(127\.0\.0\.1|localhost):\d+$/.test(baseURL)) {
  throw new Error('The Compose E2E suite requires a loopback host. Use AWS smoke for a deployed URL.');
}

export default defineConfig({
  testDir: './specs',
  timeout: 65_000,
  expect: { timeout: 15_000 },
  workers: 1,
  retries: 0,
  reporter: [['list'], ['html', { open: 'never' }]],
  use: {
    ...devices['Desktop Chrome'],
    baseURL,
    trace: 'retain-on-failure',
    screenshot: 'only-on-failure',
    launchOptions: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH
      ? { executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH }
      : {},
  },
});
