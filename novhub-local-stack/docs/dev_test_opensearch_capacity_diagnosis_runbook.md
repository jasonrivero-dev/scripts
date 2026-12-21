# Dev vs Test OpenSearch Capacity Diagnosis Runbook

Tracks the step-by-step diagnosis of why NovHub's Analytics page (Process Window Monitoring,
`weld_stats/batch`) times out and returns empty/partial data on **test** far more than on **dev**,
for the same robot (1555) and similar query shapes. Each step below is done in order; results are
recorded here as they come in, not left to scroll back through chat.

Background: `weld_stats/batch` queries OpenSearch per date-range chunk with a hard 30000ms
timeout and 0 retries (NovApi, confirmed via NOVAPI HUB-123). A chunk that doesn't get an answer
in time returns a flat 500 (`TimeoutError`); a backed-up request queue on top of that returns 503.
Ruled out already: frontend rendering (Chrome trace shows negligible scripting time on both
envs), OpenSearch field mapping (`weld_session.*.keyword` confirmed present on test), and missing
synthetic fields (`live_voltage`/`arc_time` present on 98%+ of test's robot 1555 docs).

## Summary

Both reported symptoms — empty Process Window Monitoring data on wide date ranges, and
~150s/111s page loads — have the same root cause: **test's OpenSearch domain
(`novcloud-domain`) has breached AWS's own shard-to-JVM-heap ratio.** Its single data node
carries 123 shards against a 100-shard ceiling for its heap size (AWS's own "Shard Count"
cluster insight, HIGH severity, active since 2026-11-23 — not caused by today's ingest or
investigation). Every `weld_stats/batch` query times out at NovApi's hard 30000ms limit
because the overloaded node can't answer in time; a timeout returns a flat 500, which is
what the frontend shows as missing/partial data.

Ruled out directly, not assumed: frontend rendering cost, OpenSearch field mapping,
missing/malformed synthetic data, NovApi code differences, and test having weaker hardware
(test's instance, `m7g.large.search`, is bigger than dev's `t3.medium.search`, with double
the storage and throughput — dev just searches far fewer shards per query, 1 vs test's 59
for the same single-robot scope).

**Decided and done 2026-12-20:** scaled `novcloud-domain` from 1 to 2 data nodes (reversible) and
removed a confounding WIP branch from the local NovApi under test. Verified: real, large
improvement (was 15/17 calls failing; now 0/1 to 2/4 depending on range), but **not fully
resolved** — failures reappear as the date range widens. See "Remediation" for the steps/rollback
and "Step 4" for the post-fix verification and what's still open.

---

## Step 1: Compare robot 1555's real document volume, dev vs test

**Status: done.**

| Metric | dev | test |
| --- | --- | --- |
| Total docs (`robot.robot_id=1555`) | 1,059,180 | 2,647,913 |
| ...with `arc_time` | 1,038,014 | 2,609,280 |
| ...with `run_id` | 1,058,869 | 2,643,498 |
| ...with `weld_session` | 1,058,869 | 2,643,498 |
| ...with `live_voltage` | 1,038,014 | 2,609,280 |
| ...with `weld_summary` | 20,129 | 22,287 |
| `_shards` searched for this count | **1** | **59** |

Test has ~2.5x dev's document volume for this robot. More notable: test's query touched **59**
shards, dev's touched only **1**. That shard-count gap could explain a large part of the latency
difference on its own (more shards = more per-shard work + coordination to merge results),
independent of raw document count. Worth confirming directly in Step 2 (is this a real
sharding/rollover difference between the two domains, or an artifact of this one query).

How this was obtained: through each env's own SigV4-tunneled OpenSearch (`cloud-tunnel.sh`
already open from `ingest-env.sh up --env <dev|test>`), a scoped `_count` query filtered to
`robot.robot_id=1555`, with and without each field via `exists`.

---

## Step 2: Confirm each domain's actual specs (instance type, node count, engine version)

**Status: dev done, test pending.** The `novai-test` AWS profile was denied `es:ListDomainNames`
when tried from this tool, so this needs the AWS Console directly (same pattern as
`prod_aws_specs_check_runbook.md`, applied to dev/test instead of prod).

1. Sign in to AWS SSO. On the account/role picker, expand **novai-dev** (`905418409424`) and
   click **AdministratorAccess**.
