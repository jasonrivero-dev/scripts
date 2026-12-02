#!/usr/bin/env bash
# Creates or verifies one shared SSO session and one profile per account in ~/.aws/config.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/../lib/dev-log-lib"

DEFAULT_CONFIG="$SCRIPT_DIR/aws-profiles.conf"
AWS_DIR="$HOME/.aws"
AWS_CONFIG="$AWS_DIR/config"
DIR_MODE=700
FILE_MODE=600
MANAGED_MARKER="# managed by aws-profiles-setup"
NAME_PATTERN='^[A-Za-z0-9][A-Za-z0-9._-]*$'
ACCOUNT_PATTERN='^[0-9]{12}$'
ROLE_LIST_PATTERN='^[A-Za-z0-9_+=.@-]+(,[A-Za-z0-9_+=.@-]+)*$'
SSO_SCOPES="sso:account:access"
OUTPUT_FORMAT=json
TOTAL_STEPS=8

usage() {
  cat <<EOF
Usage: $(basename "$0") [--config FILE] [--only name,name] [--no-browser] [--skip-s3]
       $(basename "$0") -h | --help

Reads the account table from aws-profiles.conf and makes ~/.aws/config hold one
[sso-session] block and one [profile] block per account, then logs in once and
verifies every profile. No 'aws configure sso' prompts and no account/role lists.

Steps (each prints "already ..." when nothing changed, "created" when it did work):
  1. AWS CLI v2 is installed
  2. ~/.aws is mode $DIR_MODE and ~/.aws/config is mode $FILE_MODE
  3. backup ~/.aws/config.bak-<time> (once, only before the first edit)
  4. [sso-session] block
  5. [profile] blocks that are missing (existing profiles are never changed)
  6. login: one 'aws sso login --sso-session <name>' (browser approval) when needed
  7. verify each profile: sts account id equals the table, role fallback for
     profiles this script wrote, read-only s3api list-buckets check
  8. summary table

Profiles that already exist (for example novai-dev, novarc-artifacts) are only
verified. If their login is expired the script prints the command to run; it does
not log them in.

Options:
  --config FILE    use FILE instead of $DEFAULT_CONFIG
  --only a,b       handle only these profile names from the table
  --no-browser     print the login URL and code instead of opening a browser
  --skip-s3        skip the list-buckets check
  -h, --help       show this help

Exit status is non-zero if any profile is not ok.
EOF
}

CONFIG_FILE="$DEFAULT_CONFIG"
ONLY=""
SKIP_S3=0
NO_BROWSER_ARGS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --config) [ "$#" -ge 2 ] || { error "--config needs a file"; exit 2; }; CONFIG_FILE="$2"; shift 2 ;;
    --only) [ "$#" -ge 2 ] || { error "--only needs a list"; exit 2; }; ONLY="$2"; shift 2 ;;
    --no-browser) NO_BROWSER_ARGS=(--no-browser); shift ;;
    --skip-s3) SKIP_S3=1; shift ;;
    *) error "unknown option: $1"; usage >&2; exit 2 ;;
  esac
done

SSO_SESSION=""; SSO_START_URL=""; SSO_REGION=""; DEFAULT_REGION=""
P_NAME=(); P_ACCT=(); P_ROLES=(); P_KIND=(); R_ROLE=(); R_STATUS=(); R_S3=()

load_config() {
  [ -f "$CONFIG_FILE" ] || { error "config not found: $CONFIG_FILE"; exit 1; }
  local line key val name acct roles
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in
      SSO_SESSION) SSO_SESSION="$val" ;;
      SSO_START_URL) SSO_START_URL="$val" ;;
      SSO_REGION) SSO_REGION="$val" ;;
      DEFAULT_REGION) DEFAULT_REGION="$val" ;;
      PROFILE)
        IFS='|' read -r name acct roles <<<"$val"
        [[ "$name" =~ $NAME_PATTERN ]] || { error "bad profile name in config: '$name'"; exit 1; }
        [[ "$acct" =~ $ACCOUNT_PATTERN ]] || { error "profile $name: account id must be 12 digits"; exit 1; }
        [[ "$roles" =~ $ROLE_LIST_PATTERN ]] || { error "profile $name: bad role list '$roles'"; exit 1; }
        P_NAME+=("$name"); P_ACCT+=("$acct"); P_ROLES+=("$roles") ;;
      *) error "unknown config key: $key"; exit 1 ;;
    esac
  done <"$CONFIG_FILE"
  local k
  for k in SSO_SESSION SSO_START_URL SSO_REGION DEFAULT_REGION; do
    [ -n "${!k}" ] || { error "config is missing $k"; exit 1; }
  done
  [[ "$SSO_SESSION" =~ $NAME_PATTERN ]] || { error "bad SSO_SESSION"; exit 1; }
  [ "${#P_NAME[@]}" -gt 0 ] || { error "config has no PROFILE lines"; exit 1; }
}

