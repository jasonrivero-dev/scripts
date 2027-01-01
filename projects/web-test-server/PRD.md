# PRD: Web Test Server for the Catalog Read API

**Status:** Draft
**Author:** Jason Jaguar Rivero
**Date:** 2026-12-10
**Tickets:** HUB-130
**Track:** Standard
**Related TRD:** [TRD.md](TRD.md)

---

## Problem Statement

The catalog read API (HUB-130) has four routes with filters, paging, partial results and fixed error bodies. Today the only way to see what they return is hand-written `curl` calls through `catalog-server/api-client.sh`. The real UI will be built somewhere else, and its designers need to see real API data on screen: result lists, empty results, `not_found` entries, errors and the flags `has_sbom` and `has_release_notes`.

The API returns no SBOM or release-note content, only those two flags, so the screens that will show that content cannot be judged from the API alone.

Without this tool, the UI design starts from guesses about what the API returns, gaps in the API (for example missing content routes) are found late, and the API cannot be shown to others without a terminal.

This is a test and prototype tool, not a product.

## Users & Personas

| Persona | Description | Primary Need |
|---------|-------------|--------------|
| Owner (Jason Jaguar Rivero) | Single developer. Runs the tool on their own machine, next to the installed catalog server for the `local` endpoint. Shows it to others from that machine. | See real catalog API results in a browser, with their SBOM and release notes, to design the real UI and find gaps in the API. |

## Goals

1. Every one of the four API routes can be used from the browser: bundle-version batch lookup, bundle-version filtered list, robot batch lookup, robot search by bundle.
2. Each lookup is drawn in the browser within 2 seconds of pressing submit, measured by the Diagnostics panel on the owner's machine with the local endpoint (API on the same machine), for results of up to 200 items (the API itself answered in 9 to 12 ms on 2026-12-10). For the cloud endpoint the Diagnostics panel shows the times, and this version sets no limit for them.
3. Any non-2xx reply from the API, a refused token and an API server that is not running are each shown as a defined message (see Error display below), never as a blank page or a raw stack trace.
4. The SBOM and the release notes that the API returns appear in the same screens as the other bundle data.
5. A Diagnostics panel shows, for every lookup, how long it took and what request reached the API and what came back, and statistics over the session, so the owner can check that requests are served properly.
6. The owner chooses by name which API the tool talks to when it starts, `local` or `cloud`, and every screen shows the active endpoint's name and address, so that the same tool tests the local API now and the API on the host later.
7. The work ends with a written list of what the API lacked for the UI (API gaps), given by the owner at the end of the test guide.
8. The tool talks to the catalog over HTTPS on both endpoints, and accepts only a certificate the machine trusts.

## Non-Goals (Explicitly Out of Scope)

- Real SBOM and release-note content. The API returns only `has_sbom` and `has_release_notes`; real content needs a new API route, which is a question for a later PRD.
- Writing anything. The tool is read-only, like the API.
- Sign-in and multiple users. One user, one machine: the page opens only from the machine that runs the tool. Each endpoint's token is held by the prototype's server and is never sent to the browser.
- Running on the host: this document covers the owner's laptop only. The dev host is in [web-test-host](../web-test-host/PRD.md).
- HTTPS for the page itself. The page is opened at `http://127.0.0.1:8490/` and its traffic stays on the machine; HTTPS covers the connection from the tool to the catalog.
- Installing or starting the catalog server, and creating or renewing the cloud token. The tool reads the cloud token from a file the owner provides.
- Changing the endpoint from the page, or reaching any address that is not a named endpoint.
- Charts, history saved across restarts, and memory or CPU use of the server. The Diagnostics panel covers only the lookups of the current session.
- The final UI design. The prototype informs the real UI; it is not styled or tested as a product.
- Tests in a real browser, and any new browser tooling.

## User Stories

### Must Have (P0)

