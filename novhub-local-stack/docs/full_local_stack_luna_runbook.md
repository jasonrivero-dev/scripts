# Full Local Stack & Luna Runbook

Brings up the complete local NovHub and simulated robot stack on your Ubuntu host—including **OpenSearch, NovData, NovApi (+ Postgres & MinIO), NovApp, PLCSIM, `plc-node`, Luna, and NovSync**—with zero dependency on cloud environments.

> **Port Conflict Check:** If you previously ran Cloud-Local mode, stop it first (`./cloud-local.sh stop --env dev` and `./cloud-tunnel.sh close --env dev`) so ports `3000`, `5173`, and `5432` are free.

---

## 1. One-Time Host Setup

From `~/dev/scripts/novhub-local-stack/`, configure the three persistent Linux kernel limits required by OpenSearch (`vm.max_map_count >= 262144`) and `nodemon`/Vite file watchers (`fs.inotify.max_user_watches >= 524288` and `fs.inotify.max_user_instances >= 1024`, which prevents `EMFILE` crashes):

```bash
cd ~/dev/scripts/novhub-local-stack
./setup-host.sh
```

`prereqs.sh` runs automatically before every command below to verify required tools (`docker`, `docker compose`, `node`, `npm`, `dotnet`, `git-lfs`, `python3`, `gh`), pull base Docker images (`opensearch:2.19.0`, `postgres:11-alpine`, Chainguard `minio`), check `sysctl` values, and raise the soft file-descriptor limit (`ulimit -n 65536`).

Also ensure `/var/opt/novarc/configure` exists on this host—the scripts read your local robot identity (`SWR_ID`, `SWR_NUMBER`, `SWR_CUSTOMER`, `SWR_LOCATION`) read-only from that file and refuse to guess if it is missing.

---

## 2. Starting the Local Stack

### Option A: Full Stack (Required when running Luna or simulating welds)

**Luna will not start up unless `PLCSIM` and `plc-node` are running.** Bring up the entire backend/control chain in exact dependency order:

```bash
cd ~/dev/scripts/novhub-local-stack
./run-novhub.sh start
```

What happens in order:
1. **`opensearch`** (`./opensearch.sh start`): Starts `os-local` on `127.0.0.1:9200` (`4g` heap) and ensures index `novhub-local` exists.
2. **`novdata`** (`./novdata.sh start`): Starts `novdata-pg` (`127.0.0.1:5432`, DB `swrdb`), initializes roles (`novdata`, `noveye`), and starts `NovData` on `UDP :8000`.
3. **`novapi`** (`./novapi.sh start`): Starts `cloud_db_dev` (`127.0.0.1:5433`, DB `swrdb_aggr`), applies all SQL migrations in `~/dev/NovApi/db/migrations`, seeds the local robot + `sim@example.com` admin user, starts `minio-local` (`127.0.0.1:9000` API / `:9001` Console) and creates `S3_BUCKET_NAME`, then starts `NovApi` on `http://localhost:3000` (`IS_NOVAI=true`).
4. **`novapp`** (`./novapp.sh start`): Configures `~/dev/novhub/.env` and starts Vite on `http://localhost:5173` (`VITE_IS_NOVAI=true`).
5. **`plcsim`** (`./plcsim.sh start`): Builds (if needed, including `git lfs pull`), installs `novarc-plc-simulator`, moves its REST bind from `:8080` to `127.0.0.1:8081`, and starts `systemd` service `plc-simulator` (FINS `:9600`, REST `:8081`). Prompts for `sudo` if needed.
6. **`plcnode`** (`./plcnode.sh start`): Builds via `./build_docker.sh` (if needed), installs `/opt/novarc/apps/plc_node`, sets `plc-address = "127.0.0.1:9600"`, creates `/var/log/novarc/plc_node`, and starts `plc_node` as user `novarc` on gRPC `127.0.0.1:9601`. Prompts for `sudo`.
7. **`luna`** (`./luna.sh start`): Prints manual instructions to launch Luna in your desktop session (see **Section 4** below).

### Option B: Web-Only Shortcut (NovApi + NovApp only, no Luna or PLC)

If you are only working on `NovApi` and `NovApp` (for example, UI/API features that do not require Luna or simulated hardware):

```bash
cd ~/dev/scripts/novhub-local-stack
./opensearch.sh start
./novapi.sh start
./novapp.sh start
```

