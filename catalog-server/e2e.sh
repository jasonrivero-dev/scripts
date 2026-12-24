#!/usr/bin/env bash
# Runs the catalog work end to end, one phase after another: prerequisites to the first real run, status and report.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$REPO_ROOT/lib/dev-log-lib"

# name|needs|description|command (relative to this directory). needs: sudo, browser, host (runs only with --only, it wipes the catalog host) or - (nothing from the owner).
PHASES=(
  "prerequisites|sudo|install the toolchain, PostgreSQL, AWS CLI, sqlx-cli, cargo-deb, cargo-audit|install-prerequisites.sh"
  "build|-|cargo build --workspace --release|cat-ctl.sh build"
  "package|-|cargo deb for both packages|cat-ctl.sh build --deb"
  "api-keys|-|signing key pair for the read API (the installer takes its public half)|api-keys.sh"
  "laptop-packages|sudo|install both packages on this machine|cat-ctl.sh install"
  "aws|browser|novarc AWS credentials and device-code login|cat-ctl.sh aws"
  "config|sudo|aws_profile lines in the installed catalog-sync.toml (laptop)|cat-ctl.sh config"
  "laptop-install|sudo|the packaged installer: database, migrations, read-only role, key, server|local-install.sh"
  "test-database|sudo|database catalog_test and CONNECT for the read-only role|local-test-db.sh"
  "access|sudo|novarc group, your membership, modes and ACLs of the novarc files|cat-ctl.sh access"
  "migrate|-|apply the pending migrations|cat-ctl.sh migrate"
  "test-unit|-|format check, lint and unit tests|cat-ctl.sh test --stage fmt --stage lint --stage unit"
  "test-integration|-|integration tests, PostgreSQL ones on catalog_test|cat-ctl.sh test --stage integration"
  "audit|-|cargo audit of the dependencies, accepted advisories from audit-accepted.txt|cat-ctl.sh test --stage audit"
  "ingest|sudo|first real sync as novarc|cat-ctl.sh ingest"
  "robot-seed|-|synthetic robot: bundle mapping, installed flags and other software proved on the views, then removed|robot-seed.sh all"
  "api|sudo|read API: packaged service restarted, one synthetic robot read through POST /robots/batch, then removed|api-e2e.sh"
  "trigger|sudo|one run through the systemd unit (unit file, service user, sandbox)|cat-ctl.sh trigger"
  "status|-|binary, database, service, timer, AWS|cat-ctl.sh status"
  "report|-|what the catalog database holds|catalog-report.sh"
  "installer|host|packaged installer cases on the catalog host over ssh, then removes the catalog from it|installer-e2e.sh"
)
NAMES=(); NEEDS=(); DESCS=(); CMDS=()
RESULTS=()
FROM=""; ONLY=""; ASSUME_YES=0; LIST=0
SUMMARY_DONE=0

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--from PHASE | --only PHASE[,PHASE...]] [--yes]
       $(basename "$0") --list
       $(basename "$0") -h | --help

Goes through every phase in order and stops at the first failure, naming it. Every phase is the script or cat-ctl.sh command
listed by --list, which is idempotent: run the whole thing again, or only part of it.

  --list          print the phases, what each needs from you and its command
  --from PHASE    start at PHASE and run all after it
  --only P,Q      run only these phases, in the usual order
  --yes           do not pause before a phase that needs the browser

The phase installer (needs: host) wipes the catalog host: it is skipped unless you name it with --only installer.

A phase that needs sudo asks for your password (sudo -v) before it starts. A phase that needs the browser pauses first;
the device-code login then shows a code to confirm in your browser. purge-catalog.sh is never called.
USAGE
}

load_phases() {
  local row name needs desc cmd
  for row in "${PHASES[@]}"; do
    IFS='|' read -r name needs desc cmd <<<"$row"
    NAMES+=("$name"); NEEDS+=("$needs"); DESCS+=("$desc"); CMDS+=("$cmd")
  done
}

index_of() { local i; for i in "${!NAMES[@]}"; do [ "${NAMES[$i]}" = "$1" ] && { echo "$i"; return 0; }; done; return 1; }

