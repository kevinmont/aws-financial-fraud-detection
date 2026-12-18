import argparse
import os
import signal
from threading import Event
from urllib.parse import urlsplit

import boto3
from botocore.config import Config
from botocore.exceptions import BotoCoreError, ClientError

from .bridge import Bridge
from .observability import log
from .processor import Processor, handle_batch
from .storage import Storage


def local_client(service: str):
    uri = os.environ.get("LOCALSTACK_ENDPOINT", "http://localstack:4566")
    endpoint = urlsplit(uri)
    if (endpoint.scheme != "http" or endpoint.hostname not in {"localstack", "localhost", "127.0.0.1"}
            or endpoint.username or endpoint.password or endpoint.query or endpoint.fragment):
        raise ValueError("expected an explicit local-only emulator endpoint")
    return boto3.client(service, endpoint_url=uri, region_name="us-east-1",
                        aws_access_key_id="test", aws_secret_access_key="test",
                        config=Config(connect_timeout=5, read_timeout=10,
                                      retries={"mode": "standard", "total_max_attempts": 3}))


def worker(stop: Event) -> None:
    table = os.environ["TABLE_NAME"]
    queue = local_client("sqs")
    url = queue.get_queue_url(QueueName=os.environ["WORK_QUEUE_NAME"])["QueueUrl"]
    fail_correlation = os.environ.get("FRAUD_LOCAL_FAIL_CORRELATION", "")

    def before_commit(work):
        if fail_correlation and work.correlation_id == fail_correlation:
            raise RuntimeError("synthetic local worker fault")

    processor = Processor(Storage(local_client("dynamodb"), table), before_commit=before_commit)
    log("local_worker_ready")
    while not stop.is_set():
        try:
            batch = queue.receive_message(QueueUrl=url, WaitTimeSeconds=2, MaxNumberOfMessages=10)
            records = [{"messageId": message["MessageId"], "body": message["Body"]}
                       for message in batch.get("Messages", ())]
            result = handle_batch(records, processor)
            failures = {record["itemIdentifier"] for record in result["batchItemFailures"]}
            acknowledgements = [
                {"Id": str(index), "ReceiptHandle": message["ReceiptHandle"]}
                for index, message in enumerate(batch.get("Messages", ()))
                if message["MessageId"] not in failures
            ]
            if acknowledgements:
                result = queue.delete_message_batch(QueueUrl=url, Entries=acknowledgements)
                if result.get("Failed"):
                    log("local_acknowledgement_failed", count=len(result["Failed"]))
        except (BotoCoreError, ClientError) as error:
            log("local_queue_operation_failed", code=type(error).__name__)
            stop.wait(1)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("role", choices=("bridge", "worker"))
    args = parser.parse_args()
    if os.environ.get("FRAUD_LOCAL") != "1" or "AWS_LAMBDA_FUNCTION_NAME" in os.environ:
        raise SystemExit("This entry point requires the local Compose profile")
    stop = Event()
    for signum in (signal.SIGTERM, signal.SIGINT):
        signal.signal(signum, lambda *_: stop.set())
    if args.role == "worker":
        worker(stop)
        return
    bridge = Bridge(local_client, os.environ["TABLE_NAME"], os.environ["WORK_QUEUE_NAME"],
                    os.environ["INGEST_DLQ_NAME"], os.environ["ALERT_DLQ_NAME"],
                    os.environ["ALERT_TOPIC_NAME"], os.environ.get("BRIDGE_CHECKPOINT", "/tmp/bridge.sqlite"))
    bridge.run(stop)


if __name__ == "__main__":
    main()
