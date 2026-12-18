import { Injectable, inject } from '@angular/core';
import { Session } from './session';

export type Status = 'PENDING' | 'APPROVED' | 'REVIEW' | 'REJECTED';
export type AlertView = 'open-review' | 'review' | 'rejected';
export type ReviewAction = 'APPROVE' | 'REJECT';
export interface TransactionInput {
  customerId: string;
  amountMinor: number;
  currency: 'USD';
  country: string;
  merchantId: string;
  deviceId: string;
}
export interface Decision {
  decisionId: string;
  outcome: Status;
  ruleVersion: string;
  score: number;
  triggeredRules: string[];
  evaluatedAt: string;
}
export interface Review {
  action: ReviewAction;
  reasonCode: string;
  reviewedAt: string;
}
export interface Transaction {
  transactionId: string;
  submittedAt: string;
  transaction: TransactionInput;
  status: Status;
  version: number;
  decision?: Decision;
  manualReview?: Review;
}
export interface Alert {
  transactionId: string;
  decisionId: string;
  outcome: Status;
  score: number;
  evaluatedAt: string;
}
export interface Page<T> { items: T[]; nextCursor: string | null }
export interface Accepted { transactionId: string; submittedAt: string; statusUrl: string }

export class ApiError extends Error {
  constructor(readonly status: number, message: string, readonly retryAfterMs: number,
              readonly correlation: string | null) {
    super(message);
  }
}

@Injectable({ providedIn: 'root' })
export class FraudApi {
  private readonly session = inject(Session);

  submit(transaction: TransactionInput, key: string): Promise<Accepted> {
    return this.request('/transactions', transaction, { 'Idempotency-Key': key });
  }

  read(id: string, signal?: AbortSignal): Promise<Transaction> {
    return this.request(`/transactions/${encodeURIComponent(id)}`, undefined, {}, signal);
  }

  list(cursor: string | null): Promise<Page<Transaction>> {
    const query = new URLSearchParams({ limit: '20' });
    if (cursor) query.set('cursor', cursor);
    return this.request(`/transactions?${query}`);
  }

  alerts(view: AlertView, cursor: string | null): Promise<Page<Alert>> {
    const query = new URLSearchParams({ view, limit: '20' });
    if (cursor) query.set('cursor', cursor);
    return this.request(`/alerts?${query}`);
  }

  review(id: string, action: ReviewAction, reasonCode: string): Promise<Transaction> {
    return this.request(`/transactions/${encodeURIComponent(id)}/review`, { action, reasonCode });
  }

  private async request<T>(path: string, payload?: object, headers: Record<string, string> = {},
                           signal?: AbortSignal): Promise<T> {
    if (payload) headers['Content-Type'] = 'application/json';
    const token = this.session.user()?.access_token;
    if (token) headers['Authorization'] = `Bearer ${token}`;
    const response = await fetch(`${this.session.config.apiBaseUrl.replace(/\/$/, '')}${path}`, {
      method: payload ? 'POST' : 'GET', headers, body: payload ? JSON.stringify(payload) : undefined,
      redirect: 'error', cache: 'no-store', signal,
    });
    if (response.status === 401 && !this.session.local) this.session.clearExpired();
    if (!response.ok) {
      const problem = await response.json().catch(() => ({}));
      const seconds = Number(response.headers.get('Retry-After') ?? '0');
      throw new ApiError(response.status, problem.detail ?? problem.message ?? `Request failed (${response.status}).`,
        Number.isFinite(seconds) ? Math.max(0, seconds * 1000) : 0, response.headers.get('X-Correlation-Id'));
    }
    return response.json() as Promise<T>;
  }
}
