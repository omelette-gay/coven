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

## Testing that a backup can be unsealed

The monthly restore test only shows that Vault's volume comes back (see
[testing volume restores](./backups-and-recovery.md#testing-volume-restores)). This unseals a copy of it, which proves
that the backup and our unseal keys work together. Do it again if the unseal keys are changed, once there's been a
backup since.

| Date | Backup | Result |
|---|---|---|
| 2026-12-31 | 2026-12-30 19:30 UTC, Vault 2.2.2 | Unsealed. All three keys work |

**The copy has to be cut off from everything before it's unsealed.** It then holds every real secret, and acts like the
live Vault: it cleans up expired leases, which could delete Kubernetes accounts from the real cluster. An AI agent can
do everything here except enter the keys, but has to ask first, as it changes coven.

1. Make a namespace that nothing can get into or out of:

   ```shell
   kubectl --context coven apply -f - <<'YAML'
   apiVersion: v1
   kind: Namespace
   metadata: {name: vault-unseal-test, labels: {pod-security.kubernetes.io/enforce: restricted}}
   ---
   apiVersion: networking.k8s.io/v1
   kind: NetworkPolicy
   metadata: {name: deny-everything, namespace: vault-unseal-test}
   spec: {podSelector: {}, policyTypes: [Ingress, Egress]}
   YAML
   ```

2. Restore the newest backup to a new volume on grimhilde. This doesn't touch the live one:

   ```shell
   LIVE=$(kubectl --context coven get pvc data-vault-0 -n vault -o jsonpath='{.spec.volumeName}')
   BACKUP=$(kubectl --context coven get backups.longhorn.io -n longhorn-system -l backup-volume=$LIVE -o json |
     jq -r '[.items[].status | select(.state == "Completed")] | max_by(.snapshotCreatedAt).url')
   kubectl --context coven create -f - <<YAML
   apiVersion: longhorn.io/v1beta2
   kind: Volume
   metadata: {name: vault-unseal-test-copy, namespace: longhorn-system}
   spec:
     fromBackup: "$BACKUP"
     numberOfReplicas: 1
     frontend: blockdev
     accessMode: rwo
     restoreVolumeRecurringJob: disabled
     topologyRequirement: [{zone: gs, region: ""}]
   YAML
   kubectl --context coven get volumes.longhorn.io vault-unseal-test-copy -n longhorn-system -w
   ```

   Wait until it's `detached` again after being `attached`.

3. Start the copy, with the image the live Vault uses. The volume is deleted with its claim:

   ```shell
   kubectl --context coven apply -f - <<'YAML'
   apiVersion: v1
   kind: PersistentVolume
   metadata:
     name: vault-unseal-test-copy
     annotations: {pv.kubernetes.io/provisioned-by: driver.longhorn.io}
   spec:
     capacity: {storage: 10Gi}
     accessModes: [ReadWriteOnce]
     storageClassName: longhorn
     persistentVolumeReclaimPolicy: Delete
     claimRef: {namespace: vault-unseal-test, name: vault-copy}
     csi: {driver: driver.longhorn.io, fsType: ext4, volumeHandle: vault-unseal-test-copy}
     nodeAffinity:
       required:
         nodeSelectorTerms:
           - matchExpressions: [{key: topology.kubernetes.io/zone, operator: In, values: [gs]}]
   ---
   apiVersion: v1
   kind: PersistentVolumeClaim
   metadata: {name: vault-copy, namespace: vault-unseal-test}
   spec:
     accessModes: [ReadWriteOnce]
     storageClassName: longhorn
     volumeName: vault-unseal-test-copy
     resources: {requests: {storage: 10Gi}}
   ---
   apiVersion: v1
   kind: ConfigMap
   metadata: {name: config, namespace: vault-unseal-test}
   data:
     vault.hcl: |
       disable_mlock = true
       api_addr = "http://127.0.0.1:8200"
       cluster_addr = "https://127.0.0.1:8201"
       listener "tcp" {
         tls_disable = 1
         address = "127.0.0.1:8200"
         cluster_address = "127.0.0.1:8201"
       }
       storage "file" {
         path = "/vault/data"
       }
   ---
   apiVersion: v1
   kind: Pod
   metadata: {name: vault-copy, namespace: vault-unseal-test}
   spec:
     automountServiceAccountToken: false
     enableServiceLinks: false
     restartPolicy: Never
     nodeSelector: {topology.kubernetes.io/zone: gs}
     tolerations: [{key: coven.omelette.gay/location, operator: Exists, effect: NoSchedule}]
     securityContext:
       runAsNonRoot: true
       runAsUser: 100
       runAsGroup: 1000
       fsGroup: 1000
       fsGroupChangePolicy: OnRootMismatch
       seccompProfile: {type: RuntimeDefault}
     containers:
       - name: vault
         image: hashicorp/vault:2.2.2
         command: [vault, server, -config=/config/vault.hcl]
         env: [{name: VAULT_ADDR, value: "http://127.0.0.1:8200"}, {name: HOME, value: /tmp}]
         resources: {requests: {cpu: 20m, memory: 512Mi}}
         securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
         volumeMounts: [{name: data, mountPath: /vault/data}, {name: config, mountPath: /config}]
     volumes:
       - {name: data, persistentVolumeClaim: {claimName: vault-copy}}
       - {name: config, configMap: {name: config}}
   YAML
   ```

4. Check that it's cut off, while it's still sealed. **If any of these says `REACHED`, stop and delete it:**

   ```shell
   API=$(kubectl --context coven get service kubernetes -n default -o jsonpath='{.spec.clusterIP}')
   VAULT=$(kubectl --context coven get service vault -n vault -o jsonpath='{.spec.clusterIP}')
   DNS=$(kubectl --context coven get service kube-dns -n kube-system -o jsonpath='{.spec.clusterIP}')
   for target in "$API 443" "$VAULT 8200" "$DNS 53" "1.1.1.1 443"; do
     kubectl --context coven exec vault-copy -n vault-unseal-test -- \
       sh -c "nc -z -w 3 $target && echo 'REACHED $target' || echo 'blocked $target'"
   done
   ```

5. Unseal it in your own terminal, not through an AI agent. Run this once for each key:

   ```shell
   kubectl --context coven -n vault-unseal-test exec -it vault-copy -- vault operator unseal
   ```

   It works if it says `Sealed false` after the second key. To test the third, delete the pod, repeat steps 3 and 4
   (which only make the pod again), and unseal it with that key and one of the others.
6. Delete it all, and check that the volume has gone:

   ```shell
   kubectl --context coven delete namespace vault-unseal-test
   kubectl --context coven get pv,volumes.longhorn.io -A | grep vault-unseal-test
   ```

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
