package dev.fraud.transaction.application.port.out;

import dev.fraud.transaction.domain.model.Models.*;

import java.util.Optional;

public interface RiskDecisions {
    Items<Alert> alerts(AlertView view, int limit, Position position);
    Optional<Transaction> review(String transactionId, Caller analyst, ReviewInput review, String reviewedAt, Trace trace);
}
