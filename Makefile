SHELL := /bin/bash
COMPOSE ?= docker compose
TERRAFORM ?= terraform
PYTHON ?= python3
NPM ?= npm
export COMPOSE TERRAFORM PYTHON NPM

.PHONY: bootstrap local-up seed test e2e load failure-test local-down package \
        aws-preflight aws-bootstrap-plan aws-bootstrap aws-plan aws-deploy aws-smoke aws-restore-test aws-destroy

bootstrap:
	./scripts/local.sh bootstrap

local-up:
	./scripts/local.sh up

seed:
	./scripts/local.sh seed

test:
	./scripts/local.sh test

e2e:
	./scripts/local.sh e2e

load:
	./scripts/local.sh load

failure-test:
	./scripts/local.sh failure-test

local-down:
	./scripts/local.sh down

package:
	cd services/transaction-api && ./mvnw -B verify
	$(PYTHON) scripts/package-worker.py
	cd frontend && $(NPM) ci && $(NPM) run build

aws-plan:
	./scripts/aws.sh plan

aws-preflight:
	./scripts/aws.sh preflight

aws-bootstrap-plan:
	./scripts/aws.sh bootstrap-plan

aws-bootstrap:
	./scripts/aws.sh bootstrap

aws-deploy:
	./scripts/aws.sh deploy

aws-smoke:
	./scripts/aws.sh smoke

aws-restore-test:
	./scripts/aws.sh restore-test

aws-destroy:
	./scripts/aws.sh destroy
