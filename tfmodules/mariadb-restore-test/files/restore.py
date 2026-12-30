"""Restore a MariaDB's backup into a scratch database, or delete that database (see this module's README).

`restore` creates a MariaDB from the newest backup, with the live one's image and volume size, and waits for it to be
ready. check.sh then checks it, and `delete` removes it. Set TARGET_TIME (ISO 8601) to restore the last backup before
then instead, and LIVE_SPEC (JSON) to give it the live one's settings rather than look them up.

The database belongs to the Job, so Kubernetes deletes it with the Job if a check fails.
"""

import json
import os
import secrets
import signal
import ssl
import sys
import time
import urllib.error
import urllib.request

API = "https://kubernetes.default.svc"
SERVICE_ACCOUNT = "/var/run/secrets/kubernetes.io/serviceaccount"
RESTORE_TIMEOUT = 45 * 60
DELETE_TIMEOUT = 10 * 60

NAMESPACE = os.environ["NAMESPACE"]
SCRATCH_NAME = os.environ["SCRATCH_NAME"]
MARIADB_API = "/apis/k8s.mariadb.com/v1alpha1/namespaces"
MARIADB = f"{MARIADB_API}/{NAMESPACE}/mariadbs/{SCRATCH_NAME}"
# The operator's names for the claim it makes, and the Job that restores the backup onto it
CLAIM = f"/api/v1/namespaces/{NAMESPACE}/persistentvolumeclaims/storage-{SCRATCH_NAME}-0"
RESTORE_JOB = f"/apis/batch/v1/namespaces/{NAMESPACE}/jobs/{SCRATCH_NAME}-0-pb-init"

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
    try:
        with urllib.request.urlopen(request, context=context, timeout=30) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        if error.code != 404:
            # Such as why the operator refused a MariaDB
            print(f"{method} {path}: {error.read().decode(errors='replace')}")
        raise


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


def get(path):
    try:
        return call("GET", path)
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise


def condition(resource, name):
    conditions = ((resource or {}).get("status") or {}).get("conditions") or []
    return next((item for item in conditions if item["type"] == name), {})


def deleted(path):
    try:
        call("DELETE", path, {"kind": "DeleteOptions", "propagationPolicy": "Foreground"})
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return True
        raise
    return False


def delete():
    print(f"Deleting any {SCRATCH_NAME} database and its volume")
    # The claim last, as it's in use until the database has gone. The operator only passes on that it should be deleted
    # with the database once the restore has worked
    for path in (MARIADB, CLAIM):
        wait_for(f"{path} to be deleted", DELETE_TIMEOUT, lambda: deleted(path))


def create():
    live_namespace, live_name = os.environ["LIVE_NAMESPACE"], os.environ["LIVE_MARIADB"]
    if live_spec := os.environ.get("LIVE_SPEC"):
        live = json.loads(live_spec)
    else:
        live = call("GET", f"{MARIADB_API}/{live_namespace}/mariadbs/{live_name}")["spec"]

    with open("/scripts/mariadb.json") as manifest_file:
        mariadb = json.load(manifest_file)
    spec = mariadb["spec"]
    spec["image"] = live["image"]
    spec["storage"]["size"] = live["storage"]["size"]

    if target_time := os.environ.get("TARGET_TIME"):
        spec["bootstrapFrom"]["targetRecoveryTime"] = target_time
        print(f"Restoring {live_namespace}/{live_name} from the last backup before {target_time}")
    else:
        print(f"Restoring {live_namespace}/{live_name} from its newest backup")

    owner = [{"apiVersion": "batch/v1", "kind": "Job", "name": os.environ["JOB_NAME"], "uid": os.environ["JOB_UID"]}]
    # Named after the pod, as a retry can't replace the last attempt's
    secret_name = os.environ["POD_NAME"]
    password = secrets.token_urlsafe(32)
    call("POST", f"/api/v1/namespaces/{NAMESPACE}/secrets", {
        "apiVersion": "v1",
        "kind": "Secret",
        "metadata": {"name": secret_name, "ownerReferences": owner},
        "stringData": {
            "password": password,
            # The backup has the live database's users in it, so this replaces root's password as MariaDB starts
            "init.sql": "".join(
                f"ALTER USER IF EXISTS 'root'@'{host}' IDENTIFIED BY '{password}';\n" for host in ("localhost", "%")
            ),
        },
    })
    with open(os.open("/shared/client.cnf", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as client_config:
        client_config.write(f"[client]\nhost={SCRATCH_NAME}\nuser=root\npassword={password}\n")
    with open("/shared/database", "w") as database_file:
        database_file.write(live["database"])

    mariadb["metadata"] = {"name": SCRATCH_NAME, "ownerReferences": owner}
    spec["rootPasswordSecretKeyRef"] = {"name": secret_name, "key": "password"}
    spec["volumes"] = [{"name": "init", "secret": {"secretName": secret_name}}]
    call("POST", MARIADB.rsplit("/", 1)[0], mariadb)


def wait_until_ready():
    started = time.monotonic()
    seen = set()

    def restored():
        ready = condition(get(MARIADB), "Ready")
        message = ready.get("message")
        if message and message not in seen:
            seen.add(message)
            print(message)
        if condition(get(RESTORE_JOB), "Failed").get("status") == "True":
            fail(f"The restore failed. Look at the logs of {SCRATCH_NAME}-0-pb-init's pods in Loki")
        return ready.get("status") == "True"

    wait_for("the restored database to be ready", RESTORE_TIMEOUT, restored)
    print(f"Restored in {int(time.monotonic() - started)}s")


def restore():
    # So that being stopped still cleans up
    signal.signal(signal.SIGTERM, lambda *_: fail("Stopped"))
    delete()
    try:
        create()
        wait_until_ready()
    except BaseException:
        # Being stopped mustn't interrupt this
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        delete()
        raise


if __name__ == "__main__":
    sys.stdout.reconfigure(line_buffering=True)
    {"restore": restore, "delete": delete}[sys.argv[1]]()
