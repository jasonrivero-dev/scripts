# Files in /etc/novarc/catalog are 0640, readable by the group novarc or, for the two server files, by the server account only.
# Direct access first, sudo when that is refused.

prv() { if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi; }
prv_read() { cat "$1" 2>/dev/null || prv cat "$1" 2>/dev/null; }
prv_test() { test "$1" "$2" 2>/dev/null || prv test "$1" "$2" 2>/dev/null; }
prv_stat() { prv stat -c '%a %U:%G' "$1" 2>/dev/null; }
