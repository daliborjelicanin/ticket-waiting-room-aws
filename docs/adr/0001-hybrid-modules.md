# 0001. Use the community module for the VPC only, and own modules for everything with domain meaning

- Status: accepted
- Date: 2026-12-03
- Plan entry: D1 in [`../phase2-plan.md`](../phase2-plan.md)

## Context and problem statement

Phase 1 built the architecture by hand, and its retro listed the provider and console defaults
that had to be pinned to make it correct: TTL attribute names in epoch seconds, raw SNS
delivery, `ReportBatchItemFailures`, visibility timeouts derived from the consumer's timeout,
the KMS producer grants. Nearly all of them belong to the domain resources (the seat table,
the queues, the saga, the WAF, the services), not to the network.

Phase 2 rebuilds the same system as Terraform. The question is how much of it to take from
community modules (`terraform-aws-modules/*`) and how much to write.

## Decision drivers

- Every pinned default from the retro must be visible in this repository's code and asserted
  by a test, not hidden behind a third-party module's input defaults.
- Commodity plumbing should not be hand-written when the community version is already correct.
- Phase 3 must be able to reuse the modules from an EKS stack.

## Considered options

1. Community modules everywhere they exist (`vpc`, `alb`, `ecs`, `rds`, `sqs`, `lambda`).
2. Own modules for everything, the VPC included.
3. **Hybrid:** the community `vpc` module wrapped by our `network` module; own modules for
   everything else.

## Decision outcome

Chosen option: **3, hybrid**, because the VPC is the one place where the community defaults are
already right and the code is pure boilerplate, while every other community module hides tens
of inputs behind defaults that are exactly what the retro says to pin by hand.

Conventions that come with it: `main.tf`, `variables.tf`, `outputs.tf`, `versions.tf` and a
terraform-docs `README.md` per module; no `provider` block in a module; every variable typed
and described, with a `validation` block where a wrong value would be silent; roots in `live/*`
are thin compositions; at most one level of nesting; community modules pinned to an exact
version.

### Consequences

- Good: the domain defaults live in 24 small modules, each with plan-only tests against a mocked
  provider (`tests/*.tftest.hcl`, run by CI). A guard is proven by breaking its line.
- Good: an upgrade of the one community module is a reviewed PR with its own plan, never a side
  effect of `init`.
- Bad: more code to own. A new AWS feature arrives here only when someone writes it.
- Bad: IntelliJ's HCL plugin resolves less than Terraform does, which shaped some modules
  (flat maps instead of maps of objects; the table in `infra/CLAUDE.md`).

### Confirmation

- `infra/modules/`: 23 own modules plus `network` around `terraform-aws-modules/vpc`.
- CI's `terraform-gates` runs fmt, validate of every root, every module's tests, tflint and
  trivy on each PR.
- The retro's pinned defaults each have an assertion (slices 1–3 in the plan list them with the
  guards proven by mutation).

## Pros and cons of the options

### Option 1: community modules everywhere

- Good: least code; widely reviewed.
- Bad: the retro's defaults become inputs among hundreds; the design is no longer readable in
  this repository, and a module upgrade can silently change one.

### Option 2: own modules everywhere

- Good: one style throughout.
- Bad: hand-writing subnets, route tables, NAT routes and flow logs adds risk and nothing the
  design depends on.

## More information

- Plan §2 *Repository layout*; `infra/README.md` (conventions and gates); `infra/CLAUDE.md`
  (definition of done for a `.tf` change).
