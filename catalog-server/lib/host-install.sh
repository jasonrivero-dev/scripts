# shellcheck shell=bash
# install of catalog-host.sh: uploads both packages and the token public key, installs them, writes the profile file and the sync config profiles, runs the packaged installer.

install_inputs() { # sets SYNC_DEB, SERVER_DEB, TOKEN_KEY, SYNC_WANT; every local input is checked before the first remote call
  local key="$STATE_DIR/$PUBLIC_KEY_STATE" p
  SYNC_DEB="$(local_deb "$PACKAGE_NAME")"; SERVER_DEB="$(local_deb "$SERVER_PACKAGE_NAME")"
  for p in "$PACKAGE_NAME:$SYNC_DEB" "$SERVER_PACKAGE_NAME:$SERVER_DEB"; do
    [ -n "${p#*:}" ] || { error "install: no ${p%%:*} package in $CATALOG_REPO/$DEB_DIR; build it with: ./cat-ctl.sh build --deb"; return 1; }
  done
  [ -s "$key" ] || { error "install: token public key $key is missing or empty"; return 1; }
  ! grep -q 'PRIVATE KEY' "$key" || { error "install: $key holds a private key; only the public key goes to a host"; return 1; }
  TOKEN_KEY="$key"
  check_sync_inputs
}

profile_text() { # the profile file text from the PROFILE rows of the selected env; no secret in it
  local i
  for i in "${!PROFILE_NAMES[@]}"; do
    printf '[profile %s]\nrole_arn = %s\ncredential_source = Ec2InstanceMetadata\nregion = %s\n\n' "${PROFILE_NAMES[$i]}" "${PROFILE_ARNS[$i]}" "$H_REGION"
  done
}

write_profile_file() { # $1 = remote work dir; replaces the profile file only when its content differs
  local local_file dir stamp
  local_file="$(mktemp)"; TMPLOCAL+=("$local_file")
  profile_text >"$local_file"
  host_transport put "$local_file" "$1/profiles" || { error "install: upload of the profile file failed"; return 1; }
  if rq_ok sudo -n cmp -s "$1/profiles" "$PROFILE_FILE"; then log "profile file: already $PROFILE_FILE"; return 0; fi
  dir="$(dirname "$PROFILE_FILE")"
  rq sudo -n install -d -o "$SERVICE_USER" -g "$SERVICE_GROUP" -m "$PROFILE_DIR_MODE" "$dir" || { error "install: cannot create $dir"; return 1; }
  if rq_ok sudo -n test -f "$PROFILE_FILE"; then
    stamp="$(date -u +%Y%m%dT%H%M%SZ)"
    rq sudo -n cp -p "$PROFILE_FILE" "$PROFILE_FILE.bak-$stamp" || { error "install: backup of $PROFILE_FILE failed"; return 1; }
  fi
  rq sudo -n install -o "$SERVICE_USER" -g "$SERVICE_GROUP" -m "$PROFILE_FILE_MODE" "$1/profiles" "$PROFILE_FILE" || { error "install: cannot write $PROFILE_FILE"; return 1; }
  log "profile file: created $PROFILE_FILE"
}

install_packages() { # $1 = remote work dir; uploads and installs the packages whose version differs from the host
  local name deb want have debs=() i
  for name in "$PACKAGE_NAME" "$SERVER_PACKAGE_NAME"; do
    if [ "$name" = "$PACKAGE_NAME" ]; then deb="$SYNC_DEB"; else deb="$SERVER_DEB"; fi
    want="$(dpkg-deb -f "$deb" Version 2>/dev/null)"
    have="$(rq dpkg-query -W -f='${Version}' "$name" 2>/dev/null)"
    if [ -n "$want" ] && [ "$have" = "$want" ]; then log "package $name: already installed $have"; continue; fi
    host_transport put "$deb" "$1/$(basename "$deb")" || { error "install: upload of $(basename "$deb") failed"; return 1; }
    debs+=("$1/$(basename "$deb")"); INSTALL_NAMES+=("$name"); INSTALL_VERSIONS+=("$want")
  done
  [ "${#debs[@]}" -gt 0 ] || return 0
  dpkg_wait rq sudo -n dpkg -i "${debs[@]}" || { error "install: dpkg -i failed"; return 1; }
  for i in "${!INSTALL_NAMES[@]}"; do
    have="$(rq dpkg-query -W -f='${Version}' "${INSTALL_NAMES[$i]}" 2>/dev/null)"
    [ "$have" = "${INSTALL_VERSIONS[$i]}" ] || { error "install: ${INSTALL_NAMES[$i]} ${INSTALL_VERSIONS[$i]} is not installed after dpkg -i"; return 1; }
    log "package ${INSTALL_NAMES[$i]}: installed $have (created)"
  done
}

install_steps() { # $1 = remote work dir; returns the installer's exit code once it ran
  host_transport put "$TOKEN_KEY" "$1/token.pub" || { error "install: upload of the token public key failed"; return "$EXIT_FAIL"; }
  install_packages "$1" || return "$EXIT_FAIL"
  write_profile_file "$1" || return "$EXIT_FAIL"
  write_sync_profiles "$1" || return "$EXIT_FAIL"
  rq sudo -n "$INSTALLER" --token-public-key "$1/token.pub"
}

cmd_install() {
  local work rc
  INSTALL_NAMES=(); INSTALL_VERSIONS=(); TMPLOCAL=()
  install_inputs || return "$EXIT_FAIL"
  reachable install || return "$EXIT_FAIL"
  work="$(rq mktemp -d -t "$REMOTE_TMP_PREFIX.XXXXXX")" && [ -n "$work" ] || { error "install: cannot make a work directory on the host"; return "$EXIT_FAIL"; }
  install_steps "$work"; rc=$?
  rq rm -rf "$work"
  [ "${#TMPLOCAL[@]}" -eq 0 ] || rm -f "${TMPLOCAL[@]}"
  return "$rc"
}

check_profile_credentials() { # every profile of the env must give credentials to the service user; all are checked
  local i name why
  rq_ok command -v aws || { error "config: aws CLI not found on the host; run the aws-cli command first"; return 1; }
  for i in "${!PROFILE_NAMES[@]}"; do
    name="${PROFILE_NAMES[$i]}"
    if why="$(service_aws sts get-caller-identity --profile "$name")"; then
      item_ok "profile $name gives credentials"
    else item_fail "profile $name gives no credentials: $why"; fi
  done
  [ "$FAILED" -eq 0 ]
}

cmd_config() {
  local work rc=0
  TMPLOCAL=()
  reachable config || return "$EXIT_FAIL"
  work="$(rq mktemp -d -t "$REMOTE_TMP_PREFIX.XXXXXX")" && [ -n "$work" ] || { error "config: cannot make a work directory on the host"; return "$EXIT_FAIL"; }
  { write_profile_file "$work" && check_profile_credentials; } || rc=$EXIT_FAIL
  rq rm -rf "$work"
  [ "${#TMPLOCAL[@]}" -eq 0 ] || rm -f "${TMPLOCAL[@]}"
  return "$rc"
}
