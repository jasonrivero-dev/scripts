#!/usr/bin/env bash
# Prints what the catalog database holds, using SELECT statements in a read-only transaction only.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"

DB_CONF="$SCRIPT_DIR/database.conf"
BUILD_CONF="$SCRIPT_DIR/cat-ctl.conf"
REPORT_CONF="$SCRIPT_DIR/report.conf"
DB_ROLE=""; DB_NAME=""; DB_HOST=""; DB_PORT=""; SECRETS_FILE=""
REPORT_LIMIT=""; REPORT_ERROR_CHARS=""
ROBOT=""; ROBOT_GIVEN=0; RBUCKET=""; RID=""; LIMIT=""; LIMIT_GIVEN=0; PASSWORD=""; PGPASS=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--limit N]
       $(basename "$0") --robot BUCKET [--limit N]
       $(basename "$0") --robot BUCKET:ROBOT_ID [--limit N]
       $(basename "$0") -h | --help

Read-only report of the catalog database ($(basename "$DB_CONF"): database, role, host, port). Sections:
  1 row counts per table
  2 versions per source key and stage, and how many are released
  3 bundles with their number of versions and the newest one (X.Y.Z above its X.Y.Z-rcN, numbers compared as integers)
  4 pairs seen in more than one source: the winning source and whether the sha256, file name or size differ
  5 artifact_state counts per kind and outcome, and every malformed or unavailable object
  6 components: total and how many have extends set
  7 the last sync runs
  8 robots per bucket: robots, snapshots, change records, last check
  9 bundle versions with no components: the count, then every bundle name and version
  10 bundle versions per build_status ('-' = no status file was read)

  --robot BUCKET   (BUCKET is the bucket name in the robot table, or the key of a [robot_data.<key>] table of the repo's sync config such as novai-test)
              instead of the sections: the robots of that bucket (limit as below) with their snapshot time, entry count, bundles and
              Novarc packages outside a bundle, to pick a robot id from
  --robot BUCKET:ROBOT_ID   instead of the sections: what the catalog holds for that one robot (ids repeat across buckets). Prints the
              robot, its bundles (in_catalog says whether the name and version are in the catalog), the components of each
              matched bundle (installed is true only at the pinned version), the other software that is not mapped (Novarc
              packages first, then the rest, by name) and the last change records (limit as below). '(0 rows)' under the
              robot means the catalog has no such robot
  --limit N   rows shown in sections 3, 4 and 7 (default $REPORT_LIMIT from $(basename "$REPORT_CONF"))

Only SELECT runs, inside a READ ONLY transaction on a read-only session. The password comes from the secrets file through a
temporary password file; it is never on a command line, in the SQL or on the screen. Exit 0 on success, 1 on a connection or
query failure.
USAGE
}

load_conf() {
  local line key val
  [ -f "$DB_CONF" ] && [ -f "$REPORT_CONF" ] || { error "missing $DB_CONF or $REPORT_CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in DB_ROLE|DB_NAME|DB_HOST|DB_PORT|SECRETS_FILE) printf -v "$key" '%s' "$val" ;; esac
  done <"$DB_CONF"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in REPORT_LIMIT|REPORT_ERROR_CHARS) printf -v "$key" '%s' "$val" ;; esac
  done <"$REPORT_CONF"
  local k
  for k in DB_ROLE DB_NAME DB_HOST DB_PORT SECRETS_FILE REPORT_LIMIT REPORT_ERROR_CHARS; do
    [ -n "${!k}" ] || { error "$k is missing from the configuration"; exit 1; }
  done
  [[ "$REPORT_LIMIT" =~ ^[0-9]+$ && "$REPORT_ERROR_CHARS" =~ ^[0-9]+$ ]] || { error "report.conf numbers must be whole numbers"; exit 1; }
}

