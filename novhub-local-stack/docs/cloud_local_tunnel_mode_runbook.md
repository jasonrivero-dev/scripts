# Cloud-Local Mode Runbook (Local NovApi & NovApp vs. Dev Cloud)

Runs your local `~/dev/NovApi` (`http://localhost:3000`) and `~/dev/novhub` (`http://localhost:5173`) checkouts against the real **`novai-dev`** cloud Postgres and OpenSearch over SSH port-forwards through the `cat-dev` bastion.

---

## Safety & Isolation Guardrails

* **Zero checkout pollution:** `cloud-local.sh` writes NovApi's cloud runtime `.env` into a private `0700` directory (`.state/cloud-local/novapi-runtime/.env`, mode `0600`) and cleans it up on `stop`. It **never** modifies `~/dev/NovApi/.env` or `~/dev/novhub/.env`.
* **Shared dev data—treat as read-only unless intentionally testing dev writes:** You are connected to the live `novai-dev` RDS database, OpenSearch cluster, and S3 bucket (`novarc-data-us-west-2-cat-dev`). Note that signing in updates your dev user row. **Do not** run local schema migrations against `novai-dev`, delete real robots/runs, or trigger destructive admin actions unless explicitly planned.
* **Stop local stack first:** `cloud-local.sh` refuses to start if ports `3000` or `5173` are already held by `run-novhub.sh` (`./run-novhub.sh stop` frees them, along with `:5432` if your DB tunnel uses `5432`).

---

## 1. Prerequisites & Local Secret Files

All commands run from:
```bash
cd ~/dev/scripts/novhub-local-stack
```

Verify these ignored local configuration and secret files are in place before starting (`cloud-local.sh` enforces `0600` permissions on secret files and your AWS credentials file):

1. **Dev Cloud Secrets (`.state/secrets/novai-dev/`):**
   * `.state/secrets/novai-dev/DB.secrets` (`0600`) — contains `host`, `name`, `username`, `password`.
   * `.state/secrets/novai-dev/OPENSEARCH.secrets` (`0600`) — contains `host` and `index`.
   ```bash
   chmod 600 .state/secrets/novai-dev/DB.secrets .state/secrets/novai-dev/OPENSEARCH.secrets
   ```
2. **Tunnel Port Config (`cloud-tunnel-ports.env`):**
   * Auto-created from `cloud-tunnel-ports.env.example` if missing; defines `DEV_DB_LOCAL_PORT` and `DEV_OPENSEARCH_LOOPBACK`.
3. **Cloud Runtime Env (`cloud-env.env`):**
   * Must contain the `novai-dev` profile, region, dev S3 bucket, and approved dev `JWT_SECRET` (never commit or print `JWT_SECRET`):
   ```ini
   DEV_AWS_PROFILE=novai-dev
   DEV_AWS_REGION=us-west-2
   DEV_S3_BUCKET_NAME=novarc-data-us-west-2-cat-dev
   JWT_SECRET=<approved dev JWT signing secret>
   ```

---

## 2. Connect to `novai-dev` (SSO, Hosts & Tunnels)

Run these steps in order. Stop immediately if any verification fails.

### Step 1 — Sign in to AWS SSO & verify identity
```bash
aws sso login --profile novai-dev
aws sts get-caller-identity --profile novai-dev --query Arn --output text
```
**Expected:** Prints a single ARN starting with:
```text
arn:aws:sts::905418409424:assumed-role/AWSReservedSSO_AdministratorAccess_
```

### Step 2 — Ensure `/etc/hosts` mapping for OpenSearch SigV4
NovApi signs OpenSearch requests with AWS SigV4, which requires the HTTPS hostname and port `443` to match the real domain:
```bash
./cloud-hosts.sh add --env dev
```
**Expected:** Reports `created` or `already added` (may prompt once for `sudo`).

