# ADR 0003 · LocalStack and explicit local adapters

**Status** · Proposed for architecture approval.

Use an isolated token-free LocalStack profile for the demo and CI, with a current authenticated opt-in profile. Read DynamoDB Streams and use emulated queue and alert services where the pinned release supports their behavior. Use Compose processes for the application entry points and a checkpointed local bridge where native Pipes coverage is unavailable.

The local browser test exercises real storage, status transitions and queue delivery. Exact cloud IAM, Cognito JWT, managed retries, CloudFront OAC and telemetry export require AWS evidence. Probe the image before selecting and reporting any fallback. See [LocalStack compatibility](../localstack-compatibility.md).
