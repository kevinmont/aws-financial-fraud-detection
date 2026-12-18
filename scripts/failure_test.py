import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from urllib.parse import urlencode

from fraud_engine.events import InvalidEvent, read_work
from fraud_engine.local import local_client
from fraud_engine.storage import Storage

from http_demo import APPROVE, REVIEW_INPUT, call, poll


BASE = "http://transaction-api:8080"
FAULT_CORRELATION = "1a29d017-761f-4efd-98c8-8a764e2fa18e"


def accept(key, payload, correlation=None):
    headers = {"Idempotency-Key": key}
    if correlation:
        headers["X-Correlation-Id"] = correlation
    code, response_headers, result = call(BASE, "/transactions", payload, headers)
    assert code == 202, (code, result.get("type"))
    return result["transactionId"], {key.lower(): value for key, value in response_headers.items()}


def exercise(sqs, work_url, capture_url, dlq_url, storage):
    with ThreadPoolExecutor(max_workers=2) as pool:
        outcomes = list(pool.map(lambda _: accept("racing-submit", REVIEW_INPUT), range(2)))
    transaction_id = outcomes[0][0]
    assert outcomes[1][0] == transaction_id
    assert {headers["idempotency-replayed"] for _, headers in outcomes} == {"true", "false"}
    changed = {**REVIEW_INPUT, "amountMinor": 600_001}
    assert call(BASE, "/transactions", changed, {"Idempotency-Key": "racing-submit"})[0] == 409
    print("PASS Concurrent idempotency and conflicting replay")

    detail = f"/transactions/{transaction_id}"

    def scored():
        code, _, body = call(BASE, detail)
        if code == 200 and body["status"] != "PENDING":
            return body

    result = poll(scored, "the initial REVIEW decision")
    assert result["status"] == "REVIEW" and result["decision"]["score"] == 50, result["status"]
    def see_alert():
        for message in sqs.receive_message(QueueUrl=capture_url, WaitTimeSeconds=1,
                                           MaxNumberOfMessages=10).get("Messages", ()):
            alert = json.loads(message["Body"]).get("detail", {})
            if alert.get("transactionId") == transaction_id:
                sqs.delete_message(QueueUrl=capture_url, ReceiptHandle=message["ReceiptHandle"])
                return alert
    alert = poll(see_alert, "the committed event on the SNS capture queue")
    assert alert["eventId"] == f"{transaction_id}:decision:1"
    print("PASS Committed decision delivered through the alert pipeline")

    with ThreadPoolExecutor(max_workers=2) as pool:
        decisions = list(pool.map(lambda payload: call(BASE, detail + "/review", payload)[0], (
            APPROVE, {"action": "REJECT", "reasonCode": "SYNTHETIC_RISK_CONFIRMED"},
        )))
    assert sorted(decisions) == [200, 409], decisions
    immutable = storage.read(transaction_id, "DECISION#1")
    replay = {"schemaVersion": 1, "eventType": "TransactionCreated", "transactionId": transaction_id,
              "eventId": f"{transaction_id}:created:v1", "occurredAt": result["submittedAt"],
              "correlationId": storage.read(transaction_id)["correlationId"], "traceparent": ""}
    receipt = sqs.send_message(QueueUrl=work_url, MessageBody=json.dumps(replay))
    assert receipt.get("MessageId")
    print("PASS Concurrent review accepts exactly one write")

    failure_id, _ = accept("deliberate-worker-failure", {**REVIEW_INPUT, "amountMinor": 1}, FAULT_CORRELATION)
    sqs.send_message(QueueUrl=work_url, MessageBody="{invalid synthetic payload")
    seen = set()

    def dead_letters():
        messages = sqs.receive_message(QueueUrl=dlq_url, WaitTimeSeconds=1, MaxNumberOfMessages=10)
        for message in messages.get("Messages", ()):
            try:
                work = read_work(message["Body"])
            except InvalidEvent:
                seen.add("malformed")
            else:
                assert work.transaction_id == failure_id, "Unexpected delivery exhausted retries"
                seen.add("worker-fault")
            sqs.change_message_visibility(QueueUrl=dlq_url, ReceiptHandle=message["ReceiptHandle"],
                                          VisibilityTimeout=0)
        return seen == {"malformed", "worker-fault"}

    poll(dead_letters, "the malformed and exhausted worker messages on the DLQ", timeout=90)
    assert storage.read(failure_id)["status"] == "PENDING"
    assert storage.read(transaction_id, "DECISION#1") == immutable
    print("PASS Worker fault, malformed data, retry exhaustion and duplicate decision invariants")


def recover(sqs, work_url, dlq_url, storage):
    transaction_id, _ = accept("deliberate-worker-failure", {**REVIEW_INPUT, "amountMinor": 1}, FAULT_CORRELATION)

    def move_valid():
        messages = sqs.receive_message(QueueUrl=dlq_url, WaitTimeSeconds=1, MaxNumberOfMessages=10)
        moved = False
        for message in messages.get("Messages", ()):
            try:
                work = read_work(message["Body"])
            except InvalidEvent:
                continue
            if work.transaction_id == transaction_id:
                sqs.send_message(QueueUrl=work_url, MessageBody=message["Body"])
                sqs.delete_message(QueueUrl=dlq_url, ReceiptHandle=message["ReceiptHandle"])
                moved = True
        return moved

    poll(move_valid, "selective DLQ replay", timeout=40)
    decision = poll(lambda: storage.read(transaction_id, "DECISION#1"), "the recovered decision")
    assert decision["transactionId"] == transaction_id
    dlq_attributes = sqs.get_queue_attributes(QueueUrl=dlq_url, AttributeNames=["All"])["Attributes"]
    assert int(dlq_attributes.get("ApproximateNumberOfMessages", "0")) + int(
        dlq_attributes.get("ApproximateNumberOfMessagesNotVisible", "0")) >= 1
    print("PASS Selective DLQ recovery leaves malformed message quarantined")

    status, _, page = call(BASE, "/transactions?limit=1")
    assert status == 200 and len(page["items"]) == 1 and page["nextCursor"]
    encoded = urlencode({"limit": 1, "cursor": page["nextCursor"]})
    status, _, second = call(BASE, "/transactions?" + encoded)
    assert status == 200 and len(second["items"]) == 1
    assert second["items"][0]["transactionId"] != page["items"][0]["transactionId"]
    assert call(BASE, "/alerts?" + encoded)[0] == 400
    print("PASS Paginated history resumes at an exclusive key and rejects cross-view cursor reuse")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("phase", choices=("exercise", "recover"))
    args = parser.parse_args()
    prefix = os.environ["FRAUD_LOCAL_PREFIX"]
    if os.environ.get("FRAUD_LOCAL") != "1" or not prefix.startswith("fraud-failure-"):
        raise SystemExit("Failure tests require an isolated synthetic Compose project")
    sqs = local_client("sqs")
    storage = Storage(local_client("dynamodb"), os.environ["TABLE_NAME"])
    work_url, dlq_url, capture_url = (
        sqs.get_queue_url(QueueName=f"{prefix}-{suffix}")["QueueUrl"]
        for suffix in ("work", "work-dlq", "alert-capture")
    )
    if args.phase == "exercise":
        exercise(sqs, work_url, capture_url, dlq_url, storage)
    else:
        recover(sqs, work_url, dlq_url, storage)


if __name__ == "__main__":
    main()
