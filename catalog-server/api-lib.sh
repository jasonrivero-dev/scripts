# Shared by the catalog read API scripts: loads database.conf and api.conf, and the small helpers they use.

DB_CONF="$SCRIPT_DIR/database.conf"
API_CONF="$SCRIPT_DIR/api.conf"
DB_ROLE=""; DB_NAME=""; DB_TEST_NAME=""; DB_HOST=""; DB_PORT=""; SERVICE_GROUP=""; CONF_DIR=""; SECRETS_FILE=""; FILE_MODE=""; PASSWORD_BYTES=""; SCRAM_ITERATIONS=""
STATE_DIR=""; PRIVATE_KEY=""; PUBLIC_KEY_STATE=""; TOKEN_FILE=""; STATE_DIR_MODE=""; STATE_FILE_MODE=""
KEY_BITS=""; TOKEN_TTL_SECONDS=""; TOKEN_MIN_REMAINING_SECONDS=""; TOKEN_ISSUER=""; TOKEN_AUDIENCE=""; TOKEN_SUBJECT=""
SERVER_CONF=""; SERVER_ENV=""; SERVER_ENV_KEY=""; PUBLIC_KEY_INSTALLED=""; PUBLIC_KEY_MODE=""; SERVER_CONF_MODE=""
API_BIND=""; LEEWAY_SECONDS=""; DB_MAX_CONNECTIONS=""; DB_CONNECT_TIMEOUT_SECS=""; LOG_LEVEL=""; SERVER_BINARY=""; API_INSTALL_BINARY=""; API_INSTALL_MODE=""
API_ROLE=""; API_SECRETS_FILE=""; API_GRANTS=""; CLIENT_TIMEOUT_SECONDS=""; SERVER_UNIT=""; E2E_SERVER_WAIT_SECONDS=""; E2E_SERVER_POLL_SECONDS=""
BUILD_CONF="$SCRIPT_DIR/cat-ctl.conf"
CATALOG_REPO=""; SERVICE_USER=""; NOVARC_HOME=""; RUN_PATH=""
TMPFILES=()

