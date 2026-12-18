# ADR 0002 · Authoritative items and sparse indexes

**Status** · Proposed for architecture approval.

Store the transaction, idempotency record, activity record and decision in one DynamoDB table. Atomically create the first three records and pair the worker's state transition with the immutable decision insert. Use the table for strongly consistent state and idempotency reads. Distinct global secondary index keys support per-owner history, alerts and current review work. Validate current state after reading the review index and condition the write independently.

A single accepted request creates one durable work item. A repeated equivalent request returns its original identifier while the idempotency record is retained. Index propagation can briefly delay the appearance or removal of list entries. Velocity uses an indexed customer time window and can miss concurrently accepted activity that has yet to commit when read. A per-customer counter would offer a stronger serialization point at the cost of contention and a more complex time window. See [data model and failure semantics](../data-model.md).