2. Set the region selector (top right) to **US West (Oregon)** (`us-west-2`).
3. Go to **Amazon OpenSearch Service** → **Domains**. Open the dev NovAI domain (only one listed
   there: **`os-dev`**).
4. Record from **Cluster configuration**.
5. In a separate browser profile/window (so the dev session stays open), sign in again with
   **novai-test** (`978364618948`) → **AdministratorAccess**.
6. Record both sets of numbers in the table below.

**Status: both done.**

| Setting | dev (`os-dev`) | test (`novcloud-domain`) |
| --- | --- | --- |
| Engine version | OpenSearch 2.19 (`OpenSearch_2_19_R20250920`) | OpenSearch 3.5 (`OpenSearch_3_5_R20261119`) |
| Cluster health | Yellow | Yellow |
| Cluster insights | 0 active | **2 active** |
| Availability Zones | 1-AZ, no standby | 1-AZ, no standby |
| Instance type | t3.medium.search | **m7g.large.search** |
| Number of data nodes | 1 | 1 |
| Dedicated master nodes | No | No |
| UltraWarm | No | No |
| Storage type | EBS, gp3 | EBS, gp3 |
| EBS volume size | 100 GiB | 200 GiB |
| Provisioned IOPS | 3000 | 3000 |
| Provisioned throughput | 125 MiB/s | 250 MiB/s |
| Max clause count | 1024 | 1024 |
| Field data cache allocation | 20 | 20 |

Primary shard count / replicas for `weld-data-stream` itself isn't shown on this console page —
still needs a direct index-settings read (Indexes tab, or `GET weld-data-stream/_settings`) if we
want the exact number, on both envs.

**Conclusion, revised:** test is NOT the smaller/weaker cluster. It's the same single-node
topology as dev, but on a **bigger instance class** (`m7g.large` Graviton vs dev's `t3.medium`,
double the storage and throughput). So "test just has worse/smaller hardware" is ruled out —
if anything test's box is more capable. That makes the Step 1 shard-count gap (1 shard searched
on dev vs 59 on test) the dominant remaining lead, and it must come from the data/index
configuration (shard count or rollover policy on `weld-data-stream`), not from node count or
instance size, since both are single-node.

**Confirmed, not just inferred:** opened test's Cluster Insights panel. Two ACTIVE
recommendations, generated by AWS itself (not our own analysis):

| Insight | Type | Severity | Status | Generated |
| --- | --- | --- | --- | --- |
| **Shard Count** | RECOMMENDATION | **HIGH** | ACTIVE | 2026-11-23 |
| Misconfigured Replica | RECOMMENDATION | MEDIUM | ACTIVE | 2026-12-17 |

AWS itself has flagged test's shard count as a high-severity problem — independent confirmation
of the Step 1 finding (59 shards searched on test vs 1 on dev). Dev has 0 active insights.

Also visible on the Cluster health page for test, same time window (~11:45-12:30 today):

- **CPU utilization: pegged near 100% sustained**, not a spike — a single `m7g.large.search`
  node running that hot alone explains 30s+ query response times.
- Cluster status: solid Yellow throughout, not transient.
- HTTP requests by response code: visible non-2xx (4xx/5xx) bands throughout, consistent with
  the `weld_stats/batch` 500/503s already captured.

**Shard Count insight, opened — root cause confirmed:**

> Description: "Your OpenSearch Cluster has breached the number of shards allowed on the nodes
> based on its JVM. Consider implementing below recommendations."
> What Happened: "Your OpenSearch Cluster has breached the number of shards based on the data
> node's JVM. As a best sharding practice, we should not have more than 25 shards per 1GB of JVM."

| Node | Shards (actual) | Shards allowed |
| --- | --- | --- |
| `e67d59625bdec75e673de8255d4627cb` | **123** | **100** |

Test's single node is carrying 123 shards against a 100-shard ceiling for its JVM heap size —
a 23% over-allocation, flagged by AWS as HIGH severity since 2026-11-23 (nearly a month before
today's investigation; pre-existing, not something today's work caused). This is the confirmed
mechanism behind the 30s+ query times and the `weld_stats/batch` 500/503s: too many shards per
node means every query (even one scoped to a single robot) has to touch far more shards than
necessary, multiplying per-shard overhead and competing for the same JVM heap/CPU.

---

## Conclusion

