# Test on the laptop: catalog

To read and follow it, open it as a web page: `../tools/md2html/md2page.py guides/TEST-LAPTOP-CATALOG.md --open`.

In this file: tick `[x]` when the result equals **Expected**; otherwise do what **If it differs** says and stop there. *Acts on* names the machine that the command changes or checks, not where you type it.

### Before you start

- Type every command on the laptop, in one terminal, in order. Two steps open a web page instead.
- Never log in to the server (no `ssh`, no `connect_server`): a command that acts on the server connects by itself.
- If a result differs from what you should see, do what the step says for that case and stop there.
- Nothing is committed before every step is done, except row 37 when you do not use Firefox.
- Keep your browsers open. You do not have to close any of them before row 11.
- The installer can only add its certificate to a browser that was opened at least once on this laptop.
- Close Chrome only when a row asks for it: rows 7, 38 and 44 when the removal stops with `close the browser`, row 36 when Chrome shows a certificate warning.
- Close it completely: Chrome menu (three dots), then **Exit**. Closing the window can leave Chrome running.
- Row 37 is only for people who use Firefox. If you do not, skip it.

### Prepare

| Step | Run | What it proves | Expected | If it differs |
|---|---|---|---|---|
| **1**<br>Owner &middot; [ ] | `cd ~/dev/scripts/catalog-server && git branch --show-current`<br>Acts on: Laptop | you are in the right place | `development` | another branch: stop and tell me |
| **2**<br>Owner &middot; [ ] | `sudo -v`<br>Acts on: Laptop | sudo works | no error | type your password |
| **3**<br>Owner &middot; [ ] | `grep -c '^\[profile' ~/.aws/config`<br>Acts on: Laptop | the AWS profiles exist | `6` or more | run `../novhub-local-stack/aws-profiles-setup.sh` |
| **4**<br>Owner &middot; [ ] | `./install-prerequisites.sh`<br>Acts on: Laptop | the build tools are there | every tool `already ok` or `created`; exit `0` | send the output |
| **5**<br>Owner &middot; [ ] | `./api-keys.sh`<br>Acts on: Laptop | the key pair that signs API tokens exists | `already present` or `key pair: created` | send the output |

### Build and package

| Step | Run | What it proves | Expected | If it differs |
|---|---|---|---|---|
| **6**<br>Owner &middot; [ ] | `./cat-ctl.sh build --deb`<br>Acts on: Laptop | both packages build and hold exactly the expected files | two `package:` paths; `package content: files and modes match (20 files)`; `package content: no denied file name or text` | send the output |

### Install

