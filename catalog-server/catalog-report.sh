#!/usr/bin/env bash
# Prints what the catalog database holds, using SELECT statements in a read-only transaction only.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"

DB_CONF="$SCRIPT_DIR/database.conf"
REPORT_CONF="$SCRIPT_DIR/report.conf"
DB_ROLE=""; DB_NAME=""; DB_HOST=""; DB_PORT=""; SECRETS_FILE=""
REPORT_LIMIT=""; REPORT_ERROR_CHARS=""
LIMIT=""; LIMIT_GIVEN=0; PASSWORD=""; PGPASS=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--limit N]
       $(basename "$0") -h | --help

Read-only report of the catalog database ($(basename "$DB_CONF"): database, role, host, port). Sections:
  1 row counts per table
  2 versions per source key and stage, and how many are released
  3 bundles with their number of versions and the newest one (X.Y.Z above its X.Y.Z-rcN, numbers compared as integers)
  4 pairs seen in more than one source: the winning source and whether the sha256, file name or size differ
  5 artifact_state counts per kind and outcome, and every malformed or unavailable object
  6 components: total and how many have extends set
  7 the last sync runs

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

cleanup() { [ -n "$PGPASS" ] && rm -f "$PGPASS"; return 0; }

read_password() {
  local line
  prv_test -f "$SECRETS_FILE" || { error "secrets file not found: run setup-database.sh first"; return 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in CATALOG_DB_PASSWORD=*) PASSWORD="${line#*=}" ;; esac
  done < <(prv_read "$SECRETS_FILE")
  [ -n "$PASSWORD" ] || { error "no CATALOG_DB_PASSWORD in the secrets file: run setup-database.sh"; return 1; }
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
UNION ALL SELECT 'sync_run', count(*) FROM sync_run;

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

ROLLBACK;
SQL
}

main() {
  load_conf
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      --limit) [ "$#" -ge 2 ] || { error "--limit needs a number"; exit 2; }; LIMIT="$2"; LIMIT_GIVEN=1; shift 2 ;;
      *) error "unknown option: $1"; exit 2 ;;
    esac
  done
  [ "$LIMIT_GIVEN" -eq 1 ] || LIMIT="$REPORT_LIMIT"
  [[ "$LIMIT" =~ ^[0-9]+$ ]] || { error "--limit must be a whole number"; exit 2; }
  command -v psql >/dev/null 2>&1 || { error "psql is not installed: run install-prerequisites.sh"; exit 1; }
  read_password || exit 1
  trap cleanup EXIT
  PGPASS="$(umask 077; mktemp)" || { error "cannot create a temporary password file"; exit 1; }
  printf '%s:%s:%s:%s:%s\n' "$DB_HOST" "$DB_PORT" "$DB_NAME" "$DB_ROLE" "$PASSWORD" >"$PGPASS"
  emit_sql | PGPASSFILE="$PGPASS" PGOPTIONS="-c default_transaction_read_only=on" \
    psql -X -q -h "$DB_HOST" -p "$DB_PORT" -U "$DB_ROLE" -d "$DB_NAME" -f - \
    || { error "the report failed: check that PostgreSQL is running and the login works (setup-database.sh --check)"; exit 1; }
}

main "$@"
