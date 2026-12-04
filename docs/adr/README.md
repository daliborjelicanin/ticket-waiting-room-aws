# Architecture decision records

MADR records for the Phase 2 decisions that are expensive to reverse or likely to be
questioned later (D26 in [`../phase2-plan.md`](../phase2-plan.md)). Every other decision stays
in the plan, which is the phase's decision log. Each record is written when its slice
**builds** the decision, so it describes what was built, not what was intended.

Copy [`0000-template.md`](0000-template.md) to `NNNN-short-title.md`.

| ADR | Decision | Plan | Slice | Status |
|---|---|---|---|---|
| [0001](0001-hybrid-modules.md) | Hybrid modules | D1 | 1 | accepted |
| [0002](0002-two-stacks.md) | Two stacks, foundation and session | retro §1, D2 | 1 | accepted |
| [0003](0003-private-alb-behind-rest.md) | Private ALB behind REST + VPC Link v2 | D5 | 2 | accepted |
| [0004](0004-database-role-per-service.md) | One database role per service, migrations as a deploy step | D9, D10 | 3 | accepted |
| [0005](0005-four-ci-roles.md) | Four CI roles, with IAM writes only behind approval | D14 | 4 | accepted |
| [0006](0006-terraform-deploys-services.md) | Terraform deploys the services, in stages | D23 | 3–4 | accepted |
| [0007](0007-websocket-connect-tickets.md) | WebSocket connect tickets | D18 | 6 | proposed: not built, Phase 3 |
| [0008](0008-phase-3-seams.md) | Phase 3 seams | D21 | 7 | accepted |
