#!/usr/bin/env bash
# Tests s3-discover.sh catalog-check with a fake aws on PATH in a temporary copy of the tree. Never calls real AWS.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
FAILS=0; PASSES=0
check() { local d="$1"; shift; if "$@"; then PASSES=$((PASSES + 1)); echo "PASS $d"; else FAILS=$((FAILS + 1)); echo "FAIL $d"; fi; }
has() { grep -qF -- "$1" "$2"; }
hasnt() { ! grep -qF -- "$1" "$2"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
T="$TMP/repo/novhub-local-stack"
mkdir -p "$TMP/repo/lib" "$T" "$TMP/bin" "$TMP/fake/obj/acme-art" "$TMP/fake/obj/acme-repo"
cp "$SRC/../lib/dev-log-lib" "$TMP/repo/lib/"
cp "$SRC/s3-discover.sh" "$SRC/s3-catalog-check.py" "$T/"
cat >"$T/aws-profiles.conf" <<'C'
PROFILE=p-one|111111111111|AdministratorAccess
PROFILE=p-two|222222222222|AdministratorAccess
C
cat >"$T/s3-discovery.conf" <<'C'
DATA_BUCKET_PREFIXES=acme-data-
ARTIFACT_BUCKET_NAMES=acme-artifacts
KEYWORDS=bundle
FOLDER_KEYWORDS=bundle
HEALTH_FOLDER=Health
MAX_PREFIXES=2
MAX_OBJECTS=5
SCAN_MAX_KEYS=100
GET_MAX_BYTES=1048576
GET_SCREEN_LINES=40
NAMED_ROBOTS=R-1
DYNAMO_PROFILE=p-one
DYNAMO_TABLES=t
DYNAMO_MAX_ITEMS=2
CATALOG_CHECK=p-one|acme-art|acme-repo|dev
CATALOG_CHECK=p-two|acme-art|acme-repo|dev
CATALOG_INDEX_PATH=dists/jammy/main/binary-amd64/Packages
CATALOG_BUNDLE_PREFIX=acme-bundle-
CATALOG_NAME_PREFIX=novarc-
CATALOG_STATUS_FOLDER=bundle-status
CATALOG_MAX_KEYS=500
CATALOG_INDEX_MAX_BYTES=1048576
CATALOG_TOML_MAX_BYTES=1048576
CATALOG_SBOM_MAX_BYTES=1048576
CATALOG_SAMPLE=2
CATALOG_WORKERS=2
C
FAKE="$TMP/fake"; export FAKE
O="$FAKE/obj"
mkdir -p "$O/acme-repo/dev/dists/jammy/main/binary-amd64" "$O/acme-art/bundle-status" "$O/acme-art/acme-bundle-a/1.0.0/plat" "$O/acme-art/acme-bundle-b/2.0.0-rc-1/plat" "$O/acme-art/acme-bundle-orphan/9.9.9/plat"
cat >"$O/acme-repo/dev/dists/jammy/main/binary-amd64/Packages" <<'P'
Package: other-pkg
Version: 1

Package: acme-bundle-a
Version: 1.0.0
Depends: novarc-ai-nn (= 1.0), novarc-file-cleaner (= 1.2.0-92), extra-thing (= 1)
Filename: pool/a.deb

Package: acme-bundle-b
Version: 2.0.0-rc-1
Depends: novarc-x (= 1)
Filename: pool/b.deb
P
cat >"$O/acme-art/bundle-status/acme-bundle-a_1.0.0.json" <<'J'
{"status":"published","name":"acme-bundle-a","version":"1.0.0","toml":"t.toml","commit":"c","run_url":"u","updated_at":"x","error":null}
J
echo '{not json' >"$O/acme-art/bundle-status/acme-bundle-b_2.0.0-rc-1.json"
cat >"$O/acme-art/acme-bundle-a/1.0.0/plat/bundle.toml" <<'J'
[bundle]
name = "acme-bundle-a"
version = "1.0.0"
packages = [
  { name = "ai_nn", version = "1.0" },
  { name = "file_cleaner", version = "1.2.0.92" },
  { name = "odd", version = "3" },
]
J
echo '{"bomFormat":"CycloneDX","specVersion":"1.7"}' >"$O/acme-art/acme-bundle-a/1.0.0/plat/acme-bundle-a-plat-x64-1.0.0-sbom.json"
: >"$O/acme-art/acme-bundle-b/2.0.0-rc-1/plat/bundle.toml"
printf '[bundle]\nname = "acme-bundle-orphan"\nversion = "9.9.9"\npackages = []\n' >"$O/acme-art/acme-bundle-orphan/9.9.9/plat/bundle.toml"
cat >"$FAKE/art1.json" <<'J'
{"Contents":[
{"Key":"bundle-status/acme-bundle-a_1.0.0.json","Size":150,"LastModified":"2026-01-02T00:00:00+00:00","ETag":"\"s1\""},
{"Key":"bundle-status/acme-bundle-b_2.0.0-rc-1.json","Size":12,"LastModified":"2026-01-02T00:00:00+00:00","ETag":"\"s2\""}],
"IsTruncated":true,"NextContinuationToken":"t1"}
J
cat >"$FAKE/art2.json" <<'J'
{"Contents":[
{"Key":"acme-bundle-a/1.0.0/plat/bundle.toml","Size":200,"LastModified":"2026-01-01T00:00:00+00:00","ETag":"\"a1\""},
{"Key":"acme-bundle-a/1.0.0/plat/acme-bundle-a-plat-x64-1.0.0-sbom.json","Size":50,"LastModified":"2026-01-03T00:00:00+00:00","ETag":"\"a2\""},
{"Key":"acme-bundle-b/2.0.0-rc-1/plat/bundle.toml","Size":0,"LastModified":"2026-01-03T00:00:00+00:00","ETag":"\"b1\""},
{"Key":"acme-bundle-orphan/9.9.9/plat/bundle.toml","Size":70,"LastModified":"2026-01-03T00:00:00+00:00","ETag":"\"o1\""},
{"Key":"stray/file.txt","Size":5,"LastModified":"2026-01-03T00:00:00+00:00","ETag":"\"z\""}],
"IsTruncated":false}
J
cat >"$FAKE/repo.json" <<'J'
{"Contents":[
{"Key":"dev/dists/jammy/main/binary-amd64/Packages","Size":400,"LastModified":"2026-01-05T00:00:00+00:00","ETag":"\"p1\""},
{"Key":"dev/pool/a.deb","Size":9000,"LastModified":"2026-01-02T12:00:00+00:00","ETag":"\"d1\""},
{"Key":"dev/pool/b.deb","Size":9000,"LastModified":"2026-01-02T12:00:00+00:00","ETag":"\"d2\""}],
"IsTruncated":false}
J
cat >"$TMP/bin/aws" <<'SHIM'
#!/usr/bin/env bash
echo "$*" >>"$FAKE/calls.log"
args="$*"; prof=""; bucket=""; tok=""; key=""; out=""
set -- "$@"; while [ "$#" -gt 0 ]; do case "$1" in --profile) prof="$2" ;; --bucket) bucket="$2" ;; --continuation-token) tok="$2" ;; --key) key="$2"; out="$3" ;; esac; shift; done
if [ "$prof" = p-two ]; then echo "An error occurred (AccessDenied) when calling the operation" >&2; exit 254; fi
if [ -n "$BROKEN_REPO" ] && [ "$bucket" = acme-repo ]; then echo "An error occurred (AccessDenied)" >&2; exit 254; fi
case "$args" in
  *"s3api list-objects-v2"*)
    case "$args" in *--no-paginate*) ;; *) echo "list without --no-paginate" >&2; exit 98 ;; esac
    if [ "$bucket" = acme-art ]; then if [ -z "$tok" ]; then cat "$FAKE/art1.json"; else cat "$FAKE/art2.json"; fi; else cat "$FAKE/repo.json"; fi ;;
  *"s3api get-object"*)
    [ -f "$FAKE/obj/$bucket/$key" ] || { echo "An error occurred (NoSuchKey)" >&2; exit 254; }
    cat "$FAKE/obj/$bucket/$key" >"$out"; echo '{}' ;;
  *) echo "unexpected: $args" >&2; exit 99 ;;
