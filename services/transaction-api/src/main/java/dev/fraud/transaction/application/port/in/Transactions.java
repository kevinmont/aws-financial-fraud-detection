package dev.fraud.transaction.application.port.in;

import dev.fraud.transaction.domain.model.Models.*;

public interface Transactions {
    Submission submit(Caller caller, Input input, String idempotencyKey, Trace trace);
    Transaction get(Caller caller, String id);
    Page<Transaction> list(Caller caller, int limit, String cursor);
    Page<Alert> alerts(Caller caller, AlertView view, int limit, String cursor);
    Transaction review(Caller caller, String id, ReviewInput review, Trace trace);
}
