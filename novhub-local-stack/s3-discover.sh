#!/usr/bin/env bash
# Read-only discovery of which buckets hold bundle and software-version data, across the profiles in aws-profiles.conf.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/../lib/dev-log-lib"

PROFILES_CONF="$SCRIPT_DIR/aws-profiles.conf"
DISCOVERY_CONF="$SCRIPT_DIR/s3-discovery.conf"
STATE_SUBDIR="$SCRIPT_DIR/.state/s3-discovery"
STATE_DIR_MODE=700
STATE_FILE_MODE=600
DELIMITER="/"
LIST_PAGE_SIZE=1000
GET_DIR="$STATE_SUBDIR/get"
GET_DECOMPRESS_FACTOR=20

usage() {
  cat <<USAGE
Usage: $(basename "$0") accounts   [--only a,b]
       $(basename "$0") buckets    [--only a,b]
       $(basename "$0") prefixes   --profile P --bucket B [--robot R ...] [--name-contains S]
       $(basename "$0") list       --profile P --bucket B --prefix X [--prefix Y ...] [--depth N] [--max N] [--name-contains S] [--delimiter]
       $(basename "$0") get        --profile P --bucket B --key K [--key K2 ...] [--max-bytes N]
       $(basename "$0") bundles    --file <saved Packages file> [--name novarc-bundle-X]
       $(basename "$0") inventory [--only a,b] [--profile P --bucket B] [--no-fetch]
       $(basename "$0") catalog-check [--only a,b]
       $(basename "$0") tables     [--only a,b]
       $(basename "$0") dynamo     [--profile P] [--table T] [--max N]
       $(basename "$0") -h | --help

Read-only against AWS: list, head-object, get-object, describe-table, scan and identity calls only. Nothing in AWS is created or changed; the get subcommand writes files under .state.
Profiles (name, account id) come from $(basename "$PROFILES_CONF"); keywords, bounds and
named robots from $(basename "$DISCOVERY_CONF"). No bucket name is hardcoded.

  accounts   per profile: sts account id vs the table -> ok / wrong account / not logged in
  buckets    per profile: list-buckets (names only) with a mark per bucket:
               MATCH-data      name starts with a DATA_BUCKET_PREFIXES entry
               MATCH-artifacts name equals an ARTIFACT_BUCKET_NAMES entry
               MATCH-keyword   name contains a KEYWORDS entry
             saved to .state/s3-discovery/buckets.tsv
  prefixes   top-level prefixes of one bucket (bounded by MAX_PREFIXES). Robot probes run
             only for data buckets (DATA_BUCKET_PREFIXES) or when --robot is given. For each robot
             (--robot, repeatable, else NAMED_ROBOTS): objects of <robot>/<HEALTH_FOLDER>/ (name, size,
             last-modified) and the folders under <robot>/ whose name has a FOLDER_KEYWORDS entry,
             plus one level inside folders of a keyword match.

  list       read-only listing of any prefix: key, size, last-modified. Without --delimiter it
             lists every key under the prefix (flat; --prefix can be repeated); with --delimiter (or --depth N > 1) it
             lists one level (PRE = folder) and, for depth N, folders down N levels. --name-contains S
             keeps only entries whose name contains S (case-insensitive; with --depth only shown
             folders are entered). It stops at --max entries (default MAX_OBJECTS) or after
             SCAN_MAX_KEYS scanned keys and then prints TRUNCATED with the reason; otherwise
             it prints "complete: N entries".
  get        read-only get-object of one or more keys. Saved as
             .state/s3-discovery/get/<bucket>/<key> (files 0600, directories 0700), with the ETag
             in <file>.etag. Prints "already saved (same ETag ...)" when the saved copy has the same
             ETag, and does not download again. Refuses objects over --max-bytes (default GET_MAX_BYTES,
             1 MB; pass a larger --max-bytes to override). A gzip file is also saved decompressed
             (same name without .gz, or <file>.txt), cut at 20 times --max-bytes. Prints the size and the
             first GET_SCREEN_LINES (40) lines to the screen; binary content is not shown.
  inventory  robot data buckets: per profile the buckets whose name starts with a DATA_BUCKET_PREFIXES entry, plus
             the INVENTORY_BUCKET lines (profile|bucket) of the config; --profile P --bucket B inventories
             one bucket. Per bucket: the number of robot prefixes; the objects under <robot>/<HEALTH_FOLDER>/
             (count, bytes, oldest and newest last-modified) per INVENTORY_PATTERN (software_version,
             installed_packages, log, other), the most frequent other names, every name that looks like a
             package report, and the distinct formats of the objects read (JSON key shape, TSV header, text
             first line). One sample of each pattern, robot type and format is saved under
             .state/s3-discovery/get/<bucket>/<key> (files 0600, same layout as get). A bucket a profile
             cannot read is flagged UNREADABLE with the exact error. --no-fetch lists only and reads no object.
             Reports and listings (report.txt, objects.tsv, samples.tsv, summary.tsv) are saved under
             .state/s3-discovery/inventory/<bucket>/ and a combined summary under inventory/summary.tsv.
             Read-only against AWS: list-buckets, list-objects-v2 and get-object.
  catalog-check  per CATALOG_CHECK line of s3-discovery.conf (profile, artifacts bucket, repository bucket,
             repository prefixes): lists both buckets completely (object count and bytes, per top-level
             folder), reads the Packages indexes, and checks every bundle.toml, bundle-status and sbom
             object: which exist per index entry, LastModified against the .deb, parse failures, the
             name mapping (add CATALOG_NAME_PREFIX, replace _ with -) and the -rc-N version form.
             Objects are saved under .state/s3-discovery/catalog-check/<profile>/ and reused when the
             ETag is unchanged; the report is saved there as report.txt. Read-only against AWS.
  bundles    no AWS call. Reads a Packages index saved by get and lists every novarc-bundle-*
             package: name, number of versions and the versions (natural sort), then totals.
             With --name it prints each version of that bundle with its Depends entries, one per line.
  tables     per profile: every DynamoDB table in the region of the profile, with its key schema and item count;
             reads no item. Saved to .state/s3-discovery/tables.tsv
  dynamo     per table in DYNAMO_TABLES, or only --table T (profile DYNAMO_PROFILE or --profile; region from that
             profile): describe-table (key schema, item count), a scan limited to --max N (default DYNAMO_MAX_ITEMS)
             items, the attribute names seen, and whether the key schema allows history (a RANGE
             key) or one record per name. Raw output saved to .state/s3-discovery/dynamo-<table>.*

A failed AWS call prints its exact message and the script continues; the exit status
is non-zero if any call failed.
USAGE
}

