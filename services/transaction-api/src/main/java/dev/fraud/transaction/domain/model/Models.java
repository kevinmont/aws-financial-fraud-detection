package dev.fraud.transaction.domain.model;

import java.util.List;

public final class Models {
    private Models() {}

    public record Caller(String owner, boolean analyst) {}

    public record Input(String customerId, long amountMinor, String currency, String country,
                        String merchantId, String deviceId) {}

    public enum Status { PENDING, APPROVED, REVIEW, REJECTED }

    public enum ReviewAction {
        APPROVE(Status.APPROVED), REJECT(Status.REJECTED);
        private final Status status;
        ReviewAction(Status status) { this.status = status; }
        public Status status() { return status; }
    }

    public enum ReviewReason {
        SYNTHETIC_ACTIVITY_CONFIRMED, SYNTHETIC_RISK_CONFIRMED, INSUFFICIENT_EVIDENCE
    }

    public record ReviewInput(ReviewAction action, ReviewReason reasonCode) {}

    public record Accepted(String transactionId, String submittedAt, String statusUrl) {
        public static Accepted of(String id, String submittedAt) {
            return new Accepted(id, submittedAt, "/transactions/" + id);
        }
    }

    public record Submission(Accepted accepted, boolean replayed) {}

    public record Decision(String decisionId, Status outcome, String ruleVersion, int score,
                           List<String> triggeredRules, String evaluatedAt) {}

    public record ManualReview(ReviewAction action, ReviewReason reasonCode, String reviewedAt) {}

    public record Transaction(String transactionId, String submittedAt, Input transaction, Status status,
                              int version, Decision decision, ManualReview manualReview) {}

    public record OwnedTransaction(String owner, Transaction transaction) {}

    public record Alert(String transactionId, String decisionId, Status outcome, int score, String evaluatedAt) {}

    public enum AlertView {
        OPEN_REVIEW("open-review", "REVIEW#OPEN"),
        REVIEW("review", "ALERT#REVIEW"),
        REJECTED("rejected", "ALERT#REJECTED");

        private final String value;
        private final String partition;

        AlertView(String value, String partition) {
            this.value = value;
            this.partition = partition;
        }

        public String value() { return value; }
        public String partition() { return partition; }
    }

    public record Page<T>(List<T> items, String nextCursor) {}

    public record Trace(String correlationId, String traceparent) {}

    public record Candidate(String transactionId, String submittedAt, long acceptedEpochMs,
                            Caller caller, Input input, boolean deviceKnown, String ruleVersion,
                            String keyHash, String requestHash, Trace trace) {}

    public record IdempotencyRecord(String requestHash, Accepted accepted) {}

    public record Position(String pk, String sk, String partition, String order) {}

    public record Items<T>(List<T> items, Position next) {}
}
