# shellcheck shell=bash
# Compares a built .deb with the installed package; shared by cat-ctl.sh and catalog-host.sh.

PACKAGE_SCRIPTS="postinst prerm postrm"

deb_sums() { # "<md5>  <path>" per file of a local .deb, sorted; dpkg writes the same list on the host when it installs
  local dir rc
  dir="$(mktemp -d)" || return 1
  dpkg-deb -x "$1" "$dir" && (cd "$dir" && find . -type f -printf '%P\0' | xargs -0 -r md5sum | LC_ALL=C sort); rc=$?
  rm -rf "$dir"
  return "$rc"
}

# A rebuilt package can keep its version, so the file sums and scripts are compared too.
same_content() { # $1 = package, $2 = local .deb, $3 = function that runs a command where the package is installed (none: here)
  local part
  [ "$(deb_sums "$2")" = "$(${3:-} dpkg-query --control-show "$1" md5sums 2>/dev/null | LC_ALL=C sort)" ] || return 1
  for part in $PACKAGE_SCRIPTS; do
    [ "$(dpkg-deb -I "$2" "$part" 2>/dev/null)" = "$(${3:-} dpkg-query --control-show "$1" "$part" 2>/dev/null)" ] || return 1
  done
}
