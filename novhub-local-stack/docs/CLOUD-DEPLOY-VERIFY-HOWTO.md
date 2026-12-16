# cloud-deploy-verify.sh: how to check whether dev's deployed code matches origin/main

Read-only: checks whether NovApi's dev Elastic Beanstalk environment, and NovApp's
`dev-novhub.novarctech.com`, are running what's on `origin/main` right now. Writes nothing to
AWS, Netlify, or either repo's own working tree (NovApp's check builds `origin/main` in a
throwaway git worktree, never your checkout).

Run `./cloud-deploy-verify.sh --help` for the full flag reference. This document covers both
targets it checks and the three possible outcomes for each.

## Contents

| Target | What it compares | Needs |
| --- | --- | --- |
| NovApi (dev EB) | the environment's own `VersionLabel` vs. `origin/main`'s SHA | `aws sso login --profile novai-dev` |
| NovApp (`dev-novhub.novarctech.com`) | the live page's served JS chunk hash vs. a local build of `origin/main` | `npm ci`/`npm run build` to work locally; network access to the live site |

Scope: `novai-dev` only for NovApi - SWR's dev environment and NovApp's SWR counterpart
(`dev-novsync.novarctech.com`) are dropped for now, per the owner's current priority.

## Before you start

```bash
cd ~/dev/scripts/novhub-local-stack
aws sso login --profile novai-dev
```

Needs both repos checked out locally (`~/dev/NovApi`, `~/dev/novhub` by default - override
with `NOVAPI_REPO`/`NOVAPP_REPO` env vars). Each run does its own `git fetch origin main` in
both, so it's always comparing against the real current `origin/main`, not a stale local one.

## Running it

```bash
./cloud-deploy-verify.sh
```

Or check one target only (the NovApp build is the slow part - skip it with `--novapi-only`
when you only care about NovApi):

```bash
./cloud-deploy-verify.sh --novapi-only
./cloud-deploy-verify.sh --novapp-only
```

**Expected:** NovApi's raw JSON result printed first (see below), then a `[RESULT]` line
followed by one summary line per target:

```
novapi-dev    deployed=<VersionLabel>  origin/main=<sha>  match=yes
novapp-dev-novhub  deployed=<chunk-file>  origin/main=<sha>  match=yes (chunk hash identical)
```

## NovApi: reading `match`

The script only searches `VersionLabel` for a substring that looks like the `origin/main` SHA
(first 7 hex chars, or the full 40). It does **not** assume or require any fixed
`VersionLabel` format - NovApi's dev deploy pipeline wasn't available to read, so whether
`VersionLabel` even embeds a plain git SHA is unconfirmed. The JSON result always carries
`"version_label_format_confirmed": false` as a reminder of that.

| `match` | Meaning | What to do |
| --- | --- | --- |
| `yes` | a SHA-shaped substring of `VersionLabel` equals `origin/main`'s SHA (short or full) | dev is running `origin/main` - no action |
| `no` | `VersionLabel` has a SHA-shaped substring, but it's a different one | dev is behind (or ahead of) `origin/main` by that commit - `version_label_shas_found` in the JSON shows what it actually found |
| `unverified` | `VersionLabel` has no SHA-shaped substring at all | can't tell either way from this script alone - don't read this as a mismatch; check the deploy pipeline/console directly if it matters right now |
| a non-JSON error, or `checked: false` in the JSON | AWS call failed, or no/multiple environments matched `novai-dev` | re-run `aws sso login --profile novai-dev` first; if that's not it, read the `reason` field in the JSON |

## NovApp: reading `match`

Netlify's own Deploys tab would give an exact commit SHA directly, but that needs a Netlify
API token this repo doesn't have configured. Instead, this check compares **content**: it
builds `origin/main` locally with the same Vite build-time env vars it believes the live site
used, and compares the resulting JS chunk's hash against what the live site actually serves.

Three of those build-time env vars are read directly off the live page, not guessed:
`VITE_APP_TITLE`/`VITE_APP_DESCRIPTION` (from `<title>`/the description `<meta>` tag) and
`VITE_SERVER_URL` (grepped out of the live chunk itself, an `api-novhub-*` URL literal). Two
more are **not** read from anywhere live - they're dev-site convention, stated as an
assumption, not a confirmed fact: `VITE_IS_NOVAI=true`, `VITE_PRODUCTION=false`.

| `match` | Meaning | What to do |
| --- | --- | --- |
| `yes (chunk hash identical)` | the live chunk and the local `origin/main` build hash the same | dev is running `origin/main` with the assumed build-env vars - no action |
| `no (local build = ...)` | the hashes differ | this means the chunks differ, **not necessarily that the code differs** - it can equally be a build-env difference (a wrong `VITE_IS_NOVAI`/`VITE_PRODUCTION` assumption, or a `VITE_SERVER_URL` this script couldn't extract correctly). Don't report this as "code mismatch confirmed" |
| `unverified (no module script tag found)` | couldn't find a `<script type="module" src=...>` tag on the live page at all | the live site's markup changed shape, or it's down/erroring - check `$NOVAPP_URL` in `perf-targets.dev.env` and the site itself by hand |
| `unverified (local build produced no module script tag)` | the local `origin/main` build itself didn't produce the expected tag | something about the local build is broken or the markup changed on `origin/main` - check the build output directly |
| build/network error (`npm ci`, `npm run build`, or the `curl` to the live site fails) | local environment or connectivity issue, not a deploy-drift question | fix the local failure first (missing deps, no network) and re-run |

## Reading results back to someone else

Before pasting the NovApi JSON anywhere: it carries no secret values (just `VersionLabel`,
environment name, CNAME, SHAs) - safe to relay as-is. State `match` exactly as printed
(`yes`/`no`/`unverified`), never rounded up to "yes" or down to "no" - `unverified` is a real
third outcome, not a maybe-yes or maybe-no.

## Not decided here

- Whether NovApi's dev `VersionLabel` format should be confirmed from the deploy pipeline
  directly (which would turn some `unverified` results into real `yes`/`no`) isn't decided
  here - this script works without that confirmation, by design.
- Whether to add a Netlify API token (to replace NovApp's content-hash comparison with an
  exact deploy SHA) isn't decided here.
