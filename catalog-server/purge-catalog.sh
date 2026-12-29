#!/usr/bin/env bash
# Removes what the catalog work created on this machine, limited to names and paths from the config and the install manifest.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"
source "$SCRIPT_DIR/protected-lib.sh"

DB_CONF="$SCRIPT_DIR/database.conf"
REQ_CONF="$SCRIPT_DIR/prerequisites.conf"
API_CONF="$SCRIPT_DIR/api.conf"
PURGE_PHRASE="purge catalog"
POSTGRES_PHRASE="remove postgresql"
SCRATCH_MARKER=".catalog-scratch-home"
PURGE_SECRETS_NAME="DB.secrets"
PURGE_ENV_NAME="catalog.env"
PROTECTED_DATABASES=(swrdb_aggr postgres template0 template1)
PROTECTED_ROLES=(postgres)

API_ROLE=""; DB_ROLE=""; DB_NAME=""; DB_TEST_NAME=""; DB_HOST=""; DB_PORT=""; SECRETS_FILE=""; ENV_FILE=""; ENV_KEY=""; CONF_DIR=""; SERVICE_GROUP=""; FILE_MODE=""
MANIFEST_FILE=""; AWSCLI_INSTALL_DIR=""; AWSCLI_BIN_DIR=""
MANIFEST=""; PURGE_TMP=""
R_NAME=(); R_METHOD=(); R_ARG=()
CHECK_ONLY=0; ASSUME_YES=0; REMOVE_PG=0; SCRATCH_ARG=""
EXTRA_TOOLS=()
SUDO=()
# One entry per item: kind|value|state; state is present, absent, kept (left in place on purpose) or unknown.
ITEMS=()

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--check] [--yes] [--tool NAME ...] [--remove-postgresql]
       $(basename "$0") --scratch-home DIR [--check] [--yes]
       $(basename "$0") -h | --help

Returns this machine to "nothing installed" for the catalog, as far as it is safe. Only these are touched:
  - the databases DB_NAME and DB_TEST_NAME and the role DB_ROLE of $(basename "$DB_CONF"), the read-only role API_ROLE of
    $(basename "$API_CONF"), and nothing else in PostgreSQL
  - the secrets file CONF_DIR/DB.secrets
  - the value of ENV_KEY in CONF_DIR/catalog.env (set back to empty; the file stays)
  - the tools listed in the install manifest, which install-prerequisites.sh writes for every tool it created
Every run prints this plan first. A tool that was already installed is not in the manifest and is never removed.

  --check               change nothing; list each item as present, absent or kept. Exit 0 = clean, 1 = something remains
  --yes                 skip the typed confirmation (not the PostgreSQL one)
  --tool NAME           also remove a cargo or rustup-component tool that has no manifest row (for example sqlx-cli
                        installed before the manifest existed); apt tools are refused
  --remove-postgresql   also remove the PostgreSQL packages and service, but only those the manifest lists; asks a second
                        typed confirmation
  --scratch-home DIR    remove a directory created by install-prerequisites.sh --scratch-home (needs its marker file); nothing else

Never touched: API-DB.secrets and ~/.config/novarc-catalog-api (the installer reuses them), the group and the directory CONF_DIR (the package and the service use them), catalog-sync.toml and other files
there, other databases and roles (swrdb_aggr, postgres, templates), the PostgreSQL cluster and its data, the
rustup toolchain and ~/.cargo of the real home, ~/.aws, .state/s3-discovery, any file
outside the paths computed from the configuration, and any tool the manifest does not list.
USAGE
}

