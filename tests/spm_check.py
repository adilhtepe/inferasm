#!/usr/bin/env python3
"""T-SPM: the tokenizer SPM (src/zzspm.s, "llama" in tokenizer.ggml.model) on vocabularies written here, against its
definition in Python.

The definition, as SentencePiece and llama.cpp have it: every blank of the text is U+2581, one more stands before the
text, the symbols are the characters, and of all pairs of neighbours that are a token together that with the highest
score is merged, the leftmost of equal ones, again and again.  A symbol that is no token is written as its bytes.
`Vocabulary.encode` does that with a queue over the whole text; the engine has one too, for each piece of the
text that begins at a blank.  For short texts the queue here is compared with the rule as it stands, which looks for the best pair anew each time.

The tokens are those of merges learned here from a fixed text, and of its characters; the files differ in the scores
(by rank; all the same; a few values in any order, so that a merge makes a pair with a higher score; -0, both
infinities), in the blank before a text (the key left out, true, false, and the ways of prepend_scheme), and in what a
token may hold: a blank behind another character, a blank that is no U+2581, the text of a byte.  Names of special
tokens, of any kind, stay text, though merges lead to them.  Then the files that must be refused.  No model needed.

Usage: spm_check.py <inferasm> [<inferasm> ...]"""
import heapq
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

from tokfile_check import CORPUS, TEXTS, lcg, string, strings

BLANK = "\u2581".encode()
NORMAL, UNKNOWN, CONTROL, DEFINED, UNUSED, BYTE = range(1, 7)
STR, ARR, BOOL, F32, I32, U32 = 8, 9, 7, 6, 5, 4
SHORT = 160                             # characters of a text for the rule as it stands
bad = checks = 0


def check(ok, what, note=""):
    global bad, checks
    checks += 1
    if not ok:
        bad += 1
        print(f"T-SPM: {what}: {str(note)[:600]}", flush=True)


def characters(raw):
    """The characters of a text; a byte that begins none, and the first of one that is cut short, by itself."""
    out, at = [], 0
    while at < len(raw):
        n = 1 + (raw[at] >= 0xc0) + (raw[at] >= 0xe0) + (raw[at] >= 0xf0)
        if len(raw[at + 1:at + n]) < n - 1 or any(b >> 6 != 2 for b in raw[at + 1:at + n]):
            n = 1
        out.append(raw[at:at + n])
        at += n
    return out


class Vocabulary:
    """tokens: (text in the file, kind, score).  prefix, scheme: the values of the keys, None = not in the file."""
    own = True                          # does the file of it put a token before every prompt? (for tests/dnchat_check.py)

    def __init__(self, tokens, prefix=None, scheme=None, **more):
        self.tokens, self.prefix, self.scheme, self.more = tokens, prefix, scheme, more
        self.raw = [t.replace(BLANK, b" ") if k == NORMAL else bytes([int(t[3:5], 16)]) if k == BYTE else t for t, k, _ in tokens]
        self.score = {}
        self.normal, self.byte, self.any = {}, {}, {}
        for n, (t, k, s) in enumerate(tokens):
            if k != BYTE:
                self.any.setdefault(self.raw[n], n)
            if k == NORMAL and b" " not in t:
                self.normal.setdefault(self.raw[n], n)
        for n, (t, k, s) in enumerate(tokens):                  # what a byte alone is: a token of any kind, else that of the byte
            if len(self.raw[n]) == 1 and k != BYTE:
                self.byte.setdefault(self.raw[n], n)
        self.byte |= self.normal
        for n, (t, k, s) in enumerate(tokens):
            if k == BYTE:
                self.byte.setdefault(self.raw[n], n)

    def keys(self):
        """The metadata, as (kind, value) of tests/dense_check.py."""
        import numpy as np
        out = {"tokenizer.ggml.model": (STR, "llama"), "tokenizer.ggml.tokens": (ARR, [t for t, _, _ in self.tokens]),
               "tokenizer.ggml.scores": (ARR, np.array([s for _, _, s in self.tokens], dtype=np.float32)),
               "tokenizer.ggml.token_type": (ARR, np.array([k for _, k, _ in self.tokens], dtype=np.int32))}
        if self.prefix is not None:
            out["tokenizer.ggml.add_space_prefix"] = (BOOL, self.prefix)
        if self.scheme is not None:
            out["tokenizer.ggml.metaspace.prepend_scheme"] = (STR, self.scheme)
        return out

    def begun(self, text, begins=True):
        """The bytes that are merged; begins: the text is the first of its prompt, not one behind a special token."""
        text = text.replace(BLANK, b" ")
        if not text or self.prefix is False or self.scheme == "first" and (not begins or text[:1] == b" "):
            return text
        return b" " + text

    def rank(self, text, any_kind=False):
        n = self.normal.get(text)
        if n is None and any_kind:
            n = self.any.get(text)
        return None if n is None else -self.tokens[n][2] + 0.0

    def merged(self, syms, last=False, any_kind=False):
        """The rule as it stands.  last, any_kind: two that are wrong, for what the texts must tell."""
        syms = list(syms)
        while True:
            best = None
            for i in range(len(syms) - 1):
                r = self.rank(syms[i] + syms[i + 1], any_kind)
                if r is not None and (best is None or r < best[0] or last and r == best[0]):
                    best = (r, i)
            if best is None:
                return syms
            syms[best[1]:best[1] + 2] = [syms[best[1]] + syms[best[1] + 1]]

    def queued(self, syms):
        syms, n = list(syms), len(syms)
        after, before = list(range(1, n + 1)), list(range(-1, n - 1))
        queue = []

        def add(i, j):
            if i >= 0 and j < n and (r := self.rank(syms[i] + syms[j])) is not None:
                heapq.heappush(queue, (r, i, j, len(syms[i]) + len(syms[j])))
        for i in range(n - 1):
            add(i, i + 1)
        while queue:
            _, i, j, size = heapq.heappop(queue)
            if not syms[i] or not syms[j] or after[i] != j or len(syms[i]) + len(syms[j]) != size:
                continue
            syms[i], syms[j], after[i] = syms[i] + syms[j], b"", after[j]
            if after[j] < n:
                before[after[j]] = i
            add(before[i], i)
            add(i, after[i])
        return [s for s in syms if s]

    def ids(self, syms):
        out = []
        for s in syms:
            out += [self.normal[s]] if s in self.normal else [self.byte[bytes([b])] for b in s if bytes([b]) in self.byte]
        return out

    def encode(self, text, begins=True):
        syms = characters(self.begun(text if isinstance(text, bytes) else text.encode(), begins))
        out = self.queued(syms)
        if len(syms) <= SHORT:
            assert out == self.merged(syms), text
        return self.ids(out)


