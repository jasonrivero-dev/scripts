# Prod AWS Specs Check Runbook

Confirms the real OpenSearch, Elastic Beanstalk app server, and RDS/Aurora specs for the
**prod** NovAI environment, via the AWS Console. Read-only, visual inspection — run by hand by
an AWS admin. For running NovApi/NovApp locally against prod's real data instead (a tunneled
connection, not the Console), see
**[prod_tunnel_access_runbook.md](./prod_tunnel_access_runbook.md)**.

Context: HUB-123's NovApi search-concurrency investigation found dev and test each run with
assumptions (dev-only calibration, a hardcoded 4-instance divisor) that didn't match either
environment's real deployment (1 instance each). Before assuming prod matches test's specs,
confirm it directly — see `docs/dev_cloud_synthetic_data_ingest_runbook.md` for the dev/test
side of this investigation.

---

> **Region:** dev's and test's OpenSearch/EB resources live in **US West (Oregon)**
> (`us-west-2`), not the console's default region — visible in their own resource names
> (`novapp-env-us-west-2-novai-test`, `novapp-env-cat-dev-us-west-2`). Switch the region
> selector (top right) to **US West (Oregon)** before looking for prod's resources in each
> scenario below, or the console will show "No domains" / empty lists.

## Scenario: Confirm prod's OpenSearch domain specs

1. Sign in to the AWS Console with the prod account/role.
2. Set the region selector (top right) to **US West (Oregon)**.
3. Go to **Amazon OpenSearch Service** → **Domains**.
4. Select the prod NovAI domain.
5. Open the **Cluster configuration** tab (or the domain's main overview, depending on console
   version). Record:
   - Instance type (e.g. `m7g.large.search`)
   - Number of data nodes
   - Engine version (e.g. `OpenSearch_2.19` vs `OpenSearch_3.5`)
   - Storage size and type, IOPS

## Scenario: Confirm prod's app server (Elastic Beanstalk) specs

1. Go to **Elastic Beanstalk**. It opens on a "Get started"/welcome landing page by default —
   click **Environments** in the left sidebar (not "Deploy application"), not the welcome page.
2. Select the prod environment from the list.
3. Open **Configuration** → the **Instances** card shows the configured instance type.
4. Open the **Instances** tab (environment health page) to see how many instances are
   actually running right now (or check the environment's underlying Auto Scaling Group
   under **EC2 → Auto Scaling Groups** for the desired/running count).

## Scenario: Get the exact Auto Scaling group name (for NovApi's runtime instance-count lookup)

The app server's **Configuration** tab (previous scenario) shows the ASG's min/max instance
count, but not its exact resource name. NovApi needs the literal name to call
`autoscaling:DescribeAutoScalingGroups` at runtime.

1. Go to **EC2** → **Auto Scaling** → **Auto Scaling Groups** in the left sidebar.
2. In the filter box, search for a fragment of the environment name (e.g. `novai-prod`) — EB's
   generated ASG names don't contain the environment name directly, so if nothing matches,
   clear the filter and instead cross-reference by instance ID: open the two instance IDs you
   already recorded from the EB environment's **Instances** tab (e.g. `i-09fb7c1e...`,
   `i-0e0b905e...`) and check each one's **Auto Scaling Group** field under its details pane —
   both instances belong to the same group.
3. Click into that group. Record the exact name shown at the top (format is usually
   `awseb-e-<id>-stack-AWSEBAutoScalingGroup-<suffix>`, matching dev's and test's pattern below).

## Scenario: Confirm prod's database specs

1. Go to **RDS** → **Databases**.
2. Select the prod instance or cluster.
3. Open the **Configuration** tab. Record:
   - Instance class (e.g. `db.t3.small`), or "Aurora Serverless" with its min/max ACU range
     if it's an Aurora Serverless cluster.
   - Engine and version.

## Scenario: Check prod's OpenSearch Cluster Insights (shard count, replicas)

