# shellcheck shell=bash
# install of catalog-host.sh, sync config part: adds the ROBOT_DATA buckets and RELEASE_NOTES tables of the environment and the aws_profile lines of the repository config
# to the config on the host.

SYNC_WANT=""

sync_profile_want() { # without the notes tables: a host reads only those of its RELEASE_NOTES rows
  awk -v mode=map -f "$SCRIPT_DIR/sync-profiles.awk" "$CATALOG_REPO/$SYNC_CONFIG" | grep -v '^release_notes:'
}

check_wanted_profiles() { # $1 = lines "id=profile"; every profile must be a PROFILE row of the selected env
  local line p
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    p="${line#*=}"
    [[ " ${PROFILE_NAMES[*]} " == *" $p "* ]] || { error "install: profile $p of $SYNC_CONFIG is not a PROFILE row of $ENV_NAME in $CONF_NAME"; return 1; }
  done <<<"$1"
}

sync_profile_missing() { # $1 = want, $2 = config text; prints the number of aws_profile lines still to add
  awk -v mode=plan -v want="$1" -f "$SCRIPT_DIR/sync-profiles.awk" <<<"$2" | grep -c '^add '
}

check_sync_inputs() { # local checks before the first remote call; sets SYNC_WANT
  [ -f "$CATALOG_REPO/$SYNC_CONFIG" ] || { error "install: $CATALOG_REPO/$SYNC_CONFIG not found"; return 1; }
  SYNC_WANT="$(sync_profile_want)"
  [ -n "$SYNC_WANT" ] || { error "install: no aws_profile lines in $CATALOG_REPO/$SYNC_CONFIG"; return 1; }
  check_wanted_profiles "$SYNC_WANT" && check_robot_rows && check_notes_rows
}

check_robot_rows() { # every ROBOT_DATA row of the selected env is complete and names one of its profiles
  local row env key bucket p
  for row in ${ROBOT_ROWS[@]+"${ROBOT_ROWS[@]}"}; do
    IFS='|' read -r env key bucket p <<<"$row"
    [ "$env" = "$ENV_NAME" ] || continue
    [[ "$key" =~ ^[A-Za-z0-9_-]+$ && "$bucket" =~ ^[a-z0-9][a-z0-9.-]+$ && -n "$p" ]] || { error "install: ROBOT_DATA row $row is not env|key|bucket|profile in $CONF_NAME"; return 1; }
    [[ " ${PROFILE_NAMES[*]} " == *" $p "* ]] || { error "install: profile $p of ROBOT_DATA $key is not a PROFILE row of $ENV_NAME in $CONF_NAME"; return 1; }
  done
}

check_notes_rows() { # every RELEASE_NOTES row of the selected env is complete and names one of its profiles
  local row env key table p
  for row in ${NOTES_ROWS[@]+"${NOTES_ROWS[@]}"}; do
    IFS='|' read -r env key table p <<<"$row"
    [ "$env" = "$ENV_NAME" ] || continue
    [[ "$key" =~ ^[A-Za-z0-9_-]+$ && "$table" =~ ^[A-Za-z0-9_.-]+$ && -n "$p" ]] || { error "install: RELEASE_NOTES row $row is not env|key|table|profile in $CONF_NAME"; return 1; }
    [[ " ${PROFILE_NAMES[*]} " == *" $p "* ]] || { error "install: profile $p of RELEASE_NOTES $key is not a PROFILE row of $ENV_NAME in $CONF_NAME"; return 1; }
  done
}

notes_tables_missing() { # $1 = config text; prints the tables of the RELEASE_NOTES rows whose key and table are not in it
  local row env key table p seen
  seen="$(awk -v mode=plan -f "$SCRIPT_DIR/sync-profiles.awk" <<<"$1")"
  for row in ${NOTES_ROWS[@]+"${NOTES_ROWS[@]}"}; do
    IFS='|' read -r env key table p <<<"$row"
    [ "$env" = "$ENV_NAME" ] || continue
    ! grep -qxF "seen release_notes:$key" <<<"$seen" && ! grep -qE "^table[[:space:]]*=[[:space:]]*\"${table//./\\.}\"" <<<"$1" || continue
    printf '\n[[release_notes]]\nkey = "%s"\ntable = "%s"\naws_profile = "%s"\n' "$key" "$table" "$p"
  done
}

env_has_row() { # $1 = env, then rows; true when a row belongs to the env
  local env="$1" row; shift
  for row in "$@"; do [ "${row%%|*}" != "$env" ] || return 0; done
  return 1
}