def learned(corpus, count):
    """The tokens of `count` merges of characters, the most frequent pair first, of equal ones the smallest."""
    words, made = {}, []
    for w in (" " + corpus).replace(" ", "\n ").split("\n"):
        if w:
            words[tuple(characters(w.encode()))] = words.get(tuple(characters(w.encode())), 0) + 1
    while len(made) < count:
        pairs = {}
        for w, n in words.items():
            for a, b in zip(w, w[1:]):
                pairs[a + b] = pairs.get(a + b, 0) + n
        if not pairs:
            break
        best = min(pairs, key=lambda p: (-pairs[p], p))
        made.append(best)
        new = {}
        for w, n in words.items():
            out, i = [], 0
            while i < len(w):
                j = i + 1 + (i + 1 < len(w) and w[i] + w[i + 1] == best)
                out.append(b"".join(w[i:j]))
                i = j
            new[tuple(out)] = new.get(tuple(out), 0) + n
        words = new
    return made


SPECIAL = [(b"<unk>", UNKNOWN), (b"<s>", CONTROL), (b"</s>", CONTROL), (b"[INST]", CONTROL), (b"<think>", DEFINED), (b"[PAD]", UNUSED)]
# merges that lead to every one of these names, and to the name of a byte
WAY = [b"<s", b"</", b"</s", b"<u", b"<un", b"<unk", b"[I", b"[IN", b"[INS", b"[INST", b"<t", b"<th", b"<thi", b"<thin", b"<think", b"[P", b"[PA", b"[PAD",
       b"<0", b"<0x", b"<0x4", b"<0x41", b"<0x0", b"<0x0A"]
BYTES = [(b"<0x%02X>" % b, BYTE) for b in range(256)]
RUNS = [b"  ", b"    ", b"        ", b"==", b"====", b"\n\n", b"\t\t", b"aa", b"ab", b"ba", b"aba", b"bab", b"abab", b"aaa", b"aaaa"]


def tokens(score, more=(), chars=True):
    """A vocabulary: special tokens, bytes, then those of merges with score(n), and the characters."""
    made = learned(CORPUS, 420)
    made = list(dict.fromkeys(WAY + made[:40] + RUNS + made[40:] + list(more)))
    ones = list(dict.fromkeys(c for c in characters(CORPUS.encode() + b"=<>[]/0AIx") if c != b"\n")) if chars else []
    return ([(t, k, 0.0) for t, k in SPECIAL + BYTES] + [(t.replace(b" ", BLANK), NORMAL, score(n)) for n, t in enumerate(made)]
            + [(t.replace(b" ", BLANK), NORMAL, score(len(made) + n)) for n, t in enumerate(ones) if t not in made])


