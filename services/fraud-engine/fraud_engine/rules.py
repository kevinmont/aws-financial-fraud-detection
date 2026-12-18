from dataclasses import dataclass


RULE_VERSION = "demo-v1"
MERCHANT_CATEGORIES = {"mrc-grocery": "GROCERY", "mrc-digital-assets": "DIGITAL_ASSETS"}


@dataclass(frozen=True)
class Decision:
    score: int
    outcome: str
    triggered_rules: tuple[str, ...]


def evaluate(transaction: dict, recent_velocity: bool) -> Decision:
    if transaction["ruleVersion"] != RULE_VERSION:
        raise ValueError("unsupported rule version")
    rules = (
        (transaction["amountMinor"] > 500_000, "AMOUNT_ABOVE_5000", 35),
        (transaction["country"] == "ZZ", "HIGH_RISK_COUNTRY", 25),
        (recent_velocity, "RECENT_TRANSACTION_VELOCITY", 20),
        (not transaction["deviceKnown"], "UNKNOWN_DEVICE", 15),
        (MERCHANT_CATEGORIES[transaction["merchantId"]] == "DIGITAL_ASSETS",
         "SUSPICIOUS_MERCHANT_CATEGORY", 15),
    )
    score = min(100, sum(points for matched, _, points in rules if matched))
    outcome = "REJECTED" if score >= 70 else "REVIEW" if score >= 40 else "APPROVED"
    return Decision(score, outcome, tuple(code for matched, code, _ in rules if matched))