robot_tables_missing() { # $1 = config text; prints the tables of the ROBOT_DATA rows whose key and bucket are not in it
  local row env key bucket p
  for row in ${ROBOT_ROWS[@]+"${ROBOT_ROWS[@]}"}; do
    IFS='|' read -r env key bucket p <<<"$row"
    [ "$env" = "$ENV_NAME" ] || continue
    ! grep -qE "^\[robot_data\.$key\]|^bucket[[:space:]]*=[[:space:]]*\"${bucket//./\\.}\"" <<<"$1" || continue
    printf '\n[robot_data.%s]\nbucket = "%s"\naws_profile = "%s"\n' "$key" "$bucket" "$p"
  done
}

write_sync_config() { # $1 = remote work dir; adds the missing bucket and notes tables and aws_profile lines, backup first, every other line stays
  local want="$SYNC_WANT" current tables buckets notes plan differs line add local_file stamp backup
  current="$(rq sudo -n cat "$INSTALLED_CONFIG")" && [ -n "$current" ] || { error "install: cannot read $INSTALLED_CONFIG on the host"; return 1; }
  plan="$(awk -v mode=plan -v want="$want" -f "$SCRIPT_DIR/sync-profiles.awk" <<<"$current")"
  grep -q '^seen ' <<<"$plan" || { error "install: $INSTALLED_CONFIG has no source, artifacts or robot_data table"; return 1; }
  differs="$(printf '%s\n' "$plan" | grep '^differs ')"
  while IFS= read -r line; do
    [ -n "$line" ] && warn "sync config: ${line#differs } (profile on the host, profile in the repository): left as it is"
  done <<<"$differs"
  add="$(printf '%s\n' "$plan" | grep -c '^add ')"
  tables="$(robot_tables_missing "$current"; notes_tables_missing "$current")"
  buckets="$(grep -c '^bucket' <<<"$tables")"; notes="$(grep -c '^table' <<<"$tables")"
  if [ "$buckets" -eq 0 ] && env_has_row "$ENV_NAME" ${ROBOT_ROWS[@]+"${ROBOT_ROWS[@]}"}; then log "sync config: already has the robot data buckets of $ENV_NAME"; fi
  if [ "$notes" -eq 0 ] && env_has_row "$ENV_NAME" ${NOTES_ROWS[@]+"${NOTES_ROWS[@]}"}; then log "sync config: already has the release notes tables of $ENV_NAME"; fi
  if [ "$add" -eq 0 ] && [ -z "$tables" ]; then log "sync config: already has the aws_profile lines $INSTALLED_CONFIG"; return 0; fi
  local_file="$(mktemp)"; TMPLOCAL+=("$local_file")
  awk -v mode=apply -v want="$want" -f "$SCRIPT_DIR/sync-profiles.awk" <<<"$current" >"$local_file"
  [ -z "$tables" ] || printf '%s\n' "$tables" >>"$local_file"
  host_transport put "$local_file" "$1/sync-config.toml" || { error "install: upload of the sync config failed"; return 1; }
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"; backup="$INSTALLED_CONFIG.bak-$stamp"
  rq sudo -n cp -p "$INSTALLED_CONFIG" "$backup" || { error "install: backup of $INSTALLED_CONFIG failed"; return 1; }
  rq sudo -n install -o root -g "$SERVICE_GROUP" -m "$INSTALLED_CONFIG_MODE" "$1/sync-config.toml" "$INSTALLED_CONFIG" || { error "install: cannot write $INSTALLED_CONFIG"; return 1; }
  current="$(rq sudo -n cat "$INSTALLED_CONFIG")"
  [ "$(sync_profile_missing "$want" "$current")" -eq 0 ] || { error "install: aws_profile lines still missing in $INSTALLED_CONFIG after the write"; return 1; }
  [ -z "$(robot_tables_missing "$current"; notes_tables_missing "$current")" ] || { error "install: robot data buckets or notes tables still missing in $INSTALLED_CONFIG after the write"; return 1; }
  [ "$buckets" -eq 0 ] || log "sync config: $buckets robot data bucket(s) added to $INSTALLED_CONFIG (created; backup $backup)"
  [ "$notes" -eq 0 ] || log "sync config: $notes release notes table(s) added to $INSTALLED_CONFIG (created; backup $backup)"
  [ "$add" -gt 0 ] || { log "sync config: already has the aws_profile lines $INSTALLED_CONFIG"; return 0; }
  log "sync config: $add aws_profile line(s) added to $INSTALLED_CONFIG (created; backup $backup)"
}
