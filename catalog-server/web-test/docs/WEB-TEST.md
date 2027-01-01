# The web test server for the catalog read API

A local page for looking at what the catalog read API returns: the four lookups (bundle batch, bundle list, robots, robot search), the SBOM and release notes of a version, and a Diagnostics panel. It is a prototype to design the real UI, not a product. TRD: `projects/web-test-server/TRD.md`.

Run all commands from `~/dev/scripts/catalog-server`.

---

## 1. What it is

| Part | Where | What it does |
|------|-------|--------------|
| `./web-test/web-test.sh` | this folder's parent | `build`, `run [--endpoint NAME]`, `--check`, `--help` |
| `web-test/web-test.conf` | same | port, files, limits, the endpoints `local` and `cloud` and their token files |
| web test server | `web-test/server/` (Dart) | serves the page, relays the four lookups to the chosen API over HTTPS and adds the token |
| page | `web-test/app/` (Flutter web) | the screens; it never sees the token |

The endpoint (`local` or `cloud`) is chosen once when the server starts and cannot be changed from the page. Each endpoint has its own token file (owner only, mode 600). The token is read from that file on every request, goes only into the `Authorization` header of the request to the API, and is never on a command line, in a log line, in a reply or in a served file.

---

## 2. First time on the local endpoint: from nothing to a result on screen

The local endpoint is the installed catalog at `https://localhost` ([TEST-LAPTOP-CATALOG.md](../../guides/TEST-LAPTOP-CATALOG.md)). Its address is `HTTPS_URL` in `cat-ctl.conf`. Every endpoint address is `https://`, and its certificate must be trusted by this machine.

| Step | Who | Status | Directory | Command | Expected | If it differs |
|------|-----|--------|-----------|---------|----------|---------------|
| 1 | You | Once | `catalog-server` | `bash tests/web-test.test.sh` | last line `passed 53, failed 0` | send the lines that start with `FAIL` |
| 2 | You | Once | `catalog-server` | `./web-test/web-test.sh build` | `dart pub get`, `flutter pub get` and `flutter build web` each end in `created` or `already`; the first run downloads packages and compiles, and takes minutes | the failing tool prints its own error; run it in its folder (`web-test/server` or `web-test/app`) |
| 3 | You | Each session | `catalog-server` | `./api-token.sh` | `token: already valid` or `token: created` | `no signing key pair`: run `./api-keys.sh` |
| 4 | You | Each session | `catalog-server` | `./cat-ctl.sh status all` (asks for sudo) | `https://localhost: answers 401 without a token`; exit `0` | `./cat-ctl.sh start all` |
| 5 | You | Each session | `catalog-server` | `./web-test/web-test.sh --check` | every line is `log`, last line `check: everything is in place` | each failing line names the script to run: `run api-token.sh`, `run cat-ctl.sh status all`, `run web-test.sh build` |
| 6 | You | Each session | `catalog-server` | `./web-test/web-test.sh run` (stays busy) | `listening on http://127.0.0.1:8490 endpoint local https://localhost` | a check line names what is wrong (section 5) |
| 7 | You | Each session | browser | open `http://127.0.0.1:8490/` | a green banner `Endpoint: local (https://localhost)` and four tabs | no page: look at the terminal of step 6 |
| 8 | You | Each session | browser | on a tab, enter values and press the button | the result lists, or a defined error message (section 5) | see section 5 |
| 9 | You | End | terminal of step 6 | Ctrl-C | the web test server stops; the catalog keeps running | |

What to enter:

| Tab | Input | Result |
|-----|-------|--------|
| Bundle batch | one `bundle:version` per line; `novarc-bundle-` is added when missing | found records and a not-found list |
| Bundle list | free-text `bundle`, `stage`, `per_page`; `released` as a choice any, true or false; then Search | items, `Total: N, page P`, Next and Previous |
| Robots | one `robot_id` or `bucket:robot_id` per line; `bucket` is the full bucket name, for example `novarc-data-us-west-2-novai-test` | each robot with bundles, components and other packages, and a not-found list |
| Robot search | `bundle` with its `novarc-bundle-` prefix; optional `version`, `stage`, `per_page`, `buckets` (one full bucket name per line) and `robots` (one `bucket:robot_id` per line) | the robots that have the bundle, `Total: N, page P`, Next and Previous; `No robot matches.` for a total of 0 |

