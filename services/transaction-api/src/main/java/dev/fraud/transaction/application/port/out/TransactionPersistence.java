package dev.fraud.transaction.application.port.out;

import dev.fraud.transaction.domain.model.Models.*;

import java.util.Optional;
import java.util.Set;

public interface TransactionPersistence {
    Optional<IdempotencyRecord> findIdempotency(String owner, String keyHash);
    Optional<Set<String>> knownDevices(String owner, String customerId);
    void accept(Candidate candidate);
    Optional<OwnedTransaction> find(String transactionId);
    Items<Transaction> list(String owner, int limit, Position position);

    final class WriteUncertain extends RuntimeException {
        public WriteUncertain(Throwable cause) { super(cause); }
    }
}
