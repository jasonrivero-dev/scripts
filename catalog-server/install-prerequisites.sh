#!/usr/bin/env bash
# Installs and verifies the catalog server prerequisites listed in prerequisites.conf; idempotent.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"

CONF="$SCRIPT_DIR/prerequisites.conf"
VERSION_RE='[0-9]+(\.[0-9]+)*'

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--check] [--only a,b]
       $(basename "$0") -h | --help

Installs what the catalog server needs, in the order of $(basename "$CONF") (names: $(grep -o '^REQ=[^|]*' "$CONF" 2>/dev/null | cut -d= -f2 | tr '\n' ' ')),
on a Debian or Ubuntu machine. Each step checks first: it prints "already ok" and changes nothing when the
tool is present at the minimum version, prints "created" after it installed the tool and verified the
version, and prints "FAILED" with the reason otherwise. Exits 1 if any step failed or is missing.

  --check        change nothing; report each requirement as ok or missing
  --only a,b     only the named requirements
  --scratch-home DIR
                 run as if DIR were the home directory: rustup, cargo, rustfmt, clippy and sqlx-cli are installed
                 for real into DIR (CARGO_HOME and RUSTUP_HOME point there, other cargo directories are
                 removed from PATH). System-wide requirements (apt, AWS CLI, service) are only checked and
                 reported "skipped" when missing. Remove it again with purge-catalog.sh --scratch-home DIR.

Every tool this script creates is recorded in the manifest (MANIFEST_FILE in $(basename "$CONF")); a tool that
was already present is never recorded. purge-catalog.sh removes only what the manifest lists.

apt steps call sudo. Rust is installed per user with rustup into ~/.cargo; sqlx-cli is compiled with cargo
(several minutes); the AWS CLI v2 is installed from the zip file named in the config. PostgreSQL comes from
the apt repository of the machine; a candidate older than the minimum is refused, not worked around.
To change the list, edit $(basename "$CONF"); nothing else needs to change.
USAGE
}

CHECK_ONLY=0; ONLY=""
BOOTSTRAP_APT=""; RUST_TOOLCHAIN=""; RUSTUP_URL=""; AWSCLI_URL_X86_64=""; AWSCLI_URL_AARCH64=""
MANIFEST_FILE=""; AWSCLI_INSTALL_DIR=""; AWSCLI_BIN_DIR=""
MANIFEST=""; SCRATCH=0; SCRATCH_DIR=""; SCRATCH_MARKER=".catalog-scratch-home"
R_NAME=(); R_MIN=(); R_CMD=(); R_METHOD=(); R_ARG=()
RESULT_NAME=(); RESULT_STATE=(); RESULT_NOTE=()
APT_UPDATED=0
SUDO=()

load_conf() {
  local line key val name min cmd method arg
  [ -f "$CONF" ] || { error "missing $CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in
      BOOTSTRAP_APT|RUST_TOOLCHAIN|RUSTUP_URL|AWSCLI_URL_X86_64|AWSCLI_URL_AARCH64|MANIFEST_FILE|AWSCLI_INSTALL_DIR|AWSCLI_BIN_DIR) printf -v "$key" '%s' "$val" ;;
      REQ)
        IFS='|' read -r name min cmd method arg <<<"$val"
        [ -n "$name" ] && [ -n "$cmd" ] && [ -n "$method" ] || { error "bad REQ line: $line"; exit 1; }
        case "$method" in apt|postgres|rustup|rustup-component|cargo|awscli|service) ;; *) error "unknown install method '$method' in: $line"; exit 1 ;; esac
        R_NAME+=("$name"); R_MIN+=("$min"); R_CMD+=("$cmd"); R_METHOD+=("$method"); R_ARG+=("$arg") ;;
      *) error "unknown key in $CONF: $key"; exit 1 ;;
    esac
  done <"$CONF"
  local k
  for k in BOOTSTRAP_APT RUST_TOOLCHAIN RUSTUP_URL AWSCLI_URL_X86_64 AWSCLI_URL_AARCH64 MANIFEST_FILE AWSCLI_INSTALL_DIR AWSCLI_BIN_DIR; do
    [ -n "${!k}" ] || { error "$CONF is missing $k"; exit 1; }
  done
  [ "${#R_NAME[@]}" -gt 0 ] || { error "$CONF has no REQ line"; exit 1; }
}

