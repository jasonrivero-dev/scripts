# Web test server: steps to follow

Updated by the agent after every implementation step. Every command below exists today. Directories are written from the scripts repository root (`~/dev/scripts`).

## Where we are

| TRD step | What | State | Commit |
|----------|------|-------|--------|
| 1 | Server skeleton: options, address rules, token file check, host guard, request log | Done, committed | `c492360` |
| 2 | Proxy routes, `GET /endpoint`, diagnostics headers, error mapping | Done, tested by you, committed | `d206e25` |
| 3 | Notes route: `POST /notes` appends to `API-GAPS.md` | Done, waiting for your test | not yet |
| 4 to 14 | Static files, the page, diagnostics panel, launcher, documents | Not started | |

## Current cycle: TRD step 3 (notes route)

| # | Who | Status | Directory | Command | Expected | If it differs |
|---|-----|--------|-----------|---------|----------|---------------|
| 1 | You | To do | `catalog-server/web-test/server` | `dart analyze` | `No issues found!` | Send me the output |
| 2 | You | To do | `catalog-server/web-test/server` | `dart test` | `+92: All tests passed!` | Send me the failing test names and messages |
| 3 | You | To do (optional, see below) | `catalog-server/web-test/server` | Try it by hand | The replies listed below | Send me the output |
| 4 | You | To do, after 1 and 2 pass | `catalog-server` | `./commit-web-test.sh` | `already committed: ...` twice, then `created: <hash> feat(web-test): add the notes route ...` | Send me the output |

## Try the notes route by hand (optional)

You need only the server, not the API: the notes route does not call it. If the API from the last trial is still running, leave it.

| # | Terminal | Directory | Command | Expected | If it differs |
|---|----------|-----------|---------|----------|---------------|
| 3a | 1 | `catalog-server` | `./api-token.sh` | `token: already valid` or `token: created` | Run `./api-keys.sh` first |
| 3b | 1 | `catalog-server/web-test/server` | the command below | `listening on http://127.0.0.1:8490 endpoint local http://127.0.0.1:8480`; the terminal stays busy | `error: token file must have mode 600: ...` means run `chmod 600` on that file; `error: missing option: ...` means a flag was dropped when copying |
| 3c | 2 | any | the curl commands below | the replies in the table below | see the symptom table |
| 3d | 2 | `catalog-server/web-test/server` | `cat notes-trial.md` | the heading, a blank line, one line per saved note | |
| 3e | 2 | `catalog-server/web-test/server` | `rm notes-trial.md` | the trial file is gone (it is only for this trial; the real file is `projects/web-test-server/API-GAPS.md`) | |

Command for 3b (one command; the web root is a placeholder until the page exists):

```bash
dart run bin/server.dart --bind 127.0.0.1:8490 --endpoint-name local --api-url http://127.0.0.1:8480 --token-file "$HOME/.config/novarc-catalog-api/test-token.jwt" --notes-file "$PWD/notes-trial.md" --web-root "$PWD" --note-max-chars 500 --note-body-max-bytes 4096 --proxy-body-max-bytes 65536 --api-timeout-seconds 10
```

Commands for 3c, one at a time:

```bash
curl -s -i -X POST -H 'content-type: application/json' -d '{"screen":"bundle-list","text":"the list has no filter for build_status"}' http://127.0.0.1:8490/notes
curl -s -i -X POST -H 'content-type: application/json' -d '{"screen":"admin","text":"x"}' http://127.0.0.1:8490/notes
curl -s -i -X POST -d '{"screen":"robots","text":"x"}' http://127.0.0.1:8490/notes
curl -s -i http://127.0.0.1:8490/notes
```

| Command | Expected |
|---------|----------|
| 1 | `HTTP/1.1 200 OK` and `{"saved":true}` |
| 2 | `400` and `{"error":"invalid_input","message":"The screen must be one of bundle-batch, bundle-list or robots."}` |
| 3 | `400` and `{"error":"invalid_input","message":"The request must be JSON with a string screen and a string text."}` (no JSON content type) |
| 4 | `405` with `allow: POST` |
| `cat notes-trial.md` | `# API gaps found with the web test server`, a blank line, then `- <UTC time>Z [bundle-list] the list has no filter for build_status` |

I ran these commands against a stub API (the notes route does not call it) and got the replies above. A fifth case, a note containing the token, gave `400` with `The text must not contain the token.` and wrote nothing. The server log shows `POST /notes <status>` lines only, with no text of the note.

Stop: Ctrl-C in terminal 1.

| Symptom | Cause | What to do |
|---------|-------|------------|
| `403` and `host_refused` | The request used another host name or port | Use `127.0.0.1:8490` exactly |
| `Address already in use` when starting | Something already listens on 8490 | Stop it, or use another `--bind` port |
| Notes are not in the file | The command used another `--notes-file` | Look at the path in the command you started |

## Earlier cycle: TRD step 2 (proxy), still available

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
