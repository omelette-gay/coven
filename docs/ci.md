# CI and its credentials

CI is admin over the cluster, Vault and GCP: a Terraform plan has to read secrets that lead back to admin, so even a
plan is effectively admin, and so is approving one. So credentials are gated on which workflow is running, not just
which repository ([ADR 006](./adr/006-gate-ci-credentials-by-workflow-and-environment.md)).

**Only `main`'s copy of three reusable workflows gets credentials.** The workflows that run on events call them at
`@main`:

| Reusable workflow | Environment | Vault roles | Called by |
|---|---|---|---|
| [tfplan-stack.yml](../.github/workflows/tfplan-stack.yml) | `coven-plan` or `coven-plan-review` | `coven-tfplan`, `github-coven-tfplan` | `tfplan.yml`, on pull requests |
| [tfapply-stack.yml](../.github/workflows/tfapply-stack.yml) | `coven` | `coven-tfapply`, `github-coven-tfapply` | `tfapply.yml`, on push to `main` or run by hand |
| [configure-hosts.yml](../.github/workflows/configure-hosts.yml) | `coven` | `coven-configure-hosts` | `tfapply.yml`, after the stacks |

- **The Vault roles and GCP principals are bound on three claims** that GitHub puts in the job's OIDC token, which no
  workflow can change: `repository_id` (coven's ID, so a new repository with the same name gets nothing),
  `job_workflow_ref` (`omelette-gay/coven/.github/workflows/<file>@refs/heads/main`) and `environment`. The Vault roles
  are in [tfmodules/stack-platform/vault.tf](../tfmodules/stack-platform/vault.tf) and
  [coven/platform/githubactions.tf](../coven/platform/githubactions.tf). The GCP principals use their own provider,
  `coven-github-actions`, in [coven/bootstrap/githubactions.tf](../coven/bootstrap/githubactions.tf).
- **A pull request can't get credentials by editing the workflows.** Calling its own copy of a reusable workflow, a
  branch's or a tag's, copying the steps into the caller, or adding a new workflow that asks for an environment all
  give a different `job_workflow_ref` or no `environment`, so Vault and GCP refuse them. The ruleset on `main` makes
  sure code only gets there through a merged pull request.
- **A pull request can change what runs with the credentials.** The reusable workflows only check out the code and
  call a composite action in [.github/actions/](../.github/actions/), which runs from the pull request's checkout, as
  does the Terraform code. So pull requests test the composite actions, but changes to the reusable workflows
  themselves only run once they're merged.
- **GCP:** the plan and apply principals get `roles/editor`, the k3s token, read-only access to the workload identity
  pools, `roles/billing.costsManager` on the billing account and the roles in apps' own projects. The apply principal
  can also change the IAM policy of the `coven-backups` bucket, and nothing else in it, so that each service's backup
  access can be set up with the service. The host playbook only gets the k3s token. CI can't change either pool, so it
  can't loosen its own conditions: both pools are applied by a project owner from their own machine, and CI's apply then
  finds nothing to change.

## The environments

The environments and rulesets are configured in GitHub, not in code.
[Repository settings](#repository-settings) has the exact settings, and [checking the gate](#checking-the-gate) how to
check them.

| Environment | Rules | Used by |
|---|---|---|
| `coven` | Only `main`. Holds the WireGuard and SSH secrets | apply and the host playbook |
| `coven-plan` | No reviewers | plans of pull requests from this repository, opened and triggered by Chris or Meg |
| `coven-plan-review` | Chris or Meg must approve, and admins can't bypass it | every other plan, including Renovate's |

`tfplan-stack.yml` chooses between the plan environments from the event, never from inputs: it's `coven-plan` only for
a `pull_request` event whose head repository is this one, and where both the pull request's author and the user who
triggered the run (`github.actor_id`) are Chris (462992) or Meg (116823812). Anything else, such as a Renovate pull
request, a push to someone else's pull request, or a re-run of a Renovate run, waits for approval.

## Approving plans

**Approving a plan gives admin to the code in that pull request**, and admin can make itself permanent (new Vault
tokens, Kubernetes service account tokens, GCP service account keys). A bad approval means rotating Vault,
Kubernetes, GCP, Hetzner and Keycloak credentials. Most of these are Renovate's: about one per weekly bundle, plus
separate updates and rebases. Before approving, from the run's page (**Review deployments**):

- Read the whole diff, not just the description. For a rebase, check what changed since the last plan you approved.
- Look hardest at anything that runs code in CI: provider and module versions and lock files, chart versions,
  action versions and anything in `.github/`, `data "external"` and other scripts.
- If anything's unexpected, reject it. A rejected plan changes nothing.

## Plan output

Plans run on the pull request merged with `main`, so `tfplan.yml` first waits for any deploy of `main` to finish.
Otherwise a merge that's still deploying shows up in every plan. After an hour it plans anyway, with a warning. A plan
made before a merge doesn't include it until the pull request is updated.

Plans are public, as they're posted on pull requests. The plan job writes the plan to a file rather than the log, and
scans it with a pinned gitleaks and the rules in
[gitleaks.toml](../.github/actions/terraform-plan/gitleaks.toml), which are gitleaks's own plus an exception for
the algorithm of a new service account key, which can't hold a secret. If gitleaks finds anything, only
the changed resource addresses and actions are posted, and the job fails: look at the plan locally
(`./terraform.sh --coven plan <stack>`) to see what it found. A separate job
with no cloud credentials posts the comment and the job summary, treating the plan as untrusted text.

After the scan, the plan is trimmed to make it quicker to review: the changed resources are listed first, and the
`metadata` of each updated `helm_release` is hidden, as Terraform prints all of the release's old notes and values
there on any update. Run the plan locally to see it untrimmed.

## Repository settings

These are what the credential gate and the rest of the protection rely on. If you change one, update this doc in the
same pull request as any related change.

### Settings → Rules → Rulesets

| Ruleset | Target | Rules | Bypass list |
|---|---|---|---|
| `main` | Default branch | Restrict deletions, block force pushes, require a pull request before merging (merge commits, 0 approvals) | Empty, Renovate included |
| `no tag called main` | Tags matching `main` | Restrict creations | Empty |

Without the first, anyone who can push could get their code into `main`'s workflows, which are the only ones that get
credentials. Without the second, a tag called `main` could be confused with the branch.

### Settings → Environments

| Environment | Deployment branches and tags | Required reviewers | Other |
|---|---|---|---|
| `coven` | Selected: `main` only | None | WireGuard and SSH secrets for the host playbook |
| `coven-plan` | No restriction | None | |
| `coven-plan-review` | No restriction | Chris and Meg (either can approve) | **Allow administrators to bypass** must be off, as we're both admins |

### Settings → Actions → General

- **Approval for running fork pull request workflows from contributors:** require approval for all external
  contributors.
- **Workflow permissions:** read repository contents and packages. *Allow GitHub Actions to create and approve pull
  requests* is off.
- No workflow uses `pull_request_target`.

### Settings → Advanced Security

- Dependency graph and Dependabot alerts on. Dependabot version updates off, as Renovate does those.
- Secret scanning **and push protection** on.
- Private vulnerability reporting on (see [SECURITY.md](../SECURITY.md)).

### Organisation settings

- **GitHub Apps → Renovate → Repository access** includes `coven`. Renovate's plans land on `coven-plan-review`.
- **Actions → General:** nothing that overrides the repository's settings above (e.g. forcing write permissions for
  `GITHUB_TOKEN`).
- **People:** only Chris and Meg have write access to `coven`. Giving anyone else write access needs the allowlist in
  `tfplan-stack.yml` and ADR 006's notes on it revisited first.

## Checking the gate

### The settings

The rulesets and environments are repository settings, not code, so if one is changed the gate quietly goes. Check them
after changing settings, and now and then. Any of us can run these. Compare the output with the tables above.

```bash
R=repos/omelette-gay/coven
gh api $R/rulesets --jq '.[].id' | xargs -I{} gh api $R/rulesets/{} \
  --jq '{name, enforcement, include: .conditions.ref_name.include, bypass: .bypass_actors, rules: [.rules[].type]}'
gh api $R/environments --jq '.environments[] | {name, can_admins_bypass,
  rules: [.protection_rules[] | {type, reviewers: [.reviewers[]?.reviewer.login]}], branches: .deployment_branch_policy}'
gh api $R/environments/coven/deployment-branch-policies --jq '.branch_policies[].name'
gh api $R/actions/permissions/workflow
gh api $R/actions/permissions/fork-pr-contributor-approval
gh api $R --jq .security_and_analysis
```

### Whether it refuses

The settings being right doesn't prove the gate works. These checks do, and they can only be done on `coven` itself,
as GitHub's runners can't reach the testlab's Vault. Use throwaway branches and pull requests, and close them
afterwards. Each of these must **fail to log in** to Vault and GCP:

- a pull request that changes `tfplan.yml` to call `./.github/workflows/tfplan-stack.yml` (its own copy)
- a pull request that calls the reusable workflow at its own branch instead of `@main`
- the plan steps copied straight into `tfplan.yml`
- a new workflow on a branch that sets `environment: coven-plan` and tries the Vault login
- a job with no environment that tries the Vault login

And these must work:

- a normal pull request from Chris or Meg runs on `coven-plan`, and the plan gets posted
- a run that isn't one of our pull requests (e.g. Renovate's) waits on `coven-plan-review`
  for approval
- a pull request from a fork by an account that isn't a collaborator waits for approval, and even once approved can't
  get credentials

If any refusal check *succeeds*, treat it as an incident: the gate isn't working, so stop approving plans and check
the bindings [above](#ci-and-its-credentials).
