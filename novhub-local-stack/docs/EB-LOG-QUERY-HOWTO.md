# eb-log-query.sh / eb-log-sweep.sh / eb-full-logs.sh: how to pull an EB environment's logs and events

All three are read-only against AWS: they query CloudWatch Logs, Elastic Beanstalk's own
event history, and (for `eb-full-logs.sh` only) request the environment's own full log
bundle from its instance(s). None of them changes an environment, a log group, or anything
else - `eb-full-logs.sh` does trigger real work on the live instance(s) (log collection), but
never writes application data or config.

They were written for a specific incident (NovApi dev, `getBatchWeldStatsPerRun` /
`_executePerRunStatsBatch` OpenSearch errors with `run_ids=2000`, around 2026-12-10
22:54 UTC) but take no fixed environment, time window, or search text - every value is a
flag, so they apply to any EB environment and any incident window.

Run `./eb-log-query.sh --help` / `./eb-log-sweep.sh --help` / `./eb-full-logs.sh --help` for
the full flag reference on each. This document walks the five scenarios they support, in the
order you'd normally use them - start with scenario 1, and only reach for 4 or 5 once 2 has
come up empty or pointed at the wrong log path.

## Contents

| Scenario | What it does | Tool |
| --- | --- | --- |
| 1 | Confirm log streaming is on, and see which log paths exist | `eb-log-query.sh --list-groups` |
| 2 | Pull app stdout/stderr for a window, optionally filtered | `eb-log-query.sh` (default mode) |
| 3 | Check for a deploy/restart/instance replacement in the same window | `eb-log-query.sh --events` |
| 4 | Don't know which log path has it - probe every group, filter only the ones with content | `eb-log-sweep.sh` |
| 5 | CloudWatch doesn't have it at all (lag, not streamed, stdout+stderr merged) - pull the instance's own full log bundle | `eb-full-logs.sh` |

## Before you start

```bash
cd ~/dev/scripts/novhub-local-stack
aws sso login --profile <profile>
```

`<profile>` and `<environment>` for the six `cloud-eb-capacity.sh` targets, as last confirmed
by a real run (`novhub-local-stack/.state/eb-capacity/report.log`) - re-check there if it's
been a while, environment names can change:

| Target | Profile | Environment name |
| --- | --- | --- |
| `swr-dev` | `swr-staging` | not matched as of the last run - no EB environment found |
| `novai-dev` | `novai-dev` | `novapp-env-cat-dev-us-west-2` |
| `swr-test` | `swr-test` | `novapp-env-us-west-2-swr-test` |
| `novai-test` | `novai-test` | `novapp-env-us-west-2-novai-test` |
| `swr-prod` | `swr-prod` | not matched as of the last run - no EB environment found |
| `novai-prod` | `novai-prod` | `novapp-env-us-west-2-novai-prod` |

`novai-dev`'s profile is a legacy block with its own inline SSO fields, not the shared
`novarc` SSO session - it needs `aws sso login --profile novai-dev` specifically, not
`--sso-session novarc`.

## Scenario 1 - Confirm log streaming is on, and see what log paths exist

```bash
./eb-log-query.sh --profile novai-dev --environment novapp-env-cat-dev-us-west-2 --list-groups
```

**Expected:** a JSON `logGroups` array. For an EB environment with the default log
configuration, that's typically `environment-health.log`, `var/log/eb-engine.log`,
`var/log/eb-hooks.log`, `var/log/httpd/access_log`, `var/log/httpd/error_log`,
`var/log/nginx/access.log`, `var/log/nginx/error.log`, and `var/log/web.stdout.log` (where
`console.log`/`console.error`/`console.warn` from a Node app land).

| Result | Meaning | What to do |
| --- | --- | --- |
| `logGroups` is empty | CloudWatch log streaming is off for this environment | there's no CloudWatch path - go to scenario 5 (`eb-full-logs.sh`), which reads the instance's own files directly, not CloudWatch |
| an access-denied error | this profile's role can't read CloudWatch Logs | report it; don't change the profile |
| a log path you need isn't listed | that log isn't configured/streamed for this environment | use `--log-path` with one of the paths that *is* listed, in scenario 2 - or go to scenario 5, which isn't limited to streamed paths |