load_api_conf() {
  local line key val k
  [ -f "$DB_CONF" ] && [ -f "$API_CONF" ] || { error "missing $DB_CONF or $API_CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in DB_ROLE|DB_NAME|DB_TEST_NAME|DB_HOST|DB_PORT|SERVICE_GROUP|CONF_DIR|SECRETS_FILE|FILE_MODE|PASSWORD_BYTES|SCRAM_ITERATIONS) printf -v "$key" '%s' "$val" ;; esac
  done <"$DB_CONF"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in
      STATE_DIR|PRIVATE_KEY|PUBLIC_KEY_STATE|TOKEN_FILE|STATE_DIR_MODE|STATE_FILE_MODE|KEY_BITS|TOKEN_TTL_SECONDS|TOKEN_MIN_REMAINING_SECONDS|TOKEN_ISSUER|TOKEN_AUDIENCE|TOKEN_SUBJECT|SERVER_CONF|SERVER_ENV|SERVER_ENV_KEY|PUBLIC_KEY_INSTALLED|PUBLIC_KEY_MODE|SERVER_CONF_MODE|API_BIND|LEEWAY_SECONDS|DB_MAX_CONNECTIONS|DB_CONNECT_TIMEOUT_SECS|LOG_LEVEL|SERVER_BINARY|API_INSTALL_BINARY|API_INSTALL_MODE|API_ROLE|API_SECRETS_FILE|API_GRANTS|CLIENT_TIMEOUT_SECONDS|SERVER_UNIT|E2E_SERVER_WAIT_SECONDS|E2E_SERVER_POLL_SECONDS) printf -v "$key" '%s' "$val" ;;
      *) error "unknown key in $API_CONF: $key"; exit 1 ;;
    esac
  done <"$API_CONF"
  STATE_DIR="${STATE_DIR/#\$HOME/$HOME}"
  for k in DB_ROLE DB_NAME DB_HOST DB_PORT SERVICE_GROUP CONF_DIR FILE_MODE STATE_DIR PRIVATE_KEY PUBLIC_KEY_STATE TOKEN_FILE STATE_DIR_MODE STATE_FILE_MODE KEY_BITS \
           TOKEN_TTL_SECONDS TOKEN_MIN_REMAINING_SECONDS TOKEN_ISSUER TOKEN_AUDIENCE TOKEN_SUBJECT SERVER_CONF SERVER_ENV SERVER_ENV_KEY PUBLIC_KEY_INSTALLED \
           PUBLIC_KEY_MODE SERVER_CONF_MODE API_BIND LEEWAY_SECONDS DB_MAX_CONNECTIONS DB_CONNECT_TIMEOUT_SECS LOG_LEVEL SERVER_BINARY API_INSTALL_BINARY API_INSTALL_MODE API_ROLE API_SECRETS_FILE API_GRANTS CLIENT_TIMEOUT_SECONDS SERVER_UNIT E2E_SERVER_WAIT_SECONDS E2E_SERVER_POLL_SECONDS; do
    [ -n "${!k}" ] || { error "$k is missing from the configuration"; exit 1; }
  done
  [[ "$KEY_BITS" =~ ^[0-9]+$ && "$TOKEN_TTL_SECONDS" =~ ^[1-9][0-9]*$ && "$TOKEN_MIN_REMAINING_SECONDS" =~ ^[0-9]+$ && "$LEEWAY_SECONDS" =~ ^[0-9]+$ ]] || { error "KEY_BITS, TOKEN_TTL_SECONDS, TOKEN_MIN_REMAINING_SECONDS and LEEWAY_SECONDS must be numbers"; exit 1; }
  [[ "$TOKEN_ISSUER$TOKEN_AUDIENCE$TOKEN_SUBJECT" =~ ^[A-Za-z0-9._:/-]+$ ]] || { error "TOKEN_ISSUER, TOKEN_AUDIENCE and TOKEN_SUBJECT must use letters, digits and . _ : / - only"; exit 1; }
  [[ "$API_ROLE" =~ ^[a-z_][a-z0-9_]*$ && "$API_GRANTS" =~ ^[a-z_][a-z0-9_,]*$ ]] || { error "API_ROLE and API_GRANTS must be plain lowercase identifiers"; exit 1; }
  [[ "$API_BIND" =~ ^[A-Za-z0-9.:_-]+:[0-9]+$ && "$LOG_LEVEL" =~ ^[a-z]+$ ]] || { error "API_BIND must be host:port and LOG_LEVEL a plain word"; exit 1; }
  case "$API_SECRETS_FILE" in "$CONF_DIR"/*) ;; *) error "API_SECRETS_FILE must be in $CONF_DIR"; exit 1 ;; esac
}

private_tmp() { PRIVATE_TMP="$(umask 077; mktemp)" || return 1; TMPFILES+=("$PRIVATE_TMP"); }
cleanup_tmp() { local f; for f in ${TMPFILES[@]+"${TMPFILES[@]}"}; do rm -f "$f"; done; return 0; }

private_file() { # path expected-mode: true when the file is owned by the user with exactly that mode
  [ -f "$1" ] && [ ! -L "$1" ] && [ "$(stat -c '%a %u' "$1")" = "$2 $(id -u)" ]
}

state_ready() { # the state directory with mode STATE_DIR_MODE; created on demand when $1 is create
  if [ -d "$STATE_DIR" ] && [ ! -L "$STATE_DIR" ]; then
    [ "$(stat -c '%a %u' "$STATE_DIR")" = "$STATE_DIR_MODE $(id -u)" ] || { error "$STATE_DIR must be mode $STATE_DIR_MODE and yours"; return 1; }
    return 0
  fi
  [ "${1:-}" = create ] || return 1
  [ ! -e "$STATE_DIR" ] || { error "$STATE_DIR exists and is not a directory"; return 1; }
  (umask 077; mkdir -p "$STATE_DIR") && chmod "$STATE_DIR_MODE" "$STATE_DIR" || { error "cannot create $STATE_DIR"; return 1; }
}

public_from_private() { openssl pkey -in "$1" -pubout 2>/dev/null; }

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
b64url_decode() { # stdin: base64url text -> bytes
  local s pad
  s="$(tr '_-' '/+')"
  pad=$(( (4 - ${#s} % 4) % 4 ))
  case "$pad" in 1) s="$s=" ;; 2) s="$s==" ;; 3) s="$s===" ;; esac
  printf '%s' "$s" | openssl base64 -d -A
}

load_build_conf() {
  local line key val
  [ -f "$BUILD_CONF" ] || { error "missing $BUILD_CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in CATALOG_REPO|SERVICE_USER|NOVARC_HOME|RUN_PATH) printf -v "$key" '%s' "${val/#\$HOME/$HOME}" ;; esac
  done <"$BUILD_CONF"
  [ -n "$CATALOG_REPO" ] && [ -n "$SERVICE_USER" ] && [ -n "$NOVARC_HOME" ] && [ -n "$RUN_PATH" ] || { error "cat-ctl.conf is missing CATALOG_REPO, SERVICE_USER, NOVARC_HOME or RUN_PATH"; exit 1; }
}

binary_age() { # path -> "modified YYYY-MM-DD HH:MM (N days|hours|minutes ago)"
  local t now d
  t="$(stat -c %Y "$1")"; now="$(date +%s)"; d=$((now - t))
  if [ "$d" -ge 86400 ]; then d="$((d / 86400)) days"; elif [ "$d" -ge 3600 ]; then d="$((d / 3600)) hours"; else d="$((d / 60)) minutes"; fi
  printf 'modified %s (%s ago)' "$(date -d "@$t" '+%Y-%m-%d %H:%M')" "$d"
}

source_newer() { # built binary -> the first source file of the checkout changed after it was built; empty when none
  find "$CATALOG_REPO" \( -name target -o -name .git \) -prune -o \( -name '*.rs' -o -name Cargo.toml -o -name Cargo.lock \) -newer "$1" -print -quit 2>/dev/null
}

binary_sha() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }

as_service() {
  if [ "$(id -u)" -eq 0 ]; then runuser -u "$SERVICE_USER" -- "$@"; else sudo -u "$SERVICE_USER" "$@"; fi
}
