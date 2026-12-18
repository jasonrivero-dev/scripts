#!/usr/bin/env bash
# Builds, tests, starts and inspects catalog-sync on this machine, one idempotent subcommand at a time.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"

CONF="$SCRIPT_DIR/build.conf"
DB_CONF="$SCRIPT_DIR/database.conf"
CATALOG_REPO=""; TEST_URL_VAR=""; API_TEST_URL_VAR=""; ONLY_CRATE=""; PROGRESS_POLL_SECONDS=""; PROGRESS_HEARTBEAT_SECONDS=""; STAGE_SHOW=0; SERVICE_USER=""
API_CONF="$SCRIPT_DIR/api.conf"; API_ROLE=""; API_SECRETS_FILE=""; STAGE_API_URL=""
DB_TEST_NAME=""; SERVICE_GROUP=""; CONF_DIR=""; CONF_DIR_MODE=""; SECRETS_FILE=""; ENV_FILE=""; ENV_KEY=""; FILE_MODE=""
MIGRATIONS_DIR=""; SYNC_CONFIG=""; SYNC_BINARY=""; DEB_PACKAGE=""; PACKAGE_NAME=""; DEB_DIR=""; LOCAL_LOG_DIR=""; LOG_FILE_PREFIX=""
SERVER_DEB_PACKAGE=""; SERVER_PACKAGE_NAME=""; SERVER_BINARY=""; SERVER_RUN_BINARY=""; SERVER_DEB_SCRIPTS=""
SERVER_FILES=(); SERVER_DENY_NAMES=(); SERVER_DENY_TEXTS=()
RUN_BINARY=""; RUN_CONFIG=""; RUN_PATH=""; AUDIT_ACCEPTED=""; AUDIT_DENY=""; ROBOT_DENY_PROFILE=""; SET_BACKUP=""
NOVARC_HOME=""; NOVARC_AWS_DIR=""; AWS_DIR_MODE=""; AWS_FILE_MODE=""; SSO_SESSION=""; OWNER_AWS_CONFIG=""
UNIT=""; TIMER=""; SYSTEM_LOG_DIR=""; DROPIN_DIR=""; DROPIN_FILE=""; INTERVALS=""; LOG_LINES=""; AWS_UNSET=""
UNSET_ARGS=()
TMPFILES=(); CHILDREN=()
SUDO=()

usage() {
  cat <<USAGE
Usage: $(basename "$0") <command> [options]

  init                     install prerequisites, set up the database, check the novarc group and file access, apply the migrations, log in to AWS
  access                   check the novarc group, the owner's membership and the modes and ACLs of the novarc files
  migrate                  apply the pending migrations (sqlx migrate run) with the URL from the env file
  aws                      create $NOVARC_HOME/$NOVARC_AWS_DIR with the profiles, then the device-code login as $SERVICE_USER
  logout                   log $SERVICE_USER out of AWS: removes the cached SSO tokens and credentials of every profile (aws sso logout works on all of them); ./build.sh aws logs in again
  deny KEY [--profile P]   denied-bucket test: put profile P (default $ROBOT_DENY_PROFILE) on [robot_data.KEY] of the installed $RUN_CONFIG (backup first); run, then allow
  allow                    put the robot_data profiles of the repo's sync config back (the other lines stay)
  config                   add the aws_profile lines of the repo's sync config to the installed $RUN_CONFIG (laptop; backup first)
  install                  install both packages built by build --deb (sudo apt-get install; reinstalls a package when its binary differs)
  build [--deb]            cargo build --workspace --release; --deb also builds both packages (cargo deb) and checks the content of the server package
  format                   cargo fmt over the workspace (rewrites files; prints already formatted when nothing changes)
  test [--stage S] [--only T [--nocapture]]  format check, lint, unit and integration tests and the dependency audit (S = fmt, lint, unit, integration or audit, repeatable); one PASS/FAIL table; exit 1 if any row failed. A failed stage prints the failures block of cargo. --only T (with --stage integration) runs the one test target T of $ONLY_CRATE with the same database URLs and shows the full output; --nocapture adds -- --nocapture
                           audit: cargo audit --deny $AUDIT_DENY; accepted advisories are read from $AUDIT_ACCEPTED in the repository (one per line: RUSTSEC-ID | reason | review-by YYYY-MM-DD; # comments), listed in the output, and fail once the review date has passed
  status                   binary, database, migrations, systemd service and timer, AWS login per profile
  start [--interval V]     AWS login as $SERVICE_USER, then start the timer (never enables it; warns when the package left it disabled); V is ${INTERVALS//,/, } or default
  stop                     stop the service, then the timer (the timer is tried even when the service stop fails)
  restart [--interval V]   AWS login, reset-failed, restart the service (runs it again), then start the timer; exit 1 if the timer is not active afterwards
  trigger                  AWS login, then start the service once through systemd, print its result and only that run's journal lines; exit 1 if the unit failed
  run [--force] [--source KEY]
                           one-off sync as $SERVICE_USER (HOME=$NOVARC_HOME, the variables of $ENV_FILE, nothing else): $RUN_BINARY --config $RUN_CONFIG
  logs [--lines N] [--follow] [--files-only | --journal-only]
                           the log file of the latest day (${LOG_FILE_PREFIX}_YYYY-MM-DD.log) in each log directory, and the journal of the service
  deploy                   on hold
  -h, --help

Every command prints one line per step (already ..., created, failed) and can be run again. The database URL is read from
the ENV_FILE of database.conf ($ENV_FILE) and reaches child processes through their environment only; it is never printed.
AWS keys in the shell are ignored: ${AWS_UNSET//,/, } are unset for every aws, cargo and sqlx call.
Settings: $(basename "$CONF").
USAGE
}

cleanup() {
  local f p
  for f in ${TMPFILES[@]+"${TMPFILES[@]}"}; do rm -rf "$f"; done
  for p in ${CHILDREN[@]+"${CHILDREN[@]}"}; do kill "$p" 2>/dev/null; done
  return 0
}

load_conf() {
  local line key val k
  [ -f "$CONF" ] || { error "missing $CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in
      SERVER_DEB_FILE) SERVER_FILES+=("$val") ;;
      SERVER_DENY_NAME) SERVER_DENY_NAMES+=("$val") ;;
      SERVER_DENY_TEXT) SERVER_DENY_TEXTS+=("$val") ;;
      CATALOG_REPO|TEST_URL_VAR|API_TEST_URL_VAR|ONLY_CRATE|PROGRESS_POLL_SECONDS|PROGRESS_HEARTBEAT_SECONDS|SERVICE_USER|MIGRATIONS_DIR|SYNC_CONFIG|SYNC_BINARY|DEB_PACKAGE|PACKAGE_NAME|DEB_DIR|SERVER_DEB_PACKAGE|SERVER_PACKAGE_NAME|SERVER_BINARY|SERVER_RUN_BINARY|SERVER_DEB_SCRIPTS|LOCAL_LOG_DIR|LOG_FILE_PREFIX|RUN_BINARY|RUN_CONFIG|RUN_PATH|NOVARC_HOME|NOVARC_AWS_DIR|AWS_DIR_MODE|AWS_FILE_MODE|SSO_SESSION|OWNER_AWS_CONFIG|UNIT|TIMER|SYSTEM_LOG_DIR|DROPIN_DIR|DROPIN_FILE|INTERVALS|LOG_LINES|AWS_UNSET|AUDIT_ACCEPTED|AUDIT_DENY|ROBOT_DENY_PROFILE)
        printf -v "$key" '%s' "$val" ;;
    esac
  done <"$CONF"
  [ "${#SERVER_FILES[@]}" -gt 0 ] || { error "SERVER_DEB_FILE is missing from $(basename "$CONF")"; exit 1; }
  [ -f "$DB_CONF" ] || { error "missing $DB_CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in DB_TEST_NAME|SERVICE_GROUP|CONF_DIR|CONF_DIR_MODE|SECRETS_FILE|ENV_FILE|ENV_KEY|FILE_MODE) printf -v "$key" '%s' "$val" ;; esac
  done <"$DB_CONF"
  for k in SERVICE_GROUP CONF_DIR CONF_DIR_MODE SECRETS_FILE ENV_FILE ENV_KEY FILE_MODE; do
    [ -n "${!k}" ] || { error "$k is missing from $(basename "$DB_CONF")"; exit 1; }
  done
  for k in CATALOG_REPO TEST_URL_VAR API_TEST_URL_VAR ONLY_CRATE PROGRESS_POLL_SECONDS PROGRESS_HEARTBEAT_SECONDS SERVICE_USER MIGRATIONS_DIR SYNC_CONFIG SYNC_BINARY DEB_PACKAGE PACKAGE_NAME DEB_DIR SERVER_DEB_PACKAGE SERVER_PACKAGE_NAME SERVER_BINARY SERVER_RUN_BINARY SERVER_DEB_SCRIPTS LOCAL_LOG_DIR LOG_FILE_PREFIX RUN_BINARY RUN_CONFIG RUN_PATH NOVARC_HOME NOVARC_AWS_DIR AWS_DIR_MODE AWS_FILE_MODE SSO_SESSION OWNER_AWS_CONFIG UNIT TIMER SYSTEM_LOG_DIR DROPIN_DIR DROPIN_FILE INTERVALS LOG_LINES AWS_UNSET AUDIT_ACCEPTED AUDIT_DENY ROBOT_DENY_PROFILE; do
    [ -n "${!k}" ] || { error "$k is missing from $(basename "$CONF")"; exit 1; }
  done
  [ -f "$API_CONF" ] && while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in API_ROLE|API_SECRETS_FILE) printf -v "$key" '%s' "$val" ;; esac
  done <"$API_CONF"
  [[ "$LOG_LINES" =~ ^[0-9]+$ ]] || { error "LOG_LINES must be a whole number"; exit 1; }
  [ -z "$DB_TEST_NAME" ] || [[ "$DB_TEST_NAME" =~ ^[a-z_][a-z0-9_]*$ ]] || { error "DB_TEST_NAME must be a plain lowercase identifier"; exit 1; }
  CATALOG_REPO="${CATALOG_REPO/#\$HOME/$HOME}"; OWNER_AWS_CONFIG="${OWNER_AWS_CONFIG/#\$HOME/$HOME}"
  [[ "$AWS_DIR_MODE" =~ ^[0-7]{3,4}$ && "$AWS_FILE_MODE" =~ ^[0-7]{3,4}$ && "$NOVARC_AWS_DIR" =~ ^[.A-Za-z0-9_-]+$ && "$NOVARC_AWS_DIR" != . && "$NOVARC_AWS_DIR" != .. ]] || { error "AWS_DIR_MODE, AWS_FILE_MODE or NOVARC_AWS_DIR in $(basename "$CONF") are not valid"; exit 1; }
  local v; IFS=',' read -ra v <<<"$AWS_UNSET"
  for k in "${v[@]}"; do UNSET_ARGS+=(-u "$k"); done
  export PATH="$HOME/.cargo/bin:$PATH"
}

