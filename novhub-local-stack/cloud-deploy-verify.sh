#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"

usage() {
  cat <<USAGE
Usage: cloud-deploy-verify.sh [--novapi-only|--novapp-only] [--region REGION]

Read-only: checks whether dev's deployed code matches origin/main, for NovApi's
dev Elastic Beanstalk environment and NovApp's dev-novhub.novarctech.com (NovAI
only - SWR's dev-novsync.novarctech.com is dropped for now). Writes nothing to
AWS, Netlify, or either repo's working tree.

NovApi: compares the dev EB environment's own VersionLabel against origin/main's
SHA. NovApi's dev deploy pipeline was not available to read, so whether
VersionLabel embeds a plain git SHA or something else is UNCONFIRMED - a
VersionLabel with no SHA-shaped substring at all is reported "unverified", not
as a mismatch. Needs AWS SSO sign-in first (profile novai-dev):

  aws sso login --profile novai-dev

NovApp: Netlify's own Deploys tab would give an exact commit SHA, but that
needs a Netlify API token this repo does not have configured - this check asks
for no new credential and instead compares content: it builds origin/main in a
throwaway git worktree (same repo, never touches your own checkout) and
compares its main JS chunk's hash against the one dev-novhub.novarctech.com
actually serves. Vite inlines build-time env vars (VITE_SERVER_URL etc.) into
that chunk, so a real code difference and a build-env difference both change
the hash - this script extracts what it can read directly from the live page
(VITE_APP_TITLE/DESCRIPTION from <title>/meta, VITE_SERVER_URL by grepping the
live chunk for an api-novhub-* URL) and uses established dev-site convention
for the rest (VITE_IS_NOVAI=true, VITE_PRODUCTION=false) - NOT read from
Netlify's dashboard, which is the one thing this script cannot see. A "no
match" here means "hash differs", which can mean either different code or
different build-time env - say so, don't claim it proves a code difference.
Needs: npm install/build to work locally for NovApp (same as any other build
here), and network access to fetch dev-novhub.novarctech.com.

  --novapi-only   Skip the NovApp check (skips its build - much faster)
  --novapp-only   Skip the NovApi check (skips the AWS call)
  --region REGION Overrides aws-profiles.conf's DEFAULT_REGION for this run

Prints one line per target: deployed identifier, origin/main HEAD, match
(yes/no/unverified - never guesses).
USAGE
}

DO_NOVAPI=1
DO_NOVAPP=1
DEPLOY_VERIFY_REGION=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --novapi-only) DO_NOVAPP=0; shift ;;
    --novapp-only) DO_NOVAPI=0; shift ;;
    --region)
      DEPLOY_VERIFY_REGION="${2:-}"
      [ -n "$DEPLOY_VERIFY_REGION" ] || { error "--region needs a value"; exit 1; }
      shift 2
      ;;
    *) error "unknown argument: $1"; exit 1 ;;
  esac
done

NOVAPI_REPO="${NOVAPI_REPO:-$HOME/dev/NovApi}"
NOVAPP_REPO="${NOVAPP_REPO:-$HOME/dev/novhub}"
AWS_PROFILES_CONF="$NOVHUB_ROOT/aws-profiles.conf"
PERF_TARGETS_DEV="$NOVHUB_ROOT/perf-targets.dev.env"

if [ -z "$DEPLOY_VERIFY_REGION" ]; then
  [ -f "$AWS_PROFILES_CONF" ] || { error "not found: $AWS_PROFILES_CONF"; exit 1; }
  DEPLOY_VERIFY_REGION="$(grep -E '^DEFAULT_REGION=' "$AWS_PROFILES_CONF" | cut -d= -f2-)" || true
  [ -n "$DEPLOY_VERIFY_REGION" ] || { error "DEFAULT_REGION missing from $AWS_PROFILES_CONF"; exit 1; }
fi

RESULTS=()

