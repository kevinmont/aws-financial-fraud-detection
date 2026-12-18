# Terraform roots

| Root | Ownership |
| --- | --- |
| `bootstrap` | Regional encrypted state bucket, GitHub OIDC provider when needed, exact environment trust roles and runtime permissions boundary. |
| `demo` | Approved AWS application in `us-east-1`. The state key defaults to `fraud-demo/demo.tfstate`. |
| `recovery` | Approved isolated point-in-time restore. The state key defaults to `fraud-demo/recovery.tfstate`. |
| `local` | Terraform-owned LocalStack table, queues, rule, topic and capture subscription. Compose uses disposable local state. |

Use Terraform 1.16.7 and commit the provider lock files. From the repository root, validate the Terraform files without credentials and exercise the demo plan assertions with the mocked AWS provider.

```sh
terraform fmt -check -recursive infrastructure/terraform
for root in bootstrap demo local recovery; do
  terraform -chdir="infrastructure/terraform/$root" init -backend=false -lockfile=readonly
  terraform -chdir="infrastructure/terraform/$root" validate
done
terraform -chdir=infrastructure/terraform/demo test
```

Use `make local-up` for real LocalStack state and capabilities. The Terraform test only checks resource configuration and graph behavior. Follow the [AWS operations guide](../../docs/aws-operations.md) for account setup, reviewed plans, and separately approved apply, recovery and cleanup.

## GitHub environment configuration

Configure `aws-plan`, `aws-demo` and `aws-destroy` with `FRAUD_AWS_ROLE_ARN` from the corresponding bootstrap output, the same `FRAUD_AWS_ACCOUNT_ID` and `FRAUD_TF_STATE_BUCKET`, and optional `FRAUD_NAME_PREFIX`, `FRAUD_TF_STATE_PREFIX` and `FRAUD_CURSOR_KEY_VERSION`. Add `FRAUD_CURSOR_SIGNING_KEY` as an environment secret for plan and apply. Use the same secret and numeric key version across environments, as reviewed in the deployment plan. For a recovery run, supply the restore table name and time and place the synthetic verification manifest JSON in the `aws-destroy` environment secret `FRAUD_RESTORE_FIXTURES_JSON`.

Restrict all three environments to the reviewed `main` branch. Set independent reviewers and prevent self-review on `aws-demo` and `aws-destroy`. The apply job reads those settings and verifies that the only allowed branch is `main` before configuring AWS credentials. Configure the protections before enabling access to the bootstrap roles. Branch CI runs without AWS credentials. The AWS workflow requires manual dispatch on `main` and waits for the protected environment before applying. The AWS plan role can temporarily write only the private plan files needed by the approved apply. The encrypted S3 bucket expires those objects under `plans/` starting after one day. The same-run GitHub build artifact contains only credential-free Java, Python and Angular outputs.

Role policies limit runtime activity to project resources. API Gateway, Cognito and CloudFront control-plane resources have identifiers that AWS assigns. The bootstrap job uses specific service actions for provisioning and inspection. Review the target account's controls and required reviewer configuration before authorizing the first cloud plan or apply.
