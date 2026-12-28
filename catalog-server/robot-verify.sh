#!/usr/bin/env bash
# Compares every robot's software report on S3 with what the catalog database stored for it. Reads only.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"
source "$SCRIPT_DIR/lib/common.sh"

VERIFY_CONF="$SCRIPT_DIR/robot-verify.conf"
REPORT_OBJECT=""; REPORT_MAX_BYTES=""; ENTRY_TEXT_MAX_BYTES=""; BUNDLE_PREFIX=""; BUNDLE_MANAGER=""; WORKERS=""; REPORT_DIR=""
ONLY=""; WORK=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--only KEY[,KEY]]
       $(basename "$0") -h | --help

Reads $(sed -n 's/^REPORT_OBJECT=//p' "$VERIFY_CONF") of every robot from S3 and compares every program (name, version, publisher, install date) with
the catalog database. Nothing is changed on S3 or in the database. AWS is used as you, not as the service user; when a profile is
not logged in, the AWS login opens in your browser.

  --only KEY   only these robot buckets: keys of the [robot_data.<key>] tables of the installed sync config, for example novai-test

Result per robot:
  match       the catalog holds exactly what the file holds
  different   the file is the one the catalog read, and the stored data is not the same: a defect
  changed     the file changed after the catalog read it; run ./cat-ctl.sh ingest, then this script again
  missing     the robot has a report and the catalog does not know the robot
  gone        the catalog holds a robot that has no report on S3 now
  failed      the file could not be read from S3

The report is also saved in $(sed -n 's/^REPORT_DIR=//p' "$VERIFY_CONF")/report.txt. Exit 0 when every robot matches, 1 when one does not or a read failed,
2 for a wrong option.
USAGE
}

load_verify_conf() {
  local k v
  for k in REPORT_OBJECT REPORT_MAX_BYTES ENTRY_TEXT_MAX_BYTES BUNDLE_PREFIX BUNDLE_MANAGER WORKERS REPORT_DIR; do
    v="$(env_get "$VERIFY_CONF" "$k")" || { error "$k is missing from $(basename "$VERIFY_CONF")"; exit 1; }
    printf -v "$k" '%s' "$v"
  done
  for k in REPORT_MAX_BYTES ENTRY_TEXT_MAX_BYTES WORKERS; do
    [[ "${!k}" =~ ^[1-9][0-9]*$ ]] || { error "$k in $(basename "$VERIFY_CONF") must be a whole number above 0"; exit 1; }
  done
}

owner_aws() { env "${UNSET_ARGS[@]}" aws "$@"; }
owner_logged_in() { owner_aws sts get-caller-identity --profile "$1" --query Account --output text >/dev/null 2>&1; }

step_login() { # one profile per line in $WORK/profiles
  local p
  while IFS= read -r p <&3; do
    if owner_logged_in "$p"; then log "aws $p: already logged in"; continue; fi
    log "aws $p: not logged in; confirm the login in your browser"
    owner_aws sso login --profile "$p" >&2
    owner_logged_in "$p" || { error "aws $p: login failed"; return 1; }
    log "aws $p: logged in"
  done 3<"$WORK/profiles"
}

step_database() { # one JSON line per robot in $WORK/database
  local role host port name pw
  role="$DB_ROLE"
  host="$(env_get "$DB_CONF" DB_HOST)" && port="$(env_get "$DB_CONF" DB_PORT)" && name="$(env_get "$DB_CONF" DB_NAME)" \
    || { error "DB_HOST, DB_PORT or DB_NAME is missing from $(basename "$DB_CONF")"; return 1; }
  pw="$(env_get "$SECRETS_FILE" CATALOG_DB_PASSWORD)" || { error "no database password in the secrets file: run ./local-install.sh"; return 1; }
  printf '%s:%s:%s:%s:%s\n' "$host" "$port" "$name" "$role" "$pw" >"$WORK/pgpass"
  PGPASSFILE="$WORK/pgpass" PGOPTIONS="-c default_transaction_read_only=on" \
    psql -X -q -t -A -v ON_ERROR_STOP=1 -h "$host" -p "$port" -U "$role" -d "$name" -f - >"$WORK/database" <<'SQL' \
    || { error "the database could not be read: is PostgreSQL running?"; return 1; }
SELECT jsonb_build_object('bucket', r.bucket, 'robot', r.robot_id, 'etag', r.report_etag, 'outcome', r.report_outcome,
         'checked', r.checked_at,
         'entries', COALESCE((SELECT jsonb_agg(jsonb_build_array(e.name, e.version, e.publisher, e.install_date))
                              FROM robot_snapshot_entry e WHERE e.snapshot_id = r.latest_snapshot_id), '[]'::jsonb))
FROM robot r ORDER BY r.bucket, r.robot_id;
SQL
  log "database: $(wc -l <"$WORK/database") robots read"
}

main() {
  local rc out
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      --only) [ "$#" -ge 2 ] || { error "--only needs a key"; exit 2; }; ONLY="$2"; shift 2 ;;
      *) error "unknown option: $1 (see --help)"; exit 2 ;;
    esac
  done
  load_conf
  load_verify_conf
  for rc in aws psql python3; do command -v "$rc" >/dev/null 2>&1 || { error "$rc is not installed: run ./install-prerequisites.sh"; exit 1; }; done
  trap cleanup EXIT
  WORK="$(umask 077; mktemp -d)" || { error "cannot create a temporary folder"; exit 1; }
  TMPFILES+=("$WORK")
  umask 077
  prv_read "$RUN_CONFIG" >"$WORK/sync.toml" || { error "cannot read $RUN_CONFIG: is the package installed?"; exit 1; }
  python3 "$SCRIPT_DIR/lib/robot_verify.py" targets "$WORK/sync.toml" "$ONLY" >"$WORK/targets" || exit 2
  cut -f3 "$WORK/targets" | sort -u >"$WORK/profiles"
  step_login || exit 1
  step_database || exit 1
  out="$SCRIPT_DIR/$REPORT_DIR"
  mkdir -p "$out" || { error "cannot create $out"; exit 1; }
  log "S3: reading the reports of $(wc -l <"$WORK/targets") bucket(s)"
  env "${UNSET_ARGS[@]}" python3 "$SCRIPT_DIR/lib/robot_verify.py" compare "$WORK/targets" "$WORK/database" "$WORK" \
    "$REPORT_OBJECT" "$REPORT_MAX_BYTES" "$ENTRY_TEXT_MAX_BYTES" "$BUNDLE_PREFIX" "$BUNDLE_MANAGER" "$WORKERS" | tee "$out/report.txt"
  rc="${PIPESTATUS[0]}"
  log "report saved: $out/report.txt"
  exit "$rc"
}

main "$@"