resolve_robot_bucket() { # a [robot_data.<key>] key of the repo's sync config becomes its bucket name; anything else stays as given
  local line key val repo="" cfg="" found
  [ -f "$BUILD_CONF" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in CATALOG_REPO) repo="${val/#\$HOME/$HOME}" ;; SYNC_CONFIG) cfg="$val" ;; esac
  done <"$BUILD_CONF"
  [ -f "$repo/$cfg" ] || return 0
  found="$(awk -v k="$RBUCKET" '
    /^\[/ { in_t = ($0 ~ "^\\[robot_data\\." k "\\][ \t]*$") }
    in_t && /^bucket[ \t]*=/ { v = $0; sub(/^[^=]*=[ \t]*/, "", v); sub(/[ \t]*#.*$/, "", v); gsub(/^"|"$/, "", v); print v; exit }
  ' "$repo/$cfg")"
  [ -z "$found" ] || { log "robot: $RBUCKET is the key of the bucket $found"; RBUCKET="$found"; }
}

cleanup() { [ -n "$PGPASS" ] && rm -f "$PGPASS"; return 0; }

read_password() {
  local line
  prv_test -f "$SECRETS_FILE" || { error "secrets file not found: run ./local-install.sh first"; return 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in CATALOG_DB_PASSWORD=*) PASSWORD="${line#*=}" ;; esac
  done < <(prv_read "$SECRETS_FILE")
  [ -n "$PASSWORD" ] || { error "no CATALOG_DB_PASSWORD in the secrets file: run ./local-install.sh"; return 1; }
}

emit_sql() {
  cat <<SQL
\\set ON_ERROR_STOP on
\\pset pager off
\\pset null '-'
BEGIN READ ONLY;

\\echo
\\echo == 1. Row counts per table
SELECT 'bundle' AS "table", count(*) AS rows FROM bundle
UNION ALL SELECT 'bundle_version', count(*) FROM bundle_version
UNION ALL SELECT 'bundle_version_repository', count(*) FROM bundle_version_repository
UNION ALL SELECT 'bundle_component', count(*) FROM bundle_component
UNION ALL SELECT 'release_note', count(*) FROM release_note
UNION ALL SELECT 'sbom', count(*) FROM sbom
UNION ALL SELECT 'artifact_state', count(*) FROM artifact_state
UNION ALL SELECT 'source_state', count(*) FROM source_state
UNION ALL SELECT 'sync_run', count(*) FROM sync_run
UNION ALL SELECT 'robot', count(*) FROM robot
UNION ALL SELECT 'robot_snapshot', count(*) FROM robot_snapshot
UNION ALL SELECT 'robot_snapshot_entry', count(*) FROM robot_snapshot_entry
UNION ALL SELECT 'robot_package_change', count(*) FROM robot_package_change;

\\echo
\\echo == 2. Versions per source key and stage (released = the version is released)
SELECT r.repository AS source_key,
       CASE r.stage_rank WHEN 0 THEN 'unstable' WHEN 1 THEN 'staging' ELSE 'prod' END AS stage,
       count(*) AS versions,
       count(*) FILTER (WHERE v.released) AS released
FROM bundle_version_repository r JOIN bundle_version v ON v.id = r.bundle_version_id
GROUP BY r.repository, r.stage_rank ORDER BY r.stage_rank DESC, r.repository;

\\echo
\\echo == 3. Bundles: number of versions and newest (limit $LIMIT)
\\echo newest = highest X.Y.Z, a final above its own -rcN, numbers compared as integers; other version shapes are only counted
WITH parsed AS (
  SELECT bundle_name, version,
         regexp_match(version, '^([0-9]+)[.]([0-9]+)[.]([0-9]+)(?:-rc-?([0-9]+))?\$') AS m
  FROM bundle_version
), newest AS (
  SELECT DISTINCT ON (bundle_name) bundle_name, version
  FROM parsed WHERE m IS NOT NULL
  ORDER BY bundle_name, m[1]::numeric DESC, m[2]::numeric DESC, m[3]::numeric DESC,
           COALESCE(m[4]::numeric, 'Infinity'::numeric) DESC
)
SELECT p.bundle_name AS bundle, count(*) AS versions,
       count(*) FILTER (WHERE p.m IS NULL) AS other_shape, n.version AS newest
FROM parsed p LEFT JOIN newest n USING (bundle_name)
GROUP BY p.bundle_name, n.version ORDER BY versions DESC, bundle LIMIT $LIMIT;

\\echo
\\echo == 4. Pairs seen in more than one source (limit $LIMIT)
\\echo winner = source kept in bundle_version; Depends differences are not stored per source and cannot be shown here
SELECT count(*) AS pairs_in_several_sources FROM (
  SELECT 1 FROM bundle_version_repository GROUP BY bundle_version_id HAVING count(*) > 1) s;
SELECT v.bundle_name AS bundle, v.version, v.repository AS winner,
       string_agg(r.repository, ', ' ORDER BY r.stage_rank DESC, r.repository) AS seen_in,
       count(DISTINCT r.deb_sha256) > 1 AS sha256_differs,
       count(DISTINCT r.deb_filename) > 1 AS filename_differs,
       count(DISTINCT r.deb_size) > 1 AS size_differs
FROM bundle_version_repository r JOIN bundle_version v ON v.id = r.bundle_version_id
GROUP BY v.id, v.bundle_name, v.version, v.repository HAVING count(*) > 1
ORDER BY (count(DISTINCT r.deb_sha256) > 1) DESC, v.bundle_name, v.version LIMIT $LIMIT;

\\echo
\\echo == 5. artifact_state per kind and outcome
SELECT kind, outcome, count(*) AS objects FROM artifact_state GROUP BY kind, outcome ORDER BY kind, outcome;
\\echo -- every malformed or unavailable object
SELECT bucket, key, kind, outcome, attempts, left(COALESCE(last_error, ''), $REPORT_ERROR_CHARS) AS last_error
FROM artifact_state WHERE outcome <> 'ok' ORDER BY outcome, kind, bucket, key;

\\echo
\\echo == 6. Components
SELECT count(*) AS components, count(extends) AS with_extends FROM bundle_component;

\\echo
\\echo == 7. Last sync runs (limit $LIMIT)
SELECT id, started_at::timestamp(0) AS started_at, finished_at::timestamp(0) AS finished_at, result,
       objects_checked AS checked, objects_changed AS changed, objects_failed AS failed,
       objects_malformed AS malformed, rows_upserted AS upserted, left(COALESCE(error_message, ''), $REPORT_ERROR_CHARS) AS error
FROM sync_run ORDER BY id DESC LIMIT $LIMIT;

\\echo
\\echo == 8. Robots per bucket (robots = reports read; snapshots and changes = history rows)
SELECT r.bucket, count(*) AS robots, count(r.latest_snapshot_id) AS with_snapshot,
       count(*) FILTER (WHERE r.report_outcome = 'malformed') AS malformed,
       (SELECT count(*) FROM robot_snapshot s JOIN robot r2 ON r2.id = s.robot_pk WHERE r2.bucket = r.bucket) AS snapshots,
       (SELECT count(*) FROM robot_package_change c JOIN robot r3 ON r3.id = c.robot_pk WHERE r3.bucket = r.bucket) AS changes,
       max(r.checked_at)::timestamp(0) AS last_checked
FROM robot r GROUP BY r.bucket ORDER BY r.bucket;

\\echo
\\echo == 9. Bundle versions with no components
SELECT count(*) AS versions_without_components FROM bundle_version v
WHERE NOT EXISTS (SELECT 1 FROM bundle_component c WHERE c.bundle_version_id = v.id);
SELECT v.bundle_name AS bundle, v.version FROM bundle_version v
WHERE NOT EXISTS (SELECT 1 FROM bundle_component c WHERE c.bundle_version_id = v.id)
ORDER BY v.bundle_name, v.version;

\\echo
\\echo == 10. Bundle versions per build_status (- = no status file was read)
SELECT build_status, count(*) AS versions FROM bundle_version GROUP BY build_status ORDER BY build_status NULLS FIRST;

ROLLBACK;
SQL
}

emit_robot_list_sql() {
  cat <<SQL
\\set ON_ERROR_STOP on
\\pset pager off
\\pset null '-'
BEGIN READ ONLY;

\\echo
\\echo == Robots of the bucket (limit $LIMIT)
SELECT r.robot_id, r.report_outcome AS report, s.observed_at::timestamp(0) AS snapshot_at, s.entry_count AS entries,
       (SELECT count(*) FROM v_robot_bundle b WHERE b.robot_pk = r.id) AS bundles,
       (SELECT count(*) FROM v_robot_other_package o WHERE o.robot_pk = r.id AND o.is_novarc) AS novarc_other
FROM robot r LEFT JOIN robot_snapshot s ON s.id = r.latest_snapshot_id
WHERE r.bucket = :'rbucket' ORDER BY r.robot_id LIMIT $LIMIT;

ROLLBACK;
SQL
}

emit_robot_sql() {
  cat <<SQL
\\set ON_ERROR_STOP on
\\pset pager off
\\pset null '-'
BEGIN READ ONLY;

\\echo
\\echo == Robot
SELECT r.bucket, r.robot_id, r.report_outcome AS report, r.checked_at::timestamp(0) AS last_checked,
       s.observed_at::timestamp(0) AS snapshot_at, s.entry_count AS entries
FROM robot r LEFT JOIN robot_snapshot s ON s.id = r.latest_snapshot_id
WHERE r.bucket = :'rbucket' AND r.robot_id = :'rid';

\\echo
\\echo == Bundles installed (in_catalog = this name and version are in the catalog)
SELECT package_name, version, bundle_name, in_catalog, released,
       CASE stage_rank WHEN 0 THEN 'unstable' WHEN 1 THEN 'staging' WHEN 2 THEN 'prod' END AS stage
FROM v_robot_bundle WHERE bucket = :'rbucket' AND robot_id = :'rid' ORDER BY package_name, version;

\\echo
\\echo == Components of the matched bundles (installed = the robot has the package at the pinned version)
SELECT bundle_name, bundle_version, package_name, pinned_version, installed, extends
FROM v_robot_component WHERE bucket = :'rbucket' AND robot_id = :'rid' ORDER BY bundle_name, bundle_version, package_name;

\\echo
\\echo == Other software, not mapped to a bundle (Novarc first, then by name)
SELECT name, version, is_novarc, reported_name, publisher, install_date
FROM v_robot_other_package WHERE bucket = :'rbucket' AND robot_id = :'rid' ORDER BY is_novarc DESC, name;

\\echo
\\echo == Last change records (limit $LIMIT)
SELECT c.observed_at::timestamp(0) AS observed_at, c.name, c.change, c.old_version, c.new_version
FROM robot_package_change c JOIN robot r ON r.id = c.robot_pk
WHERE r.bucket = :'rbucket' AND r.robot_id = :'rid' ORDER BY c.id DESC LIMIT $LIMIT;

ROLLBACK;
SQL
}

main() {
  load_conf
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      --robot) [ "$#" -ge 2 ] || { error "--robot needs BUCKET:ROBOT_ID"; exit 2; }; ROBOT="$2"; ROBOT_GIVEN=1; shift 2 ;;
      --limit) [ "$#" -ge 2 ] || { error "--limit needs a number"; exit 2; }; LIMIT="$2"; LIMIT_GIVEN=1; shift 2 ;;
      *) error "unknown option: $1"; exit 2 ;;
    esac
  done
  [ "$LIMIT_GIVEN" -eq 1 ] || LIMIT="$REPORT_LIMIT"
  [[ "$LIMIT" =~ ^[0-9]+$ ]] || { error "--limit must be a whole number"; exit 2; }
  if [ "$ROBOT_GIVEN" -eq 1 ]; then
    [[ "$ROBOT" =~ ^[A-Za-z0-9._-]+(:[A-Za-z0-9._-]+)?$ ]] || { error "--robot must be BUCKET or BUCKET:ROBOT_ID (letters, digits, . _ - only)"; exit 2; }
    RBUCKET="${ROBOT%%:*}"; RID=""; case "$ROBOT" in *:*) RID="${ROBOT#*:}" ;; esac
    resolve_robot_bucket
  fi
  command -v psql >/dev/null 2>&1 || { error "psql is not installed: run install-prerequisites.sh"; exit 1; }
  read_password || exit 1
  trap cleanup EXIT
  PGPASS="$(umask 077; mktemp)" || { error "cannot create a temporary password file"; exit 1; }
  printf '%s:%s:%s:%s:%s\n' "$DB_HOST" "$DB_PORT" "$DB_NAME" "$DB_ROLE" "$PASSWORD" >"$PGPASS"
  { if [ "$ROBOT_GIVEN" -eq 0 ]; then emit_sql; elif [ -n "$RID" ]; then emit_robot_sql; else emit_robot_list_sql; fi; } | PGPASSFILE="$PGPASS" PGOPTIONS="-c default_transaction_read_only=on" \
    psql -X -q -h "$DB_HOST" -p "$DB_PORT" -U "$DB_ROLE" -d "$DB_NAME" -v "rbucket=$RBUCKET" -v "rid=$RID" -f - \
    || { error "the report failed: check that PostgreSQL is running and the login works (./local-install.sh --check) and that ./cat-ctl.sh migrate has applied every migration"; exit 1; }
}

main "$@"