| Step | Run | What it proves | Expected | If it differs |
|---|---|---|---|---|
| **7**<br>Owner &middot; [ ] | `./cat-ctl.sh purge`<br>Acts on: Laptop | an older install is gone, so the new build is the one installed. The database stays; hand edits of `catalog-sync.toml` and the log files are lost | per package `removed` or `already removed`; exit `0` | `cannot remove the trust in ...; close the browser`: close the browser completely (see "Before you start"), then this step again. Other: send the output |
| **8**<br>Owner &middot; [ ] | `./cat-ctl.sh install`<br>Acts on: Laptop | both packages are installed as built | one line for `novarc-catalog-sync` and one for `novarc-catalog-server`: `package: installed ... (created)`, or `package: already installed (...)` when the installed one equals the built one | send the output |
| **9**<br>Owner &middot; [ ] | `./cat-ctl.sh aws`<br>Acts on: Laptop | the service user can read AWS, and the sync settings get their profiles | `sync config: 9 aws_profile line(s) added`; every profile logged in; a browser page asks for the code of each new login | send the output |
| **10**<br>Owner &middot; [ ] | `./cat-ctl.sh config`<br>Acts on: Laptop | the sync knows its buckets and profiles; nothing left to add after the step before | `already has the robot_data tables`, `already has the release_notes tables` and `already has the aws_profile lines`; exit `0` | send the output |
| **11**<br>Owner &middot; [ ] | `./local-install.sh`<br>Acts on: Laptop | the packaged installer sets up database, roles, files, services and `https://localhost`, which this laptop and its browsers then trust | `already:` for what this laptop has, `created:` for the rest, `replaced:` once for a file of an older setup; when a system package was missing, `created: packages: ...`, and before it apt signature messages and `warning: apt-get update failed for a package source; ...` are not a failure; near the end `created: novarc-catalog-https.service enabled and started`, the certificate file and one `created: trust in ...` per browser store; last line `already: https check: https://localhost answers 401 without a token`; exit `0` | `aws profile ...: no credentials`: the AWS login ended; steps 9 and 10, then this step again. exit `11`: no AWS login for `novarc`, run `./cat-ctl.sh aws` and `./cat-ctl.sh config`, then this step again. Exit `3`: the message names what is missing. Port 443 `is already used by ...`: another program holds the HTTPS port; send the output. `already: browser trust: no browser found; after the first start of a browser, run the install again`: open Chrome once, then this step again. `warning: ... did not accept the certificate`: go on, that browser will show a certificate warning; send the output. `created: novarc-catalog-server.service enabled`: the package did not set the server to start at boot; send the output. Other: send the output |
| **12**<br>Owner &middot; [ ] | `./local-install.sh`<br>Acts on: Laptop | a second run changes nothing | only `already:` lines, the last one `already: https check: https://localhost answers 401 without a token`; exit `0` | `aws profile ...: no credentials`: the AWS login ended; steps 9 and 10, then this step again. `warning: ... did not accept the certificate` for the same browser as in row 11: go on. Other: send the output |
| **13**<br>Owner &middot; [ ] | `./local-install.sh --check`<br>Acts on: Laptop | the check that changes nothing agrees | only `already:` lines, the last one `already: https://localhost answers 401`; exit `0` | `already: browser trust: no browser found; after the first start of a browser, run the install again`: open Chrome once, then row 11 again. `missing: trust in ...` for the browser that did not accept the certificate in row 11: go on; exit `1` is right then. Another `missing:` line: it names what is not there; send the output |

### Status, stop, start, restart, logs

| Step | Run | What it proves | Expected | If it differs |
|---|---|---|---|---|
| **14**<br>Owner &middot; [ ] | `./cat-ctl.sh status all`<br>Acts on: Laptop | server, sync timer and HTTPS front run | three units `active, enabled`; `port 127.0.0.1:8480: answers 401 without a token`; `https://localhost: answers 401 without a token`; `next run:` with a date, or `n/a` while a sync run is in progress; exit `0` | send the output |
| **15**<br>Owner &middot; [ ] | `./cat-ctl.sh stop all`<br>Acts on: Laptop | stop works | `stopped: novarc-catalog-server.service`, `stopped: novarc-catalog-sync.timer` and `stopped: novarc-catalog-https.service`, plus `stopped: novarc-catalog-sync.service` when a sync run was in progress; exit `0` | send the output |
| **16**<br>Owner &middot; [ ] | `./cat-ctl.sh stop all`<br>Acts on: Laptop | a second stop changes nothing | `already: ... inactive` three times; exit `0` | send the output |
| **17**<br>Owner &middot; [ ] | `./cat-ctl.sh start all`<br>Acts on: Laptop | start works; a sync run also begins within about 5 minutes | `started: ...` three times; exit `0` | send the output |
| **18**<br>Owner &middot; [ ] | `./cat-ctl.sh restart server`<br>Acts on: Laptop | the server restarts alone | `restarted: novarc-catalog-server.service` and no other unit; exit `0` | send the output |
| **19**<br>Owner &middot; [ ] | `./cat-ctl.sh logs server --lines 5`<br>Acts on: Laptop | the log is readable | `== novarc-catalog-server.service ==` and up to 5 lines; exit `0` | send the output |
| **20**<br>Owner &middot; [ ] | `./cat-ctl.sh logs all --follow`<br>Acts on: Laptop | the log can be followed | a heading and the last 100 lines for each of the three units, then new lines when they are written (none is not a failure); Ctrl-C ends it | send the output |

### HTTPS on the laptop