**Root cause:** test's OpenSearch domain (`novcloud-domain`) is over AWS's own recommended
shard-per-JVM-heap ratio (123 shards vs a 100-shard ceiling on its single node) — a pre-existing
misconfiguration (flagged by AWS since 2026-11-23), not something caused by today's ingest or
investigation, though the day's large synthetic ingest and repeated dashboard loads added query
load on top of an already-strained node. This is NOT a hardware-size problem (test's instance,
`m7g.large.search`, is actually bigger than dev's `t3.medium.search`), NOT a NovApi code/branch
issue, NOT a frontend/rendering issue, and NOT missing/malformed synthetic data — all of those
were checked directly and ruled out earlier in this document.

**Not yet addressed:** the second active insight, "Misconfigured Replica" (MEDIUM severity,
since 2026-12-17) — likely a second, smaller contributing factor; not opened/detailed yet.

**Decision needed from the owner:** how to bring test's shard count under the 100-shard ceiling
— options include reducing the number of shards per index/rollover policy on `weld-data-stream`,
increasing the node's JVM heap (bigger instance or more heap allocated), or reindexing with a
smaller shard count. This is a live-infra change to a shared QA environment and needs explicit
sign-off before anyone acts on it (see "Open question" above).

---

## Step 3: Cluster health / node stats on test (read-only, via the already-open tunnel)

**Status: not yet run — next, pending go-ahead.** No `sudo` or fresh AWS login needed: test's
tunnel and AWS SSO session are already live from today's ingest. Confirms or kills the
"test's cluster is still digesting the recent 20,000-run bulk ingest" hypothesis (pending merge
tasks, JVM heap pressure, thread pool rejections).

Commands (run through the same SigV4 tunnel mechanism as Step 1, GET requests, no body):

```text
GET /_cluster/health
GET /_nodes/stats/jvm,thread_pool,indices
```

Fields to read once run: `cluster_status`, `relocating_shards`, `initializing_shards`,
`unassigned_shards`; per node: `jvm.mem.heap_used_percent`, `thread_pool.search.rejected`,
`thread_pool.search.queue`, `indices.merges.current`.

Repeat the same two calls against **dev** once dev's tunnel is confirmed open (Step 1 already
opened it), for a direct side-by-side comparison.

---

## Remediation — decided 2026-12-20

**Owner decision:** "I will make that call. lets fix this in test. if they complain we'll put it
back." A reversible scale-out on `novcloud-domain`, not a reindex — recorded in the decision
tracker as `HUB-123 API-5`.

**Action:** add a second data node to `novcloud-domain` (same instance type,
`m7g.large.search`, 1 → 2 nodes). This roughly doubles the cluster's total JVM heap, which
raises the AWS shard ceiling well past the current 123 shards, and splits the sustained ~100%
CPU load observed in Step 2 across two nodes instead of one. Fully reversible: the same console
screen, set the node count back to 1.

Steps (owner runs — live AWS change, needs AWS Console; `novai-test` has no `es:*` CLI access
from this tooling, confirmed in Step 2):

1. Sign in to AWS SSO → **novai-test** (`978364618948`) → **AdministratorAccess** → region
   **US West (Oregon)** (`us-west-2`).
2. **Amazon OpenSearch Service** → **Domains** → **`novcloud-domain`** → **Cluster
   configuration** → **Edit**.
3. **Data nodes**: set count to **2** (keep instance type `m7g.large.search`). Submit.
4. AWS applies this as a blue/green deployment — the domain stays available, takes several
   minutes (console shows "Processing"). Wait for domain status to return to **Active**.
5. Recheck **Cluster health → Insights**: confirm the "Shard Count" insight clears (may take a
   few minutes after the config settles to re-evaluate).
6. Re-test: reload the NovHub Analytics page against test at the wide date range; confirm
   Process Window Monitoring renders data and the page load drops well under the prior ~150s.

**Rollback** ("if they complain we'll put it back"): same Edit screen, Data nodes count back to
1, Submit — also a blue/green deployment, no data loss.

**If this doesn't clear the insight:** next lever is bumping instance size
(`m7g.large.search` → `m7g.xlarge.search`, doubling per-node RAM/heap) on the same Edit screen,
same reversibility. Not needed unless step 5 shows the insight still active.

