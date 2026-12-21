# `HelmDeployFailed` missed k3s's `gateway-api-crd` chart failing to upgrade every 6 seconds for three days

| | |
|---|---|
| **Status** | Resolved |
| **Detected** | 2026-12-08 ~20:05 UTC, by hand: `helm list` showed `gateway-api-crd` at revision 48,464. No alert reported it |
| **Impact started** | 2026-12-05 13:33 UTC |
| **Resolved** | 2026-12-17 14:05 UTC, when the chart upgraded on k3s v1.37.4+k3s1 |
| **Severity** | Minor (no service affected, but a monitoring blind spot and 12 days of extra load on the control plane) |
| **Alerts** | `HelmDeployFailed`, which should have fired throughout but only fired once, for 90 seconds |

## Summary

An upgrade to k3s v1.37.3 brought a packaged `gateway-api-crd` chart that helm-controller can't upgrade, because of an
upstream bug. helm-controller retried it about every 6 seconds for 12 days, and each attempt was a new Helm revision.
`HelmDeployFailed` should have caught this, but helm-exporter labels its series with the revision, so each one lasted a
few seconds and none lasted the rule's one minute. This fixes the Helm alert rules so that they can't be reset by a
changing revision, and adds one for a release that's being upgraded over and over. The loop itself stopped when k3s
v1.37.4+k3s1 shipped the upstream fix.

## Impact

- No service was affected. Nothing on the cluster uses the Gateway API, and its CRDs stayed intact at v1.6.3. They
  couldn't be upgraded to v1.7.0 until the loop was fixed.
- Load on the control plane, comparing the hour before 2026-12-08 20:10 UTC with the same hour four days earlier:
  - API server writes went from 8.7 to 20.9 requests/s, and all requests from 18 to 64 requests/s. About 14,000
    short-lived job pods a day run on strix.
  - The k3s datastore went from about 370 MB to 0.6–0.85 GB. Compaction keeps it there rather than letting it keep
    growing.
  - kine's mean SQL time rose from 0.08 to 0.23 ms. `Slow SQL` warnings didn't increase.
  - strix's non-idle CPU went from about 1.2 to 2.5 cores. Not all of that is necessarily from this.
- The 6-hourly datastore snapshots grew from 170 MB to 496 MB, roughly tripling what's kept in GCS over 14 days.
- Prometheus's head series went from about 424,000 to 533,000. This is probably mostly from per-pod series for the
  job pods, but that wasn't checked.
- Helm's history limit kept the release's Secrets to 10 (plus revision 1), so they didn't pile up.

## Timeline

