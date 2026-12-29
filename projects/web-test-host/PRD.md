# PRD: Web test app on the dev host

**Status:** Approved
**Author:** SCRIPT HUB-111
**Date:** 2026-12-28
**Tickets:** HUB-130
**Track:** Standard
**Related TRD:** [TRD.md](TRD.md)

---

## Problem Statement

The web test app runs only on the owner's laptop, from the repository, against the catalog on the same laptop. The catalog on the dev host `catalog-dev` holds its own data and is reached only through a terminal. The owner cannot open the app against it, so the catalog on the host cannot be tested with the same screens and the same test guide as on the laptop.

This is step 3 of the HUB-130 plan: the tests that pass on the laptop pass on the dev host. Without it, a fault that appears only on the host is found later, when NovApi uses the catalog.

Decisions behind this PRD are in the decision tracker: HOST-28 (only the public key goes to a host), HOST-38 (only the owner uses the dev host), HOST-39 (app and catalog both on `catalog-dev`; the owner opens the app at `http://catalog-dev`, and only the app reaches the catalog), HOST-40 (the laptop sends a ready-made token), HOST-41 (the host trusts its own certificate).

## Users & Personas

| Persona | Description | Primary Need |
|---------|-------------|--------------|
| Owner | The only user of the dev host. Works from the laptop, with SSH access to `catalog-dev`. | Open the web test app of the host in the laptop's browser, and install, update, check and remove it with the same commands as the catalog. |

## Terms

| Term | Meaning |
|------|---------|
| App | The web test app of [web-test-server](../web-test-server/PRD.md): its server and its page. |
| HTTPS front | The part of the catalog server package that answers at `https://localhost` and passes requests to the catalog. |
| Token | The signed pass the catalog asks for. The laptop signs it with its private key; it stops working at its end time. |
| Web port | Port 80 of the host, where the app answers. The host's AWS firewall lets only the owner's internet address reach it. |

## Goals

1. One command on the laptop installs the catalog, the HTTPS front and the app on `catalog-dev`. A second run changes nothing.
2. The owner opens `http://catalog-dev` in the laptop's browser, with no command first, and every lookup of the app's test guide gives a defined result against the catalog on the host.
3. The private key stays on the laptop. The host receives only the public key and the token.
4. The notes the owner writes on the host are still there after an update of the app.

## Non-Goals (Explicitly Out of Scope)

- Production. The app is a test tool for the dev host; production access for internal services is later work.
- The domain name `catalog-dev.novarctech.com` and its certificate. Until they exist, the traffic between the laptop and the app is not encrypted; the token is never part of it.
- Reaching the catalog itself from the laptop.
- Changing the AWS firewall by script. The owner opens the web port once, as a step of the test guide.
- Access for anyone other than the owner, and a sign-in page.
- Making or renewing the token on the host, and renewing it without a command.
- Building the HTTPS front and the trust in its certificate. They belong to the catalog server package (catalog-server repository); this work turns them on.
- New screens or new lookups in the app.
- Copying the notes from the host into the notes file of the repository.

## User Stories

### Must Have (P0)

- As the owner, I want the usual build to make a package of the app so that the host needs no development tools.
- As the owner, I want the usual host install to install the app and turn on the HTTPS front so that nothing is done by hand on the host.
- As the owner, I want one command that signs a token on the laptop and sends it to the host so that I can renew it when it ends.
- As the owner, I want to open `http://catalog-dev`, or the host's IP address, in the laptop's browser so that I can use the app without a command first.
- As the owner, I want the page to show that it talks to the dev host so that I do not confuse it with the app on the laptop.
- As the owner, I want my notes kept when the app is updated so that no finding is lost.
- As the owner, I want the host's status, start, stop, restart, logs and removal commands to include the app so that I control it like the catalog.
- As the owner, I want a test guide for the host in the same form as the laptop's so that I can run the same tests there.

### Should Have (P1)

None.

### Nice to Have (P2)

None.

## Acceptance Criteria

### Build and install

