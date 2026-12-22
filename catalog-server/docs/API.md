# The catalog read API: keys, token, role, server and client

This document owns every procedure around the catalog read API of the `catalog-server` repository (TRD: `projects/catalog-read-api/TRD.md` there): the signing key pair, the test token, the read-only database role, the installed config, running the server and calling its three routes. Building the server is in that repository; the database set-up is in [DATABASE.md](DATABASE.md).

Run all commands from `~/dev/scripts/catalog-server`.

---

## 1. Scripts at a glance

| Script | What it does | Changes |
|--------|--------------|---------|
| `./api-keys.sh` | Creates the RSA key pair the test tokens are signed with. | `~/.config/novarc-catalog-api/` (mode 700) |
| `./api-token.sh` | Signs the test token (RS256) and keeps it in a 0600 file. | the token file |
| `./setup-api-role.sh` | Creates the role `catalog_api` with SELECT on ten tables and views, then proves it cannot write. | PostgreSQL role and grants, `/etc/novarc/catalog/API-DB.secrets` |
| `./api-setup.sh` | Installs the public key, the server config and the env file in `/etc/novarc/catalog`. | those three files |
| `./api-install.sh` | Copies the built server binary to `/opt/novarc/catalog/catalog-server`, where `novarc` can execute it; reports when it was built. | that one file (root:root, mode 755) |
| `./api-e2e.sh` | Runs the steps above in order with a synthetic robot and checks `POST /robots/batch`; the e2e phase `api`. | the same files, and the synthetic robot while it runs |
| `./api-run.sh` | Runs the installed server binary in the foreground as the user `novarc`. | nothing (the server only reads) |
| `./api-client.sh` | Calls `POST /bundle-versions/batch`, `GET /bundle-versions` and `POST /robots/batch` with the token. | nothing |

Settings: `api.conf` (paths, token issuer, audience and lifetime, the server config values, the role name and its ten objects). The group, directory, database host and port come from `database.conf`. Every script prints its usage with `--help`, checks before it changes and prints `already ...` or `created`.

What goes where:

| File | Holds | Owner and mode |
|------|-------|----------------|
| `~/.config/novarc-catalog-api/jwt-private.pem` | signing key; never leaves this directory | you, 0600 (directory 0700) |
| `~/.config/novarc-catalog-api/test-token.jwt` | the signed test token | you, 0600 |
| `/etc/novarc/catalog/jwt-public.pem` | public key the server verifies with | root:novarc 0644 |
| `/etc/novarc/catalog/catalog-server.toml` | bind, issuer, audience, public key path, leeway, pool, log level; no database URL | root:novarc 0640 |
| `/etc/novarc/catalog/catalog-server.env` | `CATALOG_SERVER_DATABASE__URL` of the read-only role | root:novarc 0640 |
| `/etc/novarc/catalog/API-DB.secrets` | password of the role `catalog_api` | root:novarc 0640 |

No package holds a key, a token or a password. The token and the passwords are never on a command line, in a log or on the screen.

The server accepts only RS256, checks the signature, `iss`, `aud` and `exp` (30 seconds of leeway) and ignores other claims. The test token carries `iss` = `novapi`, `aud` = `novarc-catalog`, `sub`, `iat` and `exp`; the same two values are written into the server config, from the same `api.conf` lines.

---

## 2. First time: from nothing to a reply

Prerequisites: `./install-prerequisites.sh` (now includes `openssl`), `./setup-database.sh`, `./cat-ctl.sh migrate` (the ten objects must exist) and a built server binary at `SERVER_BINARY` of `api.conf` (`target/release/catalog-server` in the catalog-server checkout; `./cat-ctl.sh build`).

1. Install the missing tool:

   ```bash
   ./install-prerequisites.sh
   ```

   - **Expected:** `openssl` `already ok` or `created`.

2. Create the signing key pair:

   ```bash
   ./api-keys.sh
   ```

   - **Expected:** `state directory: created`, `key pair: created`, `done: signing key pair ready`. A second run prints `already present`.

3. Create the read-only role:

   ```bash
   ./setup-api-role.sh
   ```

   - **Expected:** `secrets file: created`, `role catalog_api: created`, `database catalog: created grants`, and for `catalog_test` `created CONNECT (no public tables)` (or `created grants` when its public tables exist). Then `PASS catalog: read of robot_snapshot_entry refused`, `PASS catalog: INSERT refused` (also UPDATE, DELETE, TRUNCATE, CREATE TABLE) and `self-check as catalog_api: passed`.
   - If `missing ...; run ./cat-ctl.sh migrate first` appears: run `./cat-ctl.sh migrate`, then this step again.
   - `CREATE TABLE is allowed in schema public` is a warning on PostgreSQL before 15; the server never creates tables.

