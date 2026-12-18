from dataclasses import dataclass
from datetime import datetime
import json
import re
from uuid import UUID


TRACE = re.compile(r"00-[0-9a-f]{32}-[0-9a-f]{16}-[0-9a-f]{2}")
SOURCE = "demo.fraud-detection"
DETAIL_TYPE = "FraudAlert.v1"


class InvalidEvent(ValueError):
    pass


def from_stream(action: str, image: dict) -> tuple[str, dict] | None:
    if action != "INSERT":
        return None
    entity = image.get("entityType")
    if entity == "TX":
        return "work", envelope(image, "TransactionCreated", image["submittedAt"])
    if entity == "DECISION" and image.get("outcome") in {"REVIEW", "REJECTED"}:
        return "alert", {
            **envelope(image, "FraudAlert", image["evaluatedAt"]),
            **{key: image[key] for key in ("decisionId", "outcome", "ruleVersion")},
        }
    return None


def envelope(image: dict, event_type: str, time: str) -> dict:
    return {
        "schemaVersion": 1,
        "eventType": event_type,
        "eventId": image["eventId"],
        "transactionId": image["transactionId"],
        "occurredAt": time,
        "correlationId": image["correlationId"],
        "traceparent": image.get("traceparent", ""),
    }


@dataclass(frozen=True)
class Work:
    transaction_id: str
    event_id: str
    correlation_id: str
    traceparent: str


def read_work(body: str) -> Work:
    try:
        data = json.loads(body)
        if (type(data["schemaVersion"]) is not int or data["schemaVersion"] != 1
                or data["eventType"] != "TransactionCreated"):
            raise InvalidEvent("unsupported envelope")
        transaction_id = data["transactionId"]
        if str(UUID(transaction_id, version=4)) != transaction_id:
            raise InvalidEvent("invalid transaction reference")
        event_id = data["eventId"]
        if event_id != f"{transaction_id}:created:v1":
            raise InvalidEvent("invalid event reference")
        timestamp = datetime.fromisoformat(data["occurredAt"])
        if timestamp.tzinfo is None:
            raise InvalidEvent("timestamp must identify an instant")
        correlation_id = data["correlationId"]
        if str(UUID(correlation_id)) != correlation_id:
            raise InvalidEvent("invalid correlation ID")
        traceparent = data["traceparent"]
        if not isinstance(traceparent, str) or (traceparent and not TRACE.fullmatch(traceparent)):
            raise InvalidEvent("invalid trace context")
        return Work(transaction_id, event_id, correlation_id, traceparent)
    except (KeyError, TypeError, ValueError, AttributeError) as error:
        raise InvalidEvent("invalid work envelope") from error