FAILED=0
DATA_BUCKET_PREFIXES=""; ARTIFACT_BUCKET_NAMES=""; KEYWORDS=""; FOLDER_KEYWORDS=""; HEALTH_FOLDER=""
MAX_PREFIXES=""; MAX_OBJECTS=""; NAMED_ROBOTS=""; DYNAMO_PROFILE=""; DYNAMO_TABLES=""; DYNAMO_MAX_ITEMS=""; SCAN_MAX_KEYS=""; GET_MAX_BYTES=""; GET_SCREEN_LINES=""
P_NAME=(); P_ACCT=()

CATALOG_CHECKS=()
INVENTORY_BUCKETS=(); INVENTORY_PATTERNS=()
INVENTORY_PACKAGE_WORDS=""; INVENTORY_FETCH_LABELS=""; INVENTORY_MAX_ROBOTS=""; INVENTORY_MAX_KEYS_PER_ROBOT=""; INVENTORY_FETCH_CAP=""; INVENTORY_FETCH_MAX_BYTES=""; INVENTORY_WORKERS=""
load_settings() {
  local line key val name acct rest
  [ -f "$PROFILES_CONF" ] || { error "missing $PROFILES_CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in PROFILE=*) IFS='|' read -r name acct rest <<<"${line#PROFILE=}"; P_NAME+=("$name"); P_ACCT+=("$acct") ;; esac
  done <"$PROFILES_CONF"
  [ -f "$DISCOVERY_CONF" ] || { error "missing $DISCOVERY_CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in
      CATALOG_CHECK) CATALOG_CHECKS+=("$val") ;;
      INVENTORY_BUCKET) INVENTORY_BUCKETS+=("$val") ;;
      INVENTORY_PATTERN) INVENTORY_PATTERNS+=("$val") ;;
      INVENTORY_PACKAGE_WORDS|INVENTORY_FETCH_LABELS|INVENTORY_MAX_ROBOTS|INVENTORY_MAX_KEYS_PER_ROBOT|INVENTORY_FETCH_CAP|INVENTORY_FETCH_MAX_BYTES|INVENTORY_WORKERS) printf -v "$key" '%s' "$val" ;;
      CATALOG_INDEX_PATH|CATALOG_BUNDLE_PREFIX|CATALOG_NAME_PREFIX|CATALOG_STATUS_FOLDER|CATALOG_MAX_KEYS|CATALOG_INDEX_MAX_BYTES|CATALOG_TOML_MAX_BYTES|CATALOG_SBOM_MAX_BYTES|CATALOG_SAMPLE|CATALOG_WORKERS) printf -v "$key" '%s' "$val" ;;
      DATA_BUCKET_PREFIXES|ARTIFACT_BUCKET_NAMES|KEYWORDS|FOLDER_KEYWORDS|HEALTH_FOLDER|MAX_PREFIXES|MAX_OBJECTS|NAMED_ROBOTS|DYNAMO_PROFILE|DYNAMO_TABLES|DYNAMO_MAX_ITEMS|SCAN_MAX_KEYS|GET_MAX_BYTES|GET_SCREEN_LINES) printf -v "$key" '%s' "$val" ;;
      *) error "unknown key in $DISCOVERY_CONF: $key"; exit 1 ;;
    esac
  done <"$DISCOVERY_CONF"
  local k
  for k in DATA_BUCKET_PREFIXES ARTIFACT_BUCKET_NAMES KEYWORDS FOLDER_KEYWORDS HEALTH_FOLDER MAX_PREFIXES MAX_OBJECTS DYNAMO_PROFILE DYNAMO_TABLES DYNAMO_MAX_ITEMS SCAN_MAX_KEYS GET_MAX_BYTES GET_SCREEN_LINES; do
    [ -n "${!k}" ] || { error "$DISCOVERY_CONF is missing $k"; exit 1; }
  done
  [[ "$MAX_PREFIXES" =~ ^[0-9]+$ && "$MAX_OBJECTS" =~ ^[0-9]+$ && "$DYNAMO_MAX_ITEMS" =~ ^[0-9]+$ && "$SCAN_MAX_KEYS" =~ ^[0-9]+$ && "$GET_MAX_BYTES" =~ ^[0-9]+$ && "$GET_SCREEN_LINES" =~ ^[0-9]+$ ]] || { error "MAX_PREFIXES, MAX_OBJECTS and DYNAMO_MAX_ITEMS must be numbers"; exit 1; }
}

profile_selected() { # name, only-list
  [ -z "$2" ] && return 0
  case ",$2," in *",$1,"*) return 0 ;; *) return 1 ;; esac
}

contains_any() { # name, comma list -> substring match, case-insensitive
  local n="${1,,}" item
  local -a items; IFS=',' read -r -a items <<<"${2,,}"
  for item in "${items[@]}"; do [ -n "$item" ] && [[ "$n" == *"$item"* ]] && return 0; done
  return 1
}
starts_with_any() {
  local n="${1,,}" item
  local -a items; IFS=',' read -r -a items <<<"${2,,}"
  for item in "${items[@]}"; do [ -n "$item" ] && [[ "$n" == "$item"* ]] && return 0; done
  return 1
}
equals_any() {
  local n="${1,,}" item
  local -a items; IFS=',' read -r -a items <<<"${2,,}"
  for item in "${items[@]}"; do [ "$n" = "$item" ] && return 0; done
  return 1
}

