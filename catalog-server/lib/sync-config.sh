# shellcheck shell=bash
# Installed $RUN_CONFIG management & denied-bucket fault testing.

[ -n "${SCRIPT_DIR:-}" ] || { echo "lib/sync-config.sh must be sourced from cat-ctl.sh" >&2; return 1 2>/dev/null || exit 1; }

SET_BACKUP=""

sync_profiles() { # distinct aws_profile values of the sync config
  local f="$CATALOG_REPO/$SYNC_CONFIG" line seen=" " p
  [ -f "$f" ] || return 1
  while IFS= read -r line; do
    case "$line" in
      aws_profile*=*) p="${line#*=}"; p="${p//[ \"\']/}"; case "$seen" in *" $p "*) ;; *) seen="$seen$p "; echo "$p" ;; esac ;;
    esac
  done <"$f"
}

config_backup_name() { # a backup name that no earlier backup of the same second has
  local base="$RUN_CONFIG.bak-$(date -u +%Y%m%d%H%M%S)" b n=0
  b="$base"; while prv_test -e "$b"; do n=$((n + 1)); b="$base-$n"; done
  printf '%s' "$b"
}

step_missing_tables() { # $1 = robot_data or release_notes; appends the repo config's tables of that kind that the installed config lacks
  local kind="$1" repo="$CATALOG_REPO/$SYNC_CONFIG" awk_file="$SCRIPT_DIR/sync-profiles.awk" repo_ids have missing="" id wantlines="" blocks backup n=0
  repo_ids="$(awk -v mode=map -f "$awk_file" "$repo" | sed -n "s/^\\($kind:[^=]*\\)=.*/\\1/p")"
  [ -n "$repo_ids" ] || { log "$kind: the repository config has no $kind table"; return 0; }
  have="$(prv_read "$RUN_CONFIG" | awk -v mode=plan -v want="" -f "$awk_file" | sed -n 's/^seen //p')"
  while IFS= read -r id; do
    grep -qxF "$id" <<<"$have" || { missing="$missing $id"; wantlines="${wantlines}${id}=x"$'\n'; n=$((n + 1)); }
  done <<<"$repo_ids"
  if [ "$n" -eq 0 ]; then log "$kind: $RUN_CONFIG already has the $kind tables"; return 0; fi
  blocks="$(awk -v mode=tables -v want="$wantlines" -f "$awk_file" "$repo")"
  private_tmp || return 1
  { prv_read "$RUN_CONFIG"; printf '\n%s\n' "$blocks"; } >"$PRIVATE_TMP"
  backup="$(config_backup_name)"
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$RUN_CONFIG" "$backup" || { error "$kind: cannot back up $RUN_CONFIG"; return 1; }
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$PRIVATE_TMP" "$RUN_CONFIG" || { error "$kind: cannot write $RUN_CONFIG"; return 1; }
  have="$(prv_read "$RUN_CONFIG" | awk -v mode=plan -v want="" -f "$awk_file" | sed -n 's/^seen //p')"
  for id in $missing; do grep -qxF "$id" <<<"$have" || { error "$kind: $id still missing after the write"; return 1; }; done
  log "$kind: $n table(s) added to $RUN_CONFIG (created; backup $backup):$(printf ' %s' ${missing//$kind:/})"
}

