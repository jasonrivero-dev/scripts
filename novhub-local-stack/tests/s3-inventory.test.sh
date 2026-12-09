#!/usr/bin/env bash
# Tests s3-discover.sh inventory with a fake aws on PATH in a temporary copy of the tree. Never calls real AWS.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP:?}"' EXIT
mkdir -p "$TMP/repo/lib" "$TMP/repo/novhub-local-stack" "$TMP/bin" "$TMP/fake"
cp "$SRC/../lib/dev-log-lib" "$TMP/repo/lib/"
cp "$SRC/s3-discover.sh" "$SRC/s3-robot-inventory.py" "$TMP/repo/novhub-local-stack/"
cat >"$TMP/repo/novhub-local-stack/aws-profiles.conf" <<'C'
PROFILE=p-one|111111111111|AdministratorAccess
PROFILE=p-two|222222222222|AdministratorAccess
C
cat >"$TMP/repo/novhub-local-stack/s3-discovery.conf" <<'C'
DATA_BUCKET_PREFIXES=acme-data-
ARTIFACT_BUCKET_NAMES=acme-artifacts
KEYWORDS=bundle
FOLDER_KEYWORDS=software
HEALTH_FOLDER=NovHealth
MAX_PREFIXES=50
MAX_OBJECTS=200
SCAN_MAX_KEYS=20000
GET_MAX_BYTES=1048576
GET_SCREEN_LINES=40
NAMED_ROBOTS=SWR-1
DYNAMO_PROFILE=p-one
DYNAMO_TABLES=t
DYNAMO_MAX_ITEMS=2
INVENTORY_BUCKET=p-one|acme-data-denied
INVENTORY_BUCKET=p-two|acme-data-prod
INVENTORY_PATTERN=software_version|software_version.json
INVENTORY_PATTERN=installed_packages|*installed-packages*
INVENTORY_PATTERN=log|log*
INVENTORY_PACKAGE_WORDS=package,installed,dpkg
INVENTORY_FETCH_LABELS=software_version,installed_packages
INVENTORY_MAX_ROBOTS=100
INVENTORY_MAX_KEYS_PER_ROBOT=100
INVENTORY_FETCH_CAP=50
INVENTORY_FETCH_MAX_BYTES=1048576
INVENTORY_WORKERS=2
C
FAKE="$TMP/fake"; export FAKE
cat >"$TMP/bin/aws" <<'SHIM'
#!/usr/bin/env bash
echo "$*" >>"$FAKE/calls.log"
args="$*"; prof=""; prefix=""; tok=""; key=""; out=""; bucket=""
set -- "$@"; while [ "$#" -gt 0 ]; do case "$1" in --profile) prof="$2" ;; --prefix) prefix="$2" ;; --continuation-token) tok="$2" ;; --bucket) bucket="$2" ;; --key) key="$2"; out="$3" ;; esac; shift; done
lm() { echo "2026-0$1-01T00:00:00+00:00"; }
obj() { printf '{"Key":"%s","Size":%d,"LastModified":"%s","ETag":"\\"%s\\""}' "$1" "$2" "$3" "$4"; }
case "$args" in
  "s3api list-buckets"*) [ "$prof" = p-two ] && { echo "AccessDenied" >&2; exit 254; }; printf 'acme-data-prod\tacme-data-noip\tother-bucket\n' ;;
  "s3api list-objects-v2"*)
    case "$bucket" in acme-data-denied) echo "An error occurred (AccessDenied) when calling the ListObjectsV2 operation: Access Denied" >&2; exit 254 ;; esac
    case "$args" in *--no-paginate*) ;; *) echo "no --no-paginate" >&2; exit 98 ;; esac
    case "$bucket:$prefix:$tok" in
      acme-data-prod::) echo '{"CommonPrefixes":[{"Prefix":"SWR-1/"},{"Prefix":"SWR-2/"}],"IsTruncated":true,"NextContinuationToken":"r1"}' ;;
      acme-data-prod::r1) echo '{"CommonPrefixes":[{"Prefix":"NovAI-3/"}],"IsTruncated":false}' ;;
      acme-data-prod:SWR-1/NovHealth/:) echo "{\"Contents\":[$(obj SWR-1/NovHealth/software_version.json 50 "$(lm 1)" e1),$(obj SWR-1/NovHealth/log_1.txt 5 "$(lm 2)" e2)],\"IsTruncated\":true,\"NextContinuationToken\":\"k1\"}" ;;
      acme-data-prod:SWR-1/NovHealth/:k1) echo "{\"Contents\":[$(obj SWR-1/NovHealth/20260101_misc.dat 7 "$(lm 3)" e3)],\"IsTruncated\":false}" ;;
      acme-data-prod:SWR-2/NovHealth/:) echo "{\"Contents\":[$(obj SWR-2/NovHealth/software_version.json 52 "$(lm 4)" e4),$(obj SWR-2/NovHealth/log_2.txt 6 "$(lm 5)" e5)],\"IsTruncated\":false}" ;;
      acme-data-prod:NovAI-3/NovHealth/:) echo "{\"Contents\":[$(obj NovAI-3/NovHealth/software_version.json 80 "$(lm 6)" e6),$(obj NovAI-3/NovHealth/20261201_installed-packages.tsv 30 "$(lm 7)" e7),$(obj NovAI-3/NovHealth/log_3.txt 9 "$(lm 8)" e8)],\"IsTruncated\":false}" ;;
      acme-data-noip::) echo '{"CommonPrefixes":[{"Prefix":"R-9/"}],"IsTruncated":false}' ;;
      acme-data-noip:R-9/NovHealth/:) echo "{\"Contents\":[$(obj R-9/NovHealth/software_version.json 40 "$(lm 1)" n1),$(obj R-9/NovHealth/dpkg_list.txt 11 "$(lm 2)" n2)],\"IsTruncated\":false}" ;;
      *) echo '{"KeyCount":0}' ;;
    esac ;;
  "s3api get-object"*)
    echo "get $bucket $key" >>"$FAKE/gets.log"
    case "$key" in
      SWR-1/NovHealth/software_version.json|SWR-2/NovHealth/software_version.json) printf '{"version":"1.0","components":{"a":1}}' >"$out" ;;
      NovAI-3/NovHealth/software_version.json) printf '{"version":"2.0","components":{"a":1},"extra":true}' >"$out" ;;
      R-9/NovHealth/software_version.json) printf '{"version":"1.0","components":{"a":1}}' >"$out" ;;
      */20261201_installed-packages.tsv) printf 'name\tversion\nfoo\t1.0\n' >"$out" ;;
      R-9/NovHealth/dpkg_list.txt) printf 'foo 1.0\nbar 2.0\n' >"$out" ;;
      *) echo "unexpected key $key" >&2; exit 99 ;;
    esac
    echo '{}' ;;
  *) echo "unexpected: $args" >&2; exit 99 ;;