Added 2026-12-20, after HUB-123 found test's `novcloud-domain` had breached AWS's own
shard-per-JVM-heap ratio (123 shards vs a 100-shard ceiling on its single node at the time —
see `dev_test_opensearch_capacity_diagnosis_runbook.md`). Confirms whether prod has the same
problem or whether it's test-specific.

1. Go to **Amazon OpenSearch Service** → **Domains** → the prod domain.
2. On the domain overview page (**General information** panel), read **Cluster insights** —
   it shows a count (e.g. "0 Active insights" or "N Active insights").
3. If N > 0, click through to the **Cluster health** tab → **Insights** table. Record each
   insight's name, type, severity, and status (ACTIVE/RESOLVED), the same fields captured for
   test in the capacity-diagnosis doc.
4. If a **Shard Count** insight is present, open it and record its Affected Resources table
   (node id, actual shards, allowed shards) — same format as test's.
5. Record the result (chat, or append to this doc, or to the capacity-diagnosis doc if it's
   the same investigation): prod has/doesn't have this problem, and if it does, its numbers.

**Result (2026-12-21, Console screenshot, `novcloud-domain`):** `0 Active insights` (Last 30
days). Prod does **not** have test's shard-count problem — status Green, 2 nodes, Cluster
writes / Master instance connection / Snapshot failure all green. See
`hub106-perf-results/PROD-LARGE-ROBOT-DIAGNOSIS.md` for why this rules out the shard-overallocation
mechanism as the cause of prod's own (different) large-robot slowness.

## Scenario: Query prod run counts per robot (OpenSearch Dev Tools)

For HUB-174 PRD-11: top 10 robots by run count, total distinct robot count, and the date span
of the largest robot's runs — in one query. Prod's OpenSearch domain is VPC-only access; this
tooling has no bastion/tunnel path built for prod, so this is run by hand from a browser that
already has network access to it.

1. **Domains** (left sidebar, under Managed clusters) → click the domain itself
   (`novcloud-domain`) — not "OpenSearch UI (Dashboards)" in the left sidebar, which is a
   different, newer feature (OpenSearch "applications") and won't have this data.
2. On that domain's own page, under **General information**, open the **OpenSearch
   Dashboards URL** link (the `.../_dashboards` one). If it doesn't load, you likely need
   VPN/bastion access into prod's VPC first — flag that back rather than treating it as a
   dead end.
3. That opens the classic per-domain Dashboards UI. Its own left-hand menu (near the bottom,
   under Management) has **Dev Tools** — open it (or search "Dev Tools" in its top search bar).
