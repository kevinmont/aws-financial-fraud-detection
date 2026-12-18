from datetime import UTC, datetime
import json
import os
import time
from uuid import uuid4

import pytest

from fraud_engine.local import local_client
from fraud_engine.storage import Storage, pack


@pytest.mark.skipif(os.getenv("FRAUD_VERIFY_PIPELINE") != "1", reason="requires isolated LocalStack services")
def test_real_stream_work_and_sns_capture():
    table = os.environ["TABLE_NAME"]
    prefix = os.environ["FRAUD_LOCAL_PREFIX"]
    assert prefix.startswith("fraud-integration-")
    client = local_client("dynamodb")
    sqs = local_client("sqs")
    storage = Storage(client, table)
    capture = sqs.get_queue_url(QueueName=f"{prefix}-alert-capture")["QueueUrl"]
    transaction_id = str(uuid4())
    accepted_at = datetime.now(UTC)
    accepted_millis = int(accepted_at.timestamp() * 1000)
    tx = {
        "PK": f"TX#{transaction_id}", "SK": "TX", "entityType": "TX", "version": 1, "status": "PENDING",
        "transactionId": transaction_id, "owner": "integration-fixture", "customerId": "cus-integration",
        "eventId": f"{transaction_id}:created:v1", "ruleVersion": "demo-v1", "deviceKnown": False,
        "amountMinor": 600_000, "currency": "USD", "country": "US", "merchantId": "mrc-grocery",
        "deviceId": "dev-integration", "correlationId": str(uuid4()),
        "traceparent": "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
        "submittedAt": accepted_at.isoformat(timespec="milliseconds").replace("+00:00", "Z"),
        "acceptedEpochMs": accepted_millis,
    }
    activity = {
        "PK": "CUSTOMER#integration-fixture#cus-integration", "SK": f"ACT#{accepted_millis:013d}#{transaction_id}",
        "entityType": "ACTIVITY", "transactionId": transaction_id,
    }
    client.transact_write_items(TransactItems=[{"Put": {"TableName": table, "Item": pack(item)}}
                                               for item in (tx, activity)])
    alert = None
    deadline = time.monotonic() + 30
    while alert is None and time.monotonic() < deadline:
        for entry in sqs.receive_message(QueueUrl=capture, WaitTimeSeconds=1).get("Messages", ()):
            detail = json.loads(entry["Body"]).get("detail", {})
            if detail.get("transactionId") == transaction_id:
                alert = detail
                sqs.delete_message(QueueUrl=capture, ReceiptHandle=entry["ReceiptHandle"])

    current = storage.read(transaction_id)
    decision = storage.read(transaction_id, "DECISION#1")
    assert current["status"] == "REVIEW"
    assert current["decision"]["score"] == 50
    assert decision["eventId"] == f"{transaction_id}:decision:1"
    assert alert and alert["decisionId"] == decision["decisionId"]
    assert alert["correlationId"] == tx["correlationId"]
    assert alert["traceparent"].split("-")[1] == tx["traceparent"].split("-")[1]
