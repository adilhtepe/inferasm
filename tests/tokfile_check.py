#!/usr/bin/env python3
"""T-TOKFILE: `inferasm tokenize` on a vocabulary written here, against a tokenizer in Python.

T-TOK compares the tokenizer with llama.cpp on the vocabulary of the model; it needs the
model and a llama.cpp tree. This check needs neither. It writes a GGUF file that holds
only a tokenizer: the 256 bytes in the GPT-2 byte-to-character encoding, in a shuffled
order; the tokens of 400 merges learned here from a fixed text, without every seventh
(such a symbol is written as its bytes); whole words and runs
that no merge makes; the contractions; runs of digits, which the pre-tokenizer never
makes; a token that repeats the bytes of an earlier one; tokens of characters the
encoding does not use, and with a sequence of it that is cut short; a token longer than
the engine's symbol table; and the merge list, with a line that is no merge and a merge
that is listed twice. Tokens and merges are chosen so that they share a slot of the
engine's hash tables: two that are both in the table, for each way two entries can
differ, and one that is not there beside one that is, with its length and its first and
last byte (see `main`).  And for each byte of a token of six and of each part of a merge one key
that is not there and differs in that byte alone from one that is: between the slots of the two
there is no gap, so the search for the one goes past the other.

The tables of the engine hold 524,288 tokens, as many merges and 64 MiB of their bytes: files with
exactly so many are read, and with one more of each refused (`limits`).

Every text that is UTF-8 is tokenized by each binary and by `encode` below, which is
written from the expression of the pre-tokenizer and the definition of byte-level BPE
(merge the leftmost pair of the lowest rank, again and again), not from the engine's
code. One thing in it is the engine's own rule: a piece that is a token is taken whole.
A piece of any length is merged as one: of more than BPE_MAX bytes the engine does it in
another way (src/zzlong.s; more of it in T-LONG), and the texts go up to the longest
argument the system passes (131,071 bytes), with merges over that byte. The classes of characters
are those of src/unitab.inc; for the characters of the texts their letter, mark and
number bits must agree with the Unicode database of Python, and above ASCII their
whitespace bit with `str.isspace`.  The whole table is compared with that database too: with one of
its own version, 16.0.0, it must be what tests/gen_unitab.py writes, to the byte; with an older one
the class of each character that one knows must be the same.

A symbol that is no token is written as its bytes, so a vocabulary without a token for
one of the bytes would lose input: the same file without the tab, the line feed, the carriage return,
the blank or `~`, and without one of six bytes at the edges of what UTF-8 has must stop each binary with
its message and status 1. Without the bytes that no character of Unicode has and without the other
control characters, as in the files of Granite, SmolLM2 and Falcon 3, it is read; a text with one of them loses it.

Texts that are no UTF-8 have no such reference: the binaries are compared with each
other, and the outputs of all texts with a checksum. `--bits <sha256>` asks for the
outputs with that checksum, the one recorded for the x86 engine (the Makefile passes it
always, so one binary alone is held to it too); TOKFILE_BITS=1 prints it. No model needed.

Usage: tokfile_check.py [--bits <sha256>] <inferasm> [<inferasm> ...]
"""
import hashlib
import heapq
import itertools
import os
import re
import struct
import subprocess
import sys
import tempfile
import unicodedata
from pathlib import Path

import gen_unitab

HERE = Path(__file__).resolve().parent
SLOW = 1500                 # bytes of the longest piece merged by the definition as it stands
BPE_MAX = 8192              # bytes of a piece that bpe_piece merges: a longer one is merged in another way
NO_BYTE = b"has no token for one of the 256 bytes"
MISSED = (9, 10, 13, 32, ord("~"), 0x80, 0xbf, 0xc2, 0xf0, 0xf3, 0xf4)    # left out one at a time
NO_TEXT = {0xc0, 0xc1, 0xf1, 0xf2, *range(0xf5, 0x100), *(set(range(32)) - {9, 10, 13})}      # bytes that no character of Unicode has, and the control characters that a file may lack


def lcg(seed):
    """Numbers below 2^31, the same on every machine and version of Python."""
    while True:
        seed = (seed * 6364136223846793005 + 1442695040888963407) % (1 << 64)
        yield seed >> 33


def classes():
    """ascii_cls and uni_rng of src/unitab.inc: bits 1 letter, 2 mark, 4 number,
    8 whitespace, 16 CR / LF."""
    ascii_cls, ranges, where = [], [], None
    for line in (HERE.parent / "src" / "unitab.inc").read_text().splitlines():
        line = line.strip()
        if line.endswith(":"):
            where = line[:-1]
        elif line.startswith(".byte") and where == "ascii_cls":
            ascii_cls += [int(v) for v in line[5:].split(",")]
        elif line.startswith(".long") and where == "uni_rng":
            ranges.append(tuple(int(v) for v in line[5:].split(",")))
    assert len(ascii_cls) == 128 and len(ranges) > 1000
    return ascii_cls, ranges


ASCII_CLS, RANGES = classes()


def whole_table():
    """src/unitab.inc against the Unicode database of this Python -> what was compared."""
    mine = tuple(map(int, unicodedata.unidata_version.split(".")))
    its = tuple(map(int, gen_unitab.VERSION.split(".")))
    if mine == its:
        assert gen_unitab.table() == (HERE.parent / "src" / "unitab.inc").read_text(), "src/unitab.inc is not what tests/gen_unitab.py writes"
        return "the table of the classes is that of Unicode 16.0.0"
    # (a newer one has characters the table does not know; an older one does not have all that are in it)
    known = [c for c in range(0x110000) if (cls(c) if mine > its else unicodedata.category(chr(c)) != "Cn")]
    wrong = [c for c in known if cls(c) != gen_unitab.char_class(c)]
    assert not wrong, f"{len(wrong)} characters have another class in src/unitab.inc than in Unicode {unicodedata.unidata_version}, the first is U+{wrong[0]:04X}"
    return (f"the classes of {len(known):,} characters are those of Unicode {unicodedata.unidata_version}"
            + (" (those the table has; whether it lacks one only 16.0.0 or an older one shows)" if mine > its else ""))


def cls(cp):
    if cp < 128:
        return ASCII_CLS[cp]
    lo, hi = 0, len(RANGES)
    while lo < hi:
        mid = (lo + hi) // 2
        if cp < RANGES[mid][0]:
            hi = mid
        elif cp <= RANGES[mid][1]:
            return RANGES[mid][2]
        else:
            lo = mid + 1
    return 0


def code(ch, kind="qwen4"):
    """One character for the expression below: ASCII letters, ', blank, CR and LF as they
    are; another letter a, a mark \\x01, a number 0, other whitespace a tab, the rest #.
    kind: the tokenizer; a mark is of the rest for all but "qwen4", "qwen35" and "tekken",
    for which a letter that is not of ASCII is \\x02 and a slash stands for itself."""
    c = cls(ord(ch))
    if kind == "tekken" and (ch == "/" or c & 3 and ord(ch) >= 128):
        return ch if ch == "/" else "\x02" if c & 1 else "\x01"
    if ch in "' \r\n":
        return ch
    assert not c & 16, ch
    if c & 8:
        return "\t"
    if c & 1:
        return ch if ord(ch) < 128 else "a"
    if c & 2:
        return "\x01" if kind in ("qwen4", "qwen35") else "#"
    if c & 4:
        return "0"
    return "#"


# 'x contractions | [^\r\n L N]? [L M]+ | N | " "? [^ \s L M N]+ [\r\n]* |
# \s* [\r\n]+ | \s+ (?!\S) | \s+ ; and any character that none of them takes
PIECE = re.compile(r"'[sS]|'[tT]|'[rR][eE]|'[vV][eE]|'[mM]|'[lL][lL]|'[dD]"
                   r"|[^\r\nA-Za-z0]?[A-Za-z\x01]+|0| ?[^\sA-Za-z\x010]+[\r\n]*"
                   r"|\s*[\r\n]+|\s+(?!\S)|\s+|.", re.S)
PIECE_LLAMA = re.compile(PIECE.pattern.replace("|0|", "|0{1,3}|"), re.S)     # "llama-bpe": up to three numbers
assert PIECE_LLAMA.pattern != PIECE.pattern
# "refact": cut before and behind every number, then what lies between by the expression of GPT-2
PIECE_GPT2 = re.compile(r"'s|'t|'re|'ve|'m|'ll|'d| ?[A-Za-z]+| ?0+| ?[^\sA-Za-z0]+|\s+(?!\S)|\s+")     # (alone it is "granite-docling")
# "tekken" (Mistral), in the order of llama.cpp's expression: a small letter does not go before a capital one
# of ASCII, all other letters and the marks go with both; numbers one by one; slashes with the line feeds.
TEKKEN = (r"[^\r\nA-Za-z\x020]?[A-Z\x01\x02]*[a-z\x01\x02]+", r"[^\r\nA-Za-z\x020]?[A-Z\x01\x02]+[a-z\x01\x02]*", "0",
          r" ?[^\sA-Za-z\x020]+[\r\n/]*", r"\s*[\r\n]+", r"\s+(?!\S)", r"\s+")
