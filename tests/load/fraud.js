import http from 'k6/http';
import { check, sleep } from 'k6';
import { Rate, Trend } from 'k6/metrics';

const base = __ENV.FRAUD_LOAD_URL || 'http://127.0.0.1:8080';
const rate = Number(__ENV.FRAUD_LOAD_RATE || '10');
const duration = __ENV.FRAUD_LOAD_DURATION || '30s';
const run = __ENV.FRAUD_LOAD_RUN_ID || String(Date.now());
if (!/^http:\/\/(localhost|127\.0\.0\.1|transaction-api)(:[0-9]+)?$/.test(base)) {
    throw new Error('Load driver requires an explicit local demo endpoint');
}
if (!Number.isInteger(rate) || rate < 1 || rate > 100 || !/^[1-9][0-9]?[0-9]?s$/.test(duration)) {
    throw new Error('Choose a rate between 1 and 100 and a duration between 1s and 999s');
}

const decisionLatency = new Trend('decision_latency_ms', true);
const submitLatency = new Trend('submit_latency_ms', true);
const completed = new Rate('decision_completed');

export const options = {
    scenarios: {
        submissions: { executor: 'constant-arrival-rate', rate, timeUnit: '1s', duration,
            preAllocatedVUs: Math.max(10, rate * 2), maxVUs: Math.max(30, rate * 4), gracefulStop: '20s' },
    },
    summaryTrendStats: ['avg', 'med', 'p(95)', 'max'],
    thresholds: { http_req_failed: ['rate<0.01'], decision_completed: ['rate>0.99'], dropped_iterations: ['count==0'] },
};

export default function () {
    const key = `load-${run}-${__VU}-${__ITER}`;
    const input = { customerId: 'cus-demo-001', amountMinor: 1500, currency: 'USD', country: 'US',
        merchantId: 'mrc-grocery', deviceId: 'dev-known-001' };
    const accepted = http.post(`${base}/transactions`, JSON.stringify(input), {
        headers: { 'Content-Type': 'application/json', 'Idempotency-Key': key },
        tags: { name: 'POST /transactions' },
    });
    submitLatency.add(accepted.timings.duration);
    if (!check(accepted, { accepted: (response) => response.status === 202 })) {
        completed.add(false);
        return;
    }

    const { transactionId, submittedAt } = accepted.json();
    const deadline = Date.now() + 15000;
    while (Date.now() < deadline) {
        const status = http.get(`${base}/transactions/${transactionId}`, {
            tags: { name: 'GET /transactions/{id}' },
        });
        if (status.status === 200) {
            const transaction = status.json();
            if (transaction.decision) {
                decisionLatency.add(Date.parse(transaction.decision.evaluatedAt) - Date.parse(submittedAt));
                completed.add(true);
                return;
            }
        }
        sleep(0.25);
    }
    completed.add(false);
}