- As the owner, I want to enter bundle and version pairs and see which are found and which are not, so that I can see how the batch route answers.
- As the owner, I want to list bundle versions filtered by bundle, released, and stage, and page through them, so that I can see the list route's filters, paging and total.
- As the owner, I want to enter robot references (id, optional bucket) and see each robot's report outcome, bundles, components and other packages, so that I can see how the robot route answers.
- As the owner, I want to search for the robots that run a bundle, or one version of it, narrowed by stage, buckets and a list of robots, and page through them, so that I can see how the search route answers and design the fleet screen.
- As the owner, I want errors shown with a defined message, so that I can see how the UI must present failures.
- As the owner, I want the SBOM and release notes shown beside each bundle version, so that I can judge those screens with real content.
- As the owner, I want to start the tool against a named endpoint (`local` or `cloud`) and see its name and address on every screen, so that I can test the local API and the one on the host without confusing them.
- As the owner, I want a Diagnostics panel with a checkbox for each of: timing of every lookup, the request that reached the API and its reply, and statistics over the session, so that I can check that my GET and POST requests are served properly and see how long they take.

- As the owner, I want a help bubble when the mouse is on a tab, so that I know what the tab is for and what I can enter.
- As the owner, I want the version, the build time and, on the host, the install time at the bottom of the page, so that I know which build I am testing.

- As a user of the test app, I want a page that lists the API's endpoints with their purpose, parameters, errors and an example, and a download for Postman, so that I understand the API without reading its code.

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

An API error (non-2xx reply) is shown as the HTTP status, the API's `error` code and its fixed `message` text. An unreachable API server and a refused token (missing or expired) are each shown as one plain sentence that names the endpoint and what to do: for `local`, check the catalog server with `cat-ctl.sh status all` or renew the token with `api-token.sh`; for `cloud`, check the address and the network, or renew the token file for `cloud` (how it is made is outside this tool). A certificate the machine does not trust, and an HTTPS front that runs while the catalog behind it is stopped, both count as an unreachable API server. In every case the rest of the page stays usable and the next lookup can be submitted.

## Acceptance Criteria

