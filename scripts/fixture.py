import argparse
import hashlib
import json
import os
import struct
import time
from datetime import UTC, datetime
from uuid import NAMESPACE_URL, uuid4, uuid5

from fraud_engine.events import DETAIL_TYPE, SOURCE
from fraud_engine.local import local_client
from fraud_engine.storage import pack


def owner_key(issuer: str, subject: str) -> str:
    encoded = [component.encode("utf-8") for component in (issuer, subject)]
    return hashlib.sha256(b"".join(struct.pack(">I", len(component)) + component
                                  for component in encoded)).hexdigest()


def seed(ddb, table: str, owner: str, clock: datetime | None = None) -> None:
    partition = f"CUSTOMER#{owner}#cus-demo-001"
    profile = {"PK": partition, "SK": "PROFILE", "entityType": "PROFILE", "profileVersion": 1,
               "knownDevices": {"dev-known-001"}}
    ddb.put_item(TableName=table, Item=pack(profile))
    if clock is not None:
        for offset in (120_000, 30_000):
            accepted = int(clock.timestamp() * 1000) - offset
            fixture_id = str(uuid5(NAMESPACE_URL, f"https://fraud-demo.invalid/activity/{accepted}"))
            ddb.put_item(TableName=table, Item=pack({
                "PK": partition, "SK": f"ACT#{accepted:013d}#{fixture_id}", "entityType": "ACTIVITY",
                "transactionId": fixture_id,
            }))
    print("Seeded deterministic synthetic profile")


def probe(table: str, prefix: str) -> None:
    ddb = local_client("dynamodb")
    streams = local_client("dynamodbstreams")
    sqs = local_client("sqs")
    event_id = str(uuid4())
    key = {"PK": f"PROBE#{event_id}", "SK": "CHECK"}
    request = {"TableName": table, "Item": pack({**key, "entityType": "PROBE"}),
               "ConditionExpression": "attribute_not_exists(PK)"}
    ddb.transact_write_items(TransactItems=[{"Put": request}])
    try:
        ddb.transact_write_items(TransactItems=[{"Put": request}])
    except ddb.exceptions.TransactionCanceledException:
        print("PASS DynamoDB transactional conditional rejection")
    else:
        raise RuntimeError("DynamoDB did not reject a duplicate conditional write")
    arn = ddb.describe_table(TableName=table)["Table"]["LatestStreamArn"]
    assert any(item["StreamArn"] == arn for item in streams.list_streams(TableName=table)["Streams"])
    deadline = time.monotonic() + 15
    found = False
    while not found and time.monotonic() < deadline:
        for shard in streams.describe_stream(StreamArn=arn)["StreamDescription"]["Shards"]:
            iterator = streams.get_shard_iterator(StreamArn=arn, ShardId=shard["ShardId"],
                                                  ShardIteratorType="TRIM_HORIZON")["ShardIterator"]
            while iterator:
                records = streams.get_records(ShardIterator=iterator, Limit=100)
                found = any(record["eventName"] == "INSERT" and record["dynamodb"]["Keys"] == pack(key)
                            for record in records.get("Records", ()))
                if found or not records.get("Records"):
                    break
                iterator = records.get("NextShardIterator")
            if found:
                break
        if not found:
            time.sleep(0.25)
    assert found, "Local DynamoDB Streams did not expose the committed probe INSERT"
    print("PASS DynamoDB Streams INSERT")
    ddb.delete_item(TableName=table, Key=pack(key))

    detail = {"schemaVersion": 1, "eventId": event_id}
    expected = {"source": SOURCE, "detail-type": DETAIL_TYPE, "detail": detail}
    if os.environ.get("LOCAL_ALERT_DIRECT") == "1":
        sns = local_client("sns")
        topics = sns.list_topics()["Topics"]
        target = next(topic["TopicArn"] for topic in topics if topic["TopicArn"].endswith(f":{prefix}-alerts"))
        sns.publish(TopicArn=target, Message=json.dumps(expected))
    else:
        response = local_client("events").put_events(Entries=[{
            "Source": SOURCE, "DetailType": DETAIL_TYPE, "Detail": json.dumps(detail),
            "EventBusName": "default",
        }])
        assert not response["FailedEntryCount"], "Local EventBridge rejected the probe event"

    capture = sqs.get_queue_url(QueueName=f"{prefix}-alert-capture")["QueueUrl"]
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        for entry in sqs.receive_message(QueueUrl=capture, WaitTimeSeconds=2,
                                         MaxNumberOfMessages=10).get("Messages", ()):
            body = json.loads(entry["Body"])
            if all(body.get(field) == value for field, value in expected.items()):
                sqs.delete_message(QueueUrl=capture, ReceiptHandle=entry["ReceiptHandle"])
                print("PASS Local alert transport to SNS/SQS capture")
                return
    raise RuntimeError("Local alert did not reach SNS/SQS capture. Inspect the EventBridge target or select the documented direct SNS substitute.")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=("seed", "probe"))
    parser.add_argument("--clock", type=datetime.fromisoformat)
    args = parser.parse_args()
    if os.environ.get("FRAUD_LOCAL") != "1":
        raise SystemExit("Local fixtures require the Compose environment")
    table = os.environ["TABLE_NAME"]
    if args.action == "probe":
        probe(table, os.environ["FRAUD_LOCAL_PREFIX"])
        return
    clock = args.clock.astimezone(UTC) if args.clock else None
    seed(local_client("dynamodb"), table, owner_key("urn:fraud-demo:local", "local-analyst"), clock)


if __name__ == "__main__":
    main()
