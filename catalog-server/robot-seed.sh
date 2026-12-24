#!/usr/bin/env bash
# Seeds one synthetic robot snapshot from a real catalog bundle version, checks the robot views for it and removes it again.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"

DB_CONF="$SCRIPT_DIR/database.conf"
SEED_CONF="$SCRIPT_DIR/robot-seed.conf"
REPORT="$SCRIPT_DIR/catalog-report.sh"
DB_ROLE=""; DB_NAME=""; DB_HOST=""; DB_PORT=""; SECRETS_FILE=""
SEED_BUCKET=""; SEED_ROBOT_ID=""; SEED_MARKER=""; SEED_PINNED_COUNT=""; SEED_VERSION_SUFFIX=""
SEED_OTHER_NAME=""; SEED_OTHER_VERSION=""; SEED_UNKNOWN_NAME=""; SEED_UNKNOWN_VERSION=""
BUNDLE=""; VERSION=""; PASSWORD=""; PGPASS=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") seed [--bundle NAME] [--version V]
       $(basename "$0") show | verify | remove | all [--bundle NAME] [--version V]
       $(basename "$0") -h | --help

One synthetic robot (bucket $SEED_BUCKET, id $SEED_ROBOT_ID, from $(basename "$SEED_CONF")) that proves the bundle mapping before a real robot lists a
novarc-bundle-* package. Real robots are never read or changed: every statement is limited to the synthetic bucket and
robot id, and the robot carries a marker that remove checks before it deletes anything.

  seed     one snapshot from a catalog bundle version (default: the one with the most components): its novarc-bundle-<name>
           package, the first $SEED_PINNED_COUNT components at their pinned versions, the next one at another version, plus one non-Novarc
           package and one Novarc package that is in no bundle. Prints 'already seeded' when the robot exists.
  show     catalog-report.sh --robot for the synthetic robot: bundles, components, other software.
  verify   checks the three views for the robot: prints PASS or FAIL per check, exit 1 when one fails.
  remove   deletes the synthetic robot with its snapshots and change records. Prints 'already removed' when it is gone.
  all      seed, show, verify, then remove, also when verify fails.

  --bundle NAME   bundle (for example novarc-luna is bundle luna) to seed from; --version V one version of it.

The password comes from the secrets file through a temporary password file; it is never on a command line or on the screen.
Exit 0 on success, 1 on a failure, 2 on a wrong command or option.
USAGE
}

load_conf() {
  local line key val
  [ -f "$DB_CONF" ] && [ -f "$SEED_CONF" ] || { error "missing $DB_CONF or $SEED_CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in DB_ROLE|DB_NAME|DB_HOST|DB_PORT|SECRETS_FILE) printf -v "$key" '%s' "$val" ;; esac
  done <"$DB_CONF"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in SEED_*) printf -v "$key" '%s' "$val" ;; esac
  done <"$SEED_CONF"
  local k
  for k in DB_ROLE DB_NAME DB_HOST DB_PORT SECRETS_FILE SEED_BUCKET SEED_ROBOT_ID SEED_MARKER SEED_PINNED_COUNT SEED_VERSION_SUFFIX \
           SEED_OTHER_NAME SEED_OTHER_VERSION SEED_UNKNOWN_NAME SEED_UNKNOWN_VERSION; do
    [ -n "${!k}" ] || { error "$k is missing from the configuration"; exit 1; }
  done
  [[ "$SEED_PINNED_COUNT" =~ ^[0-9]+$ ]] || { error "SEED_PINNED_COUNT must be a whole number"; exit 1; }
  [[ "$SEED_BUCKET" =~ ^[A-Za-z0-9._-]+$ && "$SEED_ROBOT_ID" =~ ^[A-Za-z0-9._-]+$ ]] || { error "SEED_BUCKET and SEED_ROBOT_ID may hold letters, digits, . _ - only"; exit 1; }
  case "$SEED_BUCKET" in novarc-data-*) error "SEED_BUCKET $SEED_BUCKET looks like a real robot bucket: refused"; exit 1 ;; esac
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

db_connect() {
  command -v psql >/dev/null 2>&1 || { error "psql is not installed: run install-prerequisites.sh"; return 1; }
  read_password || return 1
  PGPASS="$(umask 077; mktemp)" || { error "cannot create a temporary password file"; return 1; }
  printf '%s:%s:%s:%s:%s\n' "$DB_HOST" "$DB_PORT" "$DB_NAME" "$DB_ROLE" "$PASSWORD" >"$PGPASS"
}