def few(seed, values):
    numbers = lcg(seed)
    return lambda n: values[next(numbers) % len(values)]


INF = float("inf")
RANKED = tokens(lambda n: -float(n))
VOCABULARIES = {
    "by rank": Vocabulary(RANKED),
    "all the same": Vocabulary(tokens(lambda n: 0.0), prefix=True),
    "one below 0": Vocabulary(tokens(lambda n: -1000.0), prefix=False),
    "few": Vocabulary(tokens(few(5, [0.0, -0.0, -1.0, 2.5, -1e9, 1e-40, -1e-40, 3e38, -3e38])), scheme="never"),
    "two": Vocabulary(tokens(few(6, [-1.0, -2.0])), scheme="always"),
    "any order": Vocabulary(tokens(few(7, [float(v) for v in range(-900, 900)])), scheme="first"),
    "with infinities": Vocabulary(tokens(few(8, [INF, -INF, 0.0, -5.0, 7.0])), prefix=False, scheme="first"),
    "the last first": Vocabulary(tokens(lambda n: float(n)), prefix=True, scheme="first"),
    "a blank inside": Vocabulary(tokens(few(9, [float(-v) for v in range(300)]), more=[b"e t", b"e th", b"e the", b"of the", b", a", b"x y", b"a  b", b"n =", b"a a"])),
    "without characters": Vocabulary(tokens(lambda n: -float(n), more=[b" "], chars=False)),
    # A blank that is no U+2581 is in no text; a token with the text of one before it is not found; and tokens of one byte that are of other kinds.
    "odd ones": Vocabulary(RANKED + [(b"q z", NORMAL, 9.0), (b"q", NORMAL, 9.0), (b" t", NORMAL, 99.0), (BLANK + b"the", NORMAL, 99.0), (b"\n", DEFINED, 0.0), (b"~", CONTROL, 0.0),
                                    ("\u00a7".encode(), DEFINED, 0.0), (" \u00a7".encode(), NORMAL, 99.0), (b"zq", DEFINED, 99.0), (b"", UNUSED, 0.0),
                                    # (characters of two, three and four bytes that are merged with what is before them, before that is with another)
                                    (b"zx", NORMAL, 5.0)] + [(t.encode(), NORMAL, s) for c in "\u00f8\u3042\U0001f680" for t, s in ((c, -1e6), ("x" + c, 7.0))]),
}


def write(path, voc, drop=(), change=None, arch=None):
    """A file that holds only a tokenizer.  change: {key: the bytes behind its name}."""
    n = len(voc.tokens)
    parts = {
        "tokenizer.ggml.model": struct.pack("<I", STR) + string(b"llama"),
        "tokenizer.ggml.tokens": strings("", [t for t, _, _ in voc.tokens])[8:],
        "tokenizer.ggml.scores": struct.pack(f"<IIQ{n}f", ARR, F32, n, *(s for _, _, s in voc.tokens)),
        "tokenizer.ggml.token_type": struct.pack(f"<IIQ{n}i", ARR, I32, n, *(k for _, k, _ in voc.tokens)),
    }
    if voc.prefix is not None:
        parts["tokenizer.ggml.add_space_prefix"] = struct.pack("<IB", BOOL, voc.prefix)
    if voc.scheme is not None:
        parts["tokenizer.ggml.metaspace.prepend_scheme"] = struct.pack("<I", STR) + string(voc.scheme.encode())
    if arch:
        parts["general.architecture"] = struct.pack("<I", STR) + string(arch.encode())
    parts |= change or {}
    parts = {k: v for k, v in parts.items() if k not in drop}
    body = struct.pack("<4sIQQ", b"GGUF", 3, 0, len(parts)) + b"".join(string(k.encode()) + v for k, v in parts.items())
    path.write_bytes(body + bytes(-len(body) % 32))


