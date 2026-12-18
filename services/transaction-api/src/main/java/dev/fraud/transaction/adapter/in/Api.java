package dev.fraud.transaction.adapter.in;

import com.fasterxml.jackson.annotation.JsonInclude;
import com.fasterxml.jackson.databind.DeserializationFeature;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.json.JsonMapper;
import com.fasterxml.jackson.core.StreamReadFeature;
import dev.fraud.transaction.application.port.in.Transactions;
import dev.fraud.transaction.application.usecase.UseCaseError;
import dev.fraud.transaction.domain.model.Models.*;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.SpanContext;
import software.amazon.awssdk.core.exception.SdkException;

import java.io.IOException;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

public final class Api {
    public static final int MAX_BODY_BYTES = 8_192;
    private static final Set<String> TRANSACTION_FIELDS = Set.of(
        "customerId", "amountMinor", "currency", "country", "merchantId", "deviceId");
    private static final Set<String> REVIEW_FIELDS = Set.of("action", "reasonCode");
    public static final ObjectMapper JSON = JsonMapper.builder()
        .enable(StreamReadFeature.STRICT_DUPLICATE_DETECTION)
        .enable(DeserializationFeature.FAIL_ON_TRAILING_TOKENS)
        .enable(DeserializationFeature.USE_BIG_DECIMAL_FOR_FLOATS)
        .addMixIn(Transaction.class, OptionalFields.class)
        .build();

    @JsonInclude(JsonInclude.Include.NON_NULL)
    private interface OptionalFields {}

    private final Transactions transactions;

    public Api(Transactions transactions) {
        this.transactions = transactions;
    }

    public record InputRequest(String method, String path, Map<String, String> headers,
                               Map<String, String> query, byte[] body, Caller caller, String gatewayRequestId) {}

    public record Output(int status, Map<String, String> headers, String body) {}

    public Output handle(InputRequest request) {
        String correlation = correlation(request.headers().get("x-correlation-id"));
        long started = System.nanoTime();
        Output result;
        try {
            result = route(request, correlation);
        } catch (UseCaseError failure) {
            result = switch (failure.kind()) {
                case INVALID_REQUEST -> problem(400, "invalid-request", failure.getMessage(), correlation);
                case INVALID_CURSOR -> problem(400, "invalid-cursor", failure.getMessage(), correlation);
                case FORBIDDEN -> problem(403, "forbidden", failure.getMessage(), correlation);
                case NOT_FOUND -> problem(404, "not-found", failure.getMessage(), correlation);
                case IDEMPOTENCY_CONFLICT -> problem(409, "idempotency-conflict", failure.getMessage(), correlation);
                case REVIEW_STATE_CONFLICT -> problem(409, "review-state-conflict", failure.getMessage(), correlation);
                case UNKNOWN_FIXTURE -> problem(422, "unknown-fixture", failure.getMessage(), correlation);
                case UNAVAILABLE -> problem(503, "unavailable", failure.getMessage(), correlation);
            };
        } catch (BadRequest failure) {
            result = problem(failure.status, failure.code, failure.getMessage(), correlation);
        } catch (IllegalArgumentException failure) {
            result = problem(400, "invalid-request", "Provide valid request fields.", correlation);
        } catch (SdkException failure) {
            result = problem(503, "unavailable", "Persistence is temporarily unavailable.", correlation);
        } catch (RuntimeException failure) {
            result = problem(500, "unexpected", "The request could not be completed.", correlation);
        }
        log(request, result.status(), correlation, (System.nanoTime() - started) / 1_000_000);
        if (result.status() == 409 && request.path().endsWith("/review")
            && System.getenv("AWS_LAMBDA_FUNCTION_NAME") != null) {
            System.out.println(json(Map.of("_aws", Map.of("Timestamp", System.currentTimeMillis(),
                "CloudWatchMetrics", java.util.List.of(Map.of("Namespace", "FraudDemo", "Dimensions", java.util.List.of(java.util.List.of()),
                    "Metrics", java.util.List.of(Map.of("Name", "ReviewConflicts", "Unit", "Count"))))), "ReviewConflicts", 1)));
        }
        return result;
    }

    private Output route(InputRequest request, String correlation) {
        String method = request.method();
        String path = request.path();
        if (method.equals("GET") && path.equals("/health")) {
            return success(200, Map.of("status", "UP"), Map.of(), correlation);
        }
        Caller caller = request.caller();
        if (caller == null) {
            return problem(401, "unauthorized", "An access token is required.", correlation);
        }
        if (path.equals("/transactions")) {
            if (method.equals("POST")) {
                var input = transactionInput(body(request, TRANSACTION_FIELDS));
                var submitted = transactions.submit(caller, input, request.headers().get("idempotency-key"), trace(correlation));
                return success(202, submitted.accepted(), Map.of("Location", submitted.accepted().statusUrl(),
                    "Idempotency-Replayed", Boolean.toString(submitted.replayed())), correlation);
            }
            if (method.equals("GET")) {
                return success(200, transactions.list(caller, limit(request.query()), request.query().get("cursor")),
                    Map.of(), correlation);
            }
        }
        if (method.equals("GET") && path.equals("/alerts")) {
            var view = switch (request.query().getOrDefault("view", "open-review")) {
                case "open-review" -> AlertView.OPEN_REVIEW;
                case "review" -> AlertView.REVIEW;
                case "rejected" -> AlertView.REJECTED;
                default -> throw new IllegalArgumentException("invalid alert view");
            };
            return success(200, transactions.alerts(caller, view, limit(request.query()), request.query().get("cursor")),
                Map.of(), correlation);
        }
        if (path.startsWith("/transactions/")) {
            var relative = path.substring("/transactions/".length());
            if (!relative.contains("/") && method.equals("GET")) {
                return success(200, transactions.get(caller, transactionId(relative)), Map.of(), correlation);
            }
            if (relative.endsWith("/review") && method.equals("POST")) {
                if (!caller.analyst()) {
                    return problem(403, "forbidden", "Analyst access is required.", correlation);
                }
                String id = transactionId(relative.substring(0, relative.length() - "/review".length()));
                var review = body(request, REVIEW_FIELDS);
                var input = new ReviewInput(ReviewAction.valueOf(text(review, "action")),
                    ReviewReason.valueOf(text(review, "reasonCode")));
                return success(200, transactions.review(caller, id, input, trace(correlation)), Map.of(), correlation);
            }
        }
        return problem(404, "not-found", "This route was not found.", correlation);
    }