PRIVATE_TMP=""
private_tmp() { PRIVATE_TMP="$(umask 077; mktemp)" || return 1; TMPFILES+=("$PRIVATE_TMP"); }

clean_env() { env "${UNSET_ARGS[@]}" CARGO_TERM_COLOR=never "$@"; }
need_repo() { [ -d "$CATALOG_REPO/.git" ] || { error "catalog-server repository not found at $CATALOG_REPO"; return 1; }; }
need_sudo() { [ "$(id -u)" -eq 0 ] && return 0; command -v sudo >/dev/null 2>&1 || { error "sudo is needed and not installed"; return 1; }; SUDO=(sudo); }

env_get() { # file key -> value of the last KEY= line, optional quotes stripped; the file is read with sudo when needed
  local line val=""
  while IFS= read -r line || [ -n "$line" ]; do case "$line" in "$2="*) val="${line#*=}" ;; esac; done < <(prv_read "$1")
  val="${val#\"}"; val="${val%\"}"; val="${val#\'}"; val="${val%\'}"
  [ -n "$val" ] || return 1
  printf '%s' "$val"
}

db_url() { env_get "$ENV_FILE" "$ENV_KEY"; }

test_url() { # the URL with DB_TEST_NAME swapped in; fails when no test database is configured
  local url head query=""
  [ -n "$DB_TEST_NAME" ] || return 1
  url="$(db_url)" || return 1
  head="${url%%\?*}"
  [ "$head" = "$url" ] || query="?${url#*\?}"
  printf '%s/%s%s' "${head%/*}" "$DB_TEST_NAME" "$query"
}

api_test_url() { # the test URL with the login of the read-only role (setup-api-role.sh); fails when that role has no stored password
  local url pw
  [ -n "$API_ROLE" ] && [ -n "$API_SECRETS_FILE" ] && url="$(test_url)" || return 1
  pw="$(env_get "$API_SECRETS_FILE" CATALOG_API_PASSWORD)" || return 1
  printf '%s://%s:%s@%s' "${url%%://*}" "$API_ROLE" "$pw" "${url#*@}"
}

sync_profiles() { # distinct aws_profile values of the sync config
  local f="$CATALOG_REPO/$SYNC_CONFIG" line seen=" " p
  [ -f "$f" ] || return 1
  while IFS= read -r line; do
    case "$line" in
      aws_profile*=*) p="${line#*=}"; p="${p//[ \"\']/}"; case "$seen" in *" $p "*) ;; *) seen="$seen$p "; echo "$p" ;; esac ;;
    esac
  done <"$f"
}

service_user_exists() { getent passwd "$SERVICE_USER" >/dev/null 2>&1; }

as_service() { # runs a command as the service user
  if [ "$(id -u)" -eq 0 ]; then runuser -u "$SERVICE_USER" -- "$@"; else need_sudo && "${SUDO[@]}" -u "$SERVICE_USER" "$@"; fi
}

# AWS calls of the product run as the service user, with its own home and credentials; the shell's AWS keys are unset.
service_aws() { as_service env "${UNSET_ARGS[@]}" HOME="$NOVARC_HOME" aws "$@"; }

aws_logged_in() { service_aws sts get-caller-identity --profile "$1" --query Account --output text >/dev/null 2>&1; }

aws_login_all() { # device-code login as the service user for each profile whose token is missing or expired
  local p profiles rc=0
  service_user_exists || { error "aws: user $SERVICE_USER does not exist yet (the package creates it)"; return 1; }
  profiles="$(sync_profiles)" || { error "cannot read the AWS profiles from $CATALOG_REPO/$SYNC_CONFIG"; return 1; }
  for p in $profiles; do
    if aws_logged_in "$p"; then log "aws $p: already logged in as $SERVICE_USER"; continue; fi
    log "aws $p: $SERVICE_USER is not logged in; confirm the code shown below in your browser"
    service_aws sso login --use-device-code --no-browser --profile "$p" >&2
    if aws_logged_in "$p"; then log "aws $p: logged in as $SERVICE_USER"; else error "aws $p: login failed"; rc=1; fi
  done
  return $rc
}

trav_ok() { # mode owner group who(service|member): can the account traverse a directory with this mode and ownership
  local m="$1" ou="$2" og="$3" who="$4" u g o
  u="${m: -3:1}"; g="${m: -2:1}"; o="${m: -1:1}"
  (( o & 1 )) && return 0
  [ "$og" = "$SERVICE_GROUP" ] && (( g & 1 )) && return 0
  [ "$who" = service ] && [ "$ou" = "$SERVICE_USER" ] && (( u & 1 )) && return 0
  [ "$who" = member ] && [ "$ou" = "$(id -un)" ] && (( u & 1 )) && return 0
  return 1
}

owner_block() { # header -> the block of that header in the owner's AWS config, trailing blank lines removed
  awk -v h="$1" '/^\[/ { p = ($0 == h) } p { buf[++n] = $0 } END { while (n > 0 && buf[n] == "") n--; for (i = 1; i <= n; i++) print buf[i] }' "$OWNER_AWS_CONFIG"
}

desired_aws_config() { # prints the novarc config: the SSO session and one block per profile, copied from the owner's config
  local h b p first=1 profiles
  profiles="$(sync_profiles)" || return 1
  for h in "[sso-session $SSO_SESSION]" $(for p in $profiles; do printf '%s\n' "[profile $p]"; done | tr ' ' '#'); do
    h="${h//#/ }"
    b="$(owner_block "$h")"
    [ -n "$b" ] || { error "aws: $h is not in $OWNER_AWS_CONFIG (run novhub-local-stack/aws-profiles-setup.sh first)" >&2; return 1; }
    [ "$first" -eq 1 ] || printf '\n'
    first=0; printf '%s\n' "$b"
  done
}

