package com.ticketwaitingroom.reconciliation;

import java.util.Arrays;
import java.util.List;
import java.util.Map;

/**
 * Where the reconciliation reads from, all from the task's environment (D16, D21): names and
 * references set by the session stack, the credentials from the reconcile secret.
 *
 * @param seatTable        the seat table (twr-dev-…, D25), {@code SEAT_TABLE}
 * @param checkoutJdbcUrl  {@code CHECKOUT_JDBC_URL}, TLS required
 * @param ticketingJdbcUrl {@code TICKETING_JDBC_URL}, TLS required
 * @param username         the read-only role, {@code DB_USERNAME} (the secret's username key)
 * @param password         its password, {@code DB_PASSWORD} (the secret's password key)
 * @param eventIds         {@code EVENT_IDS}, comma-separated; empty means every event with an
 *                         order in this session's checkout database
 */
public record ReconciliationConfig(
        String seatTable,
        String checkoutJdbcUrl,
        String ticketingJdbcUrl,
        String username,
        String password,
        List<String> eventIds
) {

    static ReconciliationConfig fromEnvironment(Map<String, String> env) {
        return new ReconciliationConfig(
                required(env, "SEAT_TABLE"),
                required(env, "CHECKOUT_JDBC_URL"),
                required(env, "TICKETING_JDBC_URL"),
                required(env, "DB_USERNAME"),
                required(env, "DB_PASSWORD"),
                Arrays.stream(env.getOrDefault("EVENT_IDS", "").split(","))
                        .map(String::strip)
                        .filter(id -> !id.isEmpty())
                        .toList());
    }

    private static String required(Map<String, String> env, String name) {
        String value = env.get(name);
        if (value == null || value.isBlank()) {
            throw new IllegalArgumentException(name + " is not set");
        }
        return value;
    }

    @Override
    public String toString() {
        // Never the password, nor the URLs: they name the RDS host.
        return "ReconciliationConfig[seatTable=%s, username=%s, eventIds=%s]".formatted(seatTable, username, eventIds);
    }
}