if [ "$DO_NOVAPI" -eq 1 ]; then
  [ -d "$NOVAPI_REPO/.git" ] || { error "NovApi checkout not found: $NOVAPI_REPO"; exit 1; }
  log "NovApi: fetching origin/main ($NOVAPI_REPO)"
  git -C "$NOVAPI_REPO" fetch --quiet origin main
  NOVAPI_MAIN_SHA="$(git -C "$NOVAPI_REPO" rev-parse origin/main)"
  log "NovApi: origin/main = $NOVAPI_MAIN_SHA"

  require_aws_credentials_file_0600

  VENV_DIR="$NOVHUB_ROOT/.venv"
  if [ -d "$VENV_DIR" ]; then
    log "already exists: $VENV_DIR"
  else
    python3 -m venv "$VENV_DIR"
    log "created: $VENV_DIR"
  fi
  "$VENV_DIR/bin/pip" install -q -r "$NOVHUB_ROOT/requirements.txt"

  NOVAPI_JSON="$("$VENV_DIR/bin/python" "$NOVHUB_ROOT/cloud-deploy-verify.py" \
    "$DEPLOY_VERIFY_REGION" "$NOVAPI_MAIN_SHA")" || true
  echo "$NOVAPI_JSON"
  NOVAPI_MATCH="$(printf '%s' "$NOVAPI_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("match","unverified"))' 2>/dev/null || echo "unverified")"
  NOVAPI_LABEL="$(printf '%s' "$NOVAPI_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("version_label","?"))' 2>/dev/null || echo "?")"
  RESULTS+=("novapi-dev    deployed=${NOVAPI_LABEL}  origin/main=${NOVAPI_MAIN_SHA}  match=${NOVAPI_MATCH}")
fi

