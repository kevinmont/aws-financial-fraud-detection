import pytest

from fraud_engine.rules import evaluate


@pytest.mark.parametrize(("amount", "country", "merchant", "known", "velocity", "score", "outcome"), [
    (500_000, "US", "mrc-grocery", True, False, 0, "APPROVED"),
    (500_001, "US", "mrc-grocery", True, False, 35, "APPROVED"),
    (1, "ZZ", "mrc-grocery", False, False, 40, "REVIEW"),
    (600_000, "US", "mrc-grocery", False, False, 50, "REVIEW"),
    (600_000, "US", "mrc-grocery", False, True, 70, "REJECTED"),
    (600_000, "ZZ", "mrc-digital-assets", False, True, 100, "REJECTED"),
])
def test_score_and_outcome(amount, country, merchant, known, velocity, score, outcome):
    transaction = {"amountMinor": amount, "country": country, "merchantId": merchant,
                   "deviceKnown": known, "ruleVersion": "demo-v1"}
    actual = evaluate(transaction, velocity)
    assert actual.score == score
    assert actual.outcome == outcome
    if score == 100:
        assert actual.triggered_rules == (
            "AMOUNT_ABOVE_5000", "HIGH_RISK_COUNTRY", "RECENT_TRANSACTION_VELOCITY",
            "UNKNOWN_DEVICE", "SUSPICIOUS_MERCHANT_CATEGORY",
        )
