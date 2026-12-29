# shellcheck shell=bash
# Cargo workspace build, .deb packaging, verification & apt installation.

[ -n "${SCRIPT_DIR:-}" ] || { echo "lib/package.sh must be sourced from cat-ctl.sh" >&2; return 1 2>/dev/null || exit 1; }

pkg_deb() { # newest built .deb of the package named $1
  ls -t "$CATALOG_REPO/$DEB_DIR/$1"_*.deb 2>/dev/null | head -1
}

install_package() { # $1 package, $2 built binary (relative to the repository), $3 installed binary; reinstalls when the binary or another packaged file differs
  local name="$1" deb want have built installed reinst=()
  deb="$(pkg_deb "$name")"
  [ -n "$deb" ] || { error "install: no $name package in $CATALOG_REPO/$DEB_DIR (run: $PROG_NAME build --deb)"; return 1; }
  want="$(dpkg-deb -f "$deb" Version 2>/dev/null)" || { error "install: cannot read $deb"; return 1; }
  have="$(dpkg-query -W -f='${Version}' "$name" 2>/dev/null)"
  if [ "$have" = "$want" ]; then
    built="$(sha256sum "$CATALOG_REPO/$2" 2>/dev/null | cut -d' ' -f1)"; installed="$(sha256sum "$3" 2>/dev/null | cut -d' ' -f1)"
    if [ -n "$built" ] && [ "$built" = "$installed" ] && same_content "$name" "$deb"; then log "package: already installed ($name $have)"; return 0; fi
    reinst=(--reinstall)
  fi
  need_sudo || return 1
  "${SUDO[@]}" apt-get -o "DPkg::Lock::Timeout=$DPKG_LOCK_WAIT_SECONDS" install -y ${reinst[@]+"${reinst[@]}"} "$deb" >/dev/null || { error "install: apt-get install failed for $deb"; return 1; }
  [ "$(dpkg-query -W -f='${Version}' "$name" 2>/dev/null)" = "$want" ] || { error "install: $name $want is not installed after the install"; return 1; }
  log "package: installed $name $want (created)"
}

deb_files() { # "<octal mode> <path>" per entry of the package that is not a directory
  dpkg-deb -c "$1" 2>/dev/null | awk '$1 !~ /^d/ {
    m = substr($1, 2); o = ""
    if (m ~ /[sStT]/) { o = "special" } else {
      for (i = 0; i < 3; i++) { v = 0; t = substr(m, i * 3 + 1, 3)
        if (substr(t, 1, 1) == "r") v += 4; if (substr(t, 2, 1) == "w") v += 2; if (substr(t, 3, 1) == "x") v += 1
        o = o v } }
    p = $6; sub(/^\./, "", p); print o, p }' | sort
}

check_server_package() { # content of the built server package: files and modes, maintainer scripts, no key, token or database URL
  local deb="$1" want got s w t f rel bin e ex ok=0
  want="$(printf '%s\n' "${SERVER_FILES[@]}" | tr '|' ' ' | sort)"
  got="$(deb_files "$deb")"
  if [ "$got" = "$want" ]; then log "package content: files and modes match ($(wc -l <<<"$want" | tr -d ' ') files)"
  else error "package content: files differ from SERVER_DEB_FILE (modes and paths); wanted:"$'\n'"$want"$'\n'"found:"$'\n'"$got"; ok=1; fi
  t="$(mktemp -d)"; TMPFILES+=("$t")
  mkdir -p "$t/x" "$t/c"
  dpkg-deb -x "$deb" "$t/x" 2>/dev/null && dpkg-deb -e "$deb" "$t/c" 2>/dev/null || { error "package content: cannot unpack $deb"; return 1; }
  for s in $SERVER_DEB_SCRIPTS; do
    if [ ! -s "$t/c/$s" ]; then error "package content: no maintainer script $s"; ok=1
    elif ! sh -n "$t/c/$s" 2>/dev/null; then error "package content: sh -n fails on $s"; ok=1
    else log "package content: $s present, sh -n passes"; fi
  done
  bin="${SERVER_FILES[0]#*|}"
  while IFS= read -r f; do
    for w in "${SERVER_DENY_NAMES[@]}"; do
      case "$(basename "$f")" in $w) error "package content: file name $(basename "$f") matches the denied pattern $w"; ok=1 ;; esac
    done
    rel="${f#"$t/x"}"
    [ "$rel" != "$bin" ] || continue
    for w in "${SERVER_DENY_TEXTS[@]}"; do
      ex=0
      for e in ${SERVER_DENY_EXEMPTS[@]+"${SERVER_DENY_EXEMPTS[@]}"}; do
        case "$rel" in ${e%%|*}) [ "${e#*|}" != "$w" ] || ex=1 ;; esac
      done
      [ "$ex" -eq 0 ] || continue
      ! grep -qIF -- "$w" "$f" || { error "package content: $(basename "$f") holds the denied text '$w'"; ok=1; }
    done
  done < <(find "$t/x" "$t/c" -type f)
  [ "$ok" -ne 0 ] || log "package content: no denied file name or text"
  return "$ok"
}

cmd_build() {
  local deb=0 before after bin
  while [ "$#" -gt 0 ]; do case "$1" in --deb) deb=1; shift ;; *) error "build: unknown option $1"; return 2 ;; esac; done
  need_repo || return 1
  bin="$CATALOG_REPO/$SYNC_BINARY"
  before="$(stat -c %Y "$bin" 2>/dev/null || echo none)"
  (cd "$CATALOG_REPO" && clean_env cargo build --workspace --release) || { error "build failed"; return 1; }
  after="$(stat -c %Y "$bin" 2>/dev/null || echo none)"
  [ -f "$bin" ] || { error "build finished but $bin is missing"; return 1; }
  if [ "$before" = "$after" ]; then log "binary: already up to date ($bin)"; else log "binary: built ($bin)"; fi
  [ "$deb" -eq 1 ] || return 0
  (cd "$CATALOG_REPO" && clean_env cargo deb -p "$DEB_PACKAGE") || { error "cargo deb failed for $DEB_PACKAGE"; return 1; }
  (cd "$CATALOG_REPO" && clean_env cargo deb -p "$SERVER_DEB_PACKAGE") || { error "cargo deb failed for $SERVER_DEB_PACKAGE"; return 1; }
  log "package: $(pkg_deb "$PACKAGE_NAME")"
  log "package: $(pkg_deb "$SERVER_PACKAGE_NAME")"
  check_server_package "$(pkg_deb "$SERVER_PACKAGE_NAME")" || return 1
  build_web_package
}

cmd_deploy() { # build --deb, then the host script's install for the chosen env; stops when the build or its content check fails
  local env_args=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --env) [ "$#" -ge 2 ] || { error "deploy: --env needs a name"; return 2; }; env_args=(--env "$2"); shift 2 ;;
      *) error "deploy: unknown option $1"; return 2 ;;
    esac
  done
  cmd_build --deb || { error "deploy: build failed, nothing was installed on the host"; return 1; }
  "$SCRIPT_DIR/$HOST_SCRIPT" ${env_args[@]+"${env_args[@]}"} install
}

cmd_install() { # installs the newest built package of each kind
  need_repo || return 1
  local failed=0
  install_package "$PACKAGE_NAME" "$SYNC_BINARY" "$RUN_BINARY" || failed=1
  install_package "$SERVER_PACKAGE_NAME" "$SERVER_BINARY" "$SERVER_RUN_BINARY" || failed=1
  return "$failed"
}