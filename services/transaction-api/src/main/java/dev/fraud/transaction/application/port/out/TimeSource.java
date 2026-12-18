package dev.fraud.transaction.application.port.out;

import java.time.Instant;

@FunctionalInterface
public interface TimeSource {
    Instant now();
}