list_phases() {
  local i
  printf '%-3s %-17s %-8s %s\n' '#' PHASE NEEDS COMMAND
  for i in "${!NAMES[@]}"; do printf '%-3s %-17s %-8s %s\n' "$((i + 1))" "${NAMES[$i]}" "${NEEDS[$i]}" "${CMDS[$i]}"; done
}

print_summary() {
  local i
  [ "$SUMMARY_DONE" -eq 0 ] || return 0
  SUMMARY_DONE=1
  printf '\n%-17s %s\n' PHASE RESULT
  for i in "${!NAMES[@]}"; do printf '%-17s %s\n' "${NAMES[$i]}" "${RESULTS[$i]:-not run}"; done
}

ensure_sudo() {
  sudo -n true 2>/dev/null && return 0
  [ -t 0 ] || { error "sudo needs a password and there is no terminal; run sudo -v first"; return 1; }
  log "sudo password needed for this phase"
  sudo -v
}

pause_for_browser() {
  [ "$ASSUME_YES" -eq 1 ] && return 0
  [ -t 0 ] || return 0
  log "this phase shows a device code: open the page it names in your browser and confirm it"
  printf 'Press Enter to start the login: '
  read -r _
}

run_phase() { # index
  local i="$1" name="${NAMES[$1]}" start rc
  local -a cmd
  log "== phase $((i + 1))/${#NAMES[@]}: $name: ${DESCS[$i]}"
  case "${NEEDS[$i]}" in
    sudo) ensure_sudo || { RESULTS[i]="FAILED"; return 1; } ;;
    browser) pause_for_browser ;;
  esac
  read -ra cmd <<<"${CMDS[$i]}"
  start=$SECONDS
  "$SCRIPT_DIR/${cmd[0]}" "${cmd[@]:1}"; rc=$?
  if [ "$rc" -eq 0 ]; then RESULTS[i]="ok ($((SECONDS - start))s)"; return 0; fi
  RESULTS[i]="FAILED (exit $rc)"
  error "FAILED at phase $name ($((i + 1))/${#NAMES[@]}): ${CMDS[$i]}"
  error "fix it, then continue with: $(basename "$0") --from $name"
  return 1
}

main() {
  load_phases
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help) usage; exit 0 ;;
      --list) LIST=1; shift ;;
      --yes) ASSUME_YES=1; shift ;;
      --from) [ "$#" -ge 2 ] || { error "--from needs a phase"; exit 2; }; FROM="$2"; shift 2 ;;
      --only) [ "$#" -ge 2 ] || { error "--only needs a phase list"; exit 2; }; ONLY="$2"; shift 2 ;;
      *) error "unknown option: $1"; usage >&2; exit 2 ;;
    esac
  done
  [ -z "$FROM" ] || [ -z "$ONLY" ] || { error "--from and --only cannot be combined"; exit 2; }
  if [ "$LIST" -eq 1 ]; then list_phases; exit 0; fi
  local i p first=0 selected=()
  if [ -n "$FROM" ]; then first="$(index_of "$FROM")" || { error "unknown phase: $FROM (see --list)"; exit 2; }; fi
  if [ -n "$ONLY" ]; then
    IFS=',' read -ra want <<<"$ONLY"
    for p in "${want[@]}"; do index_of "$p" >/dev/null || { error "unknown phase: $p (see --list)"; exit 2; }; done
  fi
  trap print_summary EXIT
  for i in "${!NAMES[@]}"; do
    if [ -n "$ONLY" ]; then case ",$ONLY," in *",${NAMES[$i]},"*) ;; *) RESULTS[i]="skipped"; continue ;; esac
    elif [ "$i" -lt "$first" ]; then RESULTS[i]="skipped"; continue
    elif [ "${NEEDS[$i]}" = host ]; then RESULTS[i]="skipped (--only ${NAMES[$i]})"; continue; fi
    run_phase "$i" || exit 1
  done
  log "all selected phases finished"
}

main "$@"
