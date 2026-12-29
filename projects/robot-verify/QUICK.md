# Quick: Check the robot data against S3

**Track:** Quick
**Status:** Approved
**Date:** 2026-12-28
**Tickets:** HUB-111

## What changes
A read-only script, `robot-verify.sh`, compares every robot's `software_version.json` on S3 with the entries the catalog stored: name, version, publisher and install date. It lists every difference, the programs the catalog leaves out, the empty and unreadable reports, and the robots that name a bundle.

## Why
No check compares the stored robot data with its source. Release 4.2.0 depends on that data being correct.

## How to check it
- `bash tests/robot-verify.test.sh` passes (no AWS, no database).
- `./robot-verify.sh` ends with `Result: PASS` against the real buckets, or names each robot that differs.

## Files
- `catalog-server/robot-verify.sh`, `catalog-server/robot-verify.conf`, `catalog-server/lib/robot_verify.py`
- `catalog-server/tests/robot-verify.test.sh`
- `catalog-server/guides/TEST-LAPTOP-ROBOT-DATA.md`, `catalog-server/README.md`

## Clarifications

| # | Question | Answer | Source | Date |
|---|----------|--------|--------|------|
