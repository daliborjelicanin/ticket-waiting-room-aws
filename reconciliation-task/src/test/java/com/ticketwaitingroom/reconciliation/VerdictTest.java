package com.ticketwaitingroom.reconciliation;

import org.junit.jupiter.api.Test;

import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;

class VerdictTest {

    private static EventCounts balanced(String event, long n) {
        return new EventCounts(event, n, n, n, n, 0, 0, 0, 0);
    }

    @Test
    void balancedEventsHold() {
        Verdict verdict = Verdict.of(List.of(balanced("e1", 3), balanced("e2", 0)), 0, 0);

        assertThat(verdict.holds()).isTrue();
        assertThat(verdict.warnings()).isEmpty();
    }

    @Test
    void noEventsHold() {
        assertThat(Verdict.of(List.of(), 0, 0).holds()).isTrue();
    }

    @Test
    void aSoldSeatWithoutATicketIsAViolation() {
        Verdict verdict = Verdict.of(List.of(new EventCounts("e1", 3, 3, 3, 2, 0, 0, 0, 0)), 0, 0);

        assertThat(verdict.holds()).isFalse();
        assertThat(verdict.violations()).singleElement().asString().contains("tickets 2");
    }

    @Test
    void aDoubleSoldSeatIsAViolation() {
        Verdict verdict = Verdict.of(List.of(new EventCounts("e1", 2, 2, 2, 2, 1, 0, 0, 0)), 0, 0);

        assertThat(verdict.violations()).singleElement().asString().contains("two PAID orders");
    }

    @Test
    void moneyAdriftIsAViolation() {
        assertThat(Verdict.of(List.of(new EventCounts("e1", 1, 1, 1, 1, 0, 0, 1, 0)), 0, 0).holds()).isFalse();
        assertThat(Verdict.of(List.of(balanced("e1", 1)), 1, 0).holds()).isFalse();
        assertThat(Verdict.of(List.of(balanced("e1", 1)), 0, 1).holds()).isFalse();
    }

    /** RefundFailed is a state the saga reaches on purpose and pages for: reported, not failed. */
    @Test
    void aStuckRefundIsAWarningNotAViolation() {
        Verdict verdict = Verdict.of(List.of(new EventCounts("e1", 1, 1, 1, 1, 0, 0, 0, 1)), 0, 0);

        assertThat(verdict.holds()).isTrue();
        assertThat(verdict.warnings()).singleElement().asString().contains("RefundFailed");
    }
}
