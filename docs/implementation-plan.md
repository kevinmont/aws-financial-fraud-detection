# Implementation plan and acceptance

Phase 0 was approved and the local demo was implemented and verified. The AWS account, repository and protected environment details are needed at the deployment gate. Paid bootstrap, apply and smoke require explicit approval. Restore, destructive operations and any bounded AWS load testing require their own approval.

## Work plan

The 7.5-hour estimate is focused engineering time for an interview demo. AWS readiness, approval wait time, and cloud provisioning or restore latency are external to that estimate. Backend, frontend and infrastructure can proceed in parallel once the first stage freezes the interfaces.

| Focus | Time | Evidence at exit |
| --- | ---: | --- |
| Architecture and compatibility | 0.75 h | Diagrams, access patterns, rule semantics, OpenAPI, dependency registry checks and public rate model. Pause for approval. |
| Bootstrap and fixtures | 0.75 h | Create the requested layout, pin dependencies and base images, initialize Compose dependencies, and seed IDs that are stable across the Java, Python and browser tests. Probe the exact LocalStack image for transactional writes, streams, SQS, EventBridge and SNS. |
| Backend and async pipeline | 1.5 h | Java web and Lambda adapters share the hexagonal core. Both package formats build. Python consumes committed work and conditionally persists decisions. Implement event compatibility and local fan-out. Unit and persistence tests pass. |
| Frontend and browser verification | 1.0 h | Angular supports submission, status, paginated history, alerts and review. Prove `PENDING → REVIEW → APPROVED` in Playwright using a deterministic worker pause/release. |
| Infrastructure and CI/CD | 1.5 h | Terraform roots, private hosting, Cognito JWT, IAM, observability, CI validation, approval workflows, offline validation and documented bootstrap. The infrastructure plan gate uses built artifacts and verifies account-specific settings after approval. |
| Resilience, load and evidence | 1.25 h | Run failure injection, redrive and local k6 at the default 10 requests/s. Collect test results and measured API and decision latency. Add the demo script, 20 interview Q&As and five-minute whiteboard walkthrough. Pause before paid AWS activity. |
| AWS smoke and cleanup work | 0.75 h | After authorization, apply, capture bounded sign-in-to-decision evidence and trace evidence, verify SNS publication, run the approved restore drill and confirm approved cleanup. |

The implementation creates `frontend/`, `services/transaction-api/`, `services/fraud-engine/`, `infrastructure/terraform/`, `tests/e2e/`, `tests/load/`, `scripts/`, `docs/`, `.github/workflows/`, `Makefile` and `docker-compose.yml`. Keep contract and design links in the root README.

## Command contract

| Command | Intended result |
| --- | --- |
| `make bootstrap` | Check toolchain, install from lockfiles, prepare local images and validate emulator capability. |
| `make local-up` | Start LocalStack, Java API, Python stream/worker adapters and Angular using Compose. |
| `make seed` | Load deterministic synthetic profiles and fixtures repeatably. |
| `make test` | Run Java JUnit 5/Mockito, Python pytest, and applicable integration and frontend checks. |
| `make e2e` | Run Playwright against Compose and capture its report. |
| `make load` | Run a bounded, configurable local k6 scenario starting at 10 requests/s and summarize status and decision latency. |
| `make failure-test` | Exercise duplicate delivery, worker faults, poison messages, retry exhaustion, redrive and concurrent review. |
| `make local-down` | Stop Compose services and preserve volumes unless an explicit local reset is requested. |
| `make aws-plan` | Verify caller/account, region, locked versions and artifact hashes, then produce a Terraform plan and human-readable summary. |
| `make aws-deploy` | Apply the approved plan through the protected environment and publish the versioned frontend build. |
| `make aws-smoke` | Use the real browser PKCE flow and seeded identities to verify submission, scoring, review authorization, alert publication and trace visibility. |
| `make aws-restore-test` | Restore a selected point to a temporary table and verify known data. Cleanup uses an approved recovery destroy. |
| `make aws-destroy` | Review and apply the approved destroy plan for the named demo stack, then verify cleanup. |

## Acceptance status

| Criterion | Status | Evidence or remaining verification |
| --- | --- | --- |
| Phase 0 design and pricing | PASS | This document set, with sources, version candidates, an API contract and model assumptions. |
| Phase 0 artifact checks | PASS | Ruby parsed the OpenAPI YAML and resolved 112 local references across six operations. Both versioned event examples parsed as JSON. Markdown links and fenced diagram blocks passed structural checks. The itemized usage estimate reconciles to $0.59–$1.01. |
| Local E2E before AWS deployment | PASS | `make e2e` recorded one Chromium test passing in 3.8 seconds of test time. The test observed HTTP `202`, a persisted `PENDING` state, score 50 and `REVIEW`, an open alert, approved analyst review and a preserved initial decision. Generated logs at `.build/local-e2e.log` and report under `tests/e2e/playwright-report/`. |
| Domain, persistence and API invariants | PASS | `make test` ran 8 Java and 10 Python tests. `make bootstrap` verified conditional transactions and Streams. `make failure-test` verified equivalent replay, conflicting-key `409`, cursor pagination and conditional review. Logs at `.build/local-test.log`, `.build/local-startup.log` and `.build/local-failure.log`. |
| Local load | PASS | `make load` completed 301 accepted submissions and decisions at a configured 10 submissions/s over 30 seconds. Zero failures in 945 HTTP requests. Submission median 16.12 ms and p95 25.31 ms. Acceptance-to-decision median 184 ms and p95 324 ms. See `.build/local-load.log`. |
| Local failure and recovery tests | PASS | `make failure-test` exercised duplicate delivery, injected worker failures, a malformed message, retry exhaustion, selective DLQ recovery, and concurrent review. Logs at `.build/local-failure.log`. |
| Offline infrastructure, workflow and package checks | PASS | Four Terraform roots validated, two mocked plan tests passed, and `actionlint` passed. Java and Python Lambda ZIPs and the Angular production build were generated. |
| Hosted GitHub Actions and AWS account plan | NOT RUN | GitHub runner evidence and an account-backed Terraform plan need the target repository, account credentials and protected environments. |
| AWS demo authenticates a user | NOT RUN | Successful Cognito PKCE login using a synthetic tester plus rejected unauthenticated request and rejected non-analyst review. |
| AWS demo accepts a transaction | NOT RUN | `202` response and subsequent status read using the same transaction ID. |
| AWS demo calculates the decision asynchronously and displays it | NOT RUN | Worker outcome recorded after ingestion, matching Angular status and observed alert publication for a flagged decision. |
| AWS alarms, tracing and encrypted event delivery | NOT RUN | CloudWatch config and sampled trace evidence, successful encrypted SNS publication and rule DLQ test. |
| Backup, restoration and cleanup | NOT RUN | Selected restore timestamp, matched fixture records and indexes, measured restore elapsed time, and verified cleanup after approval. |
| Final interview material | PASS | [Demo and five-minute walkthrough](demo.md), [20 interview questions and answers](interview-questions.md), and [three alternative architectures](adr/0001-serverless-demo.md#alternatives-considered). |

The local test evidence was captured on December 17, 2026, on Apple Silicon using a 4-vCPU Colima VM with 6 GiB of RAM, the token-free LocalStack 4.14.0 image and Compose 5.8.1. Local timings include the Compose bridge and worker and are specific to this environment. Native AWS event delivery and identity, X-Ray export, the restore drill, full OpenAPI semantic validation and rendered Mermaid review are pending. No AWS account was contacted or infrastructure deployed. See the [verification plan](verification-plan.md) and [AWS costs](aws-costs.md).