| Time (UTC) | Event |
|---|---|
| 2026-12-02 20:32 | k3s v1.37.3+k3s1 is released, with gateway-api-crd 1.7.1 and klipper-helm `v0.14.0-build20261106` |
| 2026-12-04 06:30 | The first upstream report, [k3s-io/k3s#15097](https://github.com/k3s-io/k3s/issues/15097) |
| 2026-12-05 13:26–13:27 | Two unrelated Renovate pull requests are merged. The host playbook runs on every push to `main` |
| 2026-12-05 13:32 | The playbook installs k3s v1.37.3+k3s1 on strix, as no version is pinned and it's the latest stable release |
| 2026-12-05 13:33 | The first failed upgrade of `gateway-api-crd`. helm-controller retries it about every 6 seconds from now on, and `HelmDeployFailed` goes `pending` and stays there |
| 2026-12-07 21:51–21:54 | During the rolling reboot ([2026-12-07 incident](./2026-12-07-rolling-reboot-left-all-cnpg-instances-on-one-node.md)), helm-controller is down long enough for one revision to last 2.5 minutes. `HelmDeployFailed` fires from 21:53:02 and resolves at 21:54:32, among that night's other alerts |
| 2026-12-07 23:04 | Upstream fixes the bug in klipper-helm ([k3s-io/klipper-helm#151](https://github.com/k3s-io/klipper-helm/pull/151)) |
| 2026-12-08 ~20:05 | Noticed by hand at revision 48,464 |
| 2026-12-08 ~20:15 | Cause found. [#213](https://github.com/omelette-gay/coven/issues/213) opened to track the loop |
| 2026-12-17 13:55 | [#275](https://github.com/omelette-gay/coven/pull/275) merged, upgrading k3s to v1.37.4+k3s1, which has the fixed klipper-helm |
| 2026-12-17 14:05:39 | After three more failures, the upgrade succeeds at revision 176,045. There have been no new revisions since |

## Root cause

**The upgrade loop.** k3s's packaged `gateway-api-crd` HelmChart sets `takeOwnership: true` and
`forceConflicts: true`. helm-controller turns server-side apply off whenever `takeOwnership` is set, so the job runs
`helm upgrade --server-side=false --force-conflicts=true`, which Helm 4 rejects. klipper-helm, the job's image, is meant
to drop `--force-conflicts` in that case, but its check is `[[ "${SERVER_SIDE}" == ^false$ ]]`. With `==` the right-hand
side is a glob, not a regex, so it never matches. With `failurePolicy: retry` the job exits 0 after the failure, and
helm-controller starts another straight away because the release is still `failed`. `traefik-crd` has the same
`forceConflicts`, but no `takeOwnership`, so it upgraded fine. The details and upstream links are in
[#213](https://github.com/omelette-gay/coven/issues/213).

**Why it arrived unannounced.** k3s isn't pinned, so the host playbook installs the latest stable release on every run,
and it runs on every push to `main`. The upgrade came with two unrelated pull requests, so nobody was watching for a
k3s upgrade or knew one had happened.

**Why the alert missed it.** helm-exporter's `helm_chart_info` has `revision` and `updated` labels, as well as the
exporter's own `pod` and `instance`. `HelmDeployFailed` was `helm_chart_info < 0` with `for: 1m`. Each new revision
starts a new series, which starts the `for` clock again, so a release that fails over and over never fires. That's the
case where the alert matters most. A release that fails once and stays failed does fire, which is the case the rule was
written for. In three days, only one of about 8,000 failed series lasted a minute: the one during the rolling reboot.
`HelmDeployStuck` and `HelmDeployUnknown` had the same weakness, though a stuck release doesn't change revision.

## How we found it

Someone noticed the revision number in `helm list -A` by hand. Then:

```shell
helm history gateway-api-crd -n kube-system --max 10           # a failed revision every ~6 s, all with the same error
kubectl get helmchart gateway-api-crd -n kube-system -o yaml   # owned by a k3s Addon; takeOwnership and forceConflicts
kubectl -n kube-system logs job/helm-install-gateway-api-crd   # the script's trace shows the `==` check failing
kubectl get job helm-install-gateway-api-crd -n kube-system -o yaml | grep -A1 -E 'SERVER_SIDE|FORCE_CONFLICTS'
```

In Loki, the first failure is at 2026-12-05 13:33:01:

```logql
{namespace="kube-system", container="helm"} |= "UPGRADE FAILED"
```

The alert's history in Prometheus: `ALERTS{alertname="HelmDeployFailed"}` was `pending` for three days and `firing` once.
`count by (release) (count_over_time(helm_chart_info{release="gateway-api-crd"}[1h]))` is 120, one series per
revision. The costs come from `apiserver_request_total{job="apiserver"}` (k3s runs every control plane component in one
process, so the same series is scraped by five jobs: filter on one), `apiserver_storage_size_bytes`,
`kine_sql_time_seconds` and `k3s_datastore_backup_size_bytes`.

## Resolution

The Helm alert rules, in [helm.yaml](../../tfmodules/kube-prometheus-stack/values/alerts/helm.yaml), now aggregate to
one series per release (`min by (namespace, release)` or `max by (namespace, release)`), so a new revision doesn't reset
`for`. `HelmDeployFailed` also has `keep_firing_for: 10m`: a release being retried is briefly `pending` during each
attempt, and without it the alert would fire and resolve again with every one. Run against the last three days, the new
expression is never false for more than 5 minutes in a row. A new rule, `HelmReleaseUpgradeLoop`, fires when a release
has had more than 20 revisions in an hour, which catches a loop even if every upgrade succeeds. Over the 10 days
Prometheus keeps, nothing except `gateway-api-crd` (120 an hour) came close: self-deploying apps reach about 10.

`HelmDeployFailed` and `HelmReleaseUpgradeLoop` then fired for `gateway-api-crd` until the loop was fixed, which
confirmed the new rules work. The exception was while helm-exporter's target was down
([2026-12-14 incident](./2026-12-14-helm-exporter-target-down-after-moving-to-grimhilde.md)), when they had no data.

The loop was fixed by k3s v1.37.4+k3s1 ([#275](https://github.com/omelette-gay/coven/pull/275)), which ships
klipper-helm `v0.14.2-build20261207`. The workaround described in
[#213](https://github.com/omelette-gay/coven/issues/213), a `HelmChartConfig` that sets `forceConflicts: false`,
wasn't needed. Checked on 2026-12-21:

- `gateway-api-crd` is still at revision 176,045 and `deployed`, the CRDs are at v1.7.0, and no Helm alerts are firing.
- API server writes are back to about 9 requests/s, from about 20 during the loop.
- The datastore fell from 0.8–0.97 GB to about 0.6 GB, and its snapshots from 470–610 MB to about 310 MB. Both have been
  roughly level since 2026-12-18, but they're still above the 370 MB and 170 MB from before the loop. Why wasn't
  established. The largest resource in the datastore is now Trivy's SBOM reports, at about 140 MB.

## Lessons

- **Went well:** Helm's history limit and kine's compaction kept the costs bounded. The investigation found the cause
  in the job's own log, and upstream had already reported and fixed it.
- **Didn't go well:** an alert with `for` on a metric whose labels change is blind to exactly the churn it should
  catch. It was pending for three days, and nobody looks at pending alerts. The one time it did fire, it resolved
  itself after 90 seconds, among a rolling reboot's alerts.
- **Didn't go well:** a k3s upgrade happened as a side effect of merging unrelated pull requests, so there was no
  chance to read its known issues first, or to link it to the problem afterwards.
- **Got lucky:** the chart that broke was for CRDs nothing uses. A k3s upgrade that broke Traefik's chart in the same
  way would have been far more serious.

## Follow-up actions

- [x] Remove the loop once k3s ships klipper-helm `v0.14.1-build20261207` or later, and check that the datastore and
  snapshot sizes fall back ([#213](https://github.com/omelette-gay/coven/issues/213)). They fell, but not all the
  way: see [Resolution](#resolution)
- [x] Pin the k3s version, and have Renovate raise a pull request when the stable channel moves, so k3s only upgrades
  when we mean it to ([#215](https://github.com/omelette-gay/coven/pull/215))

## References

- [#213](https://github.com/omelette-gay/coven/issues/213), tracking the loop, and
  [#275](https://github.com/omelette-gay/coven/pull/275), the k3s upgrade that fixed it
- Upstream: [k3s-io/k3s#15097](https://github.com/k3s-io/k3s/issues/15097),
  [k3s-io/k3s#15100](https://github.com/k3s-io/k3s/issues/15100),
  [k3s-io/k3s#15101](https://github.com/k3s-io/k3s/issues/15101), the fix in
  [k3s-io/klipper-helm#151](https://github.com/k3s-io/klipper-helm/pull/151), and the k3s bump in
  [k3s-io/k3s#15124](https://github.com/k3s-io/k3s/pull/15124)
- [Diagnosing issues: Helm alerts](../diagnosing-issues.md#helmdeployfailed--helmdeploystuck--helmdeployunknown--helmreleaseupgradeloop)
