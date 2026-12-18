"""Switch each CNPG cluster's primary back to its preferred zone (see ADR 013).

For every Cluster labelled coven.omelette.gay/preferred-zone whose primary is in another zone, this asks CNPG for a
switchover to a ready standby in the preferred zone, as `kubectl cnpg promote` does. It leaves a cluster alone unless
it's healthy, with every instance ready and no switchover under way, and skips standbys on cordoned nodes, where CNPG
would only switch away again. Set DRY_RUN=true to only report what it would do.
"""

import datetime
import json
import os
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request

API = "https://kubernetes.default.svc"
SERVICE_ACCOUNT = "/var/run/secrets/kubernetes.io/serviceaccount"
PREFERRED_ZONE_LABEL = "coven.omelette.gay/preferred-zone"
ZONE_LABEL = "topology.kubernetes.io/zone"
HEALTHY = "Cluster in healthy state"
SWITCHOVER = "Switchover in progress"
DRY_RUN = os.environ.get("DRY_RUN") == "true"

context = ssl.create_default_context(cafile=f"{SERVICE_ACCOUNT}/ca.crt")
with open(f"{SERVICE_ACCOUNT}/token") as token_file:
    token = token_file.read()


def call(method, path, body=None, content_type="application/json"):
    request = urllib.request.Request(
        API + path,
        method=method,
        data=None if body is None else json.dumps(body).encode(),
        headers={"Authorization": f"Bearer {token}", "Content-Type": content_type, "Accept": "application/json"},
    )
    with urllib.request.urlopen(request, context=context) as response:
        return json.load(response)


def is_ready(pod):
    conditions = pod.get("status", {}).get("conditions", [])
    return any(c["type"] == "Ready" and c["status"] == "True" for c in conditions)


def main():
    nodes = {node["metadata"]["name"]: node for node in call("GET", "/api/v1/nodes")["items"]}

    def zone(node_name):
        return nodes.get(node_name, {}).get("metadata", {}).get("labels", {}).get(ZONE_LABEL)

    def schedulable(node_name):
        return node_name in nodes and not nodes[node_name]["spec"].get("unschedulable", False)

    selector = urllib.parse.quote(PREFERRED_ZONE_LABEL)
    clusters = call("GET", f"/apis/postgresql.cnpg.io/v1/clusters?labelSelector={selector}")["items"]
    failed = False

    for cluster in clusters:
        namespace = cluster["metadata"]["namespace"]
        name = cluster["metadata"]["name"]
        preferred = cluster["metadata"]["labels"][PREFERRED_ZONE_LABEL]
        status = cluster.get("status", {})
        primary = status.get("currentPrimary")
        where = f"{namespace}/{name}"

        pod_selector = urllib.parse.quote(f"cnpg.io/cluster={name},cnpg.io/podRole=instance")
        pods = {
            pod["metadata"]["name"]: pod
            for pod in call("GET", f"/api/v1/namespaces/{namespace}/pods?labelSelector={pod_selector}")["items"]
        }
        primary_node = pods.get(primary, {}).get("spec", {}).get("nodeName")

        if zone(primary_node) == preferred:
            continue

        if (
            status.get("phase") != HEALTHY
            or status.get("targetPrimary") != primary
            or status.get("readyInstances") != cluster["spec"]["instances"]
        ):
            print(f"{where}: primary {primary} is outside {preferred}, but the cluster isn't settled "
                  f"({status.get('phase')}, {status.get('readyInstances')}/{cluster['spec']['instances']} ready); "
                  "waiting")
            continue

        candidates = sorted(
            pod_name
            for pod_name, pod in pods.items()
            if pod_name != primary
            and zone(pod["spec"].get("nodeName")) == preferred
            and schedulable(pod["spec"].get("nodeName"))
            and is_ready(pod)
        )
        if not candidates:
            print(f"{where}: primary {primary} is outside {preferred}, with no ready standby there on a schedulable "
                  "node; waiting")
            continue

        target = candidates[0]
        if DRY_RUN:
            print(f"{where}: would switch over from {primary} ({zone(primary_node)}) to {target} ({preferred})")
            continue

        # What `kubectl cnpg promote` does. The resourceVersion makes it fail rather than overwrite a status that
        # changed since it was read
        timestamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")
        patch = {
            "metadata": {"resourceVersion": cluster["metadata"]["resourceVersion"]},
            "status": {
                "targetPrimary": target,
                "targetPrimaryTimestamp": timestamp,
                "phase": SWITCHOVER,
                "phaseReason": f"Switching over to {target}",
            },
        }
        try:
            call("PATCH", f"/apis/postgresql.cnpg.io/v1/namespaces/{namespace}/clusters/{name}/status",
                 patch, "application/merge-patch+json")
            print(f"{where}: switching over from {primary} ({zone(primary_node)}) to {target} ({preferred})")
        except urllib.error.HTTPError as error:
            print(f"{where}: couldn't switch over to {target}: {error.code} {error.read().decode()}", file=sys.stderr)
            failed = True

    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
