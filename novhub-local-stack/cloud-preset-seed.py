#!/usr/bin/env python3
"""HUB-106: adds (or removes) the weld_monitoring_presets rows opensearch-ingester needs to write
weld_presets_associations for a robot - one row per combo in INGEST_PRESET_COMBOS, so perfload can
cycle a run's weld_summary codes through more than one real gas/wire/joint/thickness/position
combination. Default is a report only; the login for the DB tunnel comes from DB.secrets and is
never printed."""
import json
import os
import sys

import psycopg2

from cloud_common import INGEST_PRESET_COMBOS, preset_matches_combo, read_kv, require, scrub_sensitive

CONNECT_TIMEOUT_S = 10


def user_id_is_nullable(cur):
    cur.execute("SELECT is_nullable FROM information_schema.columns "
                "WHERE table_name = 'weld_monitoring_presets' AND column_name = 'user_id'")
    row = cur.fetchone()
    return row is not None and row[0] == "YES"


def seed(cur, robot_id, apply):
    nullable = None
    lines = []
    for procedure, settings in INGEST_PRESET_COMBOS.items():
        cur.execute("SELECT id, settings FROM weld_monitoring_presets WHERE robot_id = %s AND deleted_at IS NULL",
                    (robot_id,))
        existing = [pid for pid, s in cur.fetchall() if preset_matches_combo(s, procedure)]
        if existing:
            lines.append(f"'{procedure}': already present (id {existing[0]})")
            continue
        if nullable is None:
            nullable = user_id_is_nullable(cur)
        if not nullable:
            lines.append(f"error: '{procedure}': weld_monitoring_presets.user_id is not nullable here; "
                          f"a real user id is needed, nothing was written")
            continue
        if not apply:
            lines.append(f"'{procedure}': would insert 1 preset (user_id NULL) for robot {robot_id}; "
                          f"run again with --apply")
            continue
        cur.execute("INSERT INTO weld_monitoring_presets (robot_id, user_id, procedure, settings, created_at) "
                    "VALUES (%s, NULL, %s, %s, now()) RETURNING id",
                    (robot_id, procedure, json.dumps(settings)))
        lines.append(f"'{procedure}': created preset id {cur.fetchone()[0]} for robot {robot_id}")
    return "\n".join(lines)


def remove(cur, robot_id, apply):
    lines = []
    for procedure in INGEST_PRESET_COMBOS:
        cur.execute("SELECT id FROM weld_monitoring_presets WHERE robot_id = %s AND procedure = %s AND deleted_at IS NULL",
                    (robot_id, procedure))
        ids = [row[0] for row in cur.fetchall()]
        if not ids:
            lines.append(f"'{procedure}': already removed - robot {robot_id} has no such preset")
            continue
        if not apply:
            lines.append(f"'{procedure}': would delete {len(ids)} preset(s) of robot {robot_id}; "
                          f"run again with --apply")
            continue
        cur.execute("DELETE FROM weld_monitoring_presets WHERE id = ANY(%s)", (ids,))
        lines.append(f"'{procedure}': deleted {len(ids)} preset(s) of robot {robot_id}")
    return "\n".join(lines)


def main():
    env = os.environ.get("CLOUD_SEED_ENV")
    port = os.environ.get("CLOUD_SEED_DB_LOCAL_PORT")
    secrets_dir = os.environ.get("CLOUD_SEED_SECRETS_DIR")
    robot = os.environ.get("CLOUD_SEED_ROBOT_ID")
    action = os.environ.get("CLOUD_SEED_ACTION")
    apply = os.environ.get("CLOUD_SEED_APPLY") == "1"
    if not all([env, port, secrets_dir, robot, action]):
        sys.exit("missing env vars - run this via cloud-preset-seed.sh, not directly")
    path = os.path.join(secrets_dir, "DB.secrets")
    kv = read_kv(path)
    require(kv, ["name", "username", "password"], path)
    conn = psycopg2.connect(host="127.0.0.1", port=port, dbname=kv["name"], user=kv["username"],
                            password=kv["password"], connect_timeout=CONNECT_TIMEOUT_S, sslmode="require")
    try:
        with conn.cursor() as cur:
            message = (seed if action == "seed" else remove)(cur, int(robot), apply)
        conn.commit()
    except psycopg2.Error as e:
        conn.rollback()
        sys.exit(f"database error, nothing was written: {scrub_sensitive(str(e))}")
    finally:
        conn.close()
    print(message)
    if any(line.startswith("error:") for line in message.splitlines()):
        sys.exit(1)


if __name__ == "__main__":
    main()
