# shellcheck shell=bash
# Reads web-test/package/package.conf; shared by cat-ctl.sh and catalog-host.sh.

WEB_CONF="$SCRIPT_DIR/web-test/package/package.conf"
WEB_KEYS=(WEB_PACKAGE_NAME WEB_BASE_VERSION WEB_DEB_DIR WEB_UNIT WEB_USER WEB_OPT_DIR WEB_ETC_DIR WEB_TOKEN_NAME WEB_STATE_DIR
  WEB_HOST_BIND WEB_HOST_PAGE_NAMES WEB_HOST_ENDPOINT_NAME WEB_HOST_API_URL)

load_web_conf() { # sets every WEB_KEYS variable, or exits 1 on a missing or unknown key
  local line key k
  [ -f "$WEB_CONF" ] || { error "missing $WEB_CONF"; exit 1; }
  for k in "${WEB_KEYS[@]}"; do printf -v "$k" '%s' ""; done
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"
    case " ${WEB_KEYS[*]} " in *" $key "*) printf -v "$key" '%s' "${line#*=}" ;; *) error "unknown key in $WEB_CONF: $key"; exit 1 ;; esac
  done <"$WEB_CONF"
  for k in "${WEB_KEYS[@]}"; do [[ "${!k}" =~ ^[A-Za-z0-9./:_,-]+$ ]] || { error "$k is missing or not valid in $WEB_CONF"; exit 1; }; done
  WEB_TOKEN_FILE="$WEB_ETC_DIR/$WEB_TOKEN_NAME"
}

web_deb() { ls -t "$SCRIPT_DIR/$WEB_DEB_DIR/${WEB_PACKAGE_NAME}"_*.deb 2>/dev/null | sed -n 1p; } # the built package, empty when there is none
