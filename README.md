# coven

Infrastructure as code for Chris & Meg's k3s cluster ("coven") and home network: a Hetzner server and a machine at
home, joined over WireGuard and configured with Ansible, with everything on the cluster managed by Terraform and
deployed from GitHub Actions. We use it for our own apps and services, and as a place to practise how we'd run
infrastructure at work.

It's public so others can see how it fits together, and the decisions and mistakes along the way. Good places to
start:

- [The cluster overview](./docs/cluster-overview.md): the machines, the network, which tool owns what, and how CI gets
  its credentials
- [Architecture decision records](./docs/adr/README.md): why things are the way they are
- [Incident write-ups](./docs/incidents/README.md): what broke, and what we changed afterwards
- [The agent instructions](./docs/agents.md): the map of the docs we and our AI agents work from

There's no licence, so the usual copyright applies: you're welcome to read it and learn from it, but it isn't offered
for reuse. To report a security problem, see [SECURITY.md](./SECURITY.md). History from before this repository was
published, including older issues, pull requests and commits, is in a private archive (`omelette-gay/gitops`), so links
to it won't work for you.

# Getting Started

You can work on this from macOS or Windows. NOTE: On Windows, Ansible only runs under WSL, so run everything under
WSL.

You will need to have the following installed (in your WSL environment if on Windows):

