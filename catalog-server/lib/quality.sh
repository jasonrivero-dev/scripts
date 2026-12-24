# shellcheck shell=bash
# Code formatting, clippy lints, unit/integration tests & cargo audit.

[ -n "${SCRIPT_DIR:-}" ] || { echo "lib/quality.sh must be sourced from cat-ctl.sh" >&2; return 1 2>/dev/null || exit 1; }

ROWS=()
STAGE_SHOW=0
STAGE_URL=""
STAGE_API_URL=""
FAILURE_LINES=60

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
  ROWS=()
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
    if api_url="$(api_test_url)"; then note="$note, read-only role $API_ROLE on"; else api_url=""; note="$note, read-only role test skipped (run ./local-install.sh)"; fi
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