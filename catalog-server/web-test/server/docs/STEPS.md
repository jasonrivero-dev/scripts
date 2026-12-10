# Web test server: steps to follow

Updated by the agent after every implementation step. Every command below exists today. Directories are written from the scripts repository root (`~/dev/scripts`).

## Where we are

| TRD step | What | State | Commit |
|----------|------|-------|--------|
| 1 | Server skeleton: options, address rules, token file check, host guard, request log | Done, committed | `c492360` |
| 2 | Proxy routes, `GET /endpoint`, diagnostics headers, error mapping | Done, waiting for your test | not yet |
| 3 to 14 | Notes route, static files, the page, diagnostics panel, launcher, documents | Not started | |

## The steps

| # | Who | Status | Directory | Command | Expected | If it differs |
|---|-----|--------|-----------|---------|----------|---------------|
| 1 | You | Done | `catalog-server/web-test/server` | `dart pub get` | `Got dependencies!` or `Changed N dependencies!`; `pubspec.lock` exists | Send me the output |
| 2 | You | To do | `catalog-server/web-test/server` | `dart analyze` | `No issues found!` | Send me the output |
| 3 | You | To do | `catalog-server/web-test/server` | `dart test` | `+69: All tests passed!` | Send me the failing test names and messages |
| 4 | You | To do (optional, see below) | several | Try it by hand | The replies listed in the next section | Send me the output |
| 5 | You | To do, after 2 and 3 pass | `catalog-server` | `./commit-web-test.sh` | `created: <hash> feat(web-test): add the proxy routes, ...` | Send me the output |

Step 1 needs the network (it downloads packages from pub.dev). Steps 2 and 3 do not.

## Step 4 (optional): try the server by hand against your local API

It checks the proxy against the real API. It needs the API running and a valid token. The three terminals below stay open.

| # | Terminal | Directory | Command | Expected | If it differs |
|---|----------|-----------|---------|----------|---------------|
| 4a | 1 | `catalog-server` | `./api-token.sh` | `token: already valid` or `token: created` | Run `./api-keys.sh` first |
| 4b | 1 | `catalog-server` | `./api-run.sh` | `run: as novarc: ... (listening on 127.0.0.1:8480; Ctrl-C stops it)`; the terminal stays busy | It names the script to run; see `docs/API.md` section 2 |
| 4c | 2 | `catalog-server/web-test/server` | the command in the block below | `listening on http://127.0.0.1:8490 endpoint local http://127.0.0.1:8480`; the terminal stays busy | `error: token file must have mode 600: ...` means run `chmod 600` on that file; `error: missing option: ...` means a flag was dropped when copying |
| 4d | 3 | any | the curl commands below | the replies listed below | see the table at the end |

Command for 4c (one command; the web root is a placeholder until the page exists):

```bash
dart run bin/server.dart --bind 127.0.0.1:8490 --endpoint-name local --api-url http://127.0.0.1:8480 --token-file "$HOME/.config/novarc-catalog-api/test-token.jwt" --notes-file "$PWD/notes-unused.md" --web-root "$PWD" --note-max-chars 500 --note-body-max-bytes 4096 --proxy-body-max-bytes 65536 --api-timeout-seconds 10
```

Commands for 4d, one at a time:

```bash
curl -s -i http://127.0.0.1:8490/endpoint
curl -s -i "http://127.0.0.1:8490/proxy/bundle-versions?page=1&per_page=2&bogus=1"
curl -s -i -X POST -d '{"pairs":[{"bundle":"novarc-bundle-luna-7","version":"7.0.2"}]}' http://127.0.0.1:8490/proxy/bundle-versions/batch
curl -s -i http://127.0.0.1:8490/proxy/robots/batch
curl -s -i http://127.0.0.1:8490/nothing
```

| Command | Expected |
|---------|----------|
| `/endpoint` | `HTTP/1.1 200 OK` and `{"name":"local","address":"http://127.0.0.1:8480","kind":"local"}` |
| list | `200`, a `server-timing: token;dur=..., api;dur=..., total;dur=...` header, `x-upstream-request: GET /bundle-versions query=page,per_page body=0 auth=present` (no `bogus`), and the API's JSON with `page`, `per_page`, `total`, `items` |
| batch | `200` and `found` / `not_found` lists (`luna-7:7.0.2` is not stored, so it is under `not_found`); `x-upstream-request: POST /bundle-versions/batch query= body=<bytes> auth=present` |
| `GET` on the robots batch route | `405` with `allow: POST` and `x-upstream-request: not-sent` |
| `/nothing` | `404` and `{"error":"not_found","message":"No such page."}` |

What to check in the output of terminal 2 (the server): one line per request (`<time> GET /proxy/bundle-versions 200 18ms`), with no query string and no token. What to check in the curl replies: the token appears nowhere.

I ran the same commands against a stub API instead of the real one: the `/endpoint`, list and `/nothing` replies matched the table. The batch and robots rows against your real API are not run by me yet.

Stop: Ctrl-C in terminal 2, then Ctrl-C in terminal 1.

| Symptom | Cause | What to do |
|---------|-------|------------|
| `502` and `{"error":"api_unreachable",...}` | `api-run.sh` is not running, or listens elsewhere | Start terminal 1 (4b) |
| `401` and `token_missing` | The token file is missing or empty | `./api-token.sh` in `catalog-server` |
| `401` from the API with an `error` body of its own | The token expired (valid 3600 seconds) | `./api-token.sh --new` |
| `403` and `host_refused` | The request used another host name or port | Use `127.0.0.1:8490` exactly |
| `Address already in use` when starting | Something already listens on 8490 | Stop it, or use another `--bind` port |

## Commit

`./commit-web-test.sh` (in `catalog-server`) makes one commit per implementation step, skips steps already committed (`already committed: ...`), pushes nothing and refuses `main` and `master`. I add a step to it when the step is ready. Commit only after your test of that step passed.

## Later

The launcher `web-test.sh` (TRD step 12) will replace the long command in 4c with `./web-test.sh run`, and the page build comes with it. This file is extended at that point.
