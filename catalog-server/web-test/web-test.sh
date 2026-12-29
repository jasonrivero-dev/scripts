#!/usr/bin/env bash
# Builds and runs the web test server and page for the catalog read API; settings come from web-test.conf, ../api.conf and ../cat-ctl.conf.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
CATALOG_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$CATALOG_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
SCRIPT_DIR="$CATALOG_DIR" source "$CATALOG_DIR/api-lib.sh"
WT_CONF="$SCRIPT_DIR/web-test.conf"
SERVER_DIR="$SCRIPT_DIR/server"
APP_DIR="$SCRIPT_DIR/app"
SERVER_MAIN="bin/server.dart"
BUILD_INDEX="build/web/index.html"
TOKEN_MODE=600
ENDPOINT_NAME=""; CHECK_ONLY=0; COMMAND=""
WEB_BIND=""; NOTES_FILE=""; WEB_ROOT=""; NOTE_MAX_CHARS=""; NOTE_BODY_MAX_BYTES=""; PROXY_BODY_MAX_BYTES=""; PROXY_SEARCH_BODY_MAX_BYTES=""; API_TIMEOUT_SECONDS=""
ENDPOINT_NAMES=""; DEFAULT_ENDPOINT=""
HTTPS_URL=""; HTTPS_TIMEOUT_SECONDS=""
PROBE_PATH="/bundle-versions"
PROBE_STATUS=401
declare -A ENDPOINT_URL ENDPOINT_TOKEN
MSG_NO_HOST="endpoint address has no host"
MSG_SCHEME="endpoint address must be https"
MSG_USER="endpoint address must not hold a user name or password"
MSG_PATH="endpoint address must have no path other than /"
MSG_QUERY="endpoint address must have no query or fragment"
FAILED=0

usage() {
  cat <<USAGE
Usage: $(basename "$0") build
       $(basename "$0") run [--endpoint NAME]
       $(basename "$0") --check [--endpoint NAME]
       $(basename "$0") -h | --help

  build    dart pub get (server) and flutter pub get (page) when a lock file is older than its pubspec, then flutter build web when a page
           source is newer than the build. Prints "already ..." for work that is done and "created" for work it did.
  run      checks the endpoint, then starts the web test server in the foreground; Ctrl-C stops it. The page is at http://WEB_BIND/.
  --check  prints the checks of run (without starting anything) and whether flutter build web can run on this machine; exit 1 on a failure.

  --endpoint NAME   endpoint from ENDPOINT_NAMES in web-test.conf (default DEFAULT_ENDPOINT). It is fixed for the whole run.

The token is never on a command line: the server gets the path of the token file and reads it on every request. The token file must be
yours with mode $TOKEN_MODE. The local endpoint needs the installed catalog (cat-ctl.sh status all) and a valid token from api-token.sh.
USAGE
}

