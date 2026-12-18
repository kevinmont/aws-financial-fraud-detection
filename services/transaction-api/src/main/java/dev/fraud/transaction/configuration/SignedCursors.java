package dev.fraud.transaction.configuration;

import dev.fraud.transaction.application.port.out.Cursors;
import dev.fraud.transaction.application.port.out.TimeSource;
import dev.fraud.transaction.application.usecase.UseCaseError;
import dev.fraud.transaction.domain.model.Models.Position;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.Base64;
import java.util.function.Supplier;

final class SignedCursors implements Cursors {
    private final TimeSource clock;
    private final Supplier<byte[]> keySource;
    private volatile byte[] key;

    SignedCursors(TimeSource clock, Supplier<byte[]> keySource) {
        this.clock = clock;
        this.keySource = keySource;
    }

    @Override
    public Position decode(String token, String caller, String scope) {
        if (token == null) return null;
        if (token.isEmpty() || token.length() > 2048) throw invalid();
        try {
            String[] segments = token.split("\\.", -1);
            if (segments.length != 2) throw invalid();
            var codec = Base64.getUrlDecoder();
            byte[] payload = codec.decode(segments[0]);
            if (!MessageDigest.isEqual(sign(payload), codec.decode(segments[1]))) throw invalid();
            try (var input = new DataInputStream(new ByteArrayInputStream(payload))) {
                if (input.readByte() != 1 || input.readLong() <= clock.now().getEpochSecond()
                    || !input.readUTF().equals(caller) || !input.readUTF().equals(scope)) throw invalid();
                var result = new Position(input.readUTF(), input.readUTF(), input.readUTF(), input.readUTF());
                if (input.available() != 0) throw invalid();
                return result;
            }
        } catch (IOException | IllegalArgumentException invalid) {
            throw invalid();
        }
    }

    @Override
    public String encode(Position position, String caller, String scope) {
        if (position == null) return null;
        var buffer = new ByteArrayOutputStream();
        try (var output = new DataOutputStream(buffer)) {
            output.writeByte(1);
            output.writeLong(clock.now().getEpochSecond() + 900);
            for (String value : new String[]{caller, scope, position.pk(), position.sk(), position.partition(), position.order()}) {
                output.writeUTF(value);
            }
        } catch (IOException failed) {
            throw new IllegalStateException("cursor serialization failed", failed);
        }
        byte[] content = buffer.toByteArray();
        var encoder = Base64.getUrlEncoder().withoutPadding();
        return encoder.encodeToString(content) + "." + encoder.encodeToString(sign(content));
    }

    private byte[] sign(byte[] payload) {
        try {
            var signer = Mac.getInstance("HmacSHA256");
            signer.init(new SecretKeySpec(signingKey(), "HmacSHA256"));
            return signer.doFinal(payload);
        } catch (GeneralSecurityException failed) {
            throw new IllegalStateException("cursor signing failed", failed);
        }
    }

    private synchronized byte[] signingKey() {
        if (key == null) {
            byte[] configured = keySource.get();
            if (configured.length < 32) throw new IllegalStateException("cursor signing key is too short");
            key = configured.clone();
        }
        return key;
    }

    private static UseCaseError invalid() {
        return new UseCaseError(UseCaseError.Kind.INVALID_CURSOR, "This cursor is invalid or expired. Start a new page.");
    }
}
