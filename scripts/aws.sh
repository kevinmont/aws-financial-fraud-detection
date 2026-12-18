#!/usr/bin/env bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export AWS_REGION=us-east-1 AWS_DEFAULT_REGION=us-east-1 AWS_PAGER=""
export AWS_IGNORE_CONFIGURED_ENDPOINT_URLS=true AWS_EC2_METADATA_DISABLED=true

tf_command=${TERRAFORM:-terraform}
python_command=${PYTHON:-python3}
state_prefix=${FRAUD_TF_STATE_PREFIX:-fraud-demo}
operation=${1:-}
plan_mode=${FRAUD_PLAN_MODE:-deploy}

require_approval() {
    if [[ ${FRAUD_AWS_APPROVAL:-} != "$1" ]]; then
        echo "AWS action '$1' requires explicit operator or protected workflow approval." >&2
        exit 2
    fi
}

case "$operation" in
    preflight|bootstrap-plan|plan) ;;
    bootstrap|deploy|smoke|restore-test) require_approval "$operation" ;;
    destroy) [[ $plan_mode = restore-destroy ]] || plan_mode=destroy; require_approval "$plan_mode" ;;
    *) echo 'Use preflight, bootstrap-plan, bootstrap, plan, deploy, smoke, restore-test, or destroy.' >&2; exit 2 ;;
esac

: "${FRAUD_AWS_ACCOUNT_ID:?Set the approved AWS account ID}"
[[ "$FRAUD_AWS_ACCOUNT_ID" =~ ^[0-9]{12}$ ]] || { echo 'Invalid AWS account ID.' >&2; exit 2; }
actual_account=$(aws sts get-caller-identity --query Account --output text)
[[ "$actual_account" == "$FRAUD_AWS_ACCOUNT_ID" ]] || { echo 'AWS account does not match the approved target.' >&2; exit 2; }
export TF_VAR_aws_account_id=$FRAUD_AWS_ACCOUNT_ID
export TF_IN_AUTOMATION=1
mkdir -p .build

tf() {
    local root=$1
    shift
    "$tf_command" -chdir="infrastructure/terraform/$root" "$@"
}

initialize() {
    local root=$1
    : "${FRAUD_TF_STATE_BUCKET:?Set the approved Terraform state bucket}"
    tf "$root" init -input=false -lockfile=readonly -reconfigure \
        -backend-config="bucket=$FRAUD_TF_STATE_BUCKET" \
        -backend-config="key=$state_prefix/$root.tfstate" \
        -backend-config=region=us-east-1 -backend-config=encrypt=true \
        -backend-config=use_lockfile=true
}

initialize_bootstrap() {
    export TF_VAR_state_prefix="$state_prefix"
    if [[ -z ${TF_VAR_github_repository:-} ]]; then
        local remote
        remote=$(git remote get-url origin 2>/dev/null || true)
        case "$remote" in
            git@github.com:*) TF_VAR_github_repository=${remote#git@github.com:} ;;
            https://github.com/*) TF_VAR_github_repository=${remote#https://github.com/} ;;
            *) echo 'Set TF_VAR_github_repository=OWNER/REPO or configure a GitHub origin.' >&2; exit 2 ;;
        esac
        export TF_VAR_github_repository=${TF_VAR_github_repository%.git}
    fi

    if [[ -f infrastructure/terraform/bootstrap/backend_override.tf ]]; then
        initialize bootstrap
    else
        tf bootstrap init -input=false -lockfile=readonly
    fi
}

artifact_sha() {
    "$python_command" scripts/aws_operations.py fingerprint "$1"
}

review_plan() {
    local root=$1
    local mode=$2
    local path="$PWD/.build/aws-$mode.tfplan"
    if [[ "$mode" = deploy ]]; then
        : "${TF_VAR_cursor_signing_key:?Supply the cursor secret from the trusted environment}"
        artifact_sha .build/aws-artifacts.sha256
    fi
    if [[ "$mode" = destroy || "$mode" = restore-destroy ]]; then
        tf "$root" plan -input=false -no-color -destroy -out="$path"
    else
        tf "$root" plan -input=false -no-color -out="$path"
    fi
    shasum -a 256 "$path" > "$path.sha256"
}

