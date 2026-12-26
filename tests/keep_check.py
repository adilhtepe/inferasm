#!/usr/bin/env python3
"""T-KEEP: the kept conversations and their file, against a model of the rules in Python.

The check links the objects of the engine with tests/keep_driver.s, which stands in for the
model (a state and caches of one number each) and drives the engine's own park_switch,
gen_park, keep_write and keep_read (src/gen.s, src/zpark.s) with conversations written here.
No model needed. It asks:

- which conversation gives way: named cases with the expected result written out, and
  random orders of requests with 1, 2, 4 (no -c) and 16 places, after each of which the
  places and the current conversation (ids, prompt end, state, caches, logits, checkpoints
  and their ages) must be those of the model below;
- the file: its bytes are those that the description of the format in src/gen.s gives; files
  with fewer and with more conversations than places, with and without the n-gram tokens at
  the end; damaged ones (cut at every border of a part and at random places, a wrong header,
  lengths and counts that no file has) leave no conversation and do not stop the program;
  a conversation with an id beyond the vocabulary, or with checkpoints that none can have,
  is left out alone, with a line on stderr;
- the n-gram tokens behind the conversations: written, read, their index made again; damaged
  ones are ignored and leave the conversations;
- that the end of the server leaves a current file alone, that -q changes the id of the
  weights, and that state_save and state_restore copy every byte.

usage: keep_check.py <directory of the objects>
"""
import random
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

N_CK, STATE, N_PARK, PARK_MIN, KEEP_SHORT, MAX_CTX = 16, 4096, 16, 256, 4096, 131072
VOCAB, GRAMS = 320000, 1 << 20          # the vocabulary of the driver; the n-gram tokens kept (CORP_BITS)
NONE = 2 ** 64 - 1
STAND_INS = ("state_save", "state_restore", "ctx_save", "ctx_load", "model_reset")
failures = cases = 0


def case(name, ok, detail=""):
    global failures, cases
    cases += 1
    if not ok:
        failures += 1
        print(f"T-KEEP: {name}: {detail}")


def build(objects, tmp):
    def sh(*command):
        subprocess.run([str(c) for c in command], check=True)
    sh("as", "--64", "-I", "src", "-o", tmp / "driver.o", "tests/keep_driver.s")
    sh("objcopy", *(f"--redefine-sym={n}=kt_{n}" for n in STAND_INS),
       *(f"--globalize-symbol={n}" for n in ("ck_pos", "ck_age", "ck_mem", "corp", "corp_n", "corp_tab", "corp_add")),
       objects / "gen.o", tmp / "gen.o")
    sh("objcopy", *(f"--globalize-symbol={n}" for n in ("sets", "st_r", "mtp_h", "prev1", "prev2")),
       objects / "model.o", tmp / "model.o")
    sh("objcopy", "--redefine-sym", "expf=keep_test", objects / "main.o", tmp / "main.o")
    own = ("gen.o", "model.o", "main.o")
    rest = [o for o in sorted(objects.glob("*.o")) if o.name not in own]
    sh("ld", "-static", "-e", "env_start", "-o", tmp / "keep", *(tmp / n for n in own), *rest, tmp / "driver.o")
    return tmp / "keep"