4. Install the public key, the config and the env file:

   ```bash
   ./api-setup.sh
   ```

   - **Expected:** `public key: created`, `server config: created`, `env file: created CATALOG_SERVER_DATABASE__URL`, `done: the server reads ...`.
   - If `run setup-api-role.sh first` appears: do step 3.

5. Sign the test token:

   ```bash
   ./api-token.sh
   ```

   - **Expected:** `token: created (... valid 3600 seconds, iss novapi, aud novarc-catalog)`. A second run prints `token: already valid`.

6. Install the built binary where `novarc` can execute it (the checkout is not readable by `novarc`), then check the server can start and start it (this terminal stays busy; Ctrl-C stops it). Run `./api-install.sh` again after every build of the server:

   ```bash
   ./api-install.sh
   ./api-run.sh --check
   ./api-run.sh
   ```

   - **Expected:** `[2/3] install: created /opt/novarc/catalog/catalog-server` (a second run: `already`) and `[3/3] novarc can execute ...`; `[1/3] built binary: ..., modified <date> (N days ago)` says when it was built, and a warning `older than <file>` means a source file changed after the build: run `./cat-ctl.sh build` and `./api-install.sh` again. Then `./api-run.sh --check` prints `binary: <path>, modified <date> (N days ago)` and `checks: binary, user, config, public key and env file are in place`, then `run: as novarc: ... (listening on 127.0.0.1:8480; Ctrl-C stops it)`.
   - A line `binary: not installed` names `./api-install.sh`; `config: missing` names the script to run. `binary: differs from the build` or `the build is older than <file>` is a warning, not a stop: run `./cat-ctl.sh build` and `./api-install.sh`. `./api-run.sh --binary PATH` runs another binary.

7. In a second terminal, call the three routes:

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
./api-setup.sh
```

- **Expected:** `key pair: created` and a warning `key rotated`; `token: created`; `public key: created`. Then stop the server with Ctrl-C and start it again with `./api-run.sh`: the key file is read at start.

Changing `TOKEN_ISSUER`, `TOKEN_AUDIENCE` or a server value in `api.conf`: run `./api-token.sh` and `./api-setup.sh`; a changed config is replaced after a copy named `catalog-server.toml.bak-<UTC time>`; restart the server.

---

## 4. `setup-api-role.sh`: the read-only role

The role `catalog_api` is separate from the role `catalog` that `catalog-sync` uses. It has LOGIN only and, in the database `catalog`: CONNECT, USAGE on schema `public` and SELECT on exactly `API_GRANTS` of `api.conf`: `bundle_version`, `bundle_component`, `sbom`, `release_note`, `robot`, `robot_snapshot`, `v_robot_bundle`, `v_robot_component`, `v_robot_other_package`. Anything else it held on a table or view is revoked. In `catalog_test` it holds CONNECT only (the integration tests build a schema per test and grant the rest themselves); the full grants apply there only if its public tables exist.

```bash
./setup-api-role.sh --check
./setup-api-role.sh --reset-password
```

- `--check` changes nothing; exit 1 when something is missing or the grants differ.
- `--reset-password` stores a new password; run `./api-setup.sh` afterwards to refresh the env file, then restart the server.
- The self-check connects as the role with a 0600 password file and proves: the ten objects can be read, `robot_snapshot_entry` cannot, INSERT, UPDATE, DELETE and TRUNCATE are refused. Every probe is wrapped in a transaction that is rolled back.
- `./cat-ctl.sh test` passes `CATALOG_API_TEST_DATABASE_URL` (the test database URL with this role's login) to the integration stage once this script has stored the role's password; the table row for `integration` then says `read-only role catalog_api on`. Without the secrets file the row says `read-only role test skipped (setup-api-role.sh)`. The URL is never printed.
- The integration tests create a temporary schema per test, so `catalog_test` has no public tables. The read-only role test grants the ten objects itself inside its temporary schema; it needs the role, its password and CONNECT on `catalog_test`, which `./setup-api-role.sh` grants.
- `./purge-catalog.sh` removes the role `catalog_api` with the databases; it does not remove `API-DB.secrets` or `~/.config/novarc-catalog-api/`, and `./setup-api-role.sh` creates the role again with the stored password.

---

## 5. Script tests

```bash
bash tests/api.test.sh
bash tests/cat-ctl.test.sh
```

- **Expected:** the last line of each reads `passed N, failed 0`.
- `api.test.sh` uses the real `openssl` (a key pair, a signed token and its verification) and fake `sudo`, `psql`, `curl` and a fake server binary on a private `PATH` and `HOME`; it touches no database, no `/etc` and no server.
- It cannot show that the SQL runs on PostgreSQL or that the server accepts the token: `./setup-api-role.sh` (its self-check) and section 2, step 7, do.