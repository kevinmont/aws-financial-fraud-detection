from datetime import UTC, datetime
import json
import os


def log(name: str, **fields) -> None:
    payload = {"time": datetime.now(UTC).isoformat(), "event": name, **fields}
    print(json.dumps(payload, separators=(",", ":")), flush=True)


def metric(name: str, value: int, unit: str = "Count") -> None:
    if "AWS_LAMBDA_FUNCTION_NAME" not in os.environ:
        return
    print(json.dumps({
        "_aws": {
            "Timestamp": int(datetime.now(UTC).timestamp() * 1000),
            "CloudWatchMetrics": [{"Namespace": "FraudDemo", "Dimensions": [[]],
                                   "Metrics": [{"Name": name, "Unit": unit}]}],
        },
        name: value,
    }), flush=True)
