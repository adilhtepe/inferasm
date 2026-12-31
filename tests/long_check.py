#!/usr/bin/env python3
"""T-LONG: a long piece of text without a break (src/zzlong.s), against the way of short ones and in its time.

bpe_piece (src/tok.s) merges a piece of up to 8,192 bytes and looks at all of it for every rank; T-TOKFILE holds it
to the definition.  A longer piece is merged by bpe_long, which looks at what changes only.  This check links the
tokenizer of a build with tests/long_driver.s and

- has pieces of 2 to 8,192 bytes merged by both: the ids are the same, bpe_long
  keeps the registers it says, and it writes no more ids than there is room for.  The vocabularies are made at
  random, most over two to four letters, so that runs of a symbol and pairs that share one are everywhere; in a third
  of them the merges are in no order, so that a merge makes pairs of a lower rank than its own, which no real file
  has; in some a merge stands twice, or its result is no token;
- has a text of 300,000 bytes merged and compared with the tokenizer in Python of T-TOKFILE;
- has texts of 4 MiB merged, random ones with a vocabulary of 47,000 merges and one letter alone, each within a time:
  the way of the short pieces takes a minute and more for the random ones (D168);
- has 8 MiB in pieces of 8,193 bytes merged by a process that may map 300 MB: were the memory of a piece not given
  back, they would need 2.4 GB.  A piece of 16 MiB does not fit there: the program says so and ends.

No model needed.  Usage: long_check.py <directory with the objects> [<vocabularies> [<seed>]]
"""
import os
import random
import resource
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import objtools
from tokfile_check import mapped, merged_fast, string, strings

SLOW = float(os.environ.get("CHECK_SLOW", 1))
FAILED = []


def check(good, what, more=None):
    if not good:
        FAILED.append(what)
        print(f"FAIL {what}: {more}"[:600], flush=True)


def driver(objects, tmp):
    sh = objtools.tools(objects)
    sh("as", "--64", "-I", "src", "-o", tmp / "driver.o", "tests/long_driver.s")
    parts = [tmp / "driver.o"]
    for name in ("tok", "ztok", "zzspm", "zzlong", "gguf", "blas", "util", "io", "zzio", "page"):
        if (objects / f"{name}.o").exists():        # (ztok, zzio: of the x86 engine; page: of the port)
            parts.append(objects / f"{name}.o")
    sh("ld", "-static", "-e", "_start", "--unresolved-symbols=ignore-all", "-o", tmp / "long", *parts)
    return tmp / "long"


def vocabulary(r, letters, count, ordered):
    """-> the tokens, and the merges in their order.  A merge joins two symbols that are there; the longest have 40 bytes."""
    symbols = [bytes([c]) for c in letters]
    merges, seen = [], set()
    for _ in range(count * 4):
        if len(merges) == count:
            break
        few = symbols if r.random() < 0.6 else symbols[-6:]
        pair = (r.choice(few), r.choice(few))
        if r.random() < 0.15:
            pair = (pair[0], pair[0])               # runs
        if pair in seen or len(pair[0]) + len(pair[1]) > 40:
            continue
        seen.add(pair)
        merges.append(pair)
        if pair[0] + pair[1] not in symbols:
            symbols.append(pair[0] + pair[1])
    if not ordered:
        r.shuffle(merges)
    if r.random() < 0.3:
        merges.insert(r.randrange(len(merges)), r.choice(merges))
    tokens = [bytes([b]) for b in range(256)] + [s for s in symbols if len(s) > 1 and r.random() < 0.95]
    return tokens, merges


def written(path, tokens, merges):
    lines = [mapped(a) + b" " + mapped(b) for a, b in merges]
    body = struct.pack("<4sIQQ", b"GGUF", 3, 0, 2) + strings("tokenizer.ggml.tokens", [mapped(t) for t in tokens]) + strings("tokenizer.ggml.merges", lines)
    path.write_bytes(body + bytes(64))


def text(r, letters, n):
    """n letters: at random, with runs of one and parts that come again."""
    out = bytearray()
    while len(out) < n:
        how = r.random()
        if how < 0.6:
            out += bytes(r.choice(letters) for _ in range(r.randint(1, 60)))
        elif how < 0.85:
            out += bytes([r.choice(letters)]) * r.choice((2, 3, 4, 5, 7, 8, 15, 16, 31, 100, 257))
        elif out:
            at = r.randrange(len(out))
            out += out[at:at + r.randint(1, 80)] * r.randint(1, 5)
    return bytes(out[:n])


def many_ranks(r):
    """A vocabulary whose merges occur in any text of small letters: all pairs, all threes, and 30,000 fours made of two pairs."""
    letters = [bytes([c]) for c in b"abcdefghijklmnopqrstuvwxyz"]
    two = [(a, b) for a in letters for b in letters]
    r.shuffle(two)
    three = [(a + b, c) for a, b in two for c in letters]
    r.shuffle(three)
    four = [((a, b), (c, d)) for a, b in two for c, d in two]
    four = [(a + b, c + d) for (a, b), (c, d) in r.sample(four, 30000 - 1200)]
    merges = two + three + four
    return [bytes([b]) for b in range(256)] + sorted({a + b for a, b in merges}), merges


