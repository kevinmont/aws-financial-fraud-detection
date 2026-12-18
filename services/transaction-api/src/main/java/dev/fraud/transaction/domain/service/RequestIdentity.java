package dev.fraud.transaction.domain.service;

import dev.fraud.transaction.domain.model.Models.Input;

import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;

public final class RequestIdentity {
    private RequestIdentity() {}

    public static String owner(String issuer, String subject) {
        return hashFields(issuer, subject);
    }

    public static String payload(Input input) {
        return hashFields("request-v1", input.customerId(), Long.toString(input.amountMinor()), input.currency(),
            input.country(), input.merchantId(), input.deviceId());
    }

    public static String idempotencyKey(String key) {
        return HexFormat.of().formatHex(digest().digest(key.getBytes(StandardCharsets.UTF_8)));
    }

    private static String hashFields(String... fields) {
        var digest = digest();
        for (String field : fields) {
            byte[] bytes = field.getBytes(StandardCharsets.UTF_8);
            digest.update(ByteBuffer.allocate(Integer.BYTES).putInt(bytes.length).array());
            digest.update(bytes);
        }
        return HexFormat.of().formatHex(digest.digest());
    }

    private static MessageDigest digest() {
        try {
            return MessageDigest.getInstance("SHA-256");
        } catch (NoSuchAlgorithmException impossible) {
            throw new IllegalStateException("SHA-256 unavailable", impossible);
        }
    }
}
