# TRD: Web test app on the dev host

**Status:** Approved
**Author:** SCRIPT HUB-111
**Date:** 2026-12-28
**Related PRD:** [PRD.md](PRD.md)

---

## Architecture Overview

```
Laptop                                   catalog-dev
Chrome -> http://catalog-dev ------------> app, port 80 (AWS firewall: owner's address only)
                                             -> https://localhost (HTTPS front, 127.0.0.1:443)
                                                  -> catalog server 127.0.0.1:8480
catalog-host.sh -- SSH --> packages, public key, token file
```

The owner's flow:

| Command on the laptop | Result |
|---|---|
| `./cat-ctl.sh deploy` | Builds the three packages, installs them on `catalog-dev`, turns on the HTTPS front, sends a token, starts the app |
| `./catalog-host.sh token` | Renews the token |

Then `http://catalog-dev` in Chrome. The web port is opened once in the AWS firewall.

## Stack Decisions

| Decision | Choice | Rationale |
|----------|--------|-----------|
| App on the host | One program from `dart compile exe`, plus the built Flutter page | No Dart or Flutter on the host. Tried on the laptop: 8 MB, needs glibc 2.18, and a lookup through `https://localhost` returned 200 with the system's trusted certificates |
| Package | `novarc-catalog-web-test`, built with `dpkg-deb` | No new tool |
| Package version | `1.0.0+<hash of the app's sources, settings and package files>` | A changed app always gets a new version, so the install's version check sees it |
| Settings | The service file is made from a template and `web-test.conf` at build time | One place for port and limits |
| Account | `novarc-web-test`, a system account of its own, not in group `novarc` | It cannot read the catalog's database password or AWS files |
| Access | The app itself listens on port 80 of the host; the AWS firewall lets in the owner's address only | HOST-39; no extra program, and no change to the HTTPS front |
| Names the app accepts | The names in its settings (`catalog-dev`) and any plain IP address; every other name gets 403, as today | The IP address can change after a stop and start; refusing other names stops a foreign web page from using the app |
| With the domain, later | The HTTPS front takes the domain name and passes it to the app, which goes back to listening on 127.0.0.1 | The app's address changes in settings only |
| Token | Signed on the laptop into its own file, sent as a file | HOST-28 and HOST-40; the laptop's test token stays separate |

## Files on the host

| Path | Owner, mode | Holds | Removed by |
|------|-------------|-------|------------|
| `/opt/novarc/catalog-web-test/server` | root, 755 | The program | package removal |
| `/opt/novarc/catalog-web-test/web/` | root, 644 | The page | package removal |
| `/usr/lib/systemd/system/novarc-catalog-web-test.service` | root, 644 | The service | package removal |
| `/etc/novarc/catalog-web-test/token.jwt` | app account, 600, in a 700 directory | The token | `purge` |
| `/var/lib/novarc-catalog-web-test/API-GAPS.md` | app account, 600, in a 700 directory | The notes | `purge --database` |

The service starts after the HTTPS front, restarts on failure, and starts at boot. It is skipped while no token file exists. It can write only to its notes directory. It may open port 80 without being root (`CAP_NET_BIND_SERVICE`), and has no other extra right.

## Data Model

No change.

## API Contract

No change to the app's or the catalog's routes. The app is started with `--endpoint-name catalog-dev --api-url https://localhost --bind 0.0.0.0:80 --page-hosts catalog-dev`. `--page-hosts` is new; without it the app refuses to listen on anything but this machine, so the laptop's behavior stays.

## Security

- The private key is read only by `api-token.sh` on the laptop. The install refuses a public key file that holds a private key, as today.
- The token goes to the host with `scp` as a 0600 file into a new 0700 directory, is moved to its place, and the directory is deleted. It is never an argument, never printed and never logged.
- The HTTPS front and the catalog listen on 127.0.0.1 only. Only the app is reachable from outside, on port 80, and the AWS firewall limits it to the owner's internet address. There is no sign-in: anyone who shares that address can open the page. It can read the catalog and add notes, nothing else.
- Until the domain exists, page and results travel unencrypted between the laptop and the host (accepted by the owner). The token stays between the app and the catalog, over HTTPS inside the host.
- The package content check refuses names and texts of keys, tokens and passwords, as for the server package. The page's own text is excluded from the text check: it names the token in its messages.

