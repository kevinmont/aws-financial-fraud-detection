import { CurrencyPipe, DatePipe } from '@angular/common';
import { Component, DestroyRef, inject, signal } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { ActivatedRoute, Router, RouterLink } from '@angular/router';
import { Alert, AlertView, ApiError, FraudApi, ReviewAction, Transaction, TransactionInput } from './api';
import { Session } from './session';

const rules: Record<string, string> = {
  AMOUNT_ABOVE_5000: 'Amount above $5,000',
  HIGH_RISK_COUNTRY: 'High-risk country',
  RECENT_TRANSACTION_VELOCITY: 'Recent transaction velocity',
  UNKNOWN_DEVICE: 'Unknown device',
  SUSPICIOUS_MERCHANT_CATEGORY: 'Suspicious merchant category',
};

@Component({
  selector: 'fraud-workspace',
  imports: [FormsModule, RouterLink, CurrencyPipe, DatePipe],
  templateUrl: './workspace.html',
})
export class Workspace {
  private readonly api = inject(FraudApi);
  private readonly route = inject(ActivatedRoute);
  private readonly router = inject(Router);
  readonly session = inject(Session);
  readonly screen = this.route.snapshot.data['view'] as 'submit' | 'history' | 'detail' | 'alerts';
  readonly transactionId = this.route.snapshot.paramMap.get('id') ?? '';
  readonly error = signal('');
  readonly busy = signal(false);
  readonly detail = signal<Transaction | null>(null);
  readonly history = signal<Transaction[]>([]);
  readonly alerts = signal<Alert[]>([]);
  readonly cursor = signal<string | null>(null);
  readonly waited = signal(false);
  readonly alertView = signal<AlertView>('open-review');
  readonly rules = rules;

  customerId = 'cus-demo-001';
  amount = '6000.00';
  country = 'US';
  merchantId = 'mrc-grocery';
  deviceId = 'dev-new-001';
  reviewReason = 'SYNTHETIC_ACTIVITY_CONFIRMED';
  private submissionKey = '';
  private requestFingerprint = '';
  private aborter: AbortController | undefined;
  private timer: ReturnType<typeof setTimeout> | undefined;

  constructor() {
    inject(DestroyRef).onDestroy(() => this.stopPolling());
    if (this.screen === 'detail') this.refresh();
    if (this.screen === 'history' || this.screen === 'alerts') void this.page(null);
  }

  async submit(): Promise<void> {
    if (this.busy()) return;
    this.error.set('');
    const match = /^(\d{1,7})(?:\.(\d{1,2}))?$/.exec(this.amount.trim());
    if (!match) {
      this.error.set('Enter a USD amount with up to two decimal places.');
      return;
    }
    const minor = Number(match[1]) * 100 + Number((match[2] ?? '').padEnd(2, '0'));
    if (minor < 1 || minor > 100_000_000) {
      this.error.set('Enter an amount from $0.01 to $1,000,000.00.');
      return;
    }
    const transaction: TransactionInput = {
      customerId: this.customerId.trim(), amountMinor: minor, currency: 'USD', country: this.country,
      merchantId: this.merchantId, deviceId: this.deviceId.trim(),
    };
    const fingerprint = JSON.stringify(transaction);
    if (this.requestFingerprint !== fingerprint) {
      this.requestFingerprint = fingerprint;
      this.submissionKey = crypto.randomUUID();
    }
    this.busy.set(true);
    try {
      const result = await this.api.submit(transaction, this.submissionKey);
      await this.router.navigate(['/transactions', result.transactionId]);
    } catch (failure) {
      this.describe(failure);
    } finally {
      this.busy.set(false);
    }
  }

  async page(cursor: string | null): Promise<void> {
    if (this.busy()) return;
    this.error.set('');
    this.busy.set(true);
    try {
      if (this.screen === 'alerts') {
        const result = await this.api.alerts(this.alertView(), cursor);
        this.alerts.set(result.items);
        this.cursor.set(result.nextCursor);
      } else {
        const result = await this.api.list(cursor);
        this.history.set(result.items);
        this.cursor.set(result.nextCursor);
      }
    } catch (failure) {
      this.describe(failure);
    } finally {
      this.busy.set(false);
    }
  }

  changeView(view: AlertView): void {
    if (this.busy() || this.alertView() === view) return;
    this.alertView.set(view);
    this.alerts.set([]);
    this.cursor.set(null);
    void this.page(null);
  }

  refresh(): void {
    this.stopPolling();
    this.waited.set(false);
    this.error.set('');
    this.aborter = new AbortController();
    void this.poll(this.aborter.signal, performance.now() + 30_000, 1_000);
  }

  private async poll(signal: AbortSignal, deadline: number, interval: number): Promise<void> {
    let pause = interval;
    try {
      const transaction = await this.api.read(this.transactionId, signal);
      if (signal.aborted) return;
      this.detail.set(transaction);
      this.error.set('');
      if (transaction.status !== 'PENDING') return;
    } catch (failure) {
      if (signal.aborted) return;
      if (!(failure instanceof ApiError) || (failure.status !== 429 && failure.status !== 503)) {
        this.describe(failure);
        return;
      }
      pause = Math.max(pause, failure.retryAfterMs);
    }
    if (performance.now() + pause >= deadline) {
      this.waited.set(true);
      return;
    }
    this.timer = setTimeout(() => void this.poll(signal, deadline, Math.min(5_000, interval * 2)),
      pause + Math.round(Math.random() * 100));
  }

  private stopPolling(): void {
    clearTimeout(this.timer);
    this.aborter?.abort();
  }

  async review(action: ReviewAction): Promise<void> {
    if (this.busy() || !this.session.canReview() || this.detail()?.status !== 'REVIEW') return;
    this.busy.set(true);
    this.error.set('');
    try {
      this.detail.set(await this.api.review(this.transactionId, action, this.reviewReason));
    } catch (failure) {
      if (failure instanceof ApiError && failure.status === 409) {
        try {
          this.detail.set(await this.api.read(this.transactionId));
        } catch (refreshError) {
          this.describe(refreshError);
          return;
        }
      }
      this.describe(failure);
    } finally {
      this.busy.set(false);
    }
  }

  private describe(failure: unknown): void {
    if (failure instanceof ApiError) {
      this.error.set(failure.message + (failure.correlation ? ` Reference ${failure.correlation}.` : ''));
    } else {
      this.error.set('The server did not respond. Check the connection and retry.');
    }
  }
}
