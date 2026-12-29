"""Restore a CNPG database's backup into a scratch cluster, or delete that cluster (see this module's README).

`restore` looks up how much WAL the live database has archived, creates a cluster from its newest backup, and waits for
it to be ready. check.sh then checks it, and `delete` removes it. Set TARGET_TIME (ISO 8601) to restore to a point in
time instead, SERVER_NAME to restore a different archive in the database's folder, or SKIP_RECENT_CHECK if the live
database can't say what it has archived.

The cluster has the same name as the Job, so a retry replaces the one the last attempt left. It also belongs to the Job,
so Kubernetes deletes it with the Job if every attempt fails.
"""

import json
import os
import secrets
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://kubernetes.default.svc"
SERVICE_ACCOUNT = "/var/run/secrets/kubernetes.io/serviceaccount"
HEALTHY = "Cluster in healthy state"
UNRECOVERABLE = "Cluster is unrecoverable and needs manual intervention"
RESTORE_TIMEOUT = 45 * 60
# CNPG keeps retrying a restore that failed, so give it a chance before starting again
UNRECOVERABLE_TIMEOUT = 5 * 60
DELETE_TIMEOUT = 10 * 60
WAL_SEGMENT_SIZE = 16 * 1024 * 1024

NAMESPACE = os.environ["NAMESPACE"]
JOB_NAME = os.environ["JOB_NAME"]
CLUSTERS = f"/apis/postgresql.cnpg.io/v1/namespaces/{NAMESPACE}/clusters"

context = ssl.create_default_context(cafile=f"{SERVICE_ACCOUNT}/ca.crt")


def call(method, path, body=None):
    # Read each time, as the token is replaced while a long restore runs
    with open(f"{SERVICE_ACCOUNT}/token") as token_file:
        token = token_file.read()
    request = urllib.request.Request(
        API + path,
        method=method,
        data=None if body is None else json.dumps(body).encode(),
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json", "Accept": "application/json"},
    )
    with urllib.request.urlopen(request, context=context, timeout=30) as response:
        return json.load(response)


def wait_for(what, timeout, check):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            if result := check():
                return result
        except OSError as error:
            # The WireGuard tunnel to the API drops now and then
            if isinstance(error, urllib.error.HTTPError) and error.code < 500:
                raise
            print(f"Trying again after: {error}")
        time.sleep(5)
    sys.exit(f"Gave up waiting for {what} after {timeout}s")


def deleted():
    try:
        call("DELETE", f"{CLUSTERS}/{JOB_NAME}", {"kind": "DeleteOptions", "propagationPolicy": "Foreground"})
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return True
        raise
    return False


def delete_cluster():
    print(f"Deleting any {JOB_NAME} cluster")
    wait_for(f"{JOB_NAME} to be deleted", DELETE_TIMEOUT, deleted)


def query_prometheus(query):
    url = f"{os.environ['PROMETHEUS_URL']}/api/v1/query?{urllib.parse.urlencode({'query': query})}"
    with urllib.request.urlopen(url, timeout=30) as response:
        result = json.load(response)["data"]["result"]
    if not result:
        sys.exit("Prometheus doesn't know what WAL the live database has archived")
    return int(float(result[0]["value"][1]))


def last_archived_segment():
    """Where the newest WAL segment the live database has archived starts, as an LSN."""
    # Despite its name, the metric isn't an LSN: it's the last 16 digits of the segment's file name, which are the high
    # half of the LSN and the segment's number within it
    metric = (
        "cnpg_pg_stat_archiver_last_archived_wal_start_lsn"
        f'{{namespace="{os.environ["LIVE_NAMESPACE"]}", pod=~"{os.environ["LIVE_CLUSTER"]}-[0-9]+"}}'
    )
    value = query_prometheus(f"max({metric})")
    if value & 0xFFFFFFFF == 0:
        # Just after a failover, the last file the new primary archived is a timeline's history file, which comes out as
        # segment 0 of a position the database hasn't reached. In case this is one, use the lowest recent value from
        # either primary, ignoring the -1 of one that hadn't archived anything
        value = query_prometheus(f"min(min_over_time({metric}[15m]) >= 0)")
    if value < 0:
        sys.exit("The live database hasn't archived any WAL")
    high, segment = value >> 32, value & 0xFFFFFFFF
    return f"{high:X}/{segment * WAL_SEGMENT_SIZE:X}"


def restore():
    target_time = os.environ.get("TARGET_TIME")
    database = f"{os.environ['LIVE_NAMESPACE']}/{os.environ['LIVE_CLUSTER']}"

    with open("/scripts/cluster.json") as manifest_file:
        cluster = json.load(manifest_file)

    if server_name := os.environ.get("SERVER_NAME"):
        cluster["spec"]["externalClusters"][0]["plugin"]["parameters"]["serverName"] = server_name
        print(f"Using the archive {server_name}")

    if target_time:
        cluster["spec"]["bootstrap"]["recovery"]["recoveryTarget"] = {"targetTime": target_time}
        print(f"Restoring {database} to {target_time}")
    elif os.environ.get("SKIP_RECENT_CHECK"):
        print(f"Restoring {database}, without checking how recent it is")
    else:
        archived = last_archived_segment()
        with open("/shared/archived-lsn", "w") as archived_file:
            archived_file.write(archived)
        print(f"Restoring {database}, whose newest archived WAL segment starts at {archived}")

    delete_cluster()

    owner = [{"apiVersion": "batch/v1", "kind": "Job", "name": JOB_NAME, "uid": os.environ["JOB_UID"]}]
    # Named after the pod, as a retry can't replace the last attempt's
    secret_name = os.environ["POD_NAME"]
    password = secrets.token_urlsafe(32)
    call("POST", f"/api/v1/namespaces/{NAMESPACE}/secrets", {
        "apiVersion": "v1",
        "kind": "Secret",
        "metadata": {"name": secret_name, "ownerReferences": owner},
        "type": "kubernetes.io/basic-auth",
        "stringData": {"username": "postgres", "password": password},
    })
    with open(os.open("/shared/pgpass", os.O_WRONLY | os.O_CREAT, 0o600), "w") as pgpass:
        pgpass.write(f"*:*:*:postgres:{password}\n")

    cluster["metadata"] = {"name": JOB_NAME, "ownerReferences": owner}
    cluster["spec"]["superuserSecret"] = {"name": secret_name}
    started = time.monotonic()
    call("POST", CLUSTERS, cluster)

    last_phase = None
    unrecoverable_since = None

    def restored():
        nonlocal last_phase, unrecoverable_since
        status = call("GET", f"{CLUSTERS}/{JOB_NAME}").get("status", {})
        phase = status.get("phase")
        elapsed = int(time.monotonic() - started)
        if phase != last_phase:
            print(f"{elapsed}s: {phase}")
            last_phase = phase
        if phase != UNRECOVERABLE:
            unrecoverable_since = None
        elif unrecoverable_since is None:
            unrecoverable_since = elapsed
        elif elapsed - unrecoverable_since > UNRECOVERABLE_TIMEOUT:
            sys.exit(f"The restore keeps failing. Look at the logs of {JOB_NAME}'s pods")
        return phase == HEALTHY and status.get("readyInstances") == 1

    wait_for(f"{JOB_NAME} to be restored", RESTORE_TIMEOUT, restored)
    print(f"Restored in {int(time.monotonic() - started)}s")


if __name__ == "__main__":
    sys.stdout.reconfigure(line_buffering=True)
    {"restore": restore, "delete": delete_cluster}[sys.argv[1]]()
