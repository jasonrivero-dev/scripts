# Prod AWS Specs Check Runbook

Confirms the real OpenSearch, Elastic Beanstalk app server, and RDS/Aurora specs for the
**prod** NovAI environment, via the AWS Console. Read-only, visual inspection — no CLI access
to prod exists in this tooling (`cloud-env.env` only has `DEV_`/`TEST_` entries), so this is
run by hand by an AWS admin.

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

## Scenario: Confirm prod's database specs

1. Go to **RDS** → **Databases**.
2. Select the prod instance or cluster.
3. Open the **Configuration** tab. Record:
   - Instance class (e.g. `db.t3.small`), or "Aurora Serverless" with its min/max ACU range
     if it's an Aurora Serverless cluster.
   - Engine and version.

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
| DB | `db.t3.small` Postgres 16.13 | `db.serverless` Aurora PG 16.13 | `novarc-novai-prod-aurora-cluster`, Aurora PostgreSQL, Aurora Serverless, 1 instance |

**Status: all three specs confirmed (2026-12-19).** Summary: prod is bigger than test on OpenSearch
(2x `m7g.xlarge.search` vs test's 1x `m7g.large.search`) and runs a dynamic 2-4 instance app-server
fleet (currently 2) instead of dev/test's static 1 — unlike NovApi's hardcoded `÷4` divisor, which
matches none of the three environments' real instance counts.
