# PRD: Web Test Server for the Catalog Read API

**Status:** Draft
**Author:** Jason Jaguar Rivero
**Date:** 2026-12-10
**Tickets:** HUB-130
**Track:** Standard
**Related TRD:** Not yet created

---

## Problem Statement

The catalog read API (HUB-130) has three routes with filters, paging, partial results and fixed error bodies. Today the only way to see what they return is hand-written `curl` calls through `catalog-server/api-client.sh`. The real UI will be built somewhere else, and its designers need to see real API data on screen: result lists, empty results, `not_found` entries, errors and the flags `has_sbom` and `has_release_notes`.

The API returns no SBOM or release-note content, only those two flags, so the screens that will show that content cannot be judged from the API alone.

Without this tool, the UI design starts from guesses about what the API returns, gaps in the API (for example missing content routes) are found late, and the API cannot be shown to others without a terminal.

This is a test and prototype tool, not a product.

## Users & Personas

| Persona | Description | Primary Need |
|---------|-------------|--------------|
| Owner (Jason Jaguar Rivero) | Single developer. Runs the tool on their own machine, next to `catalog-server/api-run.sh` for the `local` endpoint. Shows it to others from that machine. | See real catalog API results in a browser, with mock SBOM and release notes, to design the real UI and find gaps in the API. |

## Goals

1. Every one of the three API routes can be used from the browser: bundle-version batch lookup, bundle-version filtered list, robot batch lookup.
2. Each lookup is drawn in the browser within 2 seconds of pressing submit, measured by the Diagnostics panel on the owner's machine with the local endpoint (API on the same machine), for results of up to 200 items (the API itself answered in 9 to 12 ms on 2026-12-10). For the cloud endpoint the Diagnostics panel shows the times, and this version sets no limit for them.
3. Any non-2xx reply from the API, a refused token and an API server that is not running are each shown as a defined message (see Error display below), never as a blank page or a raw stack trace.
4. Mock SBOM and mock release-note content appear in the same screens as the real bundle data, marked as mock on screen.
5. A Diagnostics panel shows, for every lookup, how long it took and what request reached the API and what came back, and statistics over the session, so the owner can check that requests are served properly.
6. The owner chooses by name which API the tool talks to when it starts, `local` or `cloud`, and every screen shows the active endpoint's name and address, so that the same tool tests the local API now and the cloud API once it is deployed.
7. The work ends with a written list of what the API lacked for the UI (API gaps), built from the owner's notes in `API-GAPS.md`.

## Non-Goals (Explicitly Out of Scope)

- Real SBOM and release-note content. The API returns only `has_sbom` and `has_release_notes`; real content needs a new API route, which is a question for a later PRD.
- Writing anything. The tool is read-only, like the API.
- Sign-in and multiple users. One user, one machine. Each endpoint's token is held by the prototype's server and is never sent to the browser.
- Production hosting: no deployment, packaging or service unit.
- Deploying the cloud API, and creating or renewing the cloud token. The tool reads the cloud token from a file the owner provides.
- Changing the endpoint from the page, or reaching any address that is not a named endpoint.
- Charts, history saved across restarts, and memory or CPU use of the server. The Diagnostics panel covers only the lookups of the current session.
- The final UI design. The prototype informs the real UI; it is not styled or tested as a product.
- Tests in a real browser, and any new browser tooling.

## User Stories

### Must Have (P0)

- As the owner, I want to enter bundle and version pairs and see which are found and which are not, so that I can see how the batch route answers.
- As the owner, I want to list bundle versions filtered by bundle, released, and stage, and page through them, so that I can see the list route's filters, paging and total.
- As the owner, I want to enter robot references (id, optional bucket) and see each robot's report outcome, bundles, components and other packages, so that I can see how the robot route answers.
- As the owner, I want errors shown with a defined message, so that I can see how the UI must present failures.
- As the owner, I want a notes field on every screen that adds my note to a gaps file in the feature folder, so that the list of what the API lacked comes from real use.
- As the owner, I want mock SBOM and release notes shown beside each bundle version, marked as mock, so that I can judge those screens before real content exists.
- As the owner, I want to start the tool against a named endpoint (`local` or `cloud`) and see its name and address on every screen, so that I can test the local API now and the cloud API after deployment without confusing them.
- As the owner, I want a Diagnostics panel with a checkbox for each of: timing of every lookup, the request that reached the API and its reply, and statistics over the session, so that I can check that my GET and POST requests are served properly and see how long they take.

### Should Have (P1)

- As the owner, I want a bundle version in a list or robot result to open its full record, so that I can see all fields in one place.

### Nice to Have (P2)

- As the owner, I want the raw JSON of each reply on demand, so that I can compare what the screen shows with what the API sent.

## Diagnostics

Three checkboxes, each off or on without a new lookup: **Timing**, **Request details**, **Statistics**. The list covers the lookups made since the page was opened, at most the last 100.

