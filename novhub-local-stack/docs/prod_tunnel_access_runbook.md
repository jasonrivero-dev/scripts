# Prod Tunnel Access Runbook (Local NovApi & NovApp vs. Prod Cloud)

Runs your local `~/dev/NovApi` (`http://localhost:3000`) and `~/dev/novhub`
(`http://localhost:5173`) checkouts against the real **`novai-prod`** cloud Postgres and
OpenSearch, the same way `cloud_local_tunnel_mode_runbook.md` does for dev/test — with one
structural difference: prod has no public-IP bastion, so its tunnel forwards over **AWS SSM
Session Manager** through an existing SSM-managed instance, not SSH.

For a visual, Console-only check of prod's specs (no tunnel, no local apps), see
**[prod_aws_specs_check_runbook.md](./prod_aws_specs_check_runbook.md)** instead.

---

## Prod is strictly read-only — operational discipline, not a code guard

**Nothing in this tooling enforces this. You enforce it by not clicking the things that
write.** `cloud-local.sh` does not know or care which environment it's pointed at when it
proxies an HTTP request — a save/edit action in the NovApp UI reaches prod's real Aurora
database the moment you click it, exactly as it would against dev or test. There is no
read-only database user, no write-blocking proxy, no code-level guard anywhere in this flow.

Treat a prod session the same way you'd treat manually browsing the AWS Console with an
admin role: look, don't touch. Don't save presets, don't edit monitoring configs, don't run
anything that writes, while pointed at `--env prod`.

For which prod robots are large enough to be worth testing against, see
`prod_aws_specs_check_runbook.md` — not repeated here, since exact run counts change and that
document already owns that fact.

---

## Prerequisites Quick Start

One-time setup, run in order, from `~/dev/scripts/novhub-local-stack`. Nothing in this
tooling fetches or generates these for you — this is the whole procedure, nothing left to
assemble from elsewhere.

**Step 0 — confirm the SSM plugin is installed** (a separate binary from the AWS CLI itself;
dev/test's SSH tunnels never needed it, so it's easy to miss on a fresh machine):

```bash
session-manager-plugin --version
```

**Expected:** a version number (e.g. `1.2.814.0`). If this errors with "command not found",
install the `session-manager-plugin` package for your OS before continuing.

**Step 1 — create the secrets directory, then `OPENSEARCH.secrets`.** This fetches a real
prod credential from AWS Secrets Manager and writes it straight to disk — run it yourself:

```bash
mkdir -p -m 700 ~/dev/scripts/novhub-local-stack/.state/secrets/novai-prod
umask 077

aws secretsmanager get-secret-value --secret-id OPENSEARCH --profile novai-prod --region us-west-2 \
  --query SecretString --output text \
  | python3 -c "import json,sys; d=json.load(sys.stdin); print('\n'.join(f'{k}={v}' for k,v in d.items()))" \
  > ~/dev/scripts/novhub-local-stack/.state/secrets/novai-prod/OPENSEARCH.secrets
chmod 600 ~/dev/scripts/novhub-local-stack/.state/secrets/novai-prod/OPENSEARCH.secrets
```

**Expected:** no output from either command; `OPENSEARCH.secrets` exists, mode `0600`. This
one is confirmed — its keys (`host`, `index`, `password`, `port`, `protocol`, `username`)
match prod's `OPENSEARCH` Secrets Manager entry exactly.

**Step 2 — `DB.secrets`.**

```bash
aws secretsmanager get-secret-value --secret-id DB --profile novai-prod --region us-west-2 \
  --query SecretString --output text \
  | python3 -c "import json,sys; d=json.load(sys.stdin); print('\n'.join(f'{k}={v}' for k,v in d.items()))" \
  > ~/dev/scripts/novhub-local-stack/.state/secrets/novai-prod/DB.secrets
chmod 600 ~/dev/scripts/novhub-local-stack/.state/secrets/novai-prod/DB.secrets
```

**Expected:** no output from either command; `DB.secrets` exists, mode `0600`. This one is
confirmed too — its keys match dev/test's shape (`host`, `name`, `password`, `port`,
`proxy_host`, `username`), and `cloud-check.sh --env prod`'s DB check passes
(`"db": {"ok": true, "robot_count": 49}`).

**Step 3 — verify the files have the right keys** (optional at this point, since both shapes
are confirmed — useful mainly as a sanity check), without printing any secret value:

```bash
grep -oE '^[a-zA-Z_]+=' ~/dev/scripts/novhub-local-stack/.state/secrets/novai-prod/OPENSEARCH.secrets
grep -oE '^[a-zA-Z_]+=' ~/dev/scripts/novhub-local-stack/.state/secrets/novai-prod/DB.secrets
```

**Expected:** key names matching the "Expected secret file keys" table below (order doesn't
matter).

**Step 4 — config files** (committed template, auto-copied on first run — no action needed
unless you're checking they exist): `cloud-tunnel-ports.env` already has
`PROD_DB_LOCAL_PORT`/`PROD_OPENSEARCH_LOOPBACK`; `cloud-env.env` already has
`PROD_AWS_REGION`/`PROD_AWS_PROFILE`/`PROD_S3_BUCKET_NAME`. `JWT_SECRET` is shared across all
three envs (it only has to match itself).

### Expected secret file keys

| File | Expected keys |
| --- | --- |
| `OPENSEARCH.secrets` | `host`, `index`, `password`, `port`, `protocol`, `username` — confirmed to match prod's `OPENSEARCH` Secrets Manager entry exactly |
| `DB.secrets` | `host`, `name`, `password`, `port`, `proxy_host`, `username` — confirmed to match prod's `DB` Secrets Manager entry exactly (`cloud-check.sh`'s DB check passes) |

### Prod reference values

| Setting | `prod` |
| --- | --- |
| **AWS account / role** | `120569605614`, `AWSReservedSSO_AdministratorAccess_` |
| **AWS profile** (`PROD_AWS_PROFILE`) | `novai-prod` |
| **S3 bucket** (`PROD_S3_BUCKET_NAME`) | `novarc-data-us-west-2-novai-prod` |
| **Bastion** | `ec2-bastion-host` (`i-0a4a14ba10abb7aa1`) — SSM only, no SSH key |

---

## Why SSM instead of SSH

Dev and test each reach their OpenSearch/Postgres through a dedicated public-IP EC2 bastion
over plain SSH (`cat-dev`, `novai-test`). **Prod has no such bastion**, and standing one up
would itself be a prod infrastructure change — out of bounds here.

Instead, prod already runs an EC2 instance named `ec2-bastion-host`
(`i-0a4a14ba10abb7aa1`), already SSM-managed, in the same VPC as prod's OpenSearch domain —
and that domain's own security group already explicitly allow-lists inbound 443 from the
bastion's security group. This path was evidently built for exactly this kind of access
already. `cloud-tunnel.sh --env prod` uses it via `aws ssm start-session
--document-name AWS-StartPortForwardingSessionToRemoteHost`, in place of `ssh -L` — same
idea (a local port forwards to a remote host:port), different transport. **No new EC2, no
security-group change, nothing new deployed into prod.**

One real consequence of the different transport: AWS SSM's port-forwarding plugin binds only
`localhost` (127.0.0.1), with no parameter for an arbitrary loopback alias the way `ssh -L`
has. Dev's OpenSearch forward already uses 127.0.0.1, so **prod's OpenSearch tunnel cannot be
open at the same time as dev's** (`cloud-tunnel.sh` refuses the SSM-side open with a message
naming this). Prod and test can coexist (test uses 127.0.0.2). The Postgres forward has no
such restriction — any env can use a distinct high local port there.

---

## Quick Start: Connect & Start, End to End

Run from `~/dev/scripts/novhub-local-stack`.

```bash
# 1. Sign in - your own browser/SSO auth, not something this tooling can do for you.
aws sso login --profile novai-prod --region us-west-2
```

### First time only: confirm the SSM path works before relying on it

Two things need confirming once, live, before trusting the rest of this flow for real work —
not something to repeat on every session:

1. **SSM session permissions, with the same privileges the real forward needs.** Local port
   443 is privileged, so this needs `sudo` from the start — and `sudo` must be told to keep
   your own SSO-cached credentials, not root's (root has none). This is exactly the command
   `cloud-tunnel.sh` runs internally for the OpenSearch forward, run here standalone first:
   ```bash
   sudo --preserve-env=HOME,AWS_PROFILE,AWS_CONFIG_FILE,AWS_SHARED_CREDENTIALS_FILE \
     aws ssm start-session --profile novai-prod --region us-west-2 \
     --target i-0a4a14ba10abb7aa1 \
     --document-name AWS-StartPortForwardingSessionToRemoteHost \
     --parameters '{"host":["vpc-novcloud-domain-7fcpvruelgaiqrfnt2govxxgaq.us-west-2.es.amazonaws.com"],"portNumber":["443"],"localPortNumber":["443"]}'
   ```
   Wait for `Port 443 opened for sessionId ...` / `Waiting for connections...` before moving
   to the next terminal — `Starting session with SessionId: ...` alone is not success, it's
   just the session negotiating; without `sudo`, it fails to bind 443 at this point with no
   further output, which looks identical to "still connecting" but never resolves. Then, in
   another terminal:
   ```bash
   curl -k -I https://127.0.0.1:443/
   ```
   **Expected (confirmed working):**

   ```text
   HTTP/2 401
   date: ...
   content-type: text/plain; charset=UTF-8
   content-length: 12
   access-control-allow-origin: *
   www-authenticate: Basic realm="OpenSearch Security"
   ```

   The `401` is correct and expected — curl sent no credentials, so OpenSearch's real security
   plugin challenged it, which proves the forward reached the genuine OpenSearch endpoint end
   to end. A TLS handshake error (no HTTP response at all) also counts as reaching something,
   just earlier in the stack. `curl: (7) ... Couldn't connect to server` means the forward
   itself never came up — see Troubleshooting below. Stop the session (Ctrl-C) once confirmed.
2. **Confirm the real flow, not just the manual test.** Step 3 below (the real
   `cloud-tunnel.sh open --env prod`) runs the same `sudo --preserve-env=...` command
   internally — confirm it succeeds end to end too, not just the manual test above.

If it fails, the error names what's missing (an IAM permission, a profile/region, or a
genuinely closed network path).

### Then, every session

```bash
# 2. Map prod's real OpenSearch hostname to the local loopback the tunnel will use.
./cloud-hosts.sh add --env prod

# 3. Open both forwards over SSM (sudo password requested once, for the privileged
#    OpenSearch port - same as dev/test).
./cloud-tunnel.sh open --env prod

# 4. Cloud-local's own preflight: secrets permissions, S3 bucket/JWT_SECRET config, AWS ARN
#    (asserts account 120569605614), tunnel listeners, and a full connectivity re-check.
./cloud-local.sh preflight --env prod

# 5. Start NovApi and NovApp against prod's real cloud data.
./cloud-local.sh start --env prod
```

Step 5 ends with `cloud-local ready: NovApp http://localhost:5173 -> NovApi
http://localhost:3000` on success. Open `http://localhost:5173` and **browse only** — see the
read-only section above.

```bash
# 6. Stop the local apps (keep tunnels open for more work).
./cloud-local.sh stop --env prod

# 7. Full teardown: close both forwards and remove the /etc/hosts mapping.
./cloud-tunnel.sh close --env prod
./cloud-hosts.sh remove --env prod
```

There is no single `ingest-env.sh`-style wrapper for prod (that script is scoped to the
synthetic-ingest workflow, which prod deliberately stays out of) — steps 2–3 and 6–7 above are
the same work `ingest-env.sh up`/`down` do for dev/test, just run directly.

---

## Troubleshooting (prod-specific only)

For anything else (SSO token expiry, `/etc/hosts` mapping issues, port already in use), each
Quick Start step above already names the exact missing piece on failure — the same behavior
`cloud_local_tunnel_mode_runbook.md` describes for dev/test, not repeated here.

| Symptom | Cause / fix |
| --- | --- |
| `cloud-tunnel.sh open --env prod` fails with "session-manager-plugin" not found | Install it (see Prerequisites) — dev/test's SSH tunnels never needed it, so it's easy to miss on a fresh machine. |
| `aws ssm start-session` prints `Starting session with SessionId: ...` and then nothing — `curl` to the forwarded port refuses the connection | Ran without `sudo`/`--preserve-env` while targeting local port 443 — it failed to bind and produced no further output, which looks like it's still connecting. Re-run with the full `sudo --preserve-env=...` command from the first-time check above. |
| `preflight` passes but `start` still fails to reach OpenSearch/Postgres | `preflight` only checks the tunnel is listening, not that NovApi's own request path through it works end-to-end — check `.state/cloud-local/cloud-local-novapi.log` next. |
| OpenSearch forward works alone but fails once dev's tunnel is also open | Expected — see "Why SSM instead of SSH" above; close dev's tunnel first (`./cloud-tunnel.sh close --env dev`). |