The robot search sends every filter as typed and leaves out the empty ones. A real robot appears in it only when it runs ghost 6.1.6 build 207 or later; until then use the mock robots ([DATABASE.md](../../docs/DATABASE.md), section 6).

Every `bundle:version` line, and every item of the robot search, opens its full record when tapped. Each result has a Raw JSON switch. Every bundle version has a closed panel `SBOM and release notes`. Opening it asks the API for that one version (`POST /bundle-versions/batch` with `include`) and shows the note as written, with author and date, and the parts of the SBOM with version and licence, a part inside another one indented. `No release notes.` and `No SBOM.` mean that the catalog holds none.

Resting the mouse on a tab shows what the tab is for and what to enter.

### Page API

The link API, top right, opens `/#/api`: the four endpoints of the catalog with their parameters, errors and an example, and a button that downloads the same description for Postman (OpenAPI 3.0). Both come from one file, `app/web/openapi.json`; a change of the API is made there. Importing it in Postman shows the endpoints; the API itself stays internal and answers only on the machine that runs the catalog.

### Version

The last line of the page shows the version, when the page was built and, on the host, when its package was installed, in the time of the browser.

`WEB_BASE_VERSION` in `package/package.conf` is the one place of the version:

| When | Version | Example |
|------|---------|---------|
| a new feature starts | next minor, `-rc1` | `1.0.0` to `1.1.0-rc1` |
| only a fix | next patch, `-rc1` | `1.1.0` to `1.1.1-rc1` |
| another build is handed over for the same test | next rc | `1.1.0-rc1` to `1.1.0-rc2` |
| the owner's test has passed | without `-rc` | `1.1.0-rc2` to `1.1.0` |

The package is named `1.1.0~rc1+<hash of the sources>`: `~` makes Debian sort an rc before its final version, and the hash gives every changed build another name.

### After a change to the page

The web test server reads the page files from disk on every request and sends `cache-control: no-store`, so it needs no restart.

| Step | Who | Directory | Command or action | Expected | If it differs |
|------|-----|-----------|-------------------|----------|---------------|
| 1 | You | `catalog-server`, a new terminal | `./web-test/web-test.sh build` | each part ends in `created` or `already`; `flutter build web` ends in `created` | the failing tool prints its own error |
| 2 | You | browser | reload with Ctrl+Shift+R | the changed page shows | send a screenshot |

---

## 3. Checks in the browser

| Step | Who | Status | Where | What to do | Expected | If it differs |
|------|-----|--------|-------|------------|----------|---------------|
| 1 | You | To do | page | tick Timing, Request details and Statistics in the Diagnostics panel, then make a lookup | for the lookup: `browser <ms> ms; token ..., api ..., total ... ms`, and `sent: <METHOD> <path> query=<keys> body=<bytes> auth=present; reply: <status> <content type> <bytes> bytes`; a row per route with count, errors, min, avg, p95, max | send what you see |
| 2 | You | To do | page | read the `browser` time of a lookup of up to 200 items on the local endpoint | under 2000 ms | send the numbers |
| 3 | You | To do | browser developer tools, Network tab | open a lookup request and its Headers | no `Authorization` header and no token text anywhere in the request or the reply | stop and tell me: this is a defect |
| 4 | You | To do | `catalog-server` | `./cat-ctl.sh stop server`, then make a lookup; afterwards `./cat-ctl.sh start server` | `Endpoint local: the API server cannot be reached; check it with cat-ctl.sh status all.` | send what you see |
| 5 | You | To do | `catalog-server` | `./api-token.sh --new --ttl 1`, wait 35 seconds (the API allows 30 seconds of clock leeway), then make a lookup | `Endpoint local: the token was refused; run api-token.sh.` | send what you see |
| 6 | You | To do | `catalog-server` | `./api-token.sh --new`, then make a lookup | the result again, with no restart of the server | send what you see |