step_aws_setup() { # creates only NOVARC_HOME/NOVARC_AWS_DIR and its config; nothing else in NOVARC_HOME is touched
  local dir="$NOVARC_HOME/$NOVARC_AWS_DIR" cfg st m own want have rc=0 me
  me="$(id -un)"
  service_user_exists || { warn "aws: user $SERVICE_USER does not exist yet (the package creates it): credentials setup and login are deferred"; return 0; }
  prv_test -d "$NOVARC_HOME" || { error "aws: $NOVARC_HOME does not exist; it is not created by this script"; return 1; }
  st="$(prv_stat "$NOVARC_HOME")"; m="${st%% *}"; own="${st#* }"
  if trav_ok "$m" "${own%%:*}" "${own##*:}" service; then log "aws: $SERVICE_USER can traverse $NOVARC_HOME ($st)"
  else error "aws: $SERVICE_USER cannot traverse $NOVARC_HOME ($st); not changed by this script"; rc=1; fi
  if trav_ok "$m" "${own%%:*}" "${own##*:}" member; then log "aws: $me can traverse $NOVARC_HOME through the group"
  else error "aws: $me cannot traverse $NOVARC_HOME ($st); not changed by this script"; rc=1; fi
  [ "$rc" -eq 0 ] || return 1
  want="$(desired_aws_config)" || return 1
  if prv_test -L "$dir"; then error "aws: refusing: $dir is a symbolic link"; return 1; fi
  if prv_test -d "$dir"; then log "aws: $dir: already exists"
  else
    prv install -d -o "$SERVICE_USER" -g "$SERVICE_GROUP" -m "$AWS_DIR_MODE" "$dir" || { error "aws: cannot create $dir"; return 1; }
    log "aws: $dir: created ($SERVICE_USER:$SERVICE_GROUP, mode $AWS_DIR_MODE)"
  fi
  cfg="$dir/config"
  have=""; prv_test -f "$cfg" && have="$(prv_read "$cfg")"
  if [ "$have" = "$want" ]; then log "aws: $cfg: already has the profiles"
  else
    private_tmp || return 1
    printf '%s\n' "$want" >"$PRIVATE_TMP"
    [ -z "$have" ] || prv install -o "$SERVICE_USER" -g "$SERVICE_GROUP" -m "$AWS_FILE_MODE" "$cfg" "$cfg.bak-$(date -u +%Y%m%d%H%M%S)"
    prv install -o "$SERVICE_USER" -g "$SERVICE_GROUP" -m "$AWS_FILE_MODE" "$PRIVATE_TMP" "$cfg" || { error "aws: cannot write $cfg"; return 1; }
    log "aws: $cfg: created ($(printf '%s\n' "$want" | grep -c '^\[') blocks copied from $OWNER_AWS_CONFIG)"
  fi
  access_item "aws directory" "$dir" "$AWS_DIR_MODE" "$SERVICE_USER" || rc=1
  access_item "aws config" "$cfg" "$AWS_FILE_MODE" "$SERVICE_USER" || rc=1
  return $rc
}

config_backup_name() { # a backup name that no earlier backup of the same second has
  local base="$RUN_CONFIG.bak-$(date -u +%Y%m%d%H%M%S)" b n=0
  b="$base"; while prv_test -e "$b"; do n=$((n + 1)); b="$base-$n"; done
  printf '%s' "$b"
}

step_robot_tables() { # appends the repo config's [robot_data.<key>] tables that the installed config lacks
  local repo="$CATALOG_REPO/$SYNC_CONFIG" awk_file="$SCRIPT_DIR/sync-profiles.awk" repo_ids have missing="" id wantlines="" blocks backup n=0
  repo_ids="$(awk -v mode=map -f "$awk_file" "$repo" | sed -n 's/^\(robot_data:[^=]*\)=.*/\1/p')"
  [ -n "$repo_ids" ] || { log "robot_data: the repository config has no robot_data table"; return 0; }
  have="$(prv_read "$RUN_CONFIG" | awk -v mode=plan -v want="" -f "$awk_file" | sed -n 's/^seen //p')"
  while IFS= read -r id; do
    grep -qxF "$id" <<<"$have" || { missing="$missing $id"; wantlines="${wantlines}${id}=x"$'\n'; n=$((n + 1)); }
  done <<<"$repo_ids"
  if [ "$n" -eq 0 ]; then log "robot_data: $RUN_CONFIG already has the robot_data tables"; return 0; fi
  blocks="$(awk -v mode=tables -v want="$wantlines" -f "$awk_file" "$repo")"
  private_tmp || return 1
  { prv_read "$RUN_CONFIG"; printf '\n%s\n' "$blocks"; } >"$PRIVATE_TMP"
  backup="$(config_backup_name)"
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$RUN_CONFIG" "$backup" || { error "robot_data: cannot back up $RUN_CONFIG"; return 1; }
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$PRIVATE_TMP" "$RUN_CONFIG" || { error "robot_data: cannot write $RUN_CONFIG"; return 1; }
  have="$(prv_read "$RUN_CONFIG" | awk -v mode=plan -v want="" -f "$awk_file" | sed -n 's/^seen //p')"
  for id in $missing; do grep -qxF "$id" <<<"$have" || { error "robot_data: $id still missing after the write"; return 1; }; done
  log "robot_data: $n table(s) added to $RUN_CONFIG (created; backup $backup):$(printf ' %s' ${missing//robot_data:/})"
}

step_sync_profiles() { # adds the repo config's aws_profile lines to the installed config; every other line stays as it is
  local repo="$CATALOG_REPO/$SYNC_CONFIG" awk_file="$SCRIPT_DIR/sync-profiles.awk" want plan add differs line backup
  [ -f "$repo" ] || { error "sync config: $repo not found"; return 1; }
  prv_test -f "$RUN_CONFIG" || { warn "sync config: $RUN_CONFIG is not installed yet (the package creates it): deferred"; return 0; }
  step_robot_tables || return 1
  want="$(awk -v mode=map -f "$awk_file" "$repo")"
  [ -n "$want" ] || { error "sync config: no aws_profile lines in $repo"; return 1; }
  plan="$(prv_read "$RUN_CONFIG" | awk -v mode=plan -v want="$want" -f "$awk_file")"
  differs="$(printf '%s\n' "$plan" | grep '^differs ')"
  while IFS= read -r line; do [ -n "$line" ] && warn "sync config: ${line#differs } (profile in the installed file, profile in the repo): left as it is"; done <<<"$differs"
  printf '%s\n' "$plan" | grep -q '^seen ' || { error "sync config: $RUN_CONFIG has no source, artifacts or robot_data table"; return 1; }
  add="$(printf '%s\n' "$plan" | grep -c '^add ')"
  if [ "$add" -eq 0 ]; then log "sync config: $RUN_CONFIG already has the aws_profile lines"; return 0; fi
  private_tmp || return 1
  prv_read "$RUN_CONFIG" | awk -v mode=apply -v want="$want" -f "$awk_file" >"$PRIVATE_TMP"
  backup="$(config_backup_name)"
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$RUN_CONFIG" "$backup" || { error "sync config: cannot back up $RUN_CONFIG"; return 1; }
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$PRIVATE_TMP" "$RUN_CONFIG" || { error "sync config: cannot write $RUN_CONFIG"; return 1; }
  plan="$(prv_read "$RUN_CONFIG" | awk -v mode=plan -v want="$want" -f "$awk_file" | grep -c '^add ')"
  [ "$plan" -eq 0 ] || { error "sync config: $plan aws_profile line(s) still missing after the write"; return 1; }
  log "sync config: $add aws_profile line(s) added to $RUN_CONFIG (created; backup $backup)"
}