mark_bucket() {
  local m=""
  starts_with_any "$1" "$DATA_BUCKET_PREFIXES" && m="MATCH-data"
  equals_any "$1" "$ARTIFACT_BUCKET_NAMES" && m="${m:+$m,}MATCH-artifacts"
  contains_any "$1" "$KEYWORDS" && m="${m:+$m,}MATCH-keyword"
  echo "${m:--}"
}

AWS_OUT=""
aws_run() { # runs aws, sets AWS_OUT; returns aws exit code; prints exact error on failure
  AWS_OUT="$("$@" 2>&1)"; local rc=$?
  if [ "$rc" -ne 0 ]; then
    FAILED=1
    error "failed: $(printf '%s' "$AWS_OUT" | head -n 3 | tr '\n' ' ')"
  fi
  return "$rc"
}

state_dir() {
  mkdir -p "$STATE_SUBDIR"; chmod "$STATE_DIR_MODE" "$STATE_SUBDIR"
}

cmd_accounts() {
  local only="$1" i rc=0 got
  printf '%-18s %-14s %s\n' PROFILE ACCOUNT STATUS
  for i in "${!P_NAME[@]}"; do
    profile_selected "${P_NAME[$i]}" "$only" || continue
    if got="$(aws sts get-caller-identity --profile "${P_NAME[$i]}" --query Account --output text 2>&1)"; then
      if [ "$got" = "${P_ACCT[$i]}" ]; then printf '%-18s %-14s %s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" ok
      else printf '%-18s %-14s %s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" "wrong account (got $got)"; rc=1; fi
    else
      printf '%-18s %-14s %s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" "not logged in: $(printf '%s' "$got" | head -n 1)"; rc=1
    fi
  done
  return "$rc"
}

cmd_buckets() {
  local only="$1" i name out tsv
  state_dir
  tsv="$STATE_SUBDIR/buckets.tsv"
  : >"$tsv"; chmod "$STATE_FILE_MODE" "$tsv"
  printf '%-18s %-14s %-48s %s\n' PROFILE ACCOUNT BUCKET MARK
  for i in "${!P_NAME[@]}"; do
    profile_selected "${P_NAME[$i]}" "$only" || continue
    if ! aws_run aws s3api list-buckets --profile "${P_NAME[$i]}" --query 'Buckets[].Name' --output text; then
      printf '%-18s %-14s %-48s %s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" "-" "denied or not logged in"
      continue
    fi
    out="$AWS_OUT"
    if [ -z "$out" ] || [ "$out" = "None" ]; then
      printf '%-18s %-14s %-48s %s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" "(no buckets)" "-"; continue
    fi
    for name in $out; do
      printf '%-18s %-14s %-48s %s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" "$name" "$(mark_bucket "$name")"
      printf '%s\t%s\t%s\t%s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" "$name" "$(mark_bucket "$name")" >>"$tsv"
    done
  done
  log "saved: $tsv"
}

LIST_PARSE_PY='import json,sys
d=json.load(sys.stdin); n=sys.argv[1].lower()
for p in d.get("CommonPrefixes",[]):
    if n in p["Prefix"].lower(): print("P\t"+p["Prefix"])
for o in d.get("Contents",[]):
    if n in o["Key"].lower(): print("K\t%s\t%s\t%s" % (o["Key"],o["Size"],o["LastModified"]))
print("S\t%d" % (len(d.get("Contents",[]))+len(d.get("CommonPrefixes",[]))))
print("T\t"+(d.get("NextContinuationToken","") if d.get("IsTruncated") else ""))'

EMITTED=0; LIST_LIMIT=0; TRUNC_MAX=0; TRUNC_SCAN=0; SCANNED=0; INDENT="  "; LEVEL_PREFIXES=()

reset_list() { EMITTED=0; TRUNC_MAX=0; TRUNC_SCAN=0; SCANNED=0; LEVEL_PREFIXES=(); }

list_report() {
  if [ "$TRUNC_MAX" -eq 1 ]; then
    warn "TRUNCATED: stopped at the limit of $LIST_LIMIT entries; more exist. Raise --max or narrow --prefix / --name-contains."
  elif [ "$TRUNC_SCAN" -eq 1 ]; then
    warn "TRUNCATED: scanned $SCANNED keys (SCAN_MAX_KEYS=$SCAN_MAX_KEYS) without reaching the end; narrow --prefix."
  else
    log "complete: $EMITTED entries ($SCANNED scanned)"
  fi
}

# One list-objects-v2 call per page (no CLI pagination); stops at LIST_LIMIT entries or SCAN_MAX_KEYS scanned keys.
list_level() { # profile bucket prefix delimiter(0|1) name depth
  local profile="$1" bucket="$2" prefix="$3" delim="$4" name="$5" depth="$6"
  local token="" tag a b c parsed sub saved_indent
  local -a subs=() args
  while :; do
    args=(aws s3api list-objects-v2 --no-paginate --profile "$profile" --bucket "$bucket" --prefix "$prefix" \
      --max-keys "$LIST_PAGE_SIZE" --output json)
    [ "$delim" -eq 1 ] && args+=(--delimiter "$DELIMITER")
    [ -n "$token" ] && args+=(--continuation-token "$token")
    aws_run "${args[@]}" || return 1
    parsed="$(printf '%s' "$AWS_OUT" | python3 -I -c "$LIST_PARSE_PY" "$name")" || { error "could not parse the listing"; FAILED=1; return 1; }
    token=""
    while IFS=$'\t' read -r tag a b c; do
      case "$tag" in
        P|K)
          if [ "$EMITTED" -ge "$LIST_LIMIT" ]; then TRUNC_MAX=1; return 0; fi
          EMITTED=$((EMITTED + 1))
          if [ "$tag" = P ]; then printf '%sPRE  %s\n' "$INDENT" "$a"; subs+=("$a"); LEVEL_PREFIXES+=("$a")
          else printf '%s%s\t%s\t%s\n' "$INDENT" "$a" "$b" "$c"; fi ;;
        S) SCANNED=$((SCANNED + a)) ;;
        T) token="$a" ;;
      esac
    done <<<"$parsed"
    [ -n "$token" ] || break
    if [ "$SCANNED" -ge "$SCAN_MAX_KEYS" ]; then TRUNC_SCAN=1; break; fi
  done
  if [ "$depth" -gt 1 ]; then
    saved_indent="$INDENT"; INDENT="$INDENT  "
    for sub in ${subs[@]+"${subs[@]}"}; do
      [ "$TRUNC_MAX" -eq 0 ] || break
      list_level "$profile" "$bucket" "$sub" "$delim" "$name" $((depth - 1)) || true
    done
    INDENT="$saved_indent"
  fi
}