- [uv](https://docs.astral.sh/uv/getting-started/installation/)
- [Vault](https://developer.hashicorp.com/vault/tutorials/getting-started/getting-started-install)
- [kubectl](https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/#install-using-native-package-management)
- [kubectl cnpg plugin](https://cloudnative-pg.io/docs/devel/kubectl-plugin/)
- [Terraform](https://developer.hashicorp.com/terraform/tutorials/aws-get-started/install-cli), the version in
  [.terraform-version](./.terraform-version), which CI uses and Renovate keeps up to date
- [gcloud CLI](https://cloud.google.com/sdk/docs/install#deb)
- [jq](https://jqlang.org/download/), which the rolling reboot playbook uses

The following are optional, but are useful for diagnosing issues and checking changes, and let AI agents working in
this repo (see [the agent instructions](./docs/agents.md)) do more without needing a human to step in:

- [GitHub CLI](https://cli.github.com/) (`gh`) 2.90.0 or later, then run `gh auth login`. For checking pull requests,
  Terraform plans and GitHub Actions deploys. On Ubuntu (including WSL), install it from
  [GitHub's apt repository](https://github.com/cli/cli/blob/trunk/docs/install_linux.md), as Ubuntu's own package is
  too old. For [stacked pull requests](https://docs.github.com/en/pull-requests), also run
  `gh extension install github/gh-stack`
- [Helm](https://helm.sh/docs/intro/install/) for checking release status and history
- [logcli](https://grafana.com/docs/loki/latest/query/logcli/getting-started/) for querying Loki
- `promtool` and `amtool`, for checking and testing alert rules, Alertmanager routes and notification templates. On
  macOS, `brew install prometheus alertmanager`. On Linux, they're in the `prometheus` and `alertmanager` tarballs on
  their [GitHub releases](https://github.com/prometheus/prometheus/releases): copy them into `~/.local/bin`
- [yq](https://github.com/mikefarah/yq#install) for picking apart YAML
- [TFLint](https://github.com/terraform-linters/tflint#installation). CI runs it on every pull request, with
  `tflint --recursive --config "$PWD/.tflint.hcl"` from the repo root. On macOS it's no longer in Homebrew's core
  formulae, so install it from its own tap: `brew install terraform-linters/tap/tflint`. Run
  `tflint --init --config "$PWD/.tflint.hcl"` once to download its plugins
- [ansible-lint](https://docs.ansible.com/projects/lint/installing/): `uv tool install ansible-lint`
- [ShellCheck](https://github.com/koalaman/shellcheck#installing)
- [actionlint](https://github.com/rhysd/actionlint) for checking GitHub Actions workflows: `uv tool install actionlint-py`.
  [zizmor](https://docs.zizmor.sh/) checks them for security problems, and runs without installing with
  `uvx zizmor .github/`

If you run an AI agent natively on Windows (e.g. Claude Code in VS Code without the WSL extension), it runs these
tools through WSL with `wsl --shell-type login <command>`, so they need to be on your `PATH` in a login shell. Check
from PowerShell that both of these work:

    wsl --shell-type login uv --version
    wsl --shell-type login kubectl version --client

If one doesn't, make sure the directory it's installed in is added to your `PATH` in `~/.profile` (not just
`~/.bashrc`, which isn't read by non-interactive shells). `uv` and tools installed with `uv tool install` live in
`~/.local/bin`, which Ubuntu's default `~/.profile` already adds if the directory exists.

Our setup uses some external roles for deploying k3s. Run `uv run ansible-galaxy install -r requirements.yml` to bring down
these dependencies.

You will need to run `terraform init` in each Terraform stack's folder (`bootstrap/`, `platform/` and `apps/` in both
`coven/` and `testlab/`) to set up your Terraform sessions. You will need to re-run this if the Terraform lock file changes (you will be warned of
this if you run `terraform` without doing so).

In the event you are setting up new things from scratch, then read [the bootstrapping doc](./docs/bootstrapping.md).

# Running on real infrastructure

You will first need to log in to Vault to access the secrets needed for deployment (unless you are bootstrapping!).
This will also log you in to allow you to use kubectl locally.

    ./login.sh --coven

Now you can run the host playbook:

    uv run ansible-playbook -i coven/inventory plays/configure-hosts.yml

If you want to run Terraform locally, you will also need to log in to GCP.

    gcloud auth application-default login

CI applies Terraform on every merge to `main`, so only apply to coven by hand as break-glass. `./terraform.sh` plans or
applies one stack, or all three in order, and stops if one fails. It checks your kubectl context is coven's, and reads
the Hetzner API token the bootstrap stack needs from Vault:

    ./terraform.sh --coven plan all
    ./terraform.sh --coven apply platform

If Vault or Keycloak is down, log in with `./bootstrap-auth.sh --coven` instead of `./login.sh`. Only bootstrap can be
applied then, as platform and apps need Vault, and you'll need to set `HCLOUD_TOKEN` yourself, as the script can't read
it from Vault.

# Testlab

To provision a VM which tests out our Ansible scripts and deployments, you will need [Vagrant](https://www.vagrantup.com/) installed,
as well as the other pre-requisites defined above.

> [!IMPORTANT]
> Although most of the dependencies are one time install per machine and managed using your regular package manager,
> the external Ansible roles we use are not, and you will need to update these periodically for your test lab:
> `uv run ansible-galaxy install -r requirements.yml`.

> [!NOTE]
> **Note that on Windows, Vagrant must be installed on the Windows side**, as it runs under Hyper-V. Everything other than
> Vagrant then runs in WSL. VirtualBox and WSL2 do not run side-by-side. On Windows, as Vagrant must run as admin to
> control Hyper-V, there is a helper script in the repo called `./vagrant.ps1` which you can use in WSL to run Vagrant
> as admin in Windows, so below you can run `./vagrant.ps1 up` etc to start the VM, without having to leave WSL yourself.
>
> If you have checked out your testlab into a native WSL folder (not a mount) you will also need to configure Vagrant
> to store its files on an NTFS drive. Add the following to your `~/.bash_profile` file, adjusting paths appropriately:
>
> ```shell
> export VAGRANT_DOTFILE_PATH="/mnt/d/Vagrant/Projects/omelette"
> export VAGRANT_HOME="/mnt/d/Vagrant/home"
> export WSLENV="VAGRANT_HOME/p:VAGRANT_DOTFILE_PATH/p:$WSLENV"
> ```
> 
> You should also symlink `.vagrant` to `$VAGRANT_DOTFILE_PATH` so that commands that need the private key can still
> find it: `ln -s $VAGRANT_DOTFILE_PATH .vagrant`

You can then start the testlab by running `vagrant up` (`./vagrant.ps1 up`). On the first run on Windows you must then `vagrant reload` (`./vagrant.ps1 reload`)
to complete the configuration of the new static IP network.

> [!TIP]
> If you're booting up the testlab for the first time in a while, you will need to [unseal Vault](#restart-and-unseal-vault-after-a-deploy-or-reboot),
> and you might not have a valid token. To get working auth set up, run `./bootstrap-auth.sh --local` to copy over the
> system credentials from your testlab and you can use `kubectl` like usual, then `./login.sh --local` to properly auth
> using Vault and Keycloak.

To SSH in the testlab you can run: `ssh -i .vagrant/machines/default/hyperv/private_key vagrant@192.168.57.100`.
If you are installing (or re-installing) a new testlab, you need to trust the testlab's SSH server key:

    chmod 600 .vagrant/machines/default/hyperv/private_key
    ssh-keygen -R 192.168.57.100
    ssh -i .vagrant/machines/default/hyperv/private_key vagrant@192.168.57.100

Public DNS points every name under `testlab.omelette.gay` at the VM, so Keycloak (`auth.testlab.omelette.gay`), Vault
(`vault.testlab.omelette.gay`), Grafana (`monitoring.testlab.omelette.gay`) and any apps you're testing work without a
hosts file.

On first run, see [the bootstrapping doc](./docs/bootstrapping.md) for information on first deploying this, remembering
to specify the inventory as `testlab/inventory`. Following this, you can specify the following:

    ./login.sh --local
    uv run ansible-playbook -i testlab/inventory plays/configure-hosts.yml

Now you can apply the Terraform stacks, in order:

    ./terraform.sh --local apply all

Use `bootstrap`, `platform` or `apps` instead of `all` for a single stack, and `plan` instead of `apply` to see what
would change. Any further arguments are passed on to Terraform.

The tfstate for the testlab is local, stored in gitignored files.

# How To

For an overview of how the cluster is put together, see [the cluster overview](./docs/cluster-overview.md). For a
guide to investigating alerts and errors, see [diagnosing issues](./docs/diagnosing-issues.md). Past incidents are
written up in the [incident log](./docs/incidents/README.md), and the reasons behind significant decisions are recorded
as [architecture decision records](./docs/adr/README.md).

## Restart and unseal Vault after a deploy or reboot

Our Vault is not configured to "auto-unseal", so on first boot, it requires unseal codes (which are stored offline) to
be entered into it. The Vault chart doesn't restart Vault when its config changes, so after a deploy that changes it,
restart Vault yourself with `kubectl -n vault delete pod vault-0`.

You will then need to unseal Vault before the UI becomes available. You can do this by running `kubectl -n vault exec -it vault-0 -- vault operator unseal`
(if you are not logged into k8s at the time, you will need to SSH and run it on the host as root).

## Get into Vault when logging in with Keycloak is broken

If Vault is unsealed but won't let anyone log in through Keycloak, generate a temporary root token with the unseal keys.
On coven, try fixing it with a pull request first: CI logs in to Vault through GitHub, so it doesn't need Keycloak to
let it in to Vault. If the error is `Invalid client or Invalid client credentials`, Vault and Keycloak have different
client secrets, and increasing `vault_keycloak_secret_revision` in the environment's `platform/main.tf` gives both a new
one.

These commands are for the testlab. For coven, use `--context coven` and `https://vault.coven.omelette.gay`, and leave
out `VAULT_SKIP_VERIFY`. If your kubectl credentials have expired, get new ones with `./bootstrap-auth.sh`.

1. Vault 2 doesn't let you generate a root token without already having a token, unless its config allows it. Run
   `kubectl --context local -n vault edit configmap vault-config` and add this line below `ui = true`:

       enable_unauthenticated_access = ["generate-root"]

   Then restart Vault with `kubectl --context local -n vault delete pod vault-0`, and
   [unseal it](#restart-and-unseal-vault-after-a-deploy-or-reboot).
2. Generate the token. Do this in your own terminal, not through an AI agent, so the token doesn't end up in its
   conversation. If Vault needs more than one unseal key, repeat the third `generate-root` command for each of them:

       export VAULT_ADDR=https://vault.testlab.omelette.gay VAULT_SKIP_VERIFY=1
       OTP=$(vault operator generate-root -generate-otp)
       vault operator generate-root -init -otp="$OTP"
       vault operator generate-root    # asks for an unseal key, and prints the encoded token after the last one
       read -r ENCODED                 # paste the encoded token
       export VAULT_TOKEN=$(vault operator generate-root -decode="$ENCODED" -otp="$OTP")

3. Fix the problem in the same terminal, which now uses the root token. On the testlab, that's usually
   `./terraform.sh --local apply platform`.
4. Check that `./login.sh --local` works in another terminal, then revoke the root token in the first one:

       vault token revoke -self && unset VAULT_TOKEN ENCODED OTP

5. Take the line back out of the ConfigMap, then restart and unseal Vault again. Terraform won't do this for you, as it
   doesn't notice changes made to the ConfigMap by hand.

## Log in to the Vault UI

Go to the [Vault login page](http://vault.coven.omelette.gay) and select method "OIDC", role "admin" and under more options
set mount path to "keycloak".

## Stop crashes on Mac

When trying to read secrets from Vault, Python will regularly crash. You can avoid this by running `export OBJC_DISABLE_INITIALIZE_FORK_SAFETY=YES`
before running Ansible.

## Debug Traefik

One of the best ways to look at Traefik issues is to interrogate the state via the Traefik dashboard. This is
enabled in "insecure" mode on our cluster, but this is okay as it's not directly exposed anywhere. To see it,
we'll need to be logged into the cluster and then create a port forward to our local machine to look at it.

    kubectl -n kube-system port-forward deployments/traefik 8080:8080

We can now visit http://localhost:8080/dashboard/ to view the dashboard.

## Access the Longhorn console

     kubectl -n longhorn-system port-forward svc/longhorn-frontend 8080:80

You can now visit http://localhost:8080/ to view the Longhorn dashboard.

## Configure users for SSH

There is a group var called `ssh_users` which consists of usernames and SSH keys which can sudo. You can configure this group var
to add a new user and the SSH keys that user can connect from. An existing SSH user will first need to run the
Ansible playbook to then add your account to it!

## Fix file permissions in WSL

You will need to edit WSL's config to let permissions to be read correctly. Edit /etc/wsl.conf and add:

    [automount]
    options = "metadata,umask=022,fmask=111"

This however will stop us executing some Windows files that we need to run Vagrant, to fix this, in your WSL
environment, create a file `/etc/systemd/system/mnt-c-WINDOWS.mount`:

    [Unit]
    Description=remount Windows allowing exec bits
    After=mnt-c.mount

    [Mount]
    What=C:/WINDOWS
    Where=/mnt/c/WINDOWS
    Type=drvfs
    Options=

    [Install]
    WantedBy=multi-user.target

And also `/etc/systemd/system/mnt-c-Program\x20Files.mount` (be careful of the `\` here, that will need escaping again in the shell).

    [Unit]
    Description=remount Program Files allowing exec bits
    After=mnt-c.mount

    [Mount]
    What=C:/Program Files
    Where=/mnt/c/Program Files
    Type=drvfs
    Options=

    [Install]
    WantedBy=multi-user.target

Now `systemctl daemon-reload` and `systemctl enable mnt-c-WINDOWS.mount`, `sudo systemctl enable 'mnt-c-Program\x20Files.mount'`
and in a Windows terminal, run `wsl --shutdown`. Next time you load your WSL instance it will now have file permissions correctly configured.

## Linux tab completion for kubectl objects

First make sure that Bash-Completion is installed: `sudo apt install bash-completion`

Once Base-Completion is installed you'll need to run the following to enable kubectl autocompletion in bash for the entire system:

    kubectl completion bash | sudo tee /etc/bash_completion.d/kubectl > /dev/null
    sudo chmod a+r /etc/bash_completion.d/kubectl
