# Web test server: steps to follow

Updated by the agent after every implementation step. Every command below exists today. Directories are written from the scripts repository root (`~/dev/scripts`).

## Where we are

| TRD step | What | State | Commit |
|----------|------|-------|--------|
| 1 | Server skeleton: options, address rules, token file check, host guard, request log | Done, committed | `c492360` |
| 2 | Proxy routes, `GET /endpoint`, diagnostics headers, error mapping | Done, tested by you, committed | `d206e25` |
| 3 | Notes route: `POST /notes` appends to `API-GAPS.md` | Done, tested by you, committed | `334b8a1` |
| 4 | Static files and the fixed 404 | Done, waiting for your test | not yet |
| 5 to 14 | The page, diagnostics panel, launcher, documents | Not started | |

## Current cycle: TRD step 4 (static files and not-found)

| # | Who | Status | Directory | Command | Expected | If it differs |
|---|-----|--------|-----------|---------|----------|---------------|
| 1 | You | To do | `catalog-server/web-test/server` | `dart analyze` | `No issues found!` | Send me the output |
| 2 | You | To do | `catalog-server/web-test/server` | `dart test` | `+106: All tests passed!` | Send me the failing test names and messages |
| 3 | You | To do (optional, see below) | `catalog-server/web-test/server` | Try it by hand | The replies listed below | Send me the output |
| 4 | You | To do, after 1 and 2 pass | `catalog-server` | `./commit-web-test.sh` | `already committed: ...` three times, then `created: <hash> feat(web-test): serve the page files ...` | Send me the output |

## Try the static files by hand (optional)

The page does not exist yet, so the trial serves this `docs` folder as the web root. It needs only the server, not the API.

| # | Terminal | Directory | Command | Expected | If it differs |
|---|----------|-----------|---------|----------|---------------|
| 3a | 1 | `catalog-server` | `./api-token.sh` | `token: already valid` or `token: created` | Run `./api-keys.sh` first |
| 3b | 1 | `catalog-server/web-test/server` | the command below | `listening on http://127.0.0.1:8490 endpoint local http://127.0.0.1:8480`; the terminal stays busy | `error: web root is missing: ...` means the path after `--web-root` does not exist; `error: token file must have mode 600: ...` means run `chmod 600` on that file |
| 3c | 2 | any | the curl commands below | the replies in the table below | see the symptom table |

Command for 3b (one command):

```bash
dart run bin/server.dart --bind 127.0.0.1:8490 --endpoint-name local --api-url http://127.0.0.1:8480 --token-file "$HOME/.config/novarc-catalog-api/test-token.jwt" --notes-file "$PWD/notes-trial.md" --web-root "$PWD/docs" --note-max-chars 500 --note-body-max-bytes 4096 --proxy-body-max-bytes 65536 --api-timeout-seconds 10
```

Commands for 3c, one at a time:

```bash
curl -s -i http://127.0.0.1:8490/STEPS.md | head -12
curl -s -i http://127.0.0.1:8490/
curl -s -i http://127.0.0.1:8490/nothing
curl -s -i -X POST http://127.0.0.1:8490/STEPS.md
curl -s -i --path-as-is http://127.0.0.1:8490/../web-test.conf
curl -s -i http://127.0.0.1:8490/endpoint
```

| Command | Expected |
|---------|----------|
| 1 | `200`, `cache-control: no-store`, a markdown content type, and the first line of this file, `# Web test server: steps to follow` |
| 2 | `404` and `{"error":"not_found","message":"No such page."}` (the `docs` folder has no `index.html`) |
| 3 | `404` and the same JSON |
| 4 | `405` with `allow: GET, HEAD` |
| 5 | `404` and the same JSON (`web-test.conf` is above the web root) |
| 6 | `200` and the endpoint JSON (the routes still win over files) |

I ran the same checks against a temporary web root with an `index.html`: `/` gave 200 with `cache-control: no-store` and the file, an unknown path 404 with the JSON, `POST` 405 with `allow: GET, HEAD`, and a start with a missing web root printed `error: web root is missing: <path>`.

Stop: Ctrl-C in terminal 1. The notes file `notes-trial.md` is not created by this trial.

| Symptom | Cause | What to do |
|---------|-------|------------|
| `403` and `host_refused` | The request used another host name or port | Use `127.0.0.1:8490` exactly |
| `Address already in use` when starting | Something already listens on 8490 | Stop it, or use another `--bind` port |

## Earlier cycles still available: TRD steps 2 and 3 (proxy and notes)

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
