# 0003. Put an internal ALB behind the REST API over a VPC Link v2

- Status: accepted
- Date: 2026-12-03
- Plan entry: D5 in [`../phase2-plan.md`](../phase2-plan.md)

## Context and problem statement

Phase 1 exposed an internet-facing ALB and protected it with a shared secret header that API
Gateway added (`X-Edge-Secret`): anyone who learned the header could bypass the WAF, which sits
on the REST stage. Restricting the ALB's security group to API Gateway's address ranges would
not help, because those ranges are shared with every AWS customer's API Gateway.

In November 2025 AWS added private integrations from REST APIs to an ALB through a VPC Link v2,
which removes the need for the ALB to be reachable at all.

## Decision drivers

- The backend must be unreachable except through the stage that carries the WAF.
- The REST API must stay: it attaches the WAF, starts the saga through a `StartExecution`
  service integration with no Lambda, and maps requests.
- No certificate, because the domain is deferred (D20).

## Considered options

1. Internet-facing ALB plus the edge secret header, moved to SSM SecureString.
2. CloudFront with a VPC origin in front of an internal ALB.
3. **REST API (`REGIONAL`) → VPC Link v2 → internal ALB**, the ALB's security group admitting
   only the VPC link's.

## Decision outcome

Chosen option: **3**, because it is the only one where no request reaches a service without
crossing the stage, and it keeps the REST API's three jobs. The integration is
`aws_api_gateway_integration` with `connection_type = "VPC_LINK"`, a **v2** link
(`aws_apigatewayv2_vpc_link`) and `integration_target` set to the ALB. The classic
`aws_api_gateway_vpc_link` is v1 and NLB-only, and is the common trap.

### Consequences

- Good: `X-Edge-Secret` is deleted, not moved. The ALB has no public address (about $0.01/h
  saved).
- Good: the saga's calls back into the services hairpin through the public stage with their M2M
  token, so they cross the same WAF and JWT check as a buyer's. One path to reason about.
- Bad: the hop from the VPC link to the ALB is plain HTTP inside the VPC. TLS there needs a
  certificate, which needs the domain (D20); it is the first change if D20 returns.
- Bad: a stage variable is rejected as the ALB ARN, so the integration holds the session ALB's
  real ARN, and the integration, deployment and stage live in the session stack (ADR 0002).
- Bad: the WAF's baseline rules had to be reviewed against the saga's own requests before they
  could block (slice 3).

### Confirmation

- Spike 2026-11-17: a request through the public `dev` stage returned the internal ALB's own
  `404 {"error":"NO_ROUTE"}` with 5 ms of integration latency; eu-central-1 accepts it.
- `infra/scripts/smoke.sh` on every `session.sh up`: an anonymous GET per route answers the
  service's own 401 through the edge, so the request crossed API Gateway, WAF, the VPC link and
  the ALB.
- Slice 5's WAF proof: blocks under each buyer rule, only on the buyer-entry path.

## Pros and cons of the options

### Option 1: public ALB plus secret header

- Good: works everywhere, no new feature.
- Bad: the secret header is the only control, and it is one leak away from a WAF bypass.

### Option 2: CloudFront with a VPC origin

- Good: the other industry answer to "WAF in front of a private ALB"; fits a future frontend.
- Bad: cannot start the saga through a service integration; adds a distribution with no
  frontend to serve.

## More information

- `docs/runbook-session-edge.md` §3 (a fresh stage answers 500 for a minute or two before it
  picks up the new link); `infra/modules/rest-stage`, `infra/modules/alb`.