esac
SHIM
chmod +x "$TMP/bin/aws"; export PATH="$TMP/bin:$PATH"
S="$TMP/repo/novhub-local-stack/s3-discover.sh"
ST="$TMP/repo/novhub-local-stack/.state/s3-discovery"
run() { bash "$S" "$@" >"$TMP/out" 2>&1; RC=$?; }

run inventory
check "inventory: exit 1 because one bucket is unreadable" test "$RC" -eq 1
check "inventory: profile that cannot list buckets is flagged" has "cannot list buckets (denied or not logged in)" "$TMP/out"
check "inventory: both listed data buckets and the configured one are inventoried" bash -c "grep -q '== inventory profile=p-one bucket=acme-data-prod' '$TMP/out' && grep -q '== inventory profile=p-one bucket=acme-data-noip' '$TMP/out' && grep -q 'bucket=acme-data-denied' '$TMP/out'"
check "inventory: a non-data bucket is not inventoried" hasnt "other-bucket" "$TMP/out"
check "inventory: unreadable bucket flagged with the exact error" has "UNREADABLE: An error occurred (AccessDenied)" "$TMP/out"
check "inventory: a bucket already read through another profile is skipped" has "acme-data-prod already read through another profile; skipped for p-two" "$TMP/out"
check "inventory: robot prefixes counted across pages" has "robot prefixes: 3" "$TMP/out"
check "inventory: object count and robots with objects" bash -c "grep -q 'objects under NovHealth/: 8' '$TMP/out' && grep -q 'robots with objects under NovHealth/: 3' '$TMP/out'"
check "inventory: keys of a robot listing are paged" has "20260101_misc.dat" "$ST/inventory/acme-data-prod/objects.tsv"
check "inventory: oldest and newest last-modified" has "oldest: 2026-01-01T00:00:00+00:00   newest: 2026-08-01T00:00:00+00:00" "$TMP/out"
check "inventory: software_version row counts 3 over 3 robots, min 50 max 80" bash -c "grep -E '^software_version +3 +3 +182 +50 +80 ' '$TMP/out'"
check "inventory: installed_packages row counts 1" bash -c "grep -E '^installed_packages +1 +1 +30 ' '$TMP/out'"
check "inventory: log row counts 3" bash -c "grep -E '^log +3 +3 ' '$TMP/out'"
check "inventory: other names listed with digits as N" has "N_misc.dat" "$TMP/out"
check "inventory: package-report candidates listed" bash -c "grep -q 'N_installed-packages.tsv' '$TMP/out' && grep -q 'dpkg_list.txt' '$TMP/out'"
check "inventory: two software_version formats found" bash -c "grep -q 'format: json{components{a},extra,version}' '$TMP/out' && grep -q 'format: json{components{a},version}' '$TMP/out'"
check "inventory: tsv format shows its header" has "format: tsv:2 columns, header=name	version" "$TMP/out"
S1="$ST/get/acme-data-prod/SWR-1/NovHealth/software_version.json"; S3="$ST/get/acme-data-prod/NovAI-3/NovHealth/software_version.json"; S4="$ST/get/acme-data-prod/NovAI-3/NovHealth/20261201_installed-packages.tsv"
check "samples: one per robot type and format saved under get/ (SWR once, NovAI once, tsv once)" bash -c "test -f '$S1' && test -f '$S3' && test -f '$S4' && ! test -e '$ST/get/acme-data-prod/SWR-2/NovHealth/software_version.json'"
check "samples: files 0600, directories 0700" bash -c "[ \$(stat -c %a '$S1') = 600 ] && [ \$(stat -c %a '$(dirname "$S1")') = 700 ] && [ \$(stat -c %a '$S1.etag') = 600 ]"
check "samples: paths listed in the report and in samples.tsv" bash -c "grep -q '$S3' '$TMP/out' && grep -q '$S4' '$ST/inventory/samples.tsv'"
check "samples: the saved content is the object" has '"extra":true' "$S3"
check "summary: table row per bucket with status" bash -c "grep -E '^p-one +acme-data-prod +ok +3 +8 +3 +1 +1' '$TMP/out' && grep -E '^p-one +acme-data-denied +UNREADABLE' '$TMP/out'"
check "summary: installed-packages found" has "installed-packages file: found, 1 object(s) in total" "$TMP/out"
check "report and listing saved, mode 600" bash -c "[ \$(stat -c %a '$ST/inventory/acme-data-prod/report.txt') = 600 ] && [ \$(stat -c %a '$ST/inventory/acme-data-prod/objects.tsv') = 600 ]"

