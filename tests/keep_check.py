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
- the bound on the memory of all places together: random orders with a small one, in which
  conversations give way for lack of memory, the one that comes back never, and the memory
  the program really had in use stays below it; a file that holds more than the bound; the
  caches of the second fiber given back; two long requests at once, whose own caches the
  places make room for (park_begin);
- the file that the program for the GPU writes with -k (gpu/keep.h, compiled alone; without a
  C compiler it is not asked): its bytes are those the engine writes, but for the n-gram tokens, and the engine reads it;
  nobody who has an older file open can read it, and that one stays when the writing fails;
- that the end of the server leaves a current file alone, that -q changes the id of the
  weights, and that state_save and state_restore copy every byte.

usage: keep_check.py <directory of the objects>
"""
import os
import random
import re
import resource
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

import objtools

N_CK, STATE, N_PARK, PARK_MIN, KEEP_SHORT = 16, 4096, 16, 256, 4096
KEEP_OWN, KEEP_SAME, KEEP_OVER = 1024, 256, 4         # zpark.s: a short one so long with so many tokens no other has goes last, so often
MAX_CTX = int(re.search(r"^\.equ MAX_CTX, (\d+)", Path("src/defs.inc").read_text(), re.M).group(1))
A_TOKEN = 11 * (2 * 1024 + 512 // 4)    # bytes of the caches a token
VOCAB, GRAMS = 320000, 1 << 20          # the vocabulary of the driver; the n-gram tokens kept (CORP_BITS)
NONE = 2 ** 64 - 1
NOT_KEPT = b"inferasm: a conversation is not kept: with the one that comes back it is longer than -c allows memory for\n"
STAND_INS = ("state_save", "state_restore", "ctx_save", "ctx_load", "model_reset")
SLOW = float(os.environ.get("CHECK_SLOW", 1))     # limits of time, times this: a slow machine or an emulator
failures = cases = 0


def case(name, ok, detail=""):
    global failures, cases
    cases += 1
    if not ok:
        failures += 1
        print(f"T-KEEP: {name}: {detail}")


def build(objects, tmp):
    sh = objtools.tools(objects)
    sh("as", "--64", "-I", "src", "-o", tmp / "driver.o", "tests/keep_driver.s")
    sh("objcopy", *(f"--redefine-sym={n}=kt_{n}" for n in STAND_INS),
       *(f"--globalize-symbol={n}" for n in ("ck_pos", "ck_age", "ck_mem", "corp", "corp_n", "corp_tab", "corp_add")),
       objects / "gen.o", tmp / "gen.o")
    sh("objcopy", *(f"--globalize-symbol={n}" for n in ("sets", "st_r", "mtp_h", "prev1", "prev2")),
       objects / "model.o", tmp / "model.o")
    sh("objcopy", "--redefine-sym", "expf=keep_test", objects / "main.o", tmp / "main.o")
    sh("objcopy", "--redefine-sym=ctx_save=kt_ctx_save", "--redefine-sym=ctx_load=kt_ctx_load",
       objects / "zserve.o", tmp / "zserve.o")
    own = ("gen.o", "model.o", "main.o", "zserve.o")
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
        self.kept = self.over = 0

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
        self.most, self.gone = None, 0          # the bound in tokens, and how many gave way for it

    def room(self, n, stays=0):
        if self.most is None:
            return True
        if n + stays > self.most:
            return False
        while sum(k.n for k in self.kept) + stays + n > self.most:
            long = [k for k in self.kept if k.n >= KEEP_SHORT]
            self.kept.remove((long or self.kept)[0])
            self.gone += 1
        return True

    def keep(self, stays=0):
        c = self.current
        if len(self.kept) == self.places:
            short = [k for k in self.kept if k.n < KEEP_SHORT]
            alike = [k for k in short if k.n < KEEP_OWN or k.over >= KEEP_OVER or
                     any(common(k.ids, o.ids) >= KEEP_SAME for o in self.kept + [c] if o is not k)]
            gone = (alike or short or self.kept)[0]
            for k in self.kept[:self.kept.index(gone)] if short else []:
                k.over += k.n < KEEP_SHORT
            self.kept.remove(gone)
        c.over = 0
        if self.room(c.n, stays):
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
            self.keep(best.n if best else 0)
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
                          capture_output=True, timeout=100 * SLOW)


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


def beginnings(binary, rng):
    """Of the short conversations the last to give way is one of 1,024 tokens or more whose first 256
    no other one has.  A request is (length, what it begins with, for how many tokens); the
    last one is the current conversation, the one before it is what is kept when one gives way.
    It is passed over four times at the most."""
    a = lambda n, same=300: (n, 1, same)
    table = [
        ("a beginning of its own", [(1500, 0, 0), a(1600), a(1700), a(1800), a(1900), (300, 0, 0)], [1500, 1700, 1800, 1900]),
        ("and so again", [(1500, 0, 0), *(a(1600 + i) for i in range(5)), (300, 0, 0)], [1500, 1602, 1603, 1604]),
        ("passed over four times", [(1500, 0, 0), *(a(1600 + i) for i in range(7)), (300, 0, 0)], [1500, 1604, 1605, 1606]),
        ("and no more", [(1500, 0, 0), *(a(1600 + i) for i in range(8)), (300, 0, 0)], [1604, 1605, 1606, 1607]),
        ("the one that is being kept has it too: not the oldest goes",
         [(1500, 0, 0), a(1600), (1700, 0, 0), (1800, 0, 0), a(1900), (300, 0, 0)], [1500, 1700, 1800, 1900]),
        ("where each has its own, the younger ones are not passed over",
         [*((1500 + i, 0, 0) for i in range(7)), a(1600), a(1601), a(1602), (300, 0, 0)], [1504, 1505, 1506, 1602]),
        ("the one that is being kept has it too", [a(1500), (1600, 0, 0), (1700, 0, 0), (1800, 0, 0), a(1900), (300, 0, 0)],
         [1600, 1700, 1800, 1900]),
        ("only the one before it has it: that one goes", [(1500, 0, 0), a(1600), (1700, 0, 0), a(1800), (1900, 0, 0), (300, 0, 0)],
         [1500, 1700, 1800, 1900]),
        ("each has its own: the oldest", [(1500 + i, 0, 0) for i in range(5)] + [(300, 0, 0)], [1501, 1502, 1503, 1504]),
        ("255 tokens alike are not enough", [a(1500, 255), a(1600, 255), (1700, 0, 0), (1800, 0, 0), (1900, 0, 0), (300, 0, 0)],
         [1600, 1700, 1800, 1900]),
        ("256 are", [(1500, 0, 0), a(1600, 256), a(1700, 256), (1800, 0, 0), (1900, 0, 0), (300, 0, 0)], [1500, 1700, 1800, 1900]),
        ("1,023 tokens are not worth it", [(1100, 0, 0), (1023, 0, 0), (1200, 0, 0), (1300, 0, 0), (1400, 0, 0), (300, 0, 0)],
         [1100, 1200, 1300, 1400]),
        ("1,024 are", [(1100, 0, 0), (1024, 0, 0), (1200, 0, 0), (1000, 0, 0), (1400, 0, 0), (300, 0, 0)], [1100, 1024, 1200, 1400]),
        ("a long one stays, whatever it begins with", [a(5000), a(6000), (1500, 0, 0), a(7000), a(8000), (300, 0, 0)],
         [5000, 6000, 7000, 8000]),
        ("a long one has it: the short one goes", [(1500, 0, 0), a(1600), a(5000), (1700, 0, 0), (1800, 0, 0), (300, 0, 0)],
         [1500, 5000, 1700, 1800]),
        ("256 tokens in all are enough to have it", [(1500, 0, 0), (1600, 0, 0), a(1700, 256), a(1800, 256), a(256, 256), (300, 0, 0)],
         [1500, 1600, 1800, 256]),
    ]
    for name, requests, expected in table:
        orders = []
        for i, (n, kind, same) in enumerate(requests):
            ids = [100000 + i] * n
            if kind:
                ids[:same] = [90000 + kind] * same
            # (park_switch gets a prompt that shares nothing; the conversation is what it becomes)
            orders += [struct.pack("<3Q", 2, 256, 0) + pad(np.full(256, 110000 + i, "<u4")), Conversation(ids, rng).order()]
        done = run(binary, [], orders[:-1] + [struct.pack("<Q", 6)])
        if done.returncode:
            case(name, False, f"status {done.returncode}")
            continue
        got = [k[0] for k in Reader(done.stderr).dump()["kept"]]
        case(name, got == expected, f"kept are {got}, expected {expected}")


def orders_at_random(binary, rng, count, steps, alike=False):
    """Requests as a server gets them: new conversations, the next turn of an earlier one,
    a prompt that leaves an earlier one in its middle, the end of one on the second fiber.
    alike: many of them begin as others do."""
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
            if alike and len(prompt) >= 256 and rng.random() < 0.6:     # (what chat.s does with a second
                same = rng.choice([255, 256, 256, 700])                 # park_switch is not done here)
                prompt = prompt.copy()
                prompt[:same] = 400000 + rng.randrange(3)
            places.current = Conversation(prompt, rng)      # as after the reading and the answer
            all_.append(places.current)
            orders.append(places.current.order())
        orders.append(struct.pack("<Q", 6))
        models.append((list(places.kept), places.current, None, None))
    name = f"{count or 'no -c: 4'} places, {steps} requests at random{', many begin alike' * alike}"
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


def measured(binary, options, orders, tmp):
    """-> status, what the driver wrote, the most memory it had in use, less that of its input.
    It says itself how much (order 15): what wait4 tells has the memory of this Python in it."""
    done = run(binary, options, [*orders, struct.pack("<Q", 15)])
    at = done.stderr.rfind(b"Name:\t")
    if done.returncode or at < 0:
        return done.returncode or "no memory", done.stderr, 0
    used = int(re.search(rb"VmHWM:\s+(\d+) kB", done.stderr[at:]).group(1)) * 1024
    return 0, done.stderr[:at], used - sum(map(len, orders))


# What may be in use beside the caches: the logits and checkpoints of the places.
BESIDE = 10 << 20


def bound(binary, rng, tmp):
    """All places together hold the caches of so many tokens at the most (park_room)."""
    most, gave, lost = 14000, 0, 0
    _, _, bare = measured(binary, [], [struct.pack("<2Q", 13, most), Conversation([1] * 300, rng).order()], tmp)
    for count in (None, 1, 2):
        places, orders, models, all_ = Places(count or 4), [struct.pack("<2Q", 13, most)], [], []
        places.most = most
        for step in range(150):
            kind = rng.random()
            if kind < 0.1:
                places.park()
                orders.append(struct.pack("<Q", 3))
            elif kind < 0.2:                    # -K: the copy of the current one needs room too
                orders.append(rng.choice([struct.pack("<Q", 4), struct.pack("<2Q", 7, 1)]))     # or the end
                if places.current and places.current.n >= PARK_MIN:
                    places.room(places.current.n)
            else:
                if kind < 0.5 or not all_:
                    n = rng.choice([300, 2000, rng.randrange(4097, 9000), rng.randrange(4097, 9000)])
                    prompt = np.array([200000 + step] + [rng.randrange(1000) for _ in range(n - 1)], "<u4")
                else:
                    old = rng.choice(all_[-2 * places.places - 2:])
                    stay = old.n if kind < 0.85 else rng.randrange(1, old.n + 1)
                    prompt = np.concatenate([old.ids[:stay], np.full(rng.randrange(1, 300), 300000 + step, "<u4")])[:9000]
                lengths = [common(k.ids, prompt) for k in places.kept]
                if lengths and lengths.count(max(lengths)) > 1 and max(lengths) > 0:
                    continue
                orders.append(switch_order(places, prompt))
                had = places.current, len(places.kept)
                places.switch(prompt)
                lost += places.back and had[0] is not None and had[0] not in places.kept and had[0].n >= PARK_MIN
                places.current = Conversation(prompt, rng)
                all_.append(places.current)
                orders.append(places.current.order())
            orders.append(struct.pack("<Q", 6))
            models.append((list(places.kept), places.current))
        name = f"{count or 'no -c: 4'} places with memory for {most} tokens"
        path = tmp / "bound"
        status, wrote, used = measured(binary, ["-k", path] + ([] if count is None else ["-c", count]), orders, tmp)
        case(name, status == 0, f"status {status}")
        reader = Reader(wrote)
        for i, (kept, current) in enumerate(models if not status else ()):
            model, before = Places(count or 4), failures
            model.kept, model.current = kept, current
            while wrote.startswith(NOT_KEPT, reader.at):
                reader.at += len(NOT_KEPT)
            compare(f"{name}, record {i}", reader.dump(), model)
            if failures > before:
                break
        case(name, used < bare + most * A_TOKEN + BESIDE, f"{used >> 20} MiB in use, {bare >> 20} without conversations, "
             f"the bound is {most * A_TOKEN >> 20} more")
        gave += places.gone
    case("conversations gave way for lack of memory", gave > 20, gave)
    case("and some were not kept because the one coming back stays", lost > 0, lost)
    # Two orders that the random ones may miss (requests as in named, all of other texts).
    for what, count, requests, expected in (
            ("the one coming back is the oldest, a newer one gives way", None, [6000, 5000, 5500, "=0"], [5500]),
            ("the place of one that was not kept is filled by the next", 1, [8000, 8500, "=0", 300], [8000])):
        orders, seen = [struct.pack("<2Q", 13, most)], []
        for r in requests:
            new = not isinstance(r, str)
            c = Conversation([400000 + len(seen)] * r, rng) if new else seen[int(r[1:])]
            orders.append(struct.pack("<3Q", 2, c.n, 0) + pad(c.ids))
            if new:
                seen.append(c)
                orders.append(c.order())
        status, wrote, used = measured(binary, ["-c", count or 4], orders + [struct.pack("<Q", 6)], tmp)
        while wrote.startswith(NOT_KEPT):
            wrote = wrote[len(NOT_KEPT):]
        got = [k[0] for k in Reader(wrote).dump()["kept"]] if status == 0 else status
        case(what, got == expected and used < bare + most * A_TOKEN + BESIDE, f"kept are {got}, expected {expected}; {used >> 20} MiB in use")
    # A file that holds more than the bound: the oldest ones give way while it is read.
    many = [Conversation([500 + i] * (1000 + i), rng) for i in range(5)]
    path.write_bytes(head(5) + b"".join(c.stored() for c in many))
    for count, limit, left in ((None, 2500, many[3:]), (2, 1500, many[4:]), (2, 2500, many[3:]), (None, 9000, many[1:])):
        status, wrote, used = measured(binary, ["-k", path, "-c", count or 4], [struct.pack("<2Q", 13, limit), struct.pack("<2Q", 5, 6)], tmp)
        got = [k[0] for k in Reader(wrote).dump()["kept"]] if status == 0 else status
        case(f"a file with more than the bound, {limit} tokens, -c {count or 4}", got == [c.n for c in left]
             and used < bare + limit * A_TOKEN + BESIDE, f"{got}, {used >> 20} MiB in use")
    path.unlink()
    # The bound as it is built in, with (-c and one more) times 131,072 tokens (written out here:
    # the memory a server is planned with).  The stand-ins touch two words of the caches.
    for count, requests in ((None, [250000] * 5), (None, [140000] * 6), (None, [131072] * 6), (2, [250000, 140000, 5000]),
                            (1, [250000, 200000, "=0"]), (1, [131072, 131071, "=0"]), (16, [262143] * 10)):
        model, orders, seen = Places(count or 4), [], []
        model.most = ((count or 4) + 1) * 131072
        for r in requests:
            c = Conversation([500000 + len(seen)] * r, rng) if not isinstance(r, str) else seen[int(r[1:])]
            orders.append(switch_order(model, c.ids))
            model.switch(c.ids)
            if not isinstance(r, str):
                seen.append(c)
                orders.append(c.order())
                model.current = c
        done = run(binary, ["-c", count or 4], orders + [struct.pack("<Q", 6)])
        wrote = done.stderr
        while wrote.startswith(NOT_KEPT):
            wrote = wrote[len(NOT_KEPT):]
        got = [k[0] for k in Reader(wrote).dump()["kept"]] if done.returncode == 0 else done.returncode
        case(f"the bound as built, -c {count or 4}, {requests}", got == [k.n for k in model.kept], f"kept are {got}, "
             f"expected {[k.n for k in model.kept]}")
    # The caches of the second fiber: what lies behind KEEP_FULL positions is given back.
    done = run(binary, [], [struct.pack("<Q", 14)])
    got = struct.unpack("<99Q", done.stderr) if len(done.stderr) == 792 else done
    case("the caches of the second fiber", got == (1, 0, 0) * 33, got)


class Shared(Places):
    """The places when the fibers' own caches count too (D104), written again from its text."""
    FULL, LONGEST, ANSWER = 131072, 262144, 32768

    def __init__(self, places, other=0):
        super().__init__(places)
        self.run, self.over = [0, other], 0
        self.idle = False               # the other fiber is there and has no request
        self.limit()

    def limit(self):
        built = (self.places + 1) * self.FULL
        self.most = max(built - max(0, sum(self.run) - 2 * self.FULL), min(built, self.LONGEST))

    def need(self, n, stays=0):
        self.run[0] = max(self.run[0], min(n, self.LONGEST))
        self.seen(0)
        while self.kept and sum(k.n for k in self.kept) + stays > self.most:
            self.kept.remove(([k for k in self.kept if k.n >= KEEP_SHORT] or self.kept)[0])
            self.over += 1

    def seen(self, n=None):
        """The own caches hold the current one, however long its answer was; the other fiber's
        are of no use when it has neither a request nor a sequence."""
        self.run[0] = max(self.run[0], (self.current.n if self.current else 0) if n is None else n)
        if self.idle and sum(self.run) > 2 * self.FULL:
            self.run[1] = 0
        self.limit()

    def begin(self, prompt, new):
        # park_switch, with room for the one that comes back between keeping and loading
        self.seen()
        self.switch(prompt)
        if self.back:
            self.need(self.current.n, self.current.n)
        there = max(len(prompt) + min(new, self.ANSWER), self.current.n if self.current else 0)
        if there <= self.FULL:
            self.run[0] = min(self.run[0], self.FULL)
        self.need(there)