## Implementation Plan

### Step 1: The app's package

- **Files:** `catalog-server/lib/web-package.sh` and `catalog-server/lib/web-conf.sh` (new), `catalog-server/web-test/package/` (new: `package.conf`, service template, `postinst`, `prerm`, `postrm`), `catalog-server/lib/package.sh`, `catalog-server/cat-ctl.sh`, `catalog-server/tests/cat-ctl.test.sh`
- **What:** `build --deb` also runs `web-test.sh build`, compiles the server, makes the package and checks its content. An unchanged app prints `already built`. `postinst` creates the account and the two directories, and restarts a running app after an update. Removing the package leaves the notes.
- **Verify:** tests with stand-in tools; the content check on a real package built by the owner.

### Step 2: The token for the host

- **Files:** `catalog-server/api-token.sh`, `catalog-server/lib/host-web.sh` (new), `catalog-server/catalog-host.sh`, `catalog-server/catalog-host.conf` (`HOST_TOKEN_TTL_SECONDS=43200`), `catalog-server/tests/api.test.sh`, `catalog-server/tests/catalog-host.test.sh`
- **What:** `api-token.sh --name NAME` keeps a token in a file of that name in the state directory. `catalog-host.sh token` makes or keeps the environment's token, sends it when the host's file differs, and prints when it ends. `token --new` always makes a new one. The app reads the file on each lookup, so nothing restarts.
- **Verify:** tests; the token's text is searched for in every output and call log and must not be there.

### Step 3: Install, control and removal

- **Files:** `catalog-server/lib/host-web.sh`, `catalog-server/lib/host-install.sh`, `catalog-server/lib/host-service.sh`, `catalog-server/lib/host-status.sh`, `catalog-server/catalog-host.sh`, `catalog-server/catalog-host.conf` (`WEB_TEST_ENVS=dev`), `catalog-server/tests/catalog-host.test.sh`
- **What:** for an environment in `WEB_TEST_ENVS`:
  - `install` checks for the third package before it contacts the host, passes `--https-localhost` to the packaged installer, then installs the app, sends the token and starts the app. When the installer stops with an error, so does the install.
  - A package built again with the same version is installed too: its file sums and scripts are compared with the host's.
  - `start`, `stop`, `restart` and `logs` take the targets `web` and `https`; `all` includes both.
  - `check` and `status` report the app's package, its version against the local one, whether it runs, whether `https://localhost` answers 401 with a trusted certificate, and when the token ends.
  - `purge` removes the app and its token first; `purge --database` also removes the notes. The server package's own removal takes the HTTPS front and the trust away.
  - For any other environment none of this runs.
- **Verify:** tests against the stand-in host: first run, second run, app missing, production, each failure.

### Step 4: Reach the app from the laptop

- **Files:** `catalog-server/web-test/server/lib/config.dart`, `guards.dart` and `server.dart` with `bin/server.dart`, `catalog-server/web-test/server/test/`, `catalog-server/lib/host-web.sh`, `catalog-server/web-test/app/lib/error_display.dart`, `catalog-server/web-test/app/test/`, `catalog-server/tests/catalog-host.test.sh`
- **What:** the app takes `--page-hosts` and, only with it, a bind address other than this machine. `status` asks `http://catalog-dev/` from the laptop; without an answer it says to open port 80 for the owner's address in the AWS firewall. For the endpoint `catalog-dev`, the page's messages for a refused token and an unreachable catalog name `catalog-host.sh token` and `catalog-host.sh status`.
- **Verify:** server tests: accepted names and IP addresses, 403 for others, refusal to start on an outside address without `--page-hosts`; status test with and without an answer; page tests for the two messages.

### Step 5: Documents

