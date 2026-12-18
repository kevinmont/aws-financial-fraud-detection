# ADR 0001 · Managed event pipeline

**Status** · Proposed for architecture approval.

## Decision

Use DynamoDB Streams after atomic ingest, two filtered Pipes, SQS Standard for scoring, and EventBridge with SNS for alerts after the decision commits. Host the SPA on private S3 through CloudFront and deploy separate Java and Python Lambda packages. Run the Lambdas outside a VPC. The short-lived AWS demo uses an on-demand table, explicit concurrency and throttling controls, and a teardown window.

## Consequences

The client receives a durable transaction ID and can observe asynchronous state changes. SQS absorbs bursts and isolates retries. Conditional writes keep replays from duplicating committed decisions. Alert delivery remains at least once. Two consumers use the recommended stream readers per shard, and polling adds idle charges. The [scaling model](../architecture.md#scaling-model) and [AWS cost estimate](../aws-costs.md) quantify the initial tradeoffs.

## Alternatives considered

| Alternative | When it fits | Tradeoff for the demo |
| --- | --- | --- |
| Synchronous scoring in the request path | Simple rules, predictable latency, clients requiring an immediate disposition | The API depends on the scoring service's latency and availability, and transient scoring failures affect submission. |
| Transactional outbox with PostgreSQL and ECS workers | Rich relational reporting, longer-lived workloads, or an existing relational datastore | Provides database constraints and SQL queries. Adds continuously operated infrastructure and worker deployment and expands recovery scope. |
| Kinesis or managed Kafka with partitioned consumers | Sustained high throughput, longer replay windows, and explicit ordering by customer | Requires partition and lag planning, controls for hot keys and duplicate delivery, and a separate cost model. |

Related decisions cover [data consistency](0002-dynamodb-consistency.md) and [local parity](0003-local-parity.md).
