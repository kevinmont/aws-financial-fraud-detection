package dev.fraud.transaction.domain.service;

import dev.fraud.transaction.domain.model.Models.Input;

import java.util.Set;
import java.util.regex.Pattern;

public final class SubmissionRules {
    public static final String RULE_VERSION = "demo-v1";
    private static final Set<String> COUNTRIES = Set.of("US", "CA", "ZZ");
    private static final Set<String> MERCHANTS = Set.of("mrc-grocery", "mrc-digital-assets");
    private static final Pattern FIXTURE = Pattern.compile("[a-z][a-z0-9-]{2,47}");
    private static final Pattern IDEMPOTENCY_KEY = Pattern.compile("[A-Za-z0-9._~-]{1,128}");

    private SubmissionRules() {}

    public static boolean valid(Input input) {
        return input != null && fixtureId(input.customerId()) && fixtureId(input.deviceId())
            && input.amountMinor() > 0 && input.amountMinor() <= 100_000_000
            && "USD".equals(input.currency()) && input.country() != null && COUNTRIES.contains(input.country())
            && input.merchantId() != null && MERCHANTS.contains(input.merchantId());
    }

    public static boolean validIdempotencyKey(String key) {
        return key != null && IDEMPOTENCY_KEY.matcher(key).matches();
    }

    private static boolean fixtureId(String value) {
        return value != null && FIXTURE.matcher(value).matches();
    }
}
