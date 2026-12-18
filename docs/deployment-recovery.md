# Deployment and recovery design

## Deployment topology

```mermaid
flowchart TB
  subgraph GitHub[GitHub Actions]
    CI[Validate, build and test]
    Plan[Trusted AWS plan job]
    Apply[Protected deployment environment]
    Destroy[Protected destructive operation environment]
  end
  subgraph AWS[AWS target account]
    OIDC[GitHub OIDC federation]
    State[(Private encrypted versioned S3 state and lock)]
    subgraph Regional[us-east-1 demo stack]
      IAM[Scoped runtime roles and policies]
      Runtime[HTTP API, Lambdas, DynamoDB and Cognito]
      Events[Pipes, SQS, EventBridge and SNS]
      Bucket[(Private Angular assets)]
      Recovery[(Optional temporary PITR restore table)]
    end
    Edge[CloudFront and OAC]
  end
  CI --> Plan --> Apply
  Plan --> OIDC
  Apply --> OIDC
  Destroy --> OIDC
  OIDC --> State
  OIDC --> IAM
  Apply --> Runtime & Events & Bucket & Edge
  Apply -.-> Recovery
  Edge --> Bucket
```

Use three Terraform roots under `infrastructure/terraform/` for account bootstrap, demo stack and temporary recovery stack. An operator bootstraps with an existing limited AWS principal after approval, then migrates the bootstrap state to the protected backend. The bootstrap root manages the account-specific state bucket, GitHub roles and the OIDC provider if the account has no existing provider. Reuse a shared provider by ARN when available. Store each state at a separate key with versioning, SSE-S3, public access blocking, TLS-only requests and `use_lockfile=true`. Allow lock deletion on each root's lock object. The demo root reads its own state key and owns the application infrastructure. Add the recovery root only for the approved restore test. [Terraform S3 backend and locking](https://developer.hashicorp.com/terraform/language/backend/s3)

Prerequisites for AWS activity are the target account and region, an existing bootstrap principal, confirmed budget headroom, the GitHub owner/repository and eligible deployment environments, and synthetic tester accounts. The build renders public SPA settings from outputs and uploads versioned assets to the private bucket, then refreshes the entry point. Keep OAuth credentials and user passwords out of builds, logs and state. Publish browser assets with cache headers that distinguish immutable bundles from the entry point and runtime settings.

Create a Standard SSM `SecureString` for the cursor signing key with a Terraform ephemeral input, the provider's write-only `value_wo` and a `value_wo_version` rotation counter. Inject the parameter name and non-secret version into the Java function. Give Java `ssm:GetParameter` on that ARN and cache the decrypted key in the execution environment. Rotate through an approved configuration rollout and recycle old execution environments. Outstanding cursors may need to be restarted. The saved plan carries the version counter and the approved apply receives the ephemeral input through the protected environment. [Terraform provider parameter resource](https://github.com/hashicorp/terraform-provider-aws/blob/v6.74.0/website/docs/r/ssm_parameter.html.markdown), [Terraform write-only arguments](https://developer.hashicorp.com/terraform/language/manage-sensitive-data/write-only)

## CI/CD and access

- Pull requests run format, generated contract checks, builds, unit tests, LocalStack integration, Playwright and credential-free Terraform validation. Keep AWS plan execution restricted to trusted workflow contexts. Record commit SHA, artifacts, environment and plan summary before requesting deployment approval.
- Pin action revisions and set `id-token: write` only on AWS jobs. Match the exact OIDC audience `sts.amazonaws.com` and exact repository and environment subject `repo:OWNER/REPO:environment:ENVIRONMENT` for each privileged role. Restrict which branches can deploy at the GitHub environment level. Use separate plan, deploy and destroy privileges. Require an explicit human approval for apply, restore and any destructive plan. `workflow_dispatch` alone supplies a trigger. Use an approved operator-run workflow if required reviewers are unavailable for the repository's visibility and plan. [GitHub AWS OIDC](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws), [GitHub deployment protection rules](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments)
- Restrict Java to the table and its indexes, Python to the work queue and decision-related table operations, Pipes to the stream and their designated destinations, the rule to its SNS topic and DLQ, and CloudFront to the asset bucket via its distribution ARN. Restrict API Gateway's Lambda resource permission to the intended API and routes. Use service-managed encryption where supported. Give the SNS topic and EventBridge rule DLQ one dedicated customer-managed symmetric KMS key. Use a rule-scoped execution role for SNS and a rule-ARN-conditioned queue policy for the DLQ. Restrict the KMS grant to the required actions on that key and exercise both target paths in AWS smoke. [EventBridge target permissions](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-use-resource-based.html), [EventBridge encrypted queue compatibility](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-targets.html), [SNS KMS permissions and condition limitations](https://docs.aws.amazon.com/sns/latest/dg/sns-key-management.html)
- Run Lambdas outside a VPC. Their dependencies are AWS-managed service endpoints and there is no private network dependency. Use short default log retention and bounded request, queue and Lambda concurrency. Review destruction plans for retained logs, recovery resources and versioned state.

## CloudFormation resource mapping

