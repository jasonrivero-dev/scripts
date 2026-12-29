#!/usr/bin/env bash
# Tests s3-discover.sh with a fake aws on PATH in a temporary copy of the tree. Never calls real AWS.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
mkdir -p "$TMP/repo/lib" "$TMP/repo/novhub-local-stack" "$TMP/bin" "$TMP/fake"
cp "$SRC/../lib/dev-log-lib" "$TMP/repo/lib/"
cp "$SRC/s3-discover.sh" "$TMP/repo/novhub-local-stack/"
cat >"$TMP/repo/novhub-local-stack/aws-profiles.conf" <<'C'
PROFILE=p-one|111111111111|AdministratorAccess
PROFILE=p-two|222222222222|AdministratorAccess
C
cat >"$TMP/repo/novhub-local-stack/s3-discovery.conf" <<'C'
DATA_BUCKET_PREFIXES=acme-data-
ARTIFACT_BUCKET_NAMES=acme-artifacts
KEYWORDS=bundle,ota
FOLDER_KEYWORDS=software,bundle
HEALTH_FOLDER=Health
MAX_PREFIXES=2
MAX_OBJECTS=5
SCAN_MAX_KEYS=100
GET_MAX_BYTES=1048576
GET_SCREEN_LINES=40
NAMED_ROBOTS=R-1
DYNAMO_PROFILE=p-one
DYNAMO_TABLES=tab-hash,tab-range
DYNAMO_MAX_ITEMS=2
C
FAKE="$TMP/fake"; export FAKE
cat >"$TMP/bin/aws" <<'SHIM'
#!/usr/bin/env bash
echo "$*" >>"$FAKE/calls.log"
args="$*"; prof=""; prefix=""; tok=""; key=""; out=""
content_of() { case "$1" in
  a.json) seq 1 50 | sed 's/^/line /' ;;
  z.json.gz) printf 'alpha\nbeta\ngamma\n' | gzip -c ;;
  bin.dat) printf 'ab\000cd\n' ;;
  *) return 1 ;; esac; }
etag_of() { case "$1" in a.json) echo '"e1"' ;; *) echo '"e2"' ;; esac; }
set -- "$@"; while [ "$#" -gt 0 ]; do case "$1" in --profile) prof="$2" ;; --prefix) prefix="$2" ;; --continuation-token) tok="$2" ;; --key) key="$2"; out="$3" ;; esac; shift; done
case "$args" in
  "sts get-caller-identity"*) [ "$prof" = p-two ] && { echo "Token expired" >&2; exit 255; }; echo 111111111111 ;;
  "s3api list-buckets"*) [ "$prof" = p-two ] && { echo "AccessDenied" >&2; exit 254; }; printf 'acme-data-prod\tacme-artifacts\tplain-bucket\tmy-bundle-store\n' ;;
  "s3api list-objects-v2"*)
    case "$args" in *--no-paginate*) ;; *) echo "list without --no-paginate" >&2; exit 98 ;; esac
    case "$args" in
      *--delimiter*) case "$prefix" in
          "") echo '{"CommonPrefixes":[{"Prefix":"R-1/"},{"Prefix":"R-2/"},{"Prefix":"R-3/"}]}' ;;
          "R-1/") echo '{"CommonPrefixes":[{"Prefix":"R-1/Health/"},{"Prefix":"R-1/software-logs/"}]}' ;;
          "R-1/software-logs/") echo '{"CommonPrefixes":[{"Prefix":"R-1/software-logs/a/"}]}' ;;
          "R-1/Health/") echo '{"CommonPrefixes":[{"Prefix":"R-1/Health/sub/"}]}' ;;
          *) echo '{"KeyCount":0}' ;; esac ;;
      *) case "$prefix:$tok" in
          "R-1/Health/:") echo '{"Contents":[{"Key":"R-1/Health/log1","Size":1,"LastModified":"2026-01-01T00:00:00+00:00"},{"Key":"R-1/Health/log2","Size":2,"LastModified":"2026-01-02T00:00:00+00:00"}],"IsTruncated":true,"NextContinuationToken":"t1"}' ;;
          "R-1/Health/:t1") echo '{"Contents":[{"Key":"R-1/Health/software_version.json","Size":120,"LastModified":"2026-01-03T00:00:00+00:00"}],"IsTruncated":false}' ;;
          *) echo '{"KeyCount":0}' ;; esac ;;
    esac ;;
  "s3api head-object"*)
    if [ "$key" = big.bin ]; then echo '{"ContentLength":5000000,"ETag":"\"e3\""}'; exit 0; fi
    sz="$(content_of "$key" | wc -c)"; [ "$sz" -gt 0 ] || { echo "An error occurred (404) when calling the HeadObject operation: Not Found" >&2; exit 254; }
    echo "{\"ContentLength\":$sz,\"ETag\":$(etag_of "$key" | sed 's/"/\\"/g; s/^/"/; s/$/"/')}" ;;
  "s3api get-object"*) content_of "$key" >"$out" || exit 254; echo '{}' ;;
  "dynamodb list-tables"*) case "$prof" in p-two) echo "Token expired" >&2; exit 255 ;; *) printf 'tab-hash\ttab-range\n' ;; esac ;;
  "dynamodb describe-table"*)
    case "$args" in
      *tab-hash*) echo '{"Table":{"KeySchema":[{"AttributeName":"repo-name","KeyType":"HASH"}],"ItemCount":42,"TableStatus":"ACTIVE"}}' ;;
      *) echo '{"Table":{"KeySchema":[{"AttributeName":"software-name","KeyType":"HASH"},{"AttributeName":"utc","KeyType":"RANGE"}],"ItemCount":7,"TableStatus":"ACTIVE"}}' ;;
    esac ;;
  "dynamodb scan"*) echo '{"Items":[{"repo-name":{"S":"Luna"},"version":{"S":"1.2"},"s3_uri":{"S":"s3://b/k"},"commit_sha":{"S":"abc"}}],"Count":1}' ;;
  *) echo "unexpected: $args" >&2; exit 99 ;;
