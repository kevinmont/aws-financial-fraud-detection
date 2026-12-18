# Transaction storage and processing

## Single-table design

Use an on-demand DynamoDB table in `us-east-1`. `PK` and `SK` are strings. Derive `owner` from SHA-256 of a length-prefixed encoding of the verified Cognito issuer and `sub`. Local mode derives the same kind of key from a fixed synthetic principal. Use lower-case UUIDv4 transaction identifiers, fixed-width 13-digit UTC epoch milliseconds in sortable keys, and UUIDs as timestamp tie-breakers. All amounts are integer USD minor units.

| Item | PK | SK | Stored fields and indexes |
| --- | --- | --- | --- |
| Transaction | `TX#<id>` | `TX` | `entityType=TX`, owner, normalized input, acceptance time, status, version, frozen `ruleVersion` and `deviceKnown`, initial decision summary, manual review audit, correlation and trace context. GSI1 always, GSI2 while status is `REVIEW`. |
| Customer profile | `CUSTOMER#<owner>#<customerId>` | `PROFILE` | `entityType=PROFILE`, versioned synthetic known device set. |
| Activity | `CUSTOMER#<owner>#<customerId>` | `ACT#<acceptedEpochMs>#<id>` | `entityType=ACTIVITY`, transaction id only. Seed rows use reserved deterministic UUIDs. |
| Idempotency | `OWNER#<owner>` | `IDEMP#<sha256(key)>` | `entityType=IDEMPOTENCY`, versioned canonical request hash, transaction id, original `submittedAt`. Keep for the demo's lifetime. |
| Decision | `TX#<id>` | `DECISION#1` | Immutable `entityType=DECISION`, stable decision and alert IDs, initial outcome, score, triggered rules, velocity threshold result, rule version, `evaluatedAt`, correlation and trace context. Sparse GSI2 for initial `REVIEW` or `REJECTED`. |

```mermaid
erDiagram
    TRANSACTION ||--|| IDEMPOTENCY : "identified by"
    TRANSACTION |o--|| ACTIVITY : "records"
    TRANSACTION ||--o| DECISION : "receives"
    CUSTOMER_PROFILE ||--o{ ACTIVITY : "scopes"
    TRANSACTION {
        string PK "TX#id"
        string SK "TX"
        string owner
        integer amountMinor
        string status
        integer version
    }
    CUSTOMER_PROFILE {
        string PK "CUSTOMER#owner#customerId"
        string SK "PROFILE"
    }
    ACTIVITY {
        string PK "CUSTOMER#owner#customerId"
        string SK "ACT#time#id"
    }
    IDEMPOTENCY {
        string PK "OWNER#owner"
        string SK "IDEMP#keyDigest"
        string requestHash
    }
    DECISION {
        string PK "TX#id"
        string SK "DECISION#1"
        string decisionId
        integer score
    }
```

### Access patterns and consistency

| Access pattern | Operation |
| --- | --- |
| Retrieve transaction | Strongly consistent `GetItem(TX#id, TX)`. Verify owner against claims or require `analysts` membership. |
| List my transactions, newest first | `Query` GSI1 with `GSI1PK=OWNER#<owner>`, `GSI1SK=TX#<acceptedEpochMs>#<id>`. Keys-only projection. |
| Read profile and recent activity | Strong `GetItem` on the customer profile and strong base table `Query` on the customer's activity range. |
| List open review queue, newest first | `Query` GSI2 with `GSI2PK=REVIEW#OPEN`, `GSI2SK=DECISION#<evaluatedEpochMs>#<id>` on open transaction rows. Keys-only projection. Hydrate and filter out closed reviews. |
| List initial review or rejection alerts | `Query` GSI2 with `GSI2PK=ALERT#REVIEW` or `ALERT#REJECTED`, `GSI2SK=DECISION#<evaluatedEpochMs>#<id>` on immutable decision rows. |
| Resolve idempotency | Strong `GetItem` using owner and key digest. |
| Record analyst review | Conditional `UpdateItem(TX#id, TX)` with status `REVIEW` and version `2`. Remove GSI2 attributes in the same write. |

