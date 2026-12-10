# Web test server: steps to follow

Updated by the agent after every implementation step. Every command below exists today. Directories are written from the scripts repository root (`~/dev/scripts`).

## Where we are

| TRD step | What | State | Commit |
|----------|------|-------|--------|
| 1 | Server skeleton: options, address rules, token file check, host guard, request log | Done, committed | `c492360` |
| 2 | Proxy routes, `GET /endpoint`, diagnostics headers, error mapping | Done, tested by you, committed | `d206e25` |
| 3 | Notes route: `POST /notes` appends to `API-GAPS.md` | Done, tested by you, committed | `334b8a1` |
| 4 | Static files and the fixed 404 | Done, tested by you, committed | `03cd552` |
| 5 | Page skeleton, API client, error display, banner, notes field | Done, tested by you, committed | `6f8cb8e` |
| 6 | Bundle batch screen | Done, tested by you, committed | `d812264` |
| 7 | Bundle list screen | Done, tested by you, committed | `d5a18f3` |
| 8 | Robot batch screen | Done, tested by you, committed | `0ef714b` |
| 9 | Mock SBOM and release notes | Done, tested by you, committed | `787910e` |
| 10 | Diagnostics panel | Written, waiting for your test | not yet |
| 11 to 14 | Other screens, diagnostics panel, launcher, documents | Not started | |

## Current cycle: TRD step 10 (diagnostics panel)

A Diagnostics panel sits under the tabs on every screen, with three checkboxes (all off at first): Timing (browser time and the server's token, api and total times), Request details (what was sent to the API and what came back) and Statistics (count, errors, min, average, 95th percentile, max per route). It keeps the last 100 lookups of the session and never shows a token value.

| # | Who | Status | Directory | Command | Expected | If it differs |
|---|-----|--------|-----------|---------|----------|---------------|
| 1 | You | To do | `catalog-server/web-test/app` | `flutter analyze` | `No issues found!` | Send me the output |
| 2 | You | To do | `catalog-server/web-test/app` | `flutter test` | `All tests passed!` (72 tests) | Send me the failing test names and messages |
| 3 | You | To do, after 1 and 2 pass | `catalog-server` | `./commit-web-test.sh` | `already committed: ...` nine times, then `created: <hash> feat(web-test): add the diagnostics panel ...` | Send me the output |

I ran steps 1 and 2 here with the results above. The panel is not tried in a browser yet; that needs the launcher (TRD step 12).

## Earlier cycles still available: TRD steps 2 to 4 (proxy, notes, static files)

The same server command works with the proxy routes when `api-run.sh` is running (`./api-run.sh` in `catalog-server`, which asks for your sudo password). Commands and expected replies:

```bash
curl -s -i http://127.0.0.1:8490/endpoint
curl -s -i "http://127.0.0.1:8490/proxy/bundle-versions?page=1&per_page=2&bogus=1"
curl -s -i -X POST -d '{"pairs":[{"bundle":"novarc-bundle-luna-7","version":"7.0.2"}]}' http://127.0.0.1:8490/proxy/bundle-versions/batch
curl -s -i http://127.0.0.1:8490/proxy/robots/batch
```

Expected: `/endpoint` 200 with the name, address and kind `local`; the list 200 with `server-timing` and `x-upstream-request: GET /bundle-versions query=page,per_page body=0 auth=present`; the batch 200 with the pair under `not_found`; `GET` on the robots route 405 with `x-upstream-request: not-sent`.

## Commit

`./commit-web-test.sh` (in `catalog-server`) makes one commit per implementation step, skips steps already committed (`already committed: ...`), pushes nothing and refuses `main` and `master`. I add a step to it when the step is ready. Commit only after your test of that step passed.

## Later

The launcher `web-test.sh` (TRD step 12) will replace the long server command with `./web-test.sh run`, and the page build comes with it. This file is extended at that point.
