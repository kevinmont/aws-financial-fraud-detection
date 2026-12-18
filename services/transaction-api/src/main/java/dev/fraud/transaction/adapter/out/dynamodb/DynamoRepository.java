package dev.fraud.transaction.adapter.out.dynamodb;

import dev.fraud.transaction.application.port.out.RiskDecisions;
import dev.fraud.transaction.application.port.out.TransactionPersistence;
import dev.fraud.transaction.application.usecase.UseCaseError;
import dev.fraud.transaction.domain.model.Models.*;
import software.amazon.awssdk.core.exception.SdkException;
import software.amazon.awssdk.services.dynamodb.DynamoDbClient;
import software.amazon.awssdk.services.dynamodb.model.*;

import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ThreadLocalRandom;
import java.util.concurrent.locks.LockSupport;
import java.util.stream.Collectors;

public final class DynamoRepository implements TransactionPersistence, RiskDecisions {
    private final DynamoDbClient client;
    private final String table;

    public DynamoRepository(DynamoDbClient client, String table) {
        this.client = client;
        this.table = table;
    }

    @Override
    public Optional<IdempotencyRecord> findIdempotency(String owner, String keyHash) {
        return get("OWNER#" + owner, "IDEMP#" + keyHash).map(item -> new IdempotencyRecord(
            text(item, "requestHash"), Accepted.of(text(item, "transactionId"), text(item, "submittedAt"))));
    }

    @Override
    public Optional<Set<String>> knownDevices(String owner, String customerId) {
        return get(customer(owner, customerId), "PROFILE").map(item -> {
            AttributeValue devices = item.get("knownDevices");
            if (devices == null) return Set.of();
            if (devices.hasSs()) return Set.copyOf(devices.ss());
            return devices.l().stream().map(AttributeValue::s).collect(Collectors.toUnmodifiableSet());
        });
    }

    @Override
    public void accept(Candidate candidate) {
        var input = candidate.input();
        String owner = candidate.caller().owner();
        String id = candidate.transactionId();
        String ordered = String.format(Locale.ROOT, "%013d#%s", candidate.acceptedEpochMs(), id);
        var transaction = new HashMap<>(key("TX#" + id, "TX"));
        transaction.putAll(Map.ofEntries(
            Map.entry("entityType", string("TX")), Map.entry("transactionId", string(id)),
            Map.entry("owner", string(owner)), Map.entry("customerId", string(input.customerId())),
            Map.entry("amountMinor", number(input.amountMinor())), Map.entry("currency", string(input.currency())),
            Map.entry("country", string(input.country())), Map.entry("merchantId", string(input.merchantId())),
            Map.entry("deviceId", string(input.deviceId())), Map.entry("submittedAt", string(candidate.submittedAt())),
            Map.entry("acceptedEpochMs", number(candidate.acceptedEpochMs())), Map.entry("ruleVersion", string(candidate.ruleVersion())),
            Map.entry("deviceKnown", AttributeValue.fromBool(candidate.deviceKnown())), Map.entry("status", string("PENDING")),
            Map.entry("version", number(1)), Map.entry("eventId", string(id + ":created:v1")),
            Map.entry("correlationId", string(candidate.trace().correlationId())),
            Map.entry("traceparent", string(candidate.trace().traceparent())),
            Map.entry("GSI1PK", string("OWNER#" + owner)), Map.entry("GSI1SK", string("TX#" + ordered))));

        var activity = new HashMap<>(key(customer(owner, input.customerId()), "ACT#" + ordered));
        activity.put("entityType", string("ACTIVITY"));
        activity.put("transactionId", string(id));
        var idempotency = new HashMap<>(key("OWNER#" + owner, "IDEMP#" + candidate.keyHash()));
        idempotency.putAll(Map.of("entityType", string("IDEMPOTENCY"), "transactionId", string(id),
            "requestHash", string(candidate.requestHash()), "submittedAt", string(candidate.submittedAt())));

        var write = TransactWriteItemsRequest.builder().clientRequestToken(id)
            .transactItems(insert(transaction), insert(activity), insert(idempotency)).build();
        for (int attempt = 0; ; attempt++) {
            try {
                client.transactWriteItems(write);
                return;
            } catch (TransactionCanceledException cancelled) {
                boolean concurrent = cancelled.cancellationReasons().stream().anyMatch(reason ->
                    "TransactionConflict".equals(reason.code()));
                if (!concurrent || attempt >= 4 || Thread.currentThread().isInterrupted()) {
                    throw new WriteUncertain(cancelled);
                }
                pause(attempt);
            } catch (SdkException uncertain) {
                throw new WriteUncertain(uncertain);
            }
        }
    }