cmd_list() {
  local profile="$1" bucket="$2" prefix="$3" depth="$4" max="$5" name="$6" delim="$7"
  [ "$depth" -gt 1 ] && delim=1
  reset_list; LIST_LIMIT="$max"
  log "list s3://$bucket/$prefix (profile $profile, delimiter=$delim, depth=$depth, max=$max${name:+, name-contains=$name})"
  list_level "$profile" "$bucket" "$prefix" "$delim" "$name" "$depth" || true
  list_report
}

cmd_prefixes() {
  local profile="$1" bucket="$2" name="$3"; shift 3
  local -a robots=("$@") kids
  local r p
  log "top-level prefixes of $bucket ($profile)"
  reset_list; LIST_LIMIT="$MAX_PREFIXES"
  list_level "$profile" "$bucket" "" 1 "" 1 || true
  list_report
  if [ "${#robots[@]}" -eq 0 ]; then
    if starts_with_any "$bucket" "$DATA_BUCKET_PREFIXES"; then
      IFS=',' read -r -a robots <<<"$NAMED_ROBOTS"
    else
      log "robot probes skipped: $bucket is not a data bucket (DATA_BUCKET_PREFIXES); pass --robot to force"
      return 0
    fi
  fi
  for r in ${robots[@]+"${robots[@]}"}; do
    [ -n "$r" ] || continue
    log "robot $r: objects in $r/$HEALTH_FOLDER/${name:+ with name containing '$name'}"
    reset_list; LIST_LIMIT="$MAX_OBJECTS"
    list_level "$profile" "$bucket" "$r/$HEALTH_FOLDER/" 0 "$name" 1 || true
    list_report
    log "robot $r: folders under $r/"
    reset_list; LIST_LIMIT="$MAX_PREFIXES"
    list_level "$profile" "$bucket" "$r/" 1 "" 1 || true
    list_report
    kids=(${LEVEL_PREFIXES[@]+"${LEVEL_PREFIXES[@]}"})
    for p in ${kids[@]+"${kids[@]}"}; do
      contains_any "$p" "$FOLDER_KEYWORDS" || continue
      log "KEYWORD-MATCH folder $p: one level inside"
      reset_list; LIST_LIMIT="$MAX_PREFIXES"
      list_level "$profile" "$bucket" "$p" 1 "" 1 || true
      list_report
    done
  done
}

SUMMARIZE_ITEMS_PY='import json,sys
d=json.load(sys.stdin); items=d.get("Items",[])
names=sorted({k for it in items for k in it})
print("  items returned: %d" % len(items))
print("  attributes seen: %s" % (", ".join(names) if names else "(none)"))
for it in items[:3]:
    print("  sample: " + ", ".join("%s=%s" % (k, list(v.values())[0]) for k, v in sorted(it.items()) if k in ("repo-name","software-name","name","version","revision","branch","filename","s3_uri","utc")))'

cmd_tables() { # only-list
  local only="$1" i t tsv keys count
  local -a names
  state_dir
  tsv="$STATE_SUBDIR/tables.tsv"
  : >"$tsv"; chmod "$STATE_FILE_MODE" "$tsv"
  printf '%-24s %-14s %-48s %-10s %s\n' PROFILE ACCOUNT TABLE ITEMS KEYS
  for i in "${!P_NAME[@]}"; do
    profile_selected "${P_NAME[$i]}" "$only" || continue
    if ! aws_run aws dynamodb list-tables --profile "${P_NAME[$i]}" --query 'TableNames[]' --output text; then
      printf '%-24s %-14s %s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" "denied or not logged in"; continue
    fi
    if [ -z "$AWS_OUT" ] || [ "$AWS_OUT" = "None" ]; then printf '%-24s %-14s %s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" "(no tables)"; continue; fi
    read -r -d '' -a names <<<"$AWS_OUT" || true
    for t in "${names[@]}"; do
      keys="-"; count="-"
      if aws_run aws dynamodb describe-table --profile "${P_NAME[$i]}" --table-name "$t" --output json; then
        IFS=$'\t' read -r count keys < <(python3 -I -c 'import json,sys; t=json.load(sys.stdin)["Table"]; print(t.get("ItemCount"), ", ".join("%s(%s)" % (k["AttributeName"],k["KeyType"]) for k in t["KeySchema"]), sep="\t")' <<<"$AWS_OUT")
      fi
      printf '%-24s %-14s %-48s %-10s %s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" "$t" "$count" "$keys"
      printf '%s\t%s\t%s\t%s\t%s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" "$t" "$count" "$keys" >>"$tsv"
    done
  done
  log "saved: $tsv"
}