filter_only() {
  [ -n "$ONLY" ] || return 0
  local want n i keep
  local -a nn=() na=() nr=()
  IFS=',' read -r -a want <<<"$ONLY"
  for n in "${want[@]}"; do
    keep=0
    for i in "${!P_NAME[@]}"; do [ "${P_NAME[$i]}" = "$n" ] && keep=1; done
    [ "$keep" -eq 1 ] || { error "--only: '$n' is not in the table"; exit 2; }
  done
  for i in "${!P_NAME[@]}"; do
    for n in "${want[@]}"; do
      if [ "${P_NAME[$i]}" = "$n" ]; then nn+=("${P_NAME[$i]}"); na+=("${P_ACCT[$i]}"); nr+=("${P_ROLES[$i]}"); fi
    done
  done
  P_NAME=("${nn[@]}"); P_ACCT=("${na[@]}"); P_ROLES=("${nr[@]}")
}

has_header() { [ -f "$AWS_CONFIG" ] && grep -qxF "$1" "$AWS_CONFIG"; }

block_is_managed() {
  awk -v h="[profile $1]" -v m="$MANAGED_MARKER" '$0==h {getline nxt; if (nxt==m) found=1; exit} END {exit !found}' "$AWS_CONFIG"
}

block_value() {
  awk -v h="$1" -v k="$2" '
    $0==h {inb=1; next}
    /^\[/ {inb=0}
    inb { p=index($0,"="); if (p) { key=substr($0,1,p-1); gsub(/[ \t]/,"",key)
            if (key==k) { v=substr($0,p+1); gsub(/^[ \t]+|[ \t]+$/,"",v); print v; exit } } }' "$AWS_CONFIG"
}

BACKUP_DONE=0
backup_once() {
  [ "$BACKUP_DONE" -eq 0 ] || return 0
  BACKUP_DONE=1
  [ -s "$AWS_CONFIG" ] || return 0
  local dest="$AWS_CONFIG.bak-$(date -u +%Y%m%d%H%M%S)"
  cp -p "$AWS_CONFIG" "$dest"
  chmod "$FILE_MODE" "$dest"
  log "  created: backup $dest"
}

atomic_replace() {
  local tmp="$1"
  chmod "$FILE_MODE" "$tmp"
  mv -f "$tmp" "$AWS_CONFIG"
}

append_text() {
  backup_once
  local tmp
  tmp="$(mktemp "$AWS_DIR/config.tmp.XXXXXX")"
  cat "$AWS_CONFIG" >"$tmp"
  if [ -s "$tmp" ] && [ "$(tail -c1 "$tmp" | od -An -c | tr -d ' ')" != '\n' ]; then printf '\n' >>"$tmp"; fi
  [ -s "$tmp" ] && printf '\n' >>"$tmp"
  printf '%s\n' "$1" >>"$tmp"
  atomic_replace "$tmp"
}

set_role() {
  backup_once
  local tmp
  tmp="$(mktemp "$AWS_DIR/config.tmp.XXXXXX")"
  awk -v h="[profile $1]" -v r="$2" '
    $0==h {inb=1; print; next}
    /^\[/ {inb=0}
    inb && /^sso_role_name[ \t]*=/ {print "sso_role_name = " r; next}
    {print}' "$AWS_CONFIG" >"$tmp"
  atomic_replace "$tmp"
  [ "$(block_value "[profile $1]" sso_role_name)" = "$2" ] || { error "could not set role $2 on $1"; exit 1; }
}

STS_OUT=""; STS_RC=0
sts_account() {
  STS_OUT="$(aws sts get-caller-identity --profile "$1" --query Account --output text 2>&1)" && STS_RC=0 || STS_RC=$?
}

LOGIN_DONE=0; LOGIN_RC=0; SESSION_OK=0
do_login() {
  LOGIN_DONE=1
  warn "A browser window opens. Sign in, approve the request, then return here."
  [ "${#NO_BROWSER_ARGS[@]}" -eq 0 ] || warn "--no-browser: open the printed address in any browser and enter the code."
  aws sso login --sso-session "$SSO_SESSION" ${NO_BROWSER_ARGS[@]+"${NO_BROWSER_ARGS[@]}"} && LOGIN_RC=0 || LOGIN_RC=$?
  if [ "$LOGIN_RC" -eq 0 ]; then log "  login finished"; else error "  login failed (exit $LOGIN_RC)"; fi
}

next_role() {
  local roles="$1" cur="$2" r found=0
  local -a list
  IFS=',' read -r -a list <<<"$roles"
  for r in "${list[@]}"; do
    if [ "$found" -eq 1 ]; then echo "$r"; return 0; fi
    [ "$r" = "$cur" ] && found=1
  done
  return 1
}

s3_check() {
  local i="$1" count
  if [ "$SKIP_S3" -eq 1 ]; then R_S3[$i]="skipped"; return 0; fi
  if count="$(aws s3api list-buckets --profile "${P_NAME[$i]}" --query 'length(Buckets)' --output text 2>&1)"; then
    R_S3[$i]="ok ($count buckets)"
  else
    R_S3[$i]="denied"
    warn "  s3 list-buckets denied for ${P_NAME[$i]}: $(printf '%s' "$count" | head -n 1)"
  fi
}

verify_existing() {
  local i="$1" name="${P_NAME[$i]}"
  R_ROLE[$i]="$(block_value "[profile $name]" sso_role_name)"
  [ -n "${R_ROLE[$i]}" ] || R_ROLE[$i]="(legacy)"
  sts_account "$name"
  if [ "$STS_RC" -ne 0 ]; then
    R_STATUS[$i]="login needed"; R_S3[$i]="-"
    warn "  $name: not logged in. Existing profile, left alone. To log in: aws sso login --profile $name"
    return 0
  fi
  if [ "$STS_OUT" != "${P_ACCT[$i]}" ]; then
    R_STATUS[$i]="wrong account (got $STS_OUT)"; R_S3[$i]="-"; return 0
  fi
  R_STATUS[$i]="ok"; s3_check "$i"
}

verify_managed() {
  local i="$1" name="${P_NAME[$i]}" cur nxt tried
  cur="$(block_value "[profile $name]" sso_role_name)"
  tried="$cur"; R_ROLE[$i]="$cur"; R_S3[$i]="-"
  if [ "$LOGIN_DONE" -eq 1 ] && [ "$LOGIN_RC" -ne 0 ]; then R_STATUS[$i]="login failed"; return 0; fi
  sts_account "$name"
  if [ "$STS_RC" -ne 0 ] && [ "$LOGIN_DONE" -eq 0 ] && [ "$SESSION_OK" -eq 0 ]; then
    do_login
    if [ "$LOGIN_RC" -ne 0 ]; then R_STATUS[$i]="login failed"; return 0; fi
    sts_account "$name"
  fi
  while [ "$STS_RC" -ne 0 ] && { [ "$LOGIN_DONE" -eq 1 ] || [ "$SESSION_OK" -eq 1 ]; }; do
    nxt="$(next_role "${P_ROLES[$i]}" "$cur")" || break
    warn "  $name: role $cur not usable; falling back to $nxt"
    set_role "$name" "$nxt"
    log "  created: role changed to $nxt"
    cur="$nxt"; tried="$tried,$nxt"; R_ROLE[$i]="$cur"
    sts_account "$name"
  done
  if [ "$STS_RC" -ne 0 ]; then
    R_STATUS[$i]="role unavailable (tried $tried)"
    warn "  $name: $(printf '%s' "$STS_OUT" | head -n 1)"
    return 0
  fi
  SESSION_OK=1
  if [ "$STS_OUT" != "${P_ACCT[$i]}" ]; then R_STATUS[$i]="wrong account (got $STS_OUT)"; return 0; fi
  R_STATUS[$i]="ok"; s3_check "$i"
}

main() {
  load_config
  filter_only

  log "[1/$TOTAL_STEPS] AWS CLI v2"
  local ver
  ver="$(aws --version 2>&1 | head -n 1)" || true
  case "$ver" in
    aws-cli/2.*) log "  already present: ${ver%% *}" ;;
    *) error "  AWS CLI v2 is required, found: ${ver:-none}"; exit 1 ;;
  esac

  log "[2/$TOTAL_STEPS] ~/.aws permissions"
  local mode
  if [ ! -d "$AWS_DIR" ]; then mkdir -p "$AWS_DIR"; chmod "$DIR_MODE" "$AWS_DIR"; log "  created: $AWS_DIR ($DIR_MODE)"; fi
  mode="$(stat -c '%a' "$AWS_DIR")"
  if [ "$mode" = "$DIR_MODE" ]; then log "  already $DIR_MODE: $AWS_DIR"; else chmod "$DIR_MODE" "$AWS_DIR"; log "  created: $AWS_DIR mode $mode -> $DIR_MODE"; fi
  if [ ! -f "$AWS_CONFIG" ]; then : >"$AWS_CONFIG"; chmod "$FILE_MODE" "$AWS_CONFIG"; log "  created: $AWS_CONFIG ($FILE_MODE)"; fi
  mode="$(stat -c '%a' "$AWS_CONFIG")"
  if [ "$mode" = "$FILE_MODE" ]; then log "  already $FILE_MODE: $AWS_CONFIG"; else chmod "$FILE_MODE" "$AWS_CONFIG"; log "  created: $AWS_CONFIG mode $mode -> $FILE_MODE"; fi

  local i name missing=0
  for i in "${!P_NAME[@]}"; do
    name="${P_NAME[$i]}"
    if ! has_header "[profile $name]"; then P_KIND[$i]=missing; missing=$((missing + 1))
    elif block_is_managed "$name"; then P_KIND[$i]=managed
    else P_KIND[$i]=existing; fi
  done
  local sso_present=0
  has_header "[sso-session $SSO_SESSION]" && sso_present=1

  log "[3/$TOTAL_STEPS] backup of $AWS_CONFIG"
  if [ "$sso_present" -eq 1 ] && [ "$missing" -eq 0 ]; then
    log "  already ... nothing to add, no backup needed"
  else
    log "  backup is made once, right before the first edit"
  fi

  log "[4/$TOTAL_STEPS] [sso-session $SSO_SESSION]"
  if [ "$sso_present" -eq 1 ]; then
    local have_url
    have_url="$(block_value "[sso-session $SSO_SESSION]" sso_start_url)"
    if [ "$have_url" != "$SSO_START_URL" ]; then
      error "  [sso-session $SSO_SESSION] has sso_start_url '$have_url', table says '$SSO_START_URL' - not changing it, stopping"
      exit 1
    fi
    log "  already present: [sso-session $SSO_SESSION]"
  else
    append_text "[sso-session $SSO_SESSION]
sso_start_url = $SSO_START_URL
sso_region = $SSO_REGION
sso_registration_scopes = $SSO_SCOPES"
    has_header "[sso-session $SSO_SESSION]" || { error "  write failed: sso-session block missing"; exit 1; }
    log "  created: [sso-session $SSO_SESSION]"
  fi

  log "[5/$TOTAL_STEPS] profile blocks"
  local first_role
  for i in "${!P_NAME[@]}"; do
    name="${P_NAME[$i]}"
    case "${P_KIND[$i]}" in
      missing)
        first_role="${P_ROLES[$i]%%,*}"
        append_text "[profile $name]