sql() { # SQL on stdin; extra psql arguments (-v name=value) follow; prints rows as a|b
  PGPASSFILE="$PGPASS" psql -X -q -t -A -F '|' -h "$DB_HOST" -p "$DB_PORT" -U "$DB_ROLE" -d "$DB_NAME" -f - \
    -v ON_ERROR_STOP=1 -v "sb=$SEED_BUCKET" -v "sid=$SEED_ROBOT_ID" -v "marker=$SEED_MARKER" -v "pinned=$SEED_PINNED_COUNT" \
    -v "suffix=$SEED_VERSION_SUFFIX" -v "oname=$SEED_OTHER_NAME" -v "over=$SEED_OTHER_VERSION" \
    -v "uname=$SEED_UNKNOWN_NAME" -v "uver=$SEED_UNKNOWN_VERSION" "$@"
}

robot_marker() { # prints the marker of the synthetic robot, nothing when it does not exist
  sql <<'SQL'
SELECT report_etag FROM robot WHERE bucket = :'sb' AND robot_id = :'sid';
SQL
}

cmd_seed() {
  local have pick bvid bname bver ncomp
  have="$(robot_marker)" || { error "cannot read the robot table (has ./cat-ctl.sh migrate applied migration 0004?)"; return 1; }
  if [ -n "$have" ]; then
    [ "$have" = "$SEED_MARKER" ] || { error "robot $SEED_BUCKET:$SEED_ROBOT_ID exists and is not a synthetic robot: refused"; return 1; }
    log "seed: $SEED_BUCKET:$SEED_ROBOT_ID: already seeded"; return 0
  fi
  pick="$(sql -v "bn=$BUNDLE" -v "bv=$VERSION" <<'SQL'
SELECT bv.id, bv.bundle_name, bv.version, count(*)
FROM bundle_version bv JOIN bundle_component c ON c.bundle_version_id = bv.id
WHERE c.pinned_version IS NOT NULL AND (:'bn' = '' OR bv.bundle_name = :'bn') AND (:'bv' = '' OR bv.version = :'bv')
GROUP BY bv.id, bv.bundle_name, bv.version
ORDER BY count(*) DESC, bv.stage_rank DESC, bv.id LIMIT 1;
SQL
)" || { error "cannot read the catalog"; return 1; }
  [ -n "$pick" ] || { error "seed: no bundle version with components${BUNDLE:+ for $BUNDLE}${VERSION:+ $VERSION} in the catalog (run ./cat-ctl.sh ingest --force)"; return 1; }
  IFS='|' read -r bvid bname bver ncomp <<<"$pick"
  [[ "$bvid" =~ ^[0-9]+$ ]] || { error "seed: unexpected catalog answer"; return 1; }
  sql -v "bvid=$bvid" <<'SQL' >/dev/null || { error "seed: the insert failed, nothing was stored"; return 1; }
BEGIN;
INSERT INTO robot (bucket, robot_id, report_etag, report_outcome, checked_at)
VALUES (:'sb', :'sid', :'marker', 'ok', now()) RETURNING id \gset r_
INSERT INTO robot_snapshot (robot_pk, observed_at, set_hash, entry_count)
VALUES (:r_id, now(), :'marker', 0) RETURNING id \gset s_
INSERT INTO robot_snapshot_entry (snapshot_id, name, version)
SELECT :s_id, 'novarc-bundle-' || bundle_name, version FROM bundle_version WHERE id = :bvid
UNION ALL
SELECT :s_id, p.package_name, CASE WHEN p.rn <= :pinned THEN p.pinned_version ELSE p.pinned_version || :'suffix' END
FROM (SELECT package_name, min(pinned_version) AS pinned_version, row_number() OVER (ORDER BY package_name) AS rn
      FROM bundle_component WHERE bundle_version_id = :bvid AND pinned_version IS NOT NULL GROUP BY package_name) p
WHERE p.rn <= :pinned + 1
UNION ALL SELECT :s_id, :'oname', :'over'
UNION ALL SELECT :s_id, :'uname', :'uver';
UPDATE robot_snapshot SET entry_count = (SELECT count(*) FROM robot_snapshot_entry WHERE snapshot_id = :s_id) WHERE id = :s_id;
UPDATE robot SET latest_snapshot_id = :s_id WHERE id = :r_id;
COMMIT;
SQL
  log "seed: $SEED_BUCKET:$SEED_ROBOT_ID: created (bundle novarc-bundle-$bname $bver, $ncomp component(s), first $SEED_PINNED_COUNT at their pinned version)"
}

cmd_show() { bash "$REPORT" --robot "$SEED_BUCKET:$SEED_ROBOT_ID"; }