- **Files:** `catalog-server/guides/TEST-EC2-WEB-APP.md` (new), `catalog-server/docs/CATALOG-HOST.md`, `catalog-server/guides/TEST-EC2-CATALOG.md` (its firewall rule allows SSH only today), `catalog-server/docs/CAT-CTL.md`, `catalog-server/README.md`, `projects/web-test-server/PRD.md`, `projects/catalog-host/PRD.md`
- **What:** the host test guide in the fixed form, with the lookups of `TEST-LAPTOP-WEB-APP.md` run against `catalog-dev`; the firewall step (inbound port 80 from the owner's address) in the guide; the new commands in the existing documents; the two replaced non-goals point to this feature.
- **Verify:** `CATALOG-HOST.md` commands run against the stand-in host, as today; guide values come from a run on `catalog-dev`.

## Test Plan

### Unit Tests

| Test | File | PRD Criterion |
|------|------|---------------|
| Package made, content and modes, nothing secret, unchanged app | `tests/cat-ctl.test.sh` | W1 |
| Token kept, renewed, own file, 12 hours, never shown | `tests/api.test.sh`, `tests/catalog-host.test.sh` | W3, W12, W15 |
| Install: first run, second run, package missing, production | `tests/catalog-host.test.sh` | W2, W3, W4, W6 |
| Accepted names and IP addresses, other names refused, outside address only with `--page-hosts` | `web-test/server/test/` | W7, W9 |
| Page messages for `catalog-dev` | `web-test/app/test/` | W10, W13 |
| Status, start, stop, restart, logs, removal | `tests/catalog-host.test.sh` | W18, W19, W20 |

### Integration Tests

| Scenario | Tool | PRD Criterion |
|----------|------|---------------|
| Install twice, restart the host, open `http://catalog-dev` and the IP address, try from another internet address, lookups on four tabs, token ends and is renewed, accounts and files, update keeps notes, control, removal | Owner, `TEST-EC2-WEB-APP.md` on `catalog-dev` | W2, W3, W5, W7 to W14, W16 to W20, W22 |

Existing tests that must stay green: `tests/*.test.sh`, the app's server and page tests.

## Rollout

- [x] CATALOG's host part (its criteria H18 to H25) is in the server package
- [x] The owner opens inbound port 80 for their own address in the AWS firewall of `catalog-dev`
- [x] `./cat-ctl.sh deploy`
- [x] `TEST-EC2-WEB-APP.md`
- [ ] Rollback: `./catalog-host.sh purge` removes all of it and keeps the data and the notes; the next `install` brings it back

Steps 1 to 4 do not wait for CATALOG: the option `--https-localhost` exists in today's package.

## Clarifications

| # | Step | Question | Answer | Source | Date |
|---|------|----------|--------|--------|------|
| 1 | 2 | Does the catalog limit a token's life? | No; it accepts a token until its end time plus 30 seconds | CATALOG HUB-111 | 2026-12-28 |
| 2 | 3 | Which option turns on the HTTPS front on the host? | `--https-localhost`; passing it on every run is fine | CATALOG HUB-111 | 2026-12-28 |
| 3 | 3 | Who removes the front and the trust? | The server package's own removal | CATALOG HUB-111 | 2026-12-28 |
| 5 | 3 | Who restarts the server and the front after a package update? | The server package restarts what was running | CATALOG HUB-111 | 2026-12-28 |
| 4 | 3 | Which certificates does the host trust apply to? | Ubuntu's system store, which the compiled app uses | CATALOG HUB-111; run on the laptop | 2026-12-28 |

## Traceability Matrix

| PRD Acceptance Criterion | TRD Step | Test |
|--------------------------|----------|------|
| W1 | 1 | `cat-ctl.test.sh` |
| W2, W3, W4, W6 | 3 | `catalog-host.test.sh`, `TEST-EC2-WEB-APP.md` |
| W5 | 1 | `TEST-EC2-WEB-APP.md` |
| W7, W9 | 1, 4 | server tests, `TEST-EC2-WEB-APP.md` |
| W8 | 5 | `TEST-EC2-WEB-APP.md` |
| W10, W11 | 1, 4 | page tests, `TEST-EC2-WEB-APP.md` |
| W12, W14, W15 | 2 | `api.test.sh`, `catalog-host.test.sh`, `TEST-EC2-WEB-APP.md` |
| W13 | 4 | page tests, `TEST-EC2-WEB-APP.md` |
| W16, W17 | 1 | `TEST-EC2-WEB-APP.md` |
| W18, W19, W20 | 3 | `catalog-host.test.sh`, `TEST-EC2-WEB-APP.md` |
| W21 | 1 to 4 | the test scripts |
| W22 | 5 | `TEST-EC2-WEB-APP.md` |