esac
SHIM
chmod +x "$TMP/bin/aws"; export PATH="$TMP/bin:$PATH"
S="$TMP/repo/novhub-local-stack/s3-discover.sh"
run() { bash "$S" "$@" >"$TMP/out" 2>&1; RC=$?; }

run accounts
check "accounts: ok row" has "ok" "$TMP/out"
check "accounts: expired reported" has "not logged in: Token expired" "$TMP/out"
check "accounts: exit 1 when one fails" test "$RC" -eq 1

run buckets
check "buckets: data mark" grep -qE 'acme-data-prod +MATCH-data' "$TMP/out"
check "buckets: artifacts mark" grep -qE 'acme-artifacts +MATCH-artifacts' "$TMP/out"
check "buckets: keyword mark" grep -qE 'my-bundle-store +MATCH-keyword' "$TMP/out"
check "buckets: plain" grep -qE 'plain-bucket +-' "$TMP/out"
check "buckets: denied profile reported" has "denied or not logged in" "$TMP/out"
check "buckets: exit 1 when a call failed" test "$RC" -eq 1
TSV="$TMP/repo/novhub-local-stack/.state/s3-discovery/buckets.tsv"
check "buckets: tsv mode 600" test "$(stat -c %a "$TSV")" = 600
check "buckets: dir mode 700" test "$(stat -c %a "$(dirname "$TSV")")" = 700
check "buckets: tsv rows" test "$(wc -l <"$TSV")" -eq 4

run buckets --only p-one
check "buckets --only: success exit" test "$RC" -eq 0

run prefixes --profile p-one --bucket acme-data-prod
check "prefixes: exit 0" test "$RC" -eq 0
check "prefixes: top-level truncated explicitly" has "TRUNCATED: stopped at the limit of 2 entries" "$TMP/out"
check "prefixes: health object found past page 1" has "R-1/Health/software_version.json" "$TMP/out"
check "prefixes: keyword folder entered" has "KEYWORD-MATCH folder R-1/software-logs/" "$TMP/out"
check "prefixes: one level inside" has "R-1/software-logs/a/" "$TMP/out"
check "prefixes: no stray None" hasnt "None" "$TMP/out"

run prefixes --profile p-one --bucket acme-data-prod --robot R-1 --name-contains software_version
check "prefixes name filter: only the match" hasnt "R-1/Health/log1" "$TMP/out"
check "prefixes name filter: match present" has "software_version.json	120" "$TMP/out"
check "prefixes name filter: complete" has "complete: 1 entries (3 scanned)" "$TMP/out"

run_clean() { : >"$FAKE/calls.log"; run "$@"; }
run_clean prefixes --profile p-one --bucket acme-artifacts
check "prefixes non-data bucket: probes skipped" has "robot probes skipped" "$TMP/out"
check "prefixes non-data bucket: no robot call" hasnt "R-1/Health" "$FAKE/calls.log"
run prefixes --profile p-one --bucket acme-artifacts --robot R-1
check "prefixes forced robot: probed" has "robot R-1: objects" "$TMP/out"

