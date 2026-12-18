from datetime import UTC, datetime

from opentelemetry import trace
from opentelemetry.trace.propagation.tracecontext import TraceContextTextMapPropagator

from .events import InvalidEvent, read_work
from .observability import log, metric
from .rules import evaluate


class Processor:
    def __init__(self, storage, clock=None, before_commit=None):
        self.storage = storage
        self.clock = clock or (lambda: datetime.now(UTC))
        self.before_commit = before_commit

    def process(self, body: str) -> None:
        work = read_work(body)
        propagator = TraceContextTextMapPropagator()
        context = propagator.extract({"traceparent": work.traceparent})
        tracer = trace.get_tracer("fraud_engine")
        with tracer.start_as_current_span("fraud.evaluate", context=context,
                                          kind=trace.SpanKind.CONSUMER) as span:
            stored = self.storage.read(work.transaction_id)
            if not stored:
                raise RuntimeError("work references an unavailable transaction")
            if stored["eventId"] != work.event_id or stored["correlationId"] != work.correlation_id:
                raise InvalidEvent("work does not match the stored transaction")
            if stored["status"] != "PENDING":
                if not self.storage.decision_exists(work.transaction_id):
                    raise RuntimeError("committed decision is missing")
                self.record_duplicate(work.correlation_id)
                return

            recent = self.storage.recent_velocity(stored)
            decision = evaluate(stored, recent)
            if self.before_commit:
                self.before_commit(work)
            carrier = {}
            propagator.inject(carrier)
            evaluated_at = self.clock()
            committed = self.storage.commit(stored, decision, recent,
                                            carrier.get("traceparent", work.traceparent), evaluated_at)
            if not committed:
                self.record_duplicate(work.correlation_id)
                return
            lag = max(0, int(evaluated_at.timestamp() * 1000) - int(stored["acceptedEpochMs"]))
            span.set_attribute("fraud.outcome", decision.outcome)
            log("decision_committed", correlationId=work.correlation_id, outcome=decision.outcome,
                durationMs=lag)
            metric("DecisionLatency", lag, "Milliseconds")

    @staticmethod
    def record_duplicate(correlation_id: str) -> None:
        log("duplicate_acknowledged", correlationId=correlation_id)
        metric("DuplicateWork", 1)


def handle_batch(records: list[dict], processor: Processor) -> dict:
    failures = []
    for entry in records:
        try:
            processor.process(entry["body"])
        except Exception as error:
            log("record_failed", code=type(error).__name__)
            metric("FailedRecords", 1)
            failures.append({"itemIdentifier": entry["messageId"]})
    return {"batchItemFailures": failures}