    @Override
    public Optional<OwnedTransaction> find(String id) {
        return get("TX#" + id, "TX").map(item -> new OwnedTransaction(text(item, "owner"), transaction(item)));
    }

    @Override
    public Items<Transaction> list(String owner, int limit, Position position) {
        var page = index("GSI1", "OWNER#" + owner, limit, position);
        var records = hydrate(page.items());
        return new Items<>(records.stream().filter(item -> owner.equals(text(item, "owner")))
            .map(DynamoRepository::transaction).toList(), position(page.lastEvaluatedKey(), "GSI1"));
    }

    @Override
    public Items<Alert> alerts(AlertView view, int limit, Position position) {
        var page = index("GSI2", view.partition(), limit, position);
        var records = hydrate(page.items());
        List<Alert> alerts = records.stream().filter(item -> view.partition().equals(text(item, "GSI2PK")))
            .map(item -> {
                var decision = decision(view == AlertView.OPEN_REVIEW ? item.get("decision").m() : item);
                return new Alert(text(item, "transactionId"), decision.decisionId(), decision.outcome(),
                    decision.score(), decision.evaluatedAt());
            }).toList();
        return new Items<>(alerts, position(page.lastEvaluatedKey(), "GSI2"));
    }

    @Override
    public Optional<Transaction> review(String transactionId, Caller analyst, ReviewInput review,
                                        String reviewedAt, Trace trace) {
        var audit = AttributeValue.fromM(Map.of("action", string(review.action().name()),
            "reasonCode", string(review.reasonCode().name()), "reviewedAt", string(reviewedAt),
            "reviewer", string(analyst.owner()), "correlationId", string(trace.correlationId())));
        try {
            var response = client.updateItem(request -> request.tableName(table).key(key("TX#" + transactionId, "TX"))
                .conditionExpression("#status = :review AND #version = :expected")
                .updateExpression("SET #status = :status, #version = :next, manualReview = :audit REMOVE GSI2PK, GSI2SK")
                .expressionAttributeNames(Map.of("#status", "status", "#version", "version"))
                .expressionAttributeValues(Map.of(":review", string("REVIEW"), ":expected", number(2),
                    ":status", string(review.action().status().name()), ":next", number(3), ":audit", audit))
                .returnValues(ReturnValue.ALL_NEW));
            return Optional.of(transaction(response.attributes()));
        } catch (ConditionalCheckFailedException conflict) {
            return Optional.empty();
        }
    }

    private Optional<Map<String, AttributeValue>> get(String pk, String sk) {
        var result = client.getItem(request -> request.tableName(table).key(key(pk, sk)).consistentRead(true));
        return result.item().isEmpty() ? Optional.empty() : Optional.of(result.item());
    }

    private TransactWriteItem insert(Map<String, AttributeValue> record) {
        return TransactWriteItem.builder().put(put -> put.tableName(table).item(record)
            .conditionExpression("attribute_not_exists(PK)")).build();
    }

