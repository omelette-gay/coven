# Testlab

The testlab is a Hyper-V VM for testing our Ansible scripts and deployments, so it needs Windows 11 Pro with
[Hyper-V turned on](https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/get-started/install-hyper-v).
In WSL, install `qemu-utils` (`sudo apt install qemu-utils`) as well as the prerequisites in the [README](../README.md#getting-started). Then choose a folder on a
Windows drive to keep the VM in, outside this repo, and set it in your `~/.bash_profile` (or `~/.profile` if you don't
have one):

    export TESTLAB_DIR=/mnt/d/coven-testlab

Its disk can grow to 100 GB. Then, in a new shell, run:

    ./testlab.sh up

The first time, this downloads Rocky's cloud image and creates the VM from it. After that, it starts the VM you have.
The other commands are:

- `./testlab.sh down` shuts it down
- `./testlab.sh reboot` restarts it
- `./testlab.sh destroy` deletes the VM and everything on it, so the next `up` starts from scratch
- `./testlab.sh ssh` opens a shell on it, or runs a command, e.g. `./testlab.sh ssh uptime`

Windows asks for admin access when `up` or `destroy` needs to control Hyper-V. The VM takes 14 GB of memory
while it's running.

> [!IMPORTANT]
> Although most of the dependencies are one time install per machine and managed using your regular package manager,
> the external Ansible roles we use are not, and you will need to update these periodically for your test lab:
> `uv run ansible-galaxy install -r requirements.yml`.

> [!TIP]
> If you're booting up the testlab for the first time in a while, you will need to [unseal Vault](./vault.md#restarting-and-unsealing),
> and you might not have a valid token. To get working auth set up, run `./bootstrap-auth.sh --local` to copy over the
> system credentials from your testlab and you can use `kubectl` like usual, then `./login.sh --local` to properly auth
> using Vault and Keycloak.

Public DNS points every name under `testlab.omelette.gay` at the VM, so Keycloak (`auth.testlab.omelette.gay`), Vault
(`vault.testlab.omelette.gay`), Grafana (`monitoring.testlab.omelette.gay`) and any apps you're testing work without a
hosts file.

On first run, see [the bootstrapping doc](./bootstrapping.md) for information on first deploying this, remembering
to specify the inventory as `testlab/inventory`. Following this, you can specify the following:

    ./login.sh --local
    uv run ansible-playbook -i testlab/inventory plays/configure-hosts.yml

Now you can apply the Terraform stacks, in order:

    ./terraform.sh --local apply all

Use `bootstrap`, `platform` or `apps` instead of `all` for a single stack, and `plan` instead of `apply` to see what
would change. Any further arguments are passed on to Terraform.

The tfstate for the testlab is local, stored in gitignored files.
