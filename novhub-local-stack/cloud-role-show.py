#!/usr/bin/env python3
"""HUB-106: prints one OpenSearch security role's cluster and index permissions (read-only, basic
auth from the secrets file, through the tunnel). Role definitions hold action names, never secrets."""
import json
import os
import sys

import requests

from cloud_common import read_kv, require

ENV = os.environ.get("CLOUD_ROLE_ENV")
ES_LOOPBACK = os.environ.get("CLOUD_ROLE_ES_LOOPBACK")
SECRETS_DIR = os.environ.get("CLOUD_ROLE_SECRETS_DIR")
ROLE = os.environ.get("CLOUD_ROLE_NAME")
REQUEST_TIMEOUT_S = 15

if not all([ENV, ES_LOOPBACK, SECRETS_DIR, ROLE]):
    sys.exit("missing env vars - run this via cloud-role-show.sh, not directly")

path = os.path.join(SECRETS_DIR, "OPENSEARCH.secrets")
kv = read_kv(path)
require(kv, ["host", "username", "password"], path)
host = kv["host"].split("://")[-1].split("/")[0].split(":")[0]
resp = requests.get(f"https://{ES_LOOPBACK}/_plugins/_security/api/roles/{ROLE}",
                    auth=(kv["username"], kv["password"]), headers={"Host": host},
                    timeout=REQUEST_TIMEOUT_S, verify=False)
if not resp.ok:
    sys.exit(f"role request failed: {resp.status_code}")
role = resp.json().get(ROLE, {})
print(json.dumps({"env": ENV, "role": ROLE,
                  "cluster_permissions": role.get("cluster_permissions", []),
                  "index_permissions": role.get("index_permissions", [])}, indent=2))