cmd_dynamo() {
  local profile="$1" t keys rcount hist
  state_dir
  log "dynamodb tables (profile $profile)"
  local -a tables; IFS=',' read -r -a tables <<<"${2:-$DYNAMO_TABLES}"
  for t in "${tables[@]}"; do
    [[ "$t" =~ ^[A-Za-z0-9_.-]{3,255}$ ]] || { error "bad table name in config: $t"; FAILED=1; continue; }
    log "table $t"
    if ! aws_run aws dynamodb describe-table --profile "$profile" --table-name "$t" --output json; then continue; fi
    printf '%s\n' "$AWS_OUT" >"$STATE_SUBDIR/dynamo-$t.describe.json"; chmod "$STATE_FILE_MODE" "$STATE_SUBDIR/dynamo-$t.describe.json"
    keys="$(printf '%s' "$AWS_OUT" | python3 -I -c 'import json,sys; t=json.load(sys.stdin)["Table"]; print(", ".join("%s(%s)" % (k["AttributeName"],k["KeyType"]) for k in t["KeySchema"]))')"
    rcount="$(printf '%s' "$AWS_OUT" | python3 -I -c 'import json,sys; t=json.load(sys.stdin)["Table"]; print("%s items, status %s" % (t.get("ItemCount"), t.get("TableStatus")))')"
    echo "  key schema: $keys"
    echo "  $rcount (ItemCount is updated by DynamoDB about every 6 hours)"
    case "$keys" in
      *"(RANGE)"*) hist="a RANGE key exists: several records per name are possible (history possible); confirm from the sample" ;;
      *) hist="HASH key only: one record per key value, so no history, only the latest record per name" ;;
    esac
    echo "  history: $hist"
    if aws_run aws dynamodb scan --profile "$profile" --table-name "$t" --limit "${3:-$DYNAMO_MAX_ITEMS}" --output json; then
      printf '%s\n' "$AWS_OUT" >"$STATE_SUBDIR/dynamo-$t.scan.json"; chmod "$STATE_FILE_MODE" "$STATE_SUBDIR/dynamo-$t.scan.json"
      printf '%s' "$AWS_OUT" | python3 -I -c "$SUMMARIZE_ITEMS_PY"
      echo "  saved: $STATE_SUBDIR/dynamo-$t.describe.json and dynamo-$t.scan.json"
    fi
  done
}

HEAD_PARSE_PY='import json,sys
d=json.load(sys.stdin)
print(d["ContentLength"])
print(d.get("ETag",""))'

# Reads one object (head first for size and ETag), saves it under .state, shows the first lines.
get_one() { # profile bucket key max-bytes
  local profile="$1" bucket="$2" key="$3" max="$4" meta size etag local_file etag_file tmp text_file shown total decomp_limit
  if [[ -z "$key" || "$key" == /* || "$key" == */ || "$key" == *[[:cntrl:]]* || "/$key/" == *"/../"* || "/$key/" == *"/./"* ]]; then
    error "bad key '$key' (empty, absolute, ends with /, or has . / .. parts)"; FAILED=1; return 1
  fi
  log "get s3://$bucket/$key (profile $profile)"
  aws_run aws s3api head-object --profile "$profile" --bucket "$bucket" --key "$key" --output json || return 1
  meta="$(printf '%s' "$AWS_OUT" | python3 -I -c "$HEAD_PARSE_PY")" || { error "could not parse head-object output"; FAILED=1; return 1; }
  size="${meta%%$'\n'*}"; etag="${meta#*$'\n'}"
  if [ "$size" -gt "$max" ]; then
    error "refused: $key is $size bytes, over --max-bytes $max (raise --max-bytes to fetch it)"; FAILED=1; return 1
  fi
  local_file="$GET_DIR/$bucket/$key"; etag_file="$local_file.etag"
  (umask 077; mkdir -p "$(dirname "$local_file")") || { error "cannot create $(dirname "$local_file")"; FAILED=1; return 1; }
  if [ -f "$local_file" ] && [ -f "$etag_file" ] && [ "$(cat "$etag_file")" = "$etag" ]; then
    log "already saved (same ETag $etag): $local_file"
  else
    tmp="$(umask 077; mktemp "$(dirname "$local_file")/.get.XXXXXX")"
    if ! aws_run aws s3api get-object --profile "$profile" --bucket "$bucket" --key "$key" "$tmp" --output json; then rm -f "$tmp"; return 1; fi
    if [ "$(stat -c '%s' "$tmp")" -ne "$size" ]; then
      error "downloaded size $(stat -c '%s' "$tmp") differs from $size"; rm -f "$tmp"; FAILED=1; return 1
    fi
    chmod "$STATE_FILE_MODE" "$tmp"; mv -f "$tmp" "$local_file"
    (umask 077; printf '%s' "$etag" >"$etag_file")
    log "created: $local_file"
  fi
  shown="$local_file"
  if [ "$(head -c2 "$local_file" | od -An -tx1 | tr -d ' \n')" = "1f8b" ]; then
    case "$key" in *.gz) text_file="${local_file%.gz}" ;; *) text_file="$local_file.txt" ;; esac
    decomp_limit=$((max * GET_DECOMPRESS_FACTOR))
    (umask 077; gzip -dc "$local_file" 2>/dev/null | head -c "$decomp_limit" >"$text_file"; exit "${PIPESTATUS[0]}") || {
      case $? in 141) ;; *) error "not a valid gzip file: $local_file"; FAILED=1; return 1 ;; esac; }
    if [ "$(stat -c '%s' "$text_file")" -ge "$decomp_limit" ]; then warn "decompressed text cut at $decomp_limit bytes"; fi
    chmod "$STATE_FILE_MODE" "$text_file"
    log "decompressed: $text_file"
    shown="$text_file"
  fi
  echo "size: $size bytes   ETag: $etag"
  if [ "$(head -c 4096 "$shown" | tr -d '\000' | wc -c)" -ne "$(head -c 4096 "$shown" | wc -c)" ]; then
    echo "binary content: not shown. Saved at $shown"
    return 0
  fi
  total="$(wc -l <"$shown")"
  head -n "$GET_SCREEN_LINES" "$shown"
  if [ "$total" -gt "$GET_SCREEN_LINES" ]; then echo "... first $GET_SCREEN_LINES of $total lines shown; the full text is in $shown"; fi
}

