# live/eks — a sketch, not a root (Phase 3)

Phase 2 leaves this directory as a design note (D21, [ADR 0008](../../../docs/adr/0008-phase-3-seams.md)).
It holds no `.tf` file on purpose: nothing here is validated, planned or applied, and no CI gate
treats it as a root. Phase 3 turns it into the third root stack, applied only for EKS sessions,
because a control plane that takes 10–15 minutes to create and bills $0.10/h does not belong in
every session.

## What Phase 3 swaps, and what it keeps

| Concern | Phase 2 (ECS) | Phase 3 (EKS) | Seam that makes the swap local |
|---|---|---|---|
| Workload | `modules/ecs-service` in `live/session` | Kubernetes `Deployment` per service | `ecs-service` owns only the task definition, the service and autoscaling |
| Identity | task role, trusted by `ecs-tasks.amazonaws.com` | the **same role**, trusted by EKS Pod Identity | `modules/iam` `workload_platform = "eks"`: the trust changes, the permission policy does not |
| Traffic in | ECS registers tasks in the target groups | AWS Load Balancer Controller `TargetGroupBinding` registers pods in the **same** target groups | ALB, listeners, rules and target groups stay in `modules/alb` |
| Subnets | app subnets, `/20` | the same subnets | tagged `kubernetes.io/role/internal-elb = 1` since slice 1 |
| Config and secrets | task-definition `environment` / `secrets` (`valueFrom`) | the same variable names, written by External Secrets Operator | services read environment variables only (D13) |
| Telemetry | collector sidecar per task | collector `DaemonSet` | services speak OTLP only (`observability-starter`) |
| Network policy | per-service security groups, SG-to-SG (D3) | Security Groups for Pods with the same groups, or network policies | decided in Phase 3; the per-service SGs make either possible |

Everything else (foundation, the data stores, the saga, the edge, the alarms, the reconciliation)
is untouched.

## The root, roughly

```hcl
# Reads foundation's published values, the way live/session does (SSM, never a remote state).
data "aws_ssm_parameter" "app_subnet_ids" { name = "/twr/dev/foundation/network/app_subnet_ids" }

module "eks" {                       # terraform-aws-modules/eks, pinned like the vpc module (D1)
  cluster_name    = "twr-dev"
  cluster_version = "1.3x"
  subnet_ids      = split(",", data.aws_ssm_parameter.app_subnet_ids.value)
  cluster_addons  = { eks-pod-identity-agent = {}, vpc-cni = {}, coredns = {}, kube-proxy = {} }
  eks_managed_node_groups = {
    graviton = { ami_type = "AL2023_ARM_64_STANDARD", instance_types = ["t4g.medium"], capacity_type = "SPOT" }
  }
}

# One association per service: the service account <service> in namespace twr assumes the role
# foundation already has (twr-dev-<service>-task), once foundation runs with workload_platform = "eks".
resource "aws_eks_pod_identity_association" "service" {
  for_each        = toset(["waiting-room", "seat-inventory", "checkout", "issuance", "notification"])
  cluster_name    = module.eks.cluster_name
  namespace       = "twr"
  service_account = each.key
  role_arn        = "arn:aws:iam::${local.account_id}:role/twr-dev-${each.key}-task"
}
```

The Kubernetes side (Deployments, `TargetGroupBinding`s pointing at the session's
`twr-dev-<service>-tg`, the controller, External Secrets, the collector) is applied by Helm or
Argo CD, not Terraform: Phase 3 decides which, together with Argo Rollouts in place of
CodeDeploy (§7 of the plan).

## Order of an EKS session

1. Foundation with `workload_platform = "eks"`. Sessions are ephemeral, so the switch costs
   nothing: no ECS task is running between sessions to lose its role.
2. `live/session` without `module.service` (the ALB, target groups, data stores and saga stay).
3. `live/eks`, then the workloads; migrations run as Kubernetes `Job`s with the same image and
   the `migrate` profile (D10).
4. Down in reverse; the reconciliation task is unchanged.