load_conf() {
  local line key val name min cmd method arg
  [ -f "$DB_CONF" ] && [ -f "$REQ_CONF" ] && [ -f "$API_CONF" ] || { error "missing $DB_CONF, $REQ_CONF or $API_CONF"; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in DB_ROLE|DB_NAME|DB_TEST_NAME|DB_HOST|DB_PORT|SECRETS_FILE|ENV_FILE|ENV_KEY|CONF_DIR|SERVICE_GROUP|FILE_MODE) printf -v "$key" '%s' "$val" ;; esac
  done <"$DB_CONF"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"; val="${line#*=}"
    case "$key" in
      MANIFEST_FILE|AWSCLI_INSTALL_DIR|AWSCLI_BIN_DIR) printf -v "$key" '%s' "$val" ;;
      REQ) IFS='|' read -r name min cmd method arg <<<"$val"; R_NAME+=("$name"); R_METHOD+=("$method"); R_ARG+=("$arg") ;;
    esac
  done <"$REQ_CONF"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in API_ROLE=*) API_ROLE="${line#*=}" ;; esac
  done <"$API_CONF"
  local k
  for k in API_ROLE DB_ROLE DB_NAME DB_HOST DB_PORT SECRETS_FILE ENV_FILE ENV_KEY CONF_DIR SERVICE_GROUP FILE_MODE MANIFEST_FILE AWSCLI_INSTALL_DIR AWSCLI_BIN_DIR; do
    [ -n "${!k}" ] || { error "$k is missing from the configuration"; exit 1; }
  done
  [[ "$DB_ROLE" =~ ^[a-z_][a-z0-9_]*$ && "$API_ROLE" =~ ^[a-z_][a-z0-9_]*$ && "$DB_NAME" =~ ^[a-z_][a-z0-9_]*$ ]] || { error "DB_ROLE, API_ROLE and DB_NAME must be plain lowercase identifiers"; exit 1; }
  [ -z "$DB_TEST_NAME" ] || [[ "$DB_TEST_NAME" =~ ^[a-z_][a-z0-9_]*$ ]] || { error "DB_TEST_NAME must be a plain lowercase identifier"; exit 1; }
  MANIFEST="$REPO_ROOT/$MANIFEST_FILE"
}

in_list() { local x="$1"; shift; local y; for y in "$@"; do [ "$x" = "$y" ] && return 0; done; return 1; }

refuse_protected_names() {
  in_list "$DB_NAME" "${PROTECTED_DATABASES[@]}" && { error "refusing: DB_NAME '$DB_NAME' is a protected database"; exit 1; }
  [ -z "$DB_TEST_NAME" ] || ! in_list "$DB_TEST_NAME" "${PROTECTED_DATABASES[@]}" || { error "refusing: DB_TEST_NAME '$DB_TEST_NAME' is a protected database"; exit 1; }
  in_list "$DB_ROLE" "${PROTECTED_ROLES[@]}" && { error "refusing: DB_ROLE '$DB_ROLE' is a protected role"; exit 1; }
  [[ "$DB_ROLE" == pg_* ]] && { error "refusing: DB_ROLE '$DB_ROLE' is a built-in role"; exit 1; }
  in_list "$API_ROLE" "${PROTECTED_ROLES[@]}" "$DB_ROLE" && { error "refusing: API_ROLE '$API_ROLE' is a protected role or the DB_ROLE"; exit 1; }
  [[ "$API_ROLE" == pg_* ]] && { error "refusing: API_ROLE '$API_ROLE' is a built-in role"; exit 1; }
  return 0
}

need_sudo() {
  [ "$(id -u)" -eq 0 ] && return 0
  command -v sudo >/dev/null 2>&1 || { error "sudo is needed and not installed"; return 1; }
  SUDO=(sudo)
}

pg_admin() {
  if [ "$(id -u)" -eq 0 ]; then (cd / && runuser -u postgres -- psql -X -q -v ON_ERROR_STOP=1 -d postgres "$@")
  else (cd / && sudo -u postgres psql -X -q -v ON_ERROR_STOP=1 -d postgres "$@"); fi
}

pg_up() { pg_isready -q -h "$DB_HOST" -p "$DB_PORT"; }

# Each probe prints present, absent, kept or unknown; a failed query is unknown, never absent.
probe_pg_object() { # sql returning 1 when the object exists
  local out
  pg_up || { echo unknown; return; }
  out="$(pg_admin -tAc "$1" 2>/dev/null)" || { echo unknown; return; }
  [ "$out" = 1 ] && echo present || echo absent
}
probe_database() { probe_pg_object "SELECT 1 FROM pg_database WHERE datname='${1:-$DB_NAME}'"; }
probe_role() { probe_pg_object "SELECT 1 FROM pg_roles WHERE rolname='${1:-$DB_ROLE}'"; }

path_guard() { # path name: 0 when the path is exactly CONF_DIR/name, a regular file, with no symbolic link on the way
  [ "$(readlink -m "$1")" = "$CONF_DIR/$2" ] || return 1
  [ ! -L "$1" ] && [ ! -L "$CONF_DIR" ]
}
secrets_guard() { path_guard "$SECRETS_FILE" "$PURGE_SECRETS_NAME"; }
env_guard() { path_guard "$ENV_FILE" "$PURGE_ENV_NAME" && prv_test -f "$ENV_FILE"; }

probe_secrets() {
  prv_test -e "$SECRETS_FILE" || { echo absent; return; }
  secrets_guard && echo present || echo kept
}