esac
SHIM
chmod +x "$TMP/bin/aws"; export PATH="$TMP/bin:$PATH"; export BROKEN_REPO=""
S="$T/s3-discover.sh"
run() { bash "$S" "$@" >"$TMP/out" 2>&1; RC=$?; }

run catalog-check --only p-one
check "exit 0 when readable" test "$RC" -eq 0
check "artifacts readable with totals across two pages" has "artifacts bucket acme-art: readable; 7 objects" "$TMP/out"
check "repo readable" has "repo bucket acme-repo: readable; 3 objects" "$TMP/out"
check "layout lists top-level folder" has "stray/" "$TMP/out"
check "index entries found" has "2 acme-bundle-* entries" "$TMP/out"
check "coverage counts" has "index entries: 2; with toml 2, with status 2, with sbom 1; deb object found for 2" "$TMP/out"
check "orphan listed" has "artifact versions with no index entry: 1; first: acme-bundle-orphan 9.9.9" "$TMP/out"
check "unmatched keys counted" has "artifact keys not matching toml, sbom or status patterns: 1" "$TMP/out"
check "arrival toml before deb" has "toml: artifact before deb 1, after deb 1, deb not found 0" "$TMP/out"
check "arrival sbom after deb" has "sbom: artifact before deb 0, after deb 1" "$TMP/out"
check "sample row printed" has "sample acme-bundle-a 1.0.0: deb 2026-01-02T12:00:00+00:00" "$TMP/out"
check "empty toml reported" has "acme-bundle-b/2.0.0-rc-1/plat/bundle.toml: empty file" "$TMP/out"
check "invalid status JSON reported" has "acme-bundle-b_2.0.0-rc-1.json: invalid JSON" "$TMP/out"
check "name mapping exception: toml name not in Depends" has "odd -> novarc-odd not in Depends" "$TMP/out"
check "name mapping exception: Depends without toml" has "Depends extra-thing has no toml package" "$TMP/out"
check "mapped names are not exceptions" hasnt "ai_nn ->" "$TMP/out"
check "version dot/dash difference classified" has "novarc-file-cleaner: toml 1.2.0.92 / Depends 1.2.0-92 (dot/dash only)" "$TMP/out"
check "orphan toml not compared" has "no index entry, names not compared" "$TMP/out"
check "status values counted" has "bundle-status values: {'published': 1}" "$TMP/out"
check "rc-N form listed" has "acme-bundle-b 2.0.0-rc-1: in index, toml, status" "$TMP/out"
R="$T/.state/s3-discovery/catalog-check/p-one"
check "report saved mode 600" test "$(stat -c %a "$R/report.txt")" = 600
check "state dir mode 700" test "$(stat -c %a "$R")" = 700
check "saved object mode 600" test "$(stat -c %a "$R/acme-art/acme-bundle-a/1.0.0/plat/bundle.toml")" = 600
check "no secret-looking output" hasnt "AKIA" "$TMP/out"
check "only list and get calls" bash -c "! grep -vE 's3api (list-objects-v2|get-object)' '$FAKE/calls.log'"

: >"$FAKE/calls.log"; run catalog-check --only p-one
check "second run: objects cached" has "'cached'" "$TMP/out"
check "second run: no get-object calls" bash -c "! grep -q get-object '$FAKE/calls.log'"

run catalog-check --only p-two
check "denied profile: exit 1" test "$RC" -eq 1
check "denied profile: names the bucket and error" has "artifacts bucket acme-art: NOT READABLE: An error occurred (AccessDenied)" "$TMP/out"

BROKEN_REPO=1 run catalog-check --only p-one
check "unreadable repo: exit 1" test "$RC" -eq 1
check "unreadable repo: stops" has "-- stopped: a bucket is not readable" "$TMP/out"

run catalog-check --only nope
check "unknown --only: error" has "no CATALOG_CHECK line matches --only" "$TMP/out"
check "unknown --only: exit 1" test "$RC" -eq 1

run --help
check "help names catalog-check" has "catalog-check" "$TMP/out"

echo "$PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