cmd_get() {
  local profile="$1" bucket="$2" max="$3"; shift 3
  local k
  state_dir
  (umask 077; mkdir -p "$GET_DIR")
  for k in "$@"; do get_one "$profile" "$bucket" "$k" "$max" || true; done
}

BUNDLES_PY='import re,sys
path, want = sys.argv[1], sys.argv[2]
def natural(v): return [int(x) if x.isdigit() else x for x in re.split(r"(\d+)", v)]
entries = {}
total = 0
for stanza in open(path, encoding="utf-8", errors="replace").read().split("\n\n"):
    fields, last = {}, None
    for line in stanza.splitlines():
        if line[:1] in (" ", "\t") and last: fields[last] += " " + line.strip(); continue
        if ":" in line:
            last, _, val = line.partition(":"); fields[last] = val.strip()
    name = fields.get("Package", "")
    if name.startswith("novarc-bundle-"):
        total += 1
        entries.setdefault(name, []).append((fields.get("Version", ""), fields.get("Depends", "")))
if want:
    if want not in entries: print("no package named %s in %s" % (want, path)); sys.exit(3)
    for ver, dep in sorted(entries[want], key=lambda e: natural(e[0])):
        parts = [d.strip() for d in dep.split(",") if d.strip()]
        print("%s %s: %d depends" % (want, ver, len(parts)))
        for d in parts: print("  " + d)
else:
    for name in sorted(entries):
        vers = sorted((e[0] for e in entries[name]), key=natural)
        print("%s (%d): %s" % (name, len(vers), ", ".join(vers)))
    print("bundle names: %d, bundle package entries: %d" % (len(entries), total))'

cmd_bundles() { # file name
  local file="$1" name="$2"
  [ -f "$file" ] && [ -r "$file" ] || { error "not a readable file: $file"; FAILED=1; return 1; }
  python3 -I -c "$BUNDLES_PY" "$file" "$name" || { FAILED=1; return 1; }
}

cmd_catalog_check() { # only-list
  local only="$1" line profile artifacts repo prefixes k rc=0 ran=0
  for k in CATALOG_INDEX_PATH CATALOG_BUNDLE_PREFIX CATALOG_NAME_PREFIX CATALOG_STATUS_FOLDER CATALOG_MAX_KEYS CATALOG_INDEX_MAX_BYTES CATALOG_TOML_MAX_BYTES CATALOG_SBOM_MAX_BYTES CATALOG_SAMPLE CATALOG_WORKERS; do
    [ -n "${!k:-}" ] || { error "$DISCOVERY_CONF is missing $k"; FAILED=1; return 1; }
  done
  [[ "$CATALOG_MAX_KEYS" =~ ^[1-9][0-9]*$ && "$CATALOG_INDEX_MAX_BYTES" =~ ^[1-9][0-9]*$ && "$CATALOG_TOML_MAX_BYTES" =~ ^[1-9][0-9]*$ && "$CATALOG_SBOM_MAX_BYTES" =~ ^[1-9][0-9]*$ && "$CATALOG_SAMPLE" =~ ^[1-9][0-9]*$ && "$CATALOG_WORKERS" =~ ^[1-9][0-9]*$ ]] || { error "CATALOG_* limits must be positive numbers"; FAILED=1; return 1; }
  [ "${#CATALOG_CHECKS[@]}" -gt 0 ] || { error "$DISCOVERY_CONF has no CATALOG_CHECK line"; FAILED=1; return 1; }
  state_dir
  for line in "${CATALOG_CHECKS[@]}"; do
    IFS='|' read -r profile artifacts repo prefixes <<<"$line"
    profile_selected "$profile" "$only" || continue
    ran=1
    python3 -I "$SCRIPT_DIR/s3-catalog-check.py" --profile "$profile" --artifacts-bucket "$artifacts" --repo-bucket "$repo" \
      --repo-prefixes "$prefixes" --index-path "$CATALOG_INDEX_PATH" --bundle-prefix "$CATALOG_BUNDLE_PREFIX" \
      --name-prefix "$CATALOG_NAME_PREFIX" --status-folder "$CATALOG_STATUS_FOLDER" --max-keys "$CATALOG_MAX_KEYS" \
      --index-max-bytes "$CATALOG_INDEX_MAX_BYTES" --toml-max-bytes "$CATALOG_TOML_MAX_BYTES" \
      --sbom-max-bytes "$CATALOG_SBOM_MAX_BYTES" --sample "$CATALOG_SAMPLE" --workers "$CATALOG_WORKERS" \
      --out-dir "$STATE_SUBDIR/catalog-check/$profile" || rc=1
  done
  [ "$ran" -eq 1 ] || { error "no CATALOG_CHECK line matches --only"; FAILED=1; return 1; }
  [ "$rc" -eq 0 ] || FAILED=1
  return "$rc"
}

