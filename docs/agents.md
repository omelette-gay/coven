# Agent instructions

Infrastructure as code for Chris & Meg's k3s cluster ("coven") and home network. This file is a map: the detail lives
in the rest of [docs/](./), which is written with AI agents in mind. Read the relevant doc before making changes.

## Where to look

| Doc | Read it when |
|---|---|
| [docs/cluster-overview.md](./cluster-overview.md) | Before any non-trivial change. Nodes, networking, which tool owns what, platform services, automatic maintenance |
| [docs/diagnosing-issues.md](./diagnosing-issues.md) | Investigating an alert or error on the cluster. Has ground rules, tools, and a guide to each alert by area |
| [docs/access.md](./access.md) | Getting `kubectl` credentials, reaching the hosts, or port-forwarding to a UI |
| [docs/alerting.md](./alerting.md) | Adding or changing an alert, silencing one, or working out why one was held back |
| [docs/backups-and-recovery.md](./backups-and-recovery.md) | Anything touching Longhorn, CNPG, MariaDB or k3s datastore backups and restores |
| [docs/deploying-apps.md](./deploying-apps.md) | Adding or changing an app in `coven/apps/`, whether it deploys itself or is defined here |
| [docs/resource-requests.md](./resource-requests.md) | Setting or changing CPU and memory requests, or checking a node has room |
| [docs/secrets.md](./secrets.md) | How Vault, External Secrets and auth fit together, and rotating a secret |
| [docs/vault.md](./vault.md) | Vault is sealed, or won't let anyone log in, or to test unsealing its backup |
| [docs/sso.md](./sso.md) | Adding or changing a Keycloak client, putting an app behind SSO, or giving someone a Keycloak account |
| [docs/https.md](./https.md) | Exposing a service: Traefik, cert-manager, external-dns |
| [docs/network-policies.md](./network-policies.md) | Adding or changing a NetworkPolicy, or removing one that broke something |
| [docs/working-in-public.md](./working-in-public.md) | Before committing or posting anything that might be sensitive: what never goes in |
| [docs/ci.md](./ci.md) | Changing anything in `.github/` or GitHub's settings, approving a Terraform plan, or working out why CI can't log in |
| [docs/names-and-numbers.md](./names-and-numbers.md) | Naming hosts/domains, IP ranges |
| [docs/bootstrapping.md](./bootstrapping.md) | Building something from scratch |
| [docs/adding-a-node.md](./adding-a-node.md) | Adding a node, or changing one's `host_vars` |
| [docs/adr/](./adr/README.md) | Before reversing a deliberate choice; when making a hard-to-undo decision |
| [docs/incidents/](./incidents/README.md) | When an alert or symptom looks familiar; after fixing an incident |
| [docs/testlab.md](./testlab.md) | Setting up or using the testlab |
| [README.md](../README.md) | Local setup, and running things against coven |

## Repo layout

- `plays/` - Ansible playbooks. `configure-hosts.yml` configures hosts; `rolling-reboot.yml` reboots nodes safely;
  `restore.yml` restores a database or volume from its backups.
- `roles/omelette.*` - our Ansible roles. External roles (e.g. `xanmanning.k3s`) come from `requirements.yml`.
- `coven/` - production: the Ansible inventory (`coven/inventory/`) and three Terraform stacks, applied in order:
  `coven/bootstrap/`, `coven/platform/` and `coven/apps/` (see
  [ADR 002](./adr/002-three-stack-terraform-for-cluster-configuration.md)).
- `testlab/` - the local Hyper-V VM, run with `./testlab.sh`: same shape as `coven/`, with local Terraform state.
- `tfmodules/` - Terraform modules used by `coven/` and `testlab/`. `stack-bootstrap/` and `stack-platform/` hold the
  content of those stacks, shared by both environments; apps differ between environments, so each environment's
  `apps/` defines them directly.
- `.github/workflows/` - CI/CD (see below).

## Key facts

- **Deploys happen from GitHub Actions on merge to `main`**: `tfapply.yml` applies the Terraform stacks in order,
  then runs `plays/configure-hosts.yml`. `tfplan.yml` posts a Terraform plan on every PR. A change isn't
  done until it's in code and merged; manual changes on the cluster get reverted or cause drift. Only `main`'s copy of
  the reusable workflows they call can log in to Vault and GCP: read
  [CI and its credentials](./ci.md) before changing anything in `.github/`.
- **Ansible configures the hosts; Terraform configures everything on the cluster except CoreDNS**, in three stacks (see
  [ADR 002](./adr/002-three-stack-terraform-for-cluster-configuration.md) and the cluster overview). Ansible gives k3s
  the CoreDNS chart to install, so that DNS works before Terraform runs (see
  [ADR 015](./adr/015-run-coredns-from-its-helm-chart-installed-by-k3s.md)).
- **Self-deploying apps** (e.g. `wedding`, `home-assistant`) are defined in their own repos. This repo only sets up
  their namespace, Vault access, secrets and SSO client.
- **Secrets live in Vault, never in the repo.**
- **Keycloak doesn't restrict which apps a user can log in to.** Any user in the `omelette.gay` realm can log in to
  any client, and each app decides what they can do. Read [docs/sso.md](./sso.md) before adding a Keycloak client.