set_profiles() { # want = lines "id=profile"; rewrites those aws_profile lines in the installed config, backup first, every other line stays
  local want="$1" awk_file="$SCRIPT_DIR/sync-profiles.awk" plan n backup
  plan="$(prv_read "$RUN_CONFIG" | awk -v mode=plan_set -v want="$want" -f "$awk_file")"
  n="$(printf '%s\n' "$plan" | grep -c '^set ')"
  [ "$n" -gt 0 ] || return 3
  private_tmp || return 1
  prv_read "$RUN_CONFIG" | awk -v mode=apply_set -v want="$want" -f "$awk_file" >"$PRIVATE_TMP"
  backup="$(config_backup_name)"
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$RUN_CONFIG" "$backup" || { error "cannot back up $RUN_CONFIG"; return 1; }
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$PRIVATE_TMP" "$RUN_CONFIG" || { error "cannot write $RUN_CONFIG"; return 1; }
  [ "$(prv_read "$RUN_CONFIG" | awk -v mode=plan_set -v want="$want" -f "$awk_file" | grep -c '^set ')" -eq 0 ] || { error "$RUN_CONFIG still differs after the write"; return 1; }
  SET_BACKUP="$backup"
}

cmd_deny() { # puts a profile without robot data access on one robot_data bucket of the installed config
  local key="" prof="$ROBOT_DENY_PROFILE" rc have known own
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --profile) [ "$#" -ge 2 ] || { error "--profile needs a profile name"; return 2; }; prof="$2"; shift 2 ;;
      -*) error "unknown option: $1"; return 2 ;;
      *) [ -z "$key" ] || { error "deny takes one bucket key"; return 2; }; key="$1"; shift ;;
    esac
  done
  [ -n "$key" ] || { error "deny needs a robot_data key (for example swr-test)"; return 2; }
  [[ "$key" =~ ^[A-Za-z0-9_-]+$ && "$prof" =~ ^[A-Za-z0-9_-]+$ ]] || { error "key and profile: letters, digits, _ and - only"; return 2; }
  need_repo || return 1
  prv_test -f "$RUN_CONFIG" || { error "deny: $RUN_CONFIG is not installed yet"; return 1; }
  prv_read "$RUN_CONFIG" | grep -qx "\[robot_data\.$key\][[:space:]]*" || { error "deny: $RUN_CONFIG has no [robot_data.$key] table"; return 1; }
  sync_profiles | grep -qx "$prof" || { error "deny: profile $prof is not one of the sync config's profiles"; return 1; }
  own="$(awk -v mode=map -f "$SCRIPT_DIR/sync-profiles.awk" "$CATALOG_REPO/$SYNC_CONFIG" | sed -n "s/^robot_data:$key=//p")"
  [ "$prof" != "$own" ] || { error "deny: $prof is the bucket's own profile"; return 1; }
  set_profiles "robot_data:$key=$prof"; rc=$?
  case "$rc" in
    0) warn "deny: robot_data:$key now uses profile $prof (created; backup $SET_BACKUP); run, then ./build.sh allow" ;;
    3) log "deny: robot_data:$key: already uses profile $prof" ;;
    *) return 1 ;;
  esac
}

cmd_allow() { # puts the repo's robot_data profiles back in the installed config
  local want rc
  [ "$#" -eq 0 ] || { error "allow takes no options"; return 2; }
  need_repo || return 1
  prv_test -f "$RUN_CONFIG" || { error "allow: $RUN_CONFIG is not installed yet"; return 1; }
  want="$(awk -v mode=map -f "$SCRIPT_DIR/sync-profiles.awk" "$CATALOG_REPO/$SYNC_CONFIG" | grep '^robot_data:')"
  [ -n "$want" ] || { error "allow: no robot_data profiles in $CATALOG_REPO/$SYNC_CONFIG"; return 1; }
  set_profiles "$want"; rc=$?
  case "$rc" in
    0) log "allow: robot_data profiles restored from the repository config (created; backup $SET_BACKUP)" ;;
    3) log "allow: robot_data profiles already as in the repository config" ;;
    *) return 1 ;;
  esac
}

cmd_config() { need_repo || return 1; step_sync_profiles; }

ensure_service_aws() { step_sync_profiles && step_aws_setup && { ! service_user_exists || aws_login_all; }; }

migrations_pending() { # prints the number of pending migrations
  local url out
  url="$(db_url)" || { error "$ENV_KEY is not set in $ENV_FILE: run setup-database.sh" >&2; return 1; }
  out="$(cd "$CATALOG_REPO" && DATABASE_URL="$url" clean_env sqlx migrate info --source "$MIGRATIONS_DIR" 2>&1)" \
    || { error "cannot read the migration state (is PostgreSQL running and the login valid?)" >&2; return 1; }
  printf '%s\n' "$out" | grep -c 'pending'
  return 0
}

step_migrations() {
  local pending total url
  pending="$(migrations_pending)" || return 1
  if [ "$pending" -eq 0 ]; then log "migrations: already applied"; return 0; fi
  url="$(db_url)"
  (cd "$CATALOG_REPO" && DATABASE_URL="$url" clean_env sqlx migrate run --source "$MIGRATIONS_DIR" >/dev/null 2>&1) \
    || { error "sqlx migrate run failed"; return 1; }
  pending="$(migrations_pending)" || return 1
  [ "$pending" -eq 0 ] && log "migrations: applied (created)" || { error "migrations: $pending still pending"; return 1; }
}

access_item() { # label path expected-mode [owner]; reports owner, group, mode and ACLs of a path
  local label="$1" path="$2" want="$3" owner="${4:-root}" st acl eff rc=0
  prv_test -e "$path" || { warn "access: $label $path: missing"; return 1; }
  st="$(prv_stat "$path")"
  if [ "$st" = "$want $owner:$SERVICE_GROUP" ]; then log "access: $label: already $owner:$SERVICE_GROUP mode $want"
  else warn "access: $label: is $st, expected $want $owner:$SERVICE_GROUP (not changed by this script)"; rc=1; fi
  command -v getfacl >/dev/null 2>&1 || { warn "access: getfacl missing (acl package; install-prerequisites.sh installs it)"; return 1; }
  acl="$(prv getfacl -p "$path" 2>/dev/null)" || { warn "access: cannot read the ACL of $path"; return 1; }
  if printf '%s\n' "$acl" | grep -qE '^(mask|default:|user:[^:]|group:[^:])'; then
    eff="$(printf '%s\n' "$acl" | grep -E '^group::' | head -1)"
    warn "access: $label: extended ACL present ($(printf '%s\n' "$acl" | grep -E '^(mask|default:|user:[^:]|group:[^:])' | tr '\n' ' '))"
    case "$eff" in *"#effective:"*) case "${eff##*#effective:}" in r*) ;; *) warn "access: $label: the ACL mask removes group read"; rc=1 ;; esac ;; esac
  else log "access: $label: no extended ACL"; fi
  return $rc
}

step_novarc_access() {
  local me members rc=0 session
  me="$(id -un)"
  if getent passwd "$SERVICE_USER" >/dev/null 2>&1; then log "access: user $SERVICE_USER: already exists"
  else log "access: user $SERVICE_USER: not yet (the package creates it)"; fi
  if getent group "$SERVICE_GROUP" >/dev/null 2>&1; then log "access: group $SERVICE_GROUP: already exists"
  else error "access: group $SERVICE_GROUP is missing (setup-database.sh creates it)"; return 1; fi
  if [ "$(id -u)" -ne 0 ]; then
    members="$(getent group "$SERVICE_GROUP" | cut -d: -f4)"
    case ",$members," in
      *",$me,"*) log "access: $me: already a member of $SERVICE_GROUP" ;;
      *) prv usermod -aG "$SERVICE_GROUP" "$me" || { error "access: cannot add $me to $SERVICE_GROUP"; return 1; }
         log "access: $me: added to $SERVICE_GROUP (created)" ;;
    esac
    session=" $(id -nG) "
    case "$session" in
      *" $SERVICE_GROUP "*) log "access: $me: $SERVICE_GROUP is active in this session" ;;
      *) warn "access: $me: member, new login needed for the group to apply in this session (files are read through sudo until then)" ;;
    esac
  fi
  access_item "directory" "$CONF_DIR" "$CONF_DIR_MODE" || rc=1
  access_item "secrets file" "$SECRETS_FILE" "$FILE_MODE" || rc=1
  access_item "env file" "$ENV_FILE" "$FILE_MODE" || rc=1
  return $rc
}

