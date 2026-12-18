#!/usr/bin/env python3
"""HUB-106: prints the field names and types of one object field (default weld_session) in the secrets
file's index mapping, plus run_id's type, per backing index. Read-only; names and types only."""
import json
import os
import sys

from cloud_common import read_kv, require, sigv4_request

ES_LOOPBACK = os.environ.get("CLOUD_MAP_ES_LOOPBACK")
SECRETS_DIR = os.environ.get("CLOUD_MAP_SECRETS_DIR")
REGION = os.environ.get("CLOUD_MAP_AWS_REGION")
PROFILE = os.environ.get("CLOUD_MAP_AWS_PROFILE")
FIELD = os.environ.get("CLOUD_MAP_FIELD")
ENV = os.environ.get("CLOUD_MAP_ENV")

if not all([ES_LOOPBACK, SECRETS_DIR, REGION, PROFILE, FIELD, ENV]):
    sys.exit("missing env vars - run this via cloud-mapping-show.sh, not directly")

path = os.path.join(SECRETS_DIR, "OPENSEARCH.secrets")
kv = read_kv(path)
require(kv, ["host", "index"], path)
es_host = kv["host"].split("://")[-1].split("/")[0].split(":")[0]
resp, err = sigv4_request("GET", es_host, ES_LOOPBACK, f"/{kv['index']}/_mapping", REGION, PROFILE)
if err or not resp.ok:
    sys.exit(f"mapping request failed: {err or resp.status_code}")
report = {}
for name, body in resp.json().items():
    props = body.get("mappings", {}).get("properties", {})
    obj = props.get(FIELD, {})
    report[name] = {
        "run_id": props.get("run_id", {}).get("type"),
        FIELD: {k: v.get("type") for k, v in obj.get("properties", {}).items()} if obj else None,
    }
print(json.dumps({"env": ENV, "index": kv["index"], "backing_indices": report}, indent=2))