$MANAGED_MARKER
sso_session = $SSO_SESSION
sso_account_id = ${P_ACCT[$i]}
sso_role_name = $first_role
region = $DEFAULT_REGION
output = $OUTPUT_FORMAT"
        has_header "[profile $name]" || { error "  write failed: $name missing after write"; exit 1; }
        P_KIND[$i]=managed
        log "  created: $name (${P_ACCT[$i]}, role $first_role)" ;;
      managed) log "  already present: $name (written by this script)" ;;
      existing) log "  already present: $name (not written by this script, left alone)" ;;
    esac
  done

  log "[6/$TOTAL_STEPS] login (one browser approval covers every profile of session $SSO_SESSION)"
  log "  it runs only if a profile's check below fails"

  log "[7/$TOTAL_STEPS] verify each profile"
  for i in "${!P_NAME[@]}"; do
    log "  ${P_NAME[$i]}"
    if [ "${P_KIND[$i]}" = "managed" ]; then verify_managed "$i"; else verify_existing "$i"; fi
  done

  log "[8/$TOTAL_STEPS] summary"
  local bad=0
  printf '%-18s %-14s %-20s %-34s %s\n' PROFILE ACCOUNT ROLE STATUS S3
  for i in "${!P_NAME[@]}"; do
    printf '%-18s %-14s %-20s %-34s %s\n' "${P_NAME[$i]}" "${P_ACCT[$i]}" "${R_ROLE[$i]}" "${R_STATUS[$i]}" "${R_S3[$i]}"
    [ "${R_STATUS[$i]}" = "ok" ] || bad=$((bad + 1))
  done
  if [ "$bad" -eq 0 ]; then
    log "all ${#P_NAME[@]} profile(s) ok"
  else
    warn "$bad profile(s) not ok. Next: for 'login needed' run the printed 'aws sso login --profile ...'; for 'role unavailable' ask the IAM Identity Center admin for a role on that account; for 'login failed' re-run this script and finish the browser approval."
    exit 1
  fi
}

main
