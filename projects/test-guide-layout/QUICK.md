# Quick: Test Guide Layout

**Track:** Quick
**Status:** Approved
**Date:** 2026-12-24
**Tickets:**

## What changes
Redesign the layout of `catalog-server/guides/TEST-LAPTOP-CATALOG.md` so the test steps use available page width efficiently.

## Why
The current eight-column table makes the usable text too narrow and allows important commands and troubleshooting text to be cut off or difficult to read.

## How to check it
- Every existing step, command, status, result, expected value, and troubleshooting instruction remains present.
- Steps remain in their original order and sections.
- The guide uses compact section tables instead of one wide table.
- Run `bash -n` is not applicable because this is Markdown-only.

## Files
- `catalog-server/guides/TEST-LAPTOP-CATALOG.md`
- `projects/test-guide-layout/QUICK.md`

## Clarifications

> Answers to UNBACKED assumptions raised while implementing. Never record secret values here.

| # | Question | Answer | Source | Date |
|---|----------|--------|--------|------|
