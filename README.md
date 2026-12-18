# AWS real-time fraud detection

This repository contains a synthetic financial fraud detection demo designed for `us-east-1`. It accepts a transaction, scores it asynchronously and lets an analyst resolve flagged work. The scoring rules illustrate an event-driven system and have no predictive validation.

## Run locally

Use a running Docker Engine with Compose and Buildx, Terraform 1.16.7, Node 24, Java 25, and Python 3.12. The applications run in Compose. The host Node toolchain drives Playwright, and the Java and Python toolchains build the cloud archives. The default LocalStack profile needs no account or token.

```sh
make bootstrap
make local-up
make seed
```

Open `http://127.0.0.1:4200`. The API is available at `http://127.0.0.1:8080`. Use `$6,000.00`, country `US`, grocery merchant and unknown device `dev-new-001` for a score of 50 on a fresh fixture. After a load test, use `$0.01` and country `ZZ` with the same merchant and device to keep the result in `REVIEW` even when velocity applies. The local UI signs in as a fixed synthetic analyst.

```sh
cd tests/e2e
npm ci
npx playwright install chromium
cd ../..
make test
make e2e
make failure-test
make load
make local-down
```

Playwright and failure tests create separate Compose projects and remove their test containers and volumes after each run. Run `make load` while the normal local stack is up. It starts at 10 submissions/s for 30 seconds and reports HTTP and decision latency. `FRAUD_LOAD_RATE` and `FRAUD_LOAD_DURATION` configure the run. `make local-down` stops the normal stack. Synthetic emulator records may reset on restarts, so treat the local database as disposable.

## AWS deployment

Phase 0 was approved and implementation proceeded locally. Paid AWS action requires separate approval. The [AWS operations runbook](docs/aws-operations.md) describes prerequisites, protected plans, smoke, restore and cleanup. Check [the acceptance ledger](docs/implementation-plan.md#acceptance-status) for verified results and pending AWS evidence.

| Design artifact | Contents |
| --- | --- |
| [Architecture](docs/architecture.md) | AWS topology, request and event flow, state transitions, tracing and scaling |
| [Data model](docs/data-model.md) | Single-table keys, access patterns, risk rules and Java package dependencies |
| [OpenAPI contract](docs/openapi.yaml) | Routes, identities, schemas, pagination and problem responses |
| [Event schemas](docs/events.schema.json) | Versioned transaction and alert envelopes |
| [Frontend design](docs/frontend-design.md) | CloudFront hosting, Cognito login, pending-state polling and analyst UI |
| [Dependency compatibility](docs/dependency-compatibility.md) | Version pins, upstream compatibility and build verification |
| [LocalStack compatibility](docs/localstack-compatibility.md) | Edition-dependent emulation, Compose adapters and AWS-only checks |
| [AWS cost estimate](docs/aws-costs.md) | `us-east-1` rates, bounded workload and cleanup assumptions |
| [Deployment and recovery](docs/deployment-recovery.md) | Terraform ownership, CI gates, CloudFormation mapping, redrive and restore |
| [Architecture decisions](docs/adr/0001-serverless-demo.md) | Key decisions and alternatives |
| [Implementation plan](docs/implementation-plan.md) | Workstreams, requested commands, acceptance criteria and evidence |
| [Threat model](docs/threat-model.md) | Trust boundaries, mitigations and residual risks |
| [Verification plan](docs/verification-plan.md) | Local and AWS test cases, evidence and approval requirements |
| [Demo script](docs/demo.md) | Local and AWS walkthrough with a five-minute whiteboard explanation |
| [Interview questions](docs/interview-questions.md) | Twenty senior engineering questions and answers |