run prefixes --profile p-one --bucket acme-data-prod --robot R-9
check "prefixes empty robot: complete 0" has "complete: 0 entries" "$TMP/out"

run list --profile p-one --bucket acme-data-prod --prefix R-1/Health/ --max 2
check "list flat: truncated explicitly" has "TRUNCATED: stopped at the limit of 2 entries" "$TMP/out"
check "list flat: first key printed" has "R-1/Health/log1" "$TMP/out"
check "list flat: exit 0" test "$RC" -eq 0
run list --profile p-one --bucket acme-data-prod --prefix R-1/Health/
check "list flat: complete with all 3" has "complete: 3 entries (3 scanned)" "$TMP/out"
run list --profile p-one --bucket acme-data-prod --prefix R-9/ --prefix R-1/ --depth 2
check "list repeated prefix: both listed" has "list s3://acme-data-prod/R-9/" "$TMP/out"
check "list depth 2: nested folder shown" has "R-1/software-logs/a/" "$TMP/out"
check "list depth 2: health subfolder shown" has "R-1/Health/sub/" "$TMP/out"
run list --profile p-one --bucket acme-data-prod --prefix R-1/ --delimiter
check "list delimiter: one level only" hasnt "R-1/software-logs/a/" "$TMP/out"
run list --profile p-one --bucket acme-data-prod --prefix R-1/Health/ --name-contains SOFTWARE
check "list name-contains case-insensitive" has "software_version.json" "$TMP/out"
check "list: no stray None" hasnt "None" "$TMP/out"
sed -i 's/^SCAN_MAX_KEYS=100/SCAN_MAX_KEYS=2/' "$TMP/repo/novhub-local-stack/s3-discovery.conf"
run list --profile p-one --bucket acme-data-prod --prefix R-1/Health/ --name-contains nothing
check "list scan cap: TRUNCATED scanned" has "TRUNCATED: scanned 2 keys (SCAN_MAX_KEYS=2)" "$TMP/out"
sed -i 's/^SCAN_MAX_KEYS=2/SCAN_MAX_KEYS=100/' "$TMP/repo/novhub-local-stack/s3-discovery.conf"
run list --profile p-one --bucket acme-data-prod
check "list: needs prefix exit 2" test "$RC" -eq 2
run list --profile p-one --bucket acme-data-prod --prefix x --max 0
check "list: bad max exit 2" test "$RC" -eq 2

