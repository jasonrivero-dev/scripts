# `install-prerequisites.sh`: install and verify the tools

Installs and verifies the tools listed in `prerequisites.conf` (the list mirrors `docs/PREREQUISITES.md` of the
catalog-server repository). To change the list, edit `prerequisites.conf`; no code changes.

Run from `~/dev/scripts/catalog-server`:

```bash
./install-prerequisites.sh --check
./install-prerequisites.sh
./install-prerequisites.sh
```

1. `--check` changes nothing. **Expected:** one line per requirement (`already ok` or `missing`) and a table; exit 1 if anything is missing.
2. The second command installs what is missing. **Expected:** `created (have X)` for each tool it installed and `already ok` for the rest; the table has no `FAILED`. sqlx-cli is compiled and takes several minutes.
3. The third command repeats it. **Expected:** `already ok` on every line and nothing created.

| Result | Meaning | What to do |
| --- | --- | --- |
| `FAILED` with `older than 14.0 on this machine` | the apt repository of this machine offers an older PostgreSQL | owner decision: another apt repository, or another machine image |
| `FAILED` with `sudo is needed and not installed` | an apt step needs root | run as root or install sudo |
| `FAILED` for `rustc` | rustup could not install the toolchain, or Rust from the system packages is on `PATH` first | read the line above the `FAILED` line; remove the system Rust and run again |

Tests: `bash tests/install-prerequisites.test.sh` (fake system tools on a private `PATH`; installs nothing).
**Expected:** `N passed, 0 failed`.