---

## 4. The cloud endpoint

Use it when the cloud API exists.

| Step | Who | Status | Directory | Command | Expected | If it differs |
|------|-----|--------|-----------|---------|----------|---------------|
| 1 | You | Once | `catalog-server/web-test` | set `ENDPOINT_cloud_URL` in `web-test.conf` to the `https://` base address (no path, no query, no user name) | | the launcher names the rule that is broken |
| 2 | You | Once | `~/.config/novarc-catalog-api` | put the cloud token in `cloud-token.jwt` (or the file named by `ENDPOINT_cloud_TOKEN_FILE`), owner only, mode 600 | how the token is made is outside this tool | `token file must have mode 600` |
| 3 | You | Each session | `catalog-server` | `./web-test/web-test.sh run --endpoint cloud` | `listening on http://127.0.0.1:8490 endpoint cloud https://...` | a check line names what is wrong |
| 4 | You | Each session | browser | open `http://127.0.0.1:8490/` | an orange banner `Endpoint: cloud (https://...)` | |

The cloud endpoint needs no local catalog and no `./api-token.sh`. The 2-second limit applies to the local endpoint only; for the cloud the Diagnostics panel shows the times.

---

## 5. When something fails

| Message | Cause | What to do |
|---------|-------|------------|
| `unknown endpoint: NAME (choose from local,cloud)` | the name is not in `ENDPOINT_NAMES` | use a listed name |
| `endpoint cloud: no address set in web-test.conf` | `ENDPOINT_cloud_URL` is empty | set it (section 4, step 1) |
| `endpoint address must be https` | an `http://` address, on this machine too | use `https://` |
| `endpoint address must not hold a user name or password`, `... must have no path other than /`, `... must have no query or fragment` | the address has more than a host and port | give the base address only |
| `token file is missing: PATH` | the endpoint's token file does not exist | local: `./api-token.sh`; cloud: section 4, step 2 |
| `token file must have mode 600 and be yours: PATH` | wrong mode or owner | `chmod 600` the file (it must be yours) |
| `local: the token is not valid: run api-token.sh` | expired or missing token | `./api-token.sh` |
| `local: the catalog does not answer at https://localhost over trusted HTTPS: run cat-ctl.sh status all` | the catalog or its HTTPS front is stopped, or its certificate is not trusted | `./cat-ctl.sh status all`, then `./cat-ctl.sh start all` |
| `web port: something already listens on 127.0.0.1:8490` | the server runs already, or another program has the port | stop it, or change `WEB_BIND` |
| `web root is missing: PATH: run web-test.sh build` | the page is not built | `./web-test/web-test.sh build` |
| `flutter build web: web support is off` | Flutter's web support is switched off | `flutter config --enable-web` |

Messages on the page:

| Message | Cause |
|---------|-------|
| `HTTP <status> <code>: <message>` | the API refused the request (for example 400 for an empty list, more than 200 pairs, a bad `stage`); the form stays usable |
| `Endpoint local: the token was refused; run api-token.sh.` | the API answered 401 on the local endpoint |
| `Endpoint <name>: the token was refused; renew the file named for <name> in web-test.conf.` | 401 on another endpoint |
| `Endpoint local: the API server cannot be reached; check it with cat-ctl.sh status all.` | the web test server cannot reach the local API |
| `Endpoint <name>: the API server cannot be reached; check the address in web-test.conf and the network.` | the same for another endpoint |
| `The web test server cannot be reached; check that it is still running.` | the page cannot reach its own server |
| `HTTP <status>: The reply was not the expected JSON.` | the reply was not what the page expects |

---

## 6. Limits of this prototype

- It reads the catalog through the four API routes only and changes nothing in the catalog. It writes no file.
- The text of a release note is shown as plain text; Markdown is not turned into headings or lists.
- The limit of 10 versions per request with SBOM is not reached from the page: a panel asks for one version.
- `--check` reports whether `flutter build web` can run from Flutter's own settings; only a real `build` proves it.
- The Diagnostics panel keeps the last 100 lookups of the open page; nothing is saved.
