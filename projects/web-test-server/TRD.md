# TRD: Web Test Server for the Catalog Read API

**Status:** Draft
**Author:** Jason Jaguar Rivero
**Date:** 2026-12-10
**Related PRD:** [PRD.md](PRD.md)

---

## Architecture Overview

One local process, started by one script. It serves the Flutter web page and relays four lookups to the catalog read API, holding the token of the active endpoint on the server side. The browser talks only to this process.

```
Browser (Flutter web page, SBOM and release notes on demand)
   │  same origin: http://127.0.0.1:<port of WEB_BIND>
   ▼
web-test server (Dart, shelf)  ──reads on every request──▶  token file of the active endpoint (Endpoints table)
   │   GET  /                      static files of the Flutter build
   │   POST /proxy/bundle-versions/batch ─┐
   │   GET  /proxy/bundle-versions        ├─▶ catalog read API of the active endpoint  (Authorization: Bearer <token of that endpoint>)
   │                                       local: https://localhost (HTTPS front of the installed catalog)   cloud: https://<address from web-test.conf>
   │   POST /proxy/robots/batch           │
   │   POST /proxy/robots/search         ─┘
   │   GET  /endpoint   name, address and kind of the active endpoint (for the banner)
   │   POST /notes   ─▶ appends one line to projects/web-test-server/API-GAPS.md
   │   every proxy reply carries Server-Timing and X-Upstream-Request (page's Diagnostics panel reads them)
   ▼
(no database, no other network)
```

Launcher: `catalog-server/web-test/web-test.sh` (`build`, `run`, `--check`, `--help`; `run --endpoint NAME`) reads `web-test.conf` and `api.conf`, runs the checks of Step 12 for the active endpoint (for `local`: `api-token.sh --check` and an answer over trusted HTTPS), then starts the server in the foreground.

Why a server process at all: the API sets no CORS headers and the token must never reach a browser (PRD Constraints, Non-Goals). A page that calls the API directly is therefore not possible.

Existing files reused as they are: `api-token.sh` (token), `api-lib.sh` (`load_api_conf`), `api.conf` (`STATE_DIR`, `TOKEN_FILE`), `cat-ctl.conf` (`HTTPS_URL`, `HTTPS_TIMEOUT_SECONDS`). The catalog server is the installed package, managed by `cat-ctl.sh`; this tool never starts or stops it.

The page itself is served over plain HTTP on `127.0.0.1` only. The connection from the web test server to the catalog is always HTTPS, checked against the certificates the machine trusts; the installer of the HTTPS front puts its certificate authority there.

