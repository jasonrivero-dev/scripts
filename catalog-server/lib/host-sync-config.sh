# shellcheck shell=bash
# install of catalog-host.sh, sync config part: adds the aws_profile lines of the repository config to the config on the host.

SYNC_WANT=""

sync_profile_want() { awk -v mode=map -f "$SCRIPT_DIR/sync-profiles.awk" "$CATALOG_REPO/$SYNC_CONFIG"; }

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
  check_wanted_profiles "$SYNC_WANT"
}

write_sync_profiles() { # $1 = remote work dir; adds the missing aws_profile lines, backup first, every other line stays
  local want="$SYNC_WANT" current plan differs line add local_file stamp backup
  current="$(rq sudo -n cat "$INSTALLED_CONFIG")" && [ -n "$current" ] || { error "install: cannot read $INSTALLED_CONFIG on the host"; return 1; }
  plan="$(awk -v mode=plan -v want="$want" -f "$SCRIPT_DIR/sync-profiles.awk" <<<"$current")"
  grep -q '^seen ' <<<"$plan" || { error "install: $INSTALLED_CONFIG has no source, artifacts or robot_data table"; return 1; }
  differs="$(printf '%s\n' "$plan" | grep '^differs ')"
  while IFS= read -r line; do
    [ -n "$line" ] && warn "sync config: ${line#differs } (profile on the host, profile in the repository): left as it is"
  done <<<"$differs"
  add="$(printf '%s\n' "$plan" | grep -c '^add ')"
  if [ "$add" -eq 0 ]; then log "sync config: already has the aws_profile lines $INSTALLED_CONFIG"; return 0; fi
  local_file="$(mktemp)"; TMPLOCAL+=("$local_file")
  awk -v mode=apply -v want="$want" -f "$SCRIPT_DIR/sync-profiles.awk" <<<"$current" >"$local_file"
  host_transport put "$local_file" "$1/sync-config.toml" || { error "install: upload of the sync config failed"; return 1; }
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"; backup="$INSTALLED_CONFIG.bak-$stamp"
  rq sudo -n cp -p "$INSTALLED_CONFIG" "$backup" || { error "install: backup of $INSTALLED_CONFIG failed"; return 1; }
  rq sudo -n install -o root -g "$SERVICE_GROUP" -m "$INSTALLED_CONFIG_MODE" "$1/sync-config.toml" "$INSTALLED_CONFIG" || { error "install: cannot write $INSTALLED_CONFIG"; return 1; }
  current="$(rq sudo -n cat "$INSTALLED_CONFIG")"
  [ "$(sync_profile_missing "$want" "$current")" -eq 0 ] || { error "install: aws_profile lines still missing in $INSTALLED_CONFIG after the write"; return 1; }
  log "sync config: $add aws_profile line(s) added to $INSTALLED_CONFIG (created; backup $backup)"
}