- **New features go to the testlab first**; bug fixes can go straight to coven.

## Environment

We work on macOS or Windows. **On Windows, everything in this repo runs under WSL** (Ansible doesn't run on
Windows). The testlab only runs on Windows, as a Hyper-V VM which `./testlab.sh` controls from WSL (see [the testlab](./testlab.md)).

Check where you're running before running anything:

- **macOS or Linux (including inside WSL)**: run commands directly.
- **Natively on Windows** (`C:\` paths, PowerShell or Git Bash, no `uv`/`ansible`), e.g. VS Code without the WSL
  extension: run each tool through WSL by prefixing the command with exactly `wsl --shell-type login `
  (e.g. `wsl --shell-type login kubectl get pods -A`). The login shell loads the user's profile, so tools in
  `~/.local/bin` such as `uv` are found. Don't use other spellings (`wsl.exe`, `wsl -e`, `bash -c '...'`): read-only
  commands are only pre-approved in this exact form. Git and file editing work fine from the Windows side.

## Fixing your environment

If a tool is missing, out of date or misconfigured, **fix the environment rather than working around it**, using
the setup steps in the [README](../README.md#getting-started). The aim is that the next session doesn't hit the same
problem.

- User-level fixes are pre-approved, so just do them and say what you did: `uv sync`, `uv tool install`,
  `uv run ansible-galaxy install -r requirements.yml`, `terraform init`, `brew install` on macOS, and fixing `PATH`
  in the user's shell profile.
- Anything that needs root (`sudo apt install`, `wsl -u root`) needs a password or confirmation. Give the human the
  exact command to run.
- Don't change versions pinned in the repo (`uv.lock`, `.terraform.lock.hcl`, chart versions) to make something work
  locally. That's a change for a pull request.
- If the fix was a step missing from the README, add it to the README so it's documented for everyone.

## Rules for agents

- **Read-only commands are fine to run without asking** (`kubectl get`/`describe`/`logs`, `helm list`/`history`,
  `terraform plan`, PromQL/LogQL queries, etc.). **Ask before anything that changes state** (applying, deleting,
  scaling, restarting, `exec`, running playbooks, writing to Vault or GCS) and propose it rather than doing it.
- **Never run `ansible-playbook` or `terraform apply` against coven.** These deploy through CI on merge to `main`.
- **Never unseal or initialise Vault.** Only humans hold the unseal keys.
- **Don't run `./login.sh`.** It needs an interactive browser login. Ask the human to run it. Check whether credentials
  are already in place with `kubectl config current-context` and `kubectl auth can-i get pods -A`.
- **`./bootstrap-auth.sh` gives break-glass cluster-admin credentials.** Only use it with explicit permission when
  Vault or Keycloak is down.
- **Never print, log or commit secrets.** Don't read Terraform state files or private keys.
- If you make a temporary manual change as a mitigation, say clearly that the next CI run may revert it.

## Checks

The only automated tests are for the alert rules. Before proposing a change:

- Terraform: `terraform validate` in the affected folder, and from the repo root `terraform fmt -check -recursive` and
  `tflint --recursive --config "$PWD/.tflint.hcl"` (CI runs all of these, plus `plan` on each stack).
- Alert rules: `promtool test rules tfmodules/kube-prometheus-stack/tests/*.test.yaml` from the repo root (CI runs this
  too). Not every rule has a test.
- Ansible: `uv run ansible-lint` from the repo root (CI runs this too). It includes `ansible-playbook --syntax-check`,
  but not the inventory: check that with `uv run ansible-inventory -i coven/inventory --list > /dev/null` (CI does).
- To actually exercise a change, use the [testlab](./testlab.md). Confirm with a human before running it.

## Conventions

- Write docs and commit messages in British English, in a plain, direct style that matches the existing docs.
- Commit messages are a short sentence describing the change (e.g. "Replace Litestream with periodic k3s datastore
  snapshots"), with no type prefixes.
- Pin Helm chart versions in the `helm_release` resource (`version = "..."`), where Renovate updates them.
- Terraform modules: each service gets its own module in `tfmodules/`, with `main.tf`, `variables.tf`, `outputs.tf` if
  it has outputs, and a `README.md`. Declare only the providers the module uses directly, and require Terraform 1.9
  unless it uses write-only arguments or ephemeral resources itself (1.11, with a comment). Name resources after what
  they are (e.g. `helm_release.keycloak`); older modules use `this`, which can stay. Every `helm_release` sets
  `atomic = true`.
- Give every container CPU and memory requests sized from observed usage, with no CPU limit and normally no memory
  limit, and check the node it runs on has room (see
  [resource requests](./resource-requests.md)).
- Renovate bundles updates using explicit lists in `.github/renovate.json`. When adding an app, add its charts and
  images to the Apps rules, and follow [ADR 004](./adr/004-bundle-renovate-updates-weekly.md) to decide whether a new
  chart or image belongs in a bundle or needs its own pull request.
- New hard-to-reverse decisions get an ADR, and incidents get a write-up, in the same PR as the change. Follow the
  templates and naming rules in each folder's README and add the new file to its index.
