#!/usr/bin/env python3
"""Token ids for the draft head (inferasm -F): every id of the given texts, the most frequent
first (ties: the lower id first), 16 to a line.

usage: python3 tools/draft_ids.py <inferasm> <model files> -- <text files> > ids.txt

The draft head scores mtp_rows (65,536) rows of the output layer; with -F they are the
ids of this list and then the lowest ids not in it.  The texts should be what the server
is asked to write: its answers more than its prompts.
"""
import collections
import subprocess
import sys

CHUNK = 120000                      # bytes per call: Linux takes no argument of 128 KiB


def chunks(text):
    """The bytes of a text in parts that fit, cut before a line feed, a blank or at least a character."""
    while len(text) > CHUNK:
        cut = text.rfind(b"\n", 0, CHUNK)
        if cut < CHUNK // 2:
            cut = text.rfind(b" ", 0, CHUNK)
        if cut <= 0:
            cut = CHUNK
            while cut > CHUNK - 4 and text[cut] & 0xC0 == 0x80:
                cut -= 1
        yield text[:cut]
        text = text[cut:]
    if text:
        yield text


def main():
    if "--" not in sys.argv[2:] or sys.argv[-1] == "--":
        sys.exit(__doc__)
    k = sys.argv.index("--")
    inferasm, model, texts = sys.argv[1], sys.argv[2:k], sys.argv[k + 1:]
    count = collections.Counter()
    for path in texts:
        with open(path, "rb") as f:
            text = f.read().replace(b"\r\n", b"\n").replace(b"\0", b" ")       # (an argument ends at a byte 0)
        for part in chunks(text):
            r = subprocess.run([inferasm, "-t", "1", "tokenize", part] + model, capture_output=True)
            if r.returncode:
                sys.exit(f"{path}: {inferasm} tokenize ended with {r.returncode}: {r.stderr.decode('utf-8', 'replace').strip()}")
            count.update(int(x) for x in r.stdout.split())
    ids = sorted(count, key=lambda i: (-count[i], i))
    for i in range(0, len(ids), 16):
        print(" ".join(str(x) for x in ids[i:i + 16]))
    print(f"{len(ids)} ids from {sum(count.values())} tokens", file=sys.stderr)


if __name__ == "__main__":
    main()
