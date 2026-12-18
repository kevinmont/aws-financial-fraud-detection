# Demo script

## Local walkthrough

1. Start the demo with `make bootstrap` and `make local-up`, then open `http://127.0.0.1:4200`. The local app uses a fixed synthetic analyst identity. A fresh database keeps the demo customer below the velocity threshold.
2. Submit customer `cus-demo-001`, country `US`, grocery merchant `mrc-grocery`, amount `$6,000.00` and device `dev-new-001`. Show the asynchronous acceptance and transaction detail. Expected rules are the amount threshold and unknown device, for score 50 and status `REVIEW`.
3. Open the review queue, choose that transaction, and approve with `SYNTHETIC_ACTIVITY_CONFIRMED`. Show `APPROVED` alongside the immutable initial `REVIEW` decision. Show that the closed transaction leaves the open queue and remains in the initial alert history.
4. Run `make e2e` to demonstrate a reproducible `PENDING` observation. Its isolated Compose project holds the worker stopped until Playwright sees the persisted pending state. Then it starts the worker, observes the decision and completes analyst review.
5. Use `make failure-test` for valid duplicates, a malformed message, injected worker failure, queue exhaustion, selective replay and concurrent review. Use `make load` for a bounded local run. See [verification plan](verification-plan.md) for evidence expectations.

## AWS walkthrough after approval

Use the deployed HTTPS CloudFront entry point and sign in through the Cognito hosted UI as a synthetic transaction owner. Use the configured owner and analyst profiles. Submit the synthetic review example, observe the asynchronous status, then sign in as an analyst to resolve the case. The worker can finish before the browser's first poll. Show the matching committed alert in the capture queue and correlate the Java and worker telemetry. Run `make aws-smoke` for API evidence with the two access tokens. Keep browser sign-in and deployment evidence separate from the API smoke. See [deployment and recovery](deployment-recovery.md).

## Five-minute whiteboard

| Time | Explanation |
| --- | --- |
| 0:00–0:45 | Draw private S3 and CloudFront, Cognito code flow with PKCE, the browser, the HTTP API and Java Lambda. Explain verified caller identity and resource ownership. |
| 0:45–1:30 | Draw the three writes in the ingestion transaction. Show the client key scoped to the caller and the canonical hash that distinguishes an equivalent retry from a conflicting request. |
| 1:30–2:30 | Follow the committed insert through the Pipe, SQS and Python. Show the conditional state update and immutable decision insert, and why this survives duplicate delivery. |
| 2:30–3:15 | Draw the alert Pipe, EventBridge rule and SNS. Show append-only alert history, the sparse review index and the conditional analyst transition. |
| 3:15–4:15 | Trace a malformed message to the worker DLQ. Explain bounded retries, least-privilege IAM, correlation metadata, and how to restore and cut over to a new table. |
| 4:15–5:00 | Compare throughput and cost. Show the 10, 1,000 and 10,000 TPS scenarios, one hot index partition, and the measured local results. Mention that the scoring rules are illustrative. |

The [architecture](architecture.md#scaling-model) lists the scaling assumptions. The [pipeline ADR](adr/0001-serverless-demo.md#alternatives-considered) compares synchronous evaluation, PostgreSQL with an outbox, and a partitioned streaming service.
