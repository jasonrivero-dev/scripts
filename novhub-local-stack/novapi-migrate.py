#!/usr/bin/env python3
"""Calls NovApi's PUT /api/v1/admin/init with an admin JWT. Run via novapi-migrate.sh."""
import os
import sys

import requests

NOVAPI_URL = os.environ.get("NOVAPI_URL")
SECRET_FILE = os.environ.get("PERF_SECRET_FILE")
SIGNIN_TIMEOUT_S = 10
MIGRATE_TIMEOUT_S = 300

if not NOVAPI_URL or not SECRET_FILE:
    sys.exit("NOVAPI_URL and PERF_SECRET_FILE must be set - run this via novapi-migrate.sh, not directly")


def fail(message):
    sys.exit(f"[error] {message}")


def login():
    try:
        email, password = open(SECRET_FILE).read().strip().split(":", 1)
    except (OSError, ValueError):
        fail(f"{SECRET_FILE} must be one line, email:password")
    try:
        resp = requests.post(f"{NOVAPI_URL}/api/v1/auth/signin", json={"email": email, "password": password},
                             timeout=SIGNIN_TIMEOUT_S)
    except requests.exceptions.RequestException as exc:
        fail(f"signin request failed: {type(exc).__name__} (is NovApi up at {NOVAPI_URL}?)")
    if not resp.ok:
        fail(f"signin failed: {resp.status_code} {resp.text.strip()}")
    try:
        return resp.json()["token"]
    except (ValueError, KeyError):
        fail("signin response has no token")


def migrate(token):
    try:
        resp = requests.put(f"{NOVAPI_URL}/api/v1/admin/init", headers={"Authorization": f"Bearer {token}"},
                            timeout=MIGRATE_TIMEOUT_S)
    except requests.exceptions.Timeout:
        fail(f"no answer from PUT /api/v1/admin/init within {MIGRATE_TIMEOUT_S}s - if swrdb_aggr is "
             "empty (no migration table), NovApi's code appears to hang here (read from its source, not observed); "
             "the initial schema would need POST /api/v1/admin/init first")
    except requests.exceptions.RequestException as exc:
        fail(f"migration request failed: {type(exc).__name__}")
    if not resp.ok:
        fail(f"migration call failed: {resp.status_code} {resp.text.strip()} "
             "(401/403: the login user is not an admin; 500: see .state/novapi.log)")
    try:
        return resp.json().get("data", [])
    except ValueError:
        fail("migration response is not JSON")


def main():
    token = login()
    files = migrate(token)
    if not files:
        print("already applied")
        return
    for name in files:
        print(f"applied: {name}")
    print(f"applied {len(files)} migration file(s)")
    if migrate(token):
        fail("verification failed: files are still pending after the apply")
    print("verified: nothing pending")


main()
