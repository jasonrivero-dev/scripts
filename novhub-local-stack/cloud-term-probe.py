#!/usr/bin/env python3
"""HUB-106: read-only. Runs the audit's kind of search (size 0, one term query) against each backing
index of the secrets file's index alone and prints which ones report terminated_early, with and without the audit's aggregations, and for the whole stream. No documents are read."""
import json
import os
import sys

from cloud_common import read_kv, require, sigv4_request

ES_LOOPBACK = os.environ.get("CLOUD_PROBE_ES_LOOPBACK")
SECRETS_DIR = os.environ.get("CLOUD_PROBE_SECRETS_DIR")
REGION = os.environ.get("CLOUD_PROBE_AWS_REGION")
PROFILE = os.environ.get("CLOUD_PROBE_AWS_PROFILE")
FIELD = os.environ.get("CLOUD_PROBE_FIELD")
VALUE = os.environ.get("CLOUD_PROBE_VALUE")
ENV = os.environ.get("CLOUD_PROBE_ENV")

if not all([ES_LOOPBACK, SECRETS_DIR, REGION, PROFILE, FIELD, VALUE, ENV]):
    sys.exit("missing env vars - run this via cloud-term-probe.sh, not directly")

path = os.path.join(SECRETS_DIR, "OPENSEARCH.secrets")
kv = read_kv(path)
require(kv, ["host", "index"], path)
es_host = kv["host"].split("://")[-1].split("/")[0].split(":")[0]


def call(method, req_path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    resp, err = sigv4_request(method, es_host, ES_LOOPBACK, req_path, REGION, PROFILE, data=data)
    if err or not resp.ok:
        sys.exit(f"{req_path} failed: {err or resp.status_code}")
    return resp.json()


AUDIT_AGGS = {"runs": {"terms": {"field": "run_id", "size": 10, "order": {"_key": "asc"}}},
              "missing_run_id": {"missing": {"field": "run_id"}}}
QUERY = {"term": {FIELD: VALUE}}


def early(target, with_aggs):
    body = {"size": 0, "query": QUERY}
    if with_aggs:
        body["aggs"] = AUDIT_AGGS
    return call("POST", f"/{target}/_search", body).get("terminated_early") is True


names = sorted(call("GET", f"/{kv['index']}/_mapping"))
report = {
    "env": ENV, "index": kv["index"], "field": FIELD, "backing_indices": len(names),
    "whole_stream_plain": early(kv["index"], False),
    "whole_stream_with_audit_aggs": early(kv["index"], True),
    "per_index_plain": [n for n in names if early(n, False)],
    "per_index_with_audit_aggs": [n for n in names if early(n, True)],
}
print(json.dumps(report, indent=2))
