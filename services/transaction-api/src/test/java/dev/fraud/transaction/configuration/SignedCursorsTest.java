package dev.fraud.transaction.configuration;

import dev.fraud.transaction.application.usecase.UseCaseError;
import dev.fraud.transaction.domain.model.Models.Position;
import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.util.concurrent.atomic.AtomicReference;

import static org.junit.jupiter.api.Assertions.*;

class SignedCursorsTest {
    @Test
    void bindsCursorToIdentityViewAndExpiry() {
        var clock = new AtomicReference<>(Instant.parse("2026-12-17T15:00:00Z"));
        var cursors = new SignedCursors(clock::get, () -> new byte[32]);
        var position = new Position("TX#id", "TX", "REVIEW#OPEN", "DECISION#1");
        String token = cursors.encode(position, "owner", "alerts/open-review");
        assertEquals(position, cursors.decode(token, "owner", "alerts/open-review"));
        assertThrows(UseCaseError.class, () -> cursors.decode(token, "another-owner", "alerts/open-review"));
        assertThrows(UseCaseError.class, () -> cursors.decode(token, "owner", "alerts/rejected"));
        assertThrows(UseCaseError.class, () -> cursors.decode("Z" + token.substring(1), "owner", "alerts/open-review"));
        clock.updateAndGet(time -> time.plusSeconds(900));
        assertThrows(UseCaseError.class, () -> cursors.decode(token, "owner", "alerts/open-review"));
    }
}