cmd_init() {
  need_repo || return 1
  "$SCRIPT_DIR/install-prerequisites.sh" || { error "install-prerequisites.sh failed"; return 1; }
  "$SCRIPT_DIR/setup-database.sh" || { error "setup-database.sh failed"; return 1; }
  step_novarc_access || { error "novarc access check failed"; return 1; }
  step_migrations || return 1
  ensure_service_aws || { error "novarc AWS setup failed"; return 1; }
  log "init: done"
}

cmd_access() { step_novarc_access; }
cmd_migrate() { need_repo || return 1; step_migrations; }
cmd_aws() { ensure_service_aws; }

cmd_logout() { # aws sso logout removes the cached tokens and credentials of every profile, not of one
  local p profiles any=0
  [ "$#" -eq 0 ] || { error "logout takes no options"; return 2; }
  need_repo || return 1
  service_user_exists || { log "logout: user $SERVICE_USER does not exist yet: nothing to log out"; return 0; }
  profiles="$(sync_profiles)" || { error "cannot read the AWS profiles from $CATALOG_REPO/$SYNC_CONFIG"; return 1; }
  for p in $profiles; do aws_logged_in "$p" && any=1; done
  if [ "$any" -eq 0 ]; then log "logout: $SERVICE_USER: already logged out of every profile"; return 0; fi
  service_aws sso logout || { error "logout: aws sso logout failed"; return 1; }
  for p in $profiles; do aws_logged_in "$p" && { error "logout: $p is still logged in"; return 1; }; done
  log "logout: $SERVICE_USER: logged out of every profile ($(printf '%s' "$profiles" | tr '\n' ' ')) (created); ./build.sh aws logs in again"
}

pkg_deb() { # newest built .deb of the package named $1
  ls -t "$CATALOG_REPO/$DEB_DIR/$1"_*.deb 2>/dev/null | head -1
}

install_package() { # $1 package, $2 built binary (relative to the repository), $3 installed binary; reinstalls when the binary differs
  local name="$1" deb want have built installed reinst=()
  deb="$(pkg_deb "$name")"
  [ -n "$deb" ] || { error "install: no $name package in $CATALOG_REPO/$DEB_DIR (run: $(basename "$0") build --deb)"; return 1; }
  want="$(dpkg-deb -f "$deb" Version 2>/dev/null)" || { error "install: cannot read $deb"; return 1; }
  have="$(dpkg-query -W -f='${Version}' "$name" 2>/dev/null)"
  if [ "$have" = "$want" ]; then
    built="$(sha256sum "$CATALOG_REPO/$2" 2>/dev/null | cut -d' ' -f1)"; installed="$(sha256sum "$3" 2>/dev/null | cut -d' ' -f1)"
    if [ -n "$built" ] && [ "$built" = "$installed" ]; then log "package: already installed ($name $have)"; return 0; fi
    reinst=(--reinstall)
  fi
  need_sudo || return 1
  "${SUDO[@]}" apt-get install -y ${reinst[@]+"${reinst[@]}"} "$deb" >/dev/null || { error "install: apt-get install failed for $deb"; return 1; }
  [ "$(dpkg-query -W -f='${Version}' "$name" 2>/dev/null)" = "$want" ] || { error "install: $name $want is not installed after the install"; return 1; }
  log "package: installed $name $want (created)"
}

cmd_install() { # installs the newest built package of each kind
  need_repo || return 1
  local failed=0
  install_package "$PACKAGE_NAME" "$SYNC_BINARY" "$RUN_BINARY" || failed=1
  install_package "$SERVER_PACKAGE_NAME" "$SERVER_BINARY" "$SERVER_RUN_BINARY" || failed=1
  return "$failed"
}

deb_files() { # "<octal mode> <path>" per entry of the package that is not a directory
  dpkg-deb -c "$1" 2>/dev/null | awk '$1 !~ /^d/ {
    m = substr($1, 2); o = ""
    if (m ~ /[sStT]/) { o = "special" } else {
      for (i = 0; i < 3; i++) { v = 0; t = substr(m, i * 3 + 1, 3)
        if (substr(t, 1, 1) == "r") v += 4; if (substr(t, 2, 1) == "w") v += 2; if (substr(t, 3, 1) == "x") v += 1
        o = o v } }
    p = $6; sub(/^\./, "", p); print o, p }' | sort
}

check_server_package() { # content of the built server package: files and modes, maintainer scripts, no key, token or database URL
  local deb="$1" want got s w t f rel bin ok=0
  want="$(printf '%s\n' "${SERVER_FILES[@]}" | tr '|' ' ' | sort)"
  got="$(deb_files "$deb")"
  if [ "$got" = "$want" ]; then log "package content: files and modes match ($(wc -l <<<"$want" | tr -d ' ') files)"
  else error "package content: files differ from SERVER_DEB_FILE (modes and paths); wanted:"$'\n'"$want"$'\n'"found:"$'\n'"$got"; ok=1; fi
  t="$(mktemp -d)"; TMPFILES+=("$t")
  mkdir -p "$t/x" "$t/c"
  dpkg-deb -x "$deb" "$t/x" 2>/dev/null && dpkg-deb -e "$deb" "$t/c" 2>/dev/null || { error "package content: cannot unpack $deb"; return 1; }
  for s in $SERVER_DEB_SCRIPTS; do
    if [ ! -s "$t/c/$s" ]; then error "package content: no maintainer script $s"; ok=1
    elif ! sh -n "$t/c/$s" 2>/dev/null; then error "package content: sh -n fails on $s"; ok=1
    else log "package content: $s present, sh -n passes"; fi
  done
  bin="${SERVER_FILES[0]#*|}"
  while IFS= read -r f; do
    for w in "${SERVER_DENY_NAMES[@]}"; do
      case "$(basename "$f")" in $w) error "package content: file name $(basename "$f") matches the denied pattern $w"; ok=1 ;; esac
    done
    rel="${f#"$t/x"}"
    [ "$rel" != "$bin" ] || continue
    for w in "${SERVER_DENY_TEXTS[@]}"; do
      ! grep -qIF -- "$w" "$f" || { error "package content: $(basename "$f") holds the denied text '$w'"; ok=1; }
    done
  done < <(find "$t/x" "$t/c" -type f)
  [ "$ok" -ne 0 ] || log "package content: no denied file name or text"
  return "$ok"
}

cmd_build() {
  local deb=0 before after bin
  while [ "$#" -gt 0 ]; do case "$1" in --deb) deb=1; shift ;; *) error "build: unknown option $1"; return 2 ;; esac; done
  need_repo || return 1
  bin="$CATALOG_REPO/$SYNC_BINARY"
  before="$(stat -c %Y "$bin" 2>/dev/null || echo none)"
  (cd "$CATALOG_REPO" && clean_env cargo build --workspace --release) || { error "build failed"; return 1; }
  after="$(stat -c %Y "$bin" 2>/dev/null || echo none)"
  [ -f "$bin" ] || { error "build finished but $bin is missing"; return 1; }
  if [ "$before" = "$after" ]; then log "binary: already up to date ($bin)"; else log "binary: built ($bin)"; fi
  [ "$deb" -eq 1 ] || return 0
  (cd "$CATALOG_REPO" && clean_env cargo deb -p "$DEB_PACKAGE") || { error "cargo deb failed for $DEB_PACKAGE"; return 1; }
  (cd "$CATALOG_REPO" && clean_env cargo deb -p "$SERVER_DEB_PACKAGE") || { error "cargo deb failed for $SERVER_DEB_PACKAGE"; return 1; }
  log "package: $(pkg_deb "$PACKAGE_NAME")"
  log "package: $(pkg_deb "$SERVER_PACKAGE_NAME")"
  check_server_package "$(pkg_deb "$SERVER_PACKAGE_NAME")"
}

sum_results() { # file -> "passed failed ignored" summed over every "test result" line
  awk '/^test result:/ { for (i = 1; i <= NF; i++) { if ($(i+1) ~ /^passed/) p += $i; if ($(i+1) ~ /^failed/) f += $i; if ($(i+1) ~ /^ignored/) g += $i } } END { printf "%d %d %d", p, f, g }' "$1"
}

