# Test on the laptop: stacked pull requests

Splits pull request 1 of `catalog-server` into ten draft pull requests. Nothing is merged or deleted.

## A. Split

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| A1 | terminal | `~/dev/scripts/tools/githubcli/stacked-prs.sh create`<br>answer: `yes` | `check: all 10 parts are in place` | [ ] |
| A2 | browser | `https://github.com/Novarc-Software/catalog-server/pulls` | ten drafts, `(1/10)` to `(10/10)` | [ ] |

## B. Later, after each review, from part 1 to part 10

| # | Where | Action | Expected | Status |
|---|-------|--------|----------|--------|
| B1 | browser, pull request of the part | button: **Ready for review**<br>button: **Create a merge commit**, never squash or rebase | `Merged` | [ ] |
| B2 | terminal | `~/dev/scripts/tools/githubcli/stacked-prs.sh next` | `is ready for its review and merge`<br>after part 10: `all 10 parts are merged` | [ ] |