**Done, rechecked 2026-12-20:** node count change completed (Active, Configuration change status
Completed, 2 data nodes confirmed). Rechecked the Shard Count insight immediately after — it is
**still ACTIVE**, same numbers, same node: `e67d59625bdec75e673de8255d4627cb`, 123 shards / 100
allowed, Resolved time "-". Also opened its **Recommendations** tab (not checked before this
point) — AWS's own suggested fix is:

> **Option 1 — Shard Count Optimization: Scale Up Instance Type.** "Your OpenSearch Cluster has
> exceeded the recommended ratio of 1:25 between JVM size and number of shards per data node,
> which can impact cluster performance. Consider upgrading your data nodes to an instance type
> of more RAM."

AWS's own recommendation is an instance-type bump, not a node-count increase. Two explanations,
not yet distinguished: (a) existing shards haven't rebalanced onto the new node yet (can take
time after a topology change) and the insight metric is stale, or (b) node count alone doesn't
change the per-node ratio enough and the instance-type bump is actually required. Next: test the
real dashboard behavior regardless (the functional signal, not the insight label) — then give
the insight more time to re-evaluate, or bump instance size per AWS's own Option 1 if the
dashboard still shows the same failures.

**Not yet addressed:** the second active insight, "Misconfigured Replica" (MEDIUM severity,
since 2026-12-17) — not opened/detailed; likely a smaller, separate contributing factor, worth
a look after this fix lands.

---

## Step 4: Post-remediation verification (2026-12-20)

**Status: done — partial improvement confirmed, not fully fixed.**

### Cluster health, read directly (not just the Console insight label)

Via the same SigV4 tunnel mechanism as Step 1 (`GET /_cluster/health`, `GET
/_cat/recovery?v&active_only=true`):

```text
status: green (was Yellow before the scale-out)
number_of_nodes: 2, number_of_data_nodes: 2
active_primary_shards: 126, active_shards: 252
relocating_shards: 0, unassigned_shards: 0
active recoveries: none
```

Shard rebalancing across the two nodes had already finished (no active recoveries, 0 relocating).
**Correction:** this originally assumed an even ~63/node split from `active_primary_shards /
number_of_data_nodes` without checking the real per-node breakdown — that assumption was wrong.
See Step 5: each node actually carries the full shard count (127), not half of it.

### Also removed: NovApi's uncommitted HUB-174 branch

`~/dev/NovApi`'s local checkout was on `jaguar/HUB-174-NovApi-concurrency-limiter-wrong-instance-divisor`
with uncommitted changes to the concurrency limiter — a confound flagged earlier in this
investigation. `git stash` (confirmed via `git diff origin/main --stat` returning empty) and a
`cloud-local.sh restart --env test` put the local NovApi actually under test back on clean
`origin/main`, isolating the OpenSearch fix from that WIP code.

### HAR export gotcha (tooling note, not a NovHub bug)

Several HAR exports at wider ranges came back with **zero** `weld_stats/batch` entries even
though the page visibly rendered real data — despite "Keep log" checked, "All" selected, no text
filter, single tab. Live-filtering the Network panel by typing `weld_stats` into its Filter box
*before* exporting reliably captured the real entries; an unfiltered "Save all as HAR" did not,
for reasons not pinned down (a DevTools export quirk, not a frontend or backend issue).

### Real results, by date range (robot 1555, test, post scale-out + clean NovApi)

| Range | `weld_stats/batch` calls | Failures | Median time | Slowest |
| --- | --- | --- | --- | --- |
| 1 week | 7 | 1×503 | ~6.5s | 21.6s |
| 2 weeks | 1 | 0 | 5.5s | 5.5s |
| 1 month | *(not cleanly captured — see below)* | | | |
| 2 months | 4 | **2×503** | 15.6s | 19.0s |

Clear, real improvement over the pre-fix baseline (previously 15 of 17 calls failing at a
similar scale) — but **not fully resolved**: the failure rate climbs back up with range width.
At 2 months, half the chunks still fail.

### Resolved: the "stale data with zero network calls" mystery