accepted_ids() { # prints the advisory ids of the accepted file, one per line; a malformed or overdue entry is an error
  local file="$CATALOG_REPO/$AUDIT_ACCEPTED" line id reason by today rc=0 n=0
  [ -f "$file" ] || return 0
  today="$(date +%F)"
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    case "$line" in ""|"#"*) continue ;; esac
    IFS='|' read -r id reason by <<<"$line"
    id="$(echo "$id" | tr -d ' ')"; reason="$(echo "$reason" | sed 's/^ *//; s/ *$//')"; by="$(echo "$by" | sed 's/^ *//; s/ *$//')"
    by="${by#review-by }"
    if ! [[ "$id" =~ ^RUSTSEC-[0-9]{4}-[0-9]{4}$ ]] || [ -z "$reason" ] || ! [[ "$by" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
      error "$AUDIT_ACCEPTED line $n: expected 'RUSTSEC-YYYY-NNNN | reason | review-by YYYY-MM-DD'" >&2; rc=1; continue
    fi
    if [[ "$by" < "$today" ]]; then error "$AUDIT_ACCEPTED line $n: $id review date $by has passed" >&2; rc=1; continue; fi
    echo "$id"
  done <"$file"
  return "$rc"
}

audit_run() { # cargo audit with every accepted advisory passed as --ignore and printed
  local ids id args=()
  ids="$(accepted_ids)" || return 1
  for id in $ids; do args+=(--ignore "$id"); echo "accepted advisory: $id"; done
  clean_env cargo audit --deny "$AUDIT_DENY" "${args[@]}"
}

ROWS=(); STAGE_URL=""; FAILURE_LINES=60

progress_monitor() { # stage outfile doneflag: one line per test target start and end and a heartbeat while one runs; names and times only, never output text
  local stage="$1" out="$2" flag="$3" seen=0 total line cur="" t0=0 last now
  last="$(date +%s)"
  while :; do
    total="$(wc -l <"$out")"
    if [ "$total" -gt "$seen" ]; then
      while IFS= read -r line; do
        case "$line" in
          *"Running "*) cur="${line#*Running }"; cur="${cur%% (*}"; cur="${cur#unittests }"; cur="${cur##*/}"; cur="${cur%.rs}"; t0="$(date +%s)"
                        log "$stage: $cur ... started" ;;
          "test result: "*) now="$(date +%s)"; [ -z "$cur" ] || log "$stage: $cur ... $([[ "$line" == "test result: ok."* ]] && echo ok || echo FAILED) ($((now - t0)) s)"; cur="" ;;
        esac
      done < <(tail -n +"$((seen + 1))" "$out" | head -n "$((total - seen))")
      seen="$total"; last="$(date +%s)"
    fi
    now="$(date +%s)"
    if [ -n "$cur" ] && [ $((now - last)) -ge "$PROGRESS_HEARTBEAT_SECONDS" ]; then log "$stage: $cur ... still running ($((now - t0)) s)"; last="$now"; fi
    [ -e "$flag" ] && [ "$(wc -l <"$out")" -le "$seen" ] && return 0
    sleep "$PROGRESS_POLL_SECONDS"
  done
}
run_stage() { # name note command...; the database URL, when STAGE_URL is set, goes to the command through its environment only
  local name="$1" note="$2" out p f g status; shift 2
  out="$(mktemp)"; TMPFILES+=("$out")
  log "test: $name"
  local rc
  if [ "$STAGE_SHOW" -eq 1 ]; then
    (cd "$CATALOG_REPO" && { [ -z "$STAGE_URL" ] || export "$TEST_URL_VAR=$STAGE_URL"; } && { [ -z "$STAGE_API_URL" ] || export "$API_TEST_URL_VAR=$STAGE_API_URL"; } && "$@") 2>&1 | tee "$out"; rc=${PIPESTATUS[0]}
  else
    local flag mon
    flag="$(mktemp -u)"; TMPFILES+=("$flag")
    progress_monitor "$name" "$out" "$flag" & mon=$!
    (cd "$CATALOG_REPO" && { [ -z "$STAGE_URL" ] || export "$TEST_URL_VAR=$STAGE_URL"; } && { [ -z "$STAGE_API_URL" ] || export "$API_TEST_URL_VAR=$STAGE_API_URL"; } && "$@") >"$out" 2>&1; rc=$?
    touch "$flag"; wait "$mon"
  fi
  read -r p f g <<<"$(sum_results "$out")"
  if [ "$rc" -eq 0 ]; then status=PASS; else status=FAIL; fi
  ROWS+=("$status|$name|$p|$f|$g|$note")
  if [ "$rc" -ne 0 ] && [ "$STAGE_SHOW" -eq 0 ]; then
    awk '/^failures:$/ { f = 1 } f' "$out" | head -"$FAILURE_LINES" >&2
    grep -E '^test .* FAILED$|^error(\[|:)|^warning: unused|^  --> |^(ID|Crate|Title|Solution):|^accepted advisory|'"$AUDIT_ACCEPTED"' line [0-9]+:' "$out" | head -40 >&2
  fi
  return 0
}

cmd_format() {
  need_repo || return 1
  if (cd "$CATALOG_REPO" && clean_env cargo fmt --all -- --check) >/dev/null 2>&1; then log "format: already formatted"; return 0; fi
  (cd "$CATALOG_REPO" && clean_env cargo fmt --all) || { error "format: cargo fmt failed"; return 1; }
  log "format: formatted"
}

cmd_test() {
  local only="" nocapture=0 url="" api_url="" note="postgres tests skipped: no test database URL" row fails=0 s n p f g c stages=" "
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --stage) [ "$#" -ge 2 ] && [[ "$2" =~ ^(fmt|lint|unit|integration|audit)$ ]] || { error "test: --stage needs fmt, lint, unit, integration or audit"; return 2; }
               stages="$stages$2 "; shift 2 ;;
      --only) [ "$#" -ge 2 ] && [[ "$2" =~ ^[A-Za-z0-9_-]+$ ]] || { error "test: --only needs a test target name (letters, digits, _ -)"; return 2; }
              only="$2"; shift 2 ;;
      --nocapture) nocapture=1; shift ;;
      *) error "test: unknown option $1"; return 2 ;;
    esac
  done
  [ -z "$only" ] || [ "$stages" = " integration " ] || { error "test: --only works with --stage integration and no other stage"; return 2; }
  [ "$nocapture" -eq 0 ] || [ -n "$only" ] || { error "test: --nocapture needs --only"; return 2; }
  [ "$stages" != " " ] || stages=" fmt lint unit integration audit "
  need_repo || return 1
  case "$stages" in *" integration "*) [ -z "$DB_TEST_NAME" ] || log "test: reading the database passwords from $CONF_DIR for the integration stage (sudo may ask for your password)" ;; esac
  if url="$(test_url)"; then
    note="postgres tests on (database $DB_TEST_NAME)"
    if api_url="$(api_test_url)"; then note="$note, read-only role $API_ROLE on"; else api_url=""; note="$note, read-only role test skipped (setup-api-role.sh)"; fi
  fi
  case "$stages" in *" fmt "*) run_stage fmt "-" clean_env cargo fmt --all -- --check ;; esac
  case "$stages" in *" lint "*) run_stage lint "-" clean_env cargo clippy --workspace --all-targets -- -D warnings ;; esac
  case "$stages" in *" unit "*) run_stage unit "-" clean_env cargo test --workspace --lib --bins ;; esac
  case "$stages" in *" integration "*) STAGE_URL="$url"; STAGE_API_URL="$api_url"
    if [ -n "$only" ]; then
      local -a extra=(); [ "$nocapture" -eq 0 ] || extra=(-- --nocapture)
      STAGE_SHOW=1; run_stage integration "$note, only $only" clean_env cargo test -p "$ONLY_CRATE" --test "$only" ${extra[@]+"${extra[@]}"}; STAGE_SHOW=0
    else run_stage integration "$note" clean_env cargo test --workspace --test '*'; fi
    STAGE_URL=""; STAGE_API_URL="" ;; esac
  case "$stages" in *" audit "*) run_stage audit "accepted advisories: $(accepted_ids 2>/dev/null | wc -l) ($AUDIT_ACCEPTED)" audit_run ;; esac
  printf '\n%-8s %-13s %7s %7s %8s  %s\n' RESULT STAGE PASSED FAILED IGNORED NOTE
  for row in "${ROWS[@]}"; do
    IFS='|' read -r s n p f g c <<<"$row"
    printf '%-8s %-13s %7s %7s %8s  %s\n' "$s" "$n" "$p" "$f" "$g" "$c"
    [ "$s" = PASS ] || fails=$((fails + 1))
  done
  [ "$fails" -eq 0 ] && { log "test: all stages passed"; return 0; }
  error "test: $fails stage(s) failed"; return 1
}