| Step | Run | What it proves | Expected | If it differs |
|---|---|---|---|---|
| **21**<br>Owner &middot; [ ] | `./cat-ctl.sh status https`<br>Acts on: Laptop | the HTTPS front can be checked alone | `novarc-catalog-https.service: active, enabled` and `https://localhost: answers 401 without a token`; exit `0` | send the output |
| **22**<br>Owner &middot; [ ] | `./cat-ctl.sh stop https`<br>Acts on: Laptop | the front stops alone | `stopped: novarc-catalog-https.service` and no other unit; exit `0` | send the output |
| **23**<br>Owner &middot; [ ] | `./cat-ctl.sh start https`<br>Acts on: Laptop | the front starts alone | `started: novarc-catalog-https.service` and no other unit; exit `0` | `the HTTPS front is not set up`: row 11, then this step again. Other: send the output |
| **24**<br>Owner &middot; [ ] | `./cat-ctl.sh stop server`<br>Acts on: Laptop | prepares the next row: the server is down, the front is not | `stopped: novarc-catalog-server.service` and no other unit; exit `0` | send the output |
| **25**<br>Owner &middot; [ ] | `./cat-ctl.sh status https`<br>Acts on: Laptop | the front keeps running without the server | `novarc-catalog-https.service: active, enabled` and `https://localhost: does not answer 401 (got 502)`; exit `0` | send the output |
| **26**<br>Owner &middot; [ ] | `./cat-ctl.sh start server`<br>Acts on: Laptop | the server is back | `started: novarc-catalog-server.service` and no other unit; exit `0` | send the output |
| **27**<br>Owner &middot; [ ] | `./cat-ctl.sh status https`<br>Acts on: Laptop | the front finds the server again without a restart | `novarc-catalog-https.service: active, enabled` and `https://localhost: answers 401 without a token`; exit `0` | `got 502`: wait 10 seconds, then this step again. Other: send the output |

### Tests

| Step | Run | What it proves | Expected | If it differs |
|---|---|---|---|---|
| **28**<br>Owner &middot; [ ] | `./local-test-db.sh`<br>Acts on: Laptop | the test database exists | `database catalog_test: created` or `already exists`; exit `0` | send the output |
| **29**<br>Owner &middot; [ ] | `./cat-ctl.sh access`<br>Acts on: Laptop | file permissions are right | no failure line; `new login needed` is only a note | send the output |
| **30**<br>Owner &middot; [ ] | `./cat-ctl.sh migrate`<br>Acts on: Laptop | the database is at the current version | `migrations: already applied` | send the output |
| **31**<br>Owner &middot; [ ] | `./cat-ctl.sh test`<br>Acts on: Laptop | code style, unit tests, database tests (installer arguments, exit codes, order, rights, file list) and known vulnerabilities; about 2 minutes | every row `PASS`, 0 failed; at least 402 unit and 117 integration tests passed; the `integration` row says `read-only role catalog_api on` | send the output |
| **32**<br>Owner &middot; [ ] | `./cat-ctl.sh status`<br>Acts on: Laptop | the sync side is healthy | database reachable, migrations applied, every profile logged in | send the output |
| **33**<br>Owner &middot; [ ] | `./api-e2e.sh`<br>Acts on: Laptop | the API answers real requests | last line `api: passed` | send the output |
| **34**<br>Owner &middot; [ ] | `./api-client.sh list --url https://localhost`<br>Acts on: Laptop | a request with a token is answered over HTTPS, with the certificate checked | `HTTP 200 GET /bundle-versions` and the reply; exit `0` | `HTTP 401` or `no token`: `./api-token.sh`, then this step again. Other: send the output |
| **35**<br>Owner &middot; [ ] | `./api-client.sh list --url https://localhost --no-token`<br>Acts on: Laptop | a request without a token is refused over HTTPS | `HTTP 401 GET /bundle-versions`; exit `1` is right here | send the output |
| **36**<br>Owner &middot; [ ] | open `https://localhost` in Chrome<br>Acts on: Laptop | Chrome trusts the certificate | no certificate warning, and a short error text because no token is sent. That is a pass: there is no page to see | row 11 said that this browser `did not accept the certificate`: the certificate warning is expected, send a screenshot and go on. Another certificate warning: close the browser completely, open it, then this step again. Still a warning: send a screenshot and the output of `./local-install.sh` |
| **37**<br>Owner &middot; [ ] | open `https://localhost` in Firefox<br>Acts on: Laptop | only if you use Firefox: it trusts the certificate | no certificate warning, and a short error text because no token is sent. That is a pass: there is no page to see | row 11 said that this browser `did not accept the certificate`: the certificate warning is expected, send a screenshot and go on. Another certificate warning: close the browser completely, open it, then this step again. Still a warning: send a screenshot and the output of `./local-install.sh` |