    private QueryResponse index(String index, String partition, int limit, Position position) {
        var query = QueryRequest.builder().tableName(table).indexName(index).scanIndexForward(false).limit(limit)
            .keyConditionExpression("#index = :partition").expressionAttributeNames(Map.of("#index", index + "PK"))
            .expressionAttributeValues(Map.of(":partition", string(partition)));
        if (position != null) {
            if (!partition.equals(position.partition())) throw new UseCaseError(UseCaseError.Kind.INVALID_CURSOR, "Cursor scope is invalid.");
            var start = new HashMap<>(key(position.pk(), position.sk()));
            start.put(index + "PK", string(position.partition()));
            start.put(index + "SK", string(position.order()));
            query.exclusiveStartKey(start);
        }
        return client.query(query.build());
    }

    private List<Map<String, AttributeValue>> hydrate(List<Map<String, AttributeValue>> keys) {
        if (keys.isEmpty()) return List.of();
        var order = keys.stream().map(item -> itemKey(item)).toList();
        Map<String, KeysAndAttributes> remaining = Map.of(table,
            KeysAndAttributes.builder().keys(order).consistentRead(true).build());
        var found = new HashMap<Map<String, AttributeValue>, Map<String, AttributeValue>>();
        for (int attempt = 0; !remaining.isEmpty(); attempt++) {
            var request = remaining;
            var result = client.batchGetItem(query -> query.requestItems(request));
            result.responses().getOrDefault(table, List.of()).forEach(item -> found.put(itemKey(item), item));
            remaining = result.unprocessedKeys();
            if (!remaining.isEmpty()) {
                if (attempt >= 3) throw new UseCaseError(UseCaseError.Kind.UNAVAILABLE, "Some list records could not be read. Retry the same page.");
                pause(attempt);
            }
        }
        return order.stream().map(found::get).filter(Objects::nonNull).toList();
    }

    private static Position position(Map<String, AttributeValue> key, String index) {
        return key.isEmpty() ? null : new Position(text(key, "PK"), text(key, "SK"),
            text(key, index + "PK"), text(key, index + "SK"));
    }

    private static Transaction transaction(Map<String, AttributeValue> item) {
        var input = new Input(text(item, "customerId"), Long.parseLong(item.get("amountMinor").n()),
            text(item, "currency"), text(item, "country"), text(item, "merchantId"), text(item, "deviceId"));
        var decision = item.containsKey("decision") ? decision(item.get("decision").m()) : null;
        ManualReview review = null;
        if (item.containsKey("manualReview")) {
            var audit = item.get("manualReview").m();
            review = new ManualReview(ReviewAction.valueOf(text(audit, "action")),
                ReviewReason.valueOf(text(audit, "reasonCode")), text(audit, "reviewedAt"));
        }
        return new Transaction(text(item, "transactionId"), text(item, "submittedAt"), input,
            Status.valueOf(text(item, "status")), Integer.parseInt(item.get("version").n()), decision, review);
    }

    private static Decision decision(Map<String, AttributeValue> item) {
        return new Decision(text(item, "decisionId"), Status.valueOf(text(item, "outcome")), text(item, "ruleVersion"),
            Integer.parseInt(item.get("score").n()), item.get("triggeredRules").l().stream().map(AttributeValue::s).toList(),
            text(item, "evaluatedAt"));
    }

    private static void pause(int attempt) {
        long milliseconds = (15L << attempt) + ThreadLocalRandom.current().nextLong(15);
        LockSupport.parkNanos(milliseconds * 1_000_000);
    }

    private static Map<String, AttributeValue> itemKey(Map<String, AttributeValue> item) {
        return Map.of("PK", item.get("PK"), "SK", item.get("SK"));
    }

    private static Map<String, AttributeValue> key(String pk, String sk) {
        return Map.of("PK", string(pk), "SK", string(sk));
    }

    private static String customer(String owner, String customer) {
        return "CUSTOMER#" + owner + "#" + customer;
    }

    private static String text(Map<String, AttributeValue> item, String name) {
        var value = item.get(name);
        return value == null ? null : value.s();
    }

    private static AttributeValue number(long value) {
        return AttributeValue.fromN(Long.toString(value));
    }

    private static AttributeValue string(String value) {
        return AttributeValue.fromS(value);
    }
}