step_sync_profiles() { # adds the repo config's aws_profile lines to the installed config; every other line stays as it is
  local repo="$CATALOG_REPO/$SYNC_CONFIG" awk_file="$SCRIPT_DIR/sync-profiles.awk" want plan add differs line backup
  [ -f "$repo" ] || { error "sync config: $repo not found"; return 1; }
  prv_test -f "$RUN_CONFIG" || { warn "sync config: $RUN_CONFIG is not installed yet (the package creates it): deferred"; return 0; }
  step_missing_tables robot_data && step_missing_tables release_notes || return 1
  want="$(awk -v mode=map -f "$awk_file" "$repo")"
  [ -n "$want" ] || { error "sync config: no aws_profile lines in $repo"; return 1; }
  plan="$(prv_read "$RUN_CONFIG" | awk -v mode=plan -v want="$want" -f "$awk_file")"
  differs="$(printf '%s\n' "$plan" | grep '^differs ')"
  while IFS= read -r line; do [ -n "$line" ] && warn "sync config: ${line#differs } (profile in the installed file, profile in the repo): left as it is"; done <<<"$differs"
  grep -q '^seen ' <<<"$plan" || { error "sync config: $RUN_CONFIG has no source, artifacts or robot_data table"; return 1; }
  add="$(printf '%s\n' "$plan" | grep -c '^add ')"
  if [ "$add" -eq 0 ]; then log "sync config: $RUN_CONFIG already has the aws_profile lines"; return 0; fi
  private_tmp || return 1
  prv_read "$RUN_CONFIG" | awk -v mode=apply -v want="$want" -f "$awk_file" >"$PRIVATE_TMP"
  backup="$(config_backup_name)"
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$RUN_CONFIG" "$backup" || { error "sync config: cannot back up $RUN_CONFIG"; return 1; }
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$PRIVATE_TMP" "$RUN_CONFIG" || { error "sync config: cannot write $RUN_CONFIG"; return 1; }
  plan="$(prv_read "$RUN_CONFIG" | awk -v mode=plan -v want="$want" -f "$awk_file" | grep -c '^add ')"
  [ "$plan" -eq 0 ] || { error "sync config: $plan aws_profile line(s) still missing after the write"; return 1; }
  log "sync config: $add aws_profile line(s) added to $RUN_CONFIG (created; backup $backup)"
}

set_profiles() { # want = lines "id=profile"; rewrites those aws_profile lines in the installed config, backup first, every other line stays
  local want="$1" awk_file="$SCRIPT_DIR/sync-profiles.awk" plan n backup
  plan="$(prv_read "$RUN_CONFIG" | awk -v mode=plan_set -v want="$want" -f "$awk_file")"
  n="$(printf '%s\n' "$plan" | grep -c '^set ')"
  [ "$n" -gt 0 ] || return 3
  private_tmp || return 1
  prv_read "$RUN_CONFIG" | awk -v mode=apply_set -v want="$want" -f "$awk_file" >"$PRIVATE_TMP"
  backup="$(config_backup_name)"
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$RUN_CONFIG" "$backup" || { error "cannot back up $RUN_CONFIG"; return 1; }
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$PRIVATE_TMP" "$RUN_CONFIG" || { error "cannot write $RUN_CONFIG"; return 1; }
  [ "$(prv_read "$RUN_CONFIG" | awk -v mode=plan_set -v want="$want" -f "$awk_file" | grep -c '^set ')" -eq 0 ] || { error "$RUN_CONFIG still differs after the write"; return 1; }
  SET_BACKUP="$backup"
}

step_prune_stale_robot_data() { # removes [robot_data.<key>] tables the repo config no longer has; every other line stays as it is
  local repo="$CATALOG_REPO/$SYNC_CONFIG" awk_file="$SCRIPT_DIR/sync-profiles.awk" want plan stale backup n
  [ -f "$repo" ] || { error "prune: $repo not found"; return 1; }
  prv_test -f "$RUN_CONFIG" || { warn "prune: $RUN_CONFIG is not installed yet: nothing to prune"; return 0; }
  want="$(awk -v mode=map -f "$awk_file" "$repo")"
  plan="$(prv_read "$RUN_CONFIG" | awk -v mode=plan_prune -v want="$want" -f "$awk_file")"
  n="$(printf '%s\n' "$plan" | grep -c '^stale ')"
  if [ "$n" -eq 0 ]; then log "prune: $RUN_CONFIG already has no stale robot_data table"; return 0; fi
  stale="$(printf '%s\n' "$plan" | sed -n 's/^stale //p')"
  private_tmp || return 1
  prv_read "$RUN_CONFIG" | awk -v mode=apply_prune -v want="$want" -f "$awk_file" >"$PRIVATE_TMP"
  backup="$(config_backup_name)"
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$RUN_CONFIG" "$backup" || { error "prune: cannot back up $RUN_CONFIG"; return 1; }
  prv install -o root -g "$SERVICE_GROUP" -m "$FILE_MODE" "$PRIVATE_TMP" "$RUN_CONFIG" || { error "prune: cannot write $RUN_CONFIG"; return 1; }
  plan="$(prv_read "$RUN_CONFIG" | awk -v mode=plan_prune -v want="$want" -f "$awk_file" | grep -c '^stale ')"
  [ "$plan" -eq 0 ] || { error "prune: $plan robot_data table(s) still stale after the write"; return 1; }
  log "prune: $n robot_data table(s) removed from $RUN_CONFIG (created; backup $backup):$(printf ' %s' ${stale//robot_data:/})"
}

