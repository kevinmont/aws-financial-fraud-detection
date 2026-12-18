# AWS real-time fraud detection architecture

The demo runs in `us-east-1` and accepts synthetic USD transactions for seeded customers and merchants. Transaction acceptance and risk scoring are separate operations. The browser polls the status resource, and flagged decisions produce asynchronous SNS notifications. Terraform owns the AWS resources.

## Architecture

```mermaid
flowchart LR
  Browser[Angular in browser]
  CDN[CloudFront]
  Assets[(Private S3 bucket)]
  Cognito[Cognito Lite hosted UI]
  API[API Gateway HTTP API]
  Java[Java 25 Lambda]
  Table[(DynamoDB single table)]
  Stream[DynamoDB Streams]
  Ingest[Transaction Pipe]
  Work[SQS standard work queue]
  Python[Python 3.12 Lambda]
  Alert[Alert Pipe]
  Bus[EventBridge default classic bus and scoped rule]
  SNS[SNS standard topic]
  Metrics[CloudWatch and X-Ray]

  Browser -->|HTTPS| CDN -->|Signed OAC request| Assets
  Browser <-->|Authorization Code + PKCE| Cognito
  Browser -->|JWT access token| API -->|Payload format 2.0| Java
  Java -->|Conditional and transactional writes| Table
  Table -->|NEW_IMAGE| Stream
  Stream -->|Transaction INSERT| Ingest --> Work --> Python
  Python -->|Conditional decision commit| Table
  Stream -->|Flagged decision INSERT| Alert --> Bus --> SNS
  API -.-> Metrics
  Java -.-> Metrics
  Python -.-> Metrics
  Work -.-> Metrics
```

