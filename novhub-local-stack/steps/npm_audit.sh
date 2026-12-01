NPM_AUDIT_TIMEOUT_S=30
NPM_AUDIT_ACCEPTED_FILE="$NOVHUB_ROOT/npm-audit-accepted.txt"
NPM_AUDIT_PERF_DIR="$NOVHUB_ROOT/.cache/perf-tools"

# Reads npm's JSON on stdin; prints "ok|<counts>|<clean 0/1>" or "unknown|<reason>".
_NPM_AUDIT_SUMMARIZE_PY='
import json, sys
accepted = set()
try:
    for line in open(sys.argv[1]):
        line = line.split("#")[0].strip()
        if line:
            accepted.add(line.split()[0])
except FileNotFoundError:
    pass
try:
    data = json.load(sys.stdin)
except ValueError:
    print("unknown|npm audit returned no JSON"); sys.exit(0)
if "vulnerabilities" not in data:
    print("unknown|" + str(data.get("error", {}).get("summary", "no audit data"))); sys.exit(0)
found = {}
for vuln in data["vulnerabilities"].values():
    for via in vuln.get("via", []):
        if isinstance(via, dict) and via.get("url"):
            found[via["url"].rsplit("/", 1)[-1]] = via.get("severity", "unknown")
counts = {"critical": 0, "high": 0, "moderate": 0, "low": 0}
skipped = 0
for ghsa, sev in found.items():
    if ghsa in accepted:
        skipped += 1
    else:
        counts[sev] = counts.get(sev, 0) + 1
clean = 1 if sum(counts.values()) == 0 else 0
text = ", ".join("%s %d" % (k, v) for k, v in counts.items()) + "; accepted %d" % skipped
print("ok|%s|%d" % (text, clean))
'

# Read-only: never installs, fixes or edits anything. Reports advisories across all
# dependencies, since the dev servers run the dev dependencies too.
_npm_audit_one() {
  local label="$1" dir="$2" json result status rest
  if [ ! -f "$dir/package.json" ]; then
    log "npm audit $label: skipped (no package.json in $dir)"
    return 0
  fi
  json="$(cd "$dir" && timeout "$NPM_AUDIT_TIMEOUT_S" npm audit --json 2>/dev/null)" || true
  result="$(printf '%s' "$json" | python3 -c "$_NPM_AUDIT_SUMMARIZE_PY" "$NPM_AUDIT_ACCEPTED_FILE")"
  status="${result%%|*}"
  rest="${result#*|}"
  if [ "$status" = "unknown" ]; then
    warn "npm audit $label: unknown ($rest)"
  elif [ "${rest##*|}" = "1" ]; then
    log "npm audit $label: no open advisories (${rest%|*})"
  else
    warn "npm audit $label: open advisories - ${rest%|*}"
  fi
  return 0
}

npm_audit_report() {
  _npm_audit_one NovApi "$NOVAPI_REPO"
  _npm_audit_one NovApp "$NOVAPP_REPO"
  _npm_audit_one perf-tools "$NPM_AUDIT_PERF_DIR"
  return 0
}