### Uninstall and install again

| Step | Run | What it proves | Expected | If it differs |
|---|---|---|---|---|
| **38**<br>Owner &middot; [ ] | `./cat-ctl.sh purge`<br>Acts on: Laptop | the software, the HTTPS front and the trust in its certificate are removed, the data stays | `package novarc-catalog-server: removed`, `package novarc-catalog-sync: removed`; exit `0` | `cannot remove the trust in ...; close the browser`: close the browser completely (see "Before you start"), then this step again. Other: send the output |
| **39**<br>Owner &middot; [ ] | `./cat-ctl.sh status https`<br>Acts on: Laptop | the HTTPS front is really gone | `https: not installed, nothing answers at https://localhost`; exit `1` is right here | send the output |
| **40**<br>Owner &middot; [ ] | `./cat-ctl.sh purge`<br>Acts on: Laptop | a second uninstall changes nothing | `already removed` twice; exit `0` | send the output |
| **41**<br>Owner &middot; [ ] | `./cat-ctl.sh install`<br>Acts on: Laptop | it installs again | `package: installed novarc-catalog-sync ... (created)` and the same for `novarc-catalog-server` | send the output |
| **42**<br>Owner &middot; [ ] | `./cat-ctl.sh config`<br>Acts on: Laptop | the settings removed with the package are back | `already has the robot_data tables`; `sync config: 9 aws_profile line(s) added`; exit `0` | send the output |
| **43**<br>Owner &middot; [ ] | `./local-install.sh`<br>Acts on: Laptop | the data survived the uninstall | `already:` for the database, both roles and the migrations, `created:` for the started server and timer, the HTTPS front and a new certificate; `already: packages: caddy libnss3-tools`; last line `already: https check: https://localhost answers 401 without a token`; exit `0` | `aws profile ...: no credentials`: the AWS login ended; steps 9 and 10, then this step again. exit `11`: no AWS login for `novarc`, run `./cat-ctl.sh aws` and `./cat-ctl.sh config`, then this step again. Exit `3`: the message names what is missing. Port 443 `is already used by ...`: another program holds the HTTPS port; send the output. `already: browser trust: no browser found; after the first start of a browser, run the install again`: open Chrome once, then this step again. `warning: ... did not accept the certificate`: go on, that browser will show a certificate warning; send the output. `created: novarc-catalog-server.service enabled`: the package did not set the server to start at boot; send the output. Other: send the output |
| **44**<br>Owner &middot; [ ] | `./cat-ctl.sh purge --database`<br>Acts on: Laptop | software, HTTPS front and data are removed. The local catalog data is lost; the next sync reads it again from S3 | `database catalog_test: removed`, `database: removed`, both packages `removed`; exit `0` | `cannot remove the trust in ...; close the browser`: close the browser completely (see "Before you start"), then this step again. `PostgreSQL does not answer`: `sudo systemctl start postgresql`, then this step again. `cannot drop`: close every program connected to the database, then this step again. Other: send the output |
| **45**<br>Owner &middot; [ ] | `./cat-ctl.sh purge --database`<br>Acts on: Laptop | nothing is left | `database: already removed` and both packages `already removed`; exit `0` | send the output |
| **46**<br>Owner &middot; [ ] | `./cat-ctl.sh install`<br>Acts on: Laptop | install from zero, packages | `package: installed novarc-catalog-sync ... (created)` and the same for `novarc-catalog-server` | send the output |
| **47**<br>Owner &middot; [ ] | `./cat-ctl.sh config`<br>Acts on: Laptop | install from zero, settings | `already has the robot_data tables`; `sync config: 9 aws_profile line(s) added`; exit `0` | send the output |
| **48**<br>Owner &middot; [ ] | `./local-install.sh`<br>Acts on: Laptop | install from zero, database and services | `created:` for the database, both roles, the migrations and the secret files, the HTTPS front and a new certificate; `already: packages: caddy libnss3-tools`; last line `already: https check: https://localhost answers 401 without a token`; exit `0` | `aws profile ...: no credentials`: the AWS login ended; steps 9 and 10, then this step again. exit `11`: no AWS login for `novarc`, run `./cat-ctl.sh aws` and `./cat-ctl.sh config`, then this step again. Exit `3`: the message names what is missing. Port 443 `is already used by ...`: another program holds the HTTPS port; send the output. `already: browser trust: no browser found; after the first start of a browser, run the install again`: open Chrome once, then this step again. `warning: ... did not accept the certificate`: go on, that browser will show a certificate warning; send the output. `created: novarc-catalog-server.service enabled`: the package did not set the server to start at boot; send the output. Other: send the output |
| **49**<br>Owner &middot; [ ] | `./local-test-db.sh`<br>Acts on: Laptop | the laptop is ready for work again | `database catalog_test: created`; exit `0` | send the output |
| **50**<br>Owner &middot; [ ] | `./cat-ctl.sh status all`<br>Acts on: Laptop | closing check of the laptop | three units `active, enabled`; `https://localhost: answers 401 without a token`; `next run:` with a date, or `n/a` while a sync run is in progress; exit `0` | send the output |