PIECE_TEKKEN = re.compile("|".join(TEKKEN))
# "seed-coder": as "qwen2", but the line feeds behind other characters are a piece of their own
PIECE_SEED = re.compile(PIECE.pattern.replace("\\x010]+[\\r\\n]*", "\\x010]+"), re.S)
assert PIECE_SEED.pattern != PIECE.pattern
SAME = {"dbrx": "smaug-bpe", "pixtral": "tekken", "smollm": "refact", "llama3": "llama-bpe", "llama-v3": "llama-bpe", "gpt-2": "granite-docling",
        "trillion": "granite-docling", "megrez": "qwen2", "deepseek-r1-qwen": "qwen2"}       # (one tokenizer under two names and more)
# "minicpm5": cut before and behind every one to three numbers, then what lies between by the expression of "qwen2"


def pieces(text, kind="qwen4", expression=None):
    kind = SAME.get(kind, kind)
    coded, at, out = "".join(code(ch, kind) for ch in text), 0, []
    if kind == "refact":
        for part in re.split("(0)", coded):
            for piece in ["0"] if part == "0" else PIECE_GPT2.findall(part):
                out.append(text[at:at + len(piece)].encode())
                at += len(piece)
        assert at == len(text)
        return out
    if kind == "minicpm5":
        for part in re.split("(0{1,3})", coded):
            for piece in [part] if part[:1] == "0" else PIECE.findall(part):
                out.append(text[at:at + len(piece)].encode())
                at += len(piece)
        assert at == len(text)
        return out
    if kind == "falcon3":       # "llama-bpe", with a tab by itself
        while at < len(text):
            end = at + 1 if text[at] == "\t" else PIECE_LLAMA.match(coded, at).end()
            out.append(text[at:end].encode())
            at = end
        return out
    expression = expression or {"llama-bpe": PIECE_LLAMA, "smaug-bpe": PIECE_LLAMA, "granite-docling": PIECE_GPT2,
                                "tekken": PIECE_TEKKEN, "seed-coder": PIECE_SEED}.get(kind, PIECE)
    while at < len(text):
        end = expression.match(coded, at).end()
        out.append(text[at:end].encode())
        at = end
    return out


def merged(part, ranks):
    """The definition as it stands: the leftmost pair of the lowest rank, again and again."""
    syms = [bytes([b]) for b in part]
    while True:
        best = None
        for i in range(len(syms) - 1):
            r = ranks.get((syms[i], syms[i + 1]))
            if r is not None and (best is None or r < best[0]):
                best = (r, i)
        if best is None:
            return syms
        syms[best[1]:best[1] + 2] = [syms[best[1]] + syms[best[1] + 1]]


def merged_fast(part, ranks):
    """The same for a long piece: the pairs in a heap by rank, then by place.  A pair
    that is taken out is merged if its two symbols still stand side by side."""
    n = len(part)
    syms = [bytes([b]) for b in part]           # by the place of the first byte; None once taken in
    after, before = list(range(1, n + 1)), list(range(-1, n - 1))
    heap = [(r, i) for i in range(n - 1) if (r := ranks.get((syms[i], syms[i + 1]))) is not None]
    heapq.heapify(heap)
    while heap:
        rank, i = heapq.heappop(heap)
        if syms[i] is None or after[i] == n or ranks.get((syms[i], syms[after[i]])) != rank:
            continue
        j = after[i]
        syms[i], syms[j], after[i] = syms[i] + syms[j], None, after[j]
        if after[i] < n:
            before[after[i]] = i
            if (r := ranks.get((syms[i], syms[after[i]]))) is not None:
                heapq.heappush(heap, (r, i))
        if before[i] >= 0 and (r := ranks.get((syms[before[i]], syms[i]))) is not None:
            heapq.heappush(heap, (r, before[i]))
    return [sym for sym in syms if sym is not None]


WHOLE = "qwen4", "llama-bpe", "tekken", "pixtral", "minicpm5", "falcon3", "llama3", "llama-v3"


MERGED = {}                 # by the table of merges: that table, its length when it was first used, piece -> symbols


def bpe(piece, tokens, ranks, kind="qwen4", marks=()):
    if piece in tokens and kind in WHOLE and piece not in marks:    # the rule of these: it is not merged
        return [tokens[piece]]
    # (the same pieces come with every kind: what they are merged to hangs on the merges alone)
    known = MERGED.setdefault(id(ranks), (ranks, len(ranks), {}))
    assert known[0] is ranks and known[1] == len(ranks)
    if piece not in known[2]:
        known[2][piece] = merged_fast(piece, ranks)
        if len(piece) <= SLOW:
            assert known[2][piece] == merged(piece, ranks), piece
    syms = known[2][piece]
    out = []
    for sym in syms:
        if sym in tokens:
            out.append(tokens[sym])
        else:               # not a token: its bytes one by one (every byte is a token)
            out += [tokens[bytes([b])] for b in sym if b not in NO_TEXT or bytes([b]) in tokens]
    return out


def encode(text, tokens, ranks, kind="qwen4", expression=None, marks=()):
    return [i for piece in pieces(text, kind, expression) for i in bpe(piece, tokens, ranks, kind, marks)]


# The byte-to-character encoding of GPT-2: the printable bytes are their own code points,
# the others 256, 257, ... in their order.
OWN = list(range(33, 127)) + list(range(161, 173)) + list(range(174, 256))
OTHER = [b for b in range(256) if b not in OWN]
CHAR = {b: chr(b) for b in OWN} | {b: chr(256 + n) for n, b in enumerate(OTHER)}


def mapped(raw):
    return "".join(CHAR[b] for b in raw).encode()


def learn(corpus, count):
    """`count` merges of byte-level BPE on the pieces of a text: the most frequent pair,
    of equal ones the smallest, again and again."""
    words = {}
    for piece in pieces(corpus):
        key = tuple(bytes([b]) for b in piece)
        words[key] = words.get(key, 0) + 1
    merges = []
    while len(merges) < count:
        pairs = {}
        for word, n in words.items():
            for pair in zip(word, word[1:]):
                pairs[pair] = pairs.get(pair, 0) + n
        if not pairs:
            break
        top = max(pairs.values())
        left, right = min(p for p, n in pairs.items() if n == top)
        merges.append((left, right))
        new = {}
        for word, n in words.items():
            out, i = [], 0
            while i < len(word):
                if i + 1 < len(word) and word[i] == left and word[i + 1] == right:
                    out.append(left + right)
                    i += 2
                else:
                    out.append(word[i])
                    i += 1
            new[tuple(out)] = new.get(tuple(out), 0) + n
        words = new
    return merges


def fnv(raw, h=0xcbf29ce484222325):
    for b in raw:
        h = ((h ^ b) * 1099511628211) % (1 << 64)
    return h


def token_slot(raw):
    """Where the engine's table of tokens looks first for these bytes (tok_find)."""
    return fnv(raw) & 0xfffff


def merge_slot(left, right):
    """Where its table of merges looks first for this pair (mrg_hash)."""
    return fnv(right, ((fnv(left) ^ 0x1ff) * 1099511628211) % (1 << 64)) & 0xfffff


def collision(keys, slot):
    """The first two of `keys` that share a slot: the second is stored one place on."""
    seen = {}
    for key in keys:
        at = slot(key)
        if at in seen:
            return seen[at], key
        seen[at] = key
    raise AssertionError("no two keys share a slot")


WIDTH, BASE = 4096, 0x40000     # the slots of such a stretch: so many, from there on


def near(h, last=94):
    """Two characters that take a key with the hash h so far into the stretch."""
    for a in range(33, 127):
        g = ((h ^ a) * 1099511628211) % (1 << 64)
        hits = [b for b in range(33, 127) if BASE <= (((g ^ b) * 1099511628211) & 0xfffff) < BASE + WIDTH]
        yield from (bytes((a, b)) for b in hits[:last])


