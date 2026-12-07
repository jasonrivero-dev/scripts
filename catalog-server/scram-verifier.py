#!/usr/bin/env python3
"""password BYTES: prints a random hex password. verifier ITERATIONS [--salt-b64 S]: reads a password
on stdin and prints its PostgreSQL SCRAM-SHA-256 verifier, so a plain password never reaches SQL text."""
import base64
import hashlib
import hmac
import os
import secrets
import sys


def verifier(password, iterations, salt):
    salted = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, iterations)
    client_key = hmac.new(salted, b"Client Key", hashlib.sha256).digest()
    stored_key = hashlib.sha256(client_key).digest()
    server_key = hmac.new(salted, b"Server Key", hashlib.sha256).digest()
    b64 = lambda b: base64.b64encode(b).decode()
    return f"SCRAM-SHA-256${iterations}:{b64(salt)}${b64(stored_key)}:{b64(server_key)}"


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "password":
        print(secrets.token_hex(int(sys.argv[2])))
        return 0
    if len(sys.argv) in (3, 5) and sys.argv[1] == "verifier":
        salt = base64.b64decode(sys.argv[4]) if len(sys.argv) == 5 and sys.argv[3] == "--salt-b64" else os.urandom(16)
        password = sys.stdin.readline().rstrip("\n")
        if not password:
            print("empty password", file=sys.stderr)
            return 1
        print(verifier(password, int(sys.argv[2]), salt))
        return 0
    print("usage: scram-verifier.py password BYTES | verifier ITERATIONS [--salt-b64 S]", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