unit_installed() { systemctl list-unit-files "$1" 2>/dev/null | grep -q "^$1"; }

cmd_status() {
  need_repo || return 1
  local bin="$CATALOG_REPO/$SYNC_BINARY" pending p profiles state result
  if [ -x "$bin" ]; then log "binary: built ($bin)"; else warn "binary: not built (run build)"; fi
  if db_url >/dev/null; then
    if pending="$(migrations_pending)"; then
      [ "$pending" -eq 0 ] && log "database: reachable, migrations applied" || warn "database: reachable, $pending migration(s) pending (run init)"
    fi
  else warn "database: $ENV_KEY not set in $ENV_FILE (run init)"; fi
  if unit_installed "$UNIT"; then
    state="$(systemctl show "$UNIT" -p ActiveState --value 2>/dev/null)"; result="$(systemctl show "$UNIT" -p Result --value 2>/dev/null)"
    if [ "$state" = failed ] || { [ -n "$result" ] && [ "$result" != success ]; }; then
      warn "service: last run FAILED (state $state, result $result); see: $(basename "$0") logs"
    else log "service: $state (last result ${result:-none})"; fi
  else warn "service: not installed"; fi
  if unit_installed "$TIMER"; then
    local tenabled tactive last mono
    tenabled="$(systemctl is-enabled "$TIMER" 2>/dev/null)"; tactive="$(systemctl is-active "$TIMER" 2>/dev/null)"
    last="$(systemctl show "$TIMER" -p LastTriggerUSec --value 2>/dev/null)"
    mono="$(systemctl show "$TIMER" -p TimersMonotonic --value 2>/dev/null | grep -o 'OnUnitActiveUSec=[^ ;]*' | tail -1 | cut -d= -f2)"
    log "timer: ${tenabled:-unknown}, ${tactive:-unknown}; next: $(systemctl list-timers "$TIMER" --no-legend 2>/dev/null | awk '{print $1, $2, $3}'); last: ${last:-never}"
    [ "$tenabled" = enabled ] || warn "timer: $tenabled; the package enables it at install, reinstall the package to fix"
    if [ -f "$DROPIN_DIR/$DROPIN_FILE" ]; then log "timer: interval ${mono:-unknown} (development override active, $DROPIN_DIR/$DROPIN_FILE)"
    else log "timer: interval ${mono:-unknown} (packaged default)"; fi
  else warn "timer: not installed"; fi
  profiles="$(sync_profiles)" || { warn "aws: cannot read profiles from $SYNC_CONFIG"; return 0; }
  service_user_exists || { warn "aws: user $SERVICE_USER does not exist yet (the package creates it)"; return 0; }
  for p in $profiles; do if aws_logged_in "$p"; then log "aws $p: logged in as $SERVICE_USER"; else warn "aws $p: $SERVICE_USER is not logged in (init, start or run logs in)"; fi; done
  return 0
}

interval_ok() { local i; IFS=',' read -ra i <<<"$INTERVALS"; for x in "${i[@]}" default; do [ "$1" = "$x" ] && return 0; done; return 1; }

dropin_text() { printf '[Timer]\nOnUnitActiveSec=\nOnUnitActiveSec=%s\nRandomizedDelaySec=0\n' "$1"; }

apply_interval() { # value or default
  local file="$DROPIN_DIR/$DROPIN_FILE" want
  need_sudo || return 1
  if [ "$1" = default ]; then
    if [ -e "$file" ]; then
      "${SUDO[@]}" rm -f "$file" && "${SUDO[@]}" rmdir "$DROPIN_DIR" 2>/dev/null
      "${SUDO[@]}" systemctl daemon-reload && log "interval: back to the packaged default (created)"
    else log "interval: already the packaged default"; fi
    return 0
  fi
  want="$(dropin_text "$1")"
  if [ -f "$file" ] && [ "$(cat "$file")" = "$want" ]; then log "interval: already $1"; return 0; fi
  private_tmp || { error "cannot create a temporary file"; return 1; }
  printf '%s\n' "$want" >"$PRIVATE_TMP"
  "${SUDO[@]}" install -d -m 0755 -o root -g root "$DROPIN_DIR" && "${SUDO[@]}" install -m 0644 -o root -g root "$PRIVATE_TMP" "$file.new" && "${SUDO[@]}" mv -f "$file.new" "$file" || { error "cannot write $file"; return 1; }
  "${SUDO[@]}" systemctl daemon-reload && log "interval: $1 (created; cleared by a reboot)"
}

reload_if_needed() { # daemon-reload when systemd reports the unit files changed; verified afterwards
  local u need=0
  for u in "$UNIT" "$TIMER"; do unit_installed "$u" && [ "$(systemctl show "$u" -p NeedDaemonReload --value 2>/dev/null)" = yes ] && need=1; done
  if [ "$need" -eq 0 ]; then log "systemd: unit files already loaded"; return 0; fi
  "${SUDO[@]}" systemctl daemon-reload || { error "daemon-reload failed"; return 1; }
  for u in "$UNIT" "$TIMER"; do
    if unit_installed "$u" && [ "$(systemctl show "$u" -p NeedDaemonReload --value 2>/dev/null)" = yes ]; then error "systemd still reports $u needs a daemon-reload"; return 1; fi
  done
  log "systemd: daemon-reload (created)"
}

clear_failed() { # a failed state counts towards the start limit (5 starts in 10 s), so it is cleared before every start
  local state
  state="$(systemctl show "$UNIT" -p ActiveState --value 2>/dev/null)"
  "${SUDO[@]}" systemctl reset-failed "$UNIT" >/dev/null 2>&1 || { error "reset-failed of $UNIT failed"; return 1; }
  if [ "$state" = failed ]; then log "service: failed state cleared (created)"; else log "service: no failed state (already clear)"; fi
}

warn_not_enabled() {
  local e; e="$(systemctl is-enabled "$TIMER" 2>/dev/null)"
  [ "$e" = enabled ] || warn "timer: ${e:-not enabled}; the package enables it at install, reinstall the package to fix (this script does not enable it)"
}

parse_interval_args() { # sets interval and interval_given for start and restart
  interval=""; interval_given=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --interval) [ "$#" -ge 2 ] || { error "--interval needs a value"; return 2; }; interval="$2"; interval_given=1; shift 2 ;;
      *) error "unknown option $1"; return 2 ;;
    esac
  done
  [ "$interval_given" -eq 0 ] || interval_ok "$interval" || { error "--interval must be one of: ${INTERVALS//,/, }, default"; return 2; }
  return 0
}

cmd_start() {
  local interval interval_given rc
  parse_interval_args "$@"; rc=$?; [ "$rc" -eq 0 ] || return "$rc"
  need_repo || return 1
  if ! unit_installed "$TIMER"; then warn "not installed: $TIMER (nothing to start)"; return 0; fi
  ensure_service_aws || return 1
  need_sudo || return 1
  [ "$interval_given" -eq 0 ] || apply_interval "$interval" || return 1
  reload_if_needed || return 1
  warn_not_enabled
  if systemctl is-active --quiet "$TIMER"; then log "timer: already running"; return 0; fi
  clear_failed || return 1
  "${SUDO[@]}" systemctl start "$TIMER" >/dev/null 2>&1 || { error "could not start $TIMER"; return 1; }
  systemctl is-active --quiet "$TIMER" && log "timer: started (created)" || { error "timer did not become active"; return 1; }
}

cmd_stop() {
  local rc=0
  if ! unit_installed "$TIMER" && ! unit_installed "$UNIT"; then warn "not installed: $TIMER, $UNIT (nothing to stop)"; return 0; fi
  need_sudo || return 1
  if unit_installed "$UNIT"; then
    if systemctl is-active --quiet "$UNIT"; then
      if "${SUDO[@]}" systemctl stop "$UNIT"; then log "service: stopped (created)"; else error "could not stop $UNIT"; rc=1; fi
    else log "service: already stopped"; fi
  fi
  if unit_installed "$TIMER"; then
    if systemctl is-active --quiet "$TIMER"; then
      if "${SUDO[@]}" systemctl stop "$TIMER"; then log "timer: stopped (created)"; else error "could not stop $TIMER"; rc=1; fi
    else log "timer: already stopped"; fi
  fi
  return "$rc"
}

