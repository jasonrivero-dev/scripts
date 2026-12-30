# Cloud-Local Mode Runbook (Local NovApi & NovApp vs. Dev/Test Cloud)

Runs your local `~/dev/NovApi` (`http://localhost:3000`) and `~/dev/novhub` (`http://localhost:5173`) checkouts against the real **`novai-dev`** or **`novai-test`** cloud Postgres and OpenSearch over SSH port-forwards through each environment's own bastion.

---

## Safety & Isolation Guardrails

* **Zero checkout pollution:** `cloud-local.sh` writes NovApi's cloud runtime `.env` into a private `0700` directory (`.state/cloud-local/novapi-runtime/.env`, mode `0600`) and cleans it up on `stop`. It **never** modifies `~/dev/NovApi/.env` or `~/dev/novhub/.env`.
* **Shared cloud data—treat as read-only unless intentionally testing writes:** You are connected to the live RDS database, OpenSearch cluster, and S3 bucket for the chosen environment (see the table in Section 1). Note that signing in updates your cloud user row. **Do not** run local schema migrations, delete real robots/runs, or trigger destructive admin actions unless explicitly planned.
* **Stop local stack first:** `cloud-local.sh` refuses to start if ports `3000` or `5173` are already held by `run-novhub.sh` (`./run-novhub.sh stop` frees them, along with `:5432` if your DB tunnel uses `5432`).

---

## Quick Start: Connect & Start, End to End