cmd_verify() {
  local out rc=0 line what ok
  [ -n "$(robot_marker)" ] || { error "verify: $SEED_BUCKET:$SEED_ROBOT_ID is not seeded: run seed first"; return 1; }
  out="$(sql <<'SQL'
WITH b AS (SELECT * FROM v_robot_bundle WHERE bucket = :'sb' AND robot_id = :'sid'),
     c AS (SELECT * FROM v_robot_component WHERE bucket = :'sb' AND robot_id = :'sid'),
     o AS (SELECT * FROM v_robot_other_package WHERE bucket = :'sb' AND robot_id = :'sid'),
     d AS (SELECT count(DISTINCT package_name) AS n FROM bundle_component
           WHERE bundle_version_id IN (SELECT bundle_version_id FROM b) AND pinned_version IS NOT NULL)
SELECT 'one installed bundle, matched to the catalog', (SELECT count(*) FROM b WHERE in_catalog) = 1
UNION ALL SELECT 'components installed at the pinned version: ' || LEAST(:pinned, (SELECT n FROM d)),
                 (SELECT count(*) FROM c WHERE installed) = LEAST(:pinned, (SELECT n FROM d))
UNION ALL SELECT 'every other component shows installed = false',
                 (SELECT count(*) FROM c WHERE NOT installed) = (SELECT count(*) FROM c) - LEAST(:pinned, (SELECT n FROM d))
UNION ALL SELECT 'the component at another version is other software with its real version',
                 (SELECT count(*) FROM o WHERE version LIKE '%' || :'suffix') = LEAST(1, GREATEST(0, (SELECT n FROM d) - :pinned))
UNION ALL SELECT 'the unmapped Novarc package is other software with is_novarc',
                 EXISTS (SELECT 1 FROM o WHERE name = :'uname' AND is_novarc)
UNION ALL SELECT 'the non-Novarc package is other software without is_novarc',
                 EXISTS (SELECT 1 FROM o WHERE name = :'oname' AND NOT is_novarc)
UNION ALL SELECT 'other software starts with the Novarc packages',
                 COALESCE((SELECT is_novarc FROM o ORDER BY is_novarc DESC, name LIMIT 1), false)
UNION ALL SELECT 'no bundle package in other software', NOT EXISTS (SELECT 1 FROM o WHERE left(name, 14) = 'novarc-bundle-');
SQL
)" || { error "verify: the query failed"; return 1; }
  [ -n "$out" ] || { error "verify: no result"; return 1; }
  while IFS='|' read -r what ok; do
    [ -n "$what" ] || continue
    if [ "$ok" = t ]; then log "verify: PASS $what"; else error "verify: FAIL $what"; rc=1; fi
  done <<<"$out"
  return $rc
}

cmd_remove() {
  local have left
  have="$(robot_marker)" || { error "cannot read the robot table"; return 1; }
  if [ -z "$have" ]; then log "remove: $SEED_BUCKET:$SEED_ROBOT_ID: already removed"; return 0; fi
  [ "$have" = "$SEED_MARKER" ] || { error "robot $SEED_BUCKET:$SEED_ROBOT_ID exists and is not a synthetic robot: refused"; return 1; }
  sql <<'SQL' >/dev/null || { error "remove: the delete failed"; return 1; }
DELETE FROM robot WHERE bucket = :'sb' AND robot_id = :'sid' AND report_etag = :'marker';
SQL
  left="$(robot_marker)" || return 1
  [ -z "$left" ] || { error "remove: the robot is still there"; return 1; }
  log "remove: $SEED_BUCKET:$SEED_ROBOT_ID: removed"
}

cmd_all() {
  local rc=0
  cmd_seed || return 1
  cmd_show || rc=1
  cmd_verify || rc=1
  cmd_remove || rc=1
  return $rc
}

main() {
  local cmd="${1:-}"
  case "$cmd" in -h|--help) load_conf; usage; exit 0 ;; esac
  [ -n "$cmd" ] || { error "a command is needed: seed, show, verify, remove or all (--help)"; exit 2; }
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --bundle) [ "$#" -ge 2 ] || { error "--bundle needs a name"; exit 2; }; BUNDLE="$2"; shift 2 ;;
      --version) [ "$#" -ge 2 ] || { error "--version needs a value"; exit 2; }; VERSION="$2"; shift 2 ;;
      -h|--help) load_conf; usage; exit 0 ;;
      *) error "unknown option: $1"; exit 2 ;;
    esac
  done
  case "$cmd" in seed|show|verify|remove|all) ;; *) error "unknown command: $cmd"; exit 2 ;; esac
  if [ -n "$BUNDLE$VERSION" ]; then
    case "$cmd" in seed|all) ;; *) error "--bundle and --version apply to seed and all only"; exit 2 ;; esac
    [[ -z "$BUNDLE" || "$BUNDLE" =~ ^[A-Za-z0-9._+-]+$ ]] || { error "--bundle: letters, digits and . _ + - only"; exit 2; }
    [[ -z "$VERSION" || "$VERSION" =~ ^[A-Za-z0-9._+~-]+$ ]] || { error "--version: letters, digits and . _ + ~ - only"; exit 2; }
  fi
  load_conf
  trap cleanup EXIT
  [ "$cmd" = show ] || db_connect || exit 1
  "cmd_$cmd"
}

main "$@"
