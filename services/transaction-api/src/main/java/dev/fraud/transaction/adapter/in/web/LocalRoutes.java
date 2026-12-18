package dev.fraud.transaction.adapter.in.web;

import dev.fraud.transaction.adapter.in.Api;
import dev.fraud.transaction.domain.model.Models.Caller;
import dev.fraud.transaction.domain.service.RequestIdentity;
import jakarta.servlet.http.HttpServletRequest;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Collections;
import java.util.HashMap;
import java.util.Locale;

@RestController
public final class LocalRoutes {
    private static final Caller LOCAL = new Caller(RequestIdentity.owner("urn:fraud-demo:local", "local-analyst"), true);
    private final Api api;

    public LocalRoutes(Api api) {
        this.api = api;
    }

    @RequestMapping({"/health", "/transactions", "/transactions/{id}", "/transactions/{id}/review", "/alerts"})
    public ResponseEntity<byte[]> handle(HttpServletRequest request) throws IOException {
        var headers = new HashMap<String, String>();
        for (String header : Collections.list(request.getHeaderNames())) {
            headers.put(header.toLowerCase(Locale.ROOT), request.getHeader(header));
        }
        var query = new HashMap<String, String>();
        request.getParameterMap().forEach((name, values) -> query.put(name, values[0]));
        var result = api.handle(new Api.InputRequest(request.getMethod(), request.getRequestURI(), headers, query,
            request.getInputStream().readNBytes(Api.MAX_BODY_BYTES + 1), LOCAL, null));
        var response = ResponseEntity.status(result.status());
        result.headers().forEach(response::header);
        return response.body(result.body().getBytes(StandardCharsets.UTF_8));
    }
}
