#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
read -r -a compose_command <<< "${COMPOSE:-docker compose}"
terraform_command=${TERRAFORM:-terraform}
npm_command=${NPM:-npm}

export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-fraud-demo-local}
export FRAUD_LOCAL_PREFIX=${FRAUD_LOCAL_PREFIX:-$COMPOSE_PROJECT_NAME}
export FRAUD_LOCALSTACK_PORT=${FRAUD_LOCALSTACK_PORT:-4566}
export FRAUD_LOCAL_API_PORT=${FRAUD_LOCAL_API_PORT:-8080}
export FRAUD_FRONTEND_PORT=${FRAUD_FRONTEND_PORT:-4200}
export FRAUD_LOCAL_ALERT_DIRECT=${FRAUD_LOCAL_ALERT_DIRECT:-0}

compose() {
    "${compose_command[@]}" "$@"
}

local_terraform() {
    "$terraform_command" -chdir=infrastructure/terraform/local "$@"
}

wait_for_http() {
    local url=$1
    for ((attempt = 0; attempt < 90; attempt++)); do
        if curl --fail --silent --max-time 2 "$url" >/dev/null; then
            return
        fi
        sleep 1
    done
    echo "Local endpoint did not become ready: $url" >&2
    compose ps >&2
    return 1
}

tool_checks() {
    compose version
    "$terraform_command" version
    compose config --quiet
}

start_emulator() {
    compose up --detach --wait localstack
    wait_for_http "http://127.0.0.1:$FRAUD_LOCALSTACK_PORT/_localstack/health"
    local state_dir="$PWD/.build/local/$COMPOSE_PROJECT_NAME"
    local enable_eventbridge=true
    mkdir -p "$state_dir"
    if [[ $FRAUD_LOCAL_ALERT_DIRECT = 1 ]]; then enable_eventbridge=false; fi
    local_terraform init -input=false -lockfile=readonly
    local_terraform apply -no-color -input=false -auto-approve \
        -state="$state_dir/terraform.tfstate" \
        -var="endpoint_url=http://127.0.0.1:$FRAUD_LOCALSTACK_PORT" \
        -var="name_prefix=$FRAUD_LOCAL_PREFIX" \
        -var="enable_eventbridge_target=$enable_eventbridge"
}

python_tools() {
    compose run --rm -T --no-deps \
        -e "FRAUD_LOCAL_PREFIX=$FRAUD_LOCAL_PREFIX" \
        -e "LOCAL_ALERT_DIRECT=$FRAUD_LOCAL_ALERT_DIRECT" \
        -v "$PWD/scripts:/tools:ro" fraud-worker python "/tools/$1" "${@:2}"
}

start_app() {
    start_emulator
    compose build transaction-api fraud-worker frontend
    python_tools fixture.py seed
    compose up --detach --no-build transaction-api stream-bridge frontend
    wait_for_http "http://127.0.0.1:$FRAUD_LOCAL_API_PORT/health"
    wait_for_http "http://127.0.0.1:$FRAUD_FRONTEND_PORT/"
    if [[ ${1:-} != paused ]]; then
        compose up --detach --no-build fraud-worker
    fi
}

isolated_project() {
    local scenario=$1
    export COMPOSE_PROJECT_NAME="fraud-$scenario-$$"
    export FRAUD_LOCAL_PREFIX="$COMPOSE_PROJECT_NAME"
    export FRAUD_LOCALSTACK_PORT=${FRAUD_TEST_LOCALSTACK_PORT:-14566}
    export FRAUD_LOCAL_API_PORT=${FRAUD_TEST_API_PORT:-18080}
    export FRAUD_FRONTEND_PORT=${FRAUD_TEST_FRONTEND_PORT:-14200}
    trap 'compose down --volumes --remove-orphans' EXIT
}

case "${1:-}" in
    bootstrap)
        tool_checks
        start_emulator
        compose build fraud-worker
        python_tools fixture.py probe
        ;;
    up)
        tool_checks
        start_app
        ;;
    seed)
        python_tools fixture.py seed
        ;;
    test)
        isolated_project integration
        start_emulator
        compose build fraud-worker
        compose up --detach --no-build stream-bridge fraud-worker
        compose run --rm -T --no-deps -e FRAUD_VERIFY_PIPELINE=1 \
            -e "FRAUD_LOCAL_PREFIX=$FRAUD_LOCAL_PREFIX" fraud-worker python -m pytest -q -p no:cacheprovider
        if [[ -x services/transaction-api/mvnw ]]; then
            (cd services/transaction-api && ./mvnw -B verify)
        else
            echo 'Java Maven wrapper is missing.' >&2
            exit 1
        fi
        ;;
    e2e)
        isolated_project e2e
        start_app paused
        export FRAUD_E2E_BASE_URL="http://127.0.0.1:$FRAUD_FRONTEND_PORT"
        export FRAUD_E2E_START_WORKER="$0 start-worker"
        (cd tests/e2e && "$npm_command" ci && "$npm_command" run e2e)
        ;;
    start-worker)
        compose up --detach --no-build fraud-worker
        ;;
    load)
        wait_for_http "http://127.0.0.1:$FRAUD_LOCAL_API_PORT/health"
        if command -v "${K6:-k6}" >/dev/null; then
            FRAUD_LOAD_URL="http://127.0.0.1:$FRAUD_LOCAL_API_PORT" \
                "${K6:-k6}" run tests/load/fraud.js
        else
            docker run --rm --network "${COMPOSE_PROJECT_NAME}_default" \
                -e FRAUD_LOAD_URL=http://transaction-api:8080 \
                -e "FRAUD_LOAD_RATE=${FRAUD_LOAD_RATE:-10}" \
                -e "FRAUD_LOAD_DURATION=${FRAUD_LOAD_DURATION:-30s}" \
                -v "$PWD/tests/load:/tests:ro" grafana/k6:1.8.2@sha256:00fdcebafbc86cb0137d429529b1caa401a02e09025f02fc74866fa6e2b004d8 run /tests/fraud.js
        fi
        ;;
    failure-test)
        isolated_project failure
        export FRAUD_LOCAL_FAIL_CORRELATION=1a29d017-761f-4efd-98c8-8a764e2fa18e
        start_app
        python_tools failure_test.py exercise
        export FRAUD_LOCAL_FAIL_CORRELATION=
        compose up --detach --no-build --force-recreate fraud-worker
        python_tools failure_test.py recover
        ;;
    down)
        compose stop
        ;;
    *)
        echo 'Use bootstrap, up, seed, test, e2e, load, failure-test or down.' >&2
        exit 2
        ;;
esac
