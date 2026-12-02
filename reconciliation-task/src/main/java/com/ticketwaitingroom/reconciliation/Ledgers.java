package com.ticketwaitingroom.reconciliation;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;

/**
 * The two Postgres databases' side of the invariant, as the read-only role (D9, D16). The
 * queries are load-test/scripts/invariants.sh's, parameterised: each counts, none writes, and
 * the role could not write if one tried.
 */
final class Ledgers {

    private Ledgers() {
    }

    static List<String> eventsWithOrders(Connection checkout) throws SQLException {
        List<String> events = new ArrayList<>();
        try (PreparedStatement query = checkout.prepareStatement("SELECT DISTINCT event_id FROM orders ORDER BY event_id");
             ResultSet rows = query.executeQuery()) {
            while (rows.next()) {
                events.add(rows.getString(1));
            }
        }
        return events;
    }

    static long paid(Connection checkout, String event) throws SQLException {
        return count(checkout, "SELECT count(*) FROM orders WHERE event_id = ? AND status = 'PAID'", event);
    }

    /** Money still held: a capture counts unless a refund of it succeeded. */
    static long captured(Connection checkout, String event) throws SQLException {
        return count(checkout, """
                SELECT count(*) FROM payments p JOIN orders o ON o.id = p.order_id
                WHERE o.event_id = ? AND p.status = 'CAPTURED'
                  AND NOT EXISTS (SELECT 1 FROM refunds r WHERE r.payment_id = p.id AND r.status = 'SUCCEEDED')""", event);
    }

    /** A held capture belongs to a PAID order, a refunded one to a REFUNDED order; anything else is money adrift. */
    static long orphanCapture(Connection checkout, String event) throws SQLException {
        return count(checkout, """
                SELECT count(*) FROM payments p JOIN orders o ON o.id = p.order_id
                WHERE o.event_id = ? AND p.status = 'CAPTURED'
                  AND o.status <> CASE WHEN EXISTS (SELECT 1 FROM refunds r WHERE r.payment_id = p.id AND r.status = 'SUCCEEDED')
                                       THEN 'REFUNDED' ELSE 'PAID' END""", event);
    }

    static long stuckRefund(Connection checkout, String event) throws SQLException {
        return count(checkout, """
                SELECT count(*) FROM refunds r JOIN orders o ON o.id = r.order_id
                WHERE o.event_id = ? AND r.status <> 'SUCCEEDED' AND o.status = 'PAID'""", event);
    }

    static long seatTwice(Connection checkout, String event) throws SQLException {
        return count(checkout, """
                SELECT count(*) FROM (SELECT os.seat_id FROM order_seats os JOIN orders o ON o.id = os.order_id
                                      WHERE o.event_id = ? AND o.status = 'PAID'
                                      GROUP BY os.seat_id HAVING count(*) > 1) x""", event);
    }

    static long doubleLivePayments(Connection checkout) throws SQLException {
        return count(checkout, """
                SELECT count(*) FROM (SELECT order_id FROM payments WHERE status IN ('PENDING', 'CAPTURED')
                                      GROUP BY order_id HAVING count(*) > 1) x""");
    }

    static long doubleRefunds(Connection checkout) throws SQLException {
        return count(checkout, """
                SELECT count(*) FROM (SELECT payment_id FROM refunds WHERE status IN ('PENDING', 'SUCCEEDED')
                                      GROUP BY payment_id HAVING count(*) > 1) x""");
    }

    static long tickets(Connection ticketing, String event) throws SQLException {
        return count(ticketing, "SELECT count(*) FROM tickets WHERE event_id = ?", event);
    }

    static long ticketSeatTwice(Connection ticketing, String event) throws SQLException {
        return count(ticketing, """
                SELECT count(*) FROM (SELECT seat_id FROM tickets WHERE event_id = ?
                                      GROUP BY seat_id HAVING count(*) > 1) x""", event);
    }

    private static long count(Connection connection, String sql, String... parameters) throws SQLException {
        try (PreparedStatement query = connection.prepareStatement(sql)) {
            for (int i = 0; i < parameters.length; i++) {
                query.setString(i + 1, parameters[i]);
            }
            try (ResultSet row = query.executeQuery()) {
                row.next();
                return row.getLong(1);
            }
        }
    }
}
