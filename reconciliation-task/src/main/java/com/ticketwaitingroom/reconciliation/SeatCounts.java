package com.ticketwaitingroom.reconciliation;

import com.ticketwaitingroom.common.inventory.SeatTableSchema;
import lombok.RequiredArgsConstructor;
import software.amazon.awssdk.services.dynamodb.DynamoDbClient;
import software.amazon.awssdk.services.dynamodb.model.AttributeValue;
import software.amazon.awssdk.services.dynamodb.model.QueryRequest;
import software.amazon.awssdk.services.dynamodb.model.QueryResponse;
import software.amazon.awssdk.services.dynamodb.model.Select;

import java.util.Map;

/**
 * The seat table's side of the invariant: how many of an event's seats are SOLD. A strongly
 * consistent count, paged through, so a session's last confirm is never missed. The task role
 * may Query this table and nothing else (D12).
 */
@RequiredArgsConstructor
final class SeatCounts {

    private final DynamoDbClient dynamo;
    private final String table;

    long sold(String eventId) {
        QueryRequest request = QueryRequest.builder()
                .tableName(table)
                .keyConditionExpression("#pk = :pk")
                .filterExpression("#status = :sold")
                .expressionAttributeNames(Map.of("#pk", SeatTableSchema.ATTR_PK, "#status", SeatTableSchema.ATTR_STATUS))
                .expressionAttributeValues(Map.of(
                        ":pk", AttributeValue.fromS(SeatTableSchema.pk(eventId)),
                        ":sold", AttributeValue.fromS(SeatTableSchema.STATUS_SOLD)))
                .select(Select.COUNT)
                .consistentRead(true)
                .build();
        return dynamo.queryPaginator(request).stream().mapToLong(QueryResponse::count).sum();
    }
}
