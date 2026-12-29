# Running Vault

How to unseal Vault and get into it. [Secrets](./secrets.md) covers what we keep in it and how it's used.

## Restarting and unsealing

**Only humans hold the unseal keys.** AI agents should never try to unseal or initialise Vault.

Our Vault is not configured to "auto-unseal", so on first boot, it requires unseal codes (which are stored offline) to
be entered into it. The Vault chart doesn't restart Vault when its config changes, so after a deploy that changes it,
restart Vault yourself with `kubectl -n vault delete pod vault-0`.

You will then need to unseal Vault before the UI becomes available. You can do this by running `kubectl -n vault exec -it vault-0 -- vault operator unseal`
(if you are not logged into k8s at the time, you will need to SSH and run it on the host as root).

To check whether it's sealed, without changing anything: `kubectl -n vault exec vault-0 -- vault status`.

## Logging in to the UI

Go to the [Vault login page](https://vault.coven.omelette.gay) and select method "OIDC", role "admin" and under more options
set mount path to "keycloak".

## Getting in when logging in with Keycloak is broken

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
   [unseal it](#restarting-and-unsealing).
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