probe_env() {
  local line val=""
  prv_test -e "$ENV_FILE" || { echo absent; return; }
  env_guard || { echo kept; return; }
  while IFS= read -r line || [ -n "$line" ]; do case "$line" in "$ENV_KEY="*) val="${line#*=}" ;; esac; done < <(prv_read "$ENV_FILE")
  [ -n "$val" ] && echo present || echo absent
}

apt_installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q "install ok installed"; }
is_postgres_pkg() { [[ "$1" == postgresql* ]]; }

probe_row() { # kind value
  local kind="$1" value="$2"
  case "$kind" in
    apt)
      [[ "$value" =~ ^[a-z0-9][a-z0-9.+-]*$ ]] || { echo kept; return; }
      apt_installed "$value" || { echo absent; return; }
      if is_postgres_pkg "$value" && [ "$REMOVE_PG" -eq 0 ]; then echo kept; else echo present; fi ;;
    cargo) grep -q "^$value v" <<<"$(cargo install --list 2>/dev/null)" && echo present || echo absent ;;
    rustup-component) grep -q "^$value" <<<"$(rustup component list --installed 2>/dev/null)" && echo present || echo absent ;;
    awscli) [ -d "$AWSCLI_INSTALL_DIR" ] && [ "$value" = "$AWSCLI_INSTALL_DIR" ] && echo present || { [ -d "$value" ] && echo kept || echo absent; } ;;
    service)
      [ "$REMOVE_PG" -eq 1 ] && [ "$value" = postgresql ] || { echo kept; return; }
      if systemctl is-enabled --quiet "$value" 2>/dev/null || systemctl is-active --quiet "$value" 2>/dev/null; then echo present; else echo absent; fi ;;
    rustup) echo kept ;;
    *) echo kept ;;
  esac
}

manifest_rows() { [ -f "$MANIFEST" ] && grep -v '^$' "$MANIFEST" || true; }

tool_row() { # name -> "kind<TAB>value" for a cargo or rustup-component REQ, or nothing
  local i
  for i in "${!R_NAME[@]}"; do
    [ "${R_NAME[$i]}" = "$1" ] || continue
    case "${R_METHOD[$i]}" in
      cargo) read -ra a <<<"${R_ARG[$i]}"; printf 'cargo\t%s\n' "${a[0]}" ;;
      rustup-component) printf 'rustup-component\t%s\n' "${R_ARG[$i]}" ;;
    esac
  done
}

build_plan() {
  local kind value state row t stale=0
  ITEMS+=("database|$DB_NAME|$(probe_database)")
  [ -z "$DB_TEST_NAME" ] || ITEMS+=("database|$DB_TEST_NAME|$(probe_database "$DB_TEST_NAME")")
  ITEMS+=("role|$DB_ROLE|$(probe_role)")
  ITEMS+=("api-role|$API_ROLE|$(probe_role "$API_ROLE")")
  ITEMS+=("secrets|$SECRETS_FILE|$(probe_secrets)")
  ITEMS+=("env-url|$ENV_FILE|$(probe_env)")
  ITEMS+=("group-dir|$SERVICE_GROUP $CONF_DIR|kept")
  local rows; rows="$(manifest_rows)"
  for t in ${EXTRA_TOOLS[@]+"${EXTRA_TOOLS[@]}"}; do
    row="$(tool_row "$t")"
    [ -n "$row" ] || { error "--tool $t: not a cargo or rustup-component tool of $(basename "$REQ_CONF")"; exit 2; }
    grep -qxF -- "$row" <<<"$rows" || rows="${rows:+$rows$'\n'}$row"
  done
  while IFS=$'\t' read -r kind value; do
    [ -n "$kind" ] || continue
    state="$(probe_row "$kind" "$value")"
    [ "$state" = absent ] && stale=1
    ITEMS+=("$kind|$value|$state")
  done <<<"$rows"
  if [ -f "$MANIFEST" ]; then
    if [ "$stale" -eq 1 ] || [ -z "$rows" ]; then ITEMS+=("manifest|$MANIFEST|present"); else ITEMS+=("manifest|$MANIFEST|kept"); fi
  fi
}

item_field() { local IFS='|'; local -a f=($1); echo "${f[$2]}"; }

print_plan() {
  local it kind value state
  log "plan (what exists now; nothing is changed yet):"
  for it in "${ITEMS[@]}"; do
    kind="$(item_field "$it" 0)"; value="$(item_field "$it" 1)"; state="$(item_field "$it" 2)"
    printf '  %-9s %-17s %s\n' "[$state]" "$kind" "$value"
  done
}

