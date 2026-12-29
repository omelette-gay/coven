# 016: Run the testlab from Rocky's cloud image in Hyper-V, without Vagrant

| | |
|---|---|
| **Status** | Accepted |
| **Date** | 2026-12-29 |
| **Related** | #361, [testlab.sh](../../testlab.sh), [testlab/vm](../../testlab/vm/) |

## Context

The testlab was a Vagrant VM made from `generic/rocky9`, a third-party box. HashiCorp's registry, which hosted it, shuts
down on 31 December 2026, and no one publishes a Rocky box for Hyper-V that we'd want to rely on.

Vagrant's own future is doubtful too. Its last stable release was in August 2025, and a macOS update has since broken
its port forwarding without a release to fix it. Much of our Vagrant setup was working around it: patching its
installed files, starting on one network switch before moving to another, and keeping its files out of WSL.

We only run the testlab on Windows. Chris's Mac could run it, but hardly ever did.

## Decision

`./testlab.sh` creates, starts, stops and deletes one Hyper-V VM, made from Rocky's official cloud image. cloud-init
gives it a user, an SSH key and a static IP address on its first boot, and Ansible does everything else.

The image is pinned to a release and checked against its SHA-256. The testlab stays on Rocky 9, like strix.

## Alternatives considered

- **Repackaging Rocky's VirtualBox box for Hyper-V.** Its boot image has the drivers it would need, but it means
  writing a script that keeps us on Vagrant.
- **AlmaLinux's box**, which is published for Hyper-V. The least work, but less like coven, and still Vagrant.
- **Building our own box with Packer.** Much more to maintain, for the same result.
- **KVM inside WSL.** It wouldn't need admin access, but the VM would stop whenever WSL does and share its memory, and
  Windows browsers couldn't reach it without extra networking, which logging in with Keycloak needs.

## Consequences

- There's no box to find, build or host, and the testlab starts from an image Rocky maintains.
- The testlab doesn't run on macOS or Linux. Preparing the image is separate from the Hyper-V steps
  (`testlab/vm/hyperv.ps1`), so another hypervisor would only replace those.
- We maintain the script. It should stop at a VM we can SSH in to: anything more belongs in Ansible.
- Renovate doesn't update the pinned image. That matters little, as the VM updates its own packages.