# The rules are the same for both fibers, but the tables have a row for each.
SIDES = (("the first fiber runs", []), ("the second fiber runs", [struct.pack("<Q", 23)]))


def two_long(binary, rng):
    """Two long requests at once: what their own caches have beyond 2 * 131,072 tokens the places
    give up (park_begin, park_need, park_limit)."""
    lengths = [300, 5000, 60000, 98304, 98305, 131072, 140000, 200000, 250000, 262000]
    gave = made = floors = 0
    for count in (None, 1, 2, 3, 16):
        places = Shared(count or 4)
        orders, states, all_ = [], [], []
        for step in range(70):
            if rng.random() < 0.35:             # the other fiber begins or ends a request
                places.idle = rng.random() < 0.3
                places.run[1] = rng.choice([0, 100000, 131072] + [131073, 200000, 262144] * (not places.idle))
                orders.append(struct.pack("<3Q", 19, 0 if places.idle else rng.choice([1, 2, 4]), 0))
                orders.append(struct.pack("<3Q", 16, *places.run))
                places.need(0)                  # (it makes room when it begins, as the one here)
            if rng.random() < 0.55 or not all_:
                prompt = np.full(rng.choice(lengths), 200000 + step, "<u4")
            else:
                old = rng.choice(all_[-places.places - 3:])
                prompt = np.append(old.ids, np.full(rng.randrange(1, 90), 300000 + step, "<u4"))[:262143]
            new = rng.choice([1, 4096, 32768, 32769, 262144])
            shared = [common(k.ids, prompt) for k in places.kept]
            if shared and max(shared) > 0 and shared.count(max(shared)) > 1:
                continue
            orders.append(struct.pack("<4Q", 17, len(prompt), places.shared(prompt), new) + pad(prompt))
            places.begin(prompt, new)
            floors += places.most == places.LONGEST < (places.places + 1) * places.FULL
            orders += [struct.pack("<Q", 6), struct.pack("<Q", 18)]
            states.append((list(places.kept), places.current, list(places.run), places.most))
            # (one answer in ten is far longer than the room that was made for it)
            more = rng.choice([0] * 9 + [90000])
            places.current = Conversation(np.append(prompt, np.full(more, 400000 + step, "<u4"))[:262143], rng)
            all_.append(places.current)
            orders.append(places.current.order())
        gave, made = gave + places.over, made + places.gone
        name = f"two long requests, {count or 'no -c: 4'} places"
        done = run(binary, [] if count is None else ["-c", count], orders)
        case(name, done.returncode == 0, f"status {done.returncode}")
        reader = Reader(done.stderr)
        for i, (kept, current, runs, most) in enumerate(states if not done.returncode else ()):
            model, before = Places(count or 4), failures
            model.kept, model.current = kept, current
            while done.stderr.startswith(NOT_KEPT, reader.at):
                reader.at += len(NOT_KEPT)
            compare(f"{name}, record {i}", reader.dump(), model)
            *got, used, spare = reader.words(4)
            case(f"{name}, record {i}", got == runs and used <= most and not spare,
                 f"the fibers have {got}, expected {runs}; the places use {used} tokens of {most}, the spare one has {spare}")
            if failures > before:
                break
    case("the places gave up conversations for two long requests", gave > 5 and made > 5 and floors > 5, (gave, made, floors))
    for who, side in SIDES:
        # The end of a request of the second fiber (park_quit, of the one that runs): all its caches go back
        # when the two together are beyond the bound, else what lies behind 131,072.
        for runs, left in (((100000, 162144), (1, 0, 0)), ((100000, 162145), (0, 0, 0)), ((262144, 0), (1, 0, 0)),
                           ((262144, 131072), (1, 0, 0)), ((262144, 131073), (0, 0, 0))):
            done = run(binary, [], [*side, struct.pack("<3Q", 16, *runs), struct.pack("<Q", 14), struct.pack("<Q", 18)])
            got = struct.unpack("<103Q", done.stderr) if len(done.stderr) == 824 else done
            want = (min(runs[0], 131072) if left[0] else 0, runs[1])
            case(f"{who}: the caches of the fiber whose request ends beside {runs[1]} tokens", got[:99] == left * 33 and got[99:101] == want, got)

        # A request begins: what the caches hold behind 131,072 goes back when they were used beyond that and
        # this one does not need it; what lies below is the running sequence's and stays.
        for had, n, new, left in ((200000, 1000, 5, (1, 0, 0)), (131073, 1000, 130072, (1, 0, 0)), (131072, 1000, 5, (1, 2, 3)),
                                  (200000, 1000, 130073, (1, 0, 0)), (200000, 1000, 262144, (1, 0, 0)),
                                  (200000, 131073, 5, (1, 2, 3)), (200000, 99000, 40000, (1, 2, 3))):
            ids = np.arange(n + n % 2, dtype="<u4").tobytes()
            done = run(binary, [], [*side, struct.pack("<3Q", 16, had, 0), struct.pack("<4Q", 21, n, 0, new) + ids, struct.pack("<Q", 18)])
            got = struct.unpack("<103Q", done.stderr) if len(done.stderr) == 824 else done
            need = n + min(new, 32768)
            case(f"{who}: the caches at the start of a request of {n} + {new} tokens after {had}", got[:99] == left * 33 and
                 got[99] == (max(had, need) if need > 131072 else min(had, 131072)), got if len(got) < 9 else (got[:3], got[99:]))

        # Its caches when it has ended, while the first one needs more: they go back, but not while
        # it has a request, or no request but a sequence (the first fiber between two requests).
        for state, n, left in ((0, 0, (0, 0, 0)), (1, 0, (1, 2, 3)), (4, 0, (1, 2, 3)), (0, 5, (1, 2, 3))):
            done = run(binary, [], [*side, struct.pack("<3Q", 19, state, n), struct.pack("<3Q", 16, 0, 131072), struct.pack("<2Q", 20, 18)])
            got = struct.unpack("<103Q", done.stderr) if len(done.stderr) == 824 else done
            case(f"{who}: the caches of the other fiber in state {state} with {n} tokens", got[:99] == left * 33 and
                 got[99:101] == (200000, 0 if left == (0, 0, 0) else 131072), got)
        # With four fibers: what the caches have together counts, and those that go back are the ones of
        # fibers with neither a request nor a sequence, one after the other and no more than it takes.
        for third, fourth, other, want in (
                ((0, 0, 100000), (0, 0, 100000), (1, 0, 0), (0, 0)),
                ((0, 0, 100000), (0, 0, 50000), (1, 0, 0), (0, 50000)),
                ((0, 0, 0), (0, 0, 60000), (1, 0, 0), (0, 60000)),
                ((1, 0, 100000), (0, 0, 100000), (1, 0, 0), (100000, 0)),
                ((0, 7, 100000), (4, 0, 100000), (1, 0, 0), (100000, 100000)),
                ((0, 0, 100000), (0, 0, 100000), (0, 0, 50000), (0, 0))):
            done = run(binary, [], [*side, struct.pack("<3Q", 19, *other[:2]), struct.pack("<3Q", 16, 0, other[2]),
                                    struct.pack("<7Q", 24, *third, *fourth), struct.pack("<4Q", 17, 200000, 0, 5) + pad(np.arange(200000, dtype="<u4")),
                                    struct.pack("<Q", 25), struct.pack("<Q", 18)])
            got = struct.unpack("<6Q", done.stderr) if len(done.stderr) == 48 else done
            case(f"{who}: the caches of a third fiber {third} and a fourth {fourth} beside a request of 200,000 tokens",
                 got[:2] == want and got[2] == 200005, got)
    one_by_one(binary, rng)


