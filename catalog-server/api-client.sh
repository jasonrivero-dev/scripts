#!/usr/bin/env bash
# Calls the three routes of the catalog read API with the test token; the token is read from its file and never shown.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/api-lib.sh"

BUILD_CONF="$SCRIPT_DIR/cat-ctl.conf"
BUNDLE_PREFIX="novarc-bundle-"
URL=""; NO_TOKEN=0; RAW=0; QUERY=""; ROUTE=""; METHOD=""; BODY=""; CFG=""; OUT=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") batch PAIR... [options]
       $(basename "$0") list [--page N] [--per-page N] [--bundle NAME] [--released true|false] [--stage STAGE] [options]
       $(basename "$0") robots REF... [options]
       $(basename "$0") -h | --help

Calls the server started by api-run.sh and prints the HTTP status and the reply. Exit 0 for a 2xx reply, 1 for another status or no
answer, 2 for a wrong command or option.

  batch   POST /bundle-versions/batch. PAIR is BUNDLE:VERSION; a bundle without the $BUNDLE_PREFIX prefix gets it. The version is everything
          after the first colon.
  list    GET /bundle-versions with the paging and filter options above; %XX in a value is sent as it is.
  robots  POST /robots/batch. REF is ROBOT_ID, or BUCKET:ROBOT_ID. BUCKET is a full bucket name or the key of a [robot_data.<key>]
          section of the sync config (cat-ctl.conf), which is mapped to its full bucket name.

Options (any command):
  --url URL     server address (default http://$API_BIND)
  --raw         print the reply as received (without jq formatting)
  --no-token    send no Authorization header (the server must answer 401)

The token comes from TOKEN_FILE in the state directory (api-token.sh makes it). It reaches curl through a temporary configuration
file (mode 0600), never on a command line, in a log or on the screen. Values with a quote, a backslash or a control character are
refused here.
USAGE
}

cleanup() { rm -f "$CFG" "$OUT" "$BODY"; }

json_ok() { [[ "$1" != *[\"\\]* && "$1" != *[[:cntrl:]]* ]]; }

bucket_of_key() { # a [robot_data.<key>] key of the sync config -> its bucket name; the argument itself when it is no key
  local line key val repo="" cfg="" found
  [ -f "$BUILD_CONF" ] || { printf '%s' "$1"; return; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in CATALOG_REPO) repo="${val/#\$HOME/$HOME}" ;; SYNC_CONFIG) cfg="$val" ;; esac
  done <"$BUILD_CONF"
  [ -f "$repo/$cfg" ] || { printf '%s' "$1"; return; }
  found="$(awk -v k="$1" '
    /^\[/ { in_t = ($0 ~ "^\\[robot_data\\." k "\\][ \t]*$") }
    in_t && /^bucket[ \t]*=/ { v = $0; sub(/^[^=]*=[ \t]*/, "", v); sub(/[ \t]*#.*$/, "", v); gsub(/^"|"$/, "", v); print v; exit }
  ' "$repo/$cfg")"
  printf '%s' "${found:-$1}"
}

build_batch_body() { # PAIR... -> {"pairs":[...]}
  local p b v sep="" out=""
  for p in "$@"; do
    case "$p" in *:*) b="${p%%:*}"; v="${p#*:}" ;; *) error "batch: $p is not BUNDLE:VERSION"; return 2 ;; esac
    [ -n "$b" ] && [ -n "$v" ] || { error "batch: $p is not BUNDLE:VERSION"; return 2; }
    json_ok "$b$v" || { error "batch: $p holds a quote, a backslash or a control character"; return 2; }
    case "$b" in "$BUNDLE_PREFIX"*) ;; *) b="$BUNDLE_PREFIX$b" ;; esac
    out="$out$sep{\"bundle\":\"$b\",\"version\":\"$v\"}"; sep=","
  done
  printf '{"pairs":[%s]}' "$out"
}

build_robots_body() { # REF... -> {"robots":[...]}
  local r b id sep="" out=""
  for r in "$@"; do
    case "$r" in *:*) b="$(bucket_of_key "${r%%:*}")"; id="${r#*:}" ;; *) b=""; id="$r" ;; esac
    [ -n "$id" ] || { error "robots: $r has no robot id"; return 2; }
    json_ok "$b$id" || { error "robots: $r holds a quote, a backslash or a control character"; return 2; }
    if [ -n "$b" ]; then out="$out$sep{\"robot_id\":\"$id\",\"bucket\":\"$b\"}"; else out="$out$sep{\"robot_id\":\"$id\"}"; fi
    sep=","
  done
  printf '{"robots":[%s]}' "$out"
}

