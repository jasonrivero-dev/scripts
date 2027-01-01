#!/usr/bin/env bash
# Generates mock robot reports in the NovSync format from the catalog and loads them as synthetic robots; removes them again.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"

DB_CONF="$SCRIPT_DIR/database.conf"
MOCK_CONF="$SCRIPT_DIR/robot-mock.conf"
DB_ROLE=""; DB_NAME=""; DB_HOST=""; DB_PORT=""; SECRETS_FILE=""
MOCK_BUCKET=""; MOCK_MARKER=""; MOCK_ID_PREFIXES=""; MOCK_ID_DIGITS=""
MOCK_ROBOTS=""; MOCK_PACKAGES_MIN=""; MOCK_PACKAGES_MAX=""; MOCK_COUNT_STEP=""
MOCK_SHARE_ONE=""; MOCK_SHARE_THREE=""; MOCK_SHARE_NOBUNDLE=""; MOCK_SHARE_DISTRO=""
MOCK_SEED=""; MOCK_INFRA_BUNDLE=""; MOCK_3RD_BUNDLE=""; MOCK_SOFTWARE_BUNDLES=""; MOCK_VERSION_SUFFIX=""
MOCK_NOVARC_PUBLISHER=""; MOCK_DISTRO_PUBLISHER=""; MOCK_DATE_START=""; MOCK_DATE_DAYS=""
MOCK_REPORT_MAX_BYTES=""; MOCK_OUT_DIR=""; MOCK_WORDS_FILE=""; MOCK_WINDOWS_FILE=""; MOCK_WINDOWS_ROBOTS=""; MOCK_WINDOWS_ID_PREFIX=""; MOCK_NAME_PREFIXES=""
ROBOTS_GIVEN=0; PACKAGES_GIVEN=0; PASSWORD=""; PGPASS=""

MOCK_KEYS="MOCK_BUCKET MOCK_MARKER MOCK_ID_PREFIXES MOCK_ID_DIGITS MOCK_ROBOTS MOCK_PACKAGES_MIN MOCK_PACKAGES_MAX MOCK_COUNT_STEP
  MOCK_SHARE_ONE MOCK_SHARE_THREE MOCK_SHARE_NOBUNDLE MOCK_SHARE_DISTRO MOCK_SEED MOCK_INFRA_BUNDLE MOCK_3RD_BUNDLE
  MOCK_SOFTWARE_BUNDLES MOCK_VERSION_SUFFIX MOCK_NOVARC_PUBLISHER MOCK_DISTRO_PUBLISHER MOCK_DATE_START MOCK_DATE_DAYS
  MOCK_REPORT_MAX_BYTES MOCK_OUT_DIR MOCK_WORDS_FILE MOCK_NAME_PREFIXES
  MOCK_WINDOWS_ROBOTS MOCK_WINDOWS_ID_PREFIX MOCK_WINDOWS_FILE"
NUMBER_KEYS="MOCK_ID_DIGITS MOCK_ROBOTS MOCK_PACKAGES_MIN MOCK_PACKAGES_MAX MOCK_COUNT_STEP MOCK_SHARE_ONE MOCK_SHARE_THREE
  MOCK_SHARE_NOBUNDLE MOCK_SHARE_DISTRO MOCK_WINDOWS_ROBOTS MOCK_SEED MOCK_DATE_DAYS MOCK_REPORT_MAX_BYTES"
NAME_PATTERN='^[A-Za-z0-9._-]+$'
BUNDLE_PATTERN='^[A-Za-z0-9._+-]+$'
REAL_BUCKET_PREFIX='novarc-data-'
REPORT_FILE_PATTERN='^[A-Za-z]+-[0-9]+[.]json$'
HASH_MUL=48271
HASH_MOD=2147483647
SECONDS_PER_DAY=86400
VERSION_RANGE_MAJOR=9
VERSION_RANGE_MINOR=30
VERSION_RANGE_PATCH=20
DISTRO_VERSION_TAIL=-0ubuntu1
KIND_NAMES=(one-bundle three-bundles no-bundle distro-only windows)
TMPWORK=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") generate [--robots N] [--packages MAX]
       $(basename "$0") load | show | verify | remove
       $(basename "$0") -h | --help

