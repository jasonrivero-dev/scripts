# NovHub Local Stack & Cloud-Local Testing

Tooling and runbooks in `~/dev/scripts/novhub-local-stack/` (plus `~/dev/scripts/luna/`) for running, testing, and benchmarking the NovHub and robot software stack.

You have **two primary ways** to run and test application code on this machine:
1. **Full Local Stack (+ Luna):** Everything runs locally—OpenSearch, Postgres, MinIO, NovData, NovApi, NovApp, PLCSIM, `plc-node`, Luna, and `NovSync` (`sync.sh`).
2. **Cloud-Local Mode (Tunnel to Dev Cloud):** Local checkouts of `NovApi` and `NovApp` run on your host against the real `novai-dev` cloud Postgres and OpenSearch over SSH port-forwards.

---

# NovHub Local Stack & Cloud Testing Overview

Index and architecture guide for local development, Luna native execution, and dev/test cloud workflows. Runbooks live in the same `docs/` directory so each mode can be set up and torn down cleanly without mixing unrelated workflows.

---

## Runbooks in `docs/`

| Document | What It Covers |
| :--- | :--- |
| **[full_local_stack_luna_runbook.md](./full_local_stack_luna_runbook.md)** | Full local stack setup and teardown (`run-novhub.sh`), host kernel/inotify limits (`setup-host.sh`), local login (`sim@example.com` via `LOCAL_PASSWORD`), simulated welds and sync (`weld.sh`, `sync.sh`), building/running/packaging Luna natively (`run-luna.sh`, `build-backend.sh`), and OpenSearch manual recovery/heap resizing |
| **[cloud_local_tunnel_mode_runbook.md](./cloud_local_tunnel_mode_runbook.md)** | Running local `NovApi` and `NovApp` against dev or test cloud Postgres and OpenSearch through SSH port-forwards (`cloud-local.sh`, `cloud-tunnel.sh`, `cloud-hosts.sh`, `cloud-check.sh`), cloud read-only safety rules, and full teardown |
| **[prod_tunnel_access_runbook.md](./prod_tunnel_access_runbook.md)** | The same `cloud-local.sh` flow pointed at prod instead, over AWS SSM port-forwarding (no public-IP bastion exists for prod) through an existing SSM-managed instance; strictly read-only by operational discipline, not a code guard |
| **[dev_cloud_synthetic_data_ingest_runbook.md](./dev_cloud_synthetic_data_ingest_runbook.md)** | Seeding, auditing, resizing, and removing synthetic test runs on dev cloud (`cloud-ingest.sh` and `perf-rank-robots.sh`), including probe-first checks, port-443 OpenSearch SigV4 pinning, and non-incremental `--runs <N>` rules |
| **[network_trace_performance_capture_runbook.md](./network_trace_performance_capture_runbook.md)** | Network, trace, and before/after performance benchmarking across `local`, `dev-local`, and `dev` targets using Chrome DevTools (HAR/trace), `trace-secret-scan.sh`, Playwright (`perf-capture.sh`, `perf-after.sh`, `perf-sweep.sh`), `perf-slowlog.sh`, and `perf-report.sh` |

---

## Which Mode to Use

* **Full local stack + Luna ([full_local_stack_luna_runbook.md](./full_local_stack_luna_runbook.md)):** Use for local end-to-end work across OpenSearch, Postgres, MinIO, `NovApi`, `NovApp`, `PLCSIM`, `plc-node`, and native `Luna` (with `weld.sh` and `sync.sh` when testing simulated welds).
* **Cloud-local tunnel mode ([cloud_local_tunnel_mode_runbook.md](./cloud_local_tunnel_mode_runbook.md)):** Use when you want local `NovApi` and `NovApp` checkouts talking to dev or test cloud Postgres and OpenSearch over SSH tunnels without running the full local simulation stack.
* **Prod tunnel access ([prod_tunnel_access_runbook.md](./prod_tunnel_access_runbook.md)):** Use when you need to test against prod-scale real data (robots with 100,000+ runs) - same idea as cloud-local tunnel mode, but over SSM instead of SSH, and strictly browse-only.
* **Dev cloud synthetic ingest ([dev_cloud_synthetic_data_ingest_runbook.md](./dev_cloud_synthetic_data_ingest_runbook.md)):** Use when preparing or cleaning synthetic run batches in dev cloud before running cloud performance comparisons.
* **Performance capture & reporting ([network_trace_performance_capture_runbook.md](./network_trace_performance_capture_runbook.md)):** Use when capturing HARs, DevTools/Playwright traces, slow-query breakdowns, or before/after `perf-report.sh` comparisons.
---

## Architecture & Port Map

### 1. Full Local Stack (`run-novhub.sh`)