- Angular loads over HTTPS from CloudFront. S3 Block Public Access and the bucket policy limit reads to the named distribution using Origin Access Control. API requests go to API Gateway with an exact CloudFront origin allowlist. [CloudFront OAC setup](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/private-content-restricting-access-to-s3.html)
- Cognito uses an admin-provisioned Lite user pool, classic hosted UI, public app client and Authorization Code with S256 PKCE. The HTTP API JWT authorizer checks the issuer, app client audience and `fraud-api/access` scope on protected routes. Java checks `token_use=access`, uses the verified subject for ownership and checks `cognito:groups` for `analysts` before alert and review operations. `GET /health` is public and shallow. [HTTP API JWT authorizers](https://docs.aws.amazon.com/apigateway/latest/developerguide/http-api-jwt-authorizer.html), [Cognito token endpoint](https://docs.aws.amazon.com/cognito/latest/developerguide/token-endpoint.html), [Cognito feature plans](https://docs.aws.amazon.com/cognito/latest/developerguide/cognito-sign-in-feature-plans.html)
- The Spring Boot web adapter serves the local API. The AWS Lambda handler composes the same Java use cases and DynamoDB adapter without starting an embedded HTTP server. The Python package shares its rule engine and persistence code between the Lambda SQS handler and local polling adapter. See [Java package and storage design](data-model.md).
- The two Pipes use `TRIM_HORIZON` and filter by `eventName=INSERT` and the typed `NewImage` discriminator. The alert pipe additionally matches initial decisions of `REVIEW` or `REJECTED`. They occupy the two recommended readers per shard for a single-Region stream. Creating a new stream ARN requires replacing both Pipes. [Pipe source and starting position](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-pipes-dynamodb.html), [DynamoDB Streams reader guidance](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/ServiceQuotas.html#limits-dynamodb-streams)
- The Pipes send versioned, minimal envelopes. Transaction events identify durable work, and the worker reads authoritative transaction data from DynamoDB. The alert pipe targets the default classic bus, where the rule matches the project-specific source, detail type and schema version. An optional SQS capture subscription provides smoke evidence without contacting an external recipient. API alert history and review queue read from the table. [Pipes input transformation](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-pipes-input-transformation.html), [Pipes target support](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-pipes-event-target.html)

## Submission and review sequence

```mermaid
sequenceDiagram
  actor U as Signed-in caller
  participant A as HTTP API and Java Lambda
  participant D as DynamoDB
  participant Q as Stream Pipe and SQS
  participant W as Python worker
  participant N as Alert Pipe, EventBridge and SNS
  actor R as Analyst
  U->>A: POST /transactions with Idempotency-Key
  A->>D: Atomically write transaction, activity and idempotency
  A-->>U: 202 with transaction ID and status URL
  par Decision path
    D-->>Q: Transaction INSERT
    Q-->>W: Deliver versioned transaction event
    W->>D: Read transaction and bounded customer activity
    W->>D: Conditionally update PENDING and insert decision atomically
    opt Initial decision is REVIEW or REJECTED
      D-->>N: Committed decision INSERT
    end
  and Browser status
    loop Until final scoring result or polling deadline
      U->>A: GET /transactions/{id}
      A->>D: Strong item lookup and caller authorization
      A-->>U: Current state
    end
  end
  opt Initial decision is REVIEW
    R->>A: POST /transactions/{id}/review
    A->>D: Conditionally resolve REVIEW and record reviewer outcome
    A-->>R: Updated state or 409 if already resolved
  end
```

```mermaid
stateDiagram-v2
  [*] --> PENDING: atomic acceptance
  PENDING --> APPROVED: worker score 0–39
  PENDING --> REVIEW: worker score 40–69
  PENDING --> REJECTED: worker score 70–100
  REVIEW --> APPROVED: analyst approves
  REVIEW --> REJECTED: analyst rejects
  APPROVED --> [*]
  REJECTED --> [*]
```

The initial risk result stays immutable when an analyst updates the current transaction state. A duplicate job observes the committed decision and is acknowledged without a second write. Alert delivery can repeat, so recipients can deduplicate using the stable application event ID. After a terminal pipeline failure, a transaction can stay `PENDING` until recovery. Operator alarms and redrive cover this case. [Pipes batching and retry behavior](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-pipes-batching-concurrency.html), [Lambda and SQS error handling](https://docs.aws.amazon.com/lambda/latest/dg/services-sqs-errorhandling.html)

## Failure handling and observability

| Boundary | Initial configuration and evidence |
| --- | --- |
| Stream → Pipes | Batch size 10, no deliberate window, six-hour maximum record age and ten retry attempts. Separate source DLQs for the transaction and alert Pipes. Monitor Pipes failure metrics and inspect status changes. Verify filter, transformer and failure payload shape in AWS. |
| Work queue → worker | Standard queue, batch size 10, Python timeout 10 seconds, source visibility 65 seconds, four-day work retention and 14-day processing DLQ retention. Use `ReportBatchItemFailures`, batch failures keyed by SQS message ID, `maxReceiveCount=5`, and a bounded event source concurrency cap. |
| EventBridge → SNS | Rule retry target age one hour and ten attempts, dedicated standard SQS delivery DLQ. EventBridge handles target acceptance. Monitor per-subscription delivery separately if a subscriber is configured. |
| CloudWatch | Seven-day log retention, four function error/throttle alarms, one work queue age alarm and one depth alarm for each of four DLQs. Set initial queue age threshold to 60 seconds. Track pending-to-decision latency, failed records, duplicate handling and review conflicts with bounded metric dimensions. |

Use structured JSON logs with route templates, status, duration, correlation ID and safe outcome codes. Generate or validate bounded correlation IDs at the API. Avoid bearer tokens, headers, identity claims, transaction payloads, raw keys and raw DLQ bodies in logs. API Gateway access logs carry the request ID, which Java records alongside its application correlation ID. [HTTP API logging](https://docs.aws.amazon.com/apigateway/latest/developerguide/http-api-logging.html)

Instrument Java and Python with pinned AWS Distro for OpenTelemetry Lambda layers and export sampled spans to X-Ray with Application Signals disabled. API Gateway HTTP APIs expose access logs and CloudWatch metrics. Trace spans begin at the Java handler. Persist the service-generated W3C `traceparent` alongside correlation metadata, include both in transformed event envelopes, and extract the parent or link the context in the worker. Phase 1 checks instrumentation compatibility and local propagation. AWS smoke verifies layer initialization and trace export. [HTTP API monitoring capabilities](https://docs.aws.amazon.com/apigateway/latest/developerguide/http-api-vs-rest.html#http-api-vs-rest-monitoring), [ADOT Lambda guidance](https://aws-otel.github.io/docs/getting-started/lambda/)

## Scaling model

These are planning scenarios for accepted transactions per second. With one submit and two status reads per transaction, nominal HTTP pressure is three times the submitted TPS. With items at or below 1 KiB, the five base-table transactional writes per full case cost about ten write request units before GSI projection, reviews, conflicts and retries. Java concurrency is roughly request rate × mean service time in seconds. At a hypothetical 100 ms mean, 30, 3,000 and 30,000 requests/s would consume roughly 3, 300 and 3,000 Java executions in flight. Cold starts, spikes and worker reservations need separate headroom. [DynamoDB transaction costs](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/transactions.html), [AWS Lambda quotas](https://docs.aws.amazon.com/lambda/latest/dg/gettingstarted-limits.html)

| Rate | Expected pressure and changes to evaluate |
| --- | --- |
| 10 TPS | Exercise locally starting at 10 requests/s, measure API p50/p95, decision p95, worker lag and queue drain time. Keep the simple GSIs and use SQS to absorb brief bursts. |
| 1,000 TPS | Model ~3,000 HTTP requests/s and ~10,000 base WRU/s at steady state. A new DynamoDB table starts at 4,000 warm writes/s. Ramp gradually, verify actual Lambda and DynamoDB quotas and warm throughput, tune SQS batch and concurrency, and check skew in high-volume caller, customer, alert and review keys. Shard hot history and review indexes with bounded query fan-out if measurements justify it. [DynamoDB warm throughput](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/warm-throughput-scenarios.html) |
| 10,000 TPS | Model ~30,000 HTTP requests/s and ~100,000 base WRU/s. Request quota increases or split traffic across independent capacity domains. Shard hot keys, budget extra GSI/retry demand, reduce status polling with push or coalescing, separate alert dispatch if stream readers or alert throughput contend, and validate with realistic key skew and failure injection. Strict per-customer velocity would require a deliberate serial or conditional-counter design with its own throughput tradeoff. |

The published default regional API Gateway throttle is 10,000 requests/s across APIs, Lambda concurrency is account- and Region-dependent, and DynamoDB lists 40,000 on-demand read and write request units/s per table by default. Inspect the target account after approval. These are quota and throughput calculations. Measured performance is **NOT RUN**. [API Gateway quotas](https://docs.aws.amazon.com/apigateway/latest/developerguide/limits.html), [Lambda quotas](https://docs.aws.amazon.com/lambda/latest/dg/gettingstarted-limits.html), [DynamoDB quotas](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/ServiceQuotas.html)
