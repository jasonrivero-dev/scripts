#!/usr/bin/env python3
"""Read-only: pulls up to N documents from one OpenSearch index matching an exists-field
filter, and prints only the requested fields from each document's _source - for answering a
quick "do these two fields on the same real document agree" question without a full
dashboard query. Never writes to OpenSearch. Run via opensearch-sample-doc.sh, not directly -
it sets up the tunnel, secrets, and env vars this expects.
"""
import json
import os
import sys

from cloud_common import sigv4_request, scrub_sensitive

ES_LOOPBACK = os.environ.get("OPENSEARCH_SAMPLE_ES_LOOPBACK")
AWS_REGION = os.environ.get("OPENSEARCH_SAMPLE_AWS_REGION")
AWS_PROFILE = os.environ.get("OPENSEARCH_SAMPLE_AWS_PROFILE")
ES_HOST = os.environ.get("OPENSEARCH_SAMPLE_ES_HOST")
INDEX = os.environ.get("OPENSEARCH_SAMPLE_INDEX")
EXISTS_FIELDS = os.environ.get("OPENSEARCH_SAMPLE_EXISTS_FIELDS", "")
PRINT_FIELDS = os.environ.get("OPENSEARCH_SAMPLE_PRINT_FIELDS", "")
SIZE = os.environ.get("OPENSEARCH_SAMPLE_SIZE", "1")

REQUIRED = [ES_LOOPBACK, AWS_REGION, AWS_PROFILE, ES_HOST, INDEX, EXISTS_FIELDS, PRINT_FIELDS]
if not all(REQUIRED):
    sys.exit("missing env vars - run this via opensearch-sample-doc.sh, not directly")

exists_fields = [f.strip() for f in EXISTS_FIELDS.split(",") if f.strip()]
print_fields = [f.strip() for f in PRINT_FIELDS.split(",") if f.strip()]
size = int(SIZE)

query = {
    "size": size,
    "_source": print_fields,
    "query": {"bool": {"filter": [{"exists": {"field": f}} for f in exists_fields]}},
}

resp, err = sigv4_request("POST", ES_HOST, ES_LOOPBACK, f"/{INDEX}/_search", AWS_REGION,
                            AWS_PROFILE, data=json.dumps(query).encode())
if err:
    sys.exit(f"OpenSearch query failed: {err}")
if not resp.ok:
    sys.exit(f"OpenSearch query failed: {resp.status_code} {scrub_sensitive(resp.text[:500])}")

hits = resp.json().get("hits", {}).get("hits", [])
if not hits:
    sys.exit(f"no documents in index '{INDEX}' have all of: {', '.join(exists_fields)}")

print(json.dumps({
    "index": INDEX,
    "exists_fields": exists_fields,
    "print_fields": print_fields,
    "hits": [h.get("_source", {}) for h in hits],
}, indent=2))