def one_by_one(binary, rng):
    """Four places have the memory of 655,360 tokens, less what the two fibers have beyond 262,144
    together.  What each case keeps and what the fibers have is worked out by hand, here:"""
    def keep(*lengths):
        made = [Conversation([600000 + i] * n, rng) for i, n in enumerate(lengths)]
        return made, [o for c in made for o in (c.order(), struct.pack("<Q", 3))]

    def ask(name, orders, kept, runs, back=None, caches=False, options=(), says=b""):
        for who, side in SIDES:
            asked(f"{who}: {name}", [*side, *orders], kept, runs, back, caches, options, says)

    def asked(name, orders, kept, runs, back, caches, options, says):
        done = run(binary, list(options), [*orders, struct.pack("<Q", 18), struct.pack("<Q", 6)])
        wrote = re.sub(rb"inferasm: went on from \d+ tokens [^\n]*\n", b"", done.stderr)
        case(f"{name}: what it says", wrote.count(b"inferasm: ") == bool(says) and says in wrote, wrote[:300])
        wrote = re.sub(rb"inferasm: [^\n]*\n", b"", wrote)
        if done.returncode:
            return case(name, False, f"status {done.returncode}")
        reader = Reader(wrote)
        reader.at = 99 * 8 * caches
        got = reader.words(4)
        d = reader.dump()
        lengths = [k[0] for k in d["kept"]]
        room = 131072 * (options[1] + 1 if "-c" in options else 5)
        case(name, lengths == kept and got[:2] == runs and got[2] <= room - max(0, sum(runs) - 262144) and
             (back is None or d["n"] == back), f"kept are {lengths}, expected {kept}; the fibers have {got[:2]}, "
             f"expected {runs}; the current sequence has {d['n']}")

    # An answer ran on: the sequence has 200,000 tokens where its request made room for 32,768.
    # Keeping it, the places have 655,360 - 200,000 = 455,360 and not 622,592, so the oldest gives way.
    _, before = keep(250000, 100000)
    long = Conversation([700000] * 200000, rng)
    before += [long.order(), struct.pack("<3Q", 16, 32768, 262144)]
    ask("the end of a request whose answer ran on", [*before, struct.pack("<Q", 14)], [100000, 200000], (0, 262144), 0, True)
    prompt = np.arange(5000, dtype="<u4")
    ask("a copy of the other fiber's sequence after an answer that ran on",
        [*before, struct.pack("<5Q", 22, len(prompt), 4096, 0, 5) + pad(prompt)], [100000, 200000], (131072, 262144), 4096)
    # The copy is 4,096 tokens, but the prompt has 100,000 and its answer may have 30,000: the places
    # have 655,360 - 130,000 = 525,360, not 651,264, so one of 600,000 gives way.
    _, before = keep(250000, 200000, 150000)
    wide = np.arange(100000, dtype="<u4")
    ask("a copy makes room for the whole prompt and its answer",
        [*before, struct.pack("<3Q", 16, 0, 262144), struct.pack("<5Q", 22, len(wide), 4096, 0, 30000) + pad(wide)],
        [200000, 150000], (130000, 262144), 4096)
    # The other fiber has nothing but the caches of its last request.  They go back before the
    # current sequence is kept: 600,000 tokens fit into 655,360, but not into 655,360 - 68,928.
    _, before = keep(250000, 150000)
    before += [long.order(), struct.pack("<3Q", 19, 0, 0), struct.pack("<3Q", 16, 100000, 131072)]
    ask("the other fiber's caches go back before one gives way",
        [*before, struct.pack("<4Q", 17, len(prompt), 0, 5) + pad(prompt)], [250000, 150000, 200000], (200000, 0), 200000)
    # The oldest comes back while the places have too much: it does not give way for itself.
    # 200,000 + 262,144 leave 455,360 for 520,000 tokens: the next oldest goes.
    old, before = keep(200000, 250000, 70000)
    prompt = np.append(old[0].ids, np.full(20, 5, "<u4"))
    before += [Conversation([700000] * 100, rng).order(), struct.pack("<3Q", 16, 131072, 262144)]
    ask("the one that comes back is the oldest, and stays",
        [*before, struct.pack("<4Q", 17, len(prompt), 0, 5) + pad(prompt)], [70000], (200025, 262144), 200000)
    # The file is written while the answer of the last request ran on to 250,000 tokens: with the
    # copy that is made for it the places have 650,000 of 655,360, once the other fiber's caches are gone.
    _, before = keep(250000, 150000)
    before += [struct.pack("<3Q", 19, 0, 0), struct.pack("<3Q", 16, 130000, 131072), Conversation([700000] * 250000, rng).order()]
    ask("the file is written after an answer that ran on", [*before, struct.pack("<Q", 4)], [250000, 150000], (250000, 0),
        250000, options=("-k", "/nonexistent/file"))
    # Two long requests leave the four places 405,360 tokens: not enough for the one that comes
    # back and the current one, which is lost (with five places there is always enough).
    for count, kept, says in ((4, [], NOT_KEPT), (5, [250000], b"")):
        old, before = keep(200000)
        prompt = np.append(old[0].ids, np.full(20, 5, "<u4"))
        before += [Conversation([700000] * 250000, rng).order(), struct.pack("<3Q", 16, 250000, 262144)]
        ask(f"{count} places when a long one comes back beside two long requests",
            [*before, struct.pack("<4Q", 17, len(prompt), 0, 5) + pad(prompt)], kept, (250000, 262144), 200000,
            options=("-c", count), says=says)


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
LEFT_OUT = (b"inferasm: a conversation in the file of kept conversations has ids or checkpoints "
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
        case(name, b"inferasm: read %d kept conversations\n" % len(states[0][0]) in done.stdout, f"it says {done.stdout!r}")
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
             and b"inferasm: kept %d conversations" % n in done.stdout,
             f"status {done.returncode}, {len(got)} bytes, expected {len(want)}; it says {done.stdout!r}")
        case("no other file is left", [p.name for p in tmp.glob("kept.bin*")] == ["kept.bin"], "")

    # What it reads.  Five conversations: what four places write, as the builds before -c did.
    for count, places in ((None, 4), (1, 1), (3, 3), (5, 5), (16, 16)):
        for n in (0, 1, 4, 5, N_PARK + 1):
            for end in (b"", TRAILER):
                kept = many[:n][-places:]
                reads(f"a file of {n} conversations, {places} places", head(n) + b"".join(c.stored() for c in many[:n]) + end,
                      count, kept, b"inferasm: read %d kept conversations\n" % len(kept))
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


