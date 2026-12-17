# grimhilde's OS updates were blocked for eight weeks because the EPEL signing key was never imported

| | |
|---|---|
| **Status** | Resolved |
| **Detected** | 2026-12-17, by `NodeSystemdServiceFailed` for `dnf-automatic.service` on grimhilde, soon after the alert's metrics were turned on in #279 (the exact time is in Alertmanager) |
| **Impact started** | Unknown: between 2026-10-25 and 2026-12-11. No packages were installed after 2026-10-24, and the journal shows the failure from 2026-12-11, the earliest it goes back |
| **Resolved** | 2026-12-17 18:08 UTC |
| **Severity** | Minor |
| **Alerts** | `NodeSystemdServiceFailed` |

## Summary

`dnf-automatic` on grimhilde failed every day with `GPG check FAILED`, because an update to `epel-release` was signed
with the EPEL key and that key had never been imported into rpm. A failed key check fails the whole transaction, so
grimhilde took no OS updates at all, not just updates from EPEL. The fix makes `omelette.hostbase` import the EPEL key
when it enables EPEL.

## Impact

grimhilde received no OS updates, security fixes included, from 24 October until the fix was deployed. Nothing on the
cluster broke and no service was affected. strix was unaffected.

## Timeline

| Time (UTC) | Event |
|---|---|
| 2026-10-24 06:17 | Last packages installed on grimhilde by `dnf-automatic` |
| 2026-10-24 22:08 | `omelette.hostbase` installs `epel-release` on grimhilde (part of replacing Litestream, [ADR 001](../adr/001-replace-litestream-with-snapshots.md)) |
| 2026-10-24 22:10 | On strix, the EPEL key is imported when Ansible installs `rclone` from EPEL |
| Unknown, by 2026-12-11 | `epel-release` 10-9 is published; from then on `dnf-automatic` on grimhilde fails every morning |
| 2026-12-11 06:38 | Earliest failure in grimhilde's journal (it goes back no further) |
| 2026-12-17 16:54 | #279 merged, turning on the systemd collector behind `NodeSystemdServiceFailed` |
| 2026-12-17 | `NodeSystemdServiceFailed` fires for `dnf-automatic.service` on grimhilde |
| 2026-12-17 17:56 | #285 deployed; the EPEL key is imported on grimhilde |
| 2026-12-17 18:08 | `dnf-automatic`, started by hand, applies the backlog of updates and succeeds |

## Root cause

`omelette.hostbase` installs `epel-release`, which drops the key file `/etc/pki/rpm-gpg/RPM-GPG-KEY-EPEL-10` and points
the EPEL repos at it, but doesn't import the key into rpm's database. dnf imports a repo's key the first time it
installs a package from that repo with `-y` (as Ansible's `dnf` module does), but `dnf-automatic` never imports keys.

strix installs `rclone` from EPEL for the k3s datastore backups, so Ansible imported the key there two minutes after
enabling EPEL. Nothing on grimhilde comes from EPEL, so its key was never imported. The first time an EPEL package
installed on grimhilde had an update (`epel-release` itself), `dnf-automatic` refused it, and with it the rest of the
transaction.

Nothing alerted on it until now: `dnf-automatic` failing left its unit in the failed state, but systemd unit states
weren't collected until #279.

## How we found it

On grimhilde:

```shell
systemctl status dnf-automatic.service
journalctl -u dnf-automatic.service       # "Public key for epel-release-10-9.el10_3.noarch.rpm is not installed"
rpm -q gpg-pubkey --qf '%{SUMMARY}\n'     # only the Rocky key; strix also lists "Fedora (epel9)"
rpm -qa --last | head                     # nothing installed since 2026-10-24
```

## Resolution

`omelette.hostbase` now imports the EPEL key with `ansible.builtin.rpm_key` straight after installing `epel-release`
(#285). CI ran `configure-hosts.yml` when it merged, which imported the key on grimhilde at 17:56. Rather than wait
for the next morning's timer, we started `dnf-automatic.service` by hand, and it applied the backlog (11 packages
installed, 179 upgraded, 5 removed) and finished successfully at 18:08, clearing the alert. The backlog included a
kernel, so a reboot is needed; that is handled routinely through `NodeNeedsRestarting`, not as part of this incident.

## Lessons

- What went well: the new `NodeSystemdServiceFailed` alert caught this the day it was turned on.
- What didn't: a node went eight weeks without updates and nothing noticed. Whether a host works can depend on what
  else happens to be installed on it, as it did here with `rclone` on strix.
- Where we got lucky: no security problem we know of came from the missed updates.

## Follow-up actions

- [x] After the fix is deployed, check that the next `dnf-automatic` run on grimhilde succeeds and the alert clears

## References

- [ADR 001](../adr/001-replace-litestream-with-snapshots.md), which enabled EPEL on all hosts
- #279, which turned on the systemd unit metrics
- #285, the fix
