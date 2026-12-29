#!/usr/bin/env bash
# Signs the test token (RS256) with the key of api-keys.sh and keeps it in a private file; idempotent.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/api-lib.sh"

CHECK_ONLY=0; NEW=0; TTL=""; NAME=""

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--name NAME] [--ttl SECONDS] [--new | --check]
       $(basename "$0") -h | --help

Writes the test token to TOKEN_FILE in the state directory (mode STATE_FILE_MODE). Claims: iss=TOKEN_ISSUER, aud=TOKEN_AUDIENCE,
sub=TOKEN_SUBJECT, iat and exp, all from $(basename "$API_CONF"); algorithm RS256, the only one the server accepts. The token is never
printed and never a command-line argument; api-client.sh reads it from the file.

An existing token is kept ("already valid") when its signature verifies against the current key, its issuer and audience are the
configured ones and it has TOKEN_MIN_REMAINING_SECONDS left; otherwise a new one is written ("created").

  --name NAME     keep the token in NAME-token.jwt of the state directory instead of TOKEN_FILE (letters, digits and dashes)
  --ttl SECONDS   lifetime of a new token (default TOKEN_TTL_SECONDS)
  --new           write a new token even when the current one is valid
  --check         change nothing; report whether the token is valid; exit 1 when it is not
USAGE
}

payload_claim() { # claim -> value, read from the payload of the token file (numbers and plain strings)
  local p
  p="$(cut -d. -f2 "$STATE_DIR/$TOKEN_FILE" | b64url_decode 2>/dev/null)" || return 1
  printf '%s' "$p" | grep -o "\"$1\":\(\"[^\"]*\"\|[0-9]*\)" | head -n1 | sed 's/^[^:]*://; s/"//g'
}

signature_ok() { # the token file verifies against the public key of the state directory
  local sig rc tok="$STATE_DIR/$TOKEN_FILE"
  sig="$(umask 077; mktemp)" || return 1
  cut -d. -f3 "$tok" | b64url_decode >"$sig" 2>/dev/null
  cut -d. -f1,2 "$tok" | tr -d '\n' | openssl dgst -sha256 -verify "$STATE_DIR/$PUBLIC_KEY_STATE" -signature "$sig" >/dev/null 2>&1; rc=$?
  rm -f "$sig"
  return $rc
}

token_state() { # prints why the token is not valid, or nothing when it is; "fresh" skips the remaining-time check
  local tok="$STATE_DIR/$TOKEN_FILE" exp now
  [ -f "$tok" ] || { echo "missing"; return; }
  private_file "$tok" "$STATE_FILE_MODE" || { echo "not mode $STATE_FILE_MODE or not yours"; return; }
  [ "$(tr -cd . <"$tok" | wc -c)" -eq 2 ] || { echo "not a token"; return; }
  signature_ok || { echo "signature does not match the current key"; return; }
  [ "$(payload_claim iss)" = "$TOKEN_ISSUER" ] && [ "$(payload_claim aud)" = "$TOKEN_AUDIENCE" ] || { echo "issuer or audience differs from the configuration"; return; }
  exp="$(payload_claim exp)"; now="$(date -u +%s)"
  [[ "$exp" =~ ^[0-9]+$ ]] || { echo "no expiry"; return; }
  [ "${1:-}" = fresh ] || [ $((exp - now)) -ge "$TOKEN_MIN_REMAINING_SECONDS" ] || { echo "expires in less than $TOKEN_MIN_REMAINING_SECONDS seconds"; return; }
}

sign_token() {
  local head payload now sig tmp
  now="$(date -u +%s)"
  head="$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)"
  payload="$(printf '{"iss":"%s","aud":"%s","sub":"%s","iat":%s,"exp":%s}' "$TOKEN_ISSUER" "$TOKEN_AUDIENCE" "$TOKEN_SUBJECT" "$now" "$((now + TTL))" | b64url)"
  sig="$(printf '%s.%s' "$head" "$payload" | openssl dgst -sha256 -sign "$STATE_DIR/$PRIVATE_KEY" 2>/dev/null | b64url)" && [ -n "$sig" ] || return 1
  private_tmp || return 1
  tmp="$PRIVATE_TMP"
  printf '%s.%s.%s\n' "$head" "$payload" "$sig" >"$tmp"
  install -m "$STATE_FILE_MODE" "$tmp" "$STATE_DIR/$TOKEN_FILE"
}

main() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) load_api_conf; usage; exit 0 ;;
      --check) CHECK_ONLY=1; shift ;;
      --new) NEW=1; shift ;;
      --ttl) [ "$#" -ge 2 ] && [[ "$2" =~ ^[1-9][0-9]*$ ]] || { error "--ttl needs a number of seconds"; exit 2; }; TTL="$2"; shift 2 ;;
      --name) [ "$#" -ge 2 ] && [[ "$2" =~ ^[a-z0-9-]+$ ]] || { error "--name needs lowercase letters, digits and dashes"; exit 2; }; NAME="$2"; shift 2 ;;
      *) error "unknown option: $1"; exit 2 ;;
    esac
  done
  [ "$CHECK_ONLY" -eq 1 ] && [ "$NEW" -eq 1 ] && { error "--check and --new cannot be combined"; exit 2; }
  load_api_conf
  [ -z "$NAME" ] || TOKEN_FILE="$NAME-token.jwt"
  [ -n "$TTL" ] || TTL="$TOKEN_TTL_SECONDS"
  command -v openssl >/dev/null 2>&1 || { error "openssl is not installed: run install-prerequisites.sh"; exit 1; }
  trap cleanup_tmp EXIT
  state_ready && private_file "$STATE_DIR/$PRIVATE_KEY" "$STATE_FILE_MODE" && [ -f "$STATE_DIR/$PUBLIC_KEY_STATE" ] || { error "no signing key pair: run api-keys.sh"; exit 1; }
  local why
  why="$(token_state)"
  if [ -z "$why" ] && [ "$NEW" -eq 0 ]; then log "token: already valid (expires $(date -u -d "@$(payload_claim exp)" +%FT%TZ), $STATE_DIR/$TOKEN_FILE)"; exit 0; fi
  if [ "$CHECK_ONLY" -eq 1 ]; then warn "token: not valid: ${why:-forced}"; exit 1; fi
  sign_token || { error "token: signing failed"; exit 1; }
  [ -z "$(token_state fresh)" ] || { error "token: the new token does not verify: $(token_state fresh)"; exit 1; }
  log "token: created ($STATE_DIR/$TOKEN_FILE, valid $TTL seconds, iss $TOKEN_ISSUER, aud $TOKEN_AUDIENCE)"
}

main "$@"
