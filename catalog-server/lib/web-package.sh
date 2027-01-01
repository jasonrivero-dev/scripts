# shellcheck shell=bash
# Builds the web test app's .deb for the catalog host (part of cat-ctl.sh build --deb); needs lib/web-conf.sh.

[ -n "${SCRIPT_DIR:-}" ] || { echo "lib/web-package.sh must be sourced from cat-ctl.sh" >&2; return 1 2>/dev/null || exit 1; }

WEB_DIR="$SCRIPT_DIR/web-test"
WEB_LIMIT_KEYS=(PROXY_BODY_MAX_BYTES PROXY_SEARCH_BODY_MAX_BYTES API_TIMEOUT_SECONDS)
WEB_SOURCES=(server/bin server/lib server/pubspec.yaml server/pubspec.lock app/lib app/web app/pubspec.yaml app/pubspec.lock package web-test.conf)
WEB_HASH_CHARS=12
WEB_VERSION_FORM='^[0-9]+\.[0-9]+\.[0-9]+(-rc[1-9][0-9]*)?$'

web_version() { # base version plus a hash of every source, so a changed app always has another version
  local hash
  hash="$(cd "$WEB_DIR" && find "${WEB_SOURCES[@]}" -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum)" || return 1
  # Debian sorts 1.1.0~rc1 before 1.1.0, but 1.1.0-rc1 after it.
  printf '%s+%s' "${WEB_BASE_VERSION/-rc/\~rc}" "${hash:0:$WEB_HASH_CHARS}"
}

web_render() { # template target mode: replaces @KEY@; a name left over is an error
  local k args=()
  for k in "${WEB_KEYS[@]}" "${WEB_LIMIT_KEYS[@]}" VERSION ARCH; do args+=(-e "s|@$k@|${!k}|g"); done
  sed "${args[@]}" "$1" >"$2" && chmod "$3" "$2" || return 1
  ! grep -qE '@[A-Z_]+@' "$2" || { error "web package: $(basename "$1") names an unknown setting"; return 1; }
}

web_tree() { # $1 = package root: the files of the package
  local root="$1" s
  mkdir -p "$root/DEBIAN" "$root$WEB_OPT_DIR" "$root/usr/lib/systemd/system" || return 1
  web_render "$WEB_DIR/package/unit.in" "$root/usr/lib/systemd/system/$WEB_UNIT" 644 || return 1
  web_render "$WEB_DIR/package/debian/control.in" "$root/DEBIAN/control" 644 || return 1
  for s in postinst prerm postrm; do
    web_render "$WEB_DIR/package/debian/$s.in" "$root/DEBIAN/$s" 755 && sh -n "$root/DEBIAN/$s" || return 1
  done
  (cd "$WEB_DIR/server" && dart compile exe bin/server.dart -o "$root$WEB_OPT_DIR/server" >/dev/null) || { error "web package: dart compile failed"; return 1; }
  cp -R "$WEB_DIR/app/build/web" "$root$WEB_OPT_DIR/web" || return 1
  chmod -R u=rwX,go=rX "$root/opt" "$root/usr" "$root/DEBIAN" && chmod 755 "$root$WEB_OPT_DIR/server"
}

check_web_tree() { # no file named like a key, token or env file, and no key text outside the program
  local root="$1" f w bad=0
  while IFS= read -r f; do
    for w in "${SERVER_DENY_NAMES[@]}"; do
      case "$(basename "$f")" in $w) error "web package: file name $(basename "$f") matches the denied pattern $w"; bad=1 ;; esac
    done
  done < <(find "$root" -type f)
  ! grep -rqI -e 'PRIVATE KEY' -e 'postgres://' "$root" || { error "web package: a file holds a key or a database address"; bad=1; }
  [ -f "$root$WEB_OPT_DIR/web/index.html" ] || { error "web package: the page is missing"; bad=1; }
  return "$bad"
}

build_web_package() {
  local VERSION ARCH deb root k old
  load_web_conf
  [[ "$WEB_BASE_VERSION" =~ $WEB_VERSION_FORM ]] || { error "web package: WEB_BASE_VERSION must be like 1.1.0 or 1.1.0-rc1"; return 1; }
  VERSION="$(web_version)" && ARCH="$(dpkg --print-architecture)" || { error "web package: cannot work out the version"; return 1; }
  deb="$SCRIPT_DIR/$WEB_DEB_DIR/${WEB_PACKAGE_NAME}_${VERSION}_$ARCH.deb"
  if [ -f "$deb" ]; then log "package: already built $deb"; return 0; fi
  for k in "${WEB_LIMIT_KEYS[@]}"; do
    printf -v "$k" '%s' "$(sed -n "s/^$k=//p" "$WEB_DIR/web-test.conf")"
    [[ "${!k}" =~ ^[0-9]+$ ]] || { error "web package: $k is missing from web-test.conf"; return 1; }
  done
  "$WEB_DIR/web-test.sh" build || { error "web package: the page was not built"; return 1; }
  root="$(mktemp -d)"; TMPFILES+=("$root"); chmod 755 "$root"
  web_tree "$root" && check_web_tree "$root" || return 1
  mkdir -p "$SCRIPT_DIR/$WEB_DEB_DIR"
  dpkg-deb --root-owner-group --build "$root" "$deb.tmp" >/dev/null || { rm -f "$deb.tmp"; error "web package: dpkg-deb failed"; return 1; }
  for old in "$SCRIPT_DIR/$WEB_DEB_DIR/${WEB_PACKAGE_NAME}"_*.deb; do rm -f "$old"; done
  mv "$deb.tmp" "$deb" && log "package: $deb (created)"
}