load_wt_conf() {
  local line key val k
  [ -f "$WT_CONF" ] || { error "missing $WT_CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"; val="${val/#\$HOME/$HOME}"
    case "$key" in
      WEB_BIND|NOTES_FILE|WEB_ROOT|NOTE_MAX_CHARS|NOTE_BODY_MAX_BYTES|PROXY_BODY_MAX_BYTES|PROXY_SEARCH_BODY_MAX_BYTES|API_TIMEOUT_SECONDS|ENDPOINT_NAMES|DEFAULT_ENDPOINT) printf -v "$key" '%s' "$val" ;;
      ENDPOINT_*_URL) k="${key#ENDPOINT_}"; ENDPOINT_URL["${k%_URL}"]="$val" ;;
      ENDPOINT_*_TOKEN_FILE) k="${key#ENDPOINT_}"; ENDPOINT_TOKEN["${k%_TOKEN_FILE}"]="$val" ;;
      *) error "unknown key in $WT_CONF: $key"; exit 1 ;;
    esac
  done <"$WT_CONF"
  for k in WEB_BIND NOTES_FILE WEB_ROOT NOTE_MAX_CHARS NOTE_BODY_MAX_BYTES PROXY_BODY_MAX_BYTES PROXY_SEARCH_BODY_MAX_BYTES API_TIMEOUT_SECONDS ENDPOINT_NAMES DEFAULT_ENDPOINT; do
    [ -n "${!k}" ] || { error "$k is missing from $WT_CONF"; exit 1; }
  done
  case "$NOTES_FILE" in /*) ;; *) NOTES_FILE="$SCRIPT_DIR/$NOTES_FILE" ;; esac
  case "$WEB_ROOT" in /*) ;; *) WEB_ROOT="$SCRIPT_DIR/$WEB_ROOT" ;; esac
}

load_https_conf() { # the address of the installed catalog and its time limit
  local k
  for k in HTTPS_URL HTTPS_TIMEOUT_SECONDS; do
    printf -v "$k" '%s' "$(sed -n "s/^$k=//p" "$BUILD_CONF" 2>/dev/null)"
    [ -n "${!k}" ] || { error "$k is missing from $BUILD_CONF"; exit 1; }
  done
}

catalog_answers() { # without a token the catalog answers 401; that also proves the certificate and the HTTPS front
  [ "$(curl -s -o /dev/null -w '%{http_code}' --proto '=https' --max-time "$HTTPS_TIMEOUT_SECONDS" "${1%/}$PROBE_PATH" 2>/dev/null)" = "$PROBE_STATUS" ]
}

port_open() { (exec 3<>"/dev/tcp/${1%:*}/${1##*:}") 2>/dev/null; }

address_problem() { # address -> prints the first rule it breaks, in the order of the server's check; empty when acceptable
  local url="$1" rest scheme hostport host tail path
  case "$url" in *://*) ;; *) echo "$MSG_SCHEME"; return ;; esac
  scheme="${url%%://*}"; rest="${url#*://}"
  hostport="${rest%%[/?#]*}"; tail="${rest#"$hostport"}"
  host="${hostport##*@}"; host="${host%%:*}"
  [ -n "$host" ] || { echo "$MSG_NO_HOST"; return; }
  case "$scheme" in
    https) ;;
    *) echo "$MSG_SCHEME"; return ;;
  esac
  case "$hostport" in *@*) echo "$MSG_USER"; return ;; esac
  path="${tail%%[?#]*}"
  case "$path" in ''|/) ;; *) echo "$MSG_PATH"; return ;; esac
  case "$tail" in *[?#]*) echo "$MSG_QUERY"; return ;; esac
}

resolve_endpoint() {
  local name="$ENDPOINT_NAME"
  [ -n "$name" ] || name="$DEFAULT_ENDPOINT"
  case ",$ENDPOINT_NAMES," in *",$name,"*) ;; *) error "unknown endpoint: $name (choose from $ENDPOINT_NAMES)"; exit 2 ;; esac
  ENDPOINT_NAME="$name"
  EP_URL="${ENDPOINT_URL[$name]:-}"; EP_TOKEN="${ENDPOINT_TOKEN[$name]:-}"
  if [ "$name" = local ]; then
    [ -n "$EP_URL" ] || EP_URL="$HTTPS_URL"
    [ -n "$EP_TOKEN" ] || EP_TOKEN="$STATE_DIR/$TOKEN_FILE"
  fi
  [ -n "$EP_URL" ] || { error "endpoint $name: no address set in web-test.conf"; exit 1; }
  [ -n "$EP_TOKEN" ] || { error "endpoint $name: no token file set in web-test.conf"; exit 1; }
}

fail() { error "$1"; FAILED=1; }

checks() {
  local problem
  problem="$(address_problem "$EP_URL")"
  [ -z "$problem" ] && log "endpoint $ENDPOINT_NAME: address $EP_URL" || fail "endpoint $ENDPOINT_NAME: $problem"
  if [ ! -e "$EP_TOKEN" ]; then fail "token file is missing: $EP_TOKEN"
  elif ! private_file "$EP_TOKEN" "$TOKEN_MODE"; then fail "token file must have mode $TOKEN_MODE and be yours: $EP_TOKEN"
  else log "endpoint $ENDPOINT_NAME: token file $EP_TOKEN (mode $TOKEN_MODE)"; fi
  if [ "$ENDPOINT_NAME" = local ]; then
    "$CATALOG_DIR/api-token.sh" --check >/dev/null 2>&1 && log "local: the token is valid" || fail "local: the token is not valid: run api-token.sh"
    if [ -n "$problem" ]; then :
    elif catalog_answers "$EP_URL"; then log "local: the catalog answers at $EP_URL over trusted HTTPS"
    else fail "local: the catalog does not answer at $EP_URL over trusted HTTPS: run cat-ctl.sh status all"; fi
  fi
  if port_open "$WEB_BIND"; then fail "web port: something already listens on $WEB_BIND"; else log "web port: $WEB_BIND is free"; fi
  command -v dart >/dev/null 2>&1 || fail "dart: not found"
  [ -f "$WEB_ROOT/index.html" ] && log "page: built ($WEB_ROOT)" || fail "web root is missing: $WEB_ROOT: run $(basename "$0") build"
}

build_can_run() {
  command -v flutter >/dev/null 2>&1 || { fail "flutter build web: flutter is not installed"; return; }
  flutter --version >/dev/null 2>&1 || { fail "flutter build web: flutter does not run"; return; }
  if grep -q 'enable-web: false' <<<"$(flutter config --list 2>/dev/null)"; then fail "flutter build web: web support is off (flutter config --enable-web)"; return; fi
  log "flutter build web: can run here (a real build is the full proof)"
}

pub_get() { # dir tool: run "<tool> pub get" when the lock file is missing or older than the pubspec
  local dir="$1" tool="$2"
  if [ -f "$dir/pubspec.lock" ] && [ ! "$dir/pubspec.yaml" -nt "$dir/pubspec.lock" ]; then log "$tool pub get ($dir): already done"; return 0; fi
  (cd "$dir" && "$tool" pub get >/dev/null) || { error "$tool pub get failed in $dir"; return 1; }
  touch "$dir/pubspec.lock"
  log "$tool pub get ($dir): created"
}

build() {
  command -v dart >/dev/null 2>&1 && command -v flutter >/dev/null 2>&1 || { error "dart and flutter must be installed"; exit 1; }
  pub_get "$SERVER_DIR" dart || exit 1
  pub_get "$APP_DIR" flutter || exit 1
  if [ -f "$APP_DIR/$BUILD_INDEX" ] && [ -z "$(find "$APP_DIR/lib" "$APP_DIR/web" "$APP_DIR/pubspec.yaml" -newer "$APP_DIR/$BUILD_INDEX" -print -quit)" ]; then
    log "flutter build web: already built"; return 0
  fi
  (cd "$APP_DIR" && flutter build web >/dev/null) || { error "flutter build web failed: run it in $APP_DIR to see the output"; exit 1; }
  log "flutter build web: created ($APP_DIR/build/web)"
}

run() {
  resolve_endpoint
  checks
  [ "$FAILED" -eq 0 ] || exit 1
  log "run: endpoint $ENDPOINT_NAME ($EP_URL); open http://$WEB_BIND/ ; Ctrl-C stops it"
  cd "$SERVER_DIR" && exec dart run "$SERVER_MAIN" --bind "$WEB_BIND" --endpoint-name "$ENDPOINT_NAME" --api-url "$EP_URL" \
    --token-file "$EP_TOKEN" --notes-file "$NOTES_FILE" --web-root "$WEB_ROOT" --note-max-chars "$NOTE_MAX_CHARS" \
    --note-body-max-bytes "$NOTE_BODY_MAX_BYTES" --proxy-body-max-bytes "$PROXY_BODY_MAX_BYTES" --proxy-search-body-max-bytes "$PROXY_SEARCH_BODY_MAX_BYTES" \
    --api-timeout-seconds "$API_TIMEOUT_SECONDS"
}

main() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      build|run) [ -z "$COMMAND" ] || { error "only one command: $COMMAND or $1"; exit 2; }; COMMAND="$1"; shift ;;
      --check) CHECK_ONLY=1; shift ;;
      --endpoint) [ "$#" -ge 2 ] || { error "--endpoint needs a name"; exit 2; }; ENDPOINT_NAME="$2"; shift 2 ;;
      *) error "unknown option: $1 (see --help)"; exit 2 ;;
    esac
  done
  [ "$CHECK_ONLY" -eq 0 ] || [ -z "$COMMAND" ] || { error "--check is used alone, with --endpoint only"; exit 2; }
  [ -n "$COMMAND" ] || [ "$CHECK_ONLY" -eq 1 ] || { usage; exit 2; }
  load_api_conf
  load_https_conf
  load_wt_conf
  if [ "$CHECK_ONLY" -eq 1 ]; then
    resolve_endpoint
    checks
    build_can_run
    [ "$FAILED" -eq 0 ] && log "check: everything is in place" || exit 1
    exit 0
  fi
  case "$COMMAND" in build) build ;; run) run ;; esac
}

main "$@"
