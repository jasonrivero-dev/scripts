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
| 10 | Diagnostics panel | Done, tested by you, committed | `1fb84c7` |
| 11 | Record view and raw JSON | Done, tested by you, committed | `fb470c9` |
| 12 | Launcher `web-test.sh` | Written, waiting for your test | not yet |
| 13 to 14 | Other screens, diagnostics panel, launcher, documents | Not started | |

## Current cycle: TRD step 12 (the launcher `web-test.sh`)

`web-test/web-test.sh` replaces the long server command: `build` (packages and the page), `run [--endpoint NAME]` (checks, then starts the server) and `--check`. It reads `web-test/web-test.conf` and `api.conf`. The token never goes on a command line; the server gets the token file's path.

| # | Who | Status | Directory | Command | Expected | If it differs |
|---|-----|--------|-----------|---------|----------|---------------|
| 1 | You | To do | `catalog-server` | `bash tests/web-test.test.sh` | last line `passed: 44  failed: 0` | Send me the lines that start with `FAIL` |
| 2 | You | To do | `catalog-server` | `./web-test/web-test.sh --help` | the usage text | Send me the output |
| 3 | You | To do | `catalog-server` | `./web-test/web-test.sh build` | `dart pub get ... already done` or `created`, the same for `flutter pub get`, then `flutter build web: created (...)`; the first run downloads and compiles for a while | Send me the output |
| 4 | You | To do | `catalog-server` | `./web-test/web-test.sh build` (again) | `already` on all three lines | Send me the output |
| 5 | You | To do | `catalog-server` | `./api-token.sh` | `token: already valid` or `token: created` | Run `./api-keys.sh` first |
| 6 | You | To do | `catalog-server` | `./api-run.sh` (terminal 1, asks for sudo, stays busy) | the API listens on 127.0.0.1:8480 | Send me the output |
| 7 | You | To do | `catalog-server` | `./web-test/web-test.sh --check` (terminal 2) | all lines `log`, then `check: everything is in place` | each failing line names the script to run |
| 8 | You | To do | `catalog-server` | `./web-test/web-test.sh run` (terminal 2, stays busy) | `listening on http://127.0.0.1:8490 endpoint local http://127.0.0.1:8480` | Send me the output |
| 9 | You | To do (optional now; this is the trial of TRD step 14) | browser | open `http://127.0.0.1:8490/` | the banner `Endpoint: local (http://127.0.0.1:8480)` and three tabs; the three lookups, the Diagnostics panel, the record dialog and the raw JSON switch work | Send me what you see; Ctrl-C in terminal 2 and terminal 1 stops both |
| 10 | You | To do, after 1 to 8 pass | `catalog-server` | `./commit-web-test.sh` | `already committed: ...` eleven times, then `created: <hash> feat(web-test): add the launcher ...` | Send me the output |

I ran step 1 here: `passed: 44  failed: 0`, with a fake `dart`, `flutter` and `api-token.sh`. I did not run steps 2 to 9, because they build, start the API or reach a live service.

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

TRD step 13 turns this file into the final steps document.
