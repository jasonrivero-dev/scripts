# Test on the laptop: mock robots

- 200 invented robots, made from the real bundles of the catalog, are stored, checked and removed. Real robots are not touched.
- Tick a step when it matches. If not, send its number and what you saw.
- One terminal. No AWS login needed. Your sudo password may be asked for.
- All ticked: say "confirmed".

## A. Make the robots

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| A1 | terminal | `cd ~/dev/scripts/catalog-server` | no output | [ ] |
| A2 | terminal, asks for sudo | `./cat-ctl.sh status` | `database: reachable, migrations applied`<br>`aws ...: novarc is not logged in`: fine, not needed for this guide | [ ] |
| A3 | terminal, 15 seconds | `./robot-mock.sh generate` | `generate: already generated (200 reports in .robot-mock)`<br>or `200 reports written to .robot-mock`, when the ids or the catalog have changed | [ ] |
| A4 | terminal, 15 seconds | `./robot-mock.sh generate` | `generate: already generated (200 reports in .robot-mock)` | [ ] |

## B. Store them

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| B1 | terminal, 15 seconds | `./robot-mock.sh load` | `load: created 200 robot(s), already loaded 0` | [ ] |
| B2 | terminal | `./robot-mock.sh load` | `load: created 0 robot(s), already loaded 200` | [ ] |
| B3 | terminal | `./robot-mock.sh show` | `robots` 200<br>`with 1 bundle` 50<br>`with 3 bundles` 50<br>`no bundle, with Novarc packages` 50<br>`no bundle, without Novarc packages` 50 | [ ] |

## C. Check them

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| C1 | terminal | `./robot-mock.sh verify; echo "exit $?"` | `verify: PASS 200 robot(s) match the manifest`<br>`exit 0` | [ ] |
| C2 | terminal: one bundle | `./catalog-report.sh --robot synthetic-mock:SWR-0017` | under `== Robot`: entries `54`<br>under `== Bundles installed`: one row, in_catalog `t`<br>under `== Components of the matched bundles`: every row installed `t` | [ ] |
| C3 | terminal: three bundles | `./catalog-report.sh --robot synthetic-mock:SWR-0051` | under `== Bundles installed`: three rows, in_catalog `t`: `novarc-bundle-3rd`, `novarc-bundle-infrastructure`, `novarc-bundle-novai-7` | [ ] |
| C4 | terminal: all robots | `./catalog-report.sh --robot synthetic-mock --limit 200` | last line `(200 rows)`<br>ids: only `SWR-` and `NovAI-`<br>`SWR-0001`: entries `2000`<br>column bundles: `1` up to `NovAI-0050`, `3` up to `NovAI-0100`, then `0` | [ ] |
| C5 | terminal: Windows robot | `./catalog-report.sh --robot synthetic-mock:SWR-0200` | under `== Robot`: entries `15`<br>under `== Bundles installed`: `(0 rows)`<br>under `== Other software`: `Windows 10 IoT Enterprise LTSC 2021` | [ ] |

## D. Remove them

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| D1 | terminal | `./robot-mock.sh remove` | `remove: removed 200 robot(s)` | [ ] |
| D2 | terminal | `./robot-mock.sh remove` | `remove: already removed` | [ ] |
| D3 | terminal | `./catalog-report.sh` | under `== 8. Robots per bucket`: no `synthetic-mock` | [ ] |
| D4 | terminal, under a minute | `bash tests/robot-mock.test.sh` | last line `passed 139, failed 0` | [ ] |
