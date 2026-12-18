package dev.fraud.transaction.adapter.in.lambda;

import com.fasterxml.jackson.databind.JsonNode;
import dev.fraud.transaction.adapter.in.Api;
import dev.fraud.transaction.application.port.in.Transactions;
import dev.fraud.transaction.domain.model.Models.Page;
import org.junit.jupiter.api.Test;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.util.List;
import java.util.Map;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.*;
import static org.mockito.Mockito.*;

class TransactionHandlerTest {
    private static final String ISSUER = "https://cognito-idp.us-east-1.amazonaws.com/us-east-1_test";
    private final Transactions transactions = mock(Transactions.class);
    private final TransactionHandler handler = new TransactionHandler(new Api(transactions), ISSUER);

    @Test
    void requiresAnAccessTokenFromTheConfiguredIssuerAndScope() throws Exception {
        JsonNode result = call("/transactions", Map.of("iss", ISSUER, "sub", "synthetic", "token_use", "id"));
        assertEquals(401, result.path("statusCode").asInt());
        verifyNoInteractions(transactions);
    }

    @Test
    void readsApiGatewayV2ClaimsAndReturnsTheRequiredNullPaginationCursor() throws Exception {
        when(transactions.list(any(), eq(20), isNull())).thenReturn(new Page<>(List.of(), null));
        JsonNode result = call("/transactions", Map.of("iss", ISSUER, "sub", "synthetic", "token_use", "access",
            "scope", "openid fraud-api/access"));
        assertEquals(200, result.path("statusCode").asInt());
        var data = Api.JSON.readTree(result.path("body").asText());
        assertTrue(data.path("nextCursor").isNull());
        assertTrue(data.path("items").isArray());
    }

    private JsonNode call(String route, Map<String, String> claims) throws Exception {
        byte[] event = Api.JSON.writeValueAsBytes(Map.of("rawPath", route, "requestContext", Map.of(
            "http", Map.of("method", "GET"), "authorizer", Map.of("jwt", Map.of("claims", claims)))));
        var output = new ByteArrayOutputStream();
        handler.handleRequest(new ByteArrayInputStream(event), output, null);
        return Api.JSON.readTree(output.toByteArray());
    }
}
