package dev.fraud.transaction.application;

import dev.fraud.transaction.application.port.out.Cursors;
import dev.fraud.transaction.application.port.out.RiskDecisions;
import dev.fraud.transaction.application.port.out.TransactionPersistence;
import dev.fraud.transaction.application.usecase.TransactionService;
import dev.fraud.transaction.application.usecase.UseCaseError;
import dev.fraud.transaction.domain.model.Models.*;
import dev.fraud.transaction.domain.service.RequestIdentity;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;

import java.time.Instant;
import java.util.Optional;
import java.util.Set;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.*;

class TransactionServiceTest {
    private static final String ID = "4858aa81-4eb2-4eaa-8faa-32ca28e70f45";
    private static final Instant NOW = Instant.parse("2026-12-17T15:00:00Z");
    private static final Caller OWNER = new Caller("owner", false);
    private static final Caller ANALYST = new Caller("analyst", true);
    private static final Input INPUT = new Input("cus-demo-001", 600_000, "USD", "US", "mrc-grocery", "dev-new-001");
    private static final Trace TRACE = new Trace("00087b67-b0bc-4c12-b67f-d21830c82c0e", "");
    private final TransactionPersistence store = mock(TransactionPersistence.class);
    private final RiskDecisions decisions = mock(RiskDecisions.class);
    private TransactionService service;

    @BeforeEach
    void configure() {
        service = new TransactionService(store, decisions, () -> NOW, () -> ID, mock(Cursors.class));
    }

    @Test
    void acceptsASyntheticPaymentAndFreezesTheRuleAndDeviceResult() {
        when(store.knownDevices("owner", INPUT.customerId())).thenReturn(Optional.of(Set.of("dev-known-001")));
        var result = service.submit(OWNER, INPUT, "attempt-1", TRACE);
        assertFalse(result.replayed());
        assertEquals(ID, result.accepted().transactionId());
        var write = ArgumentCaptor.forClass(Candidate.class);
        verify(store).accept(write.capture());
        assertFalse(write.getValue().deviceKnown());
        assertEquals("demo-v1", write.getValue().ruleVersion());
        assertEquals(NOW.toEpochMilli(), write.getValue().acceptedEpochMs());
    }

    @Test
    void replaysEquivalentRequestsAndRejectsAConflictingPayload() {
        var accepted = Accepted.of(ID, NOW.toString());
        when(store.findIdempotency(eq("owner"), any())).thenReturn(Optional.of(
            new IdempotencyRecord(RequestIdentity.payload(INPUT), accepted)));
        assertEquals(new Submission(accepted, true), service.submit(OWNER, INPUT, "attempt-1", TRACE));
        var changed = new Input(INPUT.customerId(), 600_001, "USD", "US", "mrc-grocery", "dev-new-001");
        assertEquals(UseCaseError.Kind.IDEMPOTENCY_CONFLICT,
            assertThrows(UseCaseError.class, () -> service.submit(OWNER, changed, "attempt-1", TRACE)).kind());
        verify(store, never()).accept(any());
        verify(store, never()).knownDevices(any(), any());
    }

    @Test
    void resolvesAnAmbiguousWriteFromTheCallerScopedRecord() {
        var accepted = Accepted.of(ID, NOW.toString());
        when(store.findIdempotency(eq("owner"), any())).thenReturn(Optional.empty()).thenReturn(Optional.of(
            new IdempotencyRecord(RequestIdentity.payload(INPUT), accepted)));
        when(store.knownDevices("owner", INPUT.customerId())).thenReturn(Optional.of(Set.of()));
        doThrow(new TransactionPersistence.WriteUncertain(new RuntimeException())).when(store).accept(any());
        assertEquals(new Submission(accepted, true), service.submit(OWNER, INPUT, "uncertain-1", TRACE));
    }

    @Test
    void protectsAnotherOwnersTransactionAndTheAnalystReview() {
        var transaction = new Transaction(ID, NOW.toString(), INPUT, Status.REVIEW, 2, null, null);
        when(store.find(ID)).thenReturn(Optional.of(new OwnedTransaction("other-owner", transaction)));
        assertEquals(UseCaseError.Kind.NOT_FOUND,
            assertThrows(UseCaseError.class, () -> service.get(OWNER, ID)).kind());
        assertEquals(transaction, service.get(ANALYST, ID));
        var input = new ReviewInput(ReviewAction.APPROVE, ReviewReason.SYNTHETIC_ACTIVITY_CONFIRMED);
        assertEquals(UseCaseError.Kind.FORBIDDEN,
            assertThrows(UseCaseError.class, () -> service.review(OWNER, ID, input, TRACE)).kind());
        assertEquals(UseCaseError.Kind.REVIEW_STATE_CONFLICT,
            assertThrows(UseCaseError.class, () -> service.review(ANALYST, ID, input, TRACE)).kind());
    }

    @Test
    void rejectsInvalidCurrencyAndOpaqueKeyWithoutTouchingStorage() {
        var invalid = new Input(INPUT.customerId(), 1, "EUR", INPUT.country(), INPUT.merchantId(), INPUT.deviceId());
        assertThrows(UseCaseError.class, () -> service.submit(OWNER, invalid, "valid", TRACE));
        assertThrows(UseCaseError.class, () -> service.submit(OWNER, INPUT, "invalid key", TRACE));
        verifyNoInteractions(store, decisions);
    }
}
