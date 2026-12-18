import { execSync } from 'node:child_process';
import { resolve } from 'node:path';
import { expect, test } from '@playwright/test';

test('submits, observes pending, and approves a committed fraud review', async ({ page, request }, testInfo) => {
  const workerCommand = process.env.FRAUD_E2E_START_WORKER;
  if (!workerCommand) throw new Error('Start this test through make e2e so the harness controls the stopped worker.');
  await page.goto('/');
  await page.getByLabel(/amount/i).fill('6000.00');
  await page.getByLabel(/device/i).fill('dev-new-001');

  const acceptedResponse = page.waitForResponse((response) =>
    response.request().method() === 'POST' && new URL(response.url()).pathname.endsWith('/transactions'),
  );
  await page.getByRole('button', { name: /submit/i }).click();
  const accepted = await acceptedResponse;
  expect(accepted.status()).toBe(202);
  const { transactionId } = await accepted.json();
  expect(transactionId).toMatch(/^[0-9a-f-]{36}$/);
  await expect(page.getByTestId('transaction-status')).toHaveText(/pending/i);
  const detail = `/api/transactions/${transactionId}`;
  expect((await (await request.get(detail)).json()).status).toBe('PENDING');

  execSync(workerCommand, { cwd: resolve(__dirname, '../../..'), stdio: 'inherit', timeout: 20_000 });
  await expect(page.getByTestId('transaction-status')).toHaveText(/review/i, { timeout: 29_000 });
  await expect(page.getByTestId('decision-score')).toContainText('50');
  const scored = await (await request.get(detail)).json();
  expect(scored.decision).toMatchObject({
    outcome: 'REVIEW', score: 50, ruleVersion: 'demo-v1',
    triggeredRules: ['AMOUNT_ABOVE_5000', 'UNKNOWN_DEVICE'],
  });

  await page.getByRole('link', { name: /alerts|review queue/i }).first().click();
  await expect.poll(async () => {
    const results = await (await request.get('/api/alerts?view=open-review')).json();
    return results.items.some((entry: { transactionId: string }) => entry.transactionId === transactionId);
  }).toBeTruthy();
  const rowLink = page.locator(`a[href="/transactions/${transactionId}"]`).first();
  if (!await rowLink.isVisible()) await page.reload();
  await rowLink.click();
  await expect(page.getByTestId('transaction-status')).toHaveText(/review/i);
  const reason = page.getByLabel(/reason/i);
  if (await reason.count()) await reason.selectOption('SYNTHETIC_ACTIVITY_CONFIRMED');
  await page.getByRole('button', { name: /approve/i }).click();
  await expect(page.getByTestId('transaction-status')).toHaveText(/approved/i);
  const reviewed = await (await request.get(detail)).json();
  expect(reviewed).toMatchObject({
    status: 'APPROVED', version: 3, decision: { decisionId: scored.decision.decisionId, outcome: 'REVIEW' },
    manualReview: { action: 'APPROVE', reasonCode: 'SYNTHETIC_ACTIVITY_CONFIRMED' },
  });
  await expect.poll(async () => {
    const results = await (await request.get('/api/alerts?view=open-review')).json();
    return results.items.some((entry: { transactionId: string }) => entry.transactionId === transactionId);
  }).toBeFalsy();
  await page.screenshot({ path: testInfo.outputPath('approved-review.png'), fullPage: true });

  await page.getByRole('link', { name: 'Transaction history', exact: true }).first().click();
  const historyRow = page.getByRole('row').filter({ has: page.locator(`a[href="/transactions/${transactionId}"]`) });
  await expect(historyRow).toContainText('APPROVED');
});
