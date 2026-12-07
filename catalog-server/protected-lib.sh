# Access to /etc/catalog: files there are root:novarc 0640 in a 0750 directory, and a login that predates the owner's group
# membership cannot read them. Direct access first, sudo when that is refused.

prv() { if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi; }
prv_read() { cat "$1" 2>/dev/null || prv cat "$1" 2>/dev/null; }
prv_test() { test "$1" "$2" 2>/dev/null || prv test "$1" "$2" 2>/dev/null; }
prv_stat() { prv stat -c '%a %U:%G' "$1" 2>/dev/null; }