- W1: GIVEN the laptop with the development tools, WHEN the usual package build runs, THEN it also makes the app's package, which holds the app's server as one program, the page, the service and the settings, and holds no token, key or notes.
- W2: GIVEN `catalog-dev` without the app, WHEN the usual host install runs, THEN the catalog, the HTTPS front and the app are installed and running, a token is on the host, each step prints what it created, and the install exits 0.
- W3: GIVEN W2 and a token that is still valid, WHEN the install runs again, THEN every step prints `already ...` and nothing on the host changes; GIVEN the token has ended, THEN only the token is replaced.
- W4: GIVEN the app's package has not been built, WHEN the install runs, THEN it stops before it contacts the host, and names the missing package and the build command.
- W5: GIVEN W2, WHEN the host restarts, THEN the app starts without a command.
- W6: GIVEN the production environment is chosen, WHEN the install runs, THEN neither the app nor the HTTPS front is installed and no token is sent.

### Access

- W7: GIVEN W2 and the web port open for the owner's address, WHEN the owner opens `http://catalog-dev` or `http://` with the host's IP address, THEN the laptop's browser shows the app of the host.
- W8: GIVEN W7, WHEN a device with another internet address opens the same address, THEN it gets no answer.
- W9: GIVEN W2, WHEN the listening addresses of the host are read, THEN only the app accepts connections from other machines, on port 80; the HTTPS front and the catalog accept connections only from the host itself.
- W10: GIVEN W7, THEN every screen shows the name `catalog-dev`, and lookups go only to the catalog on the host over HTTPS.
- W11: GIVEN W2, WHEN the owner submits a lookup on each of the four tabs, THEN each shows the result of the catalog on the host.

### Token

- W12: GIVEN W2, WHEN the owner runs the token command, THEN the laptop signs a token valid for 12 hours, only the token is sent, and the app uses it for the next lookup without a restart.
- W13: GIVEN the token has ended (the catalog allows 30 seconds more), WHEN the owner submits a lookup, THEN the page says that the token was refused and names the token command.
- W14: GIVEN W2, WHEN the files of the host are read, THEN no private signing key is there, and the token can be read only by the app's own account and root.
- W15: GIVEN any command of this work, THEN the token appears in no output, log or command line, and in nothing the app sends to the browser.

### Accounts and notes

- W16: GIVEN W2, THEN the app runs under its own account, which cannot read the catalog's database password or use its AWS access.
- W17: GIVEN notes written on the host, WHEN a newer version of the app is installed, THEN all notes are still there.

### Control and removal

- W18: GIVEN W2, WHEN the host status command runs, THEN it reports the app's version next to the version built on the laptop, whether the app runs, whether the HTTPS front answers with a certificate the host trusts, whether the app answers from the laptop, and when the token ends. When it does not answer from the laptop, the message names the web port of the AWS firewall.
- W19: GIVEN W2, WHEN start, stop, restart or logs runs for the app, THEN it acts on the app only; for `all`, it includes the app.
- W20: GIVEN W2, WHEN the removal command runs, THEN the app, its token, the HTTPS front's setup and the host's trust in its certificate are removed, and the notes stay; WHEN it runs with removal of the data, THEN the notes are removed too. A second run prints `already removed`.

### Tests

- W21: GIVEN no real host, WHEN the test scripts run, THEN W1 to W4, W6, W12, W15 and W18 to W20 are checked against a stand-in for the host.
- W22: GIVEN W2, WHEN the owner follows the host test guide, THEN it covers W2, W3, W5, W7 to W14 and W16 to W20, lookups on all four tabs included, on `catalog-dev`, in the fixed form of the test guides, with every value taken from a real run.

## Constraints

- **Deadline:** none
- **Tech stack:** the app stays in Dart and Flutter; the commands stay in plain Bash in `catalog-server/`
- **Dependencies:** the HTTPS front and the host's trust in its certificate, delivered by the catalog server package (catalog-server repository, `projects/https-front/PRD.md`, criteria H18 to H25); the existing host `catalog-dev` with SSH access; its AWS firewall, where the owner opens port 80 for their own address; the laptop's entry for the name `catalog-dev`; the laptop's signing key
- **Other:** nothing is installed by hand on the host and no repository script is copied to it; every step can be repeated and changes nothing when the work is done; the owner runs every build, install and host command
- **Replaces:** the non-goal "Running on the host" of the [web-test-server PRD](../web-test-server/PRD.md), and the non-goal "TLS or Caddy in front of the server" of the [catalog-host PRD](../catalog-host/PRD.md), for the dev host only

## Open Questions

> Must be empty (all answered) before TRD generation begins.

(none)
