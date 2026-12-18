import argparse
import base64
import hashlib
import html
import json
import os
from pathlib import Path
import shutil
import subprocess
import time
from urllib.parse import urlsplit
from uuid import UUID, uuid4

from http_demo import APPROVE, REVIEW_INPUT, call, poll


SITE = Path("frontend/dist/fraud-console/browser")
APP_ARTIFACTS = (Path("services/transaction-api/target/transaction-api-lambda.zip"),
                 Path(".build/fraud-engine.zip"))


def outputs(path):
    return {name: output["value"] for name, output in json.loads(Path(path).read_text()).items()}


def run_aws(*arguments):
    result = subprocess.run(["aws", *arguments, "--output", "json"], check=True, capture_output=True, text=True)
    return json.loads(result.stdout) if result.stdout.strip() else None


def preflight(account):
    checks = []
    try:
        limits = run_aws("lambda", "get-account-settings", "--query", "AccountLimit")
        unreserved = limits["UnreservedConcurrentExecutions"]
        reserve = os.environ.get("TF_VAR_use_reserved_concurrency") == "true"
        minimum = 114 if reserve else 3
        if unreserved >= minimum:
            plan = "14 reservations" if reserve else "shared concurrency and up to two queue consumers"
            print(f"PASS Lambda has {unreserved} unreserved slots for {plan}")
        else:
            checks.append(f"Lambda has {unreserved} unreserved slots. The selected deployment needs {minimum}.")
    except subprocess.CalledProcessError:
        checks.append("Could not read the regional Lambda account limit. Check lambda:GetAccountSettings.")

    bucket = os.environ.get("FRAUD_TF_STATE_BUCKET")
    if bucket:
        bucket_args = ("--bucket", bucket, "--expected-bucket-owner", account)
        try:
            location = run_aws("s3api", "head-bucket", *bucket_args)
            versioning = run_aws("s3api", "get-bucket-versioning", *bucket_args)
            if location.get("BucketRegion") == "us-east-1" and versioning.get("Status") == "Enabled":
                print("PASS State bucket belongs to the target account and is versioned in us-east-1")
            else:
                checks.append("The configured state bucket must be versioned in us-east-1.")
        except subprocess.CalledProcessError:
            checks.append("Could not inspect the configured state bucket. Check its name, ownership and read access.")
    else:
        print("State bucket is unset. Use the bootstrap plan for an account without a project backend.")

    if checks:
        raise SystemExit("\n".join(checks))


def fingerprint(destination):
    if not (SITE / "index.html").is_file():
        raise SystemExit("Build the production Angular application before creating the deployment plan")
    files = [*APP_ARTIFACTS, *(path for path in SITE.rglob("*") if path.is_file())]
    with open(destination, "w", encoding="utf-8") as output:
        for path in sorted(files):
            with path.open("rb") as handle:
                digest = hashlib.file_digest(handle, "sha256").hexdigest()
            output.write(f"{digest}  {path.as_posix()}\n")


def https_origin(url, allowed_suffix):
    parsed = urlsplit(url)
    if (parsed.scheme != "https" or not parsed.hostname or not parsed.hostname.endswith(allowed_suffix)
            or parsed.netloc != parsed.hostname or parsed.query or parsed.fragment):
        raise ValueError("Invalid HTTPS service URL in Terraform outputs")
    return f"https://{parsed.hostname}"


def render(values):
    api_origin = https_origin(values["api_url"], ".execute-api.us-east-1.amazonaws.com")
    domain = https_origin(values["cognito_domain"], ".auth.us-east-1.amazoncognito.com")
    issuer = urlsplit(values["cognito_issuer"])
    if issuer.scheme != "https" or issuer.netloc != "cognito-idp.us-east-1.amazonaws.com":
        raise ValueError("Unexpected Cognito issuer")
    destination = Path(".build/aws-site")
    source_files = [file for file in SITE.rglob("*") if file.is_file()]
    destination.mkdir(parents=True, exist_ok=True)
    for file in source_files:
        output = destination / file.relative_to(SITE)
        output.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(file, output)
    for file in destination.rglob("*"):
        if file.is_file() and file.name != "config.json" and not (SITE / file.relative_to(destination)).is_file():
            file.unlink()

    config = {"apiBaseUrl": values["api_url"], "cognitoIssuer": values["cognito_issuer"],
              "cognitoDomain": domain, "cognitoClientId": values["user_pool_client_id"]}
    (destination / "config.json").write_text(json.dumps(config) + "\n")
    policy = ("default-src 'none'; base-uri 'self'; object-src 'none'; script-src 'self'; "
              "style-src 'self'; img-src 'self' data:; font-src 'self'; form-action 'self' "
              f"{domain}; connect-src 'self' {api_origin} {domain} https://{issuer.netloc}")
    meta = f'<meta http-equiv="Content-Security-Policy" content="{html.escape(policy, quote=True)}">'
    index = destination / "index.html"
    source = index.read_text()
    if "<head>" not in source:
        raise ValueError("Angular HTML lacks the expected head element")
    index.write_text(source.replace("<head>", f"<head>{meta}", 1))
    print("Rendered signed-in frontend configuration and CSP")


def claim_identity(token, issuer):
    payload = token.split(".")[1]
    claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
    if claims.get("iss") != issuer or claims.get("token_use") != "access":
        raise ValueError("Supply a current access token from the deployed Cognito issuer")
    return str(UUID(claims["sub"]))