version_ge() { # have min
  [ -z "$2" ] && return 0
  [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" = "$2" ]
}

# Sets HAVE to the first version found in the output of the check command; returns the command's exit code.
probe() { # command
  local out rc
  out="$(bash -c "$1" 2>&1)"; rc=$?
  HAVE=""
  [ "$rc" -eq 0 ] && HAVE="$(printf '%s' "$out" | grep -oE "$VERSION_RE" | head -n1 || true)"
  return "$rc"
}

satisfied() { # index -> 0 when the check command works and the version is at least the minimum
  local i="$1"
  probe "${R_CMD[$i]}" || return 1
  [ -z "${R_MIN[$i]}" ] && return 0
  [ -n "$HAVE" ] && version_ge "$HAVE" "${R_MIN[$i]}"
}

need_sudo() {
  [ "$(id -u)" -eq 0 ] && return 0
  command -v sudo >/dev/null 2>&1 || { error "sudo is needed and not installed"; return 1; }
  SUDO=(sudo)
}

manifest_add() { # kind value; one row per tool this installer created, never rewritten
  local dir; dir="$(dirname "$MANIFEST")"
  (umask 077; mkdir -p "$dir") && chmod 700 "$dir" || { error "cannot create $dir; $1 $2 would not be recorded"; return 1; }
  if ! grep -qxF "$1"$'\t'"$2" "$MANIFEST" 2>/dev/null; then
    (umask 077; printf '%s\t%s\n' "$1" "$2" >>"$MANIFEST") && chmod 600 "$MANIFEST" || { error "cannot record $1 $2 in $MANIFEST"; return 1; }
  fi
}

apt_installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q "install ok installed"; }

apt_install() { # comma list
  local -a pkgs fresh=()
  local p
  IFS=',' read -ra pkgs <<<"$1"
  for p in "${pkgs[@]}"; do apt_installed "$p" || fresh+=("$p"); done
  need_sudo || return 1
  if [ "$APT_UPDATED" -eq 0 ]; then
    "${SUDO[@]}" apt-get update >/dev/null || { error "apt-get update failed"; return 1; }
    APT_UPDATED=1
  fi
  "${SUDO[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${pkgs[@]}" >/dev/null \
    || { error "apt-get install failed: ${pkgs[*]}"; return 1; }
  for p in ${fresh[@]+"${fresh[@]}"}; do manifest_add apt "$p" || return 1; done
}

apt_candidate_ok() { # package min
  local cand major
  cand="$(apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/ {print $2}')"
  [ -n "$cand" ] && [ "$cand" != "(none)" ] || { error "no apt candidate for $1"; return 1; }
  major="$(printf '%s' "$cand" | grep -oE "$VERSION_RE" | head -n1)"
  version_ge "$major" "$2" || {
    error "apt candidate $1 $cand is older than $2 on this machine; a newer PostgreSQL needs another apt repository (owner decision)"
    return 1
  }
}

install_rustup() {
  local had=0
  command -v rustup >/dev/null 2>&1 && had=1
  if [ "$had" -eq 1 ]; then
    rustup toolchain install "$RUST_TOOLCHAIN" --profile minimal >/dev/null 2>&1 && rustup default "$RUST_TOOLCHAIN" >/dev/null 2>&1 \
      || { error "rustup could not install the $RUST_TOOLCHAIN toolchain"; return 1; }
  else
    command -v curl >/dev/null 2>&1 || { error "curl is not installed"; return 1; }
    curl --proto '=https' --tlsv1.2 -sSf "$RUSTUP_URL" | sh -s -- -y --default-toolchain "$RUST_TOOLCHAIN" --profile minimal >/dev/null 2>&1 \
      || { error "the rustup installer failed"; return 1; }
  fi
  [ "$had" -eq 1 ] || manifest_add rustup "$HOME"
}

