"""Restore a Longhorn volume's backup into a scratch volume, check it, and delete it (see this module's README).

Restores the newest backup of the claim's volume, or the one named in BACKUP, then runs the pod in /scripts/pod.json on
it, which has to succeed.
"""

import json
import os
import signal
import ssl
import sys
import time
import traceback
import urllib.error
import urllib.parse
import urllib.request

API = "https://kubernetes.default.svc"
SERVICE_ACCOUNT = "/var/run/secrets/kubernetes.io/serviceaccount"
DRIVER = "driver.longhorn.io"
RESTORE_TIMEOUT = 45 * 60
CHECK_TIMEOUT = 10 * 60
DELETE_TIMEOUT = 5 * 60

with open(f"{SERVICE_ACCOUNT}/namespace") as namespace_file:
    NAMESPACE = namespace_file.read()
CLAIM_NAMESPACE = os.environ["CLAIM_NAMESPACE"]
CLAIM_NAME = os.environ["CLAIM_NAME"]
SCRATCH_NAME = os.environ["SCRATCH_NAME"]
STORAGE_CLASS = "longhorn"
LONGHORN = "/apis/longhorn.io/v1beta2/namespaces/longhorn-system"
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


def fail(reason):
    # Now, rather than when Python exits, as cleaning up could fail first
    print(reason)
    sys.exit(1)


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
        time.sleep(3)
    fail(f"Gave up waiting for {what} after {timeout}s")


def deleted(path):
    try:
        call("DELETE", path)
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return True
        raise
    return False


def clean_up():
    print(f"Deleting any {SCRATCH_NAME} pod, claim, PV and volume")
    # In this order, as each is in use by the one before it
    for collection in (PODS, CLAIMS, PVS, VOLUMES):
        path = f"{collection}/{SCRATCH_NAME}"
        wait_for(f"{path} to be deleted", DELETE_TIMEOUT, lambda: deleted(path))


def find_backup():
    claim = call("GET", f"/api/v1/namespaces/{CLAIM_NAMESPACE}/persistentvolumeclaims/{CLAIM_NAME}")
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
        wanted = os.environ.get("BACKUP") or "finished"
        fail(f"{CLAIM_NAMESPACE}/{CLAIM_NAME}'s volume, {volume}, has no {wanted} backup")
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
            "numberOfReplicas": 1,
            "frontend": "blockdev",
            # Never back up the copy
            "restoreVolumeRecurringJob": "disabled",
            # Where the check runs, so it doesn't read the volume over the WireGuard tunnel
            **({"topologyRequirement": [{"zone": zone, "region": ""}]} if zone else {}),
        },
    })

    seen = set()

    def restored():
        status = call("GET", f"{VOLUMES}/{SCRATCH_NAME}").get("status", {})
        # Longhorn retries most problems, and only says what they are here
        for condition in status.get("conditions") or []:
            message = f"{condition['type']}: {condition.get('reason')} {condition.get('message')}"
            if condition.get("message") and message not in seen:
                seen.add(message)
                print(message)
        if status.get("robustness") == "faulted":
            fail("Longhorn couldn't restore the volume")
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
            "storageClassName": STORAGE_CLASS,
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
            "storageClassName": STORAGE_CLASS,
            "volumeName": SCRATCH_NAME,
            "resources": {"requests": {"storage": size}},
        },
    })
    return owner


def check(owner):
    with open("/scripts/pod.json") as pod_file:
        pod = json.load(pod_file)
    pod["metadata"] |= {"name": SCRATCH_NAME, "ownerReferences": owner}
    pod["spec"]["volumes"].append({"name": "restored", "persistentVolumeClaim": {"claimName": SCRATCH_NAME}})
    call("POST", PODS, pod)

    def finished():
        phase = call("GET", f"{PODS}/{SCRATCH_NAME}")["status"].get("phase")
        return phase if phase in ("Succeeded", "Failed") else None

    phase = wait_for("the check to finish", CHECK_TIMEOUT, finished)
    with request("GET", f"{PODS}/{SCRATCH_NAME}/log") as response:
        print(response.read().decode(errors="replace").rstrip())
    if phase == "Failed":
        fail("The check failed")


if __name__ == "__main__":
    sys.stdout.reconfigure(line_buffering=True)
    # So that being stopped still cleans up
    signal.signal(signal.SIGTERM, lambda *_: fail("Stopped"))

    clean_up()
    backup = find_backup()
    taken = backup["status"]["snapshotCreatedAt"]
    print(f"Restoring {CLAIM_NAMESPACE}/{CLAIM_NAME} from {backup['metadata']['name']}, taken at {taken}")
    try:
        check(restore(backup))
    except Exception:
        traceback.print_exc()
        sys.exit(1)
    finally:
        # Being stopped mustn't interrupt this
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        clean_up()
    print("The backup can be restored")