## Scenario 2 - Pull a window of app logs, optionally filtered

```bash
./eb-log-query.sh --profile novai-dev --environment novapp-env-cat-dev-us-west-2 \
  --start "2026-12-10 22:54:00" --end "2026-12-10 22:55:30" \
  --filter '?"OpenSearch Error" ?"CredentialsProviderError"' --out /tmp/res.txt
cat /tmp/res.txt
```

Notes:
- These log lines carry no timestamp of their own inside the message text; the time filter
  works only on CloudWatch's own event time. Use a window a bit wider than the exact moment
  you care about.
- An EB environment can run more than one instance; this queries the whole log group, every
  stream, not just one instance.
- `--filter` is a real CloudWatch Logs filter pattern, not a substring/grep. A bare quoted
  phrase matches that phrase; `?"term one" ?"term two"` matches lines containing *either*
  term (OR). Omit `--filter` to get every line in the window - expect that to be long for
  anything but a narrow window, hence `--out`.
- `--log-path` defaults to `var/log/web.stdout.log`; pass another path from scenario 1's
  list to read a different log (for example `--log-path var/log/nginx/error.log`).

| Result | Meaning | What to do |
| --- | --- | --- |
| matching lines, none cut off | normal | read them |
| output looks truncated mid-line | a terminal paste limit, not missing AWS data | always use `--out FILE` and read the file instead of pasting terminal output |
| empty `events` array | nothing in this log matched the filter in this window | widen the window, drop `--filter` to see every line, or re-check `--log-path` - or if you're not sure which path to even check, go to scenario 4 |
| an access-denied error | same as scenario 1 - this profile's role can't read this log group | report it |

## Scenario 3 - Check for a deploy, restart, or instance replacement

```bash
./eb-log-query.sh --profile novai-dev --environment novapp-env-cat-dev-us-west-2 \
  --events --start "2026-12-10 22:53:00" --end "2026-12-10 22:55:30"
```

**Expected:** a JSON array of EB environment events (`EventDate`, `Severity`, `Message`) in
that window - empty if nothing happened at the EB level.

| Result | Meaning | What to do |
| --- | --- | --- |
| an event naming a deploy, environment update, or instance replacement | that's what caused whatever you're seeing around this time | correlate its timestamp against scenario 2's log lines |
| empty | nothing at the EB level triggered it | the cause is inside the process itself (a crash, an unhandled rejection) - go back to scenario 2 with `--filter` terms for a restart (`listening`, `unhandled`, `SIGTERM`, `exit`, ...) to find it in the app's own log |

## Scenario 4 - Don't know which log path has it: sweep every group

`eb-log-sweep.sh` wraps `eb-log-query.sh` - it never calls AWS directly itself. For a window,
it probes every log group `--list-groups` returns (no filter, just a count), skips the ones
with zero lines, and only re-queries the ones with content using your filter pattern.

```bash
./eb-log-sweep.sh --profile novai-dev --environment novapp-env-cat-dev-us-west-2 \
  --start "2026-12-16 20:28:00" --end "2026-12-16 20:30:30" \
  --filter '?"weld_stats/batch" ?"reportHttpError" ?"CredentialsProviderError" ?"OpenSearch" ?"ETIMEDOUT" ?"timeout" ?"OutOfMemory" ?"memory"' \
  --out-dir /path/to/your/run/dir
```

**Expected:** one console line per log group (`empty: <path> (0 lines in window)` or
`has content: <path> (N lines in window) - applying filter`), and one
`<out-dir>/eb-sweep-<path-with-dashes>.json` file per group that had content - no file at all
for a group that was empty.

| Result | Meaning | What to do |
| --- | --- | --- |
| every group reports `empty` | nothing in this window on any streamed CloudWatch path | this is a real negative for CloudWatch - go to scenario 5 for the instance's own files (CloudWatch only streams the handful of paths scenario 1 lists; the full bundle has dozens more) |
| a group has content, but its filtered file is still empty (`[]`) | the lines in that window don't match your filter text - the sweep's own "has content" count is unfiltered | re-read that group with scenario 2 and no `--filter` to see what's actually there, then adjust the filter |
| `no log groups found under ... - log streaming may be disabled` | same as scenario 1's empty-`logGroups` case | go to scenario 5 |