### Step 3 — Open (or verify) the SSH tunnels
```bash
./cloud-tunnel.sh status --env dev
```
If either `DB` or `OpenSearch` reports `closed`, open them:
```bash
./cloud-tunnel.sh open --env dev
./cloud-tunnel.sh status --env dev
```
**Expected:** Both `DB` (`127.0.0.1:<DEV_DB_LOCAL_PORT> -> ...:5432`) and `OpenSearch` (`<DEV_OPENSEARCH_LOOPBACK>:443 -> ...:443`) report `open`. *(Binding port `443` may prompt once for `sudo`. If bastion reachability itself is ever in doubt, check `./cloud-bastion-check.sh --env dev`.)*

### Step 4 — Verify end-to-end tunnel & credential health
```bash
./cloud-check.sh --env dev
```
**Expected:** DB `SELECT 1` + robot count succeed, `opensearch_sigv4.ok` is `true`, and there are no 15-second timeouts. *(Note: first run creates `.venv` and installs `requirements.txt` if missing.)*

---

## 3. Start, Use & Restart Local Applications

### Start `NovApi` and `NovApp` in Cloud-Local Mode
```bash
./cloud-local.sh start --env dev
```
**Expected:** Runs full preflight checks (secrets, `/etc/hosts`, AWS ARN, tunnel listeners, and `cloud-check.sh --env dev --via-hostname`), starts `NovApi` and waits for `{"status":"/pong"}`, starts `NovApp`, and prints:
```text
NovApi ready
cloud-local ready: NovApp http://localhost:5173 -> NovApi http://localhost:3000
```
*(If startup fails, check `.state/cloud-local/cloud-local-novapi.log` or `.state/cloud-local/cloud-local-novapp.log`.)*

### Open & Test in Browser
1. Open **`http://localhost:5173`**.
2. Sign in with your **`novai-dev` cloud credentials** (or the dev test account in `.state/secrets/perf-test-user-dev.secret` if doing QA/perf checks).
3. Test your feature against live dev data (avoiding destructive writes).

### Check Status or Restart After Code Changes
```bash
# Check managed processes and ports (:3000 and :5173)
./cloud-local.sh status --env dev

# Cleanly stop and start both apps without re-running tunnel setup
./cloud-local.sh restart --env dev
```
*(`restart` re-verifies preflight checks, cleanly removes and regenerates `.state/cloud-local/novapi-runtime/.env`, and restarts both `NovApi` and `NovApp` together.)*

### Optional: Connecting Local Luna to Cloud-Local `NovApi`
If you need local **Luna** to read from your Cloud-Local `NovApi` (`http://localhost:3000`):
1. Ensure local `PLCSIM` and `plc-node` are running (`./plcsim.sh start && ./plcnode.sh start` — neither conflicts with Cloud-Local ports).
2. Point Luna's API config (`/opt/novarc/apps/luna/etc/config.toml`) to `http://127.0.0.1:3000` (with a valid dev robot key if hitting robot-authenticated routes), then run `~/dev/scripts/luna/run-luna.sh backend` and `frontend` in two terminals.

---

## 4. Stopping & Full Teardown

### Stop only the local apps (keep tunnels open for more work)
```bash
./cloud-local.sh stop --env dev
```
Stops `NovApp` and `NovApi` and deletes `.state/cloud-local/novapi-runtime/.env`.

### Full Teardown (close tunnels & clean `/etc/hosts` when done)
```bash
cd ~/dev/scripts/novhub-local-stack
./cloud-local.sh stop --env dev
./cloud-hosts.sh remove --env dev
./cloud-tunnel.sh close --env dev
ps aux | grep '[c]loud-tunnel-dev'
```
**Expected:** The final `ps` command prints nothing.

---

## Need Benchmarking or Synthetic Cloud Runs?
* To seed or clean up synthetic weld runs on `novai-dev`: see **[CLOUD-SYNTHETIC-INGEST-RUNBOOK.md](./CLOUD-SYNTHETIC-INGEST-RUNBOOK.md)**.
* To capture HARs, DevTools traces, or Playwright metrics (`dev-local` vs. `dev`): see **[PERFORMANCE-CAPTURE-RUNBOOK.md](./PERFORMANCE-CAPTURE-RUNBOOK.md)**.