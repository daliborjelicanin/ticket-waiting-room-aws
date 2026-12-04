# 0007. Authenticate the WebSocket `$connect` with a single-use connect ticket

- Status: proposed (designed in Phase 2, not built; moved to Phase 3 with slice 6 on 2026-12-03)
- Date: 2026-12-03
- Plan entry: D18 in [`../phase2-plan.md`](../phase2-plan.md)

## Context and problem statement

The queue-position socket's `$connect` is an API Gateway service integration that writes the
query string's `eventId` and `token` straight into the connections table. It is
unauthenticated: anyone can open sockets under anyone's queue token, in a loop. WebSocket APIs
accept neither a Cognito nor a JWT authorizer (only IAM or a Lambda REQUEST authorizer), WAF
cannot attach to them, and browsers cannot set an `Authorization` header on a socket. Whatever
closes the gap has to be designed.

## Decision drivers

- Only the owner of a queue token may open a socket for it.
- New sockets per token are capped, so one buyer cannot fan out without bound.
- No Lambda on the handshake: a Java cold start (about 2.8 s) at door-open is the one moment
  that cannot afford it (CLAUDE.md: a Lambda only when something has to *decide*).
- No long-lived credential in a URL, because URLs end up in access logs.

## Considered options

1. A Lambda REQUEST authorizer validating the Cognito JWT from the query string.
2. A Lambda REQUEST authorizer validating a short-lived ticket.
3. **The connect-ticket pattern with no Lambda:** an authenticated `POST
   /events/{eventId}/queue/socket-ticket` in `waiting-room-service` checks the caller owns the
   token, then writes one `TransactWriteItems`: `ADD issued 1` on `cap#<token>` with the
   condition `issued < k`, and a put of `ticket#<random>` valid for 60 s. `$connect` becomes one
   `TransactWriteItems`: a conditional delete of the ticket (matching token, event, not
   expired) and the connection put. A failed condition cancels the transaction and refuses the
   handshake.

## Decision outcome

Chosen option: **3**, because it is the project's thesis applied again: a ticket is single-use
**by conditional delete**, so two sockets racing on one ticket produce exactly one connection,
provable by the same race-test style as the seat hold. The decision moves to the issuing side,
which is Java, tested and already authenticated. Option 2 is the documented fallback if the
service integration cannot surface a cancelled transaction as a refused handshake.

### Consequences

- Good: the socket is authenticated without a Lambda on the hot path; a leaked ticket is
  worthless after 60 s or one use.
- Good: route throttling on `$connect` (already built) bounds how fast anyone can open sockets.
- Bad: the cap bounds *new* sockets per token per 10 minutes, not live sockets. An exact live
  count needs `$disconnect` to decrement a counter it cannot find by key, which takes a Lambda.
- Bad: ticket and cap items share the connections table, so their attributes are named to stay
  out of the notifier's sparse `eventId`/`token` index.

### Confirmation

Not yet built. The plan for confirmation: a spike of `TransactWriteItems` through the
`$connect` service integration, with the error mapping, then a race test (N threads, one ticket,
exactly one connection), `QueueSocketIT` updated, and a test that the index returns only real
connections.

## Pros and cons of the options

### Option 1: authorizer validating the JWT

- Good: reuses the existing token.
- Bad: a cold start on every handshake at door-open; a JWT in a query string lands in logs.

### Option 2: authorizer validating a ticket

- Good: same ticket semantics; the result can be cached by ticket.
- Bad: still a Lambda on the handshake path.

## More information

- `docs/runbook-websocket-queue.md`; `queue-socket-lambda/ARCHITECTURE.md`; slice 6 in the plan.