Orchestrates seven local checkouts (`~/dev/NovApi`, `~/dev/NovData`, `~/dev/NovSync`, `~/dev/novhub`, `~/dev/plc_simulator`, `~/dev/plc-node`, and `~/dev/luna`) plus Docker and `/var/opt/novarc/configure`:

* **Control Path (required for Luna startup):**
  `Luna Frontend (Flutter)` $\leftrightarrow$ `Luna Backend (Go)` $\leftrightarrow$ `plc-node (gRPC :9601)` $\leftrightarrow$ `PLCSIM (FINS :9600 / REST :8081)`
* **Weld & Hub Data Path:**
  `PLCSIM (:8081)` $\rightarrow$ `NovData (UDP :8000)` $\rightarrow$ `novdata-pg (:5432)` $\xrightarrow{\text{sync.sh (loader.py + NovSync)}}$ `OpenSearch (:9200)` + `NovApi (:3000)` + `cloud_db_dev (:5433)` + `MinIO (:9000/:9001)` $\rightarrow$ `NovApp (:5173)`

### 2. Port Reference & Mode Conflicts

> **Important:** Full Local Mode and Cloud-Local Mode share ports **`3000`** (`NovApi`), **`5173`** (`NovApp`), and often **`5432`** (`novdata-pg` vs. dev DB tunnel). Always stop one mode before starting the other.

| Component | Container / Process | Local Port(s) | Used In |
| :--- | :--- | :--- | :--- |
| **OpenSearch** | Docker: `os-local` | `127.0.0.1:9200` | Full Local / Web-Only Local |
| **NovData Postgres** | Docker: `novdata-pg` (`swrdb`) | `127.0.0.1:5432` | Full Local |
| **NovData** | Background `dotnet` (`novdata`) | `UDP 8000` | Full Local |
| **NovApi Postgres** | Compose: `cloud_db_dev` (`swrdb_aggr`) | `127.0.0.1:5433` | Full Local / Web-Only Local |
| **MinIO (Local S3)** | Docker: `minio-local` | `127.0.0.1:9000` (API), `:9001` (UI) | Full Local / Web-Only Local |
| **NovApi** | Background `node`/`npm` | `127.0.0.1:3000` | **Both** (Local & Cloud-Local) |
| **NovApp** | Background Vite dev server | `127.0.0.1:5173` | **Both** (Local & Cloud-Local) |
| **PLCSIM** | `systemd`: `plc-simulator` | `127.0.0.1:9600` (FINS), `:8081` (REST) | Full Local (Required by Luna) |
| **plc-node** | Background `plc_node` (as `novarc`) | `127.0.0.1:9601` (gRPC) | Full Local (Required by Luna) |
| **Luna** | Manual: `./luna` + `flutter run -d linux` | Desktop Display + local gRPC/HTTP | Full Local |
| **Cloud Tunnels** | `cloud-tunnel-dev-db` / `-es` (dev/test: SSH; prod: AWS SSM) | `127.0.0.1:<*_DB_LOCAL_PORT>`, `<loopback>:443` | Cloud-Local / Cloud Ingest |

---

## Secrets & Credentials Directory (`.state/secrets/`)

All local and cloud secret files live under `~/dev/scripts/novhub-local-stack/.state/secrets/` (git-ignored, `0700` directory, `0600` files):

```text
~/dev/scripts/novhub-local-stack/.state/secrets/
├── minio-root.secret             # Auto-generated MinIO password for minioadmin (local S3)
├── novai-dev/
│   ├── DB.secrets                # Dev cloud RDS host, name, username, password (for tunnels & cloud-local)
│   └── OPENSEARCH.secrets        # Dev cloud OpenSearch host & index (for tunnels & cloud-local)
├── novai-test/
│   ├── DB.secrets                # Test cloud RDS host & credentials (for tunnels/checks)
│   └── OPENSEARCH.secrets        # Test cloud OpenSearch host & index
├── novai-prod/
│   ├── DB.secrets                # Prod Aurora host & credentials (for tunnels/checks) - read-only use only
│   └── OPENSEARCH.secrets        # Prod OpenSearch host & index - read-only use only
├── perf-test-user.secret         # Password for local synthetic user (hub106-perf-test@local.synthetic)
├── perf-test-user-dev.secret     # Login secret for novai-dev Playwright/rank scripts (--target dev)
└── perf-test-user-test.secret    # Login secret for novai-test Playwright/rank scripts (--target test)
```

*Note on standard local login (without `perf-seed.sh`):* `novapi.sh start` also seeds a local admin user **`sim@example.com`** (`Sim Admin`) on first run. Its password (`LOCAL_PASSWORD`) is prompted once, bcrypt-hashed straight into `cloud_db_dev`, and **never stored on disk**. See [LOCAL-STACK-RUNBOOK.md](./LOCAL-STACK-RUNBOOK.md) for login and password-reset commands.

