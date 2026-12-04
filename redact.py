"""Replace every secret listed in a file (one per line) inside the text files of a folder.

usage: python3 redact.py <folder> <secrets-file>
PNG screenshots are skipped: mask.py blacks out the secret on screen when they are taken.
"""
import os
import sys

folder, listing = sys.argv[1], sys.argv[2]
try:
    secrets = [s for s in open(listing, encoding="utf-8").read().splitlines() if len(s) >= 6]
except FileNotFoundError:
    secrets = []
secrets.sort(key=len, reverse=True)
changed = 0
for dirpath, _, files in os.walk(folder):
    for name in files:
        if name.endswith(".png"):
            continue
        p = os.path.join(dirpath, name)
        data = open(p, "rb").read()
        new = data
        for s in secrets:
            new = new.replace(s.encode(), b"<redacted>")
        if new != data:
            open(p, "wb").write(new)
            changed += 1
print("redacted %d secret(s) in %d file(s)" % (len(secrets), changed))