- GIVEN the API server and the prototype are running, WHEN the owner submits a batch of bundle and version pairs, THEN the page shows each pair as found (with its record) or not found, within 2 seconds on the local endpoint.
- GIVEN the API server and the prototype are running, WHEN the owner sets the bundle, released, stage and page filters on the list screen, THEN the page shows the items, the total and the page, and next and previous page work until the last page, within 2 seconds on the local endpoint.
- GIVEN the API server and the prototype are running, WHEN the owner submits robot references, THEN the page shows each robot as found (bucket, robot id, report outcome, snapshot time, bundles with their components, other packages) or not found, within 2 seconds on the local endpoint.
- GIVEN the API server and the prototype are running, WHEN the owner searches for a bundle, with or without a version, stage, buckets and robots, THEN the page shows each matching robot (bucket, robot id, bundle, version, whether the catalog knows that version, released, stage, snapshot time, last-checked time), the total and the page, and next and previous page work until the last page, within 2 seconds on the local endpoint.
- GIVEN a robot search that matches nothing, WHEN the reply arrives, THEN the page shows a total of 0 and says that no robot matches.
- GIVEN a filter left empty on the robot search screen, WHEN the search is submitted, THEN that filter is not sent.
- GIVEN a robot search without a bundle, with a bundle that lacks the `novarc-bundle-` prefix, or with more than 1000 robots, WHEN it is submitted, THEN the page sends it as typed and shows the API's reply (400) as defined in Error display.
- GIVEN a batch request with more than 200 pairs or references, an empty batch list, or a filter value the API refuses, WHEN it is submitted, THEN the page shows the status, error code and message of the API's reply (400) as defined in Error display.
- GIVEN a stub API that answers 503 or 500, WHEN the owner submits any lookup, THEN the page shows the status, error code and message of that reply as defined in Error display.
- GIVEN the API server of the active endpoint is not reachable, WHEN the owner submits any lookup, THEN the page shows a sentence that names the endpoint and says the API server cannot be reached, with the hint of Error display for that endpoint.
- GIVEN the HTTPS front runs and the catalog server behind it is stopped, WHEN the owner submits any lookup, THEN the page shows the same unreachable sentence.
- GIVEN the `local` endpoint with its default settings, WHEN the tool starts, THEN the address shown is `https://localhost` and every lookup goes there.
- GIVEN an endpoint whose certificate the machine does not trust, WHEN the owner submits any lookup, THEN the page shows the unreachable sentence, the token is not sent, and the tool does not retry over plain HTTP.
- GIVEN the active endpoint's token is missing or expired, WHEN the owner submits any lookup, THEN the page shows a sentence that names the endpoint and says its token was refused (401), with the hint of Error display for that endpoint (`api-token.sh` for `local`).
- GIVEN the tool is started with `--endpoint cloud` or `--endpoint local` (default `local`), WHEN any screen is open, THEN it shows the endpoint's name and address.
- GIVEN an endpoint whose address is not `https://`, or an address with a user name, a path other than `/`, a query or an empty value, WHEN the tool is started with it, THEN it refuses to start and says which rule the address breaks.
- GIVEN the page is open, WHEN the mouse is anywhere on a tab, THEN a help text says what the tab is for and what to enter, and it goes away when the mouse leaves.
- GIVEN the page is open, WHEN the link API is clicked, THEN the four endpoints are shown, each with its purpose, parameters (name, required, type, limits), errors and an example request and reply, and the same description can be downloaded as an OpenAPI file.
- GIVEN the description is downloaded, THEN the API is no more reachable than before: it stays internal.
- GIVEN the page is open, THEN its last line shows the version and the build time, and on the host also the install time.
- GIVEN the page is open, THEN it has no way to change the endpoint, and no lookup reaches an address other than the active endpoint's.
- GIVEN the tool runs against an endpoint, THEN it sends the token file of that endpoint only to that endpoint.
- GIVEN a lookup was made, WHEN the Timing checkbox is on, THEN the lookup shows its browser time and the server's token, API and total times in milliseconds.
- GIVEN a lookup was made, WHEN the Request details checkbox is on, THEN the lookup shows the method, path, forwarded query keys and request body size sent to the API, and the reply's status, content type and size, and the token's value appears nowhere in them.
- GIVEN several lookups were made, WHEN the Statistics checkbox is on, THEN one row per route shows count, errors, minimum, average, 95th percentile and maximum, equal to the values computed from the shown lookups.
- GIVEN any bundle version shown, WHEN its panel is opened, THEN the stored SBOM parts and release note are shown, or a text that says there is none.
- GIVEN the page is open in the browser, WHEN its network requests and its served files are inspected, THEN no token appears in any of them.
- GIVEN the prototype's server runs, THEN no token appears in its log output, on a command line, or in a file the prototype writes.
- GIVEN the prototype runs, THEN the tool cannot create, change or delete any catalog data.

## Constraints

- **Deadline:** none.
- **Tech stack:** Dart. A small Dart server (`shelf`) holds the token and calls the API; a Flutter web page calls only that server. Chosen by the owner on 2026-12-10 (Dart SDK 3.14.0 is installed on the owner's machine).
- **Dependencies:** the catalog read API of HUB-130 as two named endpoints in `web-test.conf`: `local` (`https://localhost`, the installed catalog server behind its HTTPS front, managed by `catalog-server/cat-ctl.sh`; test token made by `catalog-server/api-token.sh` at `~/.config/novarc-catalog-api/test-token.jwt`, valid 3600 seconds) and `cloud` (an `https://` address the owner puts in the configuration, with its own token file; not used while the tool is tested on the laptop); `api-token.sh`, reused as it is. The robot search route is defined in the catalog-server repository, `projects/robot-search/PRD.md`.
- **Other:** no secrets in output, logs, files or command lines; no project content outside company systems; the prototype's code goes in a new folder under `catalog-server/` (name decided in the TRD); no new branches; the owner commits and pushes.

## Open Questions

> Must be empty (all answered) before TRD generation begins.

(none)