: >"$FAKE/gets.log"; run inventory
check "second run: no object downloaded again (same ETag; formats cached)" bash -c "[ ! -s '$FAKE/gets.log' ] || ! grep -q 'acme-data-prod' '$FAKE/gets.log'"
check "second run: same counts" has "objects under NovHealth/: 8" "$TMP/out"

rm -rf "$ST/inventory"; : >"$FAKE/gets.log"; run inventory --no-fetch --profile p-one --bucket acme-data-prod
check "--no-fetch: exit 0, no get-object call" bash -c "[ '$RC' -eq 0 ] && [ ! -s '$FAKE/gets.log' ] && ! grep -q 'reading ' '$TMP/out'"
check "--no-fetch: counts still printed" has "objects under NovHealth/: 8" "$TMP/out"

run inventory --profile p-one --bucket acme-data-noip
check "single bucket: exit 0" test "$RC" -eq 0
check "no installed-packages anywhere: said NOT FOUND with the listing path" bash -c "grep -q 'installed-packages file: NOT FOUND in any readable bucket' '$TMP/out' && grep -q 'objects.tsv' '$TMP/out'"
check "no installed-packages: the package-like name is still listed" has "dpkg_list.txt" "$TMP/out"

run inventory --profile p-one --bucket acme-data-denied
check "unreadable single bucket: exit 1" test "$RC" -eq 1
run inventory --only p-two
check "inventory --only p-two: the configured bucket is read through p-two" bash -c "grep -q 'cannot list buckets' '$TMP/out' && grep -q 'profile=p-two bucket=acme-data-prod' '$TMP/out'"

run inventory --bucket acme-data-prod; check "--bucket alone: exit 2" test "$RC" -eq 2
run inventory --profile p-one --bucket 'Bad_Bucket'; check "bad bucket name: exit 2" test "$RC" -eq 2
check "no AWS call writes anything: only list-buckets, list-objects-v2 and get-object" bash -c "! grep -vE '^(s3api list-buckets|s3api list-objects-v2|s3api get-object)' '$FAKE/calls.log'"

echo
echo "passed=$PASSES failed=$FAILS"
[ "$FAILS" -eq 0 ]