---

## Script Reference (`~/dev/scripts/novhub-local-stack/`)

Every script meant to be run directly accepts `-h` or `--help`.

### Core Local Stack & Luna
| Script | Purpose |
| :--- | :--- |
| `setup-host.sh` | One-time host `sysctl` configuration (`vm.max_map_count`, `fs.inotify` watches & instances). |
| `run-novhub.sh` | Master entrypoint: `start\|stop\|status [component]` across the whole local stack. |
| `prereqs.sh` | Pre-flight check for tools, Docker images, `sysctl` limits, and `ulimit -n` (runs automatically). |
| `opensearch.sh`, `novdata.sh`, `novapi.sh`, `novapp.sh`, `plcsim.sh`, `plcnode.sh`, `luna.sh` | Per-component wrappers (`<name>.sh start\|stop\|status`), identical to `run-novhub.sh <cmd> <name>`. |
| `weld.sh` | One-shot job: `start\|stop\|status` a simulated hot weld via PLCSIM's REST API (`:8081`). |
| `sync.sh` | One-shot job: runs `loader.py` (NovData PG $\rightarrow$ OpenSearch) + `NovSync` (`NovData` PG $\rightarrow$ `NovApi` PG). |
| `novapi-psql.sh` | Opens `psql` inside `cloud_db_dev` (`swrdb_aggr`) with no password prompt. |
| `reset.sh` | Selectively wipes containers/data or stops `PLCSIM` + `plc-node` between clean runs. |
| `../luna/build-backend.sh` | Native Go backend dependency fetch, `protoc`/`flatc` codegen, `go build`, `go vet`, and `go test`. |
| `../luna/run-luna.sh` | Native Luna setup, codegen, `backend`, `frontend` (`flutter run -d linux`), and `.deb` `bundle`. |

### Cloud-Local & Tunnel Scripts
| Script | Purpose |
| :--- | :--- |
| `cloud-hosts.sh` | `add\|remove --env dev\|test\|prod` `/etc/hosts` mapping for cloud OpenSearch SigV4 hostname verification. |
| `cloud-tunnel.sh` | `open\|status\|close --env dev\|test\|prod` port-forwards to RDS & OpenSearch - SSH through the `cat-dev`/`novai-test` bastions for dev/test, AWS SSM through an existing SSM-managed instance for prod (no public-IP bastion there). |
| `cloud-check.sh` | Read-only connectivity & auth check (`SELECT 1`, robot count, OpenSearch SigV4 health) over the tunnel. |
| `cloud-bastion-check.sh` | Plain TCP reachability check run from the bastion itself via `exec_ubuntu` - dev/test only (SSH-based); see `prod_tunnel_access_runbook.md`'s own first-time verification for prod's SSM equivalent. |
| `cloud-local.sh` | `start\|status\|restart\|stop --env dev\|test\|prod` local `NovApi` + `NovApp` against that env's tunnels using isolated `.state/cloud-local/` config. |

### Synthetic Data & Performance Benchmarking
| Script | Purpose |
| :--- | :--- |
| `cloud-ingest.sh` | Audited probe, batch ingest, and scoped removal of synthetic runs on cloud environments (`--env dev`). |
| `perf-seed.sh` | Fast local synthetic dataset (`seed` / `remove`): 10 robots (`900001`–`900010`) $\times$ 2,000 runs in `novhub-local`. |
| `perf-ingester-seed.sh` & `perf-ingester-load.sh` | Production-faithful local ingestion via `opensearch-ingester` (`novhub-local-ingester` index, robot IDs `910001+`). |
| `opensearch-resize-heap.sh` | Resizes `os-local` JVM heap cleanly via stop + `docker commit` without losing indexed data. |
| `brand-check.sh` | Confirms both `NovApi` and `NovApp` are running in `NovAI` mode (`IS_NOVAI=true`). |
| `perf-setup.sh` | One-time Playwright + Chromium setup for automated browser captures. |
| `perf-capture.sh` | Automated Playwright capture (`--target local\|dev\|dev-local`, `--page analytics\|qc-report`). |
| `perf-rank-robots.sh` | Read-only query ranking a target's robots by `weld_run` count over a wide date range. |
| `perf-slowlog.sh` | `on\|off\|status` toggle for local OpenSearch & Postgres slow-query logging. |
| `perf-sweep.sh` / `perf-after.sh` | Automated batch-size sweeps and full local post-change measurement suites. |
| `trace-secret-scan.sh` | Scans Chrome DevTools raw JSON traces for leaked tokens/cookies/headers before sharing. |
| `perf-report.sh` | Generates standalone or `--compare` (BEFORE vs. AFTER) HTML reports from HARs, traces, metrics, and logs. |