## Scenario 5 - CloudWatch doesn't have it: pull the full log bundle

`eb-full-logs.sh` requests Elastic Beanstalk's own log-bundle feature
(`request-environment-info`/`retrieve-environment-info` - real AWS API calls, this is the one
scenario here that triggers work on the live instance), downloads it, and extracts it into
your own directory - no path traversal, nothing from the bundle is ever executed. The bundle
has every file the instance actually wrote (in one real run: 32-33 files, including rotated
history going back days, `/var/log/messages`, cron, cfn-\* setup logs, and the full
`web.stdout.log` with console.log **and** console.error/warn both in it on this platform -
there is no separate `web.stderr.log`) - far more than the handful of paths CloudWatch streams.

```bash
./eb-full-logs.sh --profile novai-dev --environment novapp-env-cat-dev-us-west-2 \
  --out-dir /path/to/your/run/dir/eb-full-logs \
  --start "2026-12-16 20:28:51" --end "2026-12-16 20:29:23" \
  --grep 'weld_stats/batch,reportHttpError,OpenSearch Error,CredentialsProviderError' \
  --filter-out /path/to/your/run/dir/eb-full-logs-matches.txt
```

**Expected:** `requesting EB log bundle...` → `waiting for the bundle...` →
`bundle ready for N instance(s); downloading` → `created: <out-dir>/.bundle-complete`, then
`wrote N matching line(s) -> <filter-out file>`.

| Result | Meaning | What to do |
| --- | --- | --- |
| `already fetched: <out-dir>` | this exact `--out-dir` already has a completed bundle | normal - it only re-runs the filter step, it never re-requests the bundle for a directory that has one. Use a **new** `--out-dir` to force a fresh bundle (for example after a new incident, or after redeploying) |
| hangs past ~2 minutes, then times out | bundle generation is slow or the instance is unhealthy | retry with `--wait-timeout 600` |
| summary line ends `0 line(s) in window` | your grep terms don't match any line in the window, in any file | re-run with no `--grep` (and `--filter-out` pointed at a new file) to see every line in the window across every file, then narrow from there |
| an AWS/SSO error | same as every other scenario here | `aws sso login --profile <profile>` |

Two things to know about this one specifically:

- **Timestamp formats vary by file** and the filter's time window is best-effort: a line with
  no timestamp the filter recognizes is kept regardless of `--start`/`--end` rather than
  silently dropped. It recognizes ISO (app logs), nginx combined-log
  (`[16/Dec/2026:20:29:14 +0000]`), nginx error.log (`2026/12/16 20:29:14`), EB healthd
  (`1797452496.181"...`), and syslog/journald (`Dec 16 20:29:14 host proc[pid]: ...`, which has
  no year in the line itself and is read as the current year) formats - if a bundle ever uses a
  format from before these were added, double-check the window by eye on a sample of that file
  before trusting a count from it.
- A directory already fetched needs a **new** `--out-dir` for a later window, even a few
  minutes later - the bundle is a snapshot as of when it was requested, not a live tail.
- Rotated logs (`var/log/rotated/`, `var/log/nginx/rotated/`) are `.gz` - read decompressed
  transparently. A file that still isn't valid text after decompressing is skipped and named
  on stderr, never printed - it can't dump raw bytes into your terminal.

## Reading results back to someone else

Before pasting any of this output anywhere (chat, a peer session, a PR comment): eyeball it
for an actual secret *value*, not just a secret *name* - these logs and events shouldn't
carry one, but if one ever shows up, stop and report it instead of relaying it further.

## Not decided here

Log retention for the groups seen so far is 7 days (`retentionInDays: 7` in scenario 1's
output) - whether that's enough for future incident work isn't this document's call.

`eb-full-logs.sh` leaves the downloaded bundle (compressed + extracted) in `--out-dir`
indefinitely - whether/when to delete old bundle directories isn't decided here.