cmd_restart() {
  local interval interval_given rc=0
  parse_interval_args "$@"; rc=$?; [ "$rc" -eq 0 ] || return "$rc"
  need_repo || return 1
  if ! unit_installed "$TIMER" || ! unit_installed "$UNIT"; then warn "not installed: $UNIT, $TIMER (nothing to restart)"; return 0; fi
  ensure_service_aws || return 1
  need_sudo || return 1
  [ "$interval_given" -eq 0 ] || apply_interval "$interval" || return 1
  reload_if_needed || return 1
  warn_not_enabled
  clear_failed || return 1
  if "${SUDO[@]}" systemctl restart "$UNIT"; then log "service: restarted (created); its run finished"; else error "service: the restarted run failed; see: $(basename "$0") logs"; rc=1; fi
  "${SUDO[@]}" systemctl start "$TIMER" >/dev/null 2>&1 || { error "could not start $TIMER"; return 1; }
  if systemctl is-active --quiet "$TIMER"; then log "timer: active"; else error "timer is not active after the restart"; return 1; fi
  return "$rc"
}

cmd_trigger() {
  local rc=0 props id result code
  need_repo || return 1
  if ! unit_installed "$UNIT"; then warn "not installed: $UNIT (nothing to trigger)"; return 0; fi
  ensure_service_aws || return 1
  need_sudo || return 1
  reload_if_needed || return 1
  clear_failed || return 1
  log "trigger: starting $UNIT through systemd (blocks until the run ends)"
  "${SUDO[@]}" systemctl start "$UNIT" >/dev/null 2>&1 || rc=1
  props="$(systemctl show "$UNIT" -p InvocationID -p Result -p ExecMainStatus 2>/dev/null)"
  id="$(sed -n 's/^InvocationID=//p' <<<"$props")"; result="$(sed -n 's/^Result=//p' <<<"$props")"; code="$(sed -n 's/^ExecMainStatus=//p' <<<"$props")"
  if [ -n "$id" ]; then
    log "trigger: journal of invocation $id"
    journalctl "_SYSTEMD_INVOCATION_ID=$id" --no-pager 2>&1 || warn "trigger: journal not readable by this user"
  else warn "trigger: systemd reports no invocation id"; fi
  if [ "$rc" -eq 0 ] && [ "$result" = success ]; then log "trigger: service result success (exit ${code:-0})"; return 0; fi
  error "trigger: service FAILED (result ${result:-unknown}, exit ${code:-unknown}); see the journal lines above"
  return 1
}

# Runs as the service user: exports the NAME=value lines of the env file (as systemd's EnvironmentFile does), then execs the command.
LOAD_ENV='while IFS= read -r l || [ -n "$l" ]; do case "$l" in ""|"#"*) ;; [A-Za-z_]*=*) export "$l" ;; esac; done <"$1"; shift; exec "$@"'

cmd_run() {
  local -a args=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --force) args+=(--force); shift ;;
      --source)
        [ "$#" -ge 2 ] && [[ "$2" =~ ^[A-Za-z0-9._-]+$ ]] || { error "run: --source needs a source key (letters, digits, . _ -)"; return 2; }
        args+=(--source "$2"); shift 2 ;;
      *) error "run: unknown option $1 (only --force and --source KEY are passed through)"; return 2 ;;
    esac
  done
  if [ ! -x "$RUN_BINARY" ]; then warn "not installed: $RUN_BINARY (build.sh build --deb, then install the package)"; return 1; fi
  getent passwd "$SERVICE_USER" >/dev/null 2>&1 || { warn "not installed: user $SERVICE_USER (the package creates it)"; return 1; }
  prv_test -f "$RUN_CONFIG" || { warn "not installed: $RUN_CONFIG (the package creates it)"; return 1; }
  need_sudo || return 1
  env_get "$ENV_FILE" "$ENV_KEY" >/dev/null || { error "run: $ENV_KEY is not set in $ENV_FILE: run setup-database.sh"; return 1; }
  ensure_service_aws || return 1
  log "run: as $SERVICE_USER: $RUN_BINARY --config $RUN_CONFIG ${args[*]-}"
  as_service env -i HOME="$NOVARC_HOME" PATH="$RUN_PATH" bash -c "$LOAD_ENV" _ "$ENV_FILE" "$RUN_BINARY" --config "$RUN_CONFIG" ${args[@]+"${args[@]}"}
  local rc=$?
  if [ "$rc" -eq 0 ]; then log "run: finished (exit 0)"; else error "run: failed (exit $rc); see: $(basename "$0") logs"; fi
  return $rc
}

newest_logs() { # prints the file of the latest day (<prefix>_YYYY-MM-DD.log) of each log directory
  local d f
  for d in "$CATALOG_REPO/$LOCAL_LOG_DIR" "$SYSTEM_LOG_DIR"; do
    [ -d "$d" ] || continue
    f="$(ls "$d"/"$LOG_FILE_PREFIX"_[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].log 2>/dev/null | sort | tail -1)"; [ -n "$f" ] && echo "$f"
  done
}

cmd_logs() {
  local lines="$LOG_LINES" follow=0 files=1 journal=1 f
  local -a found=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --lines) [ "$#" -ge 2 ] && [[ "$2" =~ ^[0-9]+$ ]] || { error "--lines needs a whole number"; return 2; }; lines="$2"; shift 2 ;;
      --follow) follow=1; shift ;;
      --files-only) journal=0; shift ;;
      --journal-only) files=0; shift ;;
      *) error "logs: unknown option $1"; return 2 ;;
    esac
  done
  if [ "$files" -eq 1 ]; then
    while IFS= read -r f; do [ -n "$f" ] && found+=("$f"); done <<<"$(newest_logs)"
    [ "${#found[@]}" -gt 0 ] || warn "files: no ${LOG_FILE_PREFIX}_YYYY-MM-DD.log file in $CATALOG_REPO/$LOCAL_LOG_DIR or $SYSTEM_LOG_DIR"
  fi
  if [ "$journal" -eq 1 ] && ! unit_installed "$UNIT"; then warn "journal: not installed ($UNIT)"; journal=0; fi
  if [ "$follow" -eq 1 ]; then
    [ "$journal" -eq 1 ] && { journalctl -u "$UNIT" -n "$lines" -f --no-pager & CHILDREN+=("$!"); }
    [ "${#found[@]}" -gt 0 ] && { tail -n "$lines" -F "${found[@]}" & CHILDREN+=("$!"); }
    [ "${#CHILDREN[@]}" -gt 0 ] && wait
    return 0
  fi
  for f in ${found[@]+"${found[@]}"}; do log "== $f (last $lines lines)"; tail -n "$lines" "$f"; done
  if [ "$journal" -eq 1 ]; then log "== journal $UNIT (last $lines lines)"; journalctl -u "$UNIT" -n "$lines" --no-pager; fi
  return 0
}

main() {
  load_conf
  trap cleanup EXIT
  local cmd="${1:-}"; [ "$#" -gt 0 ] && shift
  case "$cmd" in
    init) cmd_init "$@" ;;
    access) cmd_access "$@" ;;
    migrate) cmd_migrate "$@" ;;
    aws) cmd_aws "$@" ;;
    logout) cmd_logout "$@" ;;
    deny) cmd_deny "$@" ;;
    allow) cmd_allow "$@" ;;
    install) cmd_install "$@" ;;
    config) cmd_config "$@" ;;
    build) cmd_build "$@" ;;
    format) cmd_format "$@" ;;
    test) cmd_test "$@" ;;
    status) cmd_status "$@" ;;
    start) cmd_start "$@" ;;
    stop) cmd_stop "$@" ;;
    restart) cmd_restart "$@" ;;
    trigger) cmd_trigger "$@" ;;
    logs) cmd_logs "$@" ;;
    run) cmd_run "$@" ;;
    deploy) log "deploy: on hold" ;;
    -h|--help|help) usage ;;
    '') usage; exit 2 ;;
    *) error "unknown command: $cmd"; usage; exit 2 ;;
  esac
}

main "$@"
