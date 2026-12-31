Adds `POST /robots/search`, which finds the robots that run a given bundle or bundle version. `catalog-server` gets its own Debian package with a systemd unit. A component that a robot reports under its old name keeps that name when a bundle lists exactly that name and version.

Known: `cargo lint` fails on this part alone, on one assertion in `crates/catalog-server/__tests__/routes_search.rs` (line 128). All tests pass, and part 7 passes the lint.