GSI queries are eventually consistent. Hydrate with strongly consistent `BatchGetItem`, retry unprocessed keys with bounded backoff, and restore query order in the API. A fresh transaction or open review may appear in direct lookup before its list entry, and sparse review queue entries can briefly outlive close. A short or empty page can carry a cursor when stale review entries were filtered. Page traversal is over the live index and has no snapshot guarantee. [DynamoDB Query](https://docs.aws.amazon.com/amazondynamodb/latest/APIReference/API_Query.html) · [BatchGetItem](https://docs.aws.amazon.com/amazondynamodb/latest/APIReference/API_BatchGetItem.html)

Use the GSI query's `LastEvaluatedKey` for the next page. Bind a versioned HMAC-SHA256 cursor to caller, route, view and expiry (15 minutes), then verify it before using the enclosed key. Store the AWS cursor signing key in one Terraform-owned SSM Standard `SecureString`, supplied as an ephemeral input through the provider's write-only `value_wo` argument. The Java function reads only the exact parameter ARN and caches the decrypted key per container. Local Compose supplies a fixed synthetic test key.

The fixed GSI2 keys keep the demo queries simple and can become hot under concentrated decision traffic. A high-throughput version would bucket and shard these keys and merge ordered pages across shards. GSI1 and the customer activity partition can also get hot under unusually concentrated caller or customer traffic.

### Submission and retries

1. Authenticate, validate the body and idempotency key, and reject unknown fields and duplicate JSON object members. Hash a versioned, unambiguous serialization of the six validated fields in this order: `customerId`, decimal `amountMinor`, `currency`, `country`, `merchantId`, `deviceId`. Use a fixed width UTF-8 byte-length prefix on each value. Normalize equivalent integer representations to canonical decimal before hashing. Field order and JSON whitespace have no effect on retries.
2. Strongly read the caller's idempotency row. An equal hash returns the original accepted response and `Location`. A different hash returns `409 idempotency-conflict` even if the original is still pending. Evaluate seed fixture membership only for new submissions so future fixture changes cannot invalidate a replay.
3. Read the known-device profile. Freeze its derived `deviceKnown` and the selected `ruleVersion` in the transaction item. Write `TX`, `ACT` and `IDEMPOTENCY` together with `TransactWriteItems`. Require each primary key to be absent. `TX` starts at version 1 and status `PENDING`.
4. After a conflicting write or ambiguous timeout, strongly reread `IDEMPOTENCY` before deciding between replay, conflict, bounded retry, or a retriable `503`. Reuse the same DynamoDB `ClientRequestToken` and parameters for an ambiguous write within the server attempt. The stored idempotency row remains the authority beyond the service token's window. [DynamoDB transactions](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/transaction-apis.html)

### Scoring and concurrency

| Triggered rule code | Condition | Points |
| --- | --- | ---: |
| `AMOUNT_ABOVE_5000` | `amountMinor > 500000` | 35 |
| `HIGH_RISK_COUNTRY` | Country `ZZ`, the synthetic high-risk code | 25 |
| `RECENT_TRANSACTION_VELOCITY` | At least two earlier accepted submissions for the same customer in the preceding five minutes | 20 |
| `UNKNOWN_DEVICE` | The submitted device was absent from the seeded profile when the transaction was accepted | 15 |
| `SUSPICIOUS_MERCHANT_CATEGORY` | Merchant belongs to the `DIGITAL_ASSETS` fixture category | 15 |

`demo-v1` ships a fixed country and merchant catalog with `US`, `CA`, `ZZ`, `mrc-grocery` (`GROCERY`) and `mrc-digital-assets` (`DIGITAL_ASSETS`). The seed writes `cus-demo-001` with known device `dev-known-001` and explicit, reproducible prior activity relative to a supplied test clock. A clean review demo uses no more than one recent prior row. `600000` USD minor units, `US`, `mrc-grocery` and `dev-new-001` then yield 50 points. A fresh fixture starts isolated for each test. This score is for the demonstration.

The worker calculates velocity with a descending, strongly consistent query of the customer's activity sort keys between `ACT#<acceptedEpochMs-300000>#` and the current transaction's own activity key, inclusive as a DynamoDB predicate. It ignores the current key and stops at two earlier entries. A `Limit` of 3 is sufficient for these small bounded rows, and the worker can read another page if required to resolve the threshold. Equal millisecond timestamps are ordered by UUID, so write order within that millisecond may differ. With concurrent requests an earlier timestamped transaction could commit after the worker queries. A strongly consistent query sees committed rows and does not serialize activity by customer. Events arriving out of order use acceptance time and the same range. Store the velocity threshold result and all triggered rules with the first committed decision. A replay before commitment can see additional concurrent activity. A replay after commitment cannot revise the outcome. Strict per-customer sequencing would require a separate coordination design. [DynamoDB read consistency](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/HowItWorks.ReadConsistency.html)

```mermaid
stateDiagram-v2
    [*] --> PENDING: Submit (version 1)
    PENDING --> APPROVED: Score 0–39 (version 2)
    PENDING --> REVIEW: Score 40–69 (version 2)
    PENDING --> REJECTED: Score 70–100 (version 2)
    REVIEW --> APPROVED: Analyst APPROVE (version 3)
    REVIEW --> REJECTED: Analyst REJECT (version 3)
```

Cap the sum at 100 and emit rule codes in the order listed. The worker applies the frozen rule version, commits the status and decision summary on `TX`, and conditionally inserts `DECISION#1` within the same DynamoDB transaction. If `TX` has already advanced, acknowledge the duplicate only after a strong read confirms the matching immutable decision. A missing transaction or inconsistent decision is a processing failure. Keep support for every rule version whose pending items can still be retried.

Analyst review is a single conditional update to `TX`. The first valid update records the action, enumerated reason, hashed reviewer identity and review timestamp, then closes the queue entry. The caller sees the final status alongside the initial score and outcome. Competing submissions receive `409 review-state-conflict`. The alert record remains immutable and continues to appear in initial alert history.

## Stream events and failure boundaries

Use `NEW_IMAGE` and exactly two independent Pipes readers. Both are created with `TRIM_HORIZON` before data seeding. DynamoDB Streams retain changes for 24 hours. Stream records from one write transaction can appear separately and interleave with other writes. Each pipe acts only on its corresponding committed item and consumers read the base table by stable identifiers, with no dependence on ordering between items or on SQS delivery order. [DynamoDB Streams](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/Streams.html) · [DynamoDB transactions](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/transaction-apis.html) · [Pipes source behavior](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-pipes-dynamodb.html)

| Path | Filter | Result |
| --- | --- | --- |
| Ingest Pipe | `eventName=INSERT`, `dynamodb.NewImage.entityType.S=TX` | Serialize each `TransactionCreated` v1 envelope to one message on the standard work queue. Transaction updates, idempotency and activity writes bypass this target. |
| Alert Pipe | `eventName=INSERT`, `dynamodb.NewImage.entityType.S=DECISION`, `dynamodb.NewImage.outcome.S` is `REVIEW` or `REJECTED` | Put each `FraudAlert` v1 envelope into `detail` on the same-account, same-region default EventBridge bus. Match `source=demo.fraud-detection` and `detail-type=FraudAlert.v1` on the project-owned rule and send the event to SNS. |

The local stream adapter applies the same filters and produces the same envelopes where Pipes are substituted. `TransactionCreated` is represented below. The transaction UUID and event type construct the stable ingest ID, independent of the underlying stream record ID.

```json
{
  "schemaVersion": 1,
  "eventType": "TransactionCreated",
  "eventId": "4858aa81-4eb2-4eaa-8faa-32ca28e70f45:created:v1",
  "transactionId": "4858aa81-4eb2-4eaa-8faa-32ca28e70f45",
  "occurredAt": "2026-12-17T15:00:00.000Z",
  "correlationId": "00087b67-b0bc-4c12-b67f-d21830c82c0e",
  "traceparent": "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
}
```

`FraudAlert` uses the same common fields and sets `occurredAt` from the immutable decision's `evaluatedAt`.

```json
{
  "schemaVersion": 1,
  "eventType": "FraudAlert",
  "eventId": "4858aa81-4eb2-4eaa-8faa-32ca28e70f45:decision:1",
  "transactionId": "4858aa81-4eb2-4eaa-8faa-32ca28e70f45",
  "occurredAt": "2026-12-17T15:00:00.500Z",
  "correlationId": "00087b67-b0bc-4c12-b67f-d21830c82c0e",
  "traceparent": "00-4bf92f3577b34da6a3ce929d0e0e4736-f27d27c2e87fb592-01",
  "decisionId": "4858aa81-4eb2-4eaa-8faa-32ca28e70f45:1",
  "outcome": "REVIEW",
  "ruleVersion": "demo-v1"
}
```

Store deterministic event IDs on the source rows for input transformation. Capture W3C `traceparent` from the active ingestion span, then from the active worker span on the immutable decision. An empty `traceparent` means tracing context was unavailable and the worker starts an unlinked span. Include correlation IDs and technical timestamps. Omit customer, caller, payment, device and merchant fields from both envelopes. Consumers accept additive fields and reject unsupported major versions. [EventBridge Pipes target behavior](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-pipes-event-target.html) · [W3C Trace Context](https://www.w3.org/TR/trace-context/)

Use bounded per-pipe retries and an age below stream retention, with independent standard SQS DLQs. The work queue has a separate DLQ. Enable `ReportBatchItemFailures` on its Lambda mapping. Malformed messages and unsupported versions fail individually and arrive on the work DLQ after bounded attempts. Valid duplicates are acknowledged after the database check. Configure a separate SNS rule target DLQ and monitor all DLQ depths, work queue age, and pipe state. [Pipe retries and DLQs](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-pipes-error-troubleshooting.html) · [Lambda SQS error handling](https://docs.aws.amazon.com/lambda/latest/dg/services-sqs-errorhandling.html) · [EventBridge rule target DLQs](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-rule-dlq.html)

After correcting a failure, redrive schema-valid work-queue messages with their original IDs. Keep malformed messages quarantined until an operator can reconstruct a valid envelope from a known committed source item. For a pipe DLQ, inspect its metadata and source record where available, reread the base item, then re-form the original envelope and explicitly enqueue work or republish the alert. If stream data expires before recovery, reconcile an approved time window from known transaction IDs or bounded administrative table reads. For the EventBridge rule DLQ, republish the validated original alert detail after correcting the SNS target. A controlled replay can deliver SNS notifications more than once. The alert API reads immutable committed decisions and stays available even if notifications are duplicated or delayed.

## Java package dependencies

Arrows point from code that depends on a package to the package it uses. The local Spring Web adapter and the AWS Lambda adapter share application ports and use cases. Configuration wires both adapters to the same core, the system clock, UUID generation and the appropriate DynamoDB client. The Lambda handler can reuse its initialized application and client across invocations without relying on a servlet container.

```mermaid
flowchart TD
    Configuration[configuration] --> Web[adapter/in/web]
    Configuration --> Lambda[adapter/in/lambda]
    Configuration --> DDB[adapter/out/dynamodb]
    Configuration --> UseCases[application/usecase]
    Web --> Input[application/port/in]
    Lambda --> Input
    UseCases --> Input
    UseCases --> Output[application/port/out]
    UseCases --> Services[domain/service]
    DDB --> Output
    DDB --> Model[domain/model]
    Input --> Model
    Output --> Model
    Services --> Model
```

Input ports expose submission, transaction lookup and list, alert list and analyst review. Output ports expose transactional persistence, risk decision reads and review, time and identifiers. Neither `domain/model` nor `domain/service` imports Spring or the AWS SDK. The Python worker owns initial scoring and implements the DynamoDB decision write contract independently of Java runtime packages.