count_state() { local it n=0; for it in "${ITEMS[@]}"; do [ "$(item_field "$it" 2)" = "$1" ] && n=$((n + 1)); done; echo "$n"; }

confirm() { # phrase
  local answer
  printf 'Type "%s" to continue: ' "$1"
  read -r answer || return 1
  [ "$answer" = "$1" ]
}

remove_database() { pg_admin -c "DROP DATABASE IF EXISTS $1 WITH (FORCE)" >/dev/null && log "database $1: removed"; }
remove_role() { pg_admin -c "DROP ROLE IF EXISTS $1" >/dev/null && log "role $1: removed"; }
remove_secrets() {
  secrets_guard || { warn "secrets file left in place: not the expected regular file in $CONF_DIR"; return 0; }
  prv rm -f "$SECRETS_FILE" && log "secrets file: removed"
}
remove_env() {
  local line
  env_guard || { warn "env file left in place: not the expected regular file in $CONF_DIR"; return 0; }
  PURGE_TMP="$(umask 077; mktemp)" || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "$ENV_KEY="*) printf '%s=\n' "$ENV_KEY" ;; *) printf '%s\n' "$line" ;; esac
  done < <(prv_read "$ENV_FILE") >"$PURGE_TMP"
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$PURGE_TMP" "$ENV_FILE"; local rc=$?
  rm -f "$PURGE_TMP"; PURGE_TMP=""
  [ "$rc" -eq 0 ] && log "env file: $ENV_KEY set back to empty"
  return $rc
}
remove_apt() {
  local pkg="$1" planned name
  local -a extra=()
  [[ "$pkg" =~ ^[a-z0-9][a-z0-9.+-]*$ ]] || { warn "apt package '$pkg' left in place: bad name"; return 0; }
  need_sudo || return 1
  planned="$("${SUDO[@]}" apt-get -s remove "$pkg" 2>/dev/null | awk '$1 == "Remv" {print $2}')"
  for name in $planned; do [ "$name" = "$pkg" ] || extra+=("$name"); done
  if [ "${#extra[@]}" -gt 0 ]; then warn "apt package $pkg left in place: removing it would also remove ${extra[*]}"; return 0; fi
  "${SUDO[@]}" apt-get remove -y "$pkg" >/dev/null && log "apt package $pkg: removed"
}
remove_awscli() {
  local f
  [ "$1" = "$AWSCLI_INSTALL_DIR" ] || { warn "AWS CLI left in place: manifest path differs from the configured one"; return 0; }
  need_sudo || return 1
  for f in aws aws_completer; do
    if [ -L "$AWSCLI_BIN_DIR/$f" ] && [[ "$(readlink -f "$AWSCLI_BIN_DIR/$f")" == "$AWSCLI_INSTALL_DIR/"* ]]; then "${SUDO[@]}" rm -f "$AWSCLI_BIN_DIR/$f"; fi
  done
  "${SUDO[@]}" rm -rf "$AWSCLI_INSTALL_DIR" && log "AWS CLI: removed from $AWSCLI_INSTALL_DIR"
}

remove_row() { # kind value
  case "$1" in
    apt) remove_apt "$2" ;;
    cargo) cargo uninstall "$2" >/dev/null 2>&1 && log "cargo tool $2: removed" ;;
    rustup-component) rustup component remove "$2" >/dev/null 2>&1 && log "rustup component $2: removed" ;;
    awscli) remove_awscli "$2" ;;
    service) need_sudo && "${SUDO[@]}" systemctl disable --now "$2" >/dev/null 2>&1 && log "service $2: stopped and disabled" ;;
  esac
}

rewrite_manifest() { # keeps rows whose item is still present or kept
  local it kind value state tmp keep=0
  [ -f "$MANIFEST" ] || return 0
  tmp="$(umask 077; mktemp "$MANIFEST.XXXXXX")" || return 1
  while IFS=$'\t' read -r kind value; do
    [ -n "$kind" ] || continue
    state="$(probe_row "$kind" "$value")"
    if [ "$state" != absent ]; then printf '%s\t%s\n' "$kind" "$value" >>"$tmp"; keep=1; fi
  done <"$MANIFEST"
  if [ "$keep" -eq 1 ]; then mv -f "$tmp" "$MANIFEST"; else rm -f "$tmp" "$MANIFEST"; rmdir "$(dirname "$MANIFEST")" 2>/dev/null; fi
  return 0
}

