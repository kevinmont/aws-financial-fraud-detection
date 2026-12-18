package dev.fraud.transaction.adapter.in.lambda;

import com.amazonaws.services.lambda.runtime.Context;
import com.amazonaws.services.lambda.runtime.RequestStreamHandler;
import com.fasterxml.jackson.databind.JsonNode;
import dev.fraud.transaction.adapter.in.Api;
import dev.fraud.transaction.configuration.RuntimeWiring;
import dev.fraud.transaction.domain.model.Models.Caller;
import dev.fraud.transaction.domain.service.RequestIdentity;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Base64;
import java.util.HashMap;
import java.util.Locale;
import java.util.Map;

public final class TransactionHandler implements RequestStreamHandler {
    private final Api api;
    private final String issuer;

    public TransactionHandler() {
        this(RuntimeWiring.lambda(), RuntimeWiring.required("COGNITO_ISSUER"));
    }

    TransactionHandler(Api api, String issuer) {
        this.api = api;
        this.issuer = issuer;
    }

    @Override
    public void handleRequest(InputStream input, OutputStream output, Context context) throws IOException {
        Api.Output result;
        try {
            byte[] content = input.readNBytes(65_537);
            if (content.length > 65_536) throw new IllegalArgumentException("oversize event");
            JsonNode event = Api.JSON.readTree(content);
            if (event == null || !event.isObject()) throw new IllegalArgumentException("invalid HTTP API event");
            JsonNode request = event.path("requestContext");
            JsonNode jwt = request.path("authorizer").path("jwt");
            String textBody = event.path("body").asText("");
            byte[] body = event.path("isBase64Encoded").asBoolean(false)
                ? Base64.getDecoder().decode(textBody) : textBody.getBytes(StandardCharsets.UTF_8);
            var headers = new HashMap<String, String>();
            event.path("headers").properties().forEach(entry ->
                headers.put(entry.getKey().toLowerCase(Locale.ROOT), entry.getValue().asText()));
            var query = new HashMap<String, String>();
            event.path("queryStringParameters").properties().forEach(entry ->
                query.put(entry.getKey(), entry.getValue().asText()));
            result = api.handle(new Api.InputRequest(request.path("http").path("method").asText(""),
                event.path("rawPath").asText(""), headers, query, body, caller(jwt), request.path("requestId").asText("")));
        } catch (IOException | IllegalArgumentException invalid) {
            result = Api.problem(400, "invalid-request", "Provide a valid HTTP API request.", Api.correlation(null));
        }
        Api.JSON.writeValue(output, Map.of("statusCode", result.status(), "headers", result.headers(),
            "body", result.body(), "isBase64Encoded", false));
    }

    private Caller caller(JsonNode jwt) {
        JsonNode claims = jwt.path("claims");
        String subject = claims.path("sub").asText("");
        if (subject.isBlank() || !issuer.equals(claims.path("iss").asText())
            || !"access".equals(claims.path("token_use").asText())
            || !hasToken(jwt.path("scopes"), "fraud-api/access") && !hasToken(claims.path("scope"), "fraud-api/access")) {
            return null;
        }
        return new Caller(RequestIdentity.owner(issuer, subject), hasToken(claims.path("cognito:groups"), "analysts"));
    }

    private static boolean hasToken(JsonNode value, String expected) {
        if (value.isArray()) {
            for (JsonNode item : value) {
                if (item.isTextual() && item.textValue().equals(expected)) return true;
            }
            return false;
        }
        if (!value.isTextual()) return false;
        String text = value.textValue();
        if (text.startsWith("[") && text.endsWith("]")) text = text.substring(1, text.length() - 1);
        return Arrays.stream(text.split("[,\\s]+"))
            .map(token -> token.replaceAll("^\"|\"$", ""))
            .anyMatch(expected::equals);
    }
}
