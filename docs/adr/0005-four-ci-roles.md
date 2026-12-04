# 0005. Use four CI roles, split by what each can damage, with IAM writes only behind an approval

- Status: accepted
- Date: 2026-12-03
- Plan entry: D14 in [`../phase2-plan.md`](../phase2-plan.md)

## Context and problem statement

CI deploys to AWS through GitHub Actions with OIDC, so no static key exists. The repository is
public, which means three things: its Actions logs are public, anyone can open a pull request,
and a workflow file added in a PR becomes trusted the moment it merges. A single deploy role
would give every workflow, including the hourly reaper that runs unattended, the power to create
IAM roles: that is privilege escalation one compromised dependency away.

## Decision drivers

- The workflows that run often and unattended hold a role that cannot escalate.
- The only role that can write IAM runs behind a human approval, and only under a permissions
  boundary.
- A pull request's plan cannot read any data plane, because `terraform plan` runs provider code
  and data sources from the PR.
- Trust is pinned to the workflow file on `main`, not to the repository.
- Nothing identifying reaches a public log.

## Considered options

1. One deploy role for every workflow.
2. Two roles: plan and apply.
3. **Four roles:** `ci-images` (push images, record digests), `tf-plan` (read config and state,
   denied every data plane), `tf-apply-foundation` (environment `foundation` with a required
   reviewer; IAM only under the boundary), `tf-apply-session` (environment `session`; no IAM
   write at all).

## Decision outcome

Chosen option: **4 roles**, because the split works along the line ADR 0002 already drew:
every IAM role lives in foundation, so the session role never needs to write one. Each trust
policy matches GitHub's immutable subject (`repo:<owner>@<owner-id>/<repo>@<repo-id>:…`) with
`job_workflow_ref` included, so only the named workflow on `main` can assume the role. A ruleset
on `main` (PR, required checks, linear history, no force-push) was created **before** the first
role existed, because "only `main` may apply" means nothing while `main` can be pushed to
freely.

### Consequences

- Good: `session.yml` and the reaper can create and destroy a whole session and cannot touch IAM.
- Good: foundation changes are applied only from CI after an approval; a local apply is
  break-glass (from 2026-12-01).
- Good: the account id is masked in every job (`::add-mask::`), PR comments carry resource
  addresses and actions only, and full plans never leave the runner.
- Bad: `tf-plan`'s data-plane denies broke a plan once. `GetFunction` decrypts a Lambda's
  environment with the caller's key permissions, so the blanket `kms:Decrypt` deny now excepts
  `kms:ViaService = lambda` (2026-11-20).
- Bad: nothing identifying may be a `workflow_dispatch` input, so the load test's allow-list
  address is applied only from the owner's machine.

### Confirmation

- `infra/bootstrap/roles.tf` and the boundary; `scripts/oidc-subject.sh`.
- Slice 4: a PR planned by `tf-plan` with a summary comment and a cost comment; foundation applied
  by `terraform.yml` after approval (runs on 2026-12-02 among them); `session.yml` up and down
  from a cold stack, a rollback by digest input; the reaper destroying an expired session.
- One public log read by eye for identifiers (slice 4).

## Pros and cons of the options

### Option 1: one role

- Good: simplest to set up.
- Bad: every workflow can escalate; the reaper's compromise is the account's.

### Option 2: plan and apply

- Good: PRs cannot change anything.
- Bad: the unattended session workflows and the reviewed foundation apply share one role that
  writes IAM, and image pushes need their own permissions anyway.

## More information

- `.github/workflows/{images,terraform,drift,session,session-reaper}.yml`;
  `infra/scripts/mask-ids.sh`, `tf-log.sh`, `plan-summary.sh`.
