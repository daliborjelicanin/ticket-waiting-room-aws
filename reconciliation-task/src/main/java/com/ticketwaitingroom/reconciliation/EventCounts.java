package com.ticketwaitingroom.reconciliation;

/**
 * One event's numbers, read from the three stores. The first four must be equal; the rest
 * count rows that must not exist.
 *
 * @param sold            seats SOLD in DynamoDB
 * @param paid            orders PAID in checkout
 * @param captured        captures still held: CAPTURED and not refunded
 * @param tickets         tickets in ticketing
 * @param seatTwice       seats on two PAID orders
 * @param ticketSeatTwice seats with two tickets
 * @param orphanCapture   a held capture on a non-PAID order, or a refunded one on a non-REFUNDED order
 * @param stuckRefund     refunds owed on a PAID order and not completed (RefundFailed: a human's job)
 */
public record EventCounts(
        String eventId,
        long sold,
        long paid,
        long captured,
        long tickets,
        long seatTwice,
        long ticketSeatTwice,
        long orphanCapture,
        long stuckRefund
) {
}
