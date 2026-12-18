#!/usr/bin/env python3
"""HUB-106: read-only. With a robot id, prints that robot's weld_monitoring_presets rows (all columns); without
one, lists every robot with a live preset and whether it equals the settings dev's working ingest row has.
Through the env's open DB tunnel with the DB.secrets login, which is never printed."""
import json
import os
import sys

import psycopg2

from cloud_common import preset_matches_ingest, read_kv, require

ENV = os.environ.get("CLOUD_PRESET_ENV")
DB_LOCAL_PORT = os.environ.get("CLOUD_PRESET_DB_LOCAL_PORT")
SECRETS_DIR = os.environ.get("CLOUD_PRESET_SECRETS_DIR")
ROBOT_ID = os.environ.get("CLOUD_PRESET_ROBOT_ID")
CONNECT_TIMEOUT_S = 10

if not all([ENV, DB_LOCAL_PORT, SECRETS_DIR]):
    sys.exit("missing env vars - run this via cloud-preset-show.sh, not directly")

path = os.path.join(SECRETS_DIR, "DB.secrets")
kv = read_kv(path)
require(kv, ["name", "username", "password"], path)
conn = psycopg2.connect(host="127.0.0.1", port=DB_LOCAL_PORT, dbname=kv["name"], user=kv["username"],
                        password=kv["password"], connect_timeout=CONNECT_TIMEOUT_S, sslmode="require")
try:
    with conn.cursor() as cur:
        if ROBOT_ID:
            cur.execute("SELECT * FROM weld_monitoring_presets WHERE robot_id = %s ORDER BY id", (int(ROBOT_ID),))
            columns = [d[0] for d in cur.description]
            rows = [dict(zip(columns, r)) for r in cur.fetchall()]
            result = {"env": ENV, "robot_id": int(ROBOT_ID), "columns": columns, "rows": rows}
        else:
            cur.execute("SELECT robot_id, id, settings FROM weld_monitoring_presets WHERE deleted_at IS NULL ORDER BY robot_id, id")
            robots = {}
            for robot_id, _preset_id, settings in cur.fetchall():
                entry = robots.setdefault(robot_id, {"robot_id": robot_id, "live_presets": 0, "matching_ingest_settings": 0})
                entry["live_presets"] += 1
                if preset_matches_ingest(settings):
                    entry["matching_ingest_settings"] += 1
            cur.execute("SELECT robot_id, COUNT(*) FROM weld_presets_associations GROUP BY robot_id")
            for robot_id, count in cur.fetchall():
                if robot_id in robots:
                    robots[robot_id]["association_rows"] = count
            for entry in robots.values():
                entry.setdefault("association_rows", 0)
            result = {"env": ENV, "robots_with_presets": list(robots.values())}
finally:
    conn.close()
print(json.dumps(result, indent=2, default=str))
