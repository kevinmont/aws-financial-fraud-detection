from datetime import UTC, datetime

from boto3.dynamodb.types import TypeDeserializer, TypeSerializer
from botocore.exceptions import ClientError

from .rules import Decision


def pack(values: dict) -> dict:
    serializer = TypeSerializer()
    return {key: serializer.serialize(value) for key, value in values.items()}


def unpack(values: dict) -> dict:
    deserializer = TypeDeserializer()
    return {key: deserializer.deserialize(value) for key, value in values.items()}


class Storage:
    def __init__(self, client, table_name: str):
        self.client = client
        self.table_name = table_name

    def read(self, transaction_id: str, sort_key: str = "TX") -> dict | None:
        response = self.client.get_item(
            TableName=self.table_name, Key=pack({"PK": f"TX#{transaction_id}", "SK": sort_key}),
            ConsistentRead=True,
        )
        return unpack(response["Item"]) if response.get("Item") else None

    def recent_velocity(self, transaction: dict) -> bool:
        accepted = int(transaction["acceptedEpochMs"])
        activity_key = f"ACT#{accepted:013d}#{transaction['transactionId']}"
        partition = f"CUSTOMER#{transaction['owner']}#{transaction['customerId']}"
        request = {
            "TableName": self.table_name,
            "ConsistentRead": True,
            "ScanIndexForward": False,
            "Limit": 3,
            "KeyConditionExpression": "PK = :partition AND SK BETWEEN :earliest AND :latest",
            "ProjectionExpression": "SK",
            "ExpressionAttributeValues": pack({
                ":partition": partition,
                ":earliest": f"ACT#{max(0, accepted - 300_000):013d}#",
                ":latest": activity_key,
            }),
        }
        count = 0
        while True:
            response = self.client.query(**request)
            count += sum(item["SK"]["S"] != activity_key for item in response["Items"])
            if count >= 2:
                return True
            if not response.get("LastEvaluatedKey"):
                return False
            request["ExclusiveStartKey"] = response["LastEvaluatedKey"]

    def commit(self, transaction: dict, decision: Decision, recent: bool, traceparent: str,
               evaluated_at: datetime) -> bool:
        transaction_id = transaction["transactionId"]
        epoch = int(evaluated_at.timestamp() * 1000)
        evaluated = evaluated_at.astimezone(UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z")
        summary = {
            "decisionId": f"{transaction_id}:1",
            "outcome": decision.outcome,
            "ruleVersion": transaction["ruleVersion"],
            "score": decision.score,
            "triggeredRules": list(decision.triggered_rules),
            "evaluatedAt": evaluated,
        }
        record = {
            **summary, "PK": f"TX#{transaction_id}", "SK": "DECISION#1", "entityType": "DECISION",
            "transactionId": transaction_id, "eventId": f"{transaction_id}:decision:1",
            "evaluatedEpochMs": epoch, "recentVelocity": recent,
            "correlationId": transaction["correlationId"], "traceparent": traceparent,
        }
        index_order = f"DECISION#{epoch:013d}#{transaction_id}"
        if decision.outcome in {"REVIEW", "REJECTED"}:
            record.update(GSI2PK=f"ALERT#{decision.outcome}", GSI2SK=index_order)

        update = "SET #status = :status, #version = :next, #decision = :decision"
        names = {"#status": "status", "#version": "version", "#decision": "decision"}
        values = {":status": decision.outcome, ":next": 2, ":decision": summary,
                  ":initial": "PENDING", ":expected": 1}
        if decision.outcome == "REVIEW":
            update += ", GSI2PK = :review, GSI2SK = :order"
            values.update({":review": "REVIEW#OPEN", ":order": index_order})

        try:
            self.client.transact_write_items(TransactItems=[
                {"Update": {"TableName": self.table_name,
                            "Key": pack({"PK": record["PK"], "SK": "TX"}),
                            "UpdateExpression": update,
                            "ConditionExpression": "#status = :initial AND #version = :expected",
                            "ExpressionAttributeNames": names,
                            "ExpressionAttributeValues": pack(values)}},
                {"Put": {"TableName": self.table_name, "Item": pack(record),
                         "ConditionExpression": "attribute_not_exists(PK)"}},
            ])
            return True
        except ClientError as error:
            if error.response["Error"]["Code"] != "TransactionCanceledException":
                raise
            if self.decision_exists(transaction_id):
                return False
            raise

    def decision_exists(self, transaction_id: str) -> bool:
        record = self.read(transaction_id, "DECISION#1")
        return bool(record and record.get("transactionId") == transaction_id
                    and record.get("decisionId") == f"{transaction_id}:1")