---

## 3. Secrets & Local NovApp Login (No `perf-seed.sh` Needed)

### Prompts during `start`
Secrets are read with echo disabled and never printed to logs:

| Secret | Prompted By | When | Purpose |
| :--- | :--- | :--- | :--- |
| `POSTGRES_PASSWORD` | `novdata.sh start` | First container creation only | Superuser password for `novdata-pg` (`:5432`). |
| `SWR_DB_KEY` | `novdata.sh start` & `sync.sh` | Every start/sync | Password for the `novdata` Postgres role in `novdata-pg`. |
| `SECRET_KEY` | `novapi.sh start` & `sync.sh` | First `novapi` seed + every `sync` | Robot static API key (`api_key.secret_key` in NovApi PG; sent as `x-api-key` by NovSync/gost). |
| `LOCAL_PASSWORD` | `novapi.sh start` | First `novapi` seed only | Password for the default local NovApp admin user (`sim@example.com`). |

*(MinIO's root password for `minioadmin` is auto-generated once into `.state/secrets/minio-root.secret`.)*

### Signing in to Local NovApp (`http://localhost:5173`)

You have **two** local login accounts depending on how you seeded data:

1. **Standard Local Admin (Always available after `novapi.sh start` — no `perf-seed.sh` required):**
   * **Email:** `sim@example.com`
   * **Password:** Whatever `LOCAL_PASSWORD` you entered on your first `novapi.sh start` (bcrypt-hashed directly in Postgres, not saved in `.state/secrets/`).
   * **Visible Robot:** Your host's robot from `/var/opt/novarc/configure`.
   * **Forgot `LOCAL_PASSWORD`? Reset it anytime without wiping the DB:**
     ```bash
     cd ~/dev/scripts/novhub-local-stack
     HASH="$(node -C ~/dev/NovApi -e "console.log(require('bcryptjs').hashSync('NewLocalPass123!', 10))" 2>/dev/null || (cd ~/dev/NovApi && node -e "console.log(require('bcryptjs').hashSync('NewLocalPass123!', 10))"))"
     ./novapi-psql.sh -c "UPDATE users SET password = '$HASH' WHERE email = 'sim@example.com';"
     ```

2. **Synthetic Test User (Created only if you run `./perf-seed.sh seed`):**
   * **Email:** `hub106-perf-test@local.synthetic`
   * **Password:** Stored in `~/dev/scripts/novhub-local-stack/.state/secrets/perf-test-user.secret` (`cat .state/secrets/perf-test-user.secret`).
   * **Visible Robots:** `PERF-TEST-900001` through `PERF-TEST-900010` (2,000 runs each).

### Important Note on `OPENSEARCH_INDEX` (`novhub-local` vs. `novhub-local-ingester`)

* `opensearch.sh`, `sync.sh` (`loader.py`), and `perf-seed.sh` write weld runs to index **`novhub-local`**.
* `perf-ingester-load.sh` writes to **`novhub-local-ingester`**, and `steps/novapi.sh` defaults `OPENSEARCH_INDEX` in `~/dev/NovApi/.env` to `novhub-local-ingester` if unset.
* **If weld runs from `sync.sh` or `perf-seed.sh` don't appear in NovApp:** check `OPENSEARCH_INDEX` in `~/dev/NovApi/.env`, set `OPENSEARCH_INDEX=novhub-local`, and restart NovApi (`./novapi.sh stop && ./novapi.sh start`).

---

## 4. Building, Running & Packaging Luna (`~/dev/scripts/luna/`)

Luna runs **natively** on the host (no Docker) because `~/dev/luna/build_docker.sh` cannot authenticate S3 build-dependency pulls on developer machines, and the Flutter Linux UI requires your real desktop display.

### Preconditions before starting Luna
1. **Control stack must be running:** Verify `plcsim` (`:9600`, `:8081`) and `plcnode` (`:9601`) are up:
   ```bash
   cd ~/dev/scripts/novhub-local-stack
   ./plcsim.sh status
   ./plcnode.sh status
   ```
   *Note on `plc-node` Tag Maps (`PLCNODE_SWR_TYPE`):* Leave `PLCNODE_SWR_TYPE` **unset** (the default). Unset loads the full `mem-map.cfg` / `alarms.cfg` (`weld_Mode_Current`, `Estop_Pressed`, etc.) that Luna requires to start cleanly. Setting `PLCNODE_SWR_TYPE=NOVAI` loads only the small `novai-mem-map.cfg` subset and causes `"could not find the item"` errors for full-map tags.
2. **AWS S3 access (first-time toolchain download only):** If `.cache/` does not yet hold `protoc`, `flatc`, and `flutter_linux_3.19.5-stable`, ensure your AWS CLI can read `s3://novarc-build-deps/ubuntu_22.04/`.

### First-Time Build (or clean checkout of `~/dev/luna`)

Run from a real interactive terminal (`sudo` is prompted once to install `/opt/novarc/apps/luna/etc/config.toml` and any missing Flutter Linux `apt` dependencies):

```bash
# 1. Fetch third/* proto repos, cache protoc/flatc, generate Go bindings, and build/test Go backend
~/dev/scripts/luna/build-backend.sh all

# 2. Install config.toml, build ./luna binary, install Flutter 3.19.5 + apt deps, and generate Dart bindings
~/dev/scripts/luna/run-luna.sh all
```

### Day-to-Day: Running Luna (Two Desktop Terminals)

Once built (and with `plcsim` + `plcnode` running—plus `novapi` if testing Hub/bundle endpoints), open **two separate desktop terminals**:

**Terminal 1 — Luna Go Backend:**
```bash
~/dev/scripts/luna/run-luna.sh backend
```
*Runs `~/dev/luna/luna-backend/luna` in the foreground (`Ctrl+C` to stop). Logs stream to both the terminal and `/tmp/luna-logs/`.*

**Terminal 2 — Luna Flutter Linux Frontend:**
```bash
~/dev/scripts/luna/run-luna.sh frontend
```
*Ensures `/var/log/novarc/weld` exists and is owned by your user (hardcoded in `main.dart` with no fallback—launching `flutter run` directly without this script causes `PathAccessException`), then runs `flutter run -d linux` (`Ctrl+C` to stop).*

### Rebuilding After Pulling or Editing Luna Code

You do **not** need to re-run `all` every time:

```bash
# If Go backend code changed:
~/dev/scripts/luna/run-luna.sh binary

# If proto or flatbuffer schemas changed (regenerates Go + Dart bindings):
~/dev/scripts/luna/build-backend.sh generate
~/dev/scripts/luna/run-luna.sh frontend-generate

# Run Go vet & unit tests:
~/dev/scripts/luna/build-backend.sh build
~/dev/scripts/luna/build-backend.sh test
```

### Packaging an Installable `.deb` for a Testbench / Dev Robot

```bash
~/dev/scripts/luna/run-luna.sh bundle [version]   # defaults to "dev"
```
Produces `~/dev/luna/package/luna-ubuntu_22.04-x64-<version>.deb`, ready for `sudo dpkg -i` on a target robot/testbench.

### Note on NovEye / Autonomy Licensing QA in Luna
* Check entitlement state with `lictl status` (`noveye` must be `granted` for the Autonomy toggle to appear on the review/setup screen).
* Luna evaluates license entitlements **once at startup** and freezes them for the session (so a mid-weld daemon drop via `sudo systemctl stop novarc-licensing` won't flip the toggle off). After changing entitlements in the dashboard, **stop (`Ctrl+C`) and restart both Luna terminals** to pick up the change.

---

## 5. Triggering Simulated Welds & Syncing Data

### Real Simulated Weld Path (`PLCSIM` $\rightarrow$ `NovData` $\rightarrow$ `sync.sh`)

With the full stack running, trigger a hot weld via PLCSIM's REST API and sync it up to OpenSearch (`novhub-local`) and NovApi Postgres (`cloud_db_dev`):

```bash
cd ~/dev/scripts/novhub-local-stack
./weld.sh start
# Wait a few seconds for weld points to accumulate in NovData...
./weld.sh stop
./sync.sh start     # Runs loader.py (OpenSearch) + NovSync db_sync_to_rds.py (NovApi PG)
```
*(Ensure `OPENSEARCH_INDEX=novhub-local` in `~/dev/NovApi/.env` to see synced runs in NovApp.)*

### Optional: Fast Synthetic Weld Seeding (No PLC/NovData Needed)

If you need thousands of weld runs locally for UI pagination, filtering, or performance checks:
* **Fast direct seed (`novhub-local` index, 10 robots $\times$ 2,000 runs):**
  ```bash
  ./perf-seed.sh seed      # Login: hub106-perf-test@local.synthetic + .state/secrets/perf-test-user.secret
  ./perf-seed.sh remove    # Cleanly deletes only seeded rows/docs
  ```
* **Production `opensearch-ingester` seed (`novhub-local-ingester` index, robot IDs `910001+`):**
  See [PERFORMANCE-CAPTURE-RUNBOOK.md](./PERFORMANCE-CAPTURE-RUNBOOK.md).

---

## 6. Inspecting Databases, Checking Status & Stopping

### Inspecting Local Postgres Databases
* **NovApi Postgres (`cloud_db_dev` / `swrdb_aggr` on `:5433`):**
  ```bash
  ./novapi-psql.sh                                    # Interactive psql shell (no password needed)
  ./novapi-psql.sh -c "SELECT id, name FROM robot;"   # One-shot SQL query
  ```
* **NovData Postgres (`novdata-pg` / `swrdb` on `:5432`):**
  ```bash
  docker exec -it novdata-pg psql -U postgres -d swrdb
  ```

### Checking Status & Stopping
```bash
cd ~/dev/scripts/novhub-local-stack
./run-novhub.sh status             # Read-only status check of all components
./run-novhub.sh stop               # Stops containers and background services; preserves all data
./run-novhub.sh stop novapi        # Stop a single component (or: ./novapi.sh stop)
./reset.sh --help                  # Selectively wipe containers/data or stop only PLCSIM + plc-node
```
*(Remember to press `Ctrl+C` in your two Luna terminals as well—`run-novhub.sh stop` never kills desktop Luna processes.)*

---

## Appendix: OpenSearch Manual Operations & Recovery

`os-local` (`127.0.0.1:9200`) intentionally runs **without a Docker volume**—its index data lives inside the container's writable layer. **`docker stop os-local` is always safe, but `docker rm os-local` permanently deletes all local OpenSearch data unless committed first.**

### 1. Check Current State
```bash
docker ps -a --filter name=os-local --format '{{.Names}}  {{.Status}}  {{.Image}}'
curl -s http://127.0.0.1:9200/_cluster/health?pretty
curl -s "http://127.0.0.1:9200/_cat/indices?h=index,docs.count"
```
* `"status": "yellow"` or `"green"` with `"number_of_data_nodes": 1` is healthy (`yellow` is expected on single-node OpenSearch).
* Note `{{.Image}}`: if it shows `os-local-preheap:<tag>` instead of `opensearchproject/opensearch:2.19.0`, it is running from a data-preserving heap snapshot—do not delete that image while needed.

### 2. Resize JVM Heap Without Losing Data
Prefer the automated script (idempotent, defaults to `4g`):
```bash
./opensearch-resize-heap.sh 8g
```
If doing it manually: **always `docker stop os-local` before `docker commit`** so Lucene releases `.lock` files cleanly, commit to `os-local-preheap:<timestamp>`, `docker rm os-local`, and `docker run` from the new snapshot tag with `-e OPENSEARCH_JAVA_OPTS="-Xms8g -Xmx8g"`.

### 3. Recovering From a Stale-Lock Failure (`AlreadyClosedException` / `node.lock`)
If `os-local` was committed while running and fails to start with lock errors in `docker logs os-local`:
```bash
docker rm -f os-local
docker run -d --name os-local-fix --entrypoint sh <bad-image> -c "sleep 3600"
docker exec os-local-fix python3 -c "
import os
for root, _, files in os.walk('/usr/share/opensearch/data'):
    for f in files:
        if f.endswith('.lock'):
            os.remove(os.path.join(root, f))
"
docker commit \
  --change='ENTRYPOINT ["./opensearch-docker-entrypoint.sh"]' \
  --change='CMD ["opensearch"]' \
  os-local-fix "os-local-preheap:fixed"
docker rm -f os-local-fix
```
Then recreate `os-local` from `os-local-preheap:fixed`:
```bash
docker run -d --name os-local -p 127.0.0.1:9200:9200 \
  -e discovery.type=single-node -e DISABLE_SECURITY_PLUGIN=true \
  -e OPENSEARCH_JAVA_OPTS="-Xms4g -Xmx4g" \
  os-local-preheap:fixed
```