At the 1-month range, repeated quick re-tests showed 0 `weld_stats/batch` calls (confirmed live
via the Network panel filter, not just an export artifact) while the donut/chart still rendered
populated-looking data. This looked like it could be a frontend bug (stale data left on screen
when a query is skipped). NOVAPP HUB-123 checked the actual code
(`ProcessWindowMonitoring.tsx:986-995`, `MachineOperationTrends.tsx:477-494/742-757`,
`useChunkedBatchQuery.ts:107-124`): a genuinely skipped/empty query resets to `{}` and renders
all-zero bars, not stale data — so that wasn't it. A clean test at a range never hit before in
this session (2 months, true fresh navigation) reproduced real network calls with real partial
failures and correctly rendered an **empty** chart — confirming the earlier "0 calls, real data"
cases were RTK Query cache hits from rapid repeated testing at the same range within its ~60s
cache window, not a bug. No frontend fix needed here.

### Updated conclusion

The shard-count fix (2-node scale-out) plus removing NovApi's WIP branch genuinely improved
test's `weld_stats/batch` reliability by a large margin, but did not fully close the gap to
dev's behavior — failures reappear as the date range widens. AWS's own Shard Count insight never
actually cleared in the Console. Step 5 below settles why — the insight is genuinely correct,
not a stale Console read.

---

## Step 5: Per-node shard distribution + insight re-check (2026-12-20)

**Status: done — Shard Count insight confirmed genuinely still active, not stale.**

### Insight panel, "show resolved" toggled on

| Insight | Severity | Status | Since |
| --- | --- | --- | --- |
| Misconfigured Replica | MEDIUM | **RESOLVED** (2026-12-20 13:12:34) | 2026-12-17 |
| Incorrect Cluster Manager Configuration | MEDIUM | **ACTIVE (new)** | 2026-12-20 13:41:06 |
| Shard Count | HIGH | **ACTIVE (unchanged)** | 2026-11-23 |

"Misconfigured Replica" clearing is a real, attributable result of the 2-node scale-out — with
only 1 node, a replica had nowhere to go; with 2, it does. "Incorrect Cluster Manager
Configuration" is new since the scale-out and not yet investigated — most likely AWS flagging
that this domain now runs 2 data nodes with no dedicated cluster-manager node (its own general
recommendation past 1 data node). "Shard Count" remaining active prompted a proper per-node
check, below, rather than continuing to assume Console lag.

### Per-node shard breakdown (`GET /_cat/shards?h=index,shard,prirep,state,node`)