install_awscli() {
  local url work had
  case "$(uname -m)" in
    x86_64) url="$AWSCLI_URL_X86_64" ;;
    aarch64) url="$AWSCLI_URL_AARCH64" ;;
    *) error "no AWS CLI download for $(uname -m)"; return 1 ;;
  esac
  need_sudo || return 1
  had=0; command -v aws >/dev/null 2>&1 && had=1
  work="$(mktemp -d)" || return 1
  if curl --proto '=https' --tlsv1.2 -sSf -o "$work/awscli.zip" "$url" && unzip -q "$work/awscli.zip" -d "$work" \
      && "${SUDO[@]}" "$work/aws/install" --update >/dev/null; then
    rm -rf "$work"
  else
    rm -rf "$work"; error "the AWS CLI install failed"; return 1
  fi
  [ "$had" -eq 1 ] || manifest_add awscli "$AWSCLI_INSTALL_DIR"
}

install_one() { # index
  local i="$1" method="${R_METHOD[$i]}" arg="${R_ARG[$i]}"
  local -a cargo_args
  case "$method" in
    apt) apt_install "$arg" ;;
    postgres) apt_candidate_ok "${arg%%,*}" "${R_MIN[$i]}" && apt_install "$arg" ;;
    rustup) install_rustup ;;
    rustup-component) rustup component add "$arg" >/dev/null 2>&1 || { error "rustup could not add $arg"; return 1; }
      manifest_add rustup-component "$arg" ;;
    cargo)
      read -ra cargo_args <<<"$arg"
      log "compiling ${cargo_args[0]}; this can take several minutes"
      cargo install "${cargo_args[@]}" >/dev/null 2>&1 || { error "cargo install ${cargo_args[0]} failed"; return 1; }
      manifest_add cargo "${cargo_args[0]}" ;;
    awscli) install_awscli ;;
    service)
      need_sudo || return 1
      "${SUDO[@]}" systemctl enable --now "$arg" >/dev/null 2>&1 || { error "could not start $arg"; return 1; }
      manifest_add service "$arg" ;;
  esac
}

bootstrap() {
  local -a missing=() pkgs
  local p
  IFS=',' read -ra pkgs <<<"$BOOTSTRAP_APT"
  for p in "${pkgs[@]}"; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed" || missing+=("$p")
  done
  if [ "${#missing[@]}" -eq 0 ]; then log "bootstrap packages: already ok (${pkgs[*]})"; return 0; fi
  if [ "$CHECK_ONLY" -eq 1 ]; then warn "bootstrap packages missing: ${missing[*]}"; return 1; fi
  apt_install "$(IFS=,; echo "${missing[*]}")" || return 1
  log "bootstrap packages: created (${missing[*]})"
}

record() { RESULT_NAME+=("$1"); RESULT_STATE+=("$2"); RESULT_NOTE+=("$3"); }

run_step() { # index n total
  local i="$1" n="$2" total="$3" name="${R_NAME[$1]}" min="${R_MIN[$1]}"
  local need=""; [ -n "$min" ] && need=" (need >= $min)"
  if satisfied "$i"; then
    log "[$n/$total] $name: already ok${HAVE:+ (have $HAVE)}$need"; record "$name" ok "${HAVE:-present}"; return 0
  fi
  if [ "$CHECK_ONLY" -eq 1 ]; then
    warn "[$n/$total] $name: missing${HAVE:+ (have $HAVE)}$need"; record "$name" missing "${HAVE:-absent}"; return 1
  fi
  if [ "$SCRATCH" -eq 1 ]; then
    case "${R_METHOD[$i]}" in apt|postgres|awscli|service)
      warn "[$n/$total] $name: skipped, system-wide and missing; run without --scratch-home to install it"; record "$name" skipped "system-wide"; return 0 ;;
    esac
  fi
  log "[$n/$total] $name: installing by ${R_METHOD[$i]}"
  if install_one "$i" && satisfied "$i"; then
    log "[$n/$total] $name: created (have ${HAVE:-present})"; record "$name" created "${HAVE:-present}"; return 0
  fi
  error "[$n/$total] $name: FAILED${HAVE:+ (have $HAVE)}$need"; record "$name" FAILED "${HAVE:-absent}"; return 1
}

