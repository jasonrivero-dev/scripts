# Reads a catalog-sync.toml. mode=map prints "id=profile" for every source, artifacts and robot_data table that has an aws_profile.
# mode=plan / mode=apply compare against `want` (lines "id=profile"): plan prints what would be added or differs, apply prints
# the file with a missing aws_profile line added right after the table's bucket line. No other line is changed.
BEGIN {
  n = split(want, w, "\n")
  for (i = 1; i <= n; i++) { p = index(w[i], "="); if (p > 0) wantp[substr(w[i], 1, p - 1)] = substr(w[i], p + 1) }
  n = 0; kind = ""; id = ""; prof = ""; bucketline = 0
}
function val(line,   v) { v = line; sub(/^[^=]*=[ \t]*/, "", v); sub(/[ \t]*#.*$/, "", v); gsub(/^"|"$/, "", v); return v }
function flush(   i, last, add) {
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
  n = 0; kind = ""; id = ""; prof = ""; bucketline = 0
}
/^\[\[sources\]\]/ { flush(); kind = "source"; buf[++n] = $0; next }
/^\[artifacts\.[A-Za-z0-9_-]+\][ \t]*$/ { flush(); kind = "artifacts"; t = $0; sub(/^\[artifacts\./, "", t); sub(/\].*$/, "", t); id = "artifacts:" t; buf[++n] = $0; next }
/^\[robot_data\.[A-Za-z0-9_-]+\][ \t]*$/ { flush(); kind = "robot_data"; t = $0; sub(/^\[robot_data\./, "", t); sub(/\].*$/, "", t); id = "robot_data:" t; buf[++n] = $0; next }
/^\[/ { flush(); buf[++n] = $0; next }
{
  buf[++n] = $0
  if (kind == "source" && $0 ~ /^key[ \t]*=/) id = "source:" val($0)
  if (kind != "" && $0 ~ /^aws_profile[ \t]*=/) prof = val($0)
  if (kind != "" && $0 ~ /^bucket[ \t]*=/) bucketline = n
}
END { flush() }
