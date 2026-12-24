# shellcheck shell=bash
# Common configuration loading, environment helpers, sudo, tempfiles & cleanup.

[ -n "${SCRIPT_DIR:-}" ] || { echo "lib/common.sh must be sourced from cat-ctl.sh" >&2; return 1 2>/dev/null || exit 1; }

CONF="$SCRIPT_DIR/cat-ctl.conf"
DB_CONF="$SCRIPT_DIR/database.conf"
API_CONF="$SCRIPT_DIR/api.conf"

# Populated by load_conf (cat-ctl.conf)
CATALOG_REPO=""; TEST_URL_VAR=""; API_TEST_URL_VAR=""; ONLY_CRATE=""
PROGRESS_POLL_SECONDS=""; PROGRESS_HEARTBEAT_SECONDS=""; SERVICE_USER=""
MIGRATIONS_DIR=""; SYNC_CONFIG=""; SYNC_BINARY=""; DEB_PACKAGE=""; PACKAGE_NAME=""; DEB_DIR=""
SERVER_DEB_PACKAGE=""; SERVER_PACKAGE_NAME=""; SERVER_BINARY=""; SERVER_RUN_BINARY=""; SERVER_DEB_SCRIPTS=""; HOST_SCRIPT=""
SERVER_FILES=(); SERVER_DENY_NAMES=(); SERVER_DENY_TEXTS=(); SERVER_DENY_EXEMPTS=()
LOCAL_LOG_DIR=""; LOG_FILE_PREFIX=""; RUN_BINARY=""; RUN_CONFIG=""; RUN_PATH=""
NOVARC_HOME=""; NOVARC_AWS_DIR=""; AWS_DIR_MODE=""; AWS_FILE_MODE=""; SSO_SESSION=""; OWNER_AWS_CONFIG=""
DPKG_LOCK_WAIT_SECONDS=""; DPKG_LOCK_POLL_SECONDS=""; UNIT=""; TIMER=""; SYSTEM_LOG_DIR=""; HTTPS_URL=""; HTTPS_TIMEOUT_SECONDS=""; DROPIN_DIR=""; DROPIN_FILE=""; INTERVALS=""; LOG_LINES=""; AWS_UNSET=""
AUDIT_ACCEPTED=""; AUDIT_DENY=""; ROBOT_DENY_PROFILE=""

# Populated by load_conf (database.conf & api.conf)
DB_ROLE=""; DB_TEST_NAME=""; SERVICE_GROUP=""; CONF_DIR=""; CONF_DIR_MODE=""; SECRETS_FILE=""; ENV_FILE=""; ENV_KEY=""; FILE_MODE=""
API_ROLE=""; API_SECRETS_FILE=""; STATE_DIR=""; PUBLIC_KEY_STATE=""

