package dev.fraud.transaction.application.usecase;

public final class UseCaseError extends RuntimeException {
    public enum Kind {
        INVALID_REQUEST, INVALID_CURSOR, FORBIDDEN, NOT_FOUND, IDEMPOTENCY_CONFLICT,
        REVIEW_STATE_CONFLICT, UNKNOWN_FIXTURE, UNAVAILABLE
    }

    private final Kind kind;

    public UseCaseError(Kind kind, String message) {
        super(message);
        this.kind = kind;
    }

    public UseCaseError(Kind kind, String message, Throwable cause) {
        super(message, cause);
        this.kind = kind;
    }

    public Kind kind() {
        return kind;
    }
}
