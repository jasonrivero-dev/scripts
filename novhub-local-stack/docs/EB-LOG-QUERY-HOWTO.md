# eb-log-query.sh: how to pull an EB environment's app logs and events

`eb-log-query.sh` is read-only against AWS: it queries CloudWatch Logs and Elastic
Beanstalk's own event history for an existing environment. It never changes an environment,
a log group, or anything else.

It was written for a specific incident (NovApi dev, `getBatchWeldStatsPerRun` /
`_executePerRunStatsBatch` OpenSearch errors with `run_ids=2000`, around 2026-12-10
22:54 UTC) but takes no fixed environment, time window, or search text - every value is a
flag, so it applies to any EB environment and any incident window.

Run `./eb-log-query.sh --help` for the full flag reference. This document walks the three
scenarios it supports, in the order you'd normally use them.

## Contents

| Scenario | What it does | Mode |
| --- | --- | --- |
| 1 | Confirm log streaming is on, and see which log paths exist | `--list-groups` |
| 2 | Pull app stdout/stderr for a window, optionally filtered | default (log query) |
| 3 | Check for a deploy/restart/instance replacement in the same window | `--events` |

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
| `logGroups` is empty | CloudWatch log streaming is off for this environment | there's no CloudWatch path; the owner needs another way to get the instance's logs (for example an EB log-bundle request), ask before taking that path - it's a different kind of action than this script does |
| an access-denied error | this profile's role can't read CloudWatch Logs | report it; don't change the profile |
| a log path you need isn't listed | that log isn't configured/streamed for this environment | use `--log-path` with one of the paths that *is* listed, in scenario 2 |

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
| empty `events` array | nothing in this log matched the filter in this window | widen the window, drop `--filter` to see every line, or re-check `--log-path` |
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

## Reading results back to someone else

Before pasting any of this output anywhere (chat, a peer session, a PR comment): eyeball it
for an actual secret *value*, not just a secret *name* - these logs and events shouldn't
carry one, but if one ever shows up, stop and report it instead of relaying it further.

## Not decided here

Log retention for the groups seen so far is 7 days (`retentionInDays: 7` in scenario 1's
output) - whether that's enough for future incident work isn't this document's call.
