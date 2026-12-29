# Working in public

This repository is public: everything committed, every pull request and comment, and every Actions log can be read by
anyone. This doc covers what must never go in. The GitHub settings that keep CI's credentials safe are in [CI and its
credentials](./ci.md#repository-settings). See
[ADR 005](./adr/005-publish-a-filtered-copy-of-this-repository-as-coven.md) for why we went public.

## Never commit

Check this before opening a pull request, and before pasting anything into an issue or comment.

- **Secrets of any kind**: tokens, passwords, private keys, kubeconfigs, Vault tokens, `.env` files. Secrets live in
  Vault ([secrets.md](./secrets.md)). `.gitignore` covers Terraform state, plans and crash logs, but not everything.
- **Our home address**, or anything that pins it down: house number and street, postcode, coordinates or map links.
- **Personal email addresses** in commits. Use your GitHub noreply address for this repository:
  `git config user.email <id>+<login>@users.noreply.github.com`.
- **Unchecked output from the cluster**, pasted into issues, pull requests or incident write-ups. Check it for tokens,
  certificates' private keys and `Secret` data first.
- **In Terraform:** never `nonsensitive()`. Mark outputs `sensitive`. Get secrets into charts by reference
  (`existingSecret` and External Secrets) or write-only arguments, never as plain Helm values.
- **In workflows:** pass secrets to `run:` steps through `env:`, never `${{ secrets.* }}` or `${{ inputs.* }}` in the
  script itself (GitHub prints the script, and masking isn't reliable for multi-line values). Don't print config. Give
  Ansible tasks that handle secrets `no_log: true`, and don't add `-v` or `--diff` to Ansible in CI.

Some things look sensitive but are fine to publish, and were decided deliberately when we went public
([#124](https://github.com/omelette-gay/coven/issues/124)):

- host names, including the `gs` in home host names, LAN ranges and internal addresses
- public IP addresses, which are in DNS anyway
- GCP project IDs and numbers, the workload identity provider path, and the k3s CA certificate (public, not the key)

Secret scanning with push protection blocks the secret formats GitHub recognises, and the plan job scans plans with
gitleaks before posting them. Neither catches everything, so the checklist still applies.
