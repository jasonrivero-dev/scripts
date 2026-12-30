# The catalog read API: keys, token, role, server and client

This document owns every procedure around the catalog read API of the `catalog-server` repository (TRD: `projects/catalog-read-api/TRD.md` there): the signing key pair, the test token, running the installed server and calling its three routes. Building the server is in that repository; the database set-up is in [DATABASE.md](DATABASE.md).

Run all commands from `~/dev/scripts/catalog-server`.

---

## 1. Scripts at a glance

| Script | What it does | Changes |
|--------|--------------|---------|
| `./api-keys.sh` | Creates the RSA key pair the test tokens are signed with. | `~/.config/novarc-catalog-api/` (mode 700) |
| `./api-token.sh` | Signs the test token (RS256) and keeps it in a 0600 file. | the token file |
| `./api-e2e.sh` | Creates the key pair and token, restarts the packaged service with a synthetic robot and checks `POST /robots/batch`; the e2e phase `api`. | the key and token files, and the synthetic robot while it runs |
| `./api-run.sh` | Runs the installed server binary in the foreground as the user `novarc-catalog-server`. | nothing (the server only reads) |
| `./api-client.sh` | Calls `POST /bundle-versions/batch`, `GET /bundle-versions` and `POST /robots/batch` with the token. | nothing |

Settings: `api.conf` (paths, token issuer, audience and lifetime, the role name, the secrets file). The read-only role, the installed config and the env file come from the packaged installer (`./local-install.sh`, [DATABASE.md](DATABASE.md), section 2). The group, directory, database host and port come from `database.conf`. Every script prints its usage with `--help`, checks before it changes and prints `already ...` or `created`.

What goes where:

| File | Holds | Owner and mode |
|------|-------|----------------|
| `~/.config/novarc-catalog-api/jwt-private.pem` | signing key; never leaves this directory | you, 0600 (directory 0700) |
| `~/.config/novarc-catalog-api/test-token.jwt` | the signed test token | you, 0600 |
| `/etc/novarc/catalog/jwt-public.pem` | public key the server verifies with | root:novarc 0644 |
| `/etc/novarc/catalog/catalog-server.toml` | bind, issuer, audience, public key path, leeway, pool, log level; no database URL | root:novarc-catalog-server 0640 |
| `/etc/novarc/catalog/catalog-server.env` | `CATALOG_SERVER_DATABASE__URL` of the read-only role | root:novarc-catalog-server 0640 |
| `/etc/novarc/catalog/API-DB.secrets` | password of the role `catalog_api` | root:novarc 0640 |

No package holds a key, a token or a password. The token and the passwords are never on a command line, in a log or on the screen.

The server accepts only RS256, checks the signature, `iss`, `aud` and `exp` (30 seconds of leeway) and ignores other claims. The test token carries `iss` = `novapi`, `aud` = `novarc-catalog`, `sub`, `iat` and `exp`; the same two values are written into the server config, from the same `api.conf` lines.

---

## 2. First time: from nothing to a reply

Prerequisites: `./install-prerequisites.sh` (includes `openssl`), `./cat-ctl.sh build --deb` and `./cat-ctl.sh install` (both packages installed). Steps 1 to 3 create what the server needs; the role, config and env file come from the installer.

1. Create the signing key pair:

   ```bash
   ./api-keys.sh
   ```

   - **Expected:** `state directory: created`, `key pair: created`, `done: signing key pair ready`. A second run prints `already present`.

2. Install the catalog with the packaged installer (role `catalog_api`, config, public key, env file), then apply the migrations:

   ```bash
   ./local-install.sh
   ./cat-ctl.sh migrate
   ```

   - **Expected:** the installer's phases end with exit `0` (a second run: every phase `already:`); `migrations: applied` or `already applied`. The ten objects of the read API exist after the migrations. Details and failures: [DATABASE.md](DATABASE.md), section 2.

3. Sign the test token:

   ```bash
   ./api-token.sh
   ```

   - **Expected:** `token: created (... valid 3600 seconds, iss novapi, aud novarc-catalog)`. A second run prints `token: already valid`.