The bottom line. Run steps 1-4 in order, from `~/dev/scripts/novhub-local-stack`, and NovApi/NovApp
are running against the chosen cloud environment. Run steps 5-6 whenever you want to stop (same
`CLOUD_ENV` - just re-run step 2 first if you're in a new terminal session). Everything after this
section is detail - what each step checks and what to do if a step fails.

```bash
# 1. Set your target once per terminal session.
export CLOUD_ENV="dev"              # "dev" or "test"

# 2. Bring up AWS login/tunnels/hosts/connectivity for the environment (safe to re-run; skips
#    what's already up) - the same script the synthetic-ingest runbook uses.
cd ~/dev/scripts/novhub-local-stack
./ingest-env.sh up --env "$CLOUD_ENV"

# 3. Cloud-local's own preflight: secrets permissions, S3 bucket/JWT_SECRET config, AWS ARN,
#    tunnel listeners, and a full connectivity re-check - never starts NovApi/NovApp.
./cloud-local.sh preflight --env "$CLOUD_ENV"

# 4. Start NovApi and NovApp against this environment's cloud data.
./cloud-local.sh start --env "$CLOUD_ENV"
```

Step 4 ends with `cloud-local ready: NovApp http://localhost:5173 -> NovApi http://localhost:3000`
on success - if it doesn't, see Section 2 below before retrying. Then open
`http://localhost:5173` and sign in (Section 3 has details on which credentials to use).

```bash
# 5. Stop the local apps (keep tunnels open for more work).
./cloud-local.sh stop --env "$CLOUD_ENV"

# 6. Full teardown: close tunnels and remove the /etc/hosts mapping.
./ingest-env.sh down --env "$CLOUD_ENV"
```

---

## 1. Prerequisites & Local Secret Files

Verify these ignored local configuration and secret files are in place before starting (`cloud-local.sh` enforces `0600` permissions on secret files and your AWS credentials file):

1. **Cloud Secrets (`.state/secrets/novai-$CLOUD_ENV/`):**
   * `DB.secrets` (`0600`) — contains `host`, `name`, `username`, `password`.
   * `OPENSEARCH.secrets` (`0600`) — contains `host` and `index`.

   ```bash
   chmod 600 ".state/secrets/novai-$CLOUD_ENV/DB.secrets" ".state/secrets/novai-$CLOUD_ENV/OPENSEARCH.secrets"
   ```

2. **Tunnel Port Config (`cloud-tunnel-ports.env`):**
   * Auto-created from `cloud-tunnel-ports.env.example` if missing; defines `DEV_DB_LOCAL_PORT`/`DEV_OPENSEARCH_LOOPBACK` and `TEST_DB_LOCAL_PORT`/`TEST_OPENSEARCH_LOOPBACK`.
3. **Cloud Runtime Env (`cloud-env.env`):**
   * Auto-created from `cloud-env.env.example` if missing. Must set, for **each** environment you use, its `*_AWS_PROFILE`, `*_AWS_REGION`, and `*_S3_BUCKET_NAME` keys, plus one shared `JWT_SECRET` (never commit or print it — it only has to match itself, since the same local NovApi process signs and verifies it). See the table below for the values each key must hold.

### Per-Environment Reference

| Setting | `dev` | `test` |
| --- | --- | --- |
| **AWS account / role** | `905418409424`, `AWSReservedSSO_AdministratorAccess_` | `978364618948`, `AWSReservedSSO_AdministratorAccess_` |
| **AWS profile** (`*_AWS_PROFILE`) | `novai-dev` | `novai-test` |
| **S3 bucket** (`*_S3_BUCKET_NAME`) | `novarc-data-us-west-2-cat-dev` | `novarc-data-us-west-2-novai-test` |
| **Bastion** | `cat-dev` | `novai-test` (see `TEST-BASTION-ACCESS-HOWTO.md` if SSH access isn't set up yet) |
| **Test login account** | `.state/secrets/perf-test-user-dev.secret` | `.state/secrets/perf-test-user-test.secret` |
| **Known `cloud-check.sh` quirk** | none | `opensearch_sigv4.ok` reports `false` (health check only; the role lacks `cluster:monitor/health`) even though `_count` and real reads succeed — not a failure, see `dev_cloud_synthetic_data_ingest_runbook.md` |

---

## 2. Connect to the Chosen Environment (detail)

```bash
cd ~/dev/scripts/novhub-local-stack
./ingest-env.sh up --env "$CLOUD_ENV"
```

One script, six self-reported steps (`[STEP n/6]`/`[DONE n/6]` in its own output): AWS SSO login,
caller-identity/ARN check, bastion key check, `/etc/hosts` mapping, opening both SSH tunnels, and a
`cloud-check.sh` connectivity pass. It is idempotent - re-running it skips whatever is already up.
If any `[STEP n/6]` fails, its own error output names exactly which piece to fix (for example, run
`./cloud-bastion-check.sh --env "$CLOUD_ENV"` if the bastion step fails). See the table in Section 1
for what each environment's connectivity check is expected to report, including the `test`-only
`opensearch_sigv4` quirk.

**`[STEP 5/6]` ends with no `[DONE 5/6]` and no error at all:** dev and prod both forward
OpenSearch to `127.0.0.1:443` (test uses `127.0.0.2:443` instead - see `cloud-tunnel-ports.env`),
so this step refuses to start if anything else already holds that address:port - including other
local work unrelated to this repo. Check with `ss -ltn | grep ':443 '`; if something is listening,
stop that other process (or its tunnel) first, then re-run `./ingest-env.sh up --env "$CLOUD_ENV"`.

*(Note: `ingest-env.sh` and `cloud-check.sh` automatically create `.venv` and run
`pip install -q -r requirements.txt` if missing. It also prints a "NEXT COMMANDS" block for
synthetic-data ingestion at the end — ignore that unless you're also doing ingest work; see
`dev_cloud_synthetic_data_ingest_runbook.md` for that workflow.)*

### Preflight: cloud-local's own additional checks

```bash
./cloud-local.sh preflight --env "$CLOUD_ENV"
```

`ingest-env.sh up` covers AWS/tunnels/hosts - it knows nothing about NovApi's own requirements.
This adds the rest: `DB.secrets`/`OPENSEARCH.secrets` permissions and shape, `*_S3_BUCKET_NAME` and
`JWT_SECRET` configured in `cloud-env.env`, the tunnel listeners still up, and a second
`cloud-check.sh --via-hostname` pass (this one over the real hostname, matching exactly how NovApi
itself will connect) - without starting NovApi or NovApp. It is the same check `cloud-local.sh
start` runs before starting anything, so running it standalone first is optional, but gives you a
fix-one-thing-and-rerun loop instead of a failed app start.

**Expected:** Ends with a `[log]`-prefixed line reading `dev preflight passed; NovApi runtime
configuration is private` (or `test`, matching `$CLOUD_ENV`). Anything else names the exact missing
piece - fix that one thing and re-run.

---

## 3. Start, Use & Restart Local Applications

### Start `NovApi` and `NovApp` in Cloud-Local Mode

```bash
./cloud-local.sh start --env "$CLOUD_ENV"
```

**Expected:** Re-runs the same preflight as Section 2 above, starts `NovApi` and waits for `{"status":"/pong"}`, starts `NovApp`, and prints:

```text
NovApi ready
cloud-local ready: NovApp http://localhost:5173 -> NovApi http://localhost:3000
```

*(If startup fails, check `.state/cloud-local/cloud-local-novapi.log` or `.state/cloud-local/cloud-local-novapp.log`.)*

### Open & Test in Browser

1. Open **`http://localhost:5173`**.
2. Sign in with your `novai-$CLOUD_ENV` cloud credentials (or the matching test account from the Section 1 table if doing QA/perf checks).
3. Test your feature against live `$CLOUD_ENV` data (avoiding destructive writes).

### Check Status or Restart After Code Changes

```bash
# Check managed processes and ports (:3000 and :5173)
./cloud-local.sh status --env "$CLOUD_ENV"

# Cleanly stop and start both apps without re-running tunnel setup
./cloud-local.sh restart --env "$CLOUD_ENV"
```

*(`restart` re-verifies preflight checks, cleanly removes and regenerates `.state/cloud-local/novapi-runtime/.env`, and restarts both `NovApi` and `NovApp` together.)*

### Optional: Connecting Local Luna to Cloud-Local `NovApi`

If you need local **Luna** to read from your Cloud-Local `NovApi` (`http://localhost:3000`):

1. Ensure local `PLCSIM` and `plc-node` are running (`./plcsim.sh start && ./plcnode.sh start` — neither conflicts with Cloud-Local ports).
2. Point Luna's API config (`/opt/novarc/apps/luna/etc/config.toml`) to `http://127.0.0.1:3000` (with a valid robot key for the chosen environment if hitting robot-authenticated routes), then run `~/dev/scripts/luna/run-luna.sh backend` and `frontend` in two terminals.

---

## 4. Stopping & Full Teardown

### Stop only the local apps (keep tunnels open for more work)

```bash
./cloud-local.sh stop --env "$CLOUD_ENV"
```

Stops `NovApp` and `NovApi` and deletes `.state/cloud-local/novapi-runtime/.env`.

### Full Teardown (close tunnels & clean `/etc/hosts` when done)

```bash
cd ~/dev/scripts/novhub-local-stack
./cloud-local.sh stop --env "$CLOUD_ENV"
./ingest-env.sh down --env "$CLOUD_ENV"
```

`ingest-env.sh down` removes the `/etc/hosts` mapping, closes both tunnels, and reports their status — the same teardown this repo already uses for ingest sessions, reused here rather than duplicated. **Expected:** its final tunnel-status check reports both forwards closed.

---

## Need Benchmarking or Synthetic Cloud Runs?

* To seed or clean up synthetic weld runs on `novai-dev` or `novai-test`: see **[dev_cloud_synthetic_data_ingest_runbook.md](./dev_cloud_synthetic_data_ingest_runbook.md)**.
* To capture HARs, DevTools traces, or Playwright metrics: see **[network_trace_performance_capture_runbook.md](./network_trace_performance_capture_runbook.md)**.
