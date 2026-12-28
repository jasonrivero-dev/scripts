# Quick: Standardize Functions Logging

**Track:** Quick
**Status:** Approved
**Date:** 2026-12-28
**Tickets:**

## What changes
Use the shared `log`, `warn`, and `error` functions for messages throughout `bashrc/.functions`, removing bare `echo` calls. Source the existing logging library from the file and use `printf` only where exact output is required, such as prompts and terminal escape sequences.

## Why
Keep shell-helper output consistent with the repository's shared logging conventions.

## How to check it
- `bash -n bashrc/.functions`
- Confirm no shell `echo` calls remain in `bashrc/.functions`.
- Source the file and verify logging functions are available and the load message is displayed.

## Files
- `bashrc/.functions`

## Clarifications

> Answers to UNBACKED assumptions raised while implementing. Never record secret values here.

| # | Question | Answer | Source | Date |
|---|----------|--------|--------|------|