Mock robots for the catalog database: reports in the NovSync software_version.json format, built from the real bundle versions
and components of the catalog, loaded as synthetic robots (bucket $MOCK_BUCKET, ids ${MOCK_ID_PREFIXES//,/<n> and }<n>,
settings in $(basename "$MOCK_CONF")). Five kinds of robot: one bundle, three bundles (infrastructure, software, 3rd), no bundle
(a component at a modified version), distro packages only, Windows programs only
(MOCK_WINDOWS_ROBOTS of them). Every other robot also holds ordinary distro packages. Real robots are never
read or changed: every statement is limited to the mock bucket and the marker, and the mock bucket never starts with $REAL_BUCKET_PREFIX.

  generate   writes N reports and a manifest into $MOCK_OUT_DIR (git-ignored); the same settings and catalog give the same files.
             Prints 'already generated' when nothing changes.
  load       stores every generated report as a robot with one snapshot. Prints 'already loaded' for a robot that is there.
             Removes the mock robots that are loaded but no longer among the generated reports.
  show       counts the mock robots in the database by kind.
  verify     compares the bundles, components and other software the robot views show for every mock robot with the manifest;
             PASS or FAIL per check, exit 1 when one fails.
  remove     deletes the mock robots with their snapshots and entries, and nothing else. Prints 'already removed' when none is left.

  --robots N       robots to generate (default MOCK_ROBOTS), a whole number of at least 1
  --packages MAX   largest total number of entries of one report (default MOCK_PACKAGES_MAX), not below MOCK_PACKAGES_MIN

The password comes from the secrets file through a temporary password file; it is never on a command line or on the screen.
Exit 0 on success, 1 on a failure, 2 on a wrong command or option.
USAGE
}

load_conf() {
  local line key val k
  [ -f "$DB_CONF" ] && [ -f "$MOCK_CONF" ] || { error "missing $DB_CONF or $MOCK_CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in DB_ROLE|DB_NAME|DB_HOST|DB_PORT|SECRETS_FILE) printf -v "$key" '%s' "$val" ;; esac
  done <"$DB_CONF"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in MOCK_*) printf -v "$key" '%s' "$val" ;; esac
  done <"$MOCK_CONF"
  for k in DB_ROLE DB_NAME DB_HOST DB_PORT SECRETS_FILE $MOCK_KEYS; do
    [ -n "${!k}" ] || { error "$k is missing from the configuration"; exit 1; }
  done
  for k in $NUMBER_KEYS; do
    [[ "${!k}" =~ ^[0-9]+$ ]] || { error "$k must be a whole number"; exit 1; }
  done
  validate_conf
}

