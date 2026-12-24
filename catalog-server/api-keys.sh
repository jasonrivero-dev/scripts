#!/usr/bin/env bash
# Creates the RSA key pair the test tokens are signed with, in the owner's state directory; idempotent.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/api-lib.sh"

CHECK_ONLY=0; ROTATE=0

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--check | --rotate]
       $(basename "$0") -h | --help

Creates the signing key pair in the state directory from $(basename "$API_CONF"): the private key (mode STATE_FILE_MODE) signs the
test tokens of api-token.sh, the public key is what local-install.sh hands to the installer for the server. The private key never leaves the state
directory, is never printed and is never a command-line argument. Each step prints "already ..." or "created".

  1 state directory (STATE_DIR, mode STATE_DIR_MODE)
  2 private key (RSA, KEY_BITS bits) and its public key; the public key is rewritten when it does not match the private key

  --check    change nothing; report what exists; exit 1 when something is missing
  --rotate   replace the pair; tokens signed with the old key stop working, so run api-token.sh --new and local-install.sh afterwards
USAGE
}

make_public() { # derives the public key of the private key into the state directory
  local tmp
  private_tmp || { error "cannot create a temporary file"; return 1; }
  tmp="$PRIVATE_TMP"
  public_from_private "$STATE_DIR/$PRIVATE_KEY" >"$tmp" && [ -s "$tmp" ] || { error "cannot derive the public key from $STATE_DIR/$PRIVATE_KEY"; return 1; }
  install -m "$STATE_FILE_MODE" "$tmp" "$STATE_DIR/$PUBLIC_KEY_STATE" || { error "cannot write $STATE_DIR/$PUBLIC_KEY_STATE"; return 1; }
}

step_dir() {
  if state_ready; then log "[1/2] state directory: already exists ($STATE_DIR)"; return 0; fi
  [ "$CHECK_ONLY" -eq 0 ] || { warn "[1/2] state directory: missing ($STATE_DIR)"; return 1; }
  state_ready create || return 1
  log "[1/2] state directory: created ($STATE_DIR, mode $STATE_DIR_MODE)"
}

step_pair() {
  local priv="$STATE_DIR/$PRIVATE_KEY" pub="$STATE_DIR/$PUBLIC_KEY_STATE" tmp
  if [ "$ROTATE" -eq 0 ] && [ -f "$priv" ]; then
    private_file "$priv" "$STATE_FILE_MODE" || { error "[2/2] $priv must be mode $STATE_FILE_MODE and yours"; return 1; }
    public_from_private "$priv" >/dev/null || { error "[2/2] $priv is not a usable private key; run with --rotate"; return 1; }
    if private_file "$pub" "$STATE_FILE_MODE" && [ "$(public_from_private "$priv")" = "$(cat "$pub")" ]; then log "[2/2] key pair: already present ($priv)"; return 0; fi
    [ "$CHECK_ONLY" -eq 0 ] || { warn "[2/2] public key: missing or not the match of the private key ($pub)"; return 1; }
    make_public || return 1
    log "[2/2] public key: created from the existing private key ($pub)"; return 0
  fi
  [ "$CHECK_ONLY" -eq 0 ] || { warn "[2/2] key pair: missing ($priv)"; return 1; }
  private_tmp || { error "[2/2] cannot create a temporary file"; return 1; }
  tmp="$PRIVATE_TMP"
  openssl genpkey -algorithm RSA -pkeyopt "rsa_keygen_bits:$KEY_BITS" -out "$tmp" 2>/dev/null && [ -s "$tmp" ] || { error "[2/2] key generation failed"; return 1; }
  install -m "$STATE_FILE_MODE" "$tmp" "$priv" || { error "[2/2] cannot write $priv"; return 1; }
  make_public || return 1
  log "[2/2] key pair: created ($priv, $pub; $KEY_BITS-bit RSA)"
  [ "$ROTATE" -eq 0 ] || warn "key rotated: run api-token.sh --new and local-install.sh, then restart the server"
}

main() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) load_api_conf; usage; exit 0 ;;
      --check) CHECK_ONLY=1; shift ;;
      --rotate) ROTATE=1; shift ;;
      *) error "unknown option: $1"; exit 2 ;;
    esac
  done
  [ "$CHECK_ONLY" -eq 1 ] && [ "$ROTATE" -eq 1 ] && { error "--check and --rotate cannot be combined"; exit 2; }
  load_api_conf
  command -v openssl >/dev/null 2>&1 || { error "openssl is not installed: run install-prerequisites.sh"; exit 1; }
  trap cleanup_tmp EXIT
  local rc=0
  step_dir || rc=1
  [ "$rc" -eq 0 ] || [ "$CHECK_ONLY" -eq 1 ] && { step_pair || rc=1; }
  [ "$rc" -eq 0 ] && log "done: signing key pair ready" || error "not ready; see the lines above"
  exit "$rc"
}

main "$@"