apply_reviewed_plan() {
    local root=$1
    local mode=$2
    local path="$PWD/.build/aws-$mode.tfplan"
    [[ -f "$path" && -f "$path.sha256" ]] || {
        echo "Missing reviewed $mode plan. Generate and review it first." >&2; exit 2;
    }
    shasum -a 256 -c "$path.sha256"
    if [[ "$mode" = deploy ]]; then
        : "${TF_VAR_cursor_signing_key:?Supply the cursor secret from the approved environment}"
        artifact_sha .build/aws-artifacts.current.sha256
        cmp .build/aws-artifacts.sha256 .build/aws-artifacts.current.sha256 || {
            echo 'Build artifacts changed after review. Create a fresh plan.' >&2; exit 2;
        }
    fi
    if [[ "$mode" = bootstrap || "$mode" = deploy || "$mode" = restore ]]; then
        tf "$root" show -json "$path" | "$python_command" -c 'import json,sys; data=json.load(sys.stdin); deletions=[c["address"] for c in data.get("resource_changes", []) if "delete" in c["change"]["actions"]]; sys.exit("Plan contains resource deletions. Obtain destructive-operation approval for: " + ", ".join(deletions) if deletions else 0)'
    fi
    tf "$root" apply -input=false -no-color "$path"
}

restore_inputs() {
    : "${FRAUD_RESTORE_TABLE:?Set a unique temporary restore table name}"
    : "${FRAUD_RESTORE_TIME:?Set the selected backup time as a UTC timestamp}"
    export TF_VAR_source_table_name
    TF_VAR_source_table_name=$(tf demo output -raw table_name)
    export TF_VAR_restore_table_name="$FRAUD_RESTORE_TABLE"
    export TF_VAR_restore_date_time="$FRAUD_RESTORE_TIME"
}

case "$operation" in
    preflight)
        "$python_command" scripts/aws_operations.py preflight "$FRAUD_AWS_ACCOUNT_ID"
        ;;
    bootstrap-plan)
        initialize_bootstrap
        review_plan bootstrap bootstrap
        ;;
    bootstrap)
        initialize_bootstrap
        apply_reviewed_plan bootstrap bootstrap
        tf bootstrap output state_bucket
        tf bootstrap output github_role_arns
        ;;
    plan)
        case "$plan_mode" in
            deploy|destroy) initialize demo; review_plan demo "$plan_mode" ;;
            restore|restore-destroy)
                initialize demo
                restore_inputs
                initialize recovery
                review_plan recovery "$plan_mode"
                ;;
            *) echo 'Unsupported AWS plan mode.' >&2; exit 2 ;;
        esac
        ;;
    deploy)
        initialize demo
        apply_reviewed_plan demo deploy
        tf demo output -json > .build/aws-outputs.json
        "$python_command" scripts/aws_operations.py render .build/aws-outputs.json
        bucket=$(tf demo output -raw assets_bucket)
        distribution=$(tf demo output -raw cloudfront_distribution_id)
        aws s3 sync .build/aws-site "s3://$bucket/" --exclude index.html --exclude config.json \
            --cache-control 'public,max-age=31536000,immutable' --only-show-errors
        aws s3 cp .build/aws-site/config.json "s3://$bucket/config.json" \
            --cache-control 'no-store' --content-type application/json --only-show-errors
        aws s3 cp .build/aws-site/index.html "s3://$bucket/index.html" \
            --cache-control 'no-cache' --content-type 'text/html; charset=utf-8' --only-show-errors
        aws cloudfront create-invalidation --distribution-id "$distribution" --paths '/*' \
            --query Invalidation.Id --output text
        tf demo output -raw frontend_url
        printf '\n'
        ;;
    smoke)
        initialize demo
        tf demo output -json > .build/aws-outputs.json
        "$python_command" scripts/aws_operations.py smoke .build/aws-outputs.json
        ;;
    restore-test)
        : "${FRAUD_RESTORE_FIXTURES:?Set the path to the synthetic fixture verification manifest}"
        initialize demo
        restore_inputs
        initialize recovery
        restore_started=$(date +%s)
        apply_reviewed_plan recovery restore
        printf 'Recovery plan apply elapsed seconds: %s\n' "$(( $(date +%s) - restore_started ))"
        restored_table=$(tf recovery output -raw table_name)
        "$python_command" scripts/aws_operations.py restore-verify "$restored_table" "$FRAUD_RESTORE_FIXTURES"
        ;;
    destroy)
        if [[ "$plan_mode" = restore-destroy ]]; then
            initialize demo
            restore_inputs
            initialize recovery
            apply_reviewed_plan recovery restore-destroy
        else
            initialize demo
            apply_reviewed_plan demo destroy
        fi
        ;;
esac