### Reach the host

| Step | Run | What it proves | Expected | If it differs |
|---|---|---|---|---|
| **51**<br>Owner &middot; [ ] | `source ~/dev/scripts/bashrc/.functions`<br>Acts on: Laptop | the host functions are loaded in this terminal | no output | `No such file`: the scripts are not at `~/dev/scripts` |
| **52**<br>Owner &middot; [ ] | `exec_server catalog-dev 'echo reached'`<br>Acts on: Host, from the laptop | the laptop reaches the host | `reached`, no question asked | do section 3 of [TEST-EC2-CATALOG.md](TEST-EC2-CATALOG.md), then this step again |
| **53**<br>Owner &middot; [ ] | `grep -c '^PROFILE=dev.*arn:' catalog-host.conf`<br>Acts on: Laptop | the AWS roles are filled in | `8`, or `9` with the release notes | do [CATALOG-HOST-ROLES.md](../docs/CATALOG-HOST-ROLES.md) once, then this step again |
| **54**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev check`<br>Acts on: Host, from the laptop | what the host has and lacks; changes nothing | one `ok` or `missing` line per item. `missing profile file` and `missing installer` are right here: row 59 creates both | `missing prerequisite aws`: go on, row 55 installs it. `cannot reach`: repeat row 52. Another `missing`: send the output |
| **55**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev aws-cli`<br>Acts on: Host, from the laptop | the AWS command line is on the host | `already installed` or `installed ... (created)`; exit `0` | send the output |
| **56**<br>Owner &middot; [ ] | `exec_server catalog-dev 'aws sts get-caller-identity --query Arn --output text'`<br>Acts on: Host, from the laptop | the host has its own role | a line with `assumed-role/catalog-dev-host/` | `Unable to locate credentials`: last step of [CATALOG-HOST-ROLES.md](../docs/CATALOG-HOST-ROLES.md) |

### Install on the host

| Step | Run | What it proves | Expected | If it differs |
|---|---|---|---|---|
| **57**<br>Owner &middot; [ ] | `./cat-ctl.sh build --deb`<br>Acts on: Laptop | the host gets the current build | two `package:` paths; `package content: files and modes match (20 files)`; `package content: no denied file name or text` | send the output |
| **58**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev purge`<br>Acts on: Host, from the laptop | an older install is gone, so the new build is the one installed; the data stays | per package `removed` or `already removed`; exit `0` | send the output |
| **59**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev install`<br>Acts on: Host, from the laptop | packages, AWS profiles, sync settings and the installer, in one command | both packages `installed ... (created)`; `sync config: 2 robot data bucket(s) added`; `sync config: 1 release notes table(s) added`; `sync config: 9 aws_profile line(s) added`; last line `already: final check: 127.0.0.1:8480 answers 401, the server runs as novarc-catalog-server and the sync as novarc`; exit `0` | `warning: aws profile ...: no credentials`, or exit `11` when no role works: run `./catalog-host.sh --env dev config`, it names each role that fails. `apt-get install failed` or `PostgreSQL candidate`: the host is updating itself, wait two minutes, then this step again. Exit `3`: the message names what is missing. `created: novarc-catalog-server.service enabled`: the package did not set the server to start at boot; send the output. Other: send the output |
| **60**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev install`<br>Acts on: Host, from the laptop | a second run changes nothing | only `already` lines; exit `0` | send the output |
| **61**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev config`<br>Acts on: Host, from the laptop | every AWS role works | one line `ok profile ... gives credentials` per role, as many as the number of step 53; exit `0` | `fail profile`: the end of the line gives AWS's reason; send the output |