The folder is `catalog-server/web-test/` (Clarifications #1).

The server listens on `127.0.0.1:8490` (`WEB_BIND` in `web-test.conf`; Clarifications #2).

The server re-reads the token file on every request, so a token renewed by `api-token.sh` works without a restart (Clarifications #5).

## Stack Decisions

| Decision | Choice | Rationale |
|----------|--------|-----------|
| Server language and framework | Dart 3.14, `shelf` | Owner's choice (PRD Constraints); Dart SDK 3.14.0 is installed |
| Page | Flutter web, built with `flutter build web` | Owner's choice; the real UI may be Flutter, so widgets and models can carry over |
| Server packages | `shelf`, `shelf_static`, `http`, `test` (dev) | Smallest set: routing by hand, static files, outbound call, unit tests |
| Page packages | `material_ui`, `http`, `flutter_test` (dev) | Calls to the same-origin server; widget tests run without a browser |
| Routing | Plain `shelf` handler with a path switch | Six routes; no router package |
| Server start | `dart run` from source through the launcher | No compiled binary to keep current |
| SBOM and release notes | Asked for one version when its panel opens, through the batch route with `include` | A real SBOM is 1.7 to 2.4 MB: a list of versions never loads them all |
| Configuration | `web-test.conf` (bash `KEY=value`), read by the launcher, passed to the server as command-line values that are not secret | Project rule: no values inline, no ambient environment |
| Token | Read from the token file of the active endpoint (`local`: `STATE_DIR/TOKEN_FILE` of `api.conf`); never in an argument, a log, a response or a file the prototype writes | CLAUDE.md Security |
| Notes file | `projects/web-test-server/API-GAPS.md` in the scripts repository | PRD: "gaps file in the feature folder" |
| Lint | `dart analyze` and `flutter analyze`; `bash -n` for the launcher | Tools already installed; Dart code has a lint tool the bash repo does not |

`dart pub get` and `flutter pub get` download `shelf`, `shelf_static`, `http` and their dependencies from pub.dev; the owner runs the first `web-test.sh build` (Clarifications #3).

`web-test.sh --check` reports whether `flutter build web` can run here (web support enabled); a failure is a decision for the owner (Clarifications #4).

## Data Model

No database and no schema change. One file is written:

`projects/web-test-server/API-GAPS.md`, created on the first note with the heading `# API gaps found with the web test server`, then one line per note:

```
- 2026-12-10T19:42:07Z [bundle-batch] the batch reply has no release date for a found bundle
```

Fields: UTC time (RFC 3339, seconds), screen name (one of `bundle-batch`, `bundle-list`, `robots`), note text. A note is one line: newlines and control characters become a space, length at most `NOTE_MAX_CHARS`.

### Limits (all in `web-test.conf`)

| Key | Value |
|-----|-------|
| `WEB_BIND` | `127.0.0.1:8490` |
| `NOTE_MAX_CHARS` | 500 |
| `NOTE_BODY_MAX_BYTES` | 4096 |
| `PROXY_BODY_MAX_BYTES` | 65536 (the API's own limit is 64 KB and answers 413) |
| `PROXY_SEARCH_BODY_MAX_BYTES` | 262144 (the API's own limit for the robot search, 256 KB: more than 1000 robots must reach the API to get its 400) |
| `API_TIMEOUT_SECONDS` | 10 |

### Endpoints (in `web-test.conf`)

| Key | Value |
|-----|-------|
| `ENDPOINT_NAMES` | `local,cloud` |
| `DEFAULT_ENDPOINT` | `local` |
| `ENDPOINT_local_URL` | empty: `HTTPS_URL` of `cat-ctl.conf` (`https://localhost`) |
| `ENDPOINT_local_TOKEN_FILE` | empty: `STATE_DIR/TOKEN_FILE` of `api.conf` |
| `ENDPOINT_cloud_URL` | empty until the cloud API exists; then an `https://` base address |
| `ENDPOINT_cloud_TOKEN_FILE` | `$HOME/.config/novarc-catalog-api/cloud-token.jwt` |

The endpoint is chosen once, at start, by `run --endpoint NAME` (default `DEFAULT_ENDPOINT`). The launcher resolves its address and token file and passes `--endpoint-name`, `--api-url`, `--token-file` to the server. The page cannot change it, and the proxy never takes a target from a request. The page has no control for the endpoint: the banner is read-only.

Address rules, checked by the launcher and again by the server at start: scheme `https`; a host; no user name or password; no path other than `/`, no query, no fragment. An empty address for the chosen endpoint stops the start with `endpoint cloud: no address set in web-test.conf`. The token file must have mode 600 (checked by the launcher and the server) and be owned by the owner (checked by the launcher; Clarifications #16).

### Migration Steps

1. None.
2. Rollback: delete `catalog-server/web-test/`; `API-GAPS.md` is the owner's notes and stays.

## API Contract

The API of the catalog server is unchanged and is the source of truth: `~/dev/catalog-server/projects/catalog-read-api/TRD.md`, API Contract. This section is the contract of the prototype's own server. All replies are JSON except static files. Every request must carry `Host: 127.0.0.1:<port of WEB_BIND>` or `localhost:<port of WEB_BIND>`; anything else gets 403 (guards against a web page on another site reaching the local server).

### `GET /` and `GET /<file>`

Static files of the Flutter build (`web-test/app/build/web`). `index.html` for `/`. Unknown file: 404 `{"error":"not_found","message":"No such page."}`.

### `POST /proxy/bundle-versions/batch`

**Request:** the API's body, relayed byte for byte, `Content-Type: application/json`.
```json
{"pairs":[{"bundle":"novarc-bundle-luna","version":"7.0.2"}]}
```
**Response:** the API's status, `Content-Type` and body, unchanged (`{"found":[...],"not_found":[...]}` on 200).

### `GET /proxy/bundle-versions?page=&per_page=&bundle=&released=&stage=`

Only these five query keys are forwarded; any other key is dropped. **Response:** the API's status and body (`page`, `per_page`, `total`, `items`).

### `POST /proxy/robots/batch`

**Request / Response:** as for the batch route, with the API's robot body and reply.

### `POST /proxy/robots/search`

**Request:** the API's body, relayed byte for byte, at most `PROXY_SEARCH_BODY_MAX_BYTES`. Only `bundle` is required by the API; the page leaves out every empty filter.
```json
{"bundle":"novarc-bundle-mig-8","version":"8.0.3","stage":"prod","buckets":["<full bucket name>"],"robots":[{"bucket":"<full bucket name>","robot_id":"NovAI-1113"}],"page":1,"per_page":50}
```
**Response:** the API's status and body (`page`, `per_page`, `total`, `items`; each item has `bucket`, `robot_id`, `package`, `version`, `in_catalog`, `released`, `stage`, `snapshot_at`, `last_checked`). The contract is `projects/robot-search/TRD.md` in the catalog-server repository.

### Diagnostics headers on the four proxy replies

Added to every reply of the four `/proxy/...` routes, including the prototype's own error replies, never to other paths:

| Header | Value |
|--------|-------|
| `Server-Timing` | `token;dur=<ms>, api;dur=<ms>, total;dur=<ms>` (an unreached phase is left out) |
| `X-Upstream-Request` | `<METHOD> <path> query=<forwarded keys, comma separated> body=<bytes> auth=<present|none>` |

The page reads them for the Diagnostics panel. They hold no token, no header value and no body.

### `GET /endpoint`

**Response (200):** `{"name":"cloud","address":"https://host","kind":"remote"}`; `kind` is `local` when the host is `127.0.0.1` or `localhost`, `remote` otherwise. It never holds a token or a token path.

### `POST /notes`

**Request** (`Content-Type: application/json`, body at most `NOTE_BODY_MAX_BYTES`):
```json
{"screen":"bundle-list","text":"no way to filter by build_status"}
```
**Response (200):** `{"saved":true}`

### Error replies of the prototype's own server

All use `{"error":"<code>","message":"<fixed text>"}`.

| Code | Condition |
|------|-----------|
| 400 | `invalid_input`: notes body not JSON, screen not in the list, text empty or over `NOTE_MAX_CHARS`, or text contains the token |
| 401 | `token_missing`: the token file is absent or empty (the API's own 401 for a bad or expired token is relayed unchanged) |
| 403 | `host_refused`: the `Host` header is not the server's own address |
| 404 | `not_found`: any other path |
| 405 | `method_not_allowed`: wrong method on a known path |
| 413 | `too_large`: request body over `PROXY_BODY_MAX_BYTES` or `PROXY_SEARCH_BODY_MAX_BYTES` (relayed bodies) or `NOTE_BODY_MAX_BYTES` |
| 502 | `api_unreachable`: connection refused, timeout (`API_TIMEOUT_SECONDS`), reset, or TLS handshake or certificate failure (bad or expired certificate, name mismatch), or a 502 or 504 from the HTTPS front, which means the catalog behind it does not answer (the catalog itself never sends these) |
| 500 | `internal`: anything else, fixed text, no detail |

The page maps these as the PRD's Error display: an API reply (any non-2xx relayed from the API) is shown as status, `error` code and `message`; `api_unreachable` and `token_missing` or a relayed 401 are one sentence each, built from the endpoint's name and kind from `GET /endpoint`. For `local`: `Endpoint local: the API server cannot be reached; check it with cat-ctl.sh status all.` and `Endpoint local: the token was refused; run api-token.sh.` For `cloud`: `Endpoint cloud: the API server cannot be reached; check the address in web-test.conf and the network.` and `Endpoint cloud: the token was refused; renew the file named for cloud in web-test.conf.`

## Security

- **Sensitive data:** the service token (RS256 JWT, 3600 seconds). It is read from the owner-only token file (`STATE_DIR` mode 700, file mode 600, made by `api-token.sh`).
- **Where it goes:** into the `Authorization` header of the outbound request only. It is not in a command-line argument, not in an environment variable of the prototype, not in a log line, not in a response, not in a static file and not in `API-GAPS.md`.
- **Logging:** one line per request: method, path, status, milliseconds. No query string, no body, no header. Exceptions are logged by type only.
- **Responses never contain:** the token, the token's path, the API's request headers, a stack trace. Relayed API replies contain what the API returns (the API returns no secrets).
- **Diagnostics:** the `Server-Timing` and `X-Upstream-Request` headers hold phase times, method, path, query key names, body size and whether a token was sent (`auth=present|none`); never a token, a header value or a body. The panel shows the token as `Bearer ****` or `none`.
- **Notes:** the server refuses a note whose text contains the token value; the line holds only time, screen and text; it never holds a reply body.
- **Endpoints:** the target is fixed at start from `web-test.conf`; no request can name another target; every endpoint must be `https://` and Dart's certificate checks stay on (no bad-certificate callback); the address may hold no user name or password; each endpoint has its own token file, owner-only mode 600, and a token is sent only to its own endpoint. The cloud token is read from a file the owner provides; creating it is outside this tool.
- **Local only:** the prototype's own server binds `127.0.0.1`; the `Host` check blocks DNS-rebinding; `POST /notes` also requires `Content-Type: application/json` (a cross-site form cannot send it).
- **Read-only:** the allow-list is four API routes with fixed methods (the robot search is a POST that only reads); there is no generic proxy path. The prototype can change one local file (`API-GAPS.md`) and nothing in the catalog.
- **New environment variables:** none. New configuration: `web-test.conf` (no secrets), so no `.env.example` entry.
- **External services:** only the active endpoint (the local catalog API, or the cloud one once it exists), with that endpoint's token. pub.dev is contacted by `pub get` at build time only.
- **Dependency audit:** the package versions are pinned by `pubspec.lock`; `dart pub outdated` and `dart pub deps` are read at the first build and any advisory is documented, not suppressed.

## Implementation Plan

> Ordered steps. Each step is a commit boundary. All paths are under `catalog-server/web-test/` unless stated.

Steps 1 to 14 are built. Steps 15 to 18 bring the tool to the installed catalog over HTTPS and add the robot search; where an earlier step differs, Steps 15 to 18 apply.

Steps 12 and 13 (launcher, steps document) and the `Host` check have no acceptance criterion of their own. They trace to the PRD constraints (no secrets, reuse of the `api-*.sh` scripts) and to the owner's rules (every script has `--help`; instructions are one steps table).

### Step 1: Server skeleton, configuration, guards

- **Files:** `server/pubspec.yaml`, `server/bin/server.dart`, `server/lib/config.dart`, `server/lib/token.dart`, `server/lib/guards.dart`, `server/lib/log.dart`, `server/test/guards_test.dart`, `server/test/log_test.dart`, `web-test.conf`, `.gitignore`
- **What:** parse the command-line values (`--bind`, `--endpoint-name`, `--api-url`, `--token-file`, `--notes-file`, `--web-root`, limits); `TokenSource` reads and trims the file on each call; the endpoint address rules and the token-file mode check; the `Host` guard; the fixed error reply builder; the request log middleware (method, path, status, ms).
- **Verify:** `dart analyze` clean; each address rule refusal prints its own message (https required, no user name, no path other than `/`, no query or fragment, not empty) and `guards_test.dart` asserts the text; unit tests of the config parser, the token reader (missing, empty, trimmed), the host guard and the address rules (https accepted; http accepted for 127.0.0.1 and localhost only; user name, path, query, fragment and empty value refused; token file with another mode refused) pass.

### Step 2: Proxy routes, endpoint route and error mapping

- **Files:** `server/lib/proxy.dart`, `server/lib/server.dart`, `server/test/proxy_test.dart`
- **What:** `GET /endpoint`; the three routes (target fixed to the active endpoint), the diagnostics headers (timing taken around the token read, the API call and the whole request), the query allow-list, body relay with the size limit, the outbound `Authorization` header, relay of status, `Content-Type` and body, mapping of connection failures to 502 `api_unreachable`, a missing token to 401 `token_missing`.
- **Verify:** tests against a stub API started inside the test (a local `HttpServer`): relays 200, 400, 401, 503 and 500 unchanged; drops unknown query keys; sends the bearer header; every proxy reply carries the two diagnostics headers with the expected phases and no token; the stub's received request is the only place the token appears; a stopped stub gives 502; a stub with a self-signed certificate reached over `https` gives 502; a missing token file gives 401 before any outbound call; wrong method gives 405.

### Step 3: Notes route

- **Files:** `server/lib/notes.dart`, `server/test/notes_test.dart`
- **What:** `POST /notes` validation (screen list, length, token refusal, JSON content type), one-line formatting, create the file with its heading on first use, append otherwise.
- **Verify:** tests with a temporary directory: line format, heading once, newline and control characters replaced, 400 for bad screen / empty / too long / text containing the token, the written file never contains the token.

### Step 4: Static files and not-found

- **Files:** `server/lib/server.dart`, `server/test/static_test.dart`
- **What:** serve `--web-root` with `shelf_static`; `/` gives `index.html`; unknown path gives the fixed 404; the `Host` guard wraps everything.
- **Verify:** tests with a temporary web root: `/`, a file, an unknown path, a refused `Host`.

### Step 5: Page skeleton, API client, error display

- **Files:** `app/pubspec.yaml`, `app/lib/main.dart`, `app/lib/api_client.dart`, `app/lib/models.dart`, `app/lib/error_display.dart`, `app/lib/notes_field.dart`, `app/test/error_display_test.dart`, `app/test/api_client_test.dart`
- **What:** three-tab shell with a banner showing the endpoint name and address (from `GET /endpoint`); `ApiClient` (same-origin relative URLs through `package:http`); an `ApiResult` that is a success body or a defined error (status, code, message / sentence); the error widget implementing the PRD's Error display, with the sentence chosen by endpoint kind; the notes field widget posting to `/notes`.
- **Verify:** widget tests: each of 400, 503, 500, 401, 502 renders the defined text (the 401 and 502 sentences for both `local` and `cloud`) and leaves the form usable; the banner shows name and address and has no input or control that changes the endpoint; a notes submit calls `/notes` with the screen name.

### Step 6: Bundle batch screen

- **Files:** `app/lib/screens/bundle_batch.dart`, `app/test/bundle_batch_test.dart`
- **What:** multi-line input (one `bundle:version` per line; the `novarc-bundle-` prefix is added when missing, as in `api-client.sh`), submit (the input is sent as typed: an empty or oversized list is not blocked on the page, so the API's 400 is what is shown), found list with each record, not-found list.
- **Verify:** widget test with a fake client: found and not-found rendering; an empty input and more than 200 pairs are sent and the API's 400 is shown.

### Step 7: Bundle list screen

- **Files:** `app/lib/screens/bundle_list.dart`, `app/test/bundle_list_test.dart`
- **What:** bundle, released, stage and per-page as free-text inputs sent as typed (an invalid `stage` reaches the API and its 400 is shown); items in a `ListView.builder` (200 items stay within the 2-second limit); total and page; next and previous page disabled at the ends.
- **Verify:** widget test: filters appear in the request, paging walks to the last page, 200 items render, an invalid `stage` shows the API's 400.

### Step 8: Robot batch screen

- **Files:** `app/lib/screens/robots.dart`, `app/test/robots_test.dart`
- **What:** one reference per line (`ID` or `BUCKET:ID`), sent as typed (an empty list is not blocked on the page); each found robot shows bucket, id, report outcome, snapshot and last-checked times, bundles with components (`installed`, `in_catalog`) and other packages (`is_novarc`); not-found list.
- **Verify:** widget test with a recorded reply of the shape in the API TRD.

### Step 9: SBOM and release notes

- **Files:** `app/lib/bundle_content.dart`, `app/lib/widgets/content_panel.dart`, `app/test/bundle_content_test.dart`, `app/test/content_panel_test.dart`
- **What:** a panel beside every bundle version on the four screens. Opening it sends that pair with `include: ["release_notes", "sbom"]`; the note is shown as plain text, the CycloneDX parts as a list that builds only the rows in view. An error is shown in the panel and opening it again retries.
- **Verify:** tests: one request per opened panel on each screen; note, SBOM, none of both, not in the catalog, API error; a list of 1500 parts scrolls to its end.

### Step 10: Diagnostics panel

- **Files:** `app/lib/diagnostics/recorder.dart`, `app/lib/diagnostics/stats.dart`, `app/lib/diagnostics/panel.dart`, `app/test/diagnostics_test.dart`
- **What:** `ApiClient` records, for each lookup, the browser time (stopwatch from submit to the result being drawn), the parsed `Server-Timing` and `X-Upstream-Request`, and the reply's status, content type and length; the last 100 are kept in memory; `Stats` computes count, errors, minimum, average and 95th percentile per route (nearest-rank); the panel has the three checkboxes and shows the timing line, the request details and the statistics table; every screen embeds the panel.
- **Verify:** unit tests of `Stats` on known sets (including one item, errors, the 100-item limit); widget tests: each checkbox shows and hides its part; the details never show a token value (the fake reply carries a token-like string only in the test's own fake token field, which the panel must not display).

### Step 11: Record view and raw reply (P1, P2)

- **Files:** `app/lib/widgets/record_dialog.dart`, `app/lib/widgets/raw_json.dart`, tests beside them
- **What:** opening a bundle version shows all its fields; a toggle shows the raw JSON the API sent (formatted, as received).
- **Verify:** widget tests: every field of a record appears; the toggle shows the reply.

### Step 12: Launcher script

- **Files:** `web-test.sh`, `web-test.conf`, `../tests/web-test.test.sh`
- **What:** `build` (`dart pub get` and `flutter pub get` when the lock files are older than the pubspecs, `flutter build web` when the sources are newer than the build; prints `already ...` / `created`), `run [--endpoint NAME]` (resolves the endpoint from `web-test.conf` and `api.conf`; for `local` checks `api-token.sh --check` and that the API port answers; for any endpoint checks the address rules, that the token file exists with mode 600, and that the web port is free; then `dart run server/bin/server.dart` with the config values; Ctrl-C stops it), `--check` (prints the same checks as `run` and whether `flutter build web` can run here, then exits), `--help`. Every value comes from `web-test.conf` or `api.conf`.
- **Verify:** `bash -n`; the bash test with fake `dart`, `flutter` and `api-token.sh`: `--help` and an unknown option, each check failing with the script to run, `build` idempotent, `run` starting the server with the expected arguments and none of them being the token; `--endpoint bogus` exits 2; `--endpoint cloud` with an empty address stops with its message; an `http://` non-local address and a token file with the wrong mode are refused, each with the same message text that `guards_test.dart` asserts.

### Step 13: Documentation and the owner's steps document

- **Files:** `web-test/docs/WEB-TEST.md`, `catalog-server/README.md` (index rows)
- **What:** the one steps table (Step, Who, Status, Directory, Command, Expected, If it differs) from nothing to a result on screen, including the timing check in the browser's developer tools and what to do when a check fails.
- **Verify:** every command in the table exists; every expected line matches the script's real output.

### Step 14: Owner test and the gaps file

- **Files:** `projects/web-test-server/API-GAPS.md` (written by the tool as the owner uses it)
- **What:** the owner follows `docs/WEB-TEST.md` against the `local` endpoint (the cloud API does not exist yet; its behavior is covered by the automated tests and a second run once it is deployed); the PRD's live criteria are checked by hand (timing, token absent from browser requests, unreachable API, expired token).
- **Verify:** the table in `docs/WEB-TEST.md` is green; `API-GAPS.md` holds the owner's notes.

### Step 15: HTTPS to the catalog

- **Files:** `server/lib/config.dart`, `server/lib/proxy.dart`, `web-test.sh`, `web-test.conf`, `app/lib/error_display.dart`, `server/test/{guards,proxy,notes,static}_test.dart`, `app/test/*_test.dart` (addresses and texts), `../tests/web-test.test.sh`
- **What:** the address rule accepts `https` only, in the server and the launcher, with the message `endpoint address must be https`. The empty `ENDPOINT_local_URL` resolves to `HTTPS_URL` of `cat-ctl.conf`. For `local` the launcher makes one request to `<address>/bundle-versions` with `curl` and no token, limited by `HTTPS_TIMEOUT_SECONDS`: a 401 proves the front, the catalog and the certificate; anything else fails with `local: the catalog does not answer at <address> over trusted HTTPS: run cat-ctl.sh status all`. The proxy maps an upstream 502 or 504 to `api_unreachable`. The local unreachable sentence names `cat-ctl.sh status all`. The use of `API_BIND` is removed from the launcher.
- **Verify:** `guards_test.dart`: `http://127.0.0.1` and `http://localhost` are refused. `proxy_test.dart`: the stub API runs over HTTPS with a certificate made for the test and trusted only by the test's client; an untrusted certificate gives 502 and the stub sees no request; an upstream 502 and 504 with an empty body give `api_unreachable`; 500 and 503 are relayed unchanged. `error_display_test.dart`: the new sentence. `web-test.test.sh` with a fake `curl`: 401 passes; 502, no answer and a certificate failure each stop the start; no argument of `curl` is the token.

### Step 16: Robot search route

- **Files:** `server/lib/proxy.dart`, `server/lib/config.dart`, `server/lib/server.dart`, `server/lib/notes.dart`, `web-test.conf`, `web-test.sh`, `server/test/{proxy,notes,guards}_test.dart`
- **What:** the route `POST /proxy/robots/search`; each route carries its own body limit; the new limit is a required option, `--proxy-search-body-max-bytes`; `robot-search` joins the screens a note can name.
- **Verify:** the body reaches the stub byte for byte with the token; a body between the two limits passes on the search route and gets 413 on the batch route; a body over the search limit gets 413; `GET` gives 405; a note from `robot-search` is saved.

### Step 17: Robot search screen

- **Files:** `app/lib/screens/robot_search.dart`, `app/lib/widgets/pager.dart`, `app/lib/widgets/record_dialog.dart` (title from `package` when there is no `bundle`), `app/lib/screens/bundle_list.dart`, `app/lib/main.dart`, `app/test/robot_search_test.dart`, `app/test/bundle_list_test.dart`, `app/test/error_display_test.dart`
- **What:** a fourth tab, `Robot search`. Text fields `bundle`, `version`, `stage`, `per_page`; two multi-line fields, `buckets` (one full bucket name per line) and `robots` (one `bucket:robot_id` per line, read by the existing `parseRobots`). Everything is sent as typed: no prefix is added to `bundle`, a `bundle` left empty is not sent, and a `per_page` that is not a whole number is sent as text, so the API's 400 is what is shown. Search goes to page 1; Previous and Next reuse the filters of the last search. The total, page, Previous and Next row moves from the list screen to `pager.dart` and both screens use it. Each item shows `bucket:robot_id`, `package:version`, `in_catalog`, `released`, `stage`, snapshot and last-checked times, and the MOCK panel; tapping it opens every field of the item. A total of 0 shows `No robot matches.`. The Raw JSON switch, notes field and Diagnostics work as on the other screens.
- **Verify:** widget tests: only filled filters are in the request, with their types; paging to the last page and back; a new search returns to page 1; total 0 shows the sentence; the API's 400 is shown and the form stays usable; an item with `stage` null; 200 items render; the lookup is recorded as `POST /robots/search`. The list screen's tests pass unchanged apart from the address.

### Step 18: Documents and the owner's test

- **Files:** `web-test/docs/WEB-TEST.md`, `guides/TEST-LAPTOP-WEB-APP.md`, `catalog-server/README.md`
- **What:** both documents start from the installed catalog (`cat-ctl.sh status all`) instead of `api-run.sh`; the search tab is in the tables of screens and inputs; the failure steps use `cat-ctl.sh stop server`, `stop https` and the matching `start`. The robot search is tested with the mock robots: `robot-mock.sh generate` and `load` before, `remove` after, because no real robot reports a bundle until it runs ghost 6.1.6 build 207 or later. `TEST-LAPTOP-WEB-APP.md` is the owner's run; `WEB-TEST.md` is the reference.
- **Verify:** every command exists; every expected line matches the real output; the owner's run passes against the installed catalog.

## Test Plan

### Unit Tests

| Test | File | PRD Criterion |
|------|------|---------------|
| Config parser, token reader, host guard, endpoint address rules, token-file mode | `server/test/guards_test.dart` | token not in log, `Host` check, bad address refuses to start |
| Proxy relays 200/400/401/503/500 unchanged; query allow-list; bearer header; 502 when stopped; 401 `token_missing`; 405; `GET /endpoint`; target fixed, never taken from a request | `server/test/proxy_test.dart` | 400 reply display, 503/500 reply display, API unreachable, token refused, cannot change catalog data |
| Notes validation, format, token refusal | `server/test/notes_test.dart` | gap note criterion, no token in files |
| Static files and 404 | `server/test/static_test.dart` | token appears in no served file |
| Log lines hold no token, query or body | `server/test/log_test.dart` | token not in log output |
| Stats on known sets; checkboxes show and hide their parts; no token value in the details | `app/test/diagnostics_test.dart` | Timing, Request details and Statistics criteria |
| Error display for 400, 401, 502, 503, 500 | `app/test/error_display_test.dart` | all error criteria |
| Batch screen found / not found | `app/test/bundle_batch_test.dart` | batch criterion |
| List screen filters and paging, 200 items | `app/test/bundle_list_test.dart` | list criterion, 2 seconds (render side) |
| Robot screen fields | `app/test/robots_test.dart` | robot criterion |
| Robot search: filters sent, paging, no match, 400, fields | `app/test/robot_search_test.dart` | robot search, no match, empty filter and refused search criteria |
| HTTPS only, untrusted certificate, 502 and 504 from the front | `server/test/guards_test.dart`, `server/test/proxy_test.dart` | HTTPS address, untrusted certificate, stopped catalog behind the front |
| SBOM parts and licences; the panel on the four screens, its texts, errors and retry | `app/test/bundle_content_test.dart`, `app/test/content_panel_test.dart` | SBOM and release notes criterion |
| Same-origin URLs and the result types of `ApiClient` (the diagnostics headers are parsed and tested in Step 10) | `app/test/api_client_test.dart` | all error criteria |
| Notes field posts with the screen name | `app/test/error_display_test.dart` (notes group) | gap note criterion |

### Integration Tests

| Scenario | Tool | PRD Criterion |
|----------|------|---------------|
| Launcher checks, build idempotency, server arguments without the token | `tests/web-test.test.sh` (fake dart, flutter, curl, api-token.sh) | token not on a command line |
| Server against a stub API in one process, full request through the proxy | `server/test/proxy_test.dart` | all four lookups reach the API with the token |
| Real API, real token, real browser by the owner: four lookups (the robot search with the mock robots), the filters, 2-second timing read from the Diagnostics panel, the browser's network tab holds no token, API stopped, token expired | Manual, `docs/TEST-LAPTOP-WEB-APP.md` | timing, token in no browser request, unreachable, token refused, live lookups |

Automated browser tests are out of scope (PRD Non-Goals); the owner's manual run is the end-to-end test.

## Rollout

- [x] Owner runs `./web-test.sh build` (downloads packages, builds the page)
- [x] Owner runs `./web-test.sh run` (`local` endpoint) and follows `docs/TEST-LAPTOP-WEB-APP.md`
- [x] Smoke test: open the page, run one lookup per screen
- [ ] Rollback plan: stop the server (Ctrl-C); delete `catalog-server/web-test/`; nothing else was installed or changed

## Clarifications

| # | Step | Question | Answer | Source | Date |
|---|------|----------|--------|--------|------|
| 1 | 1 | Folder name | `catalog-server/web-test/` | Owner, /trd-review | 2026-12-10 |
| 2 | 1 | Port | `127.0.0.1:8490` | Owner, /trd-review | 2026-12-10 |
| 3 | 12 | Download from pub.dev | Accepted; the owner runs the first build | Owner, /trd-review | 2026-12-10 |
| 4 | 12 | Is `flutter build web` possible here | Reported by `web-test.sh --check`; a failure is the owner's decision | Owner, /trd-review | 2026-12-10 |
| 5 | 1 | Token read | On every request | Owner, /trd-review | 2026-12-10 |
| 6 | 1, 12 | How the endpoint is chosen | Named endpoints (`local`, `cloud`) in `web-test.conf`, `run --endpoint NAME`, default `local`; banner on every screen; fixed at start, not changeable from the page | Owner, /trd-review | 2026-12-10 |
| 7 | 1, 12 | Token for the cloud endpoint | One token file per endpoint; how the cloud token is made is outside this tool | Owner, /trd-review | 2026-12-10 |
| 8 | 1, 12 | Cloud address rule | `https://` required except for 127.0.0.1 and localhost; the real address is a configuration value set when the cloud API exists | Owner, /trd-review | 2026-12-10 |
| 9 | 1 | How packages enter `server/pubspec.yaml` and get downloaded | The agent writes the pubspec with open version ranges (`shelf ^1.4.0`, `shelf_static ^1.1.0`, `http ^1.0.0`, `test ^1.24.0`); the owner runs `dart pub get` once in `catalog-server/web-test/server`, which writes `pubspec.lock` | user | 2026-12-10 |
| 10 | 1 | Contents of `web-test/.gitignore` | `.dart_tool/`, `build/`, `.flutter-plugins*`, `*.log`; `pubspec.lock` stays tracked | user | 2026-12-10 |
| 11 | 1 | Request log line format | `2026-12-10T19:42:07Z GET /proxy/bundle-versions 200 12ms` to standard output (UTC time, method, path, status, milliseconds) | user | 2026-12-10 |
| 12 | 1 | Token file exists but is unreadable | Treated as missing: 401 `token_missing` | user | 2026-12-10 |
| 13 | 1 | Bind host other than `127.0.0.1` or `localhost` | Refused at start | user | 2026-12-10 |
| 14 | 1 | A limit missing from the command line | Refused at start, naming the missing key; no defaults in code | user | 2026-12-10 |
| 15 | 1 | Server start-up check of the token file | The file must exist with mode 600, as in the launcher | user | 2026-12-10 |
| 16 | 1, 12 | Owner check of the token file | `dart:io` gives the mode but not the owner: the server checks mode 600 only; the launcher checks the owner with `stat` | user | 2026-12-10 |
| 17 | 2 | Outbound request headers | `Authorization` and, for POST, `Content-Type: application/json`; nothing else is passed on | user | 2026-12-10 |
| 18 | 2 | Precision of `Server-Timing` `dur` | Milliseconds with one decimal, for example `dur=9.4` | user | 2026-12-10 |
| 19 | 2 | `X-Upstream-Request` when nothing was sent upstream (401, 405, 413) | Both diagnostics headers stay on every proxy reply; the value is the literal `not-sent` | user | 2026-12-10 |
| 20 | 2 | API answers with a redirect | Never followed; the 3xx reply is relayed as received | user | 2026-12-10 |
| 21 | 2 | Self-signed certificate for the TLS test | Generated with `openssl` into a temporary folder at test time and deleted; no key file committed; the test is skipped when `openssl` is missing | user | 2026-12-10 |
| 22 | 2 | Fixed texts of the prototype's own errors | 401 "The token file is missing or empty."; 405 "Method not allowed."; 413 "Request body too large."; 502 "The API server cannot be reached."; 404 "No such page." | user | 2026-12-10 |
| 23 | 2 | A repeated allowed query key | Every occurrence is forwarded as received; `query=` lists each key name once | user | 2026-12-10 |
| 24 | 3 | Status for a missing or wrong `Content-Type` on `POST /notes` | 400 `invalid_input`, the same code as a body that is not JSON | user | 2026-12-10 |
| 25 | 3 | Trimming and length of the note text | Trim leading and trailing whitespace, then check for empty; the length counts characters, not bytes; a note over `NOTE_MAX_CHARS` is refused, not cut | user | 2026-12-10 |
| 26 | 3 | Extra keys, and a `screen` or `text` that is missing or not a string | Extra keys are ignored; a missing or non-string `screen` or `text` gives 400 `invalid_input` | user | 2026-12-10 |
| 27 | 3 | Folder of `API-GAPS.md` missing | Created | user | 2026-12-10 |
| 28 | 3 | Token check when the token file is missing or empty | Skipped; the note is saved | user | 2026-12-10 |
| 29 | 3 | `application/json; charset=utf-8` | Accepted: `application/json` with any parameters | user | 2026-12-10 |
| 30 | 3 | File layout | Heading, a blank line, then one line per note, each ending with a newline | user | 2026-12-10 |
| 31 | 4 | Web root missing at start | The server refuses to start with `error: web root is missing: <path>`; the handler itself tolerates a missing folder and answers 404 | user | 2026-12-10 |
| 32 | 4 | Methods answered for static files | `GET` and `HEAD` only; any other method on a static path gives 405 `method_not_allowed` with `allow: GET, HEAD` | user | 2026-12-10 |
| 33 | 4 | Caching of static files | `Cache-Control: no-store` | user | 2026-12-10 |
| 34 | 4 | Reserved paths | `/endpoint`, `/notes` and everything under `/proxy/` are never served from the web root; an unknown `/proxy/...` is a 404 | user | 2026-12-10 |
| 35 | 5 | How the web scaffold is made | `flutter create --no-pub --platforms=web --project-name web_test_app .` once in `app/`; the counter app, its test and `analysis_options.yaml` are removed; `web/` and `.metadata` are kept | user | 2026-12-10 |
| 36 | 5 | The web test server cannot be reached by the page | "The web test server cannot be reached; check that it is still running." | user | 2026-12-10 |
| 37 | 5 | A reply that is not the expected JSON | `HTTP <status>` and "The reply was not the expected JSON." | user | 2026-12-10 |
| 38 | 5 | Tab labels and content until Steps 6 to 8 | "Bundle batch", "Bundle list", "Robots"; each shows "This screen is added in a later step." and the notes field | user | 2026-12-10 |
| 39 | 5 | Notes field after a save or a failure | A save clears the field and shows "Note saved."; a failure keeps the text and shows the error as defined | user | 2026-12-10 |
| 40 | 5 | Banner format | `Endpoint: local (https://localhost)`; a `remote` endpoint uses an orange banner | user | 2026-12-10 |
| 41 | 5 | Material library for the page | `material_ui` (the supported package; `package:flutter/material.dart` is deprecated in Flutter 3.50.0); added to the page packages | user | 2026-12-10 |
| 42 | 5 | Package versions | The latest, even where the PRD and TRD name none: the owner owns the project and has told the agent not to stall on package choices | user | 2026-12-10 |
| 43 | 6 | Input lines | Trimmed; blank lines skipped; a line without a colon is sent with an empty version (the API's 400 is shown) | user | 2026-12-10 |
| 44 | 6 | Submit while a request runs | The button is disabled until the reply arrives | user | 2026-12-10 |
| 45 | 6 | Prefix rule | `novarc-bundle-` is added to the bundle when it does not start with it, including an empty bundle | user | 2026-12-10 |
| 46 | 6 | Found and not-found display | A found record shows `bundle:version`, stage, released and its components (package and pinned version); a not-found pair shows `bundle:version`; headings carry the counts | user | 2026-12-10 |
| 47 | 7 | Empty filter fields | Left out of the query, so the API default applies | user | 2026-12-10 |
| 48 | 7 | Paging and filters | Search goes to page 1; next and previous reuse the filters of the last search, not the text now in the fields | user | 2026-12-10 |
| 49 | 7 | Paging limits | Next is disabled when `page * per_page >= total`; previous when `page <= 1`; both while a request runs | user | 2026-12-10 |
| 50 | 7 | List display | Header `Total: N, page P`; each item shows `bundle:version`, stage and released | user | 2026-12-10 |
| 51 | 8 | Robot reference parsing | Trimmed; blank lines skipped; text before the first colon is the `bucket`, the rest the `robot_id`; a line without a colon is only the `robot_id` | user | 2026-12-10 |
| 52 | 8 | Robot display | Each found robot is a card: `bucket:robot_id`, report outcome, snapshot and last-checked times (`none` when null), bundles (`in_catalog`) with components (`installed`), other packages (`is_novarc`); a not-found reference shows `bucket:robot_id` or `robot_id`; headings carry the counts | user | 2026-12-10 |
| 53 | 9 | SBOM content | The parts of the stored CycloneDX document: name, version, licences, nested parts indented | catalog-server `projects/release-notes/PRD.md` | 2026-12-29 |
| 54 | 9 | Release notes | The stored text as plain text, with author and date | catalog-server `projects/release-notes/PRD.md` | 2026-12-29 |
| 55 | 9 | Panel form | A collapsed expansion tile `SBOM and release notes`; the content is asked for when opened | user | 2026-12-10 |
| 56 | 10 | Checkbox defaults | All three off when the page opens | user | 2026-12-10 |
| 57 | 10 | Where the panel sits | One panel in the shell below the tabs, visible on every screen, sharing one session list | user | 2026-12-10 |
| 58 | 10 | How lookups are recorded | The recorder lives on `ApiClient`; a screen records its lookup after the frame that draws the result; notes posts are not lookups | user | 2026-12-10 |
| 59 | 10 | Line formats | Lookups newest first, numbered; timing `browser 12.3 ms; token 0.1, api 9.4, total 9.9 ms`; details `sent: <X-Upstream-Request>; reply: <status> <content type> <n> bytes`; `no reply` when none came; `-` for a missing value | user | 2026-12-10 |
| 60 | 11 | How a record opens | Tapping the `bundle:version` line on the batch, list and robots screens; a robot bundle with `record: null` is not tappable | user | 2026-12-10 |
| 61 | 11 | Record dialog content | Every key of the record in received order as `key: value`; `null` shown as `null`; lists and objects as compact JSON on one line | user | 2026-12-10 |
| 62 | 11 | Raw JSON toggle | A switch below each screen's results (off at first) showing the whole reply body indented with 2 spaces; the dialog has its own switch for the record | user | 2026-12-10 |
| 63 | 12 | Whether `flutter build web` can run | `flutter --version` works and `flutter config --list` does not say `enable-web: false`; a real build is the full proof | user | 2026-12-10 |
| 64 | 12 | Lock files after `pub get` | The launcher touches `pubspec.lock` after a successful `pub get`, so an unchanged lock file does not repeat the work | user | 2026-12-10 |
| 65 | 12 | `web-test.conf` parsing | `KEY=value`; a leading `$HOME` expanded; a relative path is relative to the conf's folder; an unknown key is refused; the script lives in `catalog-server/web-test/` and the test in `catalog-server/tests/` | user | 2026-12-10 |
| 66 | 13 | Name and place of the final steps document | `catalog-server/web-test/docs/WEB-TEST.md` as the TRD says; it replaces the working file `web-test/server/docs/STEPS.md`, which is deleted so one document owns the procedure | user | 2026-12-10 |
| 67 | 13 | README test line | The launcher test ends with `passed N, failed 0`, the form the README names | user | 2026-12-10 |
| 68 | 14 | `released` filter control | A three-choice `SegmentedButton` (any, true, false) replaces the free-text field; `any` is the default and sends no `released` key; the other filters stay free text | user | 2026-12-11 |
| 69 | 15 | Plain `http://` for a local address | Refused: every endpoint is `https://`, on this machine too (replaces the exception for 127.0.0.1 and localhost in 6 and 8) | user | 2026-12-28 |
| 70 | 15 | HTTPS for the page itself | No: the page stays at `http://127.0.0.1:8490/`; only the connection to the catalog is HTTPS | user | 2026-12-28 |
| 71 | 15 | Sign-in | None: the page opens only from the laptop | user | 2026-12-28 |
| 72 | 16, 17 | Robot search | Added as the fourth lookup | user | 2026-12-28 |

## Traceability Matrix

| PRD Acceptance Criterion | TRD Step | Test |
|--------------------------|----------|------|
| Batch lookup shows found / not found within 2 s | 2, 5, 6 | `bundle_batch_test.dart`, Diagnostics timing (manual) |
| List filters, total, paging within 2 s | 2, 5, 7 | `bundle_list_test.dart`, Diagnostics timing (manual) |
| Robot lookup shows fields within 2 s | 2, 5, 8 | `robots_test.dart`, Diagnostics timing (manual) |
| Robot search shows the robots, total and paging within 2 s | 16, 17 | `proxy_test.dart`, `robot_search_test.dart`, Diagnostics timing (manual) |
| Robot search with no match says so | 17 | `robot_search_test.dart` |
| An empty search filter is not sent | 17 | `robot_search_test.dart` |
| Refused search (no bundle, no prefix, over 1000 robots) shows the API's 400 | 16, 17 | `proxy_test.dart`, `robot_search_test.dart`, manual |
| Local address is `https://localhost` | 15 | `web-test.test.sh`, manual |
| Untrusted certificate: unreachable sentence, no token sent, no plain HTTP | 15 | `proxy_test.dart`, `web-test.test.sh` |
| Front runs, catalog stopped: unreachable sentence | 15 | `proxy_test.dart`, manual |
| Over 200 / empty / refused filter shows the API's 400 as defined | 2, 5 | `proxy_test.dart`, `error_display_test.dart` |
| Stub API 503 or 500 shown as defined | 2, 5 | `proxy_test.dart`, `error_display_test.dart` |
| API not reachable shows the sentence naming the endpoint and its hint (local or cloud) | 2, 5 | `proxy_test.dart`, `error_display_test.dart` |
| Missing or expired token shows the sentence naming the endpoint and its hint (`api-token.sh` for local) | 1, 2, 5 | `proxy_test.dart`, `error_display_test.dart` |
| Timing checkbox shows browser and server times | 2, 10 | `proxy_test.dart`, `diagnostics_test.dart` |
| Request details checkbox shows the request that reached the API and the reply, no token value | 2, 10 | `proxy_test.dart`, `diagnostics_test.dart` |
| Statistics checkbox shows per-route count, errors, min, average, p95, max | 10 | `diagnostics_test.dart` |
| SBOM and release notes, or a text that there is none | 9 | `content_panel_test.dart` |
| Token in no browser request or served file | 1, 2, 4 | `static_test.dart`, `proxy_test.dart`, manual network tab |
| Active endpoint's name and address shown on every screen | 2, 5, 12 | `proxy_test.dart` (`/endpoint`), `error_display_test.dart`, `web-test.test.sh` |
| Bad or empty endpoint address refuses to start | 1, 12, 15 | `guards_test.dart`, `web-test.test.sh` |
| No endpoint change from the page; no lookup to another address | 1, 2, 5 | `proxy_test.dart` (target fixed; request cannot name one), `error_display_test.dart` (banner read-only) |
| A token goes only to its own endpoint | 1, 2, 12 | `proxy_test.dart`, `web-test.test.sh` |
| Token not in server log, command line or written file | 1, 3, 12 | `log_test.dart`, `notes_test.dart`, `web-test.test.sh` |
| Tool cannot create, change or delete catalog data | 2 | `proxy_test.dart` (only four routes, fixed methods; other paths 404/405) |
| A note is added to `API-GAPS.md` with text, screen and time | 3, 5 | `notes_test.dart`, `error_display_test.dart` |
| P1: open a record's full fields | 11 | `record_dialog` test |
| P2: raw JSON on demand | 11 | `raw_json` test |