def from_gpu(objects, binary, rng, tmp):
    """The file that q4g -k writes: gpu/keep.h with the state and the caches of the driver."""
    compiler = shutil.which("gcc") or shutil.which("clang")
    if not compiler:
        return "no C compiler here: what q4g -k writes was NOT asked"
    subprocess.run([compiler, "-O1", "-Wall", "-Wno-unused-function", "-I", "gpu", "-o", tmp / "gpu", "tests/keep_gpu_driver.c"], check=True)
    path = tmp / "gpu" / "kept.bin"
    (tmp / "gpu").rename(tmp / "writer")
    path.parent.mkdir()
    old = bytes(9 << 20)                        # (longer than the new one)

    def alone():
        return [p.name for p in path.parent.iterdir()] == ["kept.bin"]

    def write(c, **more):
        return subprocess.run([tmp / "writer", path, str(STATE), "0", str(c.tag), str(c.tag + 1000000), *map(str, c.ids)], capture_output=True, **more)
    for n in (256, 257, 299, 302):              # (fewer than PARK_MIN the engine would not keep either)
        c = Conversation([rng.randrange(VOCAB) for _ in range(n)], rng, end=0)
        c.ck, c.age = [NONE] * N_CK, [0] * N_CK
        path.write_bytes(old)
        path.chmod(0o644)
        engine = path.parent / "kept.bin.tmp"   # what the engine is writing just now
        engine.write_bytes(b"of the engine")
        with open(path, "rb") as before:
            made = write(c)
            case(f"q4g -k, {n} tokens: who has the old file open", before.read() == old, "can read the new one")
        case(f"q4g -k, {n} tokens: the engine's new file", engine.exists() and engine.read_bytes() == b"of the engine", "is another")
        engine.unlink()
        case(f"q4g -k, {n} tokens: the file", made.returncode == 0 and path.read_bytes() == head(1) + c.stored(), f"other bytes {made.stderr!r}")
        case(f"q4g -k, {n} tokens: who can read it", path.stat().st_mode & 0o777 == 0o600, oct(path.stat().st_mode))
        case(f"q4g -k, {n} tokens: no other file is left", alone(), "")
        places = Places(4)
        places.kept = [c]
        prompt = np.append(c.ids, 7).astype("<u4")
        done = run(binary, ["-k", path], [struct.pack("<Q", 5), switch_order(places, prompt), struct.pack("<Q", 6)])
        read = done.returncode == 0 and b"inferasm: read 1 kept conversations\n" in done.stdout
        case(f"q4g -k, {n} tokens: the engine reads it", read, f"status {done.returncode}, it says {done.stdout!r}")
        if read:
            places.switch(prompt)
            compare(f"q4g -k, {n} tokens: it comes back", Reader(done.stderr).dump(), places, ends=False)

    def small():                                # a disk that is full after 1 MB
        signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
        resource.setrlimit(resource.RLIMIT_FSIZE, (1 << 20, 1 << 20))
    whole = path.read_bytes()
    made = write(c, preexec_fn=small)
    case("q4g -k on a full disk", made.returncode == 1 and b"is not complete" in made.stderr and path.read_bytes() == whole, f"status {made.returncode}, {made.stderr!r}, or the old file changed")
    case("q4g -k on a full disk: no other file is left", alone(), "")
    other = path.parent / "other"
    other.write_bytes(b"another file")
    path.unlink()
    path.symlink_to(other)
    made = write(c)
    case("q4g -k through a link", made.returncode == 0 and not path.is_symlink() and path.read_bytes() == whole and other.read_bytes() == b"another file", repr(made))
    path.unlink()
    path.symlink_to("/dev/null")
    case("q4g -k to what is no file", write(c).returncode == 0 and path.is_symlink(), "")
    path.unlink()

    # with the size of the engine's own state, as it stands in the object
    table = objtools.tools(objects)("objdump", "-t", objects / "model.o", capture_output=True, text=True).stdout
    at, section = re.search(r"^([0-9a-f]+) .* (\S+)\t[0-9a-f]+ state_size$", table, re.M).groups()
    objtools.tools(objects)("objcopy", "-O", "binary", "-j", section, objects / "model.o", tmp / "data")
    state = struct.unpack_from("<Q", (tmp / "data").read_bytes(), int(at, 16))[0]
    subprocess.run([tmp / "writer", path, "0", str(NONE - 4), "1", "1", "3", "4", "5"], check=True)
    data = path.read_bytes()
    want = bytearray(head(1, NONE - 4))
    want[32:40] = struct.pack("<Q", state)
    case("q4g -k: the header with the engine's state", data[:64] == want, f"{data[:64].hex()}, expected {want.hex()}")
    case("q4g -k: the length with the engine's state", len(data) == 64 + 8 + 16 + 256 + state + 11 * (3 * 2048 + 512), len(data))
    path.unlink()
    return "what q4g -k writes, and that it is read"