| Area | Terraform resource families | CloudFormation comparison |
| --- | --- | --- |
| HTTP API and JWT | `aws_apigatewayv2_api`, `integration`, `route`, `authorizer`, `stage` | `AWS::ApiGatewayV2::Api`, `Integration`, `Route`, `Authorizer`, `Stage` |
| Lambda and SQS consumer | `aws_lambda_function`, `aws_lambda_permission`, `aws_lambda_event_source_mapping` | `AWS::Lambda::Function`, `Permission`, `EventSourceMapping` |
| DynamoDB and streams | `aws_dynamodb_table` stream specification and PITR | `AWS::DynamoDB::Table` with `StreamSpecification` and `PointInTimeRecoverySpecification` |
| Event pipeline | `aws_pipes_pipe`, `aws_sqs_queue`, `aws_sqs_queue_policy`, `aws_cloudwatch_event_rule`, `aws_cloudwatch_event_target`, `aws_sns_topic`, `aws_sns_topic_policy` | `AWS::Pipes::Pipe`, `AWS::SQS::Queue`, `QueuePolicy`, `AWS::Events::Rule` with targets and `AWS::SNS::Topic`, `TopicPolicy` |
| Cognito | `aws_cognito_user_pool`, `user_pool_client`, `user_pool_domain`, `resource_server`, `user_group` | `AWS::Cognito::UserPool`, `UserPoolClient`, `UserPoolDomain`, `UserPoolResourceServer`, `UserPoolGroup` |
| Message encryption | `aws_kms_key`, `aws_kms_alias` | `AWS::KMS::Key`, `Alias` |
| Cursor secret | `aws_ssm_parameter` using a write-only value | SSM Parameter Store via a secure bootstrap operation. CloudFormation's `AWS::SSM::Parameter` resource supports `String` and `StringList`. [CloudFormation SSM parameter](https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-resource-ssm-parameter.html) |
| Hosting and edge | `aws_s3_bucket` and policy/access/encryption resources, `aws_cloudfront_origin_access_control`, `aws_cloudfront_distribution`, `aws_cloudfront_function` | `AWS::S3::Bucket`, `BucketPolicy`, `AWS::CloudFront::OriginAccessControl`, `Distribution`, `Function` |
| IAM and monitoring | `aws_iam_role`, `aws_iam_role_policy`, `aws_iam_openid_connect_provider`, `aws_cloudwatch_log_group`, `aws_cloudwatch_metric_alarm` | `AWS::IAM::Role`, `Policy`, `OIDCProvider`, `AWS::Logs::LogGroup`, `AWS::CloudWatch::Alarm` |

The deployment plan owns the EventBridge rule on the account's default classic bus. The cost model assumes no pre-existing event consumers match this project's event source. Check existing bus rules and available quotas in the target account before apply.

## Redrive runbook

1. Use CloudWatch alarms, aggregate safe log fields, pipe state and work age to identify the failed boundary. Inspect the minimum sample needed through an approved role. Preserve stable IDs for recovery and keep payload contents out of incident logs.
2. Fix the cause before replaying. For a processing DLQ containing valid work envelopes, use a bounded SQS message move to the work queue. Quarantine invalid schema or permanently malformed messages. Replay valid mixed DLQs through a selective script that deletes the source message only after the destination accepts it.
3. For a Pipe source DLQ, decode the delivered failure record, validate the schema and rebuild the same work or alert envelope from the authoritative transaction or decision. Send it to SQS or to EventBridge as appropriate. If a stream record has expired and no DLQ copy exists, reconstruct from a known transaction ID using the committed records. If alerts failed after the bus accepted them, replay the stored event envelope to the bus after removing the cause, checking that `PutEvents` reports success for that entry.
4. Verify the committed state and one immutable decision, record retries and residual DLQ depth, and watch queue age return to baseline. Replayed notification delivery can repeat. [EventBridge Pipes error handling](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-pipes-error-troubleshooting.html), [EventBridge rule DLQs](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-rule-dlq.html)

## Backup, restore and cutover

1. Configure one-day DynamoDB point-in-time recovery and retain a small set of approved, deterministic fixture IDs covering transaction, decision, activity and idempotency records. Wait until the service's latest restorable timestamp includes the committed fixtures. Record the chosen time, IDs and expected record hashes or states. [DynamoDB point-in-time restores](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/pointintimerecovery_restores.html)
2. After separate approval for the restore activity, `make aws-restore-test` applies the recovery root using `restore_source_name` and `restore_date_time` into a unique temporary table. Wait for `ACTIVE`, verify representative base records with strong reads and verify indexes with bounded eventual queries. Record elapsed time and the realized restore point. Require explicit approval to destroy the temporary root, and confirm removal. [Terraform DynamoDB table resource](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/dynamodb_table)
3. For a real cutover, stop new submissions and reviews, drain or isolate old queues, record which newer writes need reconciliation, then restore and verify a replacement table. Apply the new table's PITR, tags, stream settings and IAM grants. Create replacement Pipes on the new stream and reconfigure both Lambda functions before reopening traffic. Re-enqueue selected restored `PENDING` transactions by durable IDs, since historical restored records do not provide a new ingestion stream. Verify decision and idempotency invariants. Retain the original temporarily for rollback, and reconcile any post-cutover writes before switching back. [DynamoDB recovery and stream replacement](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/bp-pitr-recovery-table-restore.html)

After the demo, wait for the approved application destroy to finish and verify disappearance of the distribution, Pipes, queue mappings, queues, SNS topic, alarms, logs, buckets, table and restore table, and confirm the dedicated KMS key is pending deletion. The bootstrap state bucket and shared OIDC provider are retained unless explicitly included in a separate cleanup. Monitor the budget independently of Terraform completion. See the [cost estimate](aws-costs.md) for retained-storage assumptions. [KMS key deletion](https://docs.aws.amazon.com/kms/latest/developerguide/deleting-keys.html)