cmd_config() { need_repo || return 1; step_sync_profiles; }

cmd_prune() { [ "$#" -eq 0 ] || { error "prune takes no options"; return 2; }; need_repo || return 1; step_prune_stale_robot_data; }

cmd_deny() { # puts a profile without robot data access on one robot_data bucket of the installed config
  local key="" prof="$ROBOT_DENY_PROFILE" rc have known own
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --profile) [ "$#" -ge 2 ] || { error "--profile needs a profile name"; return 2; }; prof="$2"; shift 2 ;;
      -*) error "unknown option: $1"; return 2 ;;
      *) [ -z "$key" ] || { error "deny takes one bucket key"; return 2; }; key="$1"; shift ;;
    esac
  done
  [ -n "$key" ] || { error "deny needs a robot_data key (for example swr-test)"; return 2; }
  [[ "$key" =~ ^[A-Za-z0-9_-]+$ && "$prof" =~ ^[A-Za-z0-9_-]+$ ]] || { error "key and profile: letters, digits, _ and - only"; return 2; }
  need_repo || return 1
  prv_test -f "$RUN_CONFIG" || { error "deny: $RUN_CONFIG is not installed yet"; return 1; }
  grep -qx "\[robot_data\.$key\][[:space:]]*" <<<"$(prv_read "$RUN_CONFIG")" || { error "deny: $RUN_CONFIG has no [robot_data.$key] table"; return 1; }
  grep -qxF -- "$prof" <<<"$(sync_profiles)" || { error "deny: profile $prof is not one of the sync config's profiles"; return 1; }
  own="$(awk -v mode=map -f "$SCRIPT_DIR/sync-profiles.awk" "$CATALOG_REPO/$SYNC_CONFIG" | sed -n "s/^robot_data:$key=//p")"
  [ "$prof" != "$own" ] || { error "deny: $prof is the bucket's own profile"; return 1; }
  set_profiles "robot_data:$key=$prof"; rc=$?
  case "$rc" in
    0) warn "deny: robot_data:$key now uses profile $prof (created; backup $SET_BACKUP); run, then ./$PROG_NAME allow" ;;
    3) log "deny: robot_data:$key: already uses profile $prof" ;;
    *) return 1 ;;
  esac
}

cmd_allow() { # puts the repo's robot_data profiles back in the installed config
  local want rc
  [ "$#" -eq 0 ] || { error "allow takes no options"; return 2; }
  need_repo || return 1
  prv_test -f "$RUN_CONFIG" || { error "allow: $RUN_CONFIG is not installed yet"; return 1; }
  want="$(awk -v mode=map -f "$SCRIPT_DIR/sync-profiles.awk" "$CATALOG_REPO/$SYNC_CONFIG" | grep '^robot_data:')"
  [ -n "$want" ] || { error "allow: no robot_data profiles in $CATALOG_REPO/$SYNC_CONFIG"; return 1; }
  set_profiles "$want"; rc=$?
  case "$rc" in
    0) log "allow: robot_data profiles restored from the repository config (created; backup $SET_BACKUP)" ;;
    3) log "allow: robot_data profiles already as in the repository config" ;;
    *) return 1 ;;
  esac
}