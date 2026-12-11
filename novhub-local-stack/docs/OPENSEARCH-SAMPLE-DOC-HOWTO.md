# opensearch-sample-doc.sh: how to pull a real document to answer a field question

`opensearch-sample-doc.sh`/`.py` is read-only against OpenSearch: it runs one `_search` for
documents matching an "these fields all exist" filter, and prints only the fields you ask
for. It never writes anything. It reuses the exact tunnel, secrets, and SigV4-signing setup
`cloud-ingest.sh`/`.py` already has - no separate AWS access, no new permissions.

Use it whenever a question boils down to "what does a real document actually look like" -
whether two fields agree, whether a field exists at all, whether it's top-level or nested -
instead of guessing from code that writes or reads the index.

Run `./opensearch-sample-doc.sh --help` for the full flag reference.

## Before you start

Same prerequisites as `cloud-ingest.sh` (see `docs/HUB-106-DEV-INGEST-AND-PERFORMANCE-RUNBOOK.md`
if any of these need setting up from scratch):

```bash
cd ~/dev/scripts/novhub-local-stack
./cloud-tunnel.sh open --env dev      # if not already open
./cloud-hosts.sh add --env dev        # if not already set
aws sso login --profile novai-dev     # whatever DEV_AWS_PROFILE is in cloud-env.env
```

It reads the index name from `.state/secrets/novai-<env>/OPENSEARCH.secrets` unless you pass
`--index` to override it.

## Worked example - do two fields on the same document agree?

This is the actual question that motivated this tool (HUB-170: does a `weld_run_files` row's
`@timestamp` ever diverge from its `arc_on_utc`, which would break UTC-day boundary
bucketing). The pattern generalizes to any "do these fields always agree / coexist" question.

**Step 1 - does each field exist in this index at all, checked separately:**

```bash
./opensearch-sample-doc.sh --env dev --exists-fields "@timestamp" --print-fields "@timestamp"
./opensearch-sample-doc.sh --env dev --exists-fields "arc_on_utc" --print-fields "arc_on_utc"
```

Real result from this investigation: the first found a document; the second found none, even
though the field is real and populated. That's the gotcha below, not a missing field.

**Step 2 - once you know which fields are real, pull one document with both and read the raw values:**

```bash
./opensearch-sample-doc.sh --env dev \
  --exists-fields "@timestamp,weld_summary" --print-fields "@timestamp,weld_summary"
```

**Expected:** one JSON hit with both fields' real values. Compare them directly - this tool
prints the raw value, never a derived "they match: yes/no", because the comparison logic
(exact match? same UTC day? something else?) depends on the question being asked, not on
this tool.

| Result | Meaning | What to do |
| --- | --- | --- |
| `hits` is empty | no document has all of `--exists-fields` together, even though each exists separately (checked in step 1) | the fields may never coexist, or one of them is nested under a different path than you typed - see the gotcha below before concluding they never coexist |
| an access-denied error | this profile's role can't read this index | report it |
| `no documents in index '<name>' have all of: ...` | same as above, worded as the tool's own error, not a query result | widen with fewer `--exists-fields`, the same way steps 1-2 do, to find which one is missing |

## Gotcha: a field can be real and populated but still not "exist" at the path you typed

OpenSearch's `exists` filter matches a field at the exact path you give it. If a field you
expect at the top level is actually nested inside an object (for example `arc_on_utc` living
at `weld_summary.arc_on_utc`, not as its own top-level field), `--exists-fields "arc_on_utc"`
alone returns zero hits - not because the data is missing, but because that exact path
doesn't exist. This isn't a tool bug; it's how the filter is defined to work, and is itself
useful information (it tells you a field's real path, which the code reading it must also use
correctly).

**How to tell the difference:**
1. Run `--exists-fields` for the single bare field name.
2. If that comes back empty, run `--exists-fields` for a field you know exists alongside it
   (for example the enclosing object, `weld_summary`) with `--print-fields` set to that same
   enclosing field - the sub-fields it contains in the printed `_source` show you the real
   path.

## Reading results back to someone else

Before pasting any of this output anywhere (chat, a peer session, a PR comment): eyeball it
for an actual secret *value* - a `weld_summary`-type document shouldn't carry one, but if
one ever shows up, stop and report it instead of relaying it further.

## Not decided here

How many documents (`--size`) are enough to trust a "fields always agree" conclusion, versus
treating one match as sufficient evidence, is a judgment call for whoever's asking the
question - this tool just makes pulling more samples cheap.