validate_conf() {
  local b
  [[ "$MOCK_BUCKET" =~ $NAME_PATTERN && "$MOCK_MARKER" =~ $NAME_PATTERN ]] || { error "MOCK_BUCKET and MOCK_MARKER may hold letters, digits, . _ - only"; exit 1; }
  case "$MOCK_BUCKET" in "$REAL_BUCKET_PREFIX"*) error "MOCK_BUCKET $MOCK_BUCKET looks like a real robot bucket: refused"; exit 1 ;; esac
  [[ "$MOCK_ID_PREFIXES" =~ ^[A-Za-z]+-(,[A-Za-z]+-)*$ ]] || { error "MOCK_ID_PREFIXES must be letters and a dash, separated by commas"; exit 1; }
  [[ "$MOCK_WINDOWS_ID_PREFIX" =~ ^[A-Za-z]+-$ ]] || { error "MOCK_WINDOWS_ID_PREFIX must be letters and a dash"; exit 1; }
  [ "$MOCK_ID_DIGITS" -ge 1 ] && [ "$MOCK_ID_DIGITS" -le 9 ] || { error "MOCK_ID_DIGITS must be between 1 and 9"; exit 1; }
  [ "$MOCK_ROBOTS" -ge 1 ] || { error "MOCK_ROBOTS must be at least 1"; exit 1; }
  [ "$MOCK_PACKAGES_MIN" -le "$MOCK_PACKAGES_MAX" ] || { error "MOCK_PACKAGES_MIN must not be above MOCK_PACKAGES_MAX"; exit 1; }
  [ $((MOCK_SHARE_ONE + MOCK_SHARE_THREE + MOCK_SHARE_NOBUNDLE + MOCK_SHARE_DISTRO)) -ge 1 ] || { error "the MOCK_SHARE_* weights must not all be 0"; exit 1; }
  for b in "$MOCK_INFRA_BUNDLE" "$MOCK_3RD_BUNDLE" ${MOCK_SOFTWARE_BUNDLES//,/ }; do
    [[ "$b" =~ $BUNDLE_PATTERN ]] || { error "bundle names may hold letters, digits, . _ + - only: $b"; exit 1; }
  done
  [[ "$MOCK_VERSION_SUFFIX" =~ ^[A-Za-z0-9._+~-]+$ ]] || { error "MOCK_VERSION_SUFFIX may hold letters, digits, . _ + ~ - only"; exit 1; }
  [[ "$MOCK_DATE_START" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { error "MOCK_DATE_START must be YYYY-MM-DD"; exit 1; }
  [[ "$MOCK_OUT_DIR" =~ ^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$ && "$MOCK_OUT_DIR" != *..* ]] || { error "MOCK_OUT_DIR must be a relative path without .."; exit 1; }
  [[ "$MOCK_WORDS_FILE" =~ ^[A-Za-z0-9._-]+$ ]] || { error "MOCK_WORDS_FILE must be a file name"; exit 1; }
  [[ "$MOCK_WINDOWS_FILE" =~ ^[A-Za-z0-9._-]+$ ]] || { error "MOCK_WINDOWS_FILE must be a file name"; exit 1; }
  [[ "$MOCK_NAME_PREFIXES" =~ ^[a-z0-9.-]+(,[a-z0-9.-]+)*$ && "$MOCK_NAME_PREFIXES" != novarc* && "$MOCK_NAME_PREFIXES" != *,novarc* ]] \
    || { error "MOCK_NAME_PREFIXES must be lowercase prefixes separated by commas, none starting with novarc"; exit 1; }
}

cleanup() { [ -n "$PGPASS" ] && rm -f "$PGPASS"; [ -n "$TMPWORK" ] && rm -rf "$TMPWORK"; return 0; }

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

sql() { # SQL on stdin; rows as a|b; extra psql arguments (-v name=value) follow
  PGPASSFILE="$PGPASS" psql -X -q -t -A -F '|' -h "$DB_HOST" -p "$DB_PORT" -U "$DB_ROLE" -d "$DB_NAME" -f - -v ON_ERROR_STOP=1 "$@"
}

sql_ro() { PGOPTIONS="-c default_transaction_read_only=on" sql "$@"; }

read_pool() { # released bundle versions with a pinned component, by bundle and version (rc below the final): id|bundle|version
  sql_ro <<'SQL'
-- robot-mock: pool
WITH parsed AS (
  SELECT bv.id, bv.bundle_name, bv.version,
         regexp_match(bv.version, '^([0-9]+)[.]([0-9]+)[.]([0-9]+)(?:-rc-?([0-9]+))?$') AS m
  FROM bundle_version bv
  WHERE bv.released AND EXISTS (SELECT 1 FROM bundle_component c WHERE c.bundle_version_id = bv.id AND c.pinned_version IS NOT NULL)
)
SELECT id, bundle_name, version FROM parsed WHERE m IS NOT NULL
ORDER BY bundle_name, m[1]::numeric, m[2]::numeric, m[3]::numeric, COALESCE(m[4]::numeric, 'Infinity'::numeric);
SQL
}

read_components() { # bundle_version_id|package|pinned version of every pooled bundle version
  sql_ro <<'SQL'
-- robot-mock: components
SELECT c.bundle_version_id, c.package_name, c.pinned_version
FROM bundle_component c JOIN bundle_version bv ON bv.id = c.bundle_version_id
WHERE bv.released AND c.pinned_version IS NOT NULL
ORDER BY c.bundle_version_id, c.package_name;
SQL
}

kind_counts() { # block sizes: floor(N * share / total), the rest one robot each to kinds with a share, in order; then Windows
  local shares=("$MOCK_SHARE_ONE" "$MOCK_SHARE_THREE" "$MOCK_SHARE_NOBUNDLE" "$MOCK_SHARE_DISTRO")
  local counts=(0 0 0 0) windows total=0 assigned=0 rest i
  for i in 0 1 2 3; do total=$((total + shares[i])); done
  for i in 0 1 2 3; do counts[i]=$((MOCK_ROBOTS * shares[i] / total)); assigned=$((assigned + counts[i])); done
  rest=$((MOCK_ROBOTS - assigned))
  while [ "$rest" -gt 0 ]; do
    for i in 0 1 2 3; do
      if [ "$rest" -gt 0 ] && [ "${shares[i]}" -gt 0 ]; then counts[i]=$((counts[i] + 1)); rest=$((rest - 1)); fi
    done
  done
  windows=$((MOCK_WINDOWS_ROBOTS < counts[3] ? MOCK_WINDOWS_ROBOTS : counts[3]))
  echo "${counts[0]} ${counts[1]} ${counts[2]} $((counts[3] - windows)) $windows"
}

has_bundle() { awk -F'|' -v b="$1" '$2 == b { f = 1 } END { exit !f }' <<<"$2"; }

is_report_file() { [[ "$1" =~ $REPORT_FILE_PATTERN ]]; } # any robot id, so reports under earlier prefixes are removed too

JQ_REPORTS='
($pool | split("\n") | map(select(length > 0) | split("|") | {id: .[0], bundle: .[1], version: .[2]})) as $P
| ($comps | split("\n") | map(select(length > 0) | split("|") | {bv: .[0], name: .[1], version: .[2]})
   | group_by(.bv) | map({key: .[0].bv, value: map({name, version})}) | from_entries) as $C
| ($words | split("\n") | map(select(length > 0))) as $W
| ($windows | split("\n") | map(select(length > 0) | split("\t") | {name: .[0], version: .[1], publisher: .[2]})) as $WIN
| ($cfg.prefixes | split(",")) as $PREFIX
| ($cfg.idprefixes | split(",")) as $IDPREFIX
| ($cfg.software | split(",")) as $SOFT
| def mix($a; $b): ((($a % $cfg.mod) * $cfg.mul + $b + 1) % $cfg.mod);
  def highest($name): [$P[] | select(.bundle == $name)] | last;
  def bundle_entry($b): {name: ("novarc-bundle-" + $b.bundle), version: $b.version};
  def comps_of($b): ($C[$b.id] // []);
  def locate($i): reduce range(0; $cfg.counts | length) as $j ({rest: $i, kind: null};
    if .kind == null then (if .rest <= $cfg.counts[$j] then .kind = $j else .rest -= $cfg.counts[$j] end) else . end);
  def pad($n): ($n | tostring) as $s | ([range(0; $cfg.digits - ($s | length)) | "0"] | join("")) + $s;
  def day($h): ($cfg.start + (mix($h; 6) % $cfg.days) * $cfg.secday) | strftime("%Y-%m-%d");
  range(1; $cfg.robots + 1) as $i
  | locate($i) as $loc | $loc.kind as $kind | $loc.rest as $k
  | (if $kind == 0 then [$P[($k - 1) % ($P | length)]]
     elif $kind == 1 then [highest($cfg.infra), highest($cfg.third), highest($SOFT[($k - 1) % ($SOFT | length)])]
     else [] end) as $bs
  | (if $kind == 2 then (comps_of($P[($k - 1) % ($P | length)]) | sort_by(.name)) else [] end) as $nbc
  | (if $kind <= 1 then ([$bs[] | bundle_entry(.)] + [$bs[] | comps_of(.)[]])
     elif $kind == 2 then ([($nbc[0] | .version += $cfg.suffix)] + $nbc[1:])
     else [] end | unique_by([.name, .version])) as $nv
  | (if $i == 1 then $cfg.max else $cfg.min + (($i * $cfg.step) % ($cfg.max - $cfg.min + 1)) end) as $target
  | (if $kind == 4 then 0 else [$target - ($nv | length), 0] | max end) as $dcount
  | mix($cfg.seed; $i) as $hi
  | ([range(1; $dcount + 1) as $n | mix($hi; $n) as $h
      | {name: ($PREFIX[mix($h; 1) % ($PREFIX | length)] + $W[mix($h; 2) % ($W | length)] + "-" + ($n | tostring)),
         version: ("\(mix($h; 3) % $cfg.vmaj + 1).\(mix($h; 4) % $cfg.vmin).\(mix($h; 5) % $cfg.vpat)" + $cfg.vtail),
         publisher: $cfg.distropub, install_date: day($h)}]) as $dist
  | ([$nv | to_entries[] | .key as $j | mix($hi; $cfg.max + $j + 1) as $h
      | {name: .value.name, version: .value.version, publisher: $cfg.novarcpub, install_date: day($h)}]) as $nov
  | ([if $kind == 4 then $WIN | to_entries[] else empty end | mix($hi; .key + 1) as $h | .value + {install_date: day($h)}]) as $win
  | (($nov + $dist + $win) | sort_by(.name, .version) | map({name, version, publisher, install_date})) as $report
  | ($bs | map(comps_of(.) | length) | add // 0) as $installed
  | ($bs | map(comps_of(.)[]) | unique_by([.name, .version]) | length) as $distinct
  | {id: ((if $kind == 4 then $cfg.winprefix else $IDPREFIX[($i - 1) % ($IDPREFIX | length)] end) + pad($i)), kind: $cfg.kinds[$kind], entries: ($report | length), bundles: ($bs | length),
     installed: $installed, other: (($report | length) - ($bs | length) - $distinct), report: $report}
'

cmd_generate() {
  local out="$SCRIPT_DIR/$MOCK_OUT_DIR" words="$SCRIPT_DIR/$MOCK_WORDS_FILE" windows="$SCRIPT_DIR/$MOCK_WINDOWS_FILE" pool comps counts c b start cfg line id sha size
  local f name changed=0 stale=0 written=0 largest=0
  command -v jq >/dev/null 2>&1 || { error "generate: jq is not installed (sudo apt install jq)"; return 1; }
  [ -f "$words" ] || { error "generate: words file not found: $words"; return 1; }
  [ -f "$windows" ] || { error "generate: Windows program list not found: $windows"; return 1; }
  start="$(date -u -d "$MOCK_DATE_START" +%s 2>/dev/null)" || { error "generate: MOCK_DATE_START is not a date: $MOCK_DATE_START"; return 1; }
  pool="$(read_pool)" || { error "generate: cannot read the catalog (has ./cat-ctl.sh migrate and ./cat-ctl.sh ingest been done?)"; return 1; }
  read -r -a counts <<<"$(kind_counts)"
  if [ $((counts[0] + counts[2])) -gt 0 ] && [ -z "$pool" ]; then
    error "generate: the catalog has no released bundle version with components (run ./cat-ctl.sh ingest --force)"; return 1
  fi
  if [ "${counts[1]}" -gt 0 ]; then
    for b in "$MOCK_INFRA_BUNDLE" "$MOCK_3RD_BUNDLE" ${MOCK_SOFTWARE_BUNDLES//,/ }; do
      has_bundle "$b" "$pool" || { error "generate: bundle $b has no released version with components in the catalog"; return 1; }
    done
  fi
  comps="$(read_components)" || { error "generate: cannot read the components"; return 1; }
  TMPWORK="$(mktemp -d)" || { error "generate: cannot create a temporary folder"; return 1; }
  cfg="$(jq -n --argjson robots "$MOCK_ROBOTS" --argjson min "$MOCK_PACKAGES_MIN" --argjson max "$MOCK_PACKAGES_MAX" \
    --argjson step "$MOCK_COUNT_STEP" --argjson seed "$MOCK_SEED" --argjson days "$MOCK_DATE_DAYS" --argjson start "$start" \
    --argjson digits "$MOCK_ID_DIGITS" --argjson mul "$HASH_MUL" --argjson mod "$HASH_MOD" --argjson secday "$SECONDS_PER_DAY" \
    --argjson vmaj "$VERSION_RANGE_MAJOR" --argjson vmin "$VERSION_RANGE_MINOR" --argjson vpat "$VERSION_RANGE_PATCH" \
    --argjson counts "$(printf '%s\n' "${counts[@]}" | jq -s .)" --argjson kinds "$(printf '%s\n' "${KIND_NAMES[@]}" | jq -R . | jq -s .)" \
    --arg idprefixes "$MOCK_ID_PREFIXES" --arg winprefix "$MOCK_WINDOWS_ID_PREFIX" --arg infra "$MOCK_INFRA_BUNDLE" --arg third "$MOCK_3RD_BUNDLE" --arg software "$MOCK_SOFTWARE_BUNDLES" \
    --arg suffix "$MOCK_VERSION_SUFFIX" --arg prefixes "$MOCK_NAME_PREFIXES" --arg novarcpub "$MOCK_NOVARC_PUBLISHER" \
    --arg distropub "$MOCK_DISTRO_PUBLISHER" --arg vtail "$DISTRO_VERSION_TAIL" \
    '{robots: $robots, min: $min, max: $max, step: $step, seed: $seed, days: $days, start: $start, digits: $digits, mul: $mul, mod: $mod,
      secday: $secday, vmaj: $vmaj, vmin: $vmin, vpat: $vpat, counts: $counts, kinds: $kinds, idprefixes: $idprefixes, winprefix: $winprefix, infra: $infra,
      third: $third, software: $software, suffix: $suffix, prefixes: $prefixes, novarcpub: $novarcpub, distropub: $distropub, vtail: $vtail}')" \
    || { error "generate: cannot build the settings for jq"; return 1; }
  jq -n -c --argjson cfg "$cfg" --arg pool "$pool" --arg comps "$comps" --rawfile words "$words" --rawfile windows "$windows" "$JQ_REPORTS" >"$TMPWORK/robots.jsonl" \
    || { error "generate: jq failed while building the reports"; return 1; }
  : >"$TMPWORK/manifest.tsv"
  while IFS= read -r line; do
    id="$(jq -r '.id' <<<"$line")"
    jq '.report' <<<"$line" >"$TMPWORK/$id.json"
    size="$(stat -c %s "$TMPWORK/$id.json")"
    [ "$size" -le "$MOCK_REPORT_MAX_BYTES" ] || { error "generate: the report of $id is $size bytes, above MOCK_REPORT_MAX_BYTES ($MOCK_REPORT_MAX_BYTES)"; return 1; }
    sha="$(sha256sum "$TMPWORK/$id.json" | cut -d' ' -f1)"
    jq -r --arg sha "$sha" '[.id, .kind, .entries, .bundles, .installed, .other, $sha] | @tsv' <<<"$line" >>"$TMPWORK/manifest.tsv"
    written=$((written + 1))
  done <"$TMPWORK/robots.jsonl"
  [ "$written" -eq "$MOCK_ROBOTS" ] || { error "generate: expected $MOCK_ROBOTS reports, jq produced $written"; return 1; }
  for f in "$TMPWORK"/*.json "$TMPWORK/manifest.tsv"; do
    name="$(basename "$f")"
    [ "$name" = robots.jsonl ] && continue
    cmp -s "$f" "$out/$name" || changed=1
  done
  if [ -d "$out" ]; then
    for f in "$out"/*.json; do
      [ -e "$f" ] || continue
      name="$(basename "$f")"
      is_report_file "$name" && [ ! -e "$TMPWORK/$name" ] && stale=$((stale + 1))
    done
  fi
  [ "$stale" -eq 0 ] || changed=1
  if [ "$changed" -eq 0 ]; then log "generate: already generated ($written reports in $MOCK_OUT_DIR)"; return 0; fi
  mkdir -p "$out" || { error "generate: cannot create $out"; return 1; }
  for f in "$out"/*.json; do
    [ -e "$f" ] || continue
    name="$(basename "$f")"
    is_report_file "$name" && [ ! -e "$TMPWORK/$name" ] && rm -f "$f"
  done
  for f in "$TMPWORK"/*.json; do cp -f "$f" "$out/"; done
  cp -f "$TMPWORK/manifest.tsv" "$out/manifest.tsv"
  [ "$stale" -eq 0 ] || log "generate: removed $stale stale file(s)"
  largest="$(cut -f3 "$out/manifest.tsv" | sort -n | tail -n 1)"
  log "generate: $written reports written to $MOCK_OUT_DIR (one-bundle ${counts[0]}, three-bundles ${counts[1]}, no-bundle ${counts[2]}, distro-only ${counts[3]}, windows ${counts[4]}; largest $largest entries) (created)"
}
read_existing() { # robot_id|marker|snapshot hash of every robot in the mock bucket
  sql_ro -v mb="$MOCK_BUCKET" <<'SQL'
-- robot-mock: existing
SELECT r.robot_id, COALESCE(r.report_etag, ''), COALESCE(s.set_hash, '')
FROM robot r LEFT JOIN robot_snapshot s ON s.id = r.latest_snapshot_id
WHERE r.bucket = :'mb' ORDER BY r.robot_id;
SQL
}

foreign_marker() { # robot ids of the mock bucket whose marker is not ours
  awk -F'|' -v m="$MOCK_MARKER" '$1 != "" && $2 != m { print $1 }' <<<"$1" | tr '\n' ' '
}

insert_robot() { # id sha file
  {
    cat <<'SQL'
-- robot-mock: insert
BEGIN;
CREATE TEMP TABLE mock_rep ON COMMIT DROP AS SELECT $mock$
SQL
    cat "$3"
    cat <<'SQL'
$mock$::jsonb AS j;
INSERT INTO robot (bucket, robot_id, report_etag, report_outcome, checked_at)
VALUES (:'mb', :'rid', :'marker', 'ok', now()) RETURNING id \gset r_
INSERT INTO robot_snapshot (robot_pk, observed_at, set_hash, entry_count)
VALUES (:r_id, now(), :'sha', 0) RETURNING id \gset s_
INSERT INTO robot_snapshot_entry (snapshot_id, name, version, publisher, install_date)
SELECT :s_id, e->>'name', e->>'version', e->>'publisher', to_jsonb(e->>'install_date')
FROM mock_rep, jsonb_array_elements(mock_rep.j) AS e;
UPDATE robot_snapshot SET entry_count = (SELECT count(*) FROM robot_snapshot_entry WHERE snapshot_id = :s_id) WHERE id = :s_id;
UPDATE robot SET latest_snapshot_id = :s_id WHERE id = :r_id;
COMMIT;
SQL
  } | sql -v mb="$MOCK_BUCKET" -v rid="$1" -v marker="$MOCK_MARKER" -v sha="$2" >/dev/null
}

remove_unlisted() { # ids, comma separated: deletes the mock robots with none of these ids; prints how many
  sql -v mb="$MOCK_BUCKET" -v marker="$MOCK_MARKER" -v ids="$1" <<'SQL'
-- robot-mock: unlisted
WITH d AS (DELETE FROM robot WHERE bucket = :'mb' AND report_etag = :'marker'
           AND robot_id <> ALL (string_to_array(:'ids', ',')) RETURNING 1)
SELECT count(*) FROM d;
SQL
}

cmd_load() {
  local i out="$SCRIPT_DIR/$MOCK_OUT_DIR" existing foreign id sha cur created=0 already=0 failed=0 line gone
  local -a ids=() shas=()
  [ -f "$out/manifest.tsv" ] || { error "load: no reports in $MOCK_OUT_DIR (run ./robot-mock.sh generate first)"; return 1; }
  while IFS=$'\t' read -r id _ _ _ _ _ sha; do ids+=("$id"); shas+=("$sha"); done <"$out/manifest.tsv"
  [ "${#ids[@]}" -gt 0 ] || { error "load: the manifest in $MOCK_OUT_DIR is empty (run ./robot-mock.sh generate first)"; return 1; }
  for id in "${ids[@]}"; do
    [ -f "$out/$id.json" ] || { error "load: $id.json is missing in $MOCK_OUT_DIR (run generate)"; return 1; }
    ! grep -qF '$mock$' "$out/$id.json" || { error "load: $id.json contains the text \$mock\$"; return 1; }
  done
  existing="$(read_existing)" || { error "load: cannot read the catalog"; return 1; }
  foreign="$(foreign_marker "$existing")"
  [ -z "$foreign" ] || { error "load: robot(s) ${foreign}in bucket $MOCK_BUCKET have another marker than $MOCK_MARKER; nothing was changed"; return 1; }
  for i in "${!ids[@]}"; do
    cur="$(awk -F'|' -v id="${ids[$i]}" '$1 == id { print $3; f = 1 } END { if (!f) print "-" }' <<<"$existing")"
    if [ "$cur" != "-" ] && [ "$cur" != "${shas[$i]}" ]; then
      error "load: ${ids[$i]} is loaded with a different report; run ./robot-mock.sh remove first; nothing was changed"; return 1
    fi
  done
  gone="$(remove_unlisted "$(IFS=,; echo "${ids[*]}")")" || { error "load: cannot remove the mock robots that are not in the reports"; return 1; }
  [ "$gone" -eq 0 ] || log "load: removed $gone robot(s) that are not in the reports"
  for i in "${!ids[@]}"; do
    id="${ids[$i]}"
    if awk -F'|' -v id="$id" '$1 == id { f = 1 } END { exit !f }' <<<"$existing"; then already=$((already + 1)); continue; fi
    if line="$(insert_robot "$id" "${shas[$i]}" "$out/$id.json" 2>&1)"; then created=$((created + 1))
    else error "load: $id failed: $(head -n 1 <<<"$line")"; failed=$((failed + 1)); fi
  done
  log "load: created $created robot(s), already loaded $already"
  [ "$failed" -eq 0 ]
}

cmd_remove() {
  local existing foreign n
  existing="$(read_existing)" || { error "remove: cannot read the catalog"; return 1; }
  foreign="$(foreign_marker "$existing")"
  [ -z "$foreign" ] || { error "remove: robot(s) ${foreign}in bucket $MOCK_BUCKET have another marker than $MOCK_MARKER; nothing was deleted"; return 1; }
  n="$(sql -v mb="$MOCK_BUCKET" -v marker="$MOCK_MARKER" <<'SQL'
-- robot-mock: delete
WITH d AS (DELETE FROM robot WHERE bucket = :'mb' AND report_etag = :'marker' RETURNING 1)
SELECT count(*) FROM d;
SQL
)" || { error "remove: delete failed"; return 1; }
  if [ "$n" -eq 0 ]; then log "remove: already removed"; else log "remove: removed $n robot(s)"; fi
}

cmd_show() {
  local row total one three nb_novarc nb_plain
  row="$(sql_ro -v mb="$MOCK_BUCKET" -v marker="$MOCK_MARKER" <<'SQL'
-- robot-mock: show
SELECT count(*), count(*) FILTER (WHERE b = 1), count(*) FILTER (WHERE b = 3),
       count(*) FILTER (WHERE b = 0 AND n > 0), count(*) FILTER (WHERE b = 0 AND n = 0)
FROM (SELECT (SELECT count(*) FROM v_robot_bundle x WHERE x.robot_pk = r.id) AS b,
             (SELECT count(*) FROM v_robot_other_package o WHERE o.robot_pk = r.id AND o.is_novarc) AS n
      FROM robot r WHERE r.bucket = :'mb' AND r.report_etag = :'marker') t;
SQL
)" || { error "show: cannot read the catalog"; return 1; }
  IFS='|' read -r total one three nb_novarc nb_plain <<<"$row"
  printf 'Mock robots in bucket %s\n' "$MOCK_BUCKET"
  printf '  %-40s %s\n' "robots" "$total" "with 1 bundle" "$one" "with 3 bundles" "$three" \
    "no bundle, with Novarc packages" "$nb_novarc" "no bundle, without Novarc packages" "$nb_plain"
}

cmd_verify() {
  local out="$SCRIPT_DIR/$MOCK_OUT_DIR" rows id entries bundles installed other fails=0 checked=0 line
  local g_bundles g_installed g_other g_entries
  [ -f "$out/manifest.tsv" ] || { error "verify: no manifest in $MOCK_OUT_DIR (run ./robot-mock.sh generate first)"; return 1; }
  rows="$(sql_ro -v mb="$MOCK_BUCKET" -v marker="$MOCK_MARKER" <<'SQL'
-- robot-mock: verify
SELECT r.robot_id,
       (SELECT count(*) FROM v_robot_bundle x WHERE x.robot_pk = r.id),
       (SELECT count(*) FROM v_robot_component c WHERE c.robot_pk = r.id AND c.installed),
       (SELECT count(*) FROM v_robot_other_package o WHERE o.robot_pk = r.id),
       COALESCE(s.entry_count, -1)
FROM robot r LEFT JOIN robot_snapshot s ON s.id = r.latest_snapshot_id
WHERE r.bucket = :'mb' AND r.report_etag = :'marker' ORDER BY r.robot_id;
SQL
)" || { error "verify: cannot read the catalog"; return 1; }
  while IFS=$'\t' read -r id _ entries bundles installed other _; do
    checked=$((checked + 1))
    line="$(awk -F'|' -v id="$id" '$1 == id { print; f = 1 } END { if (!f) print "-" }' <<<"$rows")"
    if [ "$line" = "-" ]; then error "verify: FAIL $id not loaded"; fails=$((fails + 1)); continue; fi
    IFS='|' read -r _ g_bundles g_installed g_other g_entries <<<"$line"
    [ "$g_entries" = "$entries" ] || { error "verify: FAIL $id entries $g_entries, manifest $entries"; fails=$((fails + 1)); }
    [ "$g_bundles" = "$bundles" ] || { error "verify: FAIL $id bundles $g_bundles, manifest $bundles"; fails=$((fails + 1)); }
    [ "$g_installed" = "$installed" ] || { error "verify: FAIL $id installed components $g_installed, manifest $installed"; fails=$((fails + 1)); }
    [ "$g_other" = "$other" ] || { error "verify: FAIL $id other packages $g_other, manifest $other"; fails=$((fails + 1)); }
  done <"$out/manifest.tsv"
  while IFS='|' read -r id _; do
    [ -n "$id" ] || continue
    awk -F'\t' -v id="$id" '$1 == id { f = 1 } END { exit !f }' "$out/manifest.tsv" \
      || { error "verify: FAIL $id is loaded but not in the manifest"; fails=$((fails + 1)); }
  done <<<"$rows"
  [ "$fails" -eq 0 ] || return 1
  log "verify: PASS $checked robot(s) match the manifest (entries, bundles, installed components, other packages)"
}

main() {
  local cmd="${1:-}"
  case "$cmd" in -h|--help) load_conf; usage; exit 0 ;; esac
  [ -n "$cmd" ] || { error "a command is needed: generate, load, show, verify or remove (--help)"; exit 2; }
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --robots) [ "$#" -ge 2 ] || { error "--robots needs a number"; exit 2; }; MOCK_ROBOTS="$2"; ROBOTS_GIVEN=1; shift 2 ;;
      --packages) [ "$#" -ge 2 ] || { error "--packages needs a number"; exit 2; }; MOCK_PACKAGES_MAX="$2"; PACKAGES_GIVEN=1; shift 2 ;;
      -h|--help) load_conf; usage; exit 0 ;;
      *) error "unknown option: $1"; exit 2 ;;
    esac
  done
  case "$cmd" in generate|load|show|verify|remove) ;; *) error "unknown command: $cmd"; exit 2 ;; esac
  if [ "$cmd" != generate ] && [ "$((ROBOTS_GIVEN + PACKAGES_GIVEN))" -gt 0 ]; then
    error "--robots and --packages apply to generate only"; exit 2
  fi
  local given_robots="$MOCK_ROBOTS" given_packages="$MOCK_PACKAGES_MAX"
  load_conf
  [ "$ROBOTS_GIVEN" -eq 0 ] || MOCK_ROBOTS="$given_robots"
  [ "$PACKAGES_GIVEN" -eq 0 ] || MOCK_PACKAGES_MAX="$given_packages"
  [[ "$MOCK_ROBOTS" =~ ^[0-9]+$ && "$MOCK_ROBOTS" -ge 1 ]] || { error "--robots must be a whole number of at least 1"; exit 2; }
  [[ "$MOCK_PACKAGES_MAX" =~ ^[0-9]+$ && "$MOCK_PACKAGES_MAX" -ge "$MOCK_PACKAGES_MIN" ]] || { error "--packages must be a whole number not below MOCK_PACKAGES_MIN ($MOCK_PACKAGES_MIN)"; exit 2; }
  trap cleanup EXIT
  db_connect || exit 1
  "cmd_$cmd"
}

main "$@"
