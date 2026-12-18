package dev.fraud.transaction.configuration;

import dev.fraud.transaction.adapter.in.Api;
import dev.fraud.transaction.adapter.out.dynamodb.DynamoRepository;
import dev.fraud.transaction.application.port.out.TimeSource;
import dev.fraud.transaction.application.usecase.TransactionService;
import software.amazon.awssdk.auth.credentials.AwsBasicCredentials;
import software.amazon.awssdk.auth.credentials.StaticCredentialsProvider;
import software.amazon.awssdk.http.urlconnection.UrlConnectionHttpClient;
import software.amazon.awssdk.regions.Region;
import software.amazon.awssdk.services.dynamodb.DynamoDbClient;
import software.amazon.awssdk.services.ssm.SsmClient;

import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.time.Instant;
import java.util.Base64;
import java.util.Set;
import java.util.UUID;
import java.util.function.Supplier;

public final class RuntimeWiring {
    private RuntimeWiring() {}

    public static Api local() {
        if (System.getenv("AWS_LAMBDA_FUNCTION_NAME") != null) throw new IllegalStateException("local runtime in Lambda");
        URI endpoint = URI.create(required("DYNAMODB_ENDPOINT"));
        if (!"http".equals(endpoint.getScheme()) || endpoint.getHost() == null
            || !Set.of("localstack", "127.0.0.1", "localhost").contains(endpoint.getHost())
            || endpoint.getUserInfo() != null || endpoint.getRawQuery() != null || endpoint.getRawFragment() != null) {
            throw new IllegalArgumentException("local runtime requires a loopback or Compose endpoint");
        }
        var client = DynamoDbClient.builder().httpClientBuilder(transport()).region(Region.US_EAST_1)
            .endpointOverride(endpoint).credentialsProvider(StaticCredentialsProvider.create(AwsBasicCredentials.create("test", "test")))
            .build();
        return service(client, () -> required("CURSOR_SIGNING_KEY").getBytes(StandardCharsets.UTF_8));
    }

    public static Api lambda() {
        if ("local".equals(System.getenv("SPRING_PROFILES_ACTIVE"))) throw new IllegalStateException("local profile in Lambda");
        var client = DynamoDbClient.builder().httpClientBuilder(transport()).region(Region.US_EAST_1).build();
        return service(client, () -> {
            try (var ssm = SsmClient.builder().httpClientBuilder(transport()).region(Region.US_EAST_1).build()) {
                var parameter = ssm.getParameter(request -> request.name(required("CURSOR_KEY_PARAMETER")).withDecryption(true));
                return Base64.getUrlDecoder().decode(parameter.parameter().value());
            }
        });
    }

    private static Api service(DynamoDbClient client, Supplier<byte[]> cursorKey) {
        var repository = new DynamoRepository(client, required("TABLE_NAME"));
        TimeSource clock = Instant::now;
        return new Api(new TransactionService(repository, repository, clock, () -> UUID.randomUUID().toString(),
            new SignedCursors(clock, cursorKey)));
    }

    private static UrlConnectionHttpClient.Builder transport() {
        return UrlConnectionHttpClient.builder().connectionTimeout(Duration.ofSeconds(2)).socketTimeout(Duration.ofSeconds(3));
    }

    public static String required(String environmentKey) {
        String value = System.getenv(environmentKey);
        if (value == null || value.isBlank()) throw new IllegalStateException("missing runtime setting " + environmentKey);
        return value;
    }
}