cmd_inventory() { # only-list profile bucket no-fetch
  local only="$1" one_profile="$2" one_bucket="$3" nofetch="$4"
  local i name k line prof b rc=0 inv_dir="$STATE_SUBDIR/inventory" combined
  local -a pairs=() done_buckets=() pargs=() fetch_arg=()
  for k in INVENTORY_PACKAGE_WORDS INVENTORY_FETCH_LABELS INVENTORY_MAX_ROBOTS INVENTORY_MAX_KEYS_PER_ROBOT INVENTORY_FETCH_CAP INVENTORY_FETCH_MAX_BYTES INVENTORY_WORKERS; do
    [ -n "${!k:-}" ] || { error "$DISCOVERY_CONF is missing $k"; FAILED=1; return 1; }
  done
  [[ "$INVENTORY_MAX_ROBOTS" =~ ^[1-9][0-9]*$ && "$INVENTORY_MAX_KEYS_PER_ROBOT" =~ ^[1-9][0-9]*$ && "$INVENTORY_FETCH_CAP" =~ ^[0-9]+$ && "$INVENTORY_FETCH_MAX_BYTES" =~ ^[1-9][0-9]*$ && "$INVENTORY_WORKERS" =~ ^[1-9][0-9]*$ ]] || { error "INVENTORY_* limits must be numbers"; FAILED=1; return 1; }
  [ "${#INVENTORY_PATTERNS[@]}" -gt 0 ] || { error "$DISCOVERY_CONF has no INVENTORY_PATTERN line"; FAILED=1; return 1; }
  for line in "${INVENTORY_PATTERNS[@]}"; do
    [[ "$line" =~ ^[a-z_]+\|[^|]+$ ]] || { error "bad INVENTORY_PATTERN '$line' (label|glob)"; FAILED=1; return 1; }
    pargs+=(--pattern "${line/|/=}")
  done
  [ "$nofetch" -eq 0 ] || fetch_arg=(--no-fetch)
  state_dir; (umask 077; mkdir -p "$inv_dir" "$GET_DIR")
  : >"$inv_dir/summary.tsv"; : >"$inv_dir/samples.tsv"; chmod "$STATE_FILE_MODE" "$inv_dir/summary.tsv" "$inv_dir/samples.tsv"
  if [ -n "$one_bucket" ]; then
    pairs+=("$one_profile|$one_bucket")
  else
    printf '%-18s %-14s %s\n' PROFILE ACCOUNT "BUCKET LISTING"
    for i in "${!P_NAME[@]}"; do
      profile_selected "${P_NAME[$i]}" "$only" || continue
      if ! aws_run aws s3api list-buckets --profile "${P_NAME[$i]}" --query 'Buckets[].Name' --output text; then
        printf '%-18s %-14s %s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" "cannot list buckets (denied or not logged in)"; continue
      fi
      [ "$AWS_OUT" != None ] || AWS_OUT=""
      for name in $AWS_OUT; do starts_with_any "$name" "$DATA_BUCKET_PREFIXES" && pairs+=("${P_NAME[$i]}|$name"); done
      printf '%-18s %-14s %s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" "listed"
    done
    for line in ${INVENTORY_BUCKETS[@]+"${INVENTORY_BUCKETS[@]}"}; do
      IFS='|' read -r prof b <<<"$line"
      profile_selected "$prof" "$only" && pairs+=("$prof|$b")
    done
  fi
  [ "${#pairs[@]}" -gt 0 ] || { error "inventory: no robot data bucket to inventory"; FAILED=1; return 1; }
  for line in "${pairs[@]}"; do
    IFS='|' read -r prof b <<<"$line"
    [[ "$b" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]] || { error "bad bucket name: $b"; FAILED=1; continue; }
    case " ${done_buckets[*]-} " in *" $b "*) log "inventory: $b already read through another profile; skipped for $prof"; continue ;; esac
    echo
    if python3 -I "$SCRIPT_DIR/s3-robot-inventory.py" --profile "$prof" --bucket "$b" --health-folder "$HEALTH_FOLDER" \
        "${pargs[@]}" --package-words "$INVENTORY_PACKAGE_WORDS" --fetch-labels "$INVENTORY_FETCH_LABELS" \
        --fetch-cap "$INVENTORY_FETCH_CAP" --fetch-max-bytes "$INVENTORY_FETCH_MAX_BYTES" --max-robots "$INVENTORY_MAX_ROBOTS" \
        --max-keys-per-robot "$INVENTORY_MAX_KEYS_PER_ROBOT" --workers "$INVENTORY_WORKERS" ${fetch_arg[@]+"${fetch_arg[@]}"} \
        --out-dir "$inv_dir/$b" --get-dir "$GET_DIR"; then
      done_buckets+=("$b")
    else
      rc=1
    fi
    [ -f "$inv_dir/$b/summary.tsv" ] && cat "$inv_dir/$b/summary.tsv" >>"$inv_dir/summary.tsv"
    [ -f "$inv_dir/$b/samples.tsv" ] && cat "$inv_dir/$b/samples.tsv" >>"$inv_dir/samples.tsv"
  done
  echo
  log "== inventory summary (profile, bucket, status, robots, objects, software_version, installed_packages, package-like)"
  printf '%-16s %-44s %-11s %7s %8s %6s %6s %6s\n' PROFILE BUCKET STATUS ROBOTS OBJECTS SW_VER INST_PK PKG_LK
  while IFS=$'\t' read -r prof b st robots objs sv ip pl _; do
    printf '%-16s %-44s %-11s %7s %8s %6s %6s %6s\n' "$prof" "$b" "$st" "$robots" "$objs" "$sv" "$ip" "$pl"
  done <"$inv_dir/summary.tsv"
  combined="$(awk -F'\t' '$3=="ok" { n += $7; l += $8 } END { printf "%d %d", n, l }' "$inv_dir/summary.tsv")"
  if [ "${combined%% *}" -eq 0 ]; then
    log "installed-packages file: NOT FOUND in any readable bucket (matching '*installed-packages*'; package-report-like names: ${combined##* }); the per-bucket listing proving it is objects.tsv under $inv_dir/<bucket>/"
  else
    log "installed-packages file: found, ${combined%% *} object(s) in total"
  fi
  log "saved: $inv_dir/summary.tsv, $inv_dir/samples.tsv (sample paths), per bucket report.txt and objects.tsv"
  [ "$rc" -eq 0 ] || FAILED=1
  return "$rc"
}

check_name_arg() { [[ "$1" != *[[:cntrl:]]* ]] || { error "bad --name-contains"; exit 2; }; }

