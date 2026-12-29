# Test on EC2: two dev buckets

- Tick a step when it matches. If not, send its number and what you saw.
- One terminal, on the laptop, then one browser tab.
- All ticked: say "confirmed".

## A. Terminal

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| A1 | terminal | `cd ~/dev/scripts/catalog-server` | no output | [ ] |
| A2 | terminal | `./catalog-host.sh --env dev install; echo "exit $?"` | `sync config: 2 robot data bucket(s) added`<br>`exit 0` | [ ] |
| A3 | terminal | `./catalog-host.sh --env dev install; echo "exit $?"` | `sync config: already has the robot data buckets of dev`<br>`exit 0` | [ ] |
| A4 | terminal, takes minutes: runs a sync | `./catalog-host.sh --env dev status; echo "exit $?"` | `bucket swr-dev (novarc-data-us-west-2-dev) readable with profile novarc-artifacts`<br>`bucket cat-dev (novarc-data-us-west-2-cat-dev) readable with profile novai-dev`<br>`exit 0` | [ ] |

## B. Tab Robots

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| B1 | browser | `http://catalog-dev/`<br>open the tab Robots | orange banner `Endpoint: catalog-dev (https://localhost)` | [ ] |
| B2 | tab Robots, a filled report | `novarc-data-us-west-2-cat-dev:NovAI-22777`<br>press Look up | found; outcome `ok`; Bundles (0) | [ ] |
| B3 | tab Robots, a filled report | `novarc-data-us-west-2-dev:SWR-56103`<br>press Look up | found; outcome `ok`; Bundles (0) | [ ] |
| B4 | tab Robots, a broken report | `novarc-data-us-west-2-dev:SWR-1910`<br>press Look up | found; outcome `malformed` | [ ] |
| B5 | tab Robots, an empty report | `novarc-data-us-west-2-cat-dev:NovAI-20345`<br>press Look up | found; Bundles (0); Other packages (0) | [ ] |
