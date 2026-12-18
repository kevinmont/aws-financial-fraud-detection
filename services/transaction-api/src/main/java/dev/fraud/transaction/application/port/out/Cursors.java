package dev.fraud.transaction.application.port.out;

import dev.fraud.transaction.domain.model.Models.Position;

public interface Cursors {
    Position decode(String token, String caller, String scope);
    String encode(Position position, String caller, String scope);
}
