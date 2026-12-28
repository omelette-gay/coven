"""Restore a Longhorn volume's backup into a scratch volume, check it, and delete it (see this module's README).

Finds the volume behind CLAIM (namespace/name) and its newest backup, or the one named in BACKUP. Then does what a real
restore does: makes a volume from the backup, a PV for the volume and a claim for the PV, and runs a pod on it, from
/config/pod.json, which has to succeed. The pod uses the same image as STATEFUL_SET (namespace/name).

Everything it makes is called SCRATCH_NAME, so each run can delete what an earlier one left, and it can't delete anything
else. The claim and the pod also belong to the Job, so Kubernetes deletes them with it, and the volume with the claim.
"""

import json
import os
import signal
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://kubernetes.default.svc"
SERVICE_ACCOUNT = "/var/run/secrets/kubernetes.io/serviceaccount"
DRIVER = "driver.longhorn.io"
RESTORE_TIMEOUT = 45 * 60
CHECK_TIMEOUT = 45 * 60
DELETE_TIMEOUT = 5 * 60

NAMESPACE = os.environ["NAMESPACE"]
SCRATCH_NAME = os.environ["SCRATCH_NAME"]
LONGHORN = f"/apis/longhorn.io/v1beta2/namespaces/{os.environ['LONGHORN_NAMESPACE']}"
VOLUMES = f"{LONGHORN}/volumes"
PVS = "/api/v1/persistentvolumes"
CLAIMS = f"/api/v1/namespaces/{NAMESPACE}/persistentvolumeclaims"
PODS = f"/api/v1/namespaces/{NAMESPACE}/pods"

context = ssl.create_default_context(cafile=f"{SERVICE_ACCOUNT}/ca.crt")


def request(method, path, body=None):
    # Read each time, as the token is replaced while a long restore runs
    with open(f"{SERVICE_ACCOUNT}/token") as token_file:
        token = token_file.read()
    return urllib.request.urlopen(
        urllib.request.Request(
            API + path,
            method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
        ),
        context=context,
        timeout=30,
    )


def call(method, path, body=None):
    with request(method, path, body) as response:
        return json.load(response)


def get_if_exists(path):
    try:
        return call("GET", path)
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise


def wait_for(what, timeout, check):
    deadline = time.monotonic() + timeout
    while not (result := check()):
        if time.monotonic() > deadline:
            sys.exit(f"Gave up waiting for {what} after {timeout}s")
        time.sleep(3)
    return result


def clean_up():
    # In this order, as each is in use by the one before it
    for collection in (PODS, CLAIMS, PVS, VOLUMES):
        path = f"{collection}/{SCRATCH_NAME}"
        if get_if_exists(path) is None:
            continue
        print(f"Deleting {path}")
        try:
            call("DELETE", path)
        except urllib.error.HTTPError as error:
            if error.code != 404:
                raise
        wait_for(f"{path} to be deleted", DELETE_TIMEOUT, lambda: get_if_exists(path) is None)


def find_backup():
    namespace, claim_name = os.environ["CLAIM"].split("/")
    claim = call("GET", f"/api/v1/namespaces/{namespace}/persistentvolumeclaims/{claim_name}")
    pv = call("GET", f"{PVS}/{claim['spec']['volumeName']}")
    volume = pv["spec"]["csi"]["volumeHandle"]

    selector = urllib.parse.urlencode({"labelSelector": f"backup-volume={volume}"})
    backups = [
        backup
        for backup in call("GET", f"{LONGHORN}/backups?{selector}")["items"]
        if backup.get("status", {}).get("state") == "Completed"
        and os.environ.get("BACKUP") in (None, "", backup["metadata"]["name"])
    ]
    if not backups:
        sys.exit(f"{os.environ['CLAIM']}'s volume, {volume}, has no {os.environ.get('BACKUP') or 'finished'} backup")
    return max(backups, key=lambda backup: backup["status"]["snapshotCreatedAt"])