### Status, stop, start, restart, logs on the host

| Step | Run | What it proves | Expected | If it differs |
|---|---|---|---|---|
| **62**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev status`<br>Acts on: Host, from the laptop | server, timer, version, every bucket and one complete sync run, which it starts itself and waits for, up to 15 minutes | server and timer `active, enabled`; `next run:` with a date, or `n/a` while a sync run is in progress; no `fail` line; exit `0` | `fail sync run exited`: the lines under it are the log with the reason; send the output. After a fix in the program: repeat rows 57 to 62 |
| **63**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev stop all`<br>Acts on: Host, from the laptop | stop works | `stopped: novarc-catalog-server.service` and `stopped: novarc-catalog-sync.timer`, plus `stopped: novarc-catalog-sync.service` when a sync run was in progress; exit `0` | send the output |
| **64**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev stop all`<br>Acts on: Host, from the laptop | a second stop changes nothing | `already: ... inactive` twice; exit `0` | send the output |
| **65**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev start all`<br>Acts on: Host, from the laptop | start works; a sync run also begins within about 5 minutes | `started: ...` twice; exit `0` | send the output |
| **66**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev restart server`<br>Acts on: Host, from the laptop | the server restarts alone | `restarted: novarc-catalog-server.service` and no other unit; exit `0` | send the output |
| **67**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev logs server --lines 5`<br>Acts on: Host, from the laptop | the log is readable | `== novarc-catalog-server.service ==` and up to 5 lines; exit `0` | send the output |
| **68**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev logs all --follow`<br>Acts on: Host, from the laptop | the log can be followed | a heading and the last 100 lines per unit, then new lines when they are written (none is not a failure); Ctrl-C ends it | send the output |

### Test on the host

| Step | Run | What it proves | Expected | If it differs |
|---|---|---|---|---|
| **69**<br>Owner &middot; [ ] | `./api-token.sh`<br>Acts on: Laptop | a valid test token exists | `already valid` or `created`; exit `0` | send the output |
| **70**<br>Owner &middot; [ ] | `./installer-e2e.sh --env dev`<br>Acts on: Host, from the laptop | the installer in ten cases: first and second install, refused input, new passwords, key change, control, logs, removal. It deletes the catalog data of the host | one `pass:` line per check; last line `passed N`; exit `0` | `fail:` names the case; send the output |

### Install again and uninstall on the host

| Step | Run | What it proves | Expected | If it differs |
|---|---|---|---|---|
| **71**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev install`<br>Acts on: Host, from the laptop | install from zero after a full removal | both packages `installed ... (created)`; `created:` for the database, both roles and the migrations; last line `already: final check: 127.0.0.1:8480 answers 401, the server runs as novarc-catalog-server and the sync as novarc`; exit `0` | `created: novarc-catalog-server.service enabled`: the package did not set the server to start at boot; send the output. Other: send the output |
| **72**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev purge`<br>Acts on: Host, from the laptop | the software is removed, the data stays | both packages `removed`; exit `0` | send the output |
| **73**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev purge`<br>Acts on: Host, from the laptop | a second uninstall changes nothing | `already removed` twice; exit `0` | send the output |
| **74**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev install`<br>Acts on: Host, from the laptop | the data survived the uninstall | `already:` for the database, both roles and the migrations; last line `already: final check: 127.0.0.1:8480 answers 401, the server runs as novarc-catalog-server and the sync as novarc`; exit `0` | `created: novarc-catalog-server.service enabled`: the package did not set the server to start at boot; send the output. Other: send the output |
| **75**<br>Owner &middot; [ ] | `./catalog-host.sh --env dev status`<br>Acts on: Host, from the laptop | closing check of the host | server and timer `active, enabled`; `next run:` with a date, or `n/a` while a sync run is in progress; no `fail` line; exit `0` | send the output |
