import json
import os
import sqlite3
from time import monotonic

from botocore.exceptions import BotoCoreError, ClientError

from .events import DETAIL_TYPE, SOURCE, from_stream
from .observability import log
from .storage import unpack


class Bridge:
    """Local substitute for the two filtered DynamoDB Stream pipes."""

    def __init__(self, client, table: str, work: str, ingest_dlq: str, alert_dlq: str,
                 topic: str, checkpoint: str):
        self.ddb = client("dynamodb")
        self.streams = client("dynamodbstreams")
        self.sqs = client("sqs")
        self.events = client("events")
        self.sns = client("sns")
        self.stream = self.ddb.describe_table(TableName=table)["Table"]["LatestStreamArn"]
        self.work_url = self.queue_url(work)
        self.dlq_urls = {"work": self.queue_url(ingest_dlq), "alert": self.queue_url(alert_dlq)}
        self.direct_topic = None
        if os.environ.get("LOCAL_ALERT_DIRECT") == "1":
            for page in self.sns.get_paginator("list_topics").paginate():
                self.direct_topic = next((item["TopicArn"] for item in page["Topics"]
                                          if item["TopicArn"].endswith(f":{topic}")), None)
                if self.direct_topic:
                    break
            if not self.direct_topic:
                raise ValueError("Terraform-managed local topic is missing")
        self.checkpoints = sqlite3.connect(checkpoint)
        self.checkpoints.execute("""CREATE TABLE IF NOT EXISTS checkpoints (
            stream TEXT NOT NULL, route TEXT NOT NULL, shard TEXT NOT NULL, sequence TEXT NOT NULL,
            PRIMARY KEY (stream, route, shard)
        )""")
        self.iterators: dict[tuple[str, str], str | None] = {}
        self.attempts: dict[tuple[str, str], int] = {}

    def queue_url(self, name: str) -> str:
        return self.sqs.get_queue_url(QueueName=name)["QueueUrl"]

    def shards(self) -> list[dict]:
        pages = []
        request = {"StreamArn": self.stream}
        while True:
            stream = self.streams.describe_stream(**request)["StreamDescription"]
            pages.extend(stream["Shards"])
            if not stream.get("LastEvaluatedShardId"):
                return pages
            request["ExclusiveStartShardId"] = stream["LastEvaluatedShardId"]

    def iterator(self, route: str, shard: str) -> str:
        last = self.checkpoints.execute(
            "SELECT sequence FROM checkpoints WHERE stream=? AND route=? AND shard=?",
            (self.stream, route, shard),
        ).fetchone()
        request = {"StreamArn": self.stream, "ShardId": shard, "ShardIteratorType": "TRIM_HORIZON"}
        if last:
            request.update(ShardIteratorType="AFTER_SEQUENCE_NUMBER", SequenceNumber=last[0])
        try:
            return self.streams.get_shard_iterator(**request)["ShardIterator"]
        except self.streams.exceptions.TrimmedDataAccessException:
            log("local_checkpoint_outside_retention", route=route)
            return self.streams.get_shard_iterator(StreamArn=self.stream, ShardId=shard,
                                                   ShardIteratorType="TRIM_HORIZON")["ShardIterator"]

    def run(self, stop) -> None:
        log("local_stream_bridge_ready", alertMode="direct-sns" if self.direct_topic else "eventbridge")
        shards = []
        refresh_due = 0.0
        try:
            while not stop.is_set():
                try:
                    if monotonic() >= refresh_due:
                        shards = self.shards()
                        refresh_due = monotonic() + 3
                    shard_ids = {shard["ShardId"] for shard in shards}
                    for route in ("work", "alert"):
                        for shard in shards:
                            parent = shard.get("ParentShardId")
                            if parent in shard_ids and self.iterators.get((route, parent), "open") is not None:
                                continue
                            self.poll(route, shard["ShardId"])
                except (BotoCoreError, ClientError) as error:
                    log("local_stream_operation_failed", code=type(error).__name__)
                    stop.wait(1)
                stop.wait(0.25)
        finally:
            self.checkpoints.close()

    def poll(self, route: str, shard: str) -> None:
        key = (route, shard)
        if key not in self.iterators:
            self.iterators[key] = self.iterator(route, shard)
        if not self.iterators[key]:
            return
        try:
            result = self.streams.get_records(ShardIterator=self.iterators[key], Limit=25)
        except (self.streams.exceptions.ExpiredIteratorException,
                self.streams.exceptions.TrimmedDataAccessException):
            self.iterators.pop(key, None)
            return

        for record in result.get("Records", ()):
            try:
                self.deliver(route, record)
            except (BotoCoreError, ClientError, KeyError, ValueError, RuntimeError) as error:
                retry = (route, record["eventID"])
                attempts = self.attempts.get(retry, 0) + 1
                self.attempts[retry] = attempts
                log("local_stream_delivery_failed", route=route, code=type(error).__name__,
                    attempt=attempts)
                if attempts < 5:
                    self.iterators.pop(key, None)
                    return
                safe_metadata = {"route": route, "sourceEventId": record["eventID"],
                                 "error": type(error).__name__}
                self.sqs.send_message(QueueUrl=self.dlq_urls[route], MessageBody=json.dumps({
                    **safe_metadata, "sourceRecord": record,
                }, default=str))
                log("local_stream_dead_lettered", route=route)
                self.attempts.pop(retry, None)
            self.attempts.pop((route, record["eventID"]), None)
            with self.checkpoints:
                self.checkpoints.execute("INSERT OR REPLACE INTO checkpoints VALUES (?, ?, ?, ?)",
                                         (self.stream, route, shard, record["dynamodb"]["SequenceNumber"]))
        self.iterators[key] = result.get("NextShardIterator")

    def deliver(self, route: str, record: dict) -> None:
        attributes = record.get("dynamodb", {}).get("NewImage", {})
        if record["eventName"] != "INSERT" or attributes.get("entityType", {}).get("S") != (
                "TX" if route == "work" else "DECISION"):
            return
        event = from_stream(record["eventName"], unpack(attributes))
        if event is None:
            return
        payload = json.dumps(event[1], separators=(",", ":"))
        if route == "work":
            self.sqs.send_message(QueueUrl=self.work_url, MessageBody=payload)
        elif self.direct_topic:
            message = json.dumps({"source": SOURCE, "detail-type": DETAIL_TYPE, "detail": event[1]})
            self.sns.publish(TopicArn=self.direct_topic, Message=message)
        else:
            response = self.events.put_events(Entries=[{
                "Source": SOURCE, "DetailType": DETAIL_TYPE, "Detail": payload, "EventBusName": "default",
            }])
            if response["FailedEntryCount"]:
                raise RuntimeError("event bus declined entry")