purge_scratch() { # dir
  local dir real_home="$HOME"
  case "$1" in /*) ;; *) error "--scratch-home needs an absolute path"; exit 2 ;; esac
  [ ! -L "${1%/}" ] || { error "refusing --scratch-home $1: it is a symbolic link"; exit 2; }
  dir="$(readlink -m "$1")"
  if [ "$dir" = "/" ] || [ "$dir" = "$real_home" ] || [[ "$real_home/" == "$dir/"* ]] || [[ "$REPO_ROOT/" == "$dir/"* ]]; then
    error "refusing --scratch-home $dir: it is, or contains, the real home or the scripts repository"; exit 2
  fi
  if [ ! -e "$dir" ]; then log "scratch home $dir: already absent"; exit 0; fi
  [ -f "$dir/$SCRATCH_MARKER" ] && [ ! -L "$dir" ] || { error "refusing $dir: no $SCRATCH_MARKER file, it was not created by install-prerequisites.sh --scratch-home"; exit 2; }
  log "plan:"; printf '  %-9s %-17s %s\n' "[present]" "scratch-home" "$dir"
  [ "$CHECK_ONLY" -eq 1 ] && exit 1
  if [ "$ASSUME_YES" -eq 0 ]; then confirm "$PURGE_PHRASE" || { log "Cancelled. Nothing changed."; exit 0; }; fi
  rm -rf "$dir"
  [ ! -e "$dir" ] && { log "scratch home $dir: removed, verified gone"; exit 0; }
  error "scratch home $dir is still present"; exit 1
}

main() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) load_conf; usage; exit 0 ;;
      --check) CHECK_ONLY=1; shift ;;
      --yes) ASSUME_YES=1; shift ;;
      --remove-postgresql) REMOVE_PG=1; shift ;;
      --tool) [ "$#" -ge 2 ] || { error "--tool needs a name"; exit 2; }; EXTRA_TOOLS+=("$2"); shift 2 ;;
      --scratch-home) [ "$#" -ge 2 ] || { error "--scratch-home needs a directory"; exit 2; }; SCRATCH_ARG="$2"; shift 2 ;;
      *) error "unknown option: $1"; exit 2 ;;
    esac
  done
  load_conf
  if [ -n "$SCRATCH_ARG" ]; then purge_scratch "$SCRATCH_ARG"; fi
  refuse_protected_names
  export PATH="$HOME/.cargo/bin:$PATH"
  build_plan
  print_plan
  trap 'rm -f "$PURGE_TMP"' EXIT
  local todo unknown
  todo="$(count_state present)"; unknown="$(count_state unknown)"
  if [ "$CHECK_ONLY" -eq 1 ]; then
    if [ "$todo" -eq 0 ] && [ "$unknown" -eq 0 ]; then log "clean: nothing of the catalog work is present"; exit 0; fi
    warn "not clean: $todo item(s) present, $unknown unknown"; exit 1
  fi
  if [ "$unknown" -gt 0 ]; then warn "PostgreSQL is not reachable on $DB_HOST:$DB_PORT: database and role could not be checked and are skipped"; fi
  if [ "$todo" -eq 0 ]; then log "already clean: nothing to purge"; [ "$unknown" -eq 0 ]; exit $?; fi
  if [ "$ASSUME_YES" -eq 0 ]; then confirm "$PURGE_PHRASE" || { log "Cancelled. Nothing changed."; exit 0; }; fi
  if [ "$REMOVE_PG" -eq 1 ] && grep -qE '^(apt\|postgresql|service\|postgresql)' <<<"$(printf '%s\n' "${ITEMS[@]}")"; then
    ASSUME_YES=0; confirm "$POSTGRES_PHRASE" || { log "Cancelled. Nothing changed."; exit 0; }
  fi
  local it kind value state rc=0
  for it in "${ITEMS[@]}"; do
    kind="$(item_field "$it" 0)"; value="$(item_field "$it" 1)"; state="$(item_field "$it" 2)"
    [ "$state" = present ] || continue
    case "$kind" in
      database) remove_database "$value" || rc=1 ;;
      role) remove_role "$DB_ROLE" || rc=1 ;;
      api-role) remove_role "$API_ROLE" || rc=1 ;;
      secrets) remove_secrets || rc=1 ;;
      env-url) remove_env || rc=1 ;;
      manifest|group-dir) ;;
      *) remove_row "$kind" "$value" || rc=1 ;;
    esac
  done
  rewrite_manifest
  ITEMS=(); build_plan
  local left; left="$(count_state present)"
  if [ "$left" -gt 0 ] || [ "$rc" -ne 0 ]; then print_plan; error "purge incomplete: $left item(s) still present"; exit 1; fi
  log "purged: verified, nothing of the catalog work is present"
}

main "$@"