call() {
  local code
  CFG="$(umask 077; mktemp)" || { error "cannot create a temporary file"; return 1; }
  OUT="$(umask 077; mktemp)" || { error "cannot create a temporary file"; return 1; }
  { printf 'silent\nshow-error\nmax-time = %s\n' "$CLIENT_TIMEOUT_SECONDS"
    if [ "$NO_TOKEN" -eq 0 ]; then printf 'header = "Authorization: Bearer %s"\n' "$tok_value"; fi
    if [ -n "$METHOD" ] && [ "$METHOD" = POST ]; then printf 'header = "Content-Type: application/json"\ndata-binary = "@%s"\n' "$BODY"; fi
  } >"$CFG"
  code="$(curl -K "$CFG" -o "$OUT" -w '%{http_code}' "$URL$ROUTE$QUERY")" || { error "no answer from $URL: start the server with api-run.sh"; return 1; }
  log "HTTP $code $METHOD $ROUTE"
  if [ "$RAW" -eq 0 ] && command -v jq >/dev/null 2>&1 && jq . "$OUT" 2>/dev/null; then :; else cat "$OUT"; echo; fi
  [[ "$code" =~ ^2 ]]
}

main() {
  [ "$#" -gt 0 ] || { usage; exit 2; }
  case "$1" in -h|--help) load_api_conf; usage; exit 0 ;; esac
  load_api_conf
  local cmd="$1"; shift
  local -a items=()
  local page="" per="" bundle="" released="" stage=""
  URL="http://$API_BIND"
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      --url) [ "$#" -ge 2 ] || { error "--url needs an address"; exit 2; }; URL="$2"; shift 2 ;;
      --raw) RAW=1; shift ;;
      --no-token) NO_TOKEN=1; shift ;;
      --page|--per-page|--bundle|--released|--stage)
        [ "$cmd" = list ] && [ "$#" -ge 2 ] || { error "$1 needs a value and belongs to list"; exit 2; }
        json_ok "$2" && [[ "$2" =~ ^[A-Za-z0-9._+~:%-]*$ ]] || { error "$1: unsupported characters in the value"; exit 2; }
        case "$1" in --page) page="$2" ;; --per-page) per="$2" ;; --bundle) bundle="$2" ;; --released) released="$2" ;; --stage) stage="$2" ;; esac
        shift 2 ;;
      -*) error "unknown option: $1"; exit 2 ;;
      *) items+=("$1"); shift ;;
    esac
  done
  trap cleanup EXIT
  BODY="$(umask 077; mktemp)" || { error "cannot create a temporary file"; exit 1; }
  case "$cmd" in
    batch) [ "${#items[@]}" -gt 0 ] || { error "batch needs at least one BUNDLE:VERSION"; exit 2; }
           ROUTE=/bundle-versions/batch; METHOD=POST; build_batch_body "${items[@]}" >"$BODY" || exit 2 ;;
    robots) [ "${#items[@]}" -gt 0 ] || { error "robots needs at least one reference"; exit 2; }
            ROUTE=/robots/batch; METHOD=POST; build_robots_body "${items[@]}" >"$BODY" || exit 2 ;;
    list) [ "${#items[@]}" -eq 0 ] || { error "list takes no arguments, only options"; exit 2; }
          ROUTE=/bundle-versions; METHOD=GET
          local q=""
          [ -z "$page" ] || q="$q&page=$page"; [ -z "$per" ] || q="$q&per_page=$per"; [ -z "$bundle" ] || q="$q&bundle=$bundle"
          [ -z "$released" ] || q="$q&released=$released"; [ -z "$stage" ] || q="$q&stage=$stage"
          [ -z "$q" ] || QUERY="?${q#&}" ;;
    *) error "unknown command: $cmd"; usage >&2; exit 2 ;;
  esac
  tok_value=""
  if [ "$NO_TOKEN" -eq 0 ]; then
    [ -f "$STATE_DIR/$TOKEN_FILE" ] || { error "no token: run api-keys.sh and api-token.sh"; exit 1; }
    private_file "$STATE_DIR/$TOKEN_FILE" "$STATE_FILE_MODE" || { error "$STATE_DIR/$TOKEN_FILE must be mode $STATE_FILE_MODE and yours"; exit 1; }
    tok_value="$(tr -d '\n' <"$STATE_DIR/$TOKEN_FILE")"
  fi
  call
}

main "$@"