Reused the existing SigV4 tunnel (`cloud_common.py`'s `sigv4_request`); hit a `403
SignatureDoesNotMatch` on the first attempt because the request's unencoded commas in the `h=`
query value didn't match what botocore used to compute the signature — fixed by percent-encoding
them (`h=index%2Cshard%2Cprirep%2Cstate%2Cnode`) before calling `sigv4_request`. This is a real,
reusable gotcha in `cloud_common.py` for any caller passing reserved characters in a query string
— not yet fixed in the shared helper itself, only worked around in a scratch script this time.

| Node | Primaries | Replicas | Total |
| --- | --- | --- | --- |
| `e67d59625bdec75e673de8255d4627cb` (original, the node the insight names) | 126 | 1 | **127** |
| `815c326347e936a7b8a6e240e0bad839` (new) | 1 | 126 | **127** |

Reconciles with `_cluster/health`: 127 active primaries + 127 active replicas = 254 active
shards. **Both nodes individually carry 127 shards against the same 100-shard ceiling** — the
scale-out gave every primary somewhere to put its replica (fixing "Misconfigured Replica"), but
OpenSearch placed nearly all of each node's load as the mirror image of the other (one node
almost-all-primaries, the other almost-all-replicas) rather than splitting primaries themselves
across both nodes. Total shard count also grew naturally since the insight first fired
(123 → 127), since this is a live, growing synthetic dataset. Net effect: **shard density per
node is unchanged** by adding a node, because both nodes are the same instance type
(`m7g.large.search`, same JVM heap) — "Shard Count" is correctly still active, not a stale read.
This matches AWS's own Recommendations text already quoted above: the fix for this specific
insight is an instance-type bump (more heap per node), not more nodes at the same size.

### HUB-174 branch un-stashed, with the user's correction of my/NOVAPI's risk framing

Decision: with the OpenSearch capacity fix in and residual failures now specifically 503s (not
the 500 TimeoutErrors the pre-fix baseline was dominated by), re-introduced NovApi's uncommitted
`jaguar/HUB-174-NovApi-concurrency-limiter-wrong-instance-divisor` branch (the one targeting
503-mode throttling) to retest. NOVAPI flagged that without `NOVAPI_ASG_NAME` configured, the
limiter's instance-count falls back to 1, handing the full 80-request budget to one process.
**User caught the flaw in that framing:** instance-count = 1 *is* the fix — the whole point of
the HUB-174 branch (per its own name) is that the old hardcoded divisor of 4 was wrong because
dev/test each genuinely run only 1 real instance; and `cloud-local`'s NovApi isn't running inside
test's real Elastic Beanstalk/ASG at all, it's a local process on this machine, so there is no
real ASG to look up for it in the first place. Instance-count = 1 is the objectively correct
value for this local test context.

Executed: `git stash pop stash@{0}` (the HUB-174 WIP stash; an unrelated pre-existing
`stash@{1}` was left untouched), `npm install` (clean, pre-existing moderate-severity advisories
only, one unrelated `EBADENGINE` warning), `cloud-local.sh restart --env test` (reported a
transient stale port-occupied message, same as every restart this session; `lsof` showed the
ports genuinely free immediately after, and a plain `start --env test` came up clean). NovApi's
log showed normal startup and traffic, no fatal errors from the new concurrency-limiter code.

### Retest with HUB-174 applied

`analytics-weld_stats-after-popping-stash.har`, via `perf-report.sh` (status codes read directly
from the HAR — `perf-report.sh` doesn't surface them):

| Calls | Failures | Median total | Slowest |
| --- | --- | --- | --- |
| 10 | 2×503 | 14.1s | 32.7s |

Failure rate (2/10 = 20%) is better than the pre-HUB-174 2-month baseline (2/4 = 50%) at a
comparably wide range, but successful calls are now individually slower (up to 32.7s, vs. 19.0s
slowest pre-HUB-174) — consistent with the limiter trading some failures for more queuing/wait
time rather than eliminating load. Still returns 503 (not 429 or another shape), so NovApp's
frontend adaptive pool (`concurrencyLimit.ts`'s `isHttp503` trigger) still engages correctly —
the compatibility risk NOVAPP flagged did not materialize.

### Open, for the owner

1. ~~Instance-type bump~~ — **decided and in progress** (see Step 6).
2. "Incorrect Cluster Manager Configuration" (new, MEDIUM) not yet investigated.
3. The `cloud_common.py` SigV4 comma-encoding bug is real and reusable — worth fixing in the
   shared helper itself rather than leaving each caller to work around it.
4. **Retention policy on `weld-data-stream`** (see Step 6) — whether to add a delete phase, and
   if so, how much history must stay live-queryable. Separate, bigger decision from the instance
   bump; not yet made.

---

## Step 6: Why dev is faster — root cause of the shard counts, not just the symptom (2026-12-20)

**Status: done — exact mechanism confirmed, not inferred.**

### Decision: bump test's instance type, not shrink it to match dev's

Owner asked directly why the fix is to make test's domain *bigger* rather than making it match
dev's smaller instance (`t3.medium.search`). Answer: dev being smaller is not why dev is faster.
Test genuinely needs more capacity — it holds 2.5x dev's document volume for this robot
(2.65M vs 1.06M) and has a separately-confirmed higher total shard count (123-127 vs. AWS's
100-shard ceiling for this instance size). Shrinking test's instance would lower the ceiling
right as the fix needs to raise it, making the AWS-flagged overload worse, not better. Dev's real
edge — fewer shards touched per query — is a data/retention fact, not an instance-size fact (see
below); matching dev's instance type would not touch it.

### Confirmed mechanism: `weld-data-stream` rollover with no deletion phase

Pulled directly from test's OpenSearch (`GET /_data_stream/weld-data-stream`, `GET
/_plugins/_ism/explain/.ds-weld-data-stream-*`), via the same SigV4 tunnel:

- **`weld-data-stream` is a rollover/time-series data stream**, a chain of backing indices
  (`.ds-weld-data-stream-000003` ... `-000061`), each created fresh when the ISM rollover policy
  (`weld-data-stream-policy`) triggers. Each backing index is created with a fixed
  `number_of_shards: 1` + `number_of_replicas: 1` — confirmed directly from index settings.
- **Exact backing-index count on test: 59** (`.ds-weld-data-stream-000003` through `-000061`,
  counted directly from the data stream's own index list — not an estimate).
- **This is an exact match to the 59 shards a single-robot query touches** (Step 1/2 finding) —
  because each backing index holds exactly one shard, a query spanning the full retained history
  touches exactly one shard per generation. 59 generations, 59 shards. Confirmed, not coincidence.
- **Rollover trigger, from the ISM explain output**: `min_primary_shard_size: 50gb` OR
  `min_index_age: 7d`. The current (still-open) generation is only 642.6MB at 2.6 days old —
  far under the size threshold — so **age (7 days) is the practical trigger**: roughly one new
  backing index every week.
- **No delete phase found.** Once a generation rolls over, its ISM state shows
  `policy_completed: true`, `enabled: false` — the policy is done managing it, but nothing
  removes it. Every backing index this data stream has ever created is still live.
- **Shard-count math reconciles cleanly at this number**: 59 backing indices × 2 (primary +
  replica) = 118, plus a handful of small system indices (`.opensearch-observability`,
  `.plugins-ml-task`, `.opendistro_security`, etc., 1 shard + 1 replica each) accounts for the
  rest, landing at the 123-127 total AWS's Shard Count insight is flagging.

### What this means

The root cause one level below the AWS insight isn't "too little node capacity" on its own —
it's a **data stream with no retention/deletion policy**, accumulating one more shard-pair every
~7 days, forever, regardless of how big the nodes are. The instance-type bump (in progress,
decided and running as of this writing) is the correct *immediate* lever: reversible, touches no
data, raises the ceiling so the current 59-generation accumulation stops breaching it. It does
**not** reduce the 59-shards-per-query fan-out itself — queries will keep touching all 59 (growing
by ~1 every week) regardless of instance size. The structural fix for that, if wanted, is adding
a delete phase to `weld-data-stream-policy` (e.g., delete backing indices older than N
weeks/months) — a separate decision about how much weld-data history must stay live-queryable on
this cluster, not yet made.

**Not yet confirmed:** dev's own backing-index count for `weld-data-stream`, to verify directly
that it's proportionally lower (implied by the already-confirmed 1-shard-touched fact, but not
independently re-measured against dev's own data stream this session).

---

## Step 7: Post-xlarge retest (2026-12-20)

**Status: done — real, substantial improvement at normal ranges; residual failures at extreme
range match the Step 6 mechanism exactly, not a new problem.**

Instance-type bump finished cleanly: confirmed live via `/_cat/nodes` before vs. after — 2 data
nodes, `heap.max` doubled from `4gb` to `8gb` each (the blue/green swap from `m7g.large.search`
to `m7g.xlarge.search`), `relocating_shards: 0`, `active_shards_percent_as_number: 100.0`
throughout, no data loss (standard AWS blue/green mechanism — copies shards to new nodes before
dropping them from old ones). Both NovApi (HUB-174 branch) and NovApp (HUB-174 frontend
concurrency-pool branch) were stashed back to clean `origin/main` beforehand, confirmed by each
peer session directly, so this retest isolates the OpenSearch change alone.

Captures (`perf-report.sh` for timing, direct HAR status read for status codes — unchanged
established method):

| Range | Calls | Failures | Median total | Slowest |
| --- | --- | --- | --- | --- |
| 1 week | 6 | 0 | 4.9s | 10.9s |
| 2 months | 2 | 0 | 8.1s | 8.1s |
| 1 year (new, never tested before) | 22 | 2×503 (9%) | 26.2s | 36.1s |

Compared to the pre-xlarge baseline (Step 4, same clean-NovApi state, 2-node but still
`m7g.large.search`):

| Range | Pre-xlarge | Post-xlarge |
| --- | --- | --- |
| 1 week | 7 calls, 1×503, slowest 21.6s | 6 calls, **0 failures**, slowest 10.9s |
| 2 months | 4 calls, 2×503, slowest 19.0s | 2 calls, **0 failures**, slowest 8.1s |

At both ranges actually re-tested, failures dropped to zero and slowest times roughly halved.
Real, substantial improvement from the instance bump alone.

**1 year is not a regression — it's the Step 6 mechanism, confirmed again.** This range was never
tested before the bump, so there's no "before" to compare against; it's also wide enough to
plausibly span all 59 retained backing-index generations (none ever get deleted — Step 6), the
same shard-fan-out ceiling that exists at any range wide enough to reach that far back. The
residual 503s and multi-second latencies at this range are exactly what Step 6 predicts: the
instance bump raises per-node capacity, it does not reduce how many shards a wide-enough query
must still touch.

### Conclusion after both fixes

Both decided fixes (2-node scale-out, then instance-type bump) are real, verified improvements —
not placebo. At realistic/normal query ranges (a week, a couple of months), test now matches the
reliability profile this investigation originally wanted. The remaining gap is isolated to very
wide ranges (a year), and its cause is now fully understood (Step 6: a data stream retaining
every rollover generation it has ever created, with no delete phase) rather than mysterious. The
only way to close that last gap is the retention-policy decision flagged in Step 6 — not another
instance bump, which would only buy headroom, not reduce the shard count a year-wide query has to
touch.

**Shard Count insight: now genuinely RESOLVED** (confirmed in Console, resolved time 2026-12-20
15:26:09) — settles the earlier back-and-forth about whether it was stale vs. real. At 4gb heap
(pre-bump), AWS's own stated ratio (25 shards/1GB JVM) gave a 100-shard ceiling, and 127
shards/node genuinely breached it (Step 6) — the insight being ACTIVE then was correct, not
stale. At 8gb heap (post-bump), the ceiling becomes ~200, comfortably above the still-unchanged
127 shards/node — so clearing was the mathematically expected outcome, confirmed once the
Console finished re-evaluating. Only "Incorrect Cluster Manager Configuration" (MEDIUM, new since
the first scale-out) remains active, not yet investigated.

A fresh 1-year retest is planned now that the domain has fully settled past this point (the
earlier 1-year capture in Step 7 was taken while this insight was still pending re-evaluation) —
results to follow.

### Fresh 1-year retest, after Shard Count resolved

One retest attempt (`analytics-weld_stats-after-xlarge-1-year-2.har`) came back with only 246
run_ids requested in a single call — a tiny fraction of real scope (the original 1-year capture
requested 42,286). Not a valid comparison; almost certainly an upstream query (the run-id list
feeding `useChunkedBatchQuery`, not `weld_stats/batch` itself) served from RTK Query's in-memory
cache. Discarded.

A second attempt (`analytics-weld_stats-after-xlarge-1-year-3.har`) matched real scope (40,286
run_ids requested, comparable to the original 42,286) and is the valid comparison:

| | Before (Shard Count still active) | After (Shard Count resolved) |
| --- | --- | --- |
| Calls | 22 | 21 |
| Failures | 2×503 (9%) | 1×503 (4.8%) |
| Median | 26.2s | 24.6s |
| Slowest | 36.1s | 40.6s |

Modest improvement (failure rate roughly halved, median slightly better), not a dramatic fix —
slowest actually got a bit worse. Consistent with Step 6: resolving the shard-count ceiling buys
capacity headroom, it doesn't reduce how many of the ~59+ backing-index shards a year-wide query
still has to fan out across. The remaining gap at this range is the retention-policy decision
(Step 6), not something the instance bump was ever going to fully close on its own.

### Separate finding: Process Window Monitoring's empty chart is a NovApp frontend bug, not OpenSearch/ingestion

At the 1-year range, the Process Window Monitoring stacked-bar chart rendered as a tiny
broken-image-style placeholder instead of any bars, while the donut/KPI cards above it (fed by
the same `weld_stats/batch` data) showed real data. Confirmed via direct HAR inspection that the
backend data is real and well-formed (20/22 chunks returned well-formed per-run data). Root cause,
fully diagnosed by NOVAPP HUB-123 via live DOM inspection + code citations
(`ProcessWindowMonitoring.tsx:101-102/1007-1014`): the component renders one 20px-tall row per
group with no virtualization/pagination. At the 1-year range it computed ~20,065 groups (near
1 group per run, suggesting `groupBy`/`buildGroups` isn't aggregating much at this scale) →
canvas height ~501,750px × width 1142px ≈ 573M pixels, past the browser's hard canvas size
ceiling (~268M px in Chrome). The browser can't allocate a backing store that large and silently
renders its native broken-image fallback — not a JS error, not an OpenSearch/ingestion problem.
This is NovApp's own ticket to fix (virtualize the bar list, and/or fix the grouping aggregation),
tracked in their own repo — noted here only because it was found during this investigation and
could otherwise be mistaken for a data/capacity issue.