def ids(program, vocab, path, raw, limit):
    path.write_bytes(raw)
    began = time.time()
    try:
        p = subprocess.run([program, vocab, path, "text"], capture_output=True, timeout=limit * 5)
    except subprocess.TimeoutExpired:
        sys.exit(f"T-LONG: {len(raw)} bytes take more than {limit * 5:.0f} s")
    check(p.returncode == 0, "a text", (p.returncode, p.stderr))
    return struct.unpack(f"<{len(p.stdout) // 4}I", p.stdout), time.time() - began


def main():
    objects = Path(sys.argv[1])
    count = int(sys.argv[2]) if sys.argv[2:] else 40
    r = random.Random(int(sys.argv[3]) if sys.argv[3:] else 1)
    pieces = total = 0
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        program = driver(objects, tmp)
        for k in range(count):
            letters = (b"ab", b"abc", b"abcd", b"abcdefghijklmnopqrstuvwxyz")[k % 4]
            tokens, merges = vocabulary(r, letters, r.choice((3, 10, 60, 400, 2000)), k % 3 != 2)
            written(tmp / "v.gguf", tokens, merges)
            some = [text(r, letters, n) for n in (2, 3, 4, 5, 6, 7, 8, 9, *(r.randint(2, 60) for _ in range(60)), *(r.randint(60, 4000) for _ in range(12)))]
            some += [bytes([letters[0]]) * n for n in (*range(2, 20), 255, 1024, 5001)]
            if k % 8 == 0:
                some += [text(r, letters, 8191), text(r, letters, 8192)]
            (tmp / "p").write_bytes(b"".join(struct.pack("<I", len(s)) + s for s in some) + bytes(4))
            p = subprocess.run([program, tmp / "v.gguf", tmp / "p"], capture_output=True, timeout=120 * SLOW)
            at = int(p.stdout.split()[0]) if p.stdout[:1].isdigit() else -1
            check(p.returncode == 0, f"vocabulary {k} ({len(merges)} merges over {letters.decode()})", (p.returncode, p.stdout, p.stderr, some[at][:200] if at >= 0 else ""))
            pieces, total = pieces + len(some), total + sum(map(len, some))
        # against the definition
        letters = b"abcdefghijklmnopqrstuvwxyz"
        tokens, merges = many_ranks(r)
        runs = [(b"a" * n, b"a" * n) for n in (1, 2, 4, 8, 16)]     # (a run is merged from its begin in one go)
        merges = runs + [m for m in merges if m not in runs]
        have = set(tokens)
        tokens += [a + b for a, b in runs if a + b not in have]
        written(tmp / "v.gguf", tokens, merges)
        place, ranks = {}, {}
        for i, t in enumerate(tokens):
            place.setdefault(t, i)
        for i, m in enumerate(merges):
            ranks.setdefault(m, i)
        raw = text(r, letters, 300000)
        got, _ = ids(program, tmp / "v.gguf", tmp / "t", raw, 10 * SLOW)
        want = tuple(place[s] for s in merged_fast(raw, ranks))
        check(got == want, "300,000 bytes, as the definition has it", next(((i, a, b) for i, (a, b) in enumerate(zip(got, want)) if a != b), (len(got), len(want))))
        # the time
        slowest = 0
        size = 4 << 20
        for what, raw in (("4 MiB of random letters", bytes(r.choices(letters, k=size))), ("4 MiB of one letter", b"a" * size), ("4 MiB of two letters", bytes(r.choices(b"ab", k=size)))):
            got, took = ids(program, tmp / "v.gguf", tmp / "t", raw, 6 * SLOW)
            check(b"".join(tokens[i] for i in got) == raw, f"{what}: the ids are the text", len(got))
            check(what != "4 MiB of one letter" or len(got) == size // 32, f"{what}: tokens of 32", len(got))
            check(took < 6 * SLOW, f"{what}: within {6 * SLOW:.0f} s", f"{took:.1f} s")
            slowest = max(slowest, took)
        # the memory
        def little():
            resource.setrlimit(resource.RLIMIT_AS, (300 * 10 ** 6, 300 * 10 ** 6))
        raw = b" ".join(bytes(r.choices(letters, k=8192)) for _ in range(1024))
        (tmp / "t").write_bytes(raw)
        p = subprocess.run([program, tmp / "v.gguf", tmp / "t", "text"], capture_output=True, timeout=60 * SLOW, preexec_fn=little)
        check(p.returncode == 0 and len(p.stdout) > 4 * len(raw) // 5, "1,024 pieces in 300 MB", (p.returncode, len(p.stdout), p.stderr))
        (tmp / "t").write_bytes(b"ab" * (8 << 20))
        p = subprocess.run([program, tmp / "v.gguf", tmp / "t", "text"], capture_output=True, timeout=60 * SLOW, preexec_fn=little)
        check(p.returncode == 1 and b"out of memory" in p.stderr, "a piece of 16 MiB in 300 MB", (p.returncode, p.stderr))
    if FAILED:
        sys.exit(f"T-LONG: {len(FAILED)} failed")
    print(f"T-LONG: {pieces} pieces of {total} bytes in {count} vocabularies: the ids of both ways are the same; 300,000 bytes as the definition has them; "
          f"4 MiB in {slowest:.1f} s at most; 1,024 pieces give their memory back")


if __name__ == "__main__":
    main()