main() {
  case "${1:-}" in -h|--help) usage; exit 0 ;; "") usage >&2; exit 2 ;; esac
  local sub="$1"; shift
  load_settings
  local -a list_prefixes_arg=() keys_arg=()
  local file="" bundle_name=""
  local only="" profile="" table="" bucket="" prefix="" name="" depth=1 max="" delim=0 have_prefix=0 nofetch=0
  local -a robots=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --table) [ "$#" -ge 2 ] || { error "--table needs a name"; exit 2; }; table="$2"; shift 2 ;;
      --only) [ "$#" -ge 2 ] || { error "--only needs a list"; exit 2; }; only="$2"; shift 2 ;;
      --profile) [ "$#" -ge 2 ] || { error "--profile needs a name"; exit 2; }; profile="$2"; shift 2 ;;
      --bucket) [ "$#" -ge 2 ] || { error "--bucket needs a name"; exit 2; }; bucket="$2"; shift 2 ;;
      --prefix) [ "$#" -ge 2 ] || { error "--prefix needs a value"; exit 2; }; list_prefixes_arg+=("$2"); have_prefix=1; shift 2 ;;
      --name-contains) [ "$#" -ge 2 ] || { error "--name-contains needs a value"; exit 2; }; name="$2"; shift 2 ;;
      --depth) [ "$#" -ge 2 ] || { error "--depth needs a number"; exit 2; }; depth="$2"; shift 2 ;;
      --max) [ "$#" -ge 2 ] || { error "--max needs a number"; exit 2; }; max="$2"; shift 2 ;;
      --delimiter) delim=1; shift ;;
      --file) [ "$#" -ge 2 ] || { error "--file needs a path"; exit 2; }; file="$2"; shift 2 ;;
      --name) [ "$#" -ge 2 ] || { error "--name needs a value"; exit 2; }; bundle_name="$2"; shift 2 ;;
      --key) [ "$#" -ge 2 ] || { error "--key needs a value"; exit 2; }; keys_arg+=("$2"); shift 2 ;;
      --max-bytes) [ "$#" -ge 2 ] || { error "--max-bytes needs a number"; exit 2; }; max="$2"; shift 2 ;;
      --no-fetch) nofetch=1; shift ;;
      --robot) [ "$#" -ge 2 ] || { error "--robot needs a prefix"; exit 2; }; robots+=("$2"); shift 2 ;;
      -h|--help) usage; exit 0 ;;
      *) error "unknown option: $1"; usage >&2; exit 2 ;;
    esac
  done
  local rc=0
  case "$sub" in
    accounts) cmd_accounts "$only" || rc=1 ;;
    buckets) cmd_buckets "$only" ;;
    prefixes)
      [ -n "$profile" ] && [ -n "$bucket" ] || { error "prefixes needs --profile and --bucket"; exit 2; }
      [[ "$bucket" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]] || { error "bad bucket name"; exit 2; }
      check_name_arg "$name"
      cmd_prefixes "$profile" "$bucket" "$name" ${robots[@]+"${robots[@]}"} ;;
    list)
      [ -n "$profile" ] && [ -n "$bucket" ] && [ "$have_prefix" -eq 1 ] || { error "list needs --profile, --bucket and --prefix"; exit 2; }
      [[ "$bucket" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]] || { error "bad bucket name"; exit 2; }
      [[ "$depth" =~ ^[1-9][0-9]*$ ]] || { error "--depth must be a positive number"; exit 2; }
      [ -n "$max" ] || max="$MAX_OBJECTS"
      [[ "$max" =~ ^[1-9][0-9]*$ ]] || { error "--max must be a positive number"; exit 2; }
      check_name_arg "$name"
      for prefix in "${list_prefixes_arg[@]}"; do
        [[ "$prefix" != *[[:cntrl:]]* ]] || { error "bad --prefix"; exit 2; }
        cmd_list "$profile" "$bucket" "$prefix" "$depth" "$max" "$name" "$delim"
      done ;;
    get)
      [ -n "$profile" ] && [ -n "$bucket" ] && [ "${#keys_arg[@]}" -gt 0 ] || { error "get needs --profile, --bucket and at least one --key"; exit 2; }
      [[ "$bucket" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]] || { error "bad bucket name"; exit 2; }
      [ -n "$max" ] || max="$GET_MAX_BYTES"
      [[ "$max" =~ ^[1-9][0-9]*$ ]] || { error "--max-bytes must be a positive number"; exit 2; }
      cmd_get "$profile" "$bucket" "$max" "${keys_arg[@]}" ;;
    bundles)
      [ -n "$file" ] || { error "bundles needs --file"; exit 2; }
      [[ "$bundle_name" =~ ^[a-z0-9][a-z0-9.+-]*$ || -z "$bundle_name" ]] || { error "bad --name"; exit 2; }
      cmd_bundles "$file" "$bundle_name" || rc=1 ;;
    inventory)
      [ -z "$bucket" ] && [ -z "$profile" ] || { [ -n "$bucket" ] && [ -n "$profile" ] || { error "inventory needs --profile and --bucket together"; exit 2; }; }
      [ -z "$bucket" ] || [[ "$bucket" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]] || { error "bad bucket name"; exit 2; }
      cmd_inventory "$only" "$profile" "$bucket" "$nofetch" || rc=1 ;;
    catalog-check) cmd_catalog_check "$only" || rc=1 ;;
    tables) cmd_tables "$only" ;;
    dynamo)
      [[ "${max:-1}" =~ ^[1-9][0-9]*$ ]] || { error "--max must be a positive number"; exit 2; }
      cmd_dynamo "${profile:-$DYNAMO_PROFILE}" "$table" "$max" ;;
    *) error "unknown subcommand: $sub"; usage >&2; exit 2 ;;
  esac
  [ "$FAILED" -eq 0 ] && [ "$rc" -eq 0 ]
}

main "$@"