class Conversation:
    count = 0

    def __init__(self, ids, rng, end=None):
        Conversation.count += 1
        self.tag = Conversation.count
        self.ids = np.asarray(ids, dtype="<u4")
        self.n = len(self.ids)
        self.end = rng.choice([0, self.n, max(1, self.n - 7)]) if end is None else end
        # checkpoints as the engine leaves them: in any slot, a later one is a newer one
        used = rng.sample(range(N_CK), rng.randrange(min(N_CK, self.n) + 1))
        at, ages = (sorted(rng.sample(range(1, top), len(used))) for top in (self.n + 1, 1000))
        self.ck, self.age = [NONE] * N_CK, [rng.randrange(1000) for _ in range(N_CK)]
        for slot, position, age in zip(used, at, ages):
            self.ck[slot], self.age[slot] = position, age | rng.choice([0, 1 << 61, 1 << 62, 3 << 61])
        self.kept = 0

    def order(self):
        return struct.pack("<36Q", 1, self.n, self.tag, self.end, *self.ck, *self.age) + pad(self.ids)

    def stored(self):
        """as it lies in the file"""
        caches = bytearray(11 * (2048 * self.n + (self.n + 3) // 4 * 512))
        caches[:8] = caches[-8:] = struct.pack("<Q", self.tag + 1000000)
        return b"".join([struct.pack("<Q", self.n), pad(self.ids), struct.pack("<32Q", *self.ck, *self.age),
                         struct.pack("<Q", self.tag) * (STATE // 8),
                         *(struct.pack("<Q", self.tag + i + 2000000) * (STATE // 8)
                           for i in range(N_CK) if self.ck[i] != NONE), caches])


def pad(ids):
    return ids.tobytes() + bytes(4 * (len(ids) & 1))


def common(a, b):
    n = min(len(a), len(b))
    differ = np.nonzero(a[:n] != b[:n])[0]
    return int(differ[0]) if len(differ) else n


class Places:
    """The rules, written again: what src/zpark.s and park_switch have to do."""

    def __init__(self, places):
        self.places, self.kept, self.current = places, [], None      # kept: the oldest first
        self.back, self.resumed = 0, 0

    def keep(self):
        c = self.current
        if len(self.kept) == self.places:
            short = [k for k in self.kept if k.n < KEEP_SHORT]
            self.kept.remove((short or self.kept)[0])
        self.kept.append(c)

    def shared(self, prompt):
        return common(self.current.ids, prompt) if self.current else 0

    def switch(self, prompt):
        here, best, most = self.shared(prompt), None, 0
        for k in self.kept:
            l = common(k.ids, prompt)
            if l > most and (l >= 1024 or l in (k.n, k.end) or any(p < len(prompt) and p <= l for p in k.ck)):
                best, most = k, l
        if most <= here:
            best = None
        # (of two that share the same number of tokens the engine takes the first place, so
        # the random orders below give no two conversations the same prefix with a prompt)
        if best:
            self.kept.remove(best)
        if self.current and self.current.n - here >= PARK_MIN:
            self.keep()
        self.back, self.resumed = int(best is not None), best.n if best else 0
        if best:
            self.current = best

    def park(self):
        if self.current and self.current.n >= PARK_MIN:
            self.keep()
        self.current = None


def switch_order(places, prompt):
    prompt = np.asarray(prompt, dtype="<u4")
    return struct.pack("<3Q", 2, len(prompt), places.shared(prompt)) + pad(prompt)


def run(binary, options, orders):
    return subprocess.run([binary, "-t", "2", *map(str, options), "test-exp"], input=b"".join(orders),
                          capture_output=True, timeout=100)


class Reader:
    def __init__(self, data):
        self.data, self.at = data, 0

    def words(self, n):
        self.at += 8 * n
        if self.at > len(self.data):
            raise ValueError("the driver wrote too little")
        return struct.unpack_from(f"<{n}Q", self.data, self.at - 8 * n)

    def dump(self):
        d = {"places": self.words(1)[0]}
        m = N_PARK + 1
        n, age, end, first, logits = (self.words(m) for _ in range(5))
        kept = sorted((age[i], i) for i in range(N_PARK) if n[i])
        d["kept"] = [(n[i], first[i] & 0xffffffff, end[i], logits[i] if end[i] else 0) for _, i in kept]
        d["beyond"], d["ages"] = [i for _, i in kept if i >= d["places"]], [a for a, _ in kept]
        d["n"], d["end"], d["resumed"], d["state"], d["ctx"], d["logits"], d["back"], d["ok"] = self.words(8)
        d["ck"], d["age"], d["states"] = (list(self.words(N_CK)) for _ in range(3))
        d["ids"] = np.frombuffer(self.data, "<u4", d["n"], self.at)
        self.at += (d["n"] + 1) // 2 * 8
        return d


def kept_of(conversations):
    return [(k.n, int(k.ids[0]), k.end, k.tag if k.end else 0) for k in conversations]


def compare(name, d, places, ends=True):
    """The places and the current sequence against the model; ends: the prompt ends too
    (a file does not have them)."""
    want, got = kept_of(places.kept), d["kept"]
    if not ends:
        want, got = [w[:2] + (0, 0) for w in want], got
    case(name, got == want and not d["beyond"], f"kept are {got}, expected {want}")
    c = places.current
    if c is None:
        case(name, (d["n"], d["end"], d["state"]) == (0, 0, 0) and set(d["ck"]) == {NONE}, "the current sequence is not empty")
        return
    right = (d["n"] == c.n and np.array_equal(d["ids"], c.ids) and d["state"] == c.tag and d["ctx"] == c.tag + 1000000
             and d["end"] == (c.end if ends else 0) and (not d["end"] or d["logits"] == c.tag)
             and d["ck"] == c.ck and d["age"] == c.age
             and all(d["states"][i] == c.tag + i + 2000000 for i in range(N_CK) if c.ck[i] != NONE))
    case(name, right, f"the current sequence has {d['n']} tokens, prompt end {d['end']}, state {d['state']}; "
                      f"expected {c.n}, {c.end}, {c.tag}, or its ids or checkpoints differ")


def named(binary, rng):
    """Sequences of new conversations of the given lengths, each a request; "=k": the k-th
    comes back.  The lengths that are kept afterwards, the oldest first; the last request is
    the current conversation and not among them."""
    long, short = [5000 + i for i in range(40)], [300 + i for i in range(40)]
    table = [
        ("a free place", None, [5000, 300, 6000], [5000, 300]),
        ("the oldest short one before an older long one", None, [5000, 300, 5001, 301, 5002, 5003], [5000, 5001, 301, 5002]),
        ("a short one that is the newest", None, [5000, 5001, 5002, 300, 5003, 5004], [5000, 5001, 5002, 5003]),
        ("no short one: the oldest", None, [5000, 5001, 5002, 5003, 5004, 5005], [5001, 5002, 5003, 5004]),
        ("only short ones: the oldest", None, [300, 301, 302, 303, 304, 305], [301, 302, 303, 304]),
        ("4,095 tokens are short, 4,096 are not", None, [4096, 4095, 4097, 4098, 4099, 4100], [4096, 4097, 4098, 4099]),
        ("fewer than 256 tokens are not kept", None, [255, 256, 300], [256]),
        ("one place", 1, [5000, 300, 5001, 5002], [5001]),
        ("one place, coming back", 1, [5000, 5001, "=0", "=1", "=0"], [5001]),
        ("all places taken, one comes back: nobody gives way", None,
         [5000, 300, 5001, 5002, 5003, "=0"], [300, 5001, 5002, 5003]),
        ("16 places, a short one", 16, long[:15] + short[:3], long[:15] + short[1:2]),
        ("16 places, the oldest", 16, long[:18], long[1:17]),
    ]
    for name, count, requests, expected in table:
        orders, seen = [], []
        for r in requests:
            c = seen[int(r[1:])] if isinstance(r, str) else Conversation([100000 + len(seen)] * r, rng)
            if not isinstance(r, str):
                seen.append(c)
            orders.append(struct.pack("<3Q", 2, c.n, 0) + pad(c.ids))
            if not isinstance(r, str):
                orders.append(c.order())
        done = run(binary, [] if count is None else ["-c", count], orders + [struct.pack("<Q", 6)])
        if done.returncode:
            case(name, False, f"status {done.returncode}")
            continue
        d = Reader(done.stderr).dump()
        case(name, [k[0] for k in d["kept"]] == expected and d["places"] == (count or 4),
             f"kept are {[k[0] for k in d['kept']]}, expected {expected}")


def orders_at_random(binary, rng, count, steps):
    """Requests as a server gets them: new conversations, the next turn of an earlier one,
    a prompt that leaves an earlier one in its middle, the end of one on the second fiber."""
    places, all_, orders, models = Places(count or 4), [], [], []
    for step in range(steps):
        kind = rng.random()
        if kind < 0.12:
            places.park()
            orders.append(struct.pack("<Q", 3))
        else:
            if kind < 0.45 or not all_:
                n = rng.choice([rng.randrange(1, 256), 255, 256, rng.randrange(256, 4096), 4095, 4096,
                                rng.randrange(4097, 9000), rng.randrange(4097, 9000)])
                prompt = np.array([200000 + step] + [rng.randrange(1000) for _ in range(n - 1)], "<u4")
            else:
                old = rng.choice(all_[-3 * places.places - 4:])
                stay = old.n if kind < 0.8 else rng.randrange(1, old.n + 1)
                prompt = np.concatenate([old.ids[:stay], np.full(rng.randrange(1, 300), 300000 + step, "<u4")])[:12000]
            orders.append(switch_order(places, prompt))
            lengths = [common(k.ids, prompt) for k in places.kept]
            if lengths and lengths.count(max(lengths)) > 1 and max(lengths) > 0:
                orders.pop()                    # two kept ones share the same: not decided here
                continue
            places.switch(prompt)
            orders.append(struct.pack("<Q", 6))
            models.append((list(places.kept), places.current, places.back, places.resumed))
            places.current = Conversation(prompt, rng)      # as after the reading and the answer
            all_.append(places.current)
            orders.append(places.current.order())
        orders.append(struct.pack("<Q", 6))
        models.append((list(places.kept), places.current, None, None))
    name = f"{count or 'no -c: 4'} places, {steps} requests at random"
    done = run(binary, [] if count is None else ["-c", count], orders)
    if done.returncode:
        case(name, False, f"status {done.returncode}")
        return 0
    reader, back = Reader(done.stderr), 0
    for i, (kept, current, came, resumed) in enumerate(models):
        model = Places(count or 4)
        model.kept, model.current = kept, current
        d = reader.dump()
        before = failures
        if came is not None:
            case(name, (d["back"], d["resumed"]) == (came, resumed), f"record {i}: park_switch says {d['back']}, "
                 f"{d['resumed']} tokens; expected {came}, {resumed}")
            back += came
        compare(f"{name}, record {i}", d, model)
        if failures > before:
            break                               # what follows is wrong as well
    return back


def head(count, gguf=0):
    return struct.pack("<8s7Q", b"q4kept01", 1, 98304, N_CK, STATE, 11 * (2 * 98304 * 1024 + 98304 // 4 * 512), gguf, count)


def checksum(ids):
    h = 2166136261
    for i in ids:
        h = (h ^ int(i)) * 16777619 & 0xffffffff
    return h


def trailer(ids, count=None, total=None):
    """The n-gram tokens as they lie at the end of the file."""
    return struct.pack("<8s2Q", b"q4ng0001", len(ids) if count is None else count,
                       checksum(ids) if total is None else total) + np.asarray(ids, "<u4").tobytes()


TRAILER = trailer([])
REFUSED = b"does not fit this model or build and is not used"
LEFT_OUT = (b"q4asm: a conversation in the file of kept conversations has ids or checkpoints "
            b"that none can have: it is left out\n")


def damaged_tables(binary, rng, tmp):
    """One conversation of a file has ids or checkpoint tables that no sequence has: it alone
    is left out, with a line on stderr, and what is kept can be used and written."""
    path = tmp / "tables.bin"

    def talk(i, n, ck, age):
        c = Conversation([1000 + i] * n, rng)
        c.ck, c.age = ck + [NONE] * (N_CK - len(ck)), age + [0] * (N_CK - len(age))
        return c

    def reads(name, conversations, bad, count=None):
        """bad: the numbers of those that are none; the engine looks at the last ones, as many
        as it has places, and leaves the bad ones of these out"""
        path.write_bytes(head(len(conversations)) + b"".join(c.stored() for c in conversations) + trailer([7, 8, 9]))
        places = Places(count or 4)
        looked = range(len(conversations))[-(count or 4):]
        places.kept = [conversations[i] for i in looked if i not in bad]
        bad = [i for i in looked if i in bad]
        orders, states = [struct.pack("<Q", 5), struct.pack("<Q", 6)], [(list(places.kept), None)]
        for c in list(places.kept):             # each comes back with its checkpoints
            prompt = np.append(c.ids, 7).astype("<u4")
            orders += [switch_order(places, prompt), struct.pack("<Q", 6)]
            places.switch(prompt)
            states.append((list(places.kept), places.current))
        done = run(binary, ["-k", path] + ([] if count is None else ["-c", count]), orders + [struct.pack("<Q", 4)])
        said = done.stderr.count(LEFT_OUT)
        case(name, done.returncode == 0 and done.stderr.startswith(LEFT_OUT * len(bad)) and said == len(bad),
             f"status {done.returncode}, left out {said}, expected {len(bad)}")
        case(name, b"q4asm: read %d kept conversations\n" % len(states[0][0]) in done.stdout, f"it says {done.stdout!r}")
        case(name, b"loaded n-gram tokens: 3\n" in done.stdout, f"the n-gram tokens are not read: {done.stdout!r}")
        if done.returncode or said != len(bad):
            return
        reader = Reader(done.stderr[len(LEFT_OUT) * said:])
        for i, (kept, current) in enumerate(states):
            model = Places(count or 4)
            model.kept, model.current = kept, current
            d = reader.dump()
            if i:
                compare(name, d, model, ends=False)
            else:
                case(name, [k[:2] for k in d["kept"]] == [k[:2] for k in kept_of(kept)], f"kept are {d['kept']}")
                most = max([0] + [a & ~(3 << 61) for c in kept for p, a in zip(c.ck, c.age) if p != NONE])
                case(name, all(a <= most + 17 for a in d["ages"]), f"the clock goes on from an age left out: {d['ages']}")
        want = head(len(places.kept) + 1) + b"".join(c.stored() for c in places.kept + [places.current])
        case(name, path.read_bytes().startswith(want), "written again the file is another")

    # (all of one length: the stand-in for the caches writes their first and last word only)
    good = [talk(i, 300, [256, 10], [40 + i, 7]) for i in range(5)]
    n, top = 300, 1 << 48
    tables = [                                  # positions, ages, whether it is a sequence
        ("as the engine leaves them", [100, 256, 50], [2, 3, 1], True),
        ("at the first and the last position", [1, n], [1, 2], True),
        ("with every slot in use", list(range(16, 0, -1)), list(range(16, 0, -1)), True),
        ("the marks of an age", [100, 200, 300], [5 | 1 << 61, 6 | 1 << 62, 7 | 3 << 61], True),
        ("marks that hide an older age", [100, 200], [5 | 3 << 61, 4 | 1 << 61], False),
        ("the highest age", [100], [top - 1], True),
        ("an age beyond it", [100], [top], False),
        ("an age beyond it in the last slot", list(range(1, 17)), list(range(1, 16)) + [top], False),
        ("an age with its highest bit", [100], [5 | 1 << 63], False),
        ("a position behind the end", [n + 1], [1], False),
        ("a position far behind the end", [100, 2 ** 40], [1, 2], False),
        ("the position -2", [NONE - 1], [1], False),
        ("the position 0", [0], [1], False),
        ("a position twice", [100, 100], [1, 2], False),
        ("a position twice, the newer first", [100, 100], [2, 1], False),
        ("an age twice", [100, 200], [3, 3], False),
        ("an age twice, the later first", [200, 100], [3, 3], False),
        ("a later position with an older age", [100, 200, 150], [1, 3, 4], False),
        ("a fault in the last slot", list(range(1, 16)) + [n + 1], list(range(1, 17)), False),
        ("the last slot against the first", list(range(2, 17)) + [1], list(range(1, 17)), False),
    ]
    for name, ck, age, right in tables:
        c = talk(9, n, ck, age)
        reads(f"checkpoints: {name}", [good[0], c, good[1]], [] if right else [1])
    for at, what in ((0, "first"), (150, "150th"), (n - 1, "last")):
        for wrong, right in ((VOCAB - 1, True), (VOCAB, False), (2 ** 31, False), (2 ** 32 - 1, False)):
            c = talk(9, n, [256], [3])
            c.ids[at] = wrong
            reads(f"the id {wrong} as the {what}", [good[0], c, good[1]], [] if right else [1])
    bad = [talk(20 + i, n, [n + 1], [1 << 61]) for i in range(3)]
    reads("the first and the last are bad", [bad[0], good[0], good[1], bad[1]], [0, 3])
    reads("two in a row", [good[0], bad[0], bad[1], good[1]], [1, 2])
    reads("one that is passed over is not looked at", [bad[0], *good[:4]], [0])
    reads("five, the last is bad: the first does not come back for it", [*good[:4], bad[0]], [4])
    reads("16 places", [good[0], bad[0], *good[1:]], [1], 16)
    path.write_bytes(head(3) + b"".join(c.stored() for c in bad) + TRAILER)
    done = run(binary, ["-k", path], [struct.pack("<Q", 5), struct.pack("<Q", 6)])
    case("all are bad", done.returncode == 0 and done.stderr.startswith(LEFT_OUT * 3) and b"read 0 kept" in done.stdout
         and not Reader(done.stderr[3 * len(LEFT_OUT):]).dump()["kept"], repr(done.stdout))
    path.unlink()


def ngrams(binary, rng, tmp):
    """The n-gram tokens at the end of the file (ng_save, ng_read, corp_add in src/gen.s)."""
    path = tmp / "grams.bin"
    talk = Conversation([1000] * 300, rng)
    before, read = head(1) + talk.stored(), struct.pack("<Q", 5)

    def table(ids):
        """Where the token after the latest place of every four tokens lies, by their hash."""
        t, v = np.zeros(GRAMS, "<u4"), np.asarray(ids, np.uint64)
        if len(v) > 3:
            h = np.zeros(len(v) - 3, np.uint64)
            for i, factor in enumerate((0x9e3779b1, 0x85ebca6b, 0xc2b2ae35, 0x27d4eb2f)):
                h = (h ^ v[i:len(v) - 3 + i]) * np.uint64(factor) & np.uint64(0xffffffff)
            t[(h >> np.uint64(12)).astype(np.int64)] = np.arange(4, len(v) + 1)     # (of equal ones the last stays)
        return t

    def holds(name, done, ids, says):
        ok = done.returncode == 0 and says in done.stdout and len(done.stderr) == 8 + 4 * len(ids) + 4 * GRAMS
        case(name, ok, f"status {done.returncode}, {len(done.stderr)} bytes; it says {done.stdout!r}")
        if ok:
            got = np.frombuffer(done.stderr, "<u4", offset=8)
            case(name, struct.unpack_from("<Q", done.stderr)[0] == len(ids) and np.array_equal(got[:len(ids)], ids)
                 and np.array_equal(got[len(ids):], table(ids)), "other tokens, or another index of them")

    texts = [np.array([rng.randrange(top) for _ in range(n)], "<u4")
             for n, top in ((1, VOCAB), (3, VOCAB), (4, VOCAB), (5, VOCAB), (5000, 6), (3001, VOCAB))]
    for ids in texts:
        path.unlink(missing_ok=True)
        run(binary, ["-k", path], [talk.order(), struct.pack("<2Q", 11, len(ids)) + pad(ids), struct.pack("<Q", 4)])
        case(f"{len(ids)} n-gram tokens written", path.exists() and path.read_bytes() == before + trailer(ids), "another file")
        path.write_bytes(before + trailer(ids))
        holds(f"{len(ids)} n-gram tokens read", run(binary, ["-k", path], [read, struct.pack("<Q", 12)]), ids,
              b"loaded n-gram tokens: %d\n" % len(ids))
    full = np.resize(texts[-1], GRAMS)          # as many as there can be
    with np.errstate(over="ignore"):
        path.write_bytes(before + trailer(full))
    holds("as many n-gram tokens as there can be", run(binary, ["-k", path], [read, struct.pack("<Q", 12)]), full,
          b"loaded n-gram tokens: %d\n" % GRAMS)

    ids = texts[4]
    whole = trailer(ids)
    faults = [("an id changed", whole[:24 + 400] + struct.pack("<I", 7) + whole[24 + 404:]),
              ("another checksum", trailer(ids, total=checksum(ids) ^ 1)),
              ("a checksum with a bit above its 32", trailer(ids, total=checksum(ids) | 1 << 32)),
              ("one token fewer than it says", trailer(ids, count=len(ids) + 1)),
              ("one token more than it says", trailer(ids, count=len(ids) - 1)),
              ("a count beyond the memory", trailer(np.append(full, 5))),
              ("a count of 2^62", trailer(ids, count=2 ** 62)),
              ("a count of 2^64 - 1", trailer(ids, count=NONE)),
              ("another name", b"q4ng0002" + whole[8:]),
              ("cut behind the count", whole[:16]), ("cut in the tokens", whole[:-1]), ("no tokens", whole[:24])]
    for at in (0, len(ids) - 1):                # an id beyond the vocabulary, the checksum right
        for wrong in (VOCAB, 2 ** 32 - 1):
            c = ids.copy()
            c[at] = wrong
            faults.append((f"the id {wrong} at {at}", trailer(c)))
    for name, end in faults:
        path.write_bytes(before + end)
        done = run(binary, ["-k", path], [read, struct.pack("<Q", 12)])
        holds(f"n-gram tokens: {name}", done, [], b"ignored invalid n-gram trailer\n")
        done = run(binary, ["-k", path], [read, struct.pack("<Q", 6)])
        case(f"n-gram tokens: {name}: the conversation stays", done.returncode == 0
             and [k[:2] for k in Reader(done.stderr).dump()["kept"]] == [(300, 1000)], repr(done.stdout))
    c = ids.copy()
    c[9] = VOCAB - 1
    path.write_bytes(before + trailer(c))
    holds("the last id of the vocabulary", run(binary, ["-k", path], [read, struct.pack("<Q", 12)]), c, b"loaded n-gram tokens: 5000\n")
    path.unlink()


def files(binary, rng, tmp):
    path = tmp / "kept.bin"
    many = [Conversation([1000 + i] * rng.choice([256, 257, 299, 300]), rng) for i in range(N_PARK + 2)]
    read, dump = struct.pack("<Q", 5), struct.pack("<Q", 6)

    def reads(name, data, count, expected, says):
        path.write_bytes(data)
        done = run(binary, ["-k", path] + ([] if count is None else ["-c", count]), [read, dump])
        if done.returncode:
            case(name, False, f"status {done.returncode}")
            return
        got = [k[:2] for k in Reader(done.stderr).dump()["kept"]]
        want = [k[:2] for k in kept_of(expected)]
        case(name, got == want and says in done.stdout, f"kept are {got}, expected {want}; it says {done.stdout!r}")

    # What it writes: the kept ones, the oldest first, then the current one.
    for count, n in ((None, 5), (None, 3), (1, 2), (16, 17)):
        orders = []
        for c in many[:n]:
            orders += [struct.pack("<3Q", 2, c.n, 0) + pad(c.ids), c.order()]
        path.unlink(missing_ok=True)
        done = run(binary, ["-k", path] + ([] if count is None else ["-c", count]), orders + [struct.pack("<Q", 4)])
        want = head(n) + b"".join(c.stored() for c in many[:n]) + TRAILER
        got = path.read_bytes() if path.exists() else b""
        case(f"the file of {n} conversations, -c {count}", done.returncode == 0 and got == want
             and b"q4asm: kept %d conversations" % n in done.stdout,
             f"status {done.returncode}, {len(got)} bytes, expected {len(want)}; it says {done.stdout!r}")
        case("no other file is left", [p.name for p in tmp.glob("kept.bin*")] == ["kept.bin"], "")

    # What it reads.  Five conversations: what four places write, as the builds before -c did.
    for count, places in ((None, 4), (1, 1), (3, 3), (5, 5), (16, 16)):
        for n in (0, 1, 4, 5, N_PARK + 1):
            for end in (b"", TRAILER):
                kept = many[:n][-places:]
                reads(f"a file of {n} conversations, {places} places", head(n) + b"".join(c.stored() for c in many[:n]) + end,
                      count, kept, b"q4asm: read %d kept conversations\n" % len(kept))
    reads("more conversations than any -c writes", head(N_PARK + 2) + b"".join(c.stored() for c in many), 16, [], REFUSED)
    for count in (2 ** 32, 2 ** 63, NONE):
        reads(f"a count of {count}", head(count) + many[0].stored(), None, [], REFUSED)

    # And that what was read is what was written, when it comes back (one place and four).
    for count, places in ((None, 4), (1, 1)):
        path.write_bytes(head(5) + b"".join(c.stored() for c in many[:5]))
        model = Places(places)
        model.kept = many[5 - places:5]
        orders = [read]
        states = []
        for c in many[5 - places:5]:
            prompt = np.append(c.ids, 7).astype("<u4")
            orders += [switch_order(model, prompt), dump]
            model.switch(prompt)
            states.append((list(model.kept), model.current))
        done = run(binary, ["-k", path] + ([] if count is None else ["-c", count]), orders)
        case("coming back from a file", done.returncode == 0, f"status {done.returncode}")
        if done.returncode == 0:
            reader = Reader(done.stderr)
            for model.kept, model.current in states:
                compare(f"coming back from a file, {places} places", reader.dump(), model, ends=False)

    # Damaged files.  Cut: at the border of every part of every conversation, one byte before
    # and behind it, and at random places; with four places (the first is passed over) and 16.
    parts, borders = [head(5)], []
    for c in many[:5]:
        whole, used = c.stored(), sum(p != NONE for p in c.ck)
        cuts = [0, 8, 8 + len(pad(c.ids)), 8 + len(pad(c.ids)) + 256]
        cuts += [cuts[-1] + STATE * i for i in range(1, used + 2)]
        borders += [sum(map(len, parts)) + x for x in cuts]
        parts.append(whole)
    data = b"".join(parts)
    cuts = sorted({x + d for x in borders + [len(data)] for d in (-1, 0, 1) if x + d < len(data)}
                  | {rng.randrange(len(data)) for _ in range(20)} | {0, 1, 63})
    if len(cuts) > 70:
        cuts = sorted(rng.sample(cuts, 70))
    for cut in cuts:
        reads(f"a file cut at byte {cut}", data[:cut], rng.choice([None, 1, 16]), [], REFUSED)
    for field in range(7):
        bad = bytearray(data)
        bad[8 * field] ^= 1
        reads(f"another field {field} of the header", bytes(bad), None, [], REFUSED)
    second = 64 + len(many[0].stored())
    for at, what in ((64, "first (passed over)"), (second, "second")):
        for n in (0, MAX_CTX + 1, 2 ** 40, 2 ** 63, NONE):
            reads(f"a length of {n} in the {what} conversation", data[:at] + struct.pack("<Q", n) + data[at + 8:],
                  None, [], REFUSED)
    # (Both kinds of file above end early and would be refused for that too: that nothing was
    # read for such a length shows in the memory of the place.)
    for n in (MAX_CTX, MAX_CTX + 1, 2 ** 40):
        for count, which in ((None, 1), (16, 0)):       # passed over: place N_PARK; else place 0
            path.write_bytes(head(5) + struct.pack("<Q", n) + struct.pack("<I", 77) * (2 * MAX_CTX))
            done = run(binary, ["-k", path] + ([] if count is None else ["-c", count]), [read, struct.pack("<Q", 10)])
            got = struct.unpack("<2Q", done.stderr) if len(done.stderr) == 16 else None
            want = tuple(77 if i == which and n <= MAX_CTX else 0 for i in (0, 1))
            case(f"a length of {n}: its ids are read only up to MAX_CTX", done.returncode == 0 and got == want, f"{got}, expected {want}")
    reads("a damaged end leaves the conversations", data + TRAILER[:20], None, many[1:5], b"ignored invalid n-gram trailer")
    path.unlink()
    done = run(binary, ["-k", path], [read, dump])
    case("no file", done.returncode == 0 and not done.stdout and not Reader(done.stderr).dump()["kept"], repr(done))

    # The end of the server.
    c = many[0]
    for dirty in (0, 1):
        path.write_bytes(b"as it was")
        done = run(binary, ["-k", path], [c.order(), struct.pack("<2Q", 7, dirty)])
        same, said = path.read_bytes() == b"as it was", b"the file of kept conversations is not written" in done.stdout
        case(f"the end with keep_dirty = {dirty}", done.returncode == 0 and same == said == (not dirty), repr(done))
    done = run(binary, [], [c.order(), struct.pack("<4Q", 7, 0, 7, 1)])
    case("the end without -k", done.returncode == 0 and not done.stdout, repr(done))
    path.unlink()


def connected(objects):
    """The two routines whose callers the driver does not run: serve and hp_check need a model."""
    for name, routine in (("http.o", "keep_stop"), ("zhparam.o", "lossy_id")):
        out = subprocess.run(["objdump", "-r", str(objects / name)], capture_output=True, text=True, check=True).stdout
        case(f"{name} calls {routine}", any(routine in line for line in out.splitlines()), "no such call")


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    rng = random.Random(1226)
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        binary = build(Path(sys.argv[1]), tmp)
        connected(Path(sys.argv[1]))
        named(binary, rng)
        back = sum(orders_at_random(binary, rng, count, steps)
                   for count, steps in ((None, 300), (1, 150), (2, 150), (16, 400)))
        case("conversations came back at random", back > 100, f"{back} times")
        files(binary, rng, tmp)
        damaged_tables(binary, rng, tmp)
        ngrams(binary, rng, tmp)
        for lossy in (None, 4, 5, 6):
            done = run(binary, [] if lossy is None else ["-q", lossy], [struct.pack("<2Q", 8, 123456789012345)])
            want = 123456789012345 if lossy is None else (123456789012345 * 1000003 % 2 ** 64) ^ lossy
            case(f"the id of the weights with -q {lossy}", done.stderr == struct.pack("<Q", want), repr(done.stderr))
        done = run(binary, [], [struct.pack("<Q", 9)])
        case("state_save and state_restore", done.stderr == struct.pack("<Q", 1), f"status {done.returncode}, {done.stderr!r}")
    if failures:
        sys.exit(f"T-KEEP: {failures} of {cases} comparisons failed")
    print(f"T-KEEP: {cases} comparisons: which conversation gives way with 1, 2, 4 and 16 places ({back} came back in "
          "the random orders), the file and its n-gram tokens written, read and damaged, the end of the server, the id with -q, the copy of the state")


if __name__ == "__main__":
    main()