    private static JsonNode body(InputRequest request, Set<String> expected) {
        String contentType = request.headers().getOrDefault("content-type", "").split(";", 2)[0].trim();
        if (!contentType.equalsIgnoreCase("application/json")) {
            throw new BadRequest(415, "unsupported-content-type", "Use application/json.");
        }
        if (request.body().length == 0 || request.body().length > MAX_BODY_BYTES) {
            throw new BadRequest(400, "invalid-request", "Provide a JSON body of up to 8,192 bytes.");
        }
        try {
            JsonNode object = JSON.readTree(request.body());
            if (object == null || !object.isObject()) throw new IllegalArgumentException();
            var fields = new HashSet<String>();
            object.fieldNames().forEachRemaining(fields::add);
            if (!fields.equals(expected)) throw new IllegalArgumentException();
            return object;
        } catch (IOException invalid) {
            throw new IllegalArgumentException("invalid JSON", invalid);
        }
    }

    private static Input transactionInput(JsonNode object) {
        var amount = object.path("amountMinor");
        if (!amount.isNumber()) throw new IllegalArgumentException();
        long minorUnits;
        try {
            minorUnits = amount.decimalValue().longValueExact();
        } catch (ArithmeticException invalid) {
            throw new IllegalArgumentException("invalid minor units", invalid);
        }
        return new Input(text(object, "customerId"), minorUnits, text(object, "currency"),
            text(object, "country"), text(object, "merchantId"), text(object, "deviceId"));
    }

    private static String text(JsonNode object, String field) {
        var value = object.path(field);
        if (!value.isTextual()) throw new IllegalArgumentException();
        return value.textValue();
    }

    private static int limit(Map<String, String> query) {
        int limit = Integer.parseInt(query.getOrDefault("limit", "20"));
        if (limit < 1 || limit > 50) throw new IllegalArgumentException();
        return limit;
    }

    private static String transactionId(String value) {
        String canonical = UUID.fromString(value).toString();
        if (!canonical.equals(value)) throw new IllegalArgumentException();
        return canonical;
    }

    public static String correlation(String value) {
        try {
            if (value != null) return transactionId(value.toLowerCase(Locale.ROOT));
        } catch (IllegalArgumentException ignored) {
            // A generated ID keeps invalid header contents out of logs and events.
        }
        return UUID.randomUUID().toString();
    }

    private static Trace trace(String correlation) {
        SpanContext context = Span.current().getSpanContext();
        String parent = context.isValid()
            ? "00-" + context.getTraceId() + "-" + context.getSpanId() + "-" + context.getTraceFlags().asHex() : "";
        return new Trace(correlation, parent);
    }

    private static Output success(int status, Object result, Map<String, String> headers, String correlation) {
        Map<String, String> response = new HashMap<>(headers);
        response.put("Content-Type", "application/json");
        response.put("X-Correlation-Id", correlation);
        response.put("Cache-Control", "no-store");
        return new Output(status, response, json(result));
    }

    public static Output problem(int status, String type, String detail, String correlation) {
        String title = switch (status) {
            case 400 -> "Bad Request";
            case 401 -> "Unauthorized";
            case 403 -> "Forbidden";
            case 404 -> "Not Found";
            case 409 -> "Conflict";
            case 415 -> "Unsupported Media Type";
            case 422 -> "Unprocessable Content";
            case 503 -> "Service Unavailable";
            default -> "Internal Server Error";
        };
        return new Output(status, Map.of("Content-Type", "application/problem+json", "X-Correlation-Id", correlation,
            "Cache-Control", "no-store"), json(Map.of("type", "urn:fraud-demo:problem:" + type,
                "title", title, "status", status, "detail", detail, "correlationId", correlation)));
    }

    private static void log(InputRequest input, int status, String correlation, long elapsedMs) {
        String route = switch (input.path()) {
            case "/transactions", "/health", "/alerts" -> input.path();
            default -> input.path().startsWith("/transactions/")
                ? (input.path().endsWith("/review") ? "/transactions/{id}/review" : "/transactions/{id}") : "unknown";
        };
        var context = Span.current().getSpanContext();
        System.out.println(json(Map.of("event", "http_request", "route", route, "status", status,
            "correlationId", correlation, "durationMs", elapsedMs, "gatewayRequestId",
            input.gatewayRequestId() == null ? "" : input.gatewayRequestId(),
            "traceId", context.isValid() ? context.getTraceId() : "")));
    }

    private static String json(Object value) {
        try {
            return JSON.writeValueAsString(value);
        } catch (IOException failed) {
            throw new IllegalStateException("response serialization failed", failed);
        }
    }

    private static final class BadRequest extends RuntimeException {
        private final int status;
        private final String code;

        private BadRequest(int status, String code, String message) {
            super(message);
            this.status = status;
            this.code = code;
        }
    }
}
