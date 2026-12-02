package com.ticketwaitingroom.reconciliation;

import java.util.ArrayList;
import java.util.List;

/**
 * The invariant, decided: pure, so every rule is unit-tested without a database. A violation
 * fails the session; a stuck refund is reported but is not one, because RefundFailed is a
 * state the saga reaches on purpose and pages a human for (D16).
 */
public record Verdict(
        List<String> violations,
        List<String> warnings
) {

    static Verdict of(List<EventCounts> events, long doubleLivePayments, long doubleRefunds) {
        List<String> violations = new ArrayList<>();
        List<String> warnings = new ArrayList<>();
        for (EventCounts e : events) {
            if (!(e.sold() == e.paid() && e.paid() == e.captured() && e.captured() == e.tickets())) {
                violations.add("event %s: SOLD %d, PAID %d, CAPTURED %d, tickets %d must be equal"
                        .formatted(e.eventId(), e.sold(), e.paid(), e.captured(), e.tickets()));
            }
            mustBeZero(violations, e.eventId(), "seats on two PAID orders", e.seatTwice());
            mustBeZero(violations, e.eventId(), "seats with two tickets", e.ticketSeatTwice());
            mustBeZero(violations, e.eventId(), "captures on the wrong order state", e.orphanCapture());
            if (e.stuckRefund() > 0) {
                warnings.add("event %s: %d refund(s) owed and not completed (RefundFailed, a human's job)"
                        .formatted(e.eventId(), e.stuckRefund()));
            }
        }
        mustBeZero(violations, "all", "orders with two live payments", doubleLivePayments);
        mustBeZero(violations, "all", "payments refunded twice", doubleRefunds);
        return new Verdict(List.copyOf(violations), List.copyOf(warnings));
    }

    boolean holds() {
        return violations.isEmpty();
    }

    private static void mustBeZero(List<String> violations, String scope, String what, long count) {
        if (count != 0) {
            violations.add("%s: %d %s (must be 0)".formatted(scope, count, what));
        }
    }
}