if [ "$DO_NOVAPP" -eq 1 ]; then
  [ -d "$NOVAPP_REPO/.git" ] || { error "NovApp checkout not found: $NOVAPP_REPO"; exit 1; }
  [ -f "$PERF_TARGETS_DEV" ] || { error "not found: $PERF_TARGETS_DEV"; exit 1; }
  NOVAPP_URL="$(grep -E '^NOVAPP_URL=' "$PERF_TARGETS_DEV" | cut -d= -f2-)"
  [ -n "$NOVAPP_URL" ] || { error "NOVAPP_URL missing from $PERF_TARGETS_DEV"; exit 1; }

  log "NovApp: fetching origin/main ($NOVAPP_REPO)"
  git -C "$NOVAPP_REPO" fetch --quiet origin main
  NOVAPP_MAIN_SHA="$(git -C "$NOVAPP_REPO" rev-parse origin/main)"
  log "NovApp: origin/main = $NOVAPP_MAIN_SHA"

  log "NovApp: fetching live page ($NOVAPP_URL)"
  LIVE_HTML="$(curl -fsSL "$NOVAPP_URL")"
  LIVE_CHUNK_PATH="$(printf '%s' "$LIVE_HTML" | grep -oE '<script[^>]+type="module"[^>]+src="[^"]+"' | head -1 | grep -oE 'src="[^"]+"' | cut -d'"' -f2)" || true
  if [ -z "$LIVE_CHUNK_PATH" ]; then
    error "NovApp: could not find a <script type=\"module\" src=...> tag in $NOVAPP_URL - cannot identify the deployed chunk"
    RESULTS+=("novapp-dev-novhub  deployed=unknown  origin/main=${NOVAPP_MAIN_SHA}  match=unverified (no module script tag found)")
  else
    LIVE_CHUNK_URL="${NOVAPP_URL%/}${LIVE_CHUNK_PATH}"
    LIVE_CHUNK_FILE="$(basename "$LIVE_CHUNK_PATH")"
    log "NovApp: live chunk = $LIVE_CHUNK_FILE"

    LIVE_TITLE="$(printf '%s' "$LIVE_HTML" | grep -oE '<title>[^<]*</title>' | head -1 | sed -E 's/<title>(.*)<\/title>/\1/')" || true
    LIVE_DESCRIPTION="$(printf '%s' "$LIVE_HTML" | grep -oE '<meta[^>]+name="description"[^>]+content="[^"]*"' | head -1 | grep -oE 'content="[^"]*"' | cut -d'"' -f2)" || true

    log "NovApp: fetching live chunk to extract its VITE_SERVER_URL literal"
    LIVE_CHUNK_JS="$(curl -fsSL "$LIVE_CHUNK_URL")"
    LIVE_SERVER_URL="$(printf '%s' "$LIVE_CHUNK_JS" | grep -oE 'https?://api-novhub-[a-zA-Z0-9.-]+' | head -1)" || true
    if [ -z "$LIVE_SERVER_URL" ]; then
      error "NovApp: could not find an api-novhub-* URL literal in the live chunk - VITE_SERVER_URL parity with dev-novhub's real build is UNCONFIRMED, comparison below may be unreliable"
      LIVE_SERVER_URL="https://api-novhub-dev.novarctech.com"
    fi
    log "NovApp: using VITE_SERVER_URL=$LIVE_SERVER_URL VITE_APP_TITLE='${LIVE_TITLE:-unset}' VITE_APP_DESCRIPTION='${LIVE_DESCRIPTION:-unset}' (VITE_IS_NOVAI=true, VITE_PRODUCTION=false - dev-site convention, not read from Netlify)"

    WORKTREE_DIR="$STATE_DIR/deploy-verify-novapp-worktree"
    if [ -d "$WORKTREE_DIR" ]; then
      log "removing stale worktree from an earlier run: $WORKTREE_DIR"
      git -C "$NOVAPP_REPO" worktree remove --force "$WORKTREE_DIR" 2>/dev/null || rm -rf "$WORKTREE_DIR"
      git -C "$NOVAPP_REPO" worktree prune
    fi
    git -C "$NOVAPP_REPO" worktree add --quiet --detach "$WORKTREE_DIR" origin/main
    log "created: $WORKTREE_DIR (origin/main, detached)"

    log "NovApp: npm ci + build (this takes a while)"
    (cd "$WORKTREE_DIR" && npm ci --silent)
    (cd "$WORKTREE_DIR" && env -i "PATH=$PATH" "HOME=$HOME" "TMPDIR=${TMPDIR:-/tmp}" \
      VITE_SERVER_URL="$LIVE_SERVER_URL" VITE_IS_NOVAI=true VITE_PRODUCTION=false \
      VITE_APP_TITLE="${LIVE_TITLE:-}" VITE_APP_DESCRIPTION="${LIVE_DESCRIPTION:-}" \
      npm run build)

    LOCAL_CHUNK_FILE="$(grep -oE '<script[^>]+type="module"[^>]+src="[^"]+"' "$WORKTREE_DIR/dist/index.html" | head -1 | grep -oE 'src="[^"]+"' | cut -d'"' -f2 | xargs -r basename)" || true

    git -C "$NOVAPP_REPO" worktree remove --force "$WORKTREE_DIR"
    log "removed: $WORKTREE_DIR"

    if [ -z "$LOCAL_CHUNK_FILE" ]; then
      RESULTS+=("novapp-dev-novhub  deployed=${LIVE_CHUNK_FILE}  origin/main=${NOVAPP_MAIN_SHA}  match=unverified (local build produced no module script tag)")
    elif [ "$LOCAL_CHUNK_FILE" = "$LIVE_CHUNK_FILE" ]; then
      RESULTS+=("novapp-dev-novhub  deployed=${LIVE_CHUNK_FILE}  origin/main=${NOVAPP_MAIN_SHA}  match=yes (chunk hash identical)")
    else
      RESULTS+=("novapp-dev-novhub  deployed=${LIVE_CHUNK_FILE}  origin/main=${NOVAPP_MAIN_SHA}  match=no (local build = ${LOCAL_CHUNK_FILE}; could be a code difference OR a build-env difference - VITE_SERVER_URL/TITLE/DESCRIPTION were read from the live page, VITE_IS_NOVAI/PRODUCTION are dev-convention assumptions, not confirmed from Netlify's dashboard)")
    fi
  fi
fi

log "[RESULT]"
for line in "${RESULTS[@]}"; do
  log "  $line"
done
