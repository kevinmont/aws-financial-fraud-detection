package dev.fraud.transaction.application.usecase;

import dev.fraud.transaction.application.port.in.Transactions;
import dev.fraud.transaction.application.port.out.*;
import dev.fraud.transaction.domain.model.Models.*;
import dev.fraud.transaction.domain.service.RequestIdentity;
import dev.fraud.transaction.domain.service.SubmissionRules;

import static dev.fraud.transaction.application.usecase.UseCaseError.Kind.*;

public final class TransactionService implements Transactions {
    private final TransactionPersistence transactions;
    private final RiskDecisions decisions;
    private final TimeSource time;
    private final TransactionIds ids;
    private final Cursors cursors;

    public TransactionService(TransactionPersistence transactions, RiskDecisions decisions, TimeSource time,
                              TransactionIds ids, Cursors cursors) {
        this.transactions = transactions;
        this.decisions = decisions;
        this.time = time;
        this.ids = ids;
        this.cursors = cursors;
    }

    @Override
    public Submission submit(Caller caller, Input input, String idempotencyKey, Trace trace) {
        if (!SubmissionRules.valid(input) || !SubmissionRules.validIdempotencyKey(idempotencyKey)) {
            throw new UseCaseError(INVALID_REQUEST, "Provide a valid synthetic transaction and Idempotency-Key.");
        }
        String keyHash = RequestIdentity.idempotencyKey(idempotencyKey);
        String requestHash = RequestIdentity.payload(input);
        var existing = transactions.findIdempotency(caller.owner(), keyHash);
        if (existing.isPresent()) {
            return replay(existing.get(), requestHash);
        }

        var devices = transactions.knownDevices(caller.owner(), input.customerId())
            .orElseThrow(() -> new UseCaseError(UNKNOWN_FIXTURE, "This synthetic customer is unavailable."));
        var acceptedAt = time.now();
        String id = ids.next();
        var candidate = new Candidate(id, acceptedAt.toString(), acceptedAt.toEpochMilli(), caller, input,
            devices.contains(input.deviceId()), SubmissionRules.RULE_VERSION, keyHash, requestHash, trace);
        try {
            transactions.accept(candidate);
        } catch (TransactionPersistence.WriteUncertain uncertain) {
            return transactions.findIdempotency(caller.owner(), keyHash)
                .map(record -> replay(record, requestHash))
                .orElseThrow(() -> new UseCaseError(UNAVAILABLE,
                    "Submission outcome is unavailable. Retry using the same Idempotency-Key.", uncertain));
        }
        return new Submission(Accepted.of(id, acceptedAt.toString()), false);
    }

    private static Submission replay(IdempotencyRecord record, String requestHash) {
        if (!record.requestHash().equals(requestHash)) {
            throw new UseCaseError(IDEMPOTENCY_CONFLICT, "This Idempotency-Key belongs to another submission.");
        }
        return new Submission(record.accepted(), true);
    }

    @Override
    public Transaction get(Caller caller, String id) {
        return transactions.find(id)
            .filter(entry -> caller.analyst() || caller.owner().equals(entry.owner()))
            .orElseThrow(TransactionService::notFound).transaction();
    }

    @Override
    public Page<Transaction> list(Caller caller, int limit, String cursor) {
        String scope = "transactions";
        var result = transactions.list(caller.owner(), limit, cursors.decode(cursor, caller.owner(), scope));
        return new Page<>(result.items(), cursors.encode(result.next(), caller.owner(), scope));
    }

    @Override
    public Page<Alert> alerts(Caller caller, AlertView view, int limit, String cursor) {
        requireAnalyst(caller);
        String scope = "alerts/" + view.value();
        var result = decisions.alerts(view, limit, cursors.decode(cursor, caller.owner(), scope));
        return new Page<>(result.items(), cursors.encode(result.next(), caller.owner(), scope));
    }

    @Override
    public Transaction review(Caller caller, String id, ReviewInput review, Trace trace) {
        requireAnalyst(caller);
        if (review == null || review.action() == null || review.reasonCode() == null) {
            throw new UseCaseError(INVALID_REQUEST, "Provide a review action and reason code.");
        }
        return decisions.review(id, caller, review, time.now().toString(), trace).orElseGet(() -> {
            transactions.find(id).orElseThrow(TransactionService::notFound);
            throw new UseCaseError(REVIEW_STATE_CONFLICT, "The transaction cannot be reviewed in its current state.");
        });
    }

    private static UseCaseError notFound() {
        return new UseCaseError(NOT_FOUND, "Transaction was not found.");
    }

    private static void requireAnalyst(Caller caller) {
        if (!caller.analyst()) {
            throw new UseCaseError(FORBIDDEN, "Analyst access is required.");
        }
    }
}