D="$TMP/repo/novhub-local-stack/.state/s3-discovery"
run tables --only p-one
check "tables: exit 0" test "$RC" -eq 0
check "tables: both tables saved with their count" bash -c "[ \"\$(cut -f3,4 '$D/tables.tsv' | tr '\\t\\n' '  ')\" = 'tab-hash 42 tab-range 7 ' ]"
check "tables: keys shown" has "repo-name(HASH)" "$D/tables.tsv"
check "tables: saved file mode 600" test "$(stat -c %a "$D/tables.tsv")" = 600
check "tables: reads no item" hasnt "dynamodb scan" "$FAKE/calls.log"
run tables
check "tables: a profile without login fails, the other is still listed" bash -c "[ '$RC' -ne 0 ] && grep -q tab-hash '$D/tables.tsv'"
run dynamo
check "dynamo: exit 0" test "$RC" -eq 0
check "dynamo: key schema" has "key schema: repo-name(HASH)" "$TMP/out"
check "dynamo: hash-only says no history" has "HASH key only: one record per key value" "$TMP/out"
check "dynamo: range says history possible" has "a RANGE key exists" "$TMP/out"
check "dynamo: item count" has "42 items, status ACTIVE" "$TMP/out"
check "dynamo: attributes seen" has "attributes seen: commit_sha, repo-name, s3_uri, version" "$TMP/out"
check "dynamo: scan file mode 600" test "$(stat -c %a "$D/dynamo-tab-hash.scan.json")" = 600
run dynamo --profile p-one --table tab-one
check "dynamo --table: only that table is read" bash -c "[ '$RC' -eq 0 ] && grep -q 'table tab-one' '$TMP/out' && ! grep -q 'table tab-hash' '$TMP/out'"
run dynamo --table tab-one --max 77
check "dynamo --max: sets the scan limit" has "--limit 77" "$FAKE/calls.log"
run dynamo --max 0
check "dynamo --max 0: refused" test "$RC" -eq 2
check "dynamo: scan uses limit" has "--limit 2" "$FAKE/calls.log"
G="$TMP/repo/novhub-local-stack/.state/s3-discovery/get/acme-data-prod"
run get --profile p-one --bucket acme-data-prod --key a.json
check "get: exit 0" test "$RC" -eq 0
check "get: saved" test -f "$G/a.json"
check "get: file mode 600" test "$(stat -c %a "$G/a.json")" = 600
check "get: dir mode 700" test "$(stat -c %a "$G")" = 700
check "get: shows line 40" has "line 40" "$TMP/out"
check "get: hides line 41" hasnt "line 41" "$TMP/out"
check "get: says how many lines" has "first 40 of 50 lines shown" "$TMP/out"
run get --profile p-one --bucket acme-data-prod --key a.json
check "get again: already saved" has "already saved (same ETag" "$TMP/out"
check "get again: one get-object only" test "$(grep -c '^s3api get-object' "$FAKE/calls.log")" -eq 1
run get --profile p-one --bucket acme-data-prod --key z.json.gz
check "get gz: decompressed saved" test -f "$G/z.json"
check "get gz: text shown" has "gamma" "$TMP/out"
check "get gz: decompressed mode 600" test "$(stat -c %a "$G/z.json")" = 600
run get --profile p-one --bucket acme-data-prod --key bin.dat
check "get binary: not shown" has "binary content: not shown" "$TMP/out"
run get --profile p-one --bucket acme-data-prod --key big.bin
check "get over limit: refused" has "refused: big.bin is 5000000 bytes, over --max-bytes 1048576" "$TMP/out"
check "get over limit: exit 1" test "$RC" -eq 1
check "get over limit: not downloaded" test ! -e "$G/big.bin"
run get --profile p-one --bucket acme-data-prod --key a.json --max-bytes 10
check "get small --max-bytes: refused" has "over --max-bytes 10" "$TMP/out"
run get --profile p-one --bucket acme-data-prod --key missing.json --key a.json
check "get missing then ok: both attempted" has "line 1" "$TMP/out"
check "get missing: exit 1" test "$RC" -eq 1
check "get missing: exact error shown" has "Not Found" "$TMP/out"
run get --profile p-one --bucket acme-data-prod --key ../x
check "get bad key: exit 1, no aws call for it" hasnt "x --output" "$FAKE/calls.log"
run get --profile p-one --bucket acme-data-prod
check "get: needs key exit 2" test "$RC" -eq 2
cat >"$TMP/Packages" <<'PK'
Package: novarc-bundle-a
Version: 1.0.10-rc1
Depends: novarc-x (= 1.0),
 novarc-y (= 2.0)

Package: novarc-bundle-a
Version: 1.0.2-rc1
Depends: novarc-x (= 0.9)

Package: novarc-other
Version: 9

Package: novarc-bundle-b
Version: 3.0.0
PK
run bundles --file "$TMP/Packages"
check "bundles: natural version sort" has "novarc-bundle-a (2): 1.0.2-rc1, 1.0.10-rc1" "$TMP/out"
check "bundles: other package ignored" hasnt "novarc-other" "$TMP/out"
check "bundles: totals" has "bundle names: 2, bundle package entries: 3" "$TMP/out"
run bundles --file "$TMP/Packages" --name novarc-bundle-a
check "bundles name: depends joined across lines" has "novarc-bundle-a 1.0.10-rc1: 2 depends" "$TMP/out"
check "bundles name: one per line" has "  novarc-y (= 2.0)" "$TMP/out"
run bundles --file "$TMP/Packages" --name novarc-bundle-zzz
check "bundles name: missing exit 1" test "$RC" -eq 1
run bundles --file "$TMP/nope"
check "bundles: missing file exit 1" test "$RC" -eq 1
run bundles
check "bundles: needs file exit 2" test "$RC" -eq 2
run prefixes --profile p-one --bucket 'bad bucket'
check "prefixes: bad bucket exit 2" test "$RC" -eq 2
run prefixes --profile p-one
check "prefixes: needs bucket exit 2" test "$RC" -eq 2
check "no write call made" hasnt "put-" "$FAKE/calls.log"
check "no update/delete call made" hasnt "update-" "$FAKE/calls.log"
run --help
check "help exit 0" test "$RC" -eq 0
check "help prints no shell errors" hasnt "command not found" "$TMP/out"

echo "passed=$PASSES failed=$FAILS"
[ "$FAILS" -eq 0 ]
