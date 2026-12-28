#!/bin/sh
# Check a restored copy of Vault's volume: read every file, check that they're as recent as the backup, and start Vault
# on them. It stays sealed, so only unsealing it by hand would prove more.
set -eu

find /restored -type f -exec cat {} + >/dev/null
echo "Read $(find /restored -type f | wc -l) files, $(du -sh /restored 2>/dev/null | cut -f1)"

# Vault writes whenever anything logs in, so there's always something from the day before the backup
taken=$(date -u -D '%Y-%m-%dT%H:%M:%SZ' -d "$SNAPSHOT_TIME" +%s)
newest=$(find /restored/core /restored/sys /restored/logical -type f -exec stat -c %Y {} + | sort -n | tail -n 1)
echo "The newest file was written $(((taken - newest) / 60)) minutes before the backup"
if [ $((taken - newest)) -gt 86400 ]; then
  echo "That's more than a day" >&2
  exit 1
fi

cat >/tmp/vault.hcl <<'HCL'
disable_mlock = true
listener "tcp" {
  address     = "127.0.0.1:8200"
  tls_disable = 1
}
storage "file" {
  path = "/restored"
}
HCL
export VAULT_ADDR=http://127.0.0.1:8200
vault server -config=/tmp/vault.hcl >/tmp/vault.log 2>&1 &

attempts=0
# 2 means it's up, and sealed
while status=0; vault status -format=json >/tmp/status.json 2>/dev/null || status=$?; [ "$status" -ne 2 ]; do
  attempts=$((attempts + 1))
  if [ "$attempts" -ge 30 ]; then
    echo "Vault didn't start" >&2
    cat /tmp/vault.log >&2
    exit 1
  fi
  sleep 2
done

if ! grep -q '"initialized": true' /tmp/status.json || ! grep -q '"sealed": true' /tmp/status.json; then
  echo "Vault isn't initialised and sealed:" >&2
  cat /tmp/status.json >&2
  exit 1
fi
echo "Vault started, and is initialised and sealed"