# Shared runtime state
UNSET_ARGS=()
TMPFILES=()
CHILDREN=()
SUDO=()
PRIVATE_TMP=""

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
      SERVER_DENY_TEXT_EXEMPT) SERVER_DENY_EXEMPTS+=("$val") ;;
      CATALOG_REPO|TEST_URL_VAR|API_TEST_URL_VAR|ONLY_CRATE|PROGRESS_POLL_SECONDS|PROGRESS_HEARTBEAT_SECONDS|SERVICE_USER|MIGRATIONS_DIR|SYNC_CONFIG|SYNC_BINARY|DEB_PACKAGE|PACKAGE_NAME|DEB_DIR|DPKG_LOCK_WAIT_SECONDS|DPKG_LOCK_POLL_SECONDS|SERVER_DEB_PACKAGE|SERVER_PACKAGE_NAME|SERVER_BINARY|SERVER_RUN_BINARY|SERVER_DEB_SCRIPTS|HOST_SCRIPT|LOCAL_LOG_DIR|LOG_FILE_PREFIX|RUN_BINARY|RUN_CONFIG|RUN_PATH|NOVARC_HOME|NOVARC_AWS_DIR|AWS_DIR_MODE|AWS_FILE_MODE|SSO_SESSION|OWNER_AWS_CONFIG|UNIT|TIMER|SYSTEM_LOG_DIR|HTTPS_URL|HTTPS_TIMEOUT_SECONDS|DROPIN_DIR|DROPIN_FILE|INTERVALS|LOG_LINES|AWS_UNSET|AUDIT_ACCEPTED|AUDIT_DENY|ROBOT_DENY_PROFILE)
        printf -v "$key" '%s' "$val" ;;
    esac
  done <"$CONF"
  [ "${#SERVER_FILES[@]}" -gt 0 ] || { error "SERVER_DEB_FILE is missing from $(basename "$CONF")"; exit 1; }
  [ -f "$DB_CONF" ] || { error "missing $DB_CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in DB_ROLE|DB_TEST_NAME|SERVICE_GROUP|CONF_DIR|CONF_DIR_MODE|SECRETS_FILE|ENV_FILE|ENV_KEY|FILE_MODE) printf -v "$key" '%s' "$val" ;; esac
  done <"$DB_CONF"
  for k in DB_ROLE SERVICE_GROUP CONF_DIR CONF_DIR_MODE SECRETS_FILE ENV_FILE ENV_KEY FILE_MODE; do
    [ -n "${!k}" ] || { error "$k is missing from $(basename "$DB_CONF")"; exit 1; }
  done
  for k in CATALOG_REPO TEST_URL_VAR API_TEST_URL_VAR ONLY_CRATE PROGRESS_POLL_SECONDS PROGRESS_HEARTBEAT_SECONDS SERVICE_USER MIGRATIONS_DIR SYNC_CONFIG SYNC_BINARY DEB_PACKAGE PACKAGE_NAME DEB_DIR DPKG_LOCK_WAIT_SECONDS DPKG_LOCK_POLL_SECONDS SERVER_DEB_PACKAGE SERVER_PACKAGE_NAME SERVER_BINARY SERVER_RUN_BINARY SERVER_DEB_SCRIPTS HOST_SCRIPT LOCAL_LOG_DIR LOG_FILE_PREFIX RUN_BINARY RUN_CONFIG RUN_PATH NOVARC_HOME NOVARC_AWS_DIR AWS_DIR_MODE AWS_FILE_MODE SSO_SESSION OWNER_AWS_CONFIG UNIT TIMER SYSTEM_LOG_DIR HTTPS_URL HTTPS_TIMEOUT_SECONDS DROPIN_DIR DROPIN_FILE INTERVALS LOG_LINES AWS_UNSET AUDIT_ACCEPTED AUDIT_DENY ROBOT_DENY_PROFILE; do
    [ -n "${!k}" ] || { error "$k is missing from $(basename "$CONF")"; exit 1; }
  done
  [ -f "$API_CONF" ] && while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in API_ROLE|API_SECRETS_FILE|STATE_DIR|PUBLIC_KEY_STATE) printf -v "$key" '%s' "$val" ;; esac
  done <"$API_CONF"
  [[ "$LOG_LINES" =~ ^[0-9]+$ ]] || { error "LOG_LINES must be a whole number"; exit 1; }
  [ -z "$DB_TEST_NAME" ] || [[ "$DB_TEST_NAME" =~ ^[a-z_][a-z0-9_]*$ ]] || { error "DB_TEST_NAME must be a plain lowercase identifier"; exit 1; }
  STATE_DIR="${STATE_DIR/#\$HOME/$HOME}"
  CATALOG_REPO="${CATALOG_REPO/#\$HOME/$HOME}"; OWNER_AWS_CONFIG="${OWNER_AWS_CONFIG/#\$HOME/$HOME}"
  [[ "$AWS_DIR_MODE" =~ ^[0-7]{3,4}$ && "$AWS_FILE_MODE" =~ ^[0-7]{3,4}$ && "$NOVARC_AWS_DIR" =~ ^[.A-Za-z0-9_-]+$ && "$NOVARC_AWS_DIR" != . && "$NOVARC_AWS_DIR" != .. ]] || { error "AWS_DIR_MODE, AWS_FILE_MODE or NOVARC_AWS_DIR in $(basename "$CONF") are not valid"; exit 1; }
  local v; IFS=',' read -ra v <<<"$AWS_UNSET"
  for k in "${v[@]}"; do UNSET_ARGS+=(-u "$k"); done
  export PATH="$HOME/.cargo/bin:$PATH"
}

host_conf_value() { # key of catalog-host.conf -> its value; the packaged programs are named there only
  local val; val="$(sed -n "s/^$1=//p" "$SCRIPT_DIR/catalog-host.conf")"
  [ -n "$val" ] || { error "$1 is missing from catalog-host.conf"; return 1; }
  printf '%s' "$val"
}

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

service_user_exists() { getent passwd "$SERVICE_USER" >/dev/null 2>&1; }

as_service() { # runs a command as the service user
  if [ "$(id -u)" -eq 0 ]; then runuser -u "$SERVICE_USER" -- "$@"; else need_sudo && "${SUDO[@]}" -u "$SERVICE_USER" "$@"; fi
}