def texts():
    out = [t if isinstance(t, bytes) else t.encode() for t in TEXTS]
    out += [t.encode() for t in (
        "  ", "   a", "a   b    c", " a", "a ", "\u2581", "\u2581the\u2581 \u2581of the", "a\u2581b", " \u2581 ", "\u2580 \u2582\u2581\u2581", "the\u00a0the", "\n the\n\n\nthe",
        "<s>[INST] the [/INST]</s>", "</s>", "<think>the</think>", "<unk>[PAD]", "<0x41><0x0A>", "[INST", "<|im_start|>",
        "aaaaaaa", "ababababab", "babababa", "aabbaabbab aba", "e the of the, a x y a  b n = a a", "q z qz zqz", "zx zx\u00f8 zx\u3042 zx\U0001f680", "\u00a7~\n~", "=" * 1001, "ab" * 700 + "a" * 333,
        "the " * 3000, " " * 1000 + "x" + " " * 1023)]
    numbers = lcg(77)
    for alphabet in ("ab", "ab ", "the of\n<s>[INST]/", "a b\u2581\u00e9\u4f60=\U0001f600x"):
        out += ["".join(alphabet[next(numbers) % len(alphabet)] for _ in range(1 + next(numbers) % 120)).encode() for _ in range(25)]
    out += [bytes(b"ab \xe2\x96\x81\xf0\xc3\xa9\xff\x80"[next(numbers) % 11] for _ in range(1 + next(numbers) % 40)) for _ in range(40)]
    out += [CORPUS[k:k + 700].encode() for k in range(0, len(CORPUS), 300)] + [(CORPUS * 80)[:131000].encode()[:131000].rsplit(b" ", 1)[0]]
    return out


def said(binary, text, path):
    r = subprocess.run([binary, "-t", "1", "tokenize", text, str(path)], capture_output=True, stdin=subprocess.DEVNULL, timeout=120)
    return r.returncode, [int(x) for x in r.stdout.split()] if r.returncode == 0 else r.stdout, r.stderr


def refusals(binaries, path):
    voc = VOCABULARIES["by rank"]
    n = len(voc.tokens)
    arrays = b"needs tokenizer.ggml.tokens, .scores and .token_type, one value for each token"
    byte = lambda b, t: Vocabulary([(t, k, s) if (r, k) == (b"<0x%02X>" % b, BYTE) else (r, k, s) for r, k, s in voc.tokens if r != bytes([b])]) if t else Vocabulary([x for x in voc.tokens if x[0] not in (b"<0x%02X>" % b, bytes([b]))])

    class As:                           # (a name of a byte that is none is no byte to Vocabulary)
        def __init__(self, tokens): self.tokens, self.prefix, self.scheme = tokens, None, None
    named = lambda name: As([(name, k, s) if t == b"<0x0A>" else (t, k, s) for t, k, s in voc.tokens])
    cases = {
        "no scores": (voc, {"drop": ["tokenizer.ggml.scores"]}, arrays), "no kinds": (voc, {"drop": ["tokenizer.ggml.token_type"]}, arrays),
        "no tokens": (voc, {"drop": ["tokenizer.ggml.tokens"]}, arrays),
        "tokens without one": (voc, {"change": {"tokenizer.ggml.tokens": struct.pack("<IIQ", ARR, STR, 0)}}, arrays),
        "tokens that are numbers": (voc, {"change": {"tokenizer.ggml.tokens": struct.pack(f"<IIQ{n}i", ARR, I32, n, *range(n))}}, arrays),
        "tokens that are one text": (voc, {"change": {"tokenizer.ggml.tokens": struct.pack("<I", STR) + string(b"a")}}, arrays),
        "a score less": (voc, {"change": {"tokenizer.ggml.scores": struct.pack(f"<IIQ{n - 1}f", ARR, F32, n - 1, *[0.0] * (n - 1))}}, arrays),
        "scores that are whole numbers": (voc, {"change": {"tokenizer.ggml.scores": struct.pack(f"<IIQ{n}i", ARR, I32, n, *[0] * n)}}, arrays),
        "a kind more": (voc, {"change": {"tokenizer.ggml.token_type": struct.pack(f"<IIQ{n + 1}i", ARR, I32, n + 1, *[1] * (n + 1))}}, arrays),
        "kinds that are floats": (voc, {"change": {"tokenizer.ggml.token_type": struct.pack(f"<IIQ{n}f", ARR, F32, n, *[1.0] * n)}}, arrays),
        "another scheme": (voc, {"change": {"tokenizer.ggml.metaspace.prepend_scheme": struct.pack("<I", STR) + string(b"firs")}}, b'is none of "first", "never" and "always"'),
        "a scheme that is a number": (voc, {"change": {"tokenizer.ggml.metaspace.prepend_scheme": struct.pack("<II", U32, 1)}}, b'is none of "first", "never" and "always"'),
        "too many tokens": (Vocabulary(voc.tokens + [(b"w%d" % i, NORMAL, 0.0) for i in range((1 << 19) + 1 - n)]), {}, b"larger than the tables of this engine"),
        "the big model": (voc, {"arch": "qwen4exp"}, b"tokenizer.ggml.model"),
        "no blank": (Vocabulary([t for t in voc.tokens if t[0] != BLANK]), {}, b"has no token for a blank"),
        "another kind": (voc, {"change": {"tokenizer.ggml.model": struct.pack("<I", STR) + string(b"llam")}}, b"tokenizer.ggml.model"),
        "a longer name of a kind": (voc, {"change": {"tokenizer.ggml.model": struct.pack("<I", STR) + string(b"llama3")}}, b"tokenizer.ggml.model"),
    }
    cases |= {f"without the byte {b}": (byte(b, None), {}, b"has no token for one of the 256 bytes") for b in (0, 1, 10, 31, 0x80, 0xe2, 0xf2, 0xf4)}
    cases |= {f"a byte as {name.decode()}": (named(name), {}, b"has no token for one of the 256 bytes") for name in (b"<0x0a>", b"<0x0G>", b"<0x:A>", b"<0x0@>", b"<0X0A>", b"[0x0A>", b"<0x0A]", b"<0x0A", b"<0x0A> ", b"<0x0/>")}
    for what, (v, more, message) in cases.items():
        write(path, v, **more)
        for binary in binaries:
            status, out, err = said(binary, b"a b", path)
            check(status == 1 and not out and message in err, f"{binary}: refused: {what}", (status, out, err[-200:]))
    # What is no reason to: a byte that no character has; as many tokens as there may be; kinds as u32; a merge list, as some files have it.
    for what, v, more in (("without the byte 255", byte(255, None), {}), ("as many tokens as the tables hold", Vocabulary(voc.tokens + [(b"w%d" % i, NORMAL, -1e6) for i in range((1 << 19) - n)]), {}),
                          ("kinds as u32", voc, {"change": {"tokenizer.ggml.token_type": struct.pack(f"<IIQ{n}I", ARR, U32, n, *(k for _, k, _ in voc.tokens))}}),
                          ("with merges, and an expression", voc, {"arch": "llama", "change": {"tokenizer.ggml.merges": strings("", [b"t h"])[8:], "tokenizer.ggml.pre": struct.pack("<I", STR) + string(b"default")}})):
        write(path, v, **more)
        for binary in binaries:
            for text in (CORPUS.encode()[:900], b"w7 w77 w777 \xff."):
                got = said(binary, text, path)
                check(got[:2] == (0, v.encode(text)), f"{binary}: taken: {what}", (got[0], got[1][:12], got[2][-200:], v.encode(text)[:12]))
    # A name of a byte that is none, before those of the bytes: 0x10 by its last digit, if that were one.
    write(path, As([(b"<0x0G>", BYTE, 0.0)] + voc.tokens))
    for binary in binaries:
        got, want = said(binary, b"a\x10b", path), [n + 1 for n in voc.encode(b"a\x10b")]
        check(got[:2] == (0, want), f"{binary}: taken: a name of no byte", (*got, want))
    return len(cases)


def main():
    binaries = sys.argv[1:]
    if not binaries:
        sys.exit(__doc__)
    T, total = texts(), 0
    told = {"the leftmost": 0, "marks": 0, "pieces": 0, "the blank": 0}
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "tok.gguf"
        for name, voc in VOCABULARIES.items():
            write(path, voc)
            for n, text in enumerate(T):
                want = voc.encode(text)
                total += 1
                syms = characters(voc.begun(text))
                if len(syms) <= SHORT:  # do the texts tell the rule from those like it?
                    told["the leftmost"] += voc.ids(voc.merged(syms, last=True)) != want
                    told["marks"] += voc.merged(syms, any_kind=True) != voc.merged(syms)
                    cut = [b for part in voc.begun(text).replace(b" ", b"\0 ").split(b"\0") if part for b in voc.merged(characters(part))]
                    told["pieces"] += name == "a blank inside" and voc.ids(cut) != want
                    told["the blank"] += voc.begun(text) != b" " + text.replace(BLANK, b" ")
                for binary in binaries:
                    status, got, err = said(binary, text, path)
                    check(status == 0 and got == want, f"{binary}: {name}, text {n} ({text[:30]!r}, {len(text)} bytes)", (status, got[:12], want[:12], err[-100:]))
        assert all(v >= 20 for v in told.values()), told
        refused = refusals(binaries, path)
    if bad:
        print(f"T-SPM: {bad} of {checks} comparisons differ")
        sys.exit(1)
    print(f"T-SPM: {len(VOCABULARIES)} vocabularies, {len(T)} texts each: the tokens of the definition in Python"
          + (f", in {len(binaries)} binaries" if len(binaries) > 1 else "") + f"; {refused} files refused; {checks} comparisons")


if __name__ == "__main__":
    main()
