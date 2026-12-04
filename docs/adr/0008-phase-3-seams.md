# 0008. Make the modules compute-agnostic now, so Phase 3 replaces one module

- Status: accepted
- Date: 2026-12-03
- Plan entry: D21 in [`../phase2-plan.md`](../phase2-plan.md)

## Context and problem statement

Phase 3 re-platforms the same system onto EKS. If Phase 2's Terraform ties the services' identity,
traffic, network and configuration to ECS, Phase 3 becomes a rewrite of half the stack instead of
a replacement of the compute. Four places decide that, and each is cheap to get right now and
expensive later.

## Decision drivers

- Swapping ECS for Kubernetes replaces `modules/ecs-service` and keeps everything else.
- The same least-privilege permission policy serves both platforms.
- No network change, and no change to the services' code.
- An EKS control plane (10–15 minutes to create, $0.10/h) does not belong in every session.

## Considered options

1. Build for ECS only and refactor in Phase 3.
2. **Four seams now:** permissions separate from trust in `modules/iam`, with the task roles'
   trust an input; the ALB and its target groups owned by Terraform so the AWS Load Balancer
   Controller can register pods into them with `TargetGroupBinding`; app subnets tagged
   `kubernetes.io/role/internal-elb = 1`; configuration through environment variables only,
   secrets through `valueFrom`. EKS gets its own root, `live/eks`.

## Decision outcome

Chosen option: **2**. In code:

- `modules/ecs-service` holds the task definition, the service and autoscaling, and nothing else.
- `modules/iam` builds each service's permission policy once. `workload_platform = "ecs"`
  (default) trusts `ecs-tasks.amazonaws.com`; `"eks"` trusts EKS Pod Identity
  (`pods.eks.amazonaws.com`, `sts:AssumeRole` and `sts:TagSession`), conditioned on the
  service's own service account and a `twr-<env>*` cluster. The execution roles stay ECS's.
- `modules/alb` owns the target groups (IP targets, readiness health check).
- `modules/network` tags the app subnets, which are already `/20`.
- `infra/live/eks/README.md` sketches the third root and the order of an EKS session.

### Consequences

- Good: Phase 3's diff is a new root and the Kubernetes manifests, plus one variable in
  foundation. Because sessions are ephemeral, flipping the trust costs nothing: no ECS task is
  running between sessions to lose its role.
- Good: the collector already speaks OTLP only, so it becomes a DaemonSet with no service change.
- Bad: the trust switch is one platform at a time. Running ECS and EKS side by side would need
  both principals in the trust, a small change if Phase 3 wants it.
- Bad: whether per-service security groups become Security Groups for Pods or network policies
  is left to Phase 3. D3's per-service groups make either possible.

### Confirmation

- `infra/modules/iam/tests/trust.tftest.hcl`: ECS trust by default with `aws:SourceArn`; Pod
  Identity for task roles only with the service-account condition; execution and Lambda roles
  unchanged; an unknown platform refused. The Pod Identity assertion was proven by breaking the
  line it guards.
- The foundation plan with the default value: no changes.
- `modules/network`: `private_subnet_tags`; `modules/ecs-service`: five resources, all ECS.

## Pros and cons of the options

### Option 1: ECS only now

- Good: less to think about in Phase 2.
- Bad: Phase 3 rewrites IAM, the ALB wiring and the network, and the proof of "same architecture,
  different compute" is lost.

## More information

- `infra/live/eks/README.md`; plan D21, and §7 (Argo Rollouts in place of CodeDeploy).