4. Check the installed server can start and start it (this terminal stays busy; Ctrl-C stops it). After every build of the server run `./cat-ctl.sh build --deb` and `./cat-ctl.sh install` again:

   ```bash
   ./api-run.sh --check
   ./api-run.sh
   ```

   - **Expected:** `binary: <path>, modified <date> (N days ago)` and `checks: binary, user, config, public key and env file are in place`, then `run: as novarc-catalog-server: ... (listening on 127.0.0.1:8480; Ctrl-C stops it)`.
   - `binary: not installed` names `./cat-ctl.sh install`; `config: missing`, `public key: missing` or `env file: missing` name `./local-install.sh`. `binary: differs from the build` is a warning, not a stop: run `./cat-ctl.sh build --deb` and `./cat-ctl.sh install`. `./api-run.sh --binary PATH` runs another binary.

5. In a second terminal, call the three routes:

   ```bash
   ./api-client.sh batch luna-7:7.0.2
   ./api-client.sh list --per-page 5
   ./api-client.sh robots novai-test:NovAI-1113
   ```

   - **Expected:** `HTTP 200` and a JSON reply each. `batch` lists the pair under `found` or `not_found`; a bundle name without `novarc-bundle-` gets the prefix. `list` takes `--page`, `--per-page`, `--bundle`, `--released`, `--stage`. A `robots` reference is `ROBOT_ID` or `BUCKET:ROBOT_ID`; a key of a `[robot_data.<key>]` section of the sync config (here `novai-test`) is replaced by its full bucket name.
   - To prove the token is required: `./api-client.sh list --no-token` **expected:** `HTTP 401`; exit code 1.

---

## 3. The token expired, or the key changed

`./api-token.sh` replaces a token that is expired, has less than `TOKEN_MIN_REMAINING_SECONDS` left, is signed with another key or differs from the issuer and audience of `api.conf`; otherwise it prints `already valid`.

```bash
./api-token.sh --check
./api-token.sh
```

- **Expected:** `--check` exits 1 with the reason; the second command prints `token: created`.

Rotate the key (the old token and the installed public key stop matching):

```bash
./api-keys.sh --rotate
./api-token.sh
./local-install.sh
```

- **Expected:** `key pair: created` and a warning `key rotated`; `token: created`; the installer replaces the installed public key (see its output). Then stop the server with Ctrl-C and start it again with `./api-run.sh`: the key file is read at start.

Changing `TOKEN_ISSUER` or `TOKEN_AUDIENCE` in `api.conf`: run `./api-token.sh`; the server's own values are set by the installer; restart the server.

---

## 4. The read-only role

The packaged installer creates the role `catalog_api` (LOGIN only; SELECT on the ten tables and views of the read API) and keeps its password in `/etc/novarc/catalog/API-DB.secrets`. It is separate from the role `catalog` that `catalog-sync` uses.

```bash
./local-install.sh --check
```

- `--check` changes nothing; the installer reports each phase as `already:` or `missing:`.
- `./local-test-db.sh` grants `catalog_api` CONNECT on `catalog_test`; `./cat-ctl.sh test` then passes `CATALOG_API_TEST_DATABASE_URL` to the integration stage (the row for `integration` says `read-only role catalog_api on`). Without the secrets file the row says it is skipped. The URL is never printed.
- The integration tests create a temporary schema per test and grant the ten objects themselves inside it.
- `./purge-catalog.sh` removes the role `catalog_api` with the databases; it does not remove `API-DB.secrets` or `~/.config/novarc-catalog-api/`.

---

## 5. Script tests

```bash
bash tests/api.test.sh
bash tests/cat-ctl.test.sh
```

- **Expected:** the last line of each reads `passed N, failed 0`.
- `api.test.sh` uses the real `openssl` (a key pair, a signed token and its verification) and fake `sudo`, `curl` and a fake server binary on a private `PATH` and `HOME`; it touches no database, no `/etc` and no server.
- It cannot show that the SQL runs on PostgreSQL or that the server accepts the token: `./local-install.sh` and section 2, step 5, do.