package com.ticketwaitingroom.reconciliation;

import software.amazon.awssdk.http.urlconnection.UrlConnectionHttpClient;
import software.amazon.awssdk.services.dynamodb.DynamoDbClient;

import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.function.ToLongFunction;

/**
 * The project's invariant as a check, not a script someone remembers (D16): every session ends
 * with it, before the destroy. Prints one line per event and a RESULT line, and exits
 *
 * <ul>
 *   <li>0: SOLD = PAID = CAPTURED = tickets for every event, and 0 double-sold;</li>
 *   <li>1: an invariant is violated (the lines above RESULT say which);</li>
 *   <li>2: the check could not run (configuration, a store unreachable).</li>
 * </ul>
 */
public final class ReconciliationTask {

    private ReconciliationTask() {
    }

    static void main() {
        int code;
        try {
            code = run(ReconciliationConfig.fromEnvironment(System.getenv())) ? 0 : 1;
        } catch (SQLException | RuntimeException failure) {
            System.out.println("RESULT: could not reconcile: " + failure.getMessage());
            code = 2;
        }
        System.exit(code);
    }

    static boolean run(ReconciliationConfig config) throws SQLException {
        System.out.println("reconcile: " + config);
        try (DynamoDbClient dynamo = DynamoDbClient.builder().httpClient(UrlConnectionHttpClient.create()).build();
             Connection checkout = DriverManager.getConnection(config.checkoutJdbcUrl(), config.username(), config.password());
             Connection ticketing = DriverManager.getConnection(config.ticketingJdbcUrl(), config.username(), config.password())) {
            checkout.setReadOnly(true);
            ticketing.setReadOnly(true);
            Verdict verdict = reconcile(new SeatCounts(dynamo, config.seatTable())::sold, checkout, ticketing, config.eventIds());
            verdict.warnings().forEach(w -> System.out.println("  WARN " + w));
            verdict.violations().forEach(v -> System.out.println("  VIOLATED " + v));
            System.out.println(verdict.holds() ? "RESULT: 0 double-sold seats" : "RESULT: INVARIANT VIOLATED");
            return verdict.holds();
        }
    }

    static Verdict reconcile(ToLongFunction<String> soldSeats, Connection checkout, Connection ticketing, List<String> eventIds)
            throws SQLException {
        List<String> events = eventIds.isEmpty() ? Ledgers.eventsWithOrders(checkout) : eventIds;
        List<EventCounts> counts = new ArrayList<>();
        for (String event : events) {
            EventCounts e = new EventCounts(event,
                    soldSeats.applyAsLong(event),
                    Ledgers.paid(checkout, event),
                    Ledgers.captured(checkout, event),
                    Ledgers.tickets(ticketing, event),
                    Ledgers.seatTwice(checkout, event),
                    Ledgers.ticketSeatTwice(ticketing, event),
                    Ledgers.orphanCapture(checkout, event),
                    Ledgers.stuckRefund(checkout, event));
            System.out.printf("  event %s: SOLD %d = PAID %d = CAPTURED %d = tickets %d%n",
                    event, e.sold(), e.paid(), e.captured(), e.tickets());
            counts.add(e);
        }
        if (events.isEmpty()) {
            System.out.println("  no orders in this session: nothing to reconcile");
        }
        return Verdict.of(counts, Ledgers.doubleLivePayments(checkout), Ledgers.doubleRefunds(checkout));
    }
}
