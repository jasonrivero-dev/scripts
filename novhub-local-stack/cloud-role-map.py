#!/usr/bin/env python3
"""HUB-106: maps the calling AWS identity (as OpenSearch sees it) into one OpenSearch security role.
Reads the identity's backend roles with SigV4, edits the role mapping with the basic-auth admin login.
Prints counts and role names only, never a backend role value."""
import json
import os
import sys
import time

import requests

from cloud_common import get_caller_identity, read_kv, require, sigv4_request

ENV = os.environ.get("CLOUD_ROLE_ENV")
ES_LOOPBACK = os.environ.get("CLOUD_ROLE_ES_LOOPBACK")
SECRETS_DIR = os.environ.get("CLOUD_ROLE_SECRETS_DIR")
ROLE = os.environ.get("CLOUD_ROLE_NAME")
REGION = os.environ.get("CLOUD_ROLE_AWS_REGION")
PROFILE = os.environ.get("CLOUD_ROLE_AWS_PROFILE")
STATE_DIR = os.environ.get("CLOUD_ROLE_STATE_DIR")
APPLY = os.environ.get("CLOUD_ROLE_APPLY") == "1"
REQUEST_TIMEOUT_S = 15
BACKUP_MODE = 0o600

if not all([ENV, ES_LOOPBACK, SECRETS_DIR, ROLE, REGION, PROFILE, STATE_DIR]):
    sys.exit("missing env vars - run this via cloud-role-map.sh, not directly")

path = os.path.join(SECRETS_DIR, "OPENSEARCH.secrets")
kv = read_kv(path)
require(kv, ["host", "username", "password"], path)
es_host = kv["host"].split("://")[-1].split("/")[0].split(":")[0]
base = f"https://{ES_LOOPBACK}/_plugins/_security/api/rolesmapping/{ROLE}"
admin = {"auth": (kv["username"], kv["password"]), "headers": {"Host": es_host},
         "timeout": REQUEST_TIMEOUT_S, "verify": False}


def caller_authinfo():
    resp, err = sigv4_request("GET", es_host, ES_LOOPBACK, "/_plugins/_security/authinfo", REGION, PROFILE)
    if err or not resp.ok:
        sys.exit(f"authinfo failed: {err or resp.status_code}")
    return resp.json()


identity, id_err = get_caller_identity(REGION, PROFILE)
if id_err:
    sys.exit(f"identity lookup failed: {id_err}")
info = caller_authinfo()
caller_backend = sorted(set(info.get("backend_roles", [])))
if not caller_backend:
    sys.exit("the domain reports no backend roles for the calling identity; nothing to map")
print(f"[INFO] caller: {identity}; {len(caller_backend)} backend role(s) as the domain sees them; current security roles: {sorted(set(info.get('roles', [])))}")

resp = requests.get(base, **admin)
if resp.status_code == 404:
    existing = {}
elif resp.ok:
    existing = resp.json().get(ROLE, {})
else:
    sys.exit(f"reading the mapping of '{ROLE}' failed: {resp.status_code}")
current = list(existing.get("backend_roles", []))
missing = [b for b in caller_backend if b not in current]
if not missing:
    print(f"already mapped: the caller's backend role(s) are in '{ROLE}'")
    sys.exit(0)
if not APPLY:
    print(f"would add {len(missing)} backend role(s) to '{ROLE}' (now {len(current)}); run again with --apply")
    sys.exit(0)

backup = os.path.join(STATE_DIR, f"opensearch-rolemapping-{ENV}-{ROLE}-{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())}.json")
fd = os.open(backup, os.O_WRONLY | os.O_CREAT | os.O_EXCL, BACKUP_MODE)
with os.fdopen(fd, "w") as f:
    json.dump(existing, f)
print(f"created: backup of the old mapping at {backup}")

body = {"backend_roles": current + missing,
        "hosts": existing.get("hosts", []),
        "users": existing.get("users", []),
        "and_backend_roles": existing.get("and_backend_roles", []),
        "description": existing.get("description", "")}
put = requests.put(base, json=body, **admin)
if not put.ok:
    sys.exit(f"updating the mapping failed: {put.status_code}")
after = sorted(set(caller_authinfo().get("roles", [])))
print(f"created: added {len(missing)} backend role(s) to '{ROLE}'; current security roles of the caller: {after}")
if ROLE not in after:
    sys.exit(f"the caller does not show '{ROLE}' yet; the change may need a minute, run again")
