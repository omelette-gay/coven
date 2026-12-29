"""Makes the disk that cloud-init configures the testlab from on its first boot (its NoCloud data source)."""

import argparse
import json
from io import BytesIO
from pathlib import Path

from pycdlib import PyCdlib

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--ip", required=True)
parser.add_argument("--ssh-key", required=True, type=Path, help="public key to log in with")
parser.add_argument("output")
args = parser.parse_args()

# cloud-init reads YAML, which JSON is a subset of
files = {
    "meta-data": json.dumps({"instance-id": "coven-testlab"}),
    "user-data": "#cloud-config\n"
    + json.dumps(
        {
            "preserve_hostname": True,  # Ansible sets it
            "users": [
                {
                    "name": "testlab",
                    "sudo": "ALL=(ALL) NOPASSWD:ALL",
                    "ssh_authorized_keys": [args.ssh_key.read_text().strip()],
                }
            ],
        }
    ),
    "network-config": json.dumps(
        {
            "version": 2,
            "ethernets": {
                "eth0": {
                    "addresses": [f"{args.ip}/24"],
                    "routes": [{"to": "0.0.0.0/0", "via": "192.168.57.1"}],
                    "nameservers": {"addresses": ["8.8.8.8"]},
                }
            },
        }
    ),
}

iso = PyCdlib()
iso.new(interchange_level=3, rock_ridge="1.09", vol_ident="cidata")
for number, (name, content) in enumerate(files.items()):
    data = content.encode()
    iso.add_fp(BytesIO(data), len(data), f"/FILE{number}.;1", rr_name=name)
iso.write(args.output)
iso.close()