def gapless(keys, slot, before):
    """Keys that fill a stretch of a table of the engine without a gap, behind the keys `before` -> these keys, the first and
    the last slot of the stretch."""
    near, base, width = list(itertools.islice(keys, WIDTH * 5 // 4)), BASE, WIDTH
    taken = set()
    for key in [*before, *near]:                            # as the engine stores them: in the first free slot
        at = slot(key)
        while at in taken:
            at = (at + 1) & 0xfffff
        taken.add(at)
    end = base + width - 1
    assert end in taken
    first = end
    while first - 1 in taken:
        first -= 1
    while end + 1 in taken:
        end += 1
    assert end - first > width // 2
    return near, first, end


def at_end(prefixes, state, alphabet):
    """Keys that the engine looks for first in the last slot of a table, from their beginnings and the hash of these: with
    (h ^ c) * prime = 0xfffff in the lower 20 bits only one c is left.  All but the first stored go on at the front of the table."""
    wanted = (0xfffff * pow(1099511628211, -1, 1 << 20)) & 0xfffff
    for prefix in prefixes:
        c = (state(prefix) ^ wanted) & 0xfffff
        if c < 128 and chr(c) in alphabet:
            yield prefix + bytes([c])


def one_apart(make, slot, first, end, seed, length, alphabet, fits=lambda text: True):
    """For each byte of a key two keys that differ in it alone, both with a slot in the stretch: the first comes before.
    The search for it, when it is not in the table, goes past all that lies behind, the second too.  The first fits()."""
    numbers, out = lcg(seed), []
    for place in range(length):
        for _ in range(100000):
            text = bytearray(ord(alphabet[next(numbers) % len(alphabet)]) for _ in range(length))
            near = []
            for c in alphabet.encode():
                text[place] = c
                if first <= (at := slot(make(bytes(text)))) <= end:
                    near.append((at, bytes(text)))
            if len(near) > 1 and fits(min(near)[1]):
                out.append((make(min(near)[1]), make(max(near)[1])))
                break
        else:
            raise AssertionError(f"no two keys that differ in byte {place} alone")
    return out


def limits(binaries, tmp):
    """The tables full to the last token, merge and byte, and one more of each -> what is wrong."""
    wrong, path, full, pool = [], Path(tmp) / "limits.gguf", 1 << 19, 64 << 20
    singles = [bytes([b]) for b in range(256)]
    few, pair = [mapped(t) for t in singles] + [b"qz"], b"q z"
    used = 256 + len(b"qz")
    filled = [b"\x05%x" % n for n in range(full)]
    many = few + filled[:full - len(few) - 1] + [b"zlast"]
    pairs = [t + b" y" for t in filled[:full - 1]] + [pair]
    # (tokens, merges, is it read?): a number stands for a string of so many bytes 0, or of as many with a blank before the last
    for what, tokens, merges, read in (
            ("524,288 tokens and merges", many, pairs, True), ("a token more", many + [b"more"], [pair], False),
            ("a merge more", few, [b"\x05 y"] + pairs, False),
            ("tokens up to the last byte", few + [pool - used], [b""], True), ("a byte more of tokens", few + [pool - used + 1], [], False),
            # (without a merge, whose bound would refuse the file too; a merge is stored without its blank, and has to fit with it)
            ("merges up to the last byte", few, [pool - used - 2, pair], True), ("a byte more of merges", few, [pool - used - 1, pair], False)):
        with open(path, "wb") as f:                         # (what is 0 is not written: the file has holes)
            f.write(struct.pack("<4sIQQ", b"GGUF", 3, 0, 2))
            for key, items in ((b"tokenizer.ggml.tokens", tokens), (b"tokenizer.ggml.merges", merges)):
                f.write(string(key) + struct.pack("<IIQ", 9, 8, len(items)))
                start = 0
                for n, item in enumerate(items):
                    if isinstance(item, int):
                        f.write(b"".join(map(string, items[start:n])) + struct.pack("<Q", item))
                        f.seek(item - 2, 1)
                        f.write(b" \0" if items is merges else b"\0\0")
                        start = n + 1
                f.write(b"".join(map(string, items[start:])))
            f.write(bytes(-f.tell() % 32))
        known = {b"\n": 10, b"qz": 256, b"q": ord("q"), b"z": ord("z"), b"zlast": len(tokens) - 1}
        want = [known[b"qz"]] * (pair in merges) or [known[b"q"], known[b"z"]]
        # (the line feed before it: a piece that is a token is taken whole, and `qzqz` is none)
        want = [*want, *want, known[b"\n"], *([known[b"zlast"]] if tokens is many else [ord(c) for c in "zlast"])]
        for binary in binaries:
            try:
                run = subprocess.run([binary, "-t", "1", "tokenize", b"qzqz\nzlast", str(path)], capture_output=True, timeout=120)
            except subprocess.TimeoutExpired:
                wrong.append(f"{binary}: {what}: no end after 120 s")
                continue
            got = [int(v) for v in run.stdout.split()] if run.returncode == 0 else None
            if (got != want) if read else (run.returncode != 1 or b"larger than the tables" not in run.stderr):
                wrong.append(f"{binary}: {what}: status {run.returncode}, {got} {run.stderr[-100:]!r}, expected {want if read else 'the message'}")
    path.unlink()
    return wrong


def string(raw):
    return struct.pack("<Q", len(raw)) + raw


def strings(key, items):
    return string(key.encode()) + struct.pack("<IIQ", 9, 8, len(items)) + b"".join(string(i) for i in items)


def letters(seed, count, alphabet="abcdefghijklmnopqrstuvwxyz"):
    numbers = lcg(seed)
    return "".join(alphabet[next(numbers) % len(alphabet)] for _ in range(count))


CORPUS = (
    "The capital of France is Paris. The tokenizer of the engine reads the vocabulary of "
    "the model file and the list of merges; international internationalization, "
    "tokenization, organization. I'm sure they'll say it's fine; we've done it, I'd say. "
    "Merhaba dünya! Bugün hava çok güzel, değil mi? İstanbul'un çok güzel köşeleri; "
    "öğrenciler çalışıyorlar. def f(x):\n    return x**2 + 3.14159  # comment\n\n"
    "12345 67.89 1,000,000 3e10 0x1F 2026-12-07T19:44:00Z https://example.com/path?q=1 "
    "你好世界 こんにちは 안녕하세요 the the the and and of of to to in in is is that that "
    + " ".join(letters(7 + n, 3 + n % 9) for n in range(120))
)
# (text, why) ; bytes where the text is no UTF-8
TEXTS = [
    "The capital of France is",
    "Merhaba dünya! Bugün hava çok güzel, değil mi? Şişli'de ığdır ağacı gördüm.",
    "I'm sure they'll say it's fine; we've done it, I'd say. DON'T! He'S 'Re 'LL 'Ve 'x '",
    # a contraction between letters: only the first alternative makes it a piece (after
    # a blank the blank takes the apostrophe, and before a blank the second alternative
    # gives the same piece)
    "they'llbe it'sa I'dx we'veen I'mok can'tx you'rex DON'Tx YOU'REx he'Sx I'Vex he'lLy it'Mx it'Dx he'LLx "
    "we'rEx I'vEx we'Rex I'VEx he'Llx it'lx it'rx it'vx we'rax I'vax he'lax it'ex x'sx's'tx'll'l "
    "'tis 'REx 'lLy x'Sx'Tx'Mx'Dx'RE'Re'rE'VE'Ve'vE'LL'lL'Ll'm'd't he'lex we'rlx I'vlx we'rrx I'vvx he'lsx",
    "it's", "it'r", "it'l", "'v", "'re", "'l", "'lL", "''s''", "'rex", "'Vex", "'LLx",
    # numbers: one character each, though runs of them are tokens and merges here
    "12345 123 12 1,2 1234512 \u0663\u0663\u0663 \u0663\u0663 x\u00b2\u00b2",
    # a mark ends a run of other characters (one such character before it is taken into
    # its word by the second alternative)
    "a##\u0301b ##\u0301 #\u0301 ###\u0301\u0301x",
    # a number of two, three and four bytes with a contraction after it; two to five
    # CR / LF after a run of other characters, and a CR alone
    "\uff11's3\u00b2'llx\u00b2'd", "\U0001d7d9's", "x:\n\ny", "!!\n\n\n", "x;\r\n\r\n\ny", "!!\n\n\n\n",
    "!!\n\n\n\n\n", "x;\r\ny x;\ry",
    # a character of two, three and four bytes that ends the text and decides the piece
    "x\u00e9", "x\u4f60", "x\U00010348",
    # tokens of characters that the encoding does not use, of three and of two bytes
    # (the first is the last token of the file); the last merge of the list; a piece
    # that is a token, longer than bpe_piece merges
    "a\n\u20acuro", "a\n\u015fu \u015fu\u015fu", "a\n\u0e01\u0e32", "ZZZ ZZZZZ", "w" * (BPE_MAX + 4),
    # no contractions either
    "I'vrx he'ldx we'rvx",
    "def f(x):\n    return x**2 + 3.14159  # comment\n\n\nclass A:\n\tpass\n",
    "  leading spaces and   multiple   spaces  ",
    "tabs\tand\r\nwindows\r\n\r\nnewlines \n \n  \n",
    "12345 67.89 1,000,000 3e10 0x1F 2026-12-07T19:44:00Z",
    "emoji 😀🎉 and CJK 你好世界 こんにちは 안녕하세요 mixed العربية עברית",
    "==========----------__________##########!!!!!!!!!!??????????",
    "https://example.com/path?query=1&x=y#frag user@example.com C:\\dir\\file.txt",
    "e\u0301 combining a\u0308\u0304 marks; x\u00b2 \u00bd \u2167 \u0663 superscript and numerals \u0301\u0308 alone",
    "{\"json\": [1, 2.5, true, null], \"nested\": {\"k\": \"v\\n\"}}",
    "a", " ", "\n", "word'", "'", "end with space ", "~", "a~b ~~ ~",
    "\u00a0nbsp\u2003em\u3000ideographic \u2028 \u0085x",
    "x" * 300 + " " + "ab" * 200,
    "İstanbul'un ÇOK güzel KÖŞELERİ; öğrenciler, çalışıyorlar... %50 & 3<4 > 2",
    "<not_a_token> <|fake|> </s> [INST] <tool_call_like>",
    "international tokenizer Unbroken internationalization the of and €uro €",
    " ".join(letters(100 + n, n) for n in range(23, 97)),
    " ".join("a" * n + "bc" * (65 - n) for n in range(1, 65)),
    "".join(w for i in range(120) for w in ("international", "ization", "Straße", "ğüşiöç", "tokenizer", "Unbroken")[i % 6:i % 6 + 1]),
    # long pieces without a break: the merge loop works in passes per rank
    "a" * 5000,
    "ab" * 2000 + "abc" * 1500 + "x",
    letters(3, 6000),
    "".join(chr(0x4e00 + (i * 37) % 2000) for i in range(2500)),
    letters(4, 16384),
    "x" * 65536,
    "x" * 70000 + " tail",
    letters(5, 66000, "abcdefgh") + " end",
    # 65,553 bytes without a break: the 65,536th byte is the first of a character, whose
    # first two bytes are a merge, and a merge goes over the end of the last such character
    "\ud55c" * 21846 + "\uae00" * 5,
    "\ud55c" * 21845 + "\uae00" * 5,
    # pieces beyond the engine's own tables: by one byte; close to the longest argument
    # the system passes; and between short pieces, which are merged in the engine's own
    # tables before and after it
    "ab" * 32768 + "c",
    letters(6, 131000, "abcdefgh"),
    "the tokenizer " + letters(8, 70000, "etaoinsh") + " of the international tokenizer I'm",
    # malformed UTF-8: a character of no class each
    b"abc\xff\xfe def \xc3 \xe4\xbd tail\xc0\x80x \xf0\x9f\x98 \xed\xa0\x80 \xf8\x88\x80\x80\x80z\xe4",
    b"\x80\x81 caf\xc3\xa9 \xc3\xa9\xc3 \xe2\x82 \xf4\x90\x80\x80 ok\xc2",
    # the tokens of ODD below: a continuation byte is no lead; a lead above F7 is read as
    # one of four bytes (here a letter); a vocabulary string with a sequence cut short
    b"x\x83\x81x\nx\xf8\x88\x80\x80x\na#\xc4b a#\xc4!b x\x83\x81x x\xf8\x88\x80\x80x a#\xc4",
    # more of them: sequences of the right form that UTF-8 does not allow are one
    # character, of the class of their value (none below U+0085, so an overlong `A` is
    # no letter): an overlong A, a surrogate, an overlong e-acute, U+110000
    b"\xc1\x81x\n\xed\xa0\x80x\nx\xe0\x83\xa9x\n\xf4\x90\x80\x80x\n#\xc1\x81x\n\xc1\x81x",
    # and: a first byte C0, a low surrogate, a first byte F5, overlong forms of `A` of
    # three and four bytes (no letters)
    b"\xc0\x81x\n\xed\xb0\x80x\n\xf5\x80\x80\x80x\n#\xe0\x81\x81x\n#\xf0\x80\x81\x81x\n\xc0\x81x",
]
# Tokens that only bytes which are no UTF-8 can make (raw bytes, as the text holds them).
ODD = [b"x\x83\x81x", b"x\xf8\x88\x80\x80x", b"\xc1\x81x", b"\xed\xa0\x80x", b"x\xe0\x83\xa9x", b"\xf4\x90\x80\x80x",
       b"#\xc1\x81x", b"\xc0\x81x", b"\xed\xb0\x80x", b"\xf5\x80\x80\x80x", b"#\xe0\x81\x81x", b"#\xf0\x80\x81\x81x"]
# Vocabulary strings with a two-byte sequence of the encoding cut short, at the end of the
# string and before a byte that does not continue it: copied as they are.  The string
# after the first is 130 bytes long, so that the byte after its end continues a sequence.
CUT = [b"#\xc4", b"=" * 130, b"#\xc4!"]
CONTRACTIONS = ["'s", "'S", "'t", "'T", "'m", "'M", "'d", "'D", "'re", "'RE", "'Re", "'rE", "'ve", "'VE", "'Ve",
                "'vE", "'ll", "'LL", "'lL", "'Ll"]


def main():
    args, bits = sys.argv[1:], None
    if args[:1] == ["--bits"]:
        bits, args = args[1], args[2:]
    if not args:
        sys.exit(__doc__)
    print(f"T-TOKFILE: {whole_table()}", flush=True)
    merges = learn(CORPUS, 400)
    numbers = lcg(11)
    singles = [bytes([b]) for b in range(256)]
    for i in range(len(singles) - 1, 0, -1):       # a shuffled order of the ids
        j = next(numbers) % (i + 1)
        singles[i], singles[j] = singles[j], singles[i]
    made = [left + right for n, (left, right) in enumerate(merges) if n % 7 != 3]
    words = [b" international", b"tokenizer", b" Unbroken", b"==========----------__________##########!!!!!!!!!!??????????",
             b"\n\n\n", b" the", b"12", b"123", "\u0663\u0663".encode(), "\u00b2\u00b2".encode(), "##\u0301".encode()]
    words += [c.encode() for c in CONTRACTIONS]
    # no contractions: an apostrophe with the word after it is one piece
    words += [b"'lex", b"'rlx", b"'vlx", b"'rrx", b"'vvx", b"'lsx", b"'vrx", b"'ldx", b"'rvx", b";\r"]
    # Keys that share a slot of the engine's hash tables: the one stored second is found
    # only if the lookup goes past the first, whatever it is the two differ in.  A text
    # with its number in `must` has to give the tokens named there, one with its number
    # in `runs` those tokens one after the other.
    # One with its number in `never` must not give the tokens named there.
    abc, must, runs, never = "abcdefghijklmnopqrstuvwxyz", {}, {}, {}
    # Tokens: two of equal length, and a longer one stored before its beginning.
    twins = collision([(a + b + c + d).encode() for a in "qz" for b in abc for c in abc for d in abc], token_slot)
    longer = (b"ahyvb", b"ahyv")
    assert token_slot(longer[0]) == token_slot(longer[1])
    # A key that is not there, in the slot of one that is, of its length and with its
    # first and last byte: a lookup that compares none of the bytes, or only the first,
    # the last or both, finds it.  (One that compares any byte in which the two differ
    # does not.)  For the tokens two words, of which only the first is one;
    there, absent = collision([("v" + a + b + c + d + "x").encode() for a in abc for b in abc for c in abc for d in abc],
                              token_slot)
    # and a word that is not there and differs only in its first byte from one that is:
    # the two never have the same slot, but `nwiys` has the slot after that of `awiys`,
    # which `ceql` holds, so the lookup of `awiys` comes by it.
    passed_by = (b"ceql", b"nwiys", b"awiys")
    assert token_slot(passed_by[0]) == token_slot(passed_by[2]) == token_slot(passed_by[1]) - 1
    # Merges, each first in the list so that no learned merge takes its letters:
    # (Xyz, r) twice, with left parts of equal length and other bytes;
    pairs = collision([((a + b + c).encode(), d.encode()) for a in "QX" for b in abc for c in abc for d in abc],
                      lambda pair: merge_slot(*pair))
    front = []
    for left, _ in pairs:
        front += [(left[:1], left[1:2]), (left[:2], left[2:])]
    front += list(pairs)
    # (J, ABCD) twice, with the same left part and right parts of equal length (no two
    # of fewer letters share a slot);
    rights = collision(((b"J", (a + b + c + d).encode()) for a in "ABC" for b in "ABCDEF" for c in "ABCDEF" for d in "ABCDEF"),
                       lambda pair: merge_slot(*pair))
    for _, right in rights:
        front += [(right[:n], right[n:n + 1]) for n in (1, 2, 3)]
    front += list(rights)
    # (o, ddr) before (o, dd): the same left part, a longer right part that begins alike;
    # (hqz, mi) before (h, qz): a longer left part, and the same bytes where the two are
    # laid side by side.  A lookup of the second that does not compare lengths takes the
    # rank of the first, which is lower than that of (dd, q) and (qz, w) between them:
    # `oddq` is then odd + q for o + ddq, `hqzw` is hqz + w for h + qzw.  (hqz, mi) is
    # never merged: no text holds its letters, and its rank is below that of its part.
    assert merge_slot(b"o", b"ddr") == merge_slot(b"o", b"dd") and merge_slot(b"hqz", b"mi") == merge_slot(b"h", b"qz")
    front += [(b"d", b"d"), (b"dd", b"r"), (b"o", b"ddr"), (b"dd", b"q"), (b"o", b"dd"),
              (b"q", b"z"), (b"hqz", b"mi"), (b"qz", b"w"), (b"h", b"qz")]
    # (dd, q) once more: the first rank counts, or `oddq` were odd + q.
    front += [(b"dd", b"q")]
    # for the merges (VabcdO, Y) and (W, SabcdN), with a second left part and a second
    # right part of the same slot that have no merge.
    cap = "GHIKLMNOP"
    lefts = collision([(("V" + a + b + c + d + "O").encode(), b"Y") for a in cap for b in cap for c in cap for d in cap],
                      lambda pair: merge_slot(*pair))
    others = collision([(b"W", ("S" + a + b + c + d + "N").encode()) for a in cap for b in cap for c in cap for d in cap],
                       lambda pair: merge_slot(*pair))
    for part in [left for left, _ in lefts] + [right for _, right in others]:
        front += [(part[:n], part[n:n + 1]) for n in range(1, len(part))]
    front += [lefts[0], others[0]]
    # A run of digits is no piece, so these are never merged; and two merges inside and
    # over the end of the characters of the over-long text.
    front += [(b"1", b"2"), (b"12", b"3"), (b"\xed", b"\x95"), (b"\x9c", b"\xea")]
    # A letter with a mark behind it, for the kinds of tokenizers: one piece and so one token
    # for "qwen4", two pieces for the others.  (Behind the others, so that no id before them changes.)
    MARKED = "G\u0331"
    assert not any(MARKED[1] in t if isinstance(t, str) else MARKED[1].encode() in t for t in TEXTS)
    merges = merges + [(b"\xcc", b"\xb1"), (b"G", b"\xcc\xb1")]
    merges = front + merges + [(b"Z", b"Z")]        # the last line of the list
    made = [left + right for left, right in front] + made + [b"ZZ", b"w" * (BPE_MAX + 4)]
    joined = [left + right for left, right in pairs + rights]
    texts = TEXTS + ["\n".join(t.decode() for t in twins + twins[::-1] + longer + longer[::-1]) + " "
                     + " ".join(t.decode() for t in twins + longer),
                     # (not as pieces of their own: a piece that is a token is not merged)
                     "".join(k.decode() for k in joined + joined[::-1]) + " " + " ".join(k.decode() * 2 for k in joined),
                     "oddodd\noddq\noddroddr\nhqzhqz\nhqzw\noddqoddhqzwhqz",
                     # the bytes of a long piece after the BPE_MAX-th are a token: only a
                     # whole piece is taken as one, so these are merged with the rest
                     "y" * BPE_MAX + twins[1].decode(),
                     "\n".join(k.decode() for k in (there, absent, absent + there, (lefts[0][0] + b"Y") * 2,
                                                    lefts[1][0] + b"Y", (b"W" + others[0][1]) * 2, b"W" + others[1][1],
                                                    passed_by[2], passed_by[1], passed_by[0]))]
    must[len(TEXTS)] = twins + longer
    must[len(TEXTS) + 1] = tuple(joined)
    must[len(TEXTS) + 2] = (b"odd", b"ddq", b"oddr", b"hqz", b"qzw")
    never[len(TEXTS) + 3] = twins[1:]
    must[len(TEXTS) + 4] = (there, lefts[0][0] + b"Y", b"W" + others[0][1], passed_by[0], passed_by[1])
    must[TEXTS.index("a\n\u0e01\u0e32")] = ("\u0e01\u0e32".encode(),)
    must[TEXTS.index("x;\r\ny x;\ry")] = (b";\r",)
    must[TEXTS.index("ZZZ ZZZZZ")] = (b"ZZ",)
    must[TEXTS.index("a\n\u015fu \u015fu\u015fu")] = ("\u015fu".encode(),)
    must[TEXTS.index("a\n\u20acuro")] = ("\u20acuro".encode(),)
    runs[len(TEXTS) + 4] = (lefts[1], others[1])
    # Characters of two, three and four bytes of every class that has them, each with a
    # blank, a letter or a `#` beside it as a token: such a string is a piece, and then
    # that token, only for some classes of the character, so a character that is decoded
    # or classed wrongly shows in the ids.  The last two have no class, and would be
    # letters if the first byte of four gave fewer bits than it does.
    probes = "é\u0663\u0301\u00a0×你\u2167\u3000€\u0e31１😀\U0001d7d9\U00010348\U000e0100\U00044e00\U00104e00"
    beside = [form.format(c).encode() for c in probes for form in (" {}", "x{}", "{}x", "x{}x", "#{}")]
    texts += ["\n".join(b.decode() for b in beside), " ".join(b.decode() for b in beside) + probes]
    # Merges over the BPE_MAX-th byte of a piece: o + ddr with the `o` there, and d + d
    # with the first `d` there (then dd + q, which comes before o + dd).  A piece merged
    # in parts of BPE_MAX bytes gives ddr for the first and no ddq for the second.
    texts += ["y" * (BPE_MAX - 1) + "oddr", "y" * (BPE_MAX - 2) + "oddq" + "y" * 40000 + " oddr"]
    must[len(texts) - 2] = (b"oddr",)
    must[len(texts) - 1] = (b"ddq", b"oddr")
    never[len(texts) - 2] = (b"ddr",)
    # A search that leaves out any byte of a key, whichever: keys that differ in that byte alone have slots that lie apart,
    # so a stretch of the table is filled without a gap, and the search for the one that is not there comes past the other.
    # The merges: (left, right) of three bytes each, and the same six bytes divided in another place.
    merge_keys = ((left, two) for n in itertools.count() for left in [b"\x05%x" % n]
                  for two in near(((fnv(left) ^ 0x1ff) * 1099511628211) % (1 << 64)))
    # (The engine looks each token up before it stores it: no two of these begin with the same two bytes, or a search that
    # compares too little would take one for the other, leave it out and make a gap.)
    token_keys = (start + two for a in range(128, 256) for b in range(128, 256) for start in [bytes((a, b, 33 + b % 94))]
                  for two in itertools.islice(near(fnv(start), 1), 1))

    used = {t[i:i + 2] for left, right in merges for t in [left + right] for i in range(len(t) - 1)}

    def fits(text):
        """No two letters beside each other that are so in another key: no merge of one joins letters of another."""
        twos = [text[i:i + 2] for i in range(len(text) - 1)]
        if len(set(twos)) < len(twos) or not used.isdisjoint(twos):
            return False
        used.update(twos)
        return True

    capitals, half = "BCDFGHJKLMNPQRSTVW", lambda t: (t[:3], t[3:])
    stuffing, first, end = gapless(merge_keys, lambda pair: merge_slot(*pair), merges[:-1])
    apart = one_apart(half, lambda pair: merge_slot(*pair), first, end, 21, 6, capitals, fits)
    numbers6 = lcg(22)
    while True:
        t = bytes(ord(capitals[next(numbers6) % len(capitals)]) for _ in range(6))
        if first <= (at := merge_slot(*half(t))) <= end:
            other = [(t[:n], t[n:]) for n in (1, 2, 4, 5) if at <= merge_slot(t[:n], t[n:]) <= end]
            if other and fits(t):
                apart.append((half(t), other[0]))
                break
    # Three merges and three tokens whose first slot is the last one of the table.
    random5 = (bytes(ord(capitals[next(numbers6) % len(capitals)]) for _ in range(5)) for _ in itertools.count())
    wrapped = [half(t) for t in itertools.islice(
        filter(fits, at_end(random5, lambda t: fnv(t[3:], ((fnv(t[:3]) ^ 0x1ff) * 1099511628211) % (1 << 64)), capitals)), 3)]
    around = list(itertools.islice(at_end((("".join(c)).encode() for c in itertools.product(abc, repeat=4)), fnv, abc), 3))
    assert {merge_slot(*pair) for pair in wrapped} | {token_slot(t) for t in around} == {0xfffff}
    parts = list(dict.fromkeys(part for left, right in [pair for pair, _ in apart] + wrapped for part in (left, right)))
    building = [step for part in parts for step in ((part[:1], part[1:2]), (part[:2], part[2:]))]
    merges = merges[:-1] + building + stuffing + [pair for _, pair in apart] + wrapped + merges[-1:]
    raw = singles + made + words + list(twins) + list(longer) + [there, passed_by[0], passed_by[1]] + beside + ODD + around + [left + right for left, right in wrapped]
    file_tokens = [mapped(t) for t in raw]
    raw += CUT                                      # copied as they are
    file_tokens += CUT
    raw.append(b"tokenizer")                        # the bytes of an earlier token again
    file_tokens.append(mapped(b"tokenizer"))
    for word in ("\u015fu", "\u0e01\u0e32", "€uro"):   # characters the encoding does not use:
        raw.append(word.encode())                   # copied as they are
        file_tokens.append(word.encode())
    for word in (MARKED[1].encode(), MARKED.encode()):
        raw.append(word)
        file_tokens.append(mapped(word))
    # The tokens likewise, of six bytes and of eleven; and two more characters that are none (a first byte above F5).
    stuffing, first, end = gapless(token_keys, token_slot, dict.fromkeys(raw + parts))
    missing = one_apart(bytes, token_slot, first, end, 23, 6, abc) + one_apart(bytes, token_slot, first, end, 24, 11, abc)
    for word in parts + stuffing + [key for _, key in missing] + [b"\xf6\x80\x80\x80x", b"\xf7\xbf\xbf\xbfx"]:
        raw.append(word)
        file_tokens.append(mapped(word))
    tokens = {}
    for i, t in enumerate(raw):
        tokens.setdefault(t, i)
    texts += ["\n".join(t.decode() for t in around) + "\n" + "\n".join((left + right).decode() * 2 for left, right in wrapped),
              "\n".join(key.decode() for key, _ in missing), "\n".join((left + right).decode() for (left, right), _ in apart),
              "!!" + "\n" * 6, "x;" + "\n" * 8, "!!" + "\r\n" * 6 + "y", b"\xf6\x80\x80\x80x\n\xf7\xbf\xbf\xbfx"]
    assert not any(key in tokens for key, _ in missing) and not any(pair in merges or pair[0] + pair[1] in tokens for pair, _ in apart)
    assert all(pair in merges for _, pair in apart) and all(key in tokens for _, key in missing)
    must[len(texts) - 7] = around + [left + right for left, right in wrapped]
    runs[len(texts) - 5] = [pair for pair, _ in apart]      # each stays two tokens
    assert absent not in tokens and passed_by[2] not in tokens and lefts[1] not in merges and others[1] not in merges
    entries = list(merges)
    entries.insert(40, None)                        # a line that is no merge: skipped
    lines = [b"nospace" if e is None else mapped(e[0]) + b" " + mapped(e[1]) for e in entries]
    ranks = {}
    for n, e in enumerate(entries):
        if e is not None:
            ranks.setdefault(e, n)
    # the classes of the texts' characters against Python's Unicode database
    for text in texts:
        for ch in text if isinstance(text, str) else "":
            major = unicodedata.category(ch)[0]
            if major != "C" or ord(ch) < 128:
                want = {"L": 1, "M": 2, "N": 4}.get(major, 0)
                assert cls(ord(ch)) & 7 == want, f"U+{ord(ch):04X} is {major} for Python, class {cls(ord(ch))} in unitab.inc"
            if ord(ch) >= 128:
                assert bool(cls(ord(ch)) & 8) == ch.isspace(), f"U+{ord(ch):04X}: whitespace for one of Python and unitab.inc"
    assert all(n < len(texts) for n in list(must) + list(runs) + list(never))
    assert all(len(t.encode() if isinstance(t, str) else t) < 131072 for t in texts)    # MAX_ARG_STRLEN of Linux
    failures, referenced, outputs, refused = 0, 0, [], 0
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "tok.gguf"
        body = (struct.pack("<4sIQQ", b"GGUF", 3, 0, 2) + strings("tokenizer.ggml.tokens", file_tokens)
                + strings("tokenizer.ggml.merges", lines))
        path.write_bytes(body + bytes(-len(body) % 32))
        for n, text in enumerate(texts):
            data = text.encode() if isinstance(text, str) else text
            want = None
            if isinstance(text, str):
                want = encode(text, tokens, ranks)
                referenced += 1
                assert all(tokens[k] in want for k in must.get(n, ())), f"text {n} does not give the tokens it is for"
                assert not any(tokens[k] in want for k in never.get(n, ())), f"text {n} gives a token it must not"
                for run in runs.get(n, ()):
                    ids = [tokens[k] for k in run]
                    assert any(want[i:i + len(ids)] == ids for i in range(len(want))), f"text {n}: {run} do not meet"
            first = None
            for binary in args:
                label = f"{binary}: text {n} ({data[:30]!r}, {len(data)} bytes)"
                try:
                    run = subprocess.run([binary, "-t", "1", "tokenize", data, str(path)], capture_output=True, timeout=120)
                except subprocess.TimeoutExpired:
                    failures += 1
                    print(f"T-TOKFILE: {label}: no end after 120 s")
                    continue
                if run.returncode != 0:
                    failures += 1
                    print(f"T-TOKFILE: {label}: status {run.returncode} {run.stderr[-100:]!r}")
                    continue
                got = [int(v) for v in run.stdout.split()]
                if want is not None and got != want:
                    failures += 1
                    at = next((i for i, (a, b) in enumerate(zip(got, want)) if a != b), min(len(got), len(want)))
                    print(f"T-TOKFILE: {label}: {len(got)} ids, expected {len(want)}; first difference at {at}: "
                          f"{got[at:at + 6]} for {want[at:at + 6]}")
                if not got and want != []:
                    failures += 1
                    print(f"T-TOKFILE: {label}: no ids")
                if first is None:
                    first = run.stdout
                    outputs.append(run.stdout)
                elif run.stdout != first:
                    failures += 1
                    print(f"T-TOKFILE: {label}: not the ids of {args[0]}")
        for line in limits(args, tmp):
            failures += 1
            print(f"T-TOKFILE: {line}")
        # The same vocabulary in a file that names another tokenizer.  "qwen2" (the Qwen2 and Qwen3
        # files): a mark is no letter, and a piece that is a token is merged like any other.
        # "deepseek-r1-qwen" (DeepSeek-R1's distillations of Qwen): the same under another name.
        # "llama-bpe" (Llama 3): a mark is no letter, and up to three numbers are one piece.
        # "smaug-bpe" (SmolLM3): pieces as with "llama-bpe", merged as with "qwen2".
        # "refact" (Granite): pieces of its own, merged as with "qwen2".
        # "granite-docling" (Granite 4.2): the same without its cuts at every number.
        # "qwen35" (Qwen3.5): a mark is a letter, a piece that is a token is merged.
        # "tekken", "pixtral" (Mistral): pieces of its own (TEKKEN), and one that is a token is taken whole.
        # "minicpm5" (MiniCPM5): as "llama-bpe", with the text cut at the numbers first.
        # "seed-coder": as "qwen2", but a line feed behind other characters is no part of their piece.
        # "falcon3": as "llama-bpe", but a tab is a piece by itself.
        # The others are these under other names (SAME).
        # A token that the file calls a mark (3 control, 4 added) is not taken whole in a text.
        marked = f"{MARKED} x{MARKED}x {MARKED}{MARKED}"
        numbers = ("1 12 123 1234 12345 123456 1234567 x12y123z1234 -123.4567 \u00b2\u00b31 \u0661\u0662\u0663\u0664 "
                   "1\u03012345 12 345\n6789\t1\r\n\u216712\u216b\u00bd4 0")
        blanks = ["a  1  b \n\n1\n c\r\n\r\nd !  ! \t'S 'll 'LL x's!'t 're're'v 'l  'd\n 's\u00e9 \u00e9\u0301 e\u0301x \u3000\u3000z "
                  "\u3000 5 #  #\n\n\n#\n# \u4f60\u597d\uff011\uff01 '", "x'", "x'r", "x 'r", " ", "x \n", "x  ", "x  1234\n  1", "  5   67  a \n\n   89 \r\n 0 ", "x \u3000 1\t\t\u0663    12345"]
        kind_note = ""
        # Merges that make the contractions, behind the others: with them a piece that is a contraction gives
        # another token than an apostrophe and letters of their own.
        lines, ranks = list(lines), dict(ranks)
        for a, b in ((b"'", b"s"), (b"'", b"t"), (b"'", b"m"), (b"'", b"d"), (b"'", b"l"), (b"'l", b"l"), (b"'", b"r"), (b"'r", b"e"),
                     (b"'", b"v"), (b"'v", b"e"), (b"'", b"ll"), (b"'", b"re"), (b"'", b"ve")):
            assert (a, b) not in ranks
            ranks[a, b] = len(lines)
            lines.append(mapped(a) + b" " + mapped(b))
        # And merges over the places where "refact" cuts: two pieces that are taken for one give another
        # token.  The contractions in capitals, a blank before a digit, whitespace other than the blank before
        # a mark or a letter, and the parts of a whitespace character of three bytes; and a line feed behind
        # another character, where "seed-coder" cuts.
        file_tokens, raw, tokens = list(file_tokens), list(raw), dict(tokens)
        wide = "\u3000".encode()
        for a, b in ((b"'", b"S"), (b"'", b"T"), (b"'", b"M"), (b"'", b"D"), (b"L", b"L"), (b"R", b"E"), (b"V", b"E"),
                     (b"'", b"LL"), (b"'", b"RE"), (b"'", b"VE"), (b" ", b"1"), (b" ", b"\xc2"), (b" \xc2", b"\xb2"),
                     (b"\t", b"'"), (b"\t", b"a"), (b"\n", b" "), (b"!", b"\n"), (b"#", b"\r"), (wide[:1], wide[1:2]), (wide[:2], wide[2:])):
            if (a, b) not in ranks:
                ranks[a, b] = len(lines)
                lines.append(mapped(a) + b" " + mapped(b))
            if a + b not in tokens:
                tokens[a + b] = len(file_tokens)
                file_tokens.append(mapped(a + b))
                raw.append(a + b)
        cuts = [["x", "'", c] for c in ("S", "T", "M", "D", "LL", "RE", "VE")] + [
            ["x", " ", "1"], ["x", " ", "\u00b2"], ["x", "\t", "'"], ["x", "\t", "ab"], ["x", "\u3000", "\u3000", "z"]]
        for parts in cuts:
            text = "".join(parts)
            assert encode(text, tokens, ranks, "refact") == [i for p in parts for i in bpe(p.encode(), tokens, ranks, "refact")], text
            rest = "".join(parts[1:]).encode()                       # as one piece, or cut inside the second U+3000
            wrong = [rest] if parts[-1] != "z" else [wide + wide[:2], wide[2:], b"z"]
            assert encode(text, tokens, ranks, "refact") != [i for p in (b"x", *wrong) for i in bpe(p, tokens, ranks, "refact")], text
        blanks += ["".join(parts) for parts in cuts] + ["x\n 1\n  12 \n 3", "a !\n\n '\r\n  \n#x !\n", "#\r", " #\r\n!\n\u3000\n!!\n", "x\n \n", "!\u0301\r\n", "\u3000!\n"]
        # The pieces of "tekken", each text cut by hand.  Every two that meet are a token together, and so is every
        # piece, so a cut in another place gives other tokens.
        cases = [["a", "Bc"], ["ABc"], ["ab", "CDef", "GH"], ["a", "B"], ["a", "A"], ["a", "Z"], ["z", "I"], ["x", " Ab"], ["x", " AB"], [" ab", " Cd"], ["A\u00e9b"],
                 ["b\u00e9", "RIC"], ["\u00c9", "RIC"], ["\u00c9ric"], ["\u4e2d", "A"], ["\u4e2da"], ["A\u4e2d", "BC"], ["AB\u4e2d"],
                 ["A\u0331b"], ["\u0331", "A"], ["\u0331a"], ["#\u0331", "A"], ["#\u0331\u0331b"], ["##\u0331", "b"], [" \u0331", "B"],
                 ["#\u0331", "1"], ["\u0331", "1"], ["\n", "\u0331"], ["#Ab"], ["##", "Ab"], ["#a", "B"], ["\tab", "C"],
                 ["1", "2", "3"], ["x", " ", "1"], [" #//"], [" #\n/", "a"], ["#\n/\r/\n", "a"], ["#/\n", " #"], ["/\n/", "1"], ["\n", "/\n"],
                 [" \n", " a"], ["x", "  ", " a"], ["x", "  "], ["\n\n", "a"], ["x", " \r\n\n", "\t", " a"], ["a", "'S"],
                 ["a", "'s"], ["a", "\u3000", "1"], ["\u3000b"], ["#", " \u3000", " #"], ["\u00b2", "\u0663", "A"], ["\r", "a"], ["#\r", "a"]]
        together = {}
        for parts in cases:
            assert pieces("".join(parts), "tekken") == [p.encode() for p in parts], (parts, pieces("".join(parts), "tekken"))
            for t in parts + [a + b for a, b in zip(parts, parts[1:])]:
                if t.encode() not in tokens:
                    together.setdefault(t.encode())
        tekken_tokens = file_tokens + [mapped(t) for t in together]
        tekken = tokens | {t: len(file_tokens) + n for n, t in enumerate(together)}
        cased = ["".join(parts) for parts in cases]
        # Each of these expressions is wrong in one thing, and the texts show it.  (The small letters of the second
        # alternative are not among them: where one follows, the first alternative has taken it.)
        first, second, number, rest, lines_, before, blank = TEKKEN
        for wrong in ([PIECE.pattern.replace("A-Za-z", "A-Za-z\\x02")], [first.replace("A-Z\\x01\\x02]*", "A-Za-z\\x01\\x02]*"), *TEKKEN[1:]],
                      [first.replace("]*[a-z\\x01\\x02]", "]*[a-z]"), *TEKKEN[1:]], [first.replace("*[a-z\\x01", "*[a-z"), *TEKKEN[1:]],
                      [first[first.index("?") + 1:], *TEKKEN[1:]],
                      [first, second[second.index("?") + 1:], *TEKKEN[2:]], [first, second, "0+", *TEKKEN[3:]],
                      [first, second, number, rest.replace("/", ""), *TEKKEN[4:]], [first, second, number, rest[2:], *TEKKEN[4:]],
                      [first, second, number, rest.replace("0]", "0\\x01]"), *TEKKEN[4:]], [first, second, number, rest, before, lines_, blank],
                      [first, second, number, rest, lines_, blank]):
            wrong = re.compile("|".join(wrong) + "|.", re.S)
            assert any(encode(t, tekken, ranks, "tekken", wrong) != encode(t, tekken, ranks, "tekken") for t in cased), wrong.pattern
        for kind in ("qwen2", "deepseek-r1-qwen", "llama-bpe", "smaug-bpe", "refact", "granite-docling", "dbrx", "minicpm5", "seed-coder", "megrez", "falcon3", "llama3", "llama-v3", "smollm",
                     "gpt-2", "trillion", "qwen35", "tekken", "pixtral"):
            if kind == "tekken":
                file_tokens, raw, tokens, blanks = tekken_tokens, raw + list(together), tekken, blanks + cased
            body = (struct.pack("<4sIQQ", b"GGUF", 3, 0, 3) + strings("tokenizer.ggml.tokens", file_tokens)
                    + strings("tokenizer.ggml.merges", lines)
                    + string(b"tokenizer.ggml.pre") + struct.pack("<I", 8) + string(kind.encode()))
            path.write_bytes(body + bytes(-len(body) % 32))
            assert tokens[MARKED.encode()] in encode(marked, tokens, ranks)
            assert (tokens[MARKED.encode()] in encode(marked, tokens, ranks, kind)) == (kind in ("qwen35", "tekken", "pixtral"))
            other = 0
            for n, text in enumerate(texts + [marked, numbers, numbers[:-1] + "12", numbers[:-1] + "123", *blanks]):
                if not isinstance(text, str):
                    continue
                want = encode(text, tokens, ranks, kind)
                other += want != encode(text, tokens, ranks)
                for binary in args:
                    label = f"{binary}: {kind}, text {n} ({text[:30]!r})"
                    run = subprocess.run([binary, "-t", "1", "tokenize", text.encode(), str(path)], capture_output=True,
                                         timeout=120)
                    got = [int(v) for v in run.stdout.split()] if run.returncode == 0 else None
                    if got != want:
                        failures += 1
                        print(f"T-TOKFILE: {label}: status {run.returncode}, {got and got[:8]} for {want[:8]}")
            assert other >= 5, f"only {other} texts tell {kind} from qwen4"
            if kind in WHOLE:
                used = [t for text in texts if isinstance(text, str) for t in pieces(text, kind) if t in tokens and len(t) > 1 and bpe(t, tokens, ranks, "qwen2") != [tokens[t]]]
                used = list(dict.fromkeys(used))
                types = [1] * len(file_tokens)
                for n, t in enumerate(used):
                    types[tokens[t]] = (3, 1, 4, 6, 2, 5)[n % 6]
                marks = {t for t in used if types[tokens[t]] in (3, 4)}
                assert len(used) >= 6, (kind, used)
                # Kinds that are no i32 are not looked at; and there may be fewer than tokens, with something behind them that would make marks.
                few = sorted(tokens[t] for t in used)[len(used) // 2]
                for of, n, named in (5, len(types), marks), (4, len(types), ()), (5, few, {t for t in marks if tokens[t] < few}):
                    body = (struct.pack("<4sIQQ", b"GGUF", 3, 0, 4) + strings("tokenizer.ggml.tokens", file_tokens) + strings("tokenizer.ggml.merges", lines)
                            + string(b"tokenizer.ggml.pre") + struct.pack("<I", 8) + string(kind.encode())
                            + string(b"tokenizer.ggml.token_type") + struct.pack(f"<IIQ{n}i", 9, of, n, *types[:n]))
                    path.write_bytes(body + struct.pack("<i", 3) * len(types) + bytes(-len(body) % 4))
                    differ = 0
                    for text in [t for t in texts if isinstance(t, str)]:
                        want = encode(text, tokens, ranks, kind, marks=named)
                        differ += want != encode(text, tokens, ranks, kind)
                        for binary in args:
                            run = subprocess.run([binary, "-t", "1", "tokenize", text.encode(), str(path)], capture_output=True, timeout=120)
                            got = [int(v) for v in run.stdout.split()] if run.returncode == 0 else run.stderr[-100:]
                            if got != want:
                                failures += 1
                                print(f"T-TOKFILE: {binary}: {kind} with the kinds of its tokens, {text[:30]!r}: {got[:8]} for {want[:8]}")
                    assert bool(differ) == bool(named), (kind, differ)
            if kind == "llama-bpe":
                assert encode(numbers, tokens, ranks, kind) != encode(numbers, tokens, ranks, "qwen2")
                assert tokens[b"123"] in encode(numbers, tokens, ranks, kind), "no text has a token of three digits"
            if kind == "minicpm5":
                assert pieces("x  1234\n  1", kind) == [b"x", b"  ", b"123", b"4", b"\n", b"  ", b"1"] and sum(encode(t, tokens, ranks, kind) != encode(t, tokens, ranks, "llama-bpe") for t in (numbers, *blanks)) >= 2
                assert encode("x\n 1", tokens, ranks, kind)[1:3] == [tokens[b"\n"], tokens[b" "]] and b"\n " in tokens
            if kind == "seed-coder":
                assert pieces("a !\n\n '\r\n  \n#x", kind) == [b"a", b" !", b"\n\n", b" '", b"\r\n  \n", b"#x"] and sum(encode(t, tokens, ranks, kind) != encode(t, tokens, ranks, "qwen2") for t in (*texts, numbers, *blanks) if isinstance(t, str)) >= 2
            if kind == "falcon3":
                assert pieces("a\tb\t\t 123", kind) == [b"a", b"\t", b"b", b"\t", b"\t", b" ", b"123"] and sum(encode(t, tokens, ranks, kind) != encode(t, tokens, ranks, "llama-bpe") for t in (*texts, numbers, *blanks) if isinstance(t, str)) >= 1
            if kind in ("smaug-bpe", "dbrx"):
                assert any(encode(t, tokens, ranks, kind) != encode(t, tokens, ranks, "llama-bpe") for t in texts if isinstance(t, str))
            if kind == "refact":
                assert encode(blanks[0], tokens, ranks, kind) != encode(blanks[0], tokens, ranks, "qwen2")
                assert all(encode("x" + c, tokens, ranks, kind)[1:] == [tokens[c.encode()]] for c in ("'s", "'t", "'m", "'d", "'ll", "'re", "'ve"))
            if kind == "granite-docling":     # " 1" is one piece here, "123" too, and of blanks before a number the last goes with it
                assert encode("x 1", tokens, ranks, kind)[-1] == tokens[b" 1"] != encode("x 1", tokens, ranks, "refact")[-1]
                assert sum(encode(t, tokens, ranks, kind) != encode(t, tokens, ranks, "refact") for t in (numbers, *blanks)) >= 3
            kind_note += f"; {other} of them other tokens with the tokenizer {kind}, as in Python"
        # The same vocabulary without the bytes that no character has and without the control characters.
        fewer = [t for t, r in zip(file_tokens, raw) if not (len(r) == 1 and r[0] in NO_TEXT)]
        assert len(fewer) == len(file_tokens) - len(NO_TEXT)
        body = (struct.pack("<4sIQQ", b"GGUF", 3, 0, 3) + strings("tokenizer.ggml.tokens", fewer)
                + strings("tokenizer.ggml.merges", lines)
                + string(b"tokenizer.ggml.pre") + struct.pack("<I", 8) + string(b"refact"))
        path.write_bytes(body + bytes(-len(body) % 32))
        ids = {}
        for i, t in enumerate(fewer):
            ids.setdefault(raw[file_tokens.index(t)], i)
        for text in [t for t in texts if isinstance(t, str)] + [*blanks, "񀀀x 񿿿 y", "a\x01b\x04\x1f c\x7f\x10"]:
            want = encode(text, ids, ranks, "refact")
            for binary in args:
                run = subprocess.run([binary, "-t", "1", "tokenize", text.encode(), str(path)], capture_output=True, timeout=120)
                got = [int(v) for v in run.stdout.split()] if run.returncode == 0 else run.stderr[-100:]
                if got != want:
                    failures += 1
                    print(f"T-TOKFILE: {binary}: without the bytes of no character, {text[:30]!r}: {got[:8]} for {want[:8]}")
        # And without the token of one byte that a character has: refused when it is loaded.
        for byte in MISSED:
            kept = [t for t, r in zip(file_tokens, raw) if r != bytes([byte])]
            assert len(kept) == len(file_tokens) - 1
            body = (struct.pack("<4sIQQ", b"GGUF", 3, 0, 2) + strings("tokenizer.ggml.tokens", kept)
                    + strings("tokenizer.ggml.merges", lines))
            path.write_bytes(body + bytes(-len(body) % 32))
            for binary in args:
                label = f"{binary}: the vocabulary without the byte {byte}"
                try:
                    run = subprocess.run([binary, "-t", "1", "tokenize", "a b", str(path)], capture_output=True, timeout=120)
                except subprocess.TimeoutExpired:
                    failures += 1
                    print(f"T-TOKFILE: {label}: no end after 120 s")
                    continue
                if run.returncode != 1 or NO_BYTE not in run.stderr or run.stdout:
                    failures += 1
                    print(f"T-TOKFILE: {label}: status {run.returncode}, output {run.stdout[:40]!r}, "
                          f"message {run.stderr[-100:]!r}; expected status 1 and {NO_BYTE.decode()!r}")
                else:
                    refused += 1
    if failures:
        print(f"T-TOKFILE: {failures} failures")
        sys.exit(1)
    assert referenced == len(texts) - 6            # those that are no UTF-8
    assert refused == len(MISSED) * len(args)
    print(f"T-TOKFILE: {len(texts)} texts; {referenced} tokenized as the tokenizer in Python does"
          + (f"; all the same in {len(args)} binaries" if len(args) > 1 else "")
          + kind_note + "; read without the bytes that no character has and the control characters; " + f"{len(MISSED)} vocabularies without a byte refused")
    found = hashlib.sha256(b"".join(outputs)).hexdigest()
    if bits and found != bits:
        print(f"T-TOKFILE: not the ids of the x86 engine (sha256 {found})")
        sys.exit(1)
    if bits:
        print("T-TOKFILE: the ids of the x86 engine as recorded")
    elif os.environ.get("TOKFILE_BITS"):
        print("TOKFILEBITS", found)


if __name__ == "__main__":
    main()
