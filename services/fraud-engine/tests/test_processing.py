import json
from datetime import UTC, datetime
from unittest.mock import Mock

from fraud_engine.events import from_stream
from fraud_engine.processor import Processor, handle_batch


TRANSACTION_ID = "4858aa81-4eb2-4eaa-8faa-32ca28e70f45"
CORRELATION_ID = "00087b67-b0bc-4c12-b67f-d21830c82c0e"
TIME = "2026-12-17T15:00:00.000Z"


def work_body():
    return json.dumps({"schemaVersion": 1, "eventType": "TransactionCreated",
                       "transactionId": TRANSACTION_ID, "eventId": f"{TRANSACTION_ID}:created:v1",
                       "occurredAt": TIME, "correlationId": CORRELATION_ID, "traceparent": ""})


def test_partial_batch_acknowledges_committed_duplicate():
    store = Mock()
    store.read.return_value = {"status": "APPROVED", "eventId": f"{TRANSACTION_ID}:created:v1",
                               "correlationId": CORRELATION_ID}
    store.decision_exists.return_value = True

    result = handle_batch([{"messageId": "bad", "body": "{"},
                           {"messageId": "redelivery", "body": work_body()}], Processor(store))

    assert result == {"batchItemFailures": [{"itemIdentifier": "bad"}]}
    store.commit.assert_not_called()


def test_pending_record_commits_one_decision():
    store = Mock()
    store.read.return_value = {"status": "PENDING", "eventId": f"{TRANSACTION_ID}:created:v1",
                               "acceptedEpochMs": 1797519600000, "correlationId": CORRELATION_ID,
                               "ruleVersion": "demo-v1", "country": "US", "amountMinor": 600_000,
                               "deviceKnown": False, "merchantId": "mrc-grocery"}
    store.recent_velocity.return_value = False
    store.commit.return_value = True
    clock = datetime(2026, 12, 17, 15, 0, 2, tzinfo=UTC)

    assert handle_batch([{"messageId": "new", "body": work_body()}], Processor(store, lambda: clock)) == {
        "batchItemFailures": [],
    }
    _, decision, velocity, _, committed_at = store.commit.call_args.args
    assert (decision.score, decision.outcome, velocity, committed_at) == (50, "REVIEW", False, clock)


def test_stream_routes_only_committed_flagged_decisions_and_new_transactions():
    image = {"entityType": "TX", "transactionId": TRANSACTION_ID, "correlationId": CORRELATION_ID,
             "eventId": f"{TRANSACTION_ID}:created:v1", "submittedAt": TIME, "customerId": "private"}
    assert from_stream("MODIFY", image) is None
    assert from_stream("INSERT", image) == ("work", json.loads(work_body()))
    decision = {**image, "entityType": "DECISION", "evaluatedAt": TIME, "decisionId": f"{TRANSACTION_ID}:1",
                "eventId": f"{TRANSACTION_ID}:decision:1", "outcome": "APPROVED", "ruleVersion": "demo-v1"}
    assert from_stream("INSERT", decision) is None
    route, alert = from_stream("INSERT", {**decision, "outcome": "REVIEW"})
    assert route == "alert"
    assert alert["eventId"] == f"{TRANSACTION_ID}:decision:1"
    assert set(alert) == {"schemaVersion", "eventType", "eventId", "transactionId", "occurredAt",
                          "correlationId", "traceparent", "decisionId", "outcome", "ruleVersion"}
