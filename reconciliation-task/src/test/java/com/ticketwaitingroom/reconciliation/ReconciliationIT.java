package com.ticketwaitingroom.reconciliation;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.Comparator;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.stream.Stream;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * The ledger queries against the services' real schemas: each test creates both databases and
 * applies checkout's and ticketing's Flyway migrations in order, then writes a session's worth
 * of rows the way the saga leaves them. Seat counts are the DynamoDB side, given here.
 */
@Testcontainers
class ReconciliationIT {

    @Container
    static final PostgreSQLContainer POSTGRES = new PostgreSQLContainer("postgres:18-alpine");

    private Connection checkout;
    private Connection ticketing;

    @BeforeEach
    void freshDatabases() throws Exception {
        String suffix = UUID.randomUUID().toString().substring(0, 8);
        checkout = database("checkout_" + suffix, System.getProperty("checkout.migrations"));
        ticketing = database("ticketing_" + suffix, System.getProperty("ticketing.migrations"));
    }

    /** Two sold seats, one refunded purchase and one declined: every count agrees. */
    @Test
    void aCleanSessionHolds() throws SQLException {
        paidOrder("e1", "A1", true);
        paidOrder("e1", "A2", true);
        refundedOrder();
        failedOrder();

        Verdict verdict = ReconciliationTask.reconcile(Map.of("e1", 2L)::get, checkout, ticketing, List.of());

        assertThat(verdict.violations()).isEmpty();
        assertThat(verdict.warnings()).isEmpty();
    }

    /** The project's whole point: a seat sold twice is caught, in the money and in the count. */
    @Test
    void aDoubleSoldSeatIsCaught() throws SQLException {
        paidOrder("e1", "A1", true);
        paidOrder("e1", "A1", true);

        Verdict verdict = ReconciliationTask.reconcile(Map.of("e1", 1L)::get, checkout, ticketing, List.of());

        assertThat(verdict.holds()).isFalse();
        assertThat(verdict.violations()).anySatisfy(v -> assertThat(v).contains("two PAID orders"));
        assertThat(verdict.violations()).anySatisfy(v -> assertThat(v).contains("seats with two tickets"));
        assertThat(verdict.violations()).anySatisfy(v -> assertThat(v).contains("SOLD 1, PAID 2"));
    }

    /** Money taken and no ticket: the case a payment system's reconciliation exists for. */
    @Test
    void aCaptureWithoutATicketIsCaught() throws SQLException {
        paidOrder("e1", "A1", false);

        Verdict verdict = ReconciliationTask.reconcile(Map.of("e1", 1L)::get, checkout, ticketing, List.of());

        assertThat(verdict.violations()).singleElement().asString().contains("tickets 0");
    }

    @Test
    void onlyTheNamedEventsAreReconciled() throws SQLException {
        paidOrder("e1", "A1", true);
        paidOrder("e2", "B1", false);

        Verdict verdict = ReconciliationTask.reconcile(Map.of("e1", 1L, "e2", 1L)::get, checkout, ticketing, List.of("e1"));

        assertThat(verdict.holds()).isTrue();
    }

    private void paidOrder(String event, String seat, boolean ticketed) throws SQLException {
        UUID order = order(event, seat, "PAID");
        payment(order, "CAPTURED");
        if (ticketed) {
            execute(ticketing, "INSERT INTO tickets (id, order_id, event_id, seat_id, customer_ref, qr_object_key, issued_at) "
                    + "VALUES ('%s', '%s', '%s', '%s', 'c', 'qr/x.png', now())".formatted(UUID.randomUUID(), order, event, seat));
        }
    }

    /** Seat A3 of e1: captured, the confirm refused, the refund succeeded (the saga's PurchaseRefunded). */
    private void refundedOrder() throws SQLException {
        UUID order = order("e1", "A3", "REFUNDED");
        UUID payment = payment(order, "CAPTURED");
        execute(checkout, "INSERT INTO refunds (id, order_id, payment_id, status, amount_cents, currency, reason, idempotency_key, created_at) "
                + "VALUES ('%s', '%s', '%s', 'SUCCEEDED', 5000, 'EUR', 'seat confirm refused', '%s', now())"
                .formatted(UUID.randomUUID(), order, payment, UUID.randomUUID()));
    }

    /** Seat A4 of e1: the charge declined (the saga's PaymentFailed). */
    private void failedOrder() throws SQLException {
        payment(order("e1", "A4", "FAILED"), "DECLINED");
    }

    private UUID order(String event, String seat, String status) throws SQLException {
        UUID order = UUID.randomUUID();
        execute(checkout, "INSERT INTO orders (id, event_id, customer_ref, status, amount_cents, currency, idempotency_key, created_at, updated_at) "
                + "VALUES ('%s', '%s', 'c', '%s', 5000, 'EUR', '%s', now(), now())".formatted(order, event, status, UUID.randomUUID()));
        execute(checkout, "INSERT INTO order_seats (order_id, seat_id, hold_id) VALUES ('%s', '%s', 'h')".formatted(order, seat));
        return order;
    }

    private UUID payment(UUID order, String status) throws SQLException {
        UUID payment = UUID.randomUUID();
        execute(checkout, "INSERT INTO payments (id, order_id, status, amount_cents, currency, payment_token, idempotency_key, created_at) "
                + "VALUES ('%s', '%s', '%s', 5000, 'EUR', 'tok', '%s', now())".formatted(payment, order, status, UUID.randomUUID()));
        return payment;
    }

    private static Connection database(String name, String migrations) throws SQLException, IOException {
        try (Connection admin = DriverManager.getConnection(POSTGRES.getJdbcUrl(), POSTGRES.getUsername(), POSTGRES.getPassword())) {
            execute(admin, "CREATE DATABASE " + name);
        }
        Connection connection = DriverManager.getConnection(
                POSTGRES.getJdbcUrl().replaceFirst("/[^/?]+(\\?|$)", "/" + name + "$1"), POSTGRES.getUsername(), POSTGRES.getPassword());
        try (Stream<Path> files = Files.list(Path.of(migrations))) {
            for (Path file : files.filter(f -> f.getFileName().toString().matches("V\\d+__.*\\.sql"))
                    .sorted(Comparator.comparingInt(ReconciliationIT::version)).toList()) {
                execute(connection, Files.readString(file));
            }
        }
        return connection;
    }

    private static int version(Path file) {
        String name = file.getFileName().toString();
        return Integer.parseInt(name.substring(1, name.indexOf("__")));
    }

    private static void execute(Connection connection, String sql) throws SQLException {
        try (Statement statement = connection.createStatement()) {
            statement.execute(sql);
        }
    }
}