def seed_owner(table, issuer, subject):
    parts = [issuer.encode(), subject.encode()]
    owner = hashlib.sha256(b"".join(len(part).to_bytes(4, "big") + part for part in parts)).hexdigest()
    item = {"PK": {"S": f"CUSTOMER#{owner}#cus-demo-001"}, "SK": {"S": "PROFILE"},
            "entityType": {"S": "PROFILE"}, "knownDevices": {"SS": ["dev-known-001"]},
            "profileVersion": {"N": "1"}}
    run_aws("dynamodb", "put-item", "--table-name", table, "--item", json.dumps(item))


def smoke(values):
    api = values["api_url"]
    https_origin(api, ".execute-api.us-east-1.amazonaws.com")
    owner_token = os.environ["FRAUD_AWS_OWNER_TOKEN"]
    analyst_token = os.environ["FRAUD_AWS_ANALYST_TOKEN"]
    owner_subject = claim_identity(owner_token, values["cognito_issuer"])
    analyst_subject = claim_identity(analyst_token, values["cognito_issuer"])
    assert owner_subject != analyst_subject, "Use separate synthetic owner and analyst accounts"
    owner = {"Authorization": f"Bearer {owner_token}"}
    analyst = {"Authorization": f"Bearer {analyst_token}"}
    assert call(api, "/transactions", headers=owner)[0] == 200, "Owner token failed authorization"
    assert call(api, "/alerts", headers=analyst)[0] == 200, "Analyst token failed authorization"
    assert call(api, "/transactions")[0] in {401, 403}, "Protected endpoint did not reject anonymity"

    seed_owner(values["table_name"], values["cognito_issuer"], owner_subject)
    code, _, accepted = call(api, "/transactions", {**REVIEW_INPUT, "country": "ZZ", "amountMinor": 1},
                             {**owner, "Idempotency-Key": str(uuid4())})
    assert code == 202, f"Expected 202, received {code}"
    transaction_id = accepted["transactionId"]
    status_path = f"/transactions/{transaction_id}"

    def pending_to_review():
        status, _, response = call(api, status_path, headers=owner)
        return response if status == 200 and response.get("decision") else None

    scored = poll(pending_to_review, "the authenticated AWS scoring decision", timeout=50)
    assert scored["status"] == "REVIEW" and scored["decision"]["score"] in {40, 60}
    assert call(api, status_path + "/review", APPROVE, owner)[0] == 403
    assert call(api, status_path + "/review", APPROVE, analyst)[0] == 200
    assert call(api, status_path, headers=owner)[2]["status"] == "APPROVED"
    print("PASS AWS bearer authorization, asynchronous scoring, analyst review and owner status")

    capture = values["queue_urls"].get("alert_capture")
    if capture:
        def captured():
            messages = run_aws("sqs", "receive-message", "--queue-url", capture,
                               "--wait-time-seconds", "2", "--max-number-of-messages", "10") or {}
            for message in messages.get("Messages", []):
                detail = json.loads(message["Body"]).get("detail", {})
                if detail.get("transactionId") == transaction_id:
                    return detail
        event = poll(captured, "the encrypted SNS capture delivery", timeout=30)
        assert event["outcome"] == "REVIEW" and event["decisionId"] == scored["decision"]["decisionId"]
        print("PASS AWS SNS capture for the committed decision")


def restore_verify(table, manifest_path):
    manifest = json.loads(Path(manifest_path).read_text())
    started = time.monotonic()
    run_aws("dynamodb", "wait", "table-exists", "--table-name", table)
    for fixture in manifest["records"]:
        result = run_aws("dynamodb", "get-item", "--table-name", table, "--consistent-read",
                         "--key", json.dumps(fixture["key"]))
        actual = result.get("Item", {})
        assert actual and all(actual.get(key) == value for key, value in fixture["expect"].items())
    description = run_aws("dynamodb", "describe-table", "--table-name", table)["Table"]
    assert {index["IndexName"] for index in description.get("GlobalSecondaryIndexes", [])} >= set(manifest["indexes"])
    for check in manifest.get("indexQueries", []):
        def indexed():
            response = run_aws("dynamodb", "query", "--table-name", table, "--index-name", check["index"],
                               "--key-condition-expression", check["partitionAttribute"] + " = :key",
                               "--expression-attribute-values", json.dumps({":key": check["partitionValue"]}),
                               "--limit", "25")
            return any(all(item.get(field) == expected for field, expected in check["expectedKey"].items())
                       for item in response.get("Items", []))
        poll(indexed, "the restored index fixture")
    print(f"PASS {len(manifest['records'])} restored fixtures and requested indexes in {time.monotonic()-started:.1f}s of verification")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=("preflight", "fingerprint", "render", "smoke", "restore-verify"))
    parser.add_argument("input")
    parser.add_argument("manifest", nargs="?")
    args = parser.parse_args()
    if args.action == "preflight":
        preflight(args.input)
    elif args.action == "fingerprint":
        fingerprint(args.input)
    elif args.action == "render":
        render(outputs(args.input))
    elif args.action == "smoke":
        smoke(outputs(args.input))
    else:
        restore_verify(args.input, args.manifest)


if __name__ == "__main__":
    main()