- **Timing:** for each lookup, the time from pressing submit to the result being drawn (browser), and the server's split: reading the token, the API call, the total.
- **Request details:** for each lookup, the method and path sent to the API, the query keys forwarded, the size of the request body, and the status, content type and size of the reply. The authorization header shows as `Bearer ****` when a token was sent and as `none` when not; its value is never shown.
- **Statistics:** one row per route with count, number of errors (non-2xx or no reply), minimum, average, 95th percentile and maximum of the browser time.

## Error display

An API error (non-2xx reply) is shown as the HTTP status, the API's `error` code and its fixed `message` text. An unreachable API server and a refused token (missing or expired) are each shown as one plain sentence that names the endpoint and what to do: for `local`, start it with `api-run.sh` or renew the token with `api-token.sh`; for `cloud`, check the address and the network, or renew the token file for `cloud` (how it is made is outside this tool). In every case the rest of the page stays usable and the next lookup can be submitted.

## Acceptance Criteria

- GIVEN the API server and the prototype are running, WHEN the owner submits a batch of bundle and version pairs, THEN the page shows each pair as found (with its record) or not found, within 2 seconds on the local endpoint.
- GIVEN the API server and the prototype are running, WHEN the owner sets the bundle, released, stage and page filters on the list screen, THEN the page shows the items, the total and the page, and next and previous page work until the last page, within 2 seconds on the local endpoint.
- GIVEN the API server and the prototype are running, WHEN the owner submits robot references, THEN the page shows each robot as found (bucket, robot id, report outcome, snapshot time, bundles with their components, other packages) or not found, within 2 seconds on the local endpoint.
- GIVEN a request with more than 200 pairs or references, an empty list, or a filter value the API refuses, WHEN it is submitted, THEN the page shows the status, error code and message of the API's reply (400) as defined in Error display.
- GIVEN a stub API that answers 503 or 500, WHEN the owner submits any lookup, THEN the page shows the status, error code and message of that reply as defined in Error display.
- GIVEN the API server of the active endpoint is not reachable, WHEN the owner submits any lookup, THEN the page shows a sentence that names the endpoint and says the API server cannot be reached, with the hint of Error display for that endpoint.
- GIVEN the active endpoint's token is missing or expired, WHEN the owner submits any lookup, THEN the page shows a sentence that names the endpoint and says its token was refused (401), with the hint of Error display for that endpoint (`api-token.sh` for `local`).
- GIVEN the tool is started with `--endpoint cloud` or `--endpoint local` (default `local`), WHEN any screen is open, THEN it shows the endpoint's name and address.
- GIVEN an endpoint whose address is not `https://` and not on this machine (127.0.0.1 or localhost), or an address with a user name, a path other than `/`, a query or an empty value, WHEN the tool is started with it, THEN it refuses to start and says which rule the address breaks.
- GIVEN the page is open, THEN it has no way to change the endpoint, and no lookup reaches an address other than the active endpoint's.
- GIVEN the tool runs against an endpoint, THEN it sends the token file of that endpoint only to that endpoint.
- GIVEN a lookup was made, WHEN the Timing checkbox is on, THEN the lookup shows its browser time and the server's token, API and total times in milliseconds.
- GIVEN a lookup was made, WHEN the Request details checkbox is on, THEN the lookup shows the method, path, forwarded query keys and request body size sent to the API, and the reply's status, content type and size, and the token's value appears nowhere in them.
- GIVEN several lookups were made, WHEN the Statistics checkbox is on, THEN one row per route shows count, errors, minimum, average, 95th percentile and maximum, equal to the values computed from the shown lookups.
- GIVEN any bundle version shown, THEN a mock SBOM and mock release notes are shown for it and labeled as mock, whatever the values of `has_sbom` and `has_release_notes`.
- GIVEN the page is open in the browser, WHEN its network requests and its served files are inspected, THEN no token appears in any of them.
- GIVEN the prototype's server runs, THEN no token appears in its log output, on a command line, or in a file the prototype writes.
- GIVEN the prototype runs, THEN the tool cannot create, change or delete any catalog data.
- GIVEN any screen, WHEN the owner submits a note in its notes field, THEN the gaps file `API-GAPS.md` in the feature folder holds a new line with the note text, the screen name and the time, and the line contains no token and no reply body.

## Constraints

- **Deadline:** none.
- **Tech stack:** Dart. A small Dart server (`shelf`) holds the token and calls the API; a Flutter web page calls only that server. Chosen by the owner on 2026-12-10 (Dart SDK 3.14.0 is installed on the owner's machine).
- **Dependencies:** the catalog read API of HUB-130 as two named endpoints in `web-test.conf`: `local` (`http://127.0.0.1:8480`, started by `catalog-server/api-run.sh`, test token made by `catalog-server/api-token.sh` at `~/.config/novarc-catalog-api/test-token.jwt`, valid 3600 seconds) and `cloud` (an `https://` address the owner puts in the configuration once the API is deployed, with its own token file); the existing `api-*.sh` scripts, reused as they are.
- **Other:** no secrets in output, logs, files or command lines; no project content outside company systems; the prototype's code goes in a new folder under `catalog-server/` (name decided in the TRD); no new branches; the owner commits and pushes.

## Open Questions

> Must be empty (all answered) before TRD generation begins.

(none)