def restore(backup):
    zone = os.environ.get("ZONE")
    size = backup["status"]["volumeSize"]
    owner = [{"apiVersion": "batch/v1", "kind": "Job", "name": os.environ["JOB_NAME"], "uid": os.environ["JOB_UID"]}]

    call("POST", VOLUMES, {
        "apiVersion": "longhorn.io/v1beta2",
        "kind": "Volume",
        "metadata": {"name": SCRATCH_NAME},
        "spec": {
            "fromBackup": backup["status"]["url"],
            "size": size,
            "numberOfReplicas": 1,
            "dataLocality": "best-effort",
            "frontend": "blockdev",
            "accessMode": "rwo",
            # Never back up the copy
            "restoreVolumeRecurringJob": "disabled",
            # Where the check runs, so it doesn't read the volume over the WireGuard tunnel
            **({"topologyRequirement": [{"zone": zone, "region": ""}]} if zone else {}),
        },
    })

    def restored():
        status = call("GET", f"{VOLUMES}/{SCRATCH_NAME}").get("status", {})
        if status.get("robustness") == "faulted":
            sys.exit("Longhorn couldn't restore the volume")
        return status.get("restoreInitiated") and not status.get("restoreRequired") and status["state"] == "detached"

    started = time.monotonic()
    wait_for("Longhorn to restore the volume", RESTORE_TIMEOUT, restored)
    print(f"Restored in {int(time.monotonic() - started)}s")

    call("POST", PVS, {
        "apiVersion": "v1",
        "kind": "PersistentVolume",
        # Kubernetes only deletes the volume with the claim if it thinks the driver made the PV
        "metadata": {"name": SCRATCH_NAME, "annotations": {"pv.kubernetes.io/provisioned-by": DRIVER}},
        "spec": {
            "capacity": {"storage": size},
            "accessModes": ["ReadWriteOnce"],
            "storageClassName": os.environ["STORAGE_CLASS"],
            "persistentVolumeReclaimPolicy": "Delete",
            "claimRef": {"namespace": NAMESPACE, "name": SCRATCH_NAME},
            "csi": {"driver": DRIVER, "fsType": "ext4", "volumeHandle": SCRATCH_NAME},
            **({"nodeAffinity": {"required": {"nodeSelectorTerms": [{"matchExpressions": [
                {"key": "topology.kubernetes.io/zone", "operator": "In", "values": [zone]},
            ]}]}}} if zone else {}),
        },
    })
    call("POST", CLAIMS, {
        "apiVersion": "v1",
        "kind": "PersistentVolumeClaim",
        "metadata": {"name": SCRATCH_NAME, "ownerReferences": owner},
        "spec": {
            "accessModes": ["ReadWriteOnce"],
            "storageClassName": os.environ["STORAGE_CLASS"],
            "volumeName": SCRATCH_NAME,
            "resources": {"requests": {"storage": size}},
        },
    })
    return owner


def check(backup, owner):
    with open("/config/pod.json") as pod_file:
        pod = json.load(pod_file)
    pod["metadata"] |= {"name": SCRATCH_NAME, "ownerReferences": owner}
    namespace, name = os.environ["STATEFUL_SET"].split("/")
    live = call("GET", f"/apis/apps/v1/namespaces/{namespace}/statefulsets/{name}")["spec"]["template"]["spec"]
    pod["spec"]["containers"][0]["image"] = live["containers"][0]["image"]
    pod["spec"]["volumes"].append({"name": "restored", "persistentVolumeClaim": {"claimName": SCRATCH_NAME}})
    pod["spec"]["containers"][0].setdefault("env", []).append(
        {"name": "SNAPSHOT_TIME", "value": backup["status"]["snapshotCreatedAt"]}
    )
    call("POST", PODS, pod)

    phase = wait_for(
        "the check to finish",
        CHECK_TIMEOUT,
        lambda: (phase := call("GET", f"{PODS}/{SCRATCH_NAME}")["status"].get("phase")) in ("Succeeded", "Failed") and phase,
    )
    with request("GET", f"{PODS}/{SCRATCH_NAME}/log") as response:
        print(response.read().decode(errors="replace").rstrip())
    if phase == "Failed":
        sys.exit("The check failed")


if __name__ == "__main__":
    sys.stdout.reconfigure(line_buffering=True)
    # So that being stopped still cleans up
    signal.signal(signal.SIGTERM, lambda *_: sys.exit("Stopped"))

    clean_up()
    backup = find_backup()
    print(f"Restoring {os.environ['CLAIM']} from {backup['metadata']['name']}, taken at {backup['status']['snapshotCreatedAt']}")
    try:
        check(backup, restore(backup))
    finally:
        clean_up()
    print("The backup can be restored")