summary() {
  local i
  echo
  printf '%-20s %-9s %s\n' REQUIREMENT STATE VERSION
  for i in "${!RESULT_NAME[@]}"; do printf '%-20s %-9s %s\n' "${RESULT_NAME[$i]}" "${RESULT_STATE[$i]}" "${RESULT_NOTE[$i]}"; done
}

setup_scratch() { # dir
  local dir="$1" real_home="$HOME" p
  local -a kept=()
  case "$dir" in /*) ;; *) error "--scratch-home needs an absolute path"; exit 2 ;; esac
  dir="$(readlink -m "$dir")"
  if [ "$dir" = "/" ] || [ "$dir" = "$real_home" ] || [[ "$real_home/" == "$dir/"* ]] || [[ "$REPO_ROOT/" == "$dir/"* ]]; then
    error "refusing --scratch-home $dir: it is, or contains, the real home or the scripts repository"; exit 2
  fi
  if [ -e "$dir" ] && [ ! -f "$dir/$SCRATCH_MARKER" ]; then
    [ -d "$dir" ] && [ -z "$(ls -A "$dir" 2>/dev/null)" ] || { error "refusing --scratch-home $dir: it exists and was not created by this script"; exit 2; }
  fi
  if [ "$CHECK_ONLY" -eq 0 ]; then
    (umask 077; mkdir -p "$dir" && : >"$dir/$SCRATCH_MARKER") || { error "cannot create $dir"; exit 1; }
  fi
  SCRATCH=1; SCRATCH_DIR="$dir"
  export HOME="$dir" CARGO_HOME="$dir/.cargo" RUSTUP_HOME="$dir/.rustup"
  IFS=':' read -ra parts <<<"$PATH"
  for p in "${parts[@]}"; do case "$p" in */.cargo/bin) ;; *) kept+=("$p") ;; esac; done
  PATH="$dir/.cargo/bin:$(IFS=:; echo "${kept[*]}")"
  MANIFEST="$dir/.catalog-install/manifest.tsv"
  log "scratch home: $dir (the real home $real_home is not used)"
}

main() {
  local scratch_arg=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      --check) CHECK_ONLY=1; shift ;;
      --only) [ "$#" -ge 2 ] || { error "--only needs a list"; exit 2; }; ONLY="$2"; shift 2 ;;
      --scratch-home) [ "$#" -ge 2 ] || { error "--scratch-home needs a directory"; exit 2; }; scratch_arg="$2"; shift 2 ;;
      *) error "unknown option: $1"; usage >&2; exit 2 ;;
    esac
  done
  load_conf
  MANIFEST="$REPO_ROOT/$MANIFEST_FILE"
  if [ -n "$scratch_arg" ]; then setup_scratch "$scratch_arg"; else export PATH="$HOME/.cargo/bin:$PATH"; fi
  local i n=0 total=0 rc=0
  for i in "${!R_NAME[@]}"; do
    if [ -z "$ONLY" ] || [[ ",$ONLY," == *",${R_NAME[$i]},"* ]]; then total=$((total + 1)); fi
  done
  [ "$total" -gt 0 ] || { error "no requirement matches --only"; exit 2; }
  if [ -z "$ONLY" ]; then
    if [ "$SCRATCH" -eq 1 ]; then log "bootstrap packages: system-wide, not touched in scratch mode"; else bootstrap || rc=1; fi
  fi
  for i in "${!R_NAME[@]}"; do
    if [ -n "$ONLY" ] && [[ ",$ONLY," != *",${R_NAME[$i]},"* ]]; then continue; fi
    n=$((n + 1))
    run_step "$i" "$n" "$total" || rc=1
  done
  summary
  exit "$rc"
}

main "$@"