4. Paste and run this query. Replace `<WELD_RUN_INDEX>` with your actual weld-run index name
   (it's in your own `OPENSEARCH.secrets` file for this environment — not reproduced here,
   since that file is treated as credential-bearing; confirmed for prod in this investigation
   to be `weld-data-stream`):

   ```json
   POST /<WELD_RUN_INDEX>/_search
   {
     "size": 0,
     "query": { "exists": { "field": "weld_summary" } },
     "aggs": {
       "distinct_robots": { "cardinality": { "field": "robot.robot_id.keyword" } },
       "top_robots": {
         "terms": { "field": "robot.robot_id.keyword", "size": 10, "order": { "_count": "desc" } },
         "aggs": {
           "earliest_run": { "min": { "field": "@timestamp" } },
           "latest_run": { "max": { "field": "@timestamp" } }
         }
       }
     }
   }
   ```

   - `exists: weld_summary` matches exactly one document per run (not its per-point documents),
     so bucket `doc_count` is a true run count — same filter `cloud-ingest.py`'s own
     `current_total()` uses.
   - `robot.robot_id` is mapped `text`; aggregations need its `.keyword` sub-field (confirmed via
     this index's own `_mapping`), not the plain field.
   - The per-run summary doc only carries `@timestamp` (confirmed in
     `opensearch-ingester/internal/parser/hermit.go`) — it has no field literally named
     `timestamp`; that name only exists in this repo's own synthetic generator, not in real
     production data.
   - `distinct_robots.value` is the total robot count.
   - Each `top_robots` bucket is one robot: `key` = robot ID, `doc_count` = its run count,
     `earliest_run`/`latest_run` = its date span (epoch millis — Dashboards renders them
     readable in the response if you add `"format": "yyyy-MM-dd"` to each `min`/`max`, or just
     paste the raw millis into any date converter).
5. Record the results (chat, or append to this doc) — top 10 robots, total robot count, and
   the largest robot's date span.

## Scenario: Record the result

Report back (chat, or append to this doc) the three specs above, so they can be compared
against dev's and test's already-confirmed specs:

| | Dev | Test | Prod |
|---|---|---|---|
| OpenSearch domain name | — | — | `novcloud-domain` |
| OpenSearch instance type | `t3.medium.search` | `m7g.large.search` | `m7g.xlarge.search` |
| OpenSearch nodes | 1 | 1 | 2 (2-AZ, no standby) |
| OpenSearch engine version | `OpenSearch_2.19` | `OpenSearch_3.5` | `OpenSearch_2.19` |
| OpenSearch storage | 100GB gp3, 3000 IOPS | 200GB gp3, 3000 IOPS | 500GB gp3, 3000 IOPS, 250 MiB/s |
| App server EB environment | — | — | `novapp-env-us-west-2-novai-prod` |
| App server instance type | `t3.medium` | `t3.xlarge` | `t3.xlarge` |
| App server instance count | 1 (fixed) | 1 (fixed) | 2 currently running (ASG min 2 / max 4, CPU target-tracking 30-70%; count varies with load, unlike dev/test's static 1) |
| App server Auto Scaling group name | `awseb-e-gcsm657qmi-stack-AWSEBAutoScalingGroup-7kBqXaNyQgaz` | `awseb-e-gmkpuga7j3-stack-AWSEBAutoScalingGroup-kuPZ947cH4j8` | `awseb-e-jn3iyphpsv-stack-AWSEBAutoScalingGroup-Erx3KgpAEYD0` |
| DB | `db.t3.small` Postgres 16.13 | `db.serverless` Aurora PG 16.13 | `novarc-novai-prod-aurora-cluster`, Aurora PostgreSQL, Aurora Serverless, 1 instance |

**Status: all three specs confirmed (2026-12-19).** Summary: prod is bigger than test on OpenSearch
(2x `m7g.xlarge.search` vs test's 1x `m7g.large.search`) and runs a dynamic 2-4 instance app-server
fleet (currently 2) instead of dev/test's static 1 — unlike NovApi's hardcoded `÷4` divisor, which
matches none of the three environments' real instance counts.

### Prod run counts per robot (HUB-174 PRD-11, confirmed 2026-12-19)

Query above, run against index `weld-data-stream`. **36 distinct robots** total; top 10 by run count:

| Robot ID | Run count | Earliest run | Latest run |
|---|---|---|---|
| 2516 | 128,152 | 2025-11-03 | 2026-10-09 |
| 2515 | 123,957 | 2025-07-09 | 2026-12-19 (still active) |
| 2526 | 70,664 | 2025-11-05 | 2026-12-04 |
| 2527 | 67,836 | 2025-11-05 | 2026-12-02 |
| 2529 | 36,889 | 2025-11-12 | 2026-12-11 |
| 2524 | 33,777 | 2025-11-18 | 2026-12-10 |
| 2525 | 30,676 | 2025-11-18 | 2026-12-10 |
| 2528 | 21,955 | 2025-11-13 | 2026-09-27 |
| 2510 | 1,292 | 2025-10-31 | 2026-12-17 |
| 2512 | 960 | 2025-11-03 | 2026-06-03 |
| (remaining 26 robots) | 2,965 combined | — | — |

Run counts are very lopsided: the top 2 robots alone account for ~252,000 runs — one to two
orders of magnitude above both the 20,000-run test plan and the 2,260-run dev-calibration
number, over roughly a year of continuous use. Robot 2515 has been active continuously for
~17 months, right up through today.
