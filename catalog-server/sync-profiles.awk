# Reads a catalog-sync.toml. mode=map prints "id=profile" for every source, artifacts, robot_data and release_notes table that has an aws_profile.
# mode=plan / mode=apply compare against `want` (lines "id=profile"): plan prints what would be added or differs, apply prints
# the file with a missing aws_profile line added right after the bucket line (release_notes: the table line). No other line is changed.
# mode=tables prints the complete text of every robot_data or release_notes table whose id is in `want`, each followed by a blank line.
# mode=plan_set / mode=apply_set: the same for every id in `want` whose profile is missing or different; the line is added or replaced.
# mode=plan_prune prints "stale <id>" for every robot_data table whose id is not in `want`; mode=apply_prune prints the file
# with those tables removed whole. No other table, including source and artifacts tables, is touched.
BEGIN {
  n = split(want, w, "\n")
  for (i = 1; i <= n; i++) { p = index(w[i], "="); if (p > 0) wantp[substr(w[i], 1, p - 1)] = substr(w[i], p + 1) }
  n = 0; kind = ""; id = ""; prof = ""; bucketline = 0; profline = 0
}
function val(line,   v) { v = line; sub(/^[^=]*=[ \t]*/, "", v); sub(/[ \t]*#.*$/, "", v); gsub(/^"|"$/, "", v); return v }
function flush(   i, last, add, chg) {
  add = (kind != "" && id != "" && prof == "" && (id in wantp))
  if (mode == "map" && kind != "" && id != "" && prof != "") print id "=" prof
  if (mode == "plan" && kind != "" && id != "") print "seen " id
  if (mode == "plan" && add) print "add " id " " wantp[id]
  if (mode == "plan" && kind != "" && id != "" && prof != "" && (id in wantp) && prof != wantp[id]) print "differs " id " " prof " " wantp[id]
  if (mode == "apply") {
    last = n; while (last > 0 && buf[last] ~ /^[ \t]*$/) last--
    if (add && bucketline == 0) bucketline = last
    for (i = 1; i <= n; i++) {
      print buf[i]
      if (add && i == bucketline) print "aws_profile = \"" wantp[id] "\""
    }
  }
  chg = (kind != "" && id != "" && (id in wantp) && prof != wantp[id])
  if (mode == "plan_set" && chg) print "set " id " " wantp[id]
  if (mode == "apply_set") {
    last = n; while (last > 0 && buf[last] ~ /^[ \t]*$/) last--
    if (profline == 0 && bucketline == 0) bucketline = last
    for (i = 1; i <= n; i++) {
      if (chg && i == profline) print "aws_profile = \"" wantp[id] "\""
      else print buf[i]
      if (chg && profline == 0 && i == bucketline) print "aws_profile = \"" wantp[id] "\""
    }
  }
  if (mode == "tables" && (kind == "robot_data" || kind == "release_notes") && (id in wantp)) {
    last = n; while (last > 0 && (buf[last] ~ /^[ \t]*$/ || buf[last] ~ /^[ \t]*#/)) last--
    for (i = 1; i <= last; i++) print buf[i]
    print ""
  }
  if (mode == "plan_prune" && kind == "robot_data" && id != "" && !(id in wantp)) print "stale " id
  if (mode == "apply_prune" && !(kind == "robot_data" && id != "" && !(id in wantp))) { for (i = 1; i <= n; i++) print buf[i] }
  n = 0; kind = ""; id = ""; prof = ""; bucketline = 0; profline = 0
}
/^\[\[sources\]\]/ { flush(); kind = "source"; buf[++n] = $0; next }
/^\[\[release_notes\]\]/ { flush(); kind = "release_notes"; buf[++n] = $0; next }
/^\[artifacts\.[A-Za-z0-9_-]+\][ \t]*$/ { flush(); kind = "artifacts"; t = $0; sub(/^\[artifacts\./, "", t); sub(/\].*$/, "", t); id = "artifacts:" t; buf[++n] = $0; next }
/^\[robot_data\.[A-Za-z0-9_-]+\][ \t]*$/ { flush(); kind = "robot_data"; t = $0; sub(/^\[robot_data\./, "", t); sub(/\].*$/, "", t); id = "robot_data:" t; buf[++n] = $0; next }
/^\[/ { flush(); buf[++n] = $0; next }
{
  buf[++n] = $0
  if ((kind == "source" || kind == "release_notes") && $0 ~ /^key[ \t]*=/) id = kind ":" val($0)
  if (kind != "" && $0 ~ /^aws_profile[ \t]*=/) { prof = val($0); profline = n }
  if (kind != "" && $0 ~ (kind == "release_notes" ? "^table[ \t]*=" : "^bucket[ \t]*=")) bucketline = n
}
END { flush() }