def connected(objects):
    sh = objtools.tools(objects)
    """The routines whose callers the driver does not run: serve and hp_check need a model."""
    for name, routine in (("http.o", "keep_stop"), ("http.o", "park_write"), ("http.o", "park_quit"), ("zserve.o", "park_room"),
                          ("zserve.o", "park_begin"), ("zserve.o", "park_ahead"), ("zserve.o", "run_seen"), ("gen.o", "park_back"),
                          ("zhparam.o", "lossy_id")):
        out = sh("objdump", "-r", objects / name, capture_output=True, text=True).stdout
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
        own = random.Random(141)                # (so that the orders of the other parts stay what they were)
        beginnings(binary, own)
        for count, steps in ((None, 300), (2, 150), (3, 300), (16, 400)):
            orders_at_random(binary, own, count, steps, alike=True)
        bound(binary, rng, tmp)
        two_long(binary, rng)
        files(binary, rng, tmp)
        damaged_tables(binary, rng, tmp)
        ngrams(binary, rng, tmp)
        gpu = from_gpu(Path(sys.argv[1]), binary, random.Random(185), tmp)
        for lossy in (None, 4, 5, 6):
            done = run(binary, [] if lossy is None else ["-q", lossy], [struct.pack("<2Q", 8, 123456789012345)])
            want = 123456789012345 if lossy is None else (123456789012345 * 1000003 % 2 ** 64) ^ lossy
            case(f"the id of the weights with -q {lossy}", done.stderr == struct.pack("<Q", want), repr(done.stderr))
        done = run(binary, [], [struct.pack("<Q", 9)])
        case("state_save and state_restore", done.stderr == struct.pack("<Q", 1), f"status {done.returncode}, {done.stderr!r}")
    if failures:
        sys.exit(f"T-KEEP: {failures} of {cases} comparisons failed")
    print(f"T-KEEP: {cases} comparisons: which conversation gives way with 1, 2, 4 and 16 places ({back} came back in "
          "the random orders), the bound on their memory, also beside two long requests, the file and its n-gram tokens written, read and damaged, the end of the server, the id with -q, the copy of the state; " + gpu)


if __name__ == "__main__":
    main()
