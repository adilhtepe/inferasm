#!/usr/bin/env python3
"""T-SAMPLE: the sampler (`sample` in src/gen.s) against its definition, without a model.

A program of its own (tests/sample_driver.s with build/gen.o and build/math.o) gives `sample` logits made here, at random and
by hand, and writes the token of every draw.  The definition is written again below, in double precision and with a sort:

- the k largest logits (top_k; outside 1 to 256 it is 256), of equal ones those of the lower tokens; their probabilities at
  temperature 1; of these the shortest beginning that has top_p of their sum; of these those with at least min_p of the
  largest probability; their weights at the temperature; and the one a number from [0, 1) falls on;
- the number is the state's next one (xorshift64*, one step a draw), so every draw has one right answer.  Where a sum of single
  precision may come out on the other side of a border than the exact one, both answers are taken, and how often is said;
- a temperature of 0 or less: the first of the largest logits, and the state stays;
- a token that is not wanted (ban_id) is never given while another may come;
- under a grammar only tokens it lets through count, and it is asked about those alone that would be taken: the number of
  questions is held to that too, with the short cuts of the sampler and without them (-G), for an answer in JSON and for a
  tool call, where the first byte of a token is looked at before.

No model needed; NumPy.  Usage: sample_check.py <directory with the objects> [<cases> [<seed>]]
"""
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np

import objtools

TOP = 256
CLOSE = 4e-5                        # of a sum: 256 additions in single precision, and expf
MASK = (1 << 64) - 1


def driver(objects, tmp):
    sh = objtools.tools(objects)
    sh("as", "--64", "-I", "src", "-o", tmp / "driver.o", "tests/sample_driver.s")
    parts = [tmp / "driver.o", objects / "gen.o", objects / "math.o", *objects.glob("page.o")]
    sh("ld", "-static", "-e", "_start", "--unresolved-symbols=ignore-all", "-o", tmp / "sample", *parts)
    return tmp / "sample"


def step(state):
    """xorshift64* -> the next state and the number in [0, 1) made of its upper 24 bits."""
    state ^= state >> 12
    state ^= state << 25 & MASK
    state ^= state >> 27
    return state, (state * 0x2545F4914F6CDD1D & MASK) >> 40


class Case:
    def __init__(s, logits, temp=1.0, top_p=1.0, min_p=0.0, top_k=0, plain=0, ban=-1, mode=0, draws=8, seed=1, may=None, first=None, some=b"", spec=None, exact=False):
        s.logits = np.asarray(logits, np.float32)
        s.n = len(s.logits)
        s.temp, s.top_p, s.min_p = (float(np.float32(v)) for v in (temp, top_p, min_p))
        s.top_k, s.plain, s.ban, s.mode, s.draws, s.seed = top_k, plain, ban, mode, draws, seed
        s.may, s.first, s.some, s.spec = may, first, some, spec if mode == 2 else s.n
        s.exact = exact                             # the sums up to top_p and min_p have no rounding: no tolerance there

    def __str__(s):
        return (f"{s.n} logits, temperature {s.temp:g}, top_p {s.top_p:g}, min_p {s.min_p:g}, top_k {s.top_k}, ban {s.ban}, "
                f"{('no grammar', 'JSON', 'a tool call')[s.mode]}{', -G' if s.plain else ''}")

    def written(s):
        out = struct.pack("<IIfffiIiIIQ", s.n, s.draws, s.temp, s.top_p, s.min_p, s.top_k, s.plain, s.ban, s.mode, s.spec, s.seed) + s.logits.tobytes()
        if s.mode:
            out += s.may.astype(np.uint32).tobytes()
        if s.mode == 2:
            bits = bytearray(32)
            for b in s.some:
                bits[b >> 3] |= 1 << (b & 7)
            out += s.first.astype(np.uint8).tobytes() + bytes(-s.n % 4) + bytes(bits)
        return out

    def expected(s):
        """-> for every draw the set of the right tokens; the questions to the grammar, or None; the state at the end."""
        l = s.logits.astype(np.float64)
        if 0 <= s.ban < s.n:
            l[s.ban] = -np.inf
        may = s.may.astype(bool) if s.mode else np.ones(s.n, bool)
        greedy = not s.temp > 0
        k = 1 if greedy else s.top_k if 1 <= s.top_k <= TOP else TOP
        looked = np.ones(s.n, bool)                 # those that the first byte does not rule out before the question
        if s.mode == 2 and not s.plain:
            looked = np.isin(s.first, list(s.some)) | (np.arange(s.n) >= s.spec)
        asks = None
        if s.mode:                                  # asked: who would be among the k largest so far
            asks, best = 0, [-np.inf] if greedy else []
            for i in range(s.n):
                if len(best) < k or l[i] > best[-1]:
                    asks += bool(looked[i])
                    if may[i]:
                        best = sorted([*best, l[i]], reverse=True)[:k]
        order = np.argsort(-l, kind="stable")
        order = order[may[order]][:k]
        if greedy:
            return [{int(order[0])}] * s.draws, asks, s.seed
        x = l[order] - l[order[0]]
        p = np.exp(x)
        total, sums = p.sum(), np.cumsum(p)
        want = s.top_p * total
        ends = set()
        if not s.exact:
            ends = {int(i) + 1 for i in np.nonzero(np.abs(sums - want) <= CLOSE * total)[0]}
            ends |= {min(e + 1, len(p)) for e in ends}
        ends.add(min(int(np.searchsorted(sums, want)) + 1, len(p)))
        keeps = set()
        for e in ends:                              # (p falls: those with at least min_p are a beginning too)
            keeps |= {max(1, int((p[:e] >= s.min_p * (1 + d)).sum())) for d in ((0,) if s.exact else (-1e-6, 0, 1e-6))}
        weights = np.exp(x / s.temp)
        right, state = [], s.seed
        for _ in range(s.draws):
            state, u = step(state)
            these = set()
            for e in keeps:
                sums = np.cumsum(weights[:e])
                at = u / (1 << 24) * sums[-1]
                these |= {int(order[min(int(np.searchsorted(sums, at + d * sums[-1], side="right")), e - 1)]) for d in (-CLOSE, 0, CLOSE)}
            right.append(these)
        return right, asks, state


def by_hand():
    up = np.arange(40, dtype=np.float32) / 8
    yield Case([3.0])
    yield Case([3.0, 2.0], temp=0)                                       # (no vocabulary has one token: `sample` looks at two)
    yield Case([1, 5, 5, 2, 5], temp=0)
    yield Case([1, 5, 5, 2, 5], temp=-1)
    yield Case([2.0] * 300, draws=400)                                   # equal ones: the 256 lower tokens
    yield Case([2.0] * 300, draws=60, top_k=7)
    yield Case([2.0] * 40, draws=400, top_p=0.5, exact=True)             # exactly at the border: 20 of 40
    yield Case([2.0] * 9 + [1.0] * 9, draws=60, min_p=1.0, exact=True)   # the largest ones alone
    for k in (1, 2, 39, 40, 41, 255, 256, 257, -1, 0, 1 << 30):
        yield Case(up, top_k=k, draws=60, temp=3)
        yield Case(np.tile(up, 9), top_k=k, draws=60, temp=3)
    yield Case(up, top_p=0, draws=20)                                    # the first alone
    yield Case(up, top_p=1e-9, draws=20)
    yield Case(up, min_p=2, draws=20)
    yield Case(up, ban=39, draws=60)
    yield Case(up, ban=39, temp=0)
    yield Case(up, ban=40, draws=60)
    yield Case([-np.inf] * 30 + [1, 2] + [-np.inf] * 30, draws=60)       # fewer that may come than k
    yield Case([-np.inf] * 30 + [1, 2] + [-np.inf] * 30, temp=0)
    yield Case([1e30, -1e30, 1e30, 0], draws=30)
    yield Case(up, temp=1e-3, draws=30)
    yield Case(up, temp=1e6, draws=200)
    for at in range(24):                                                 # the largest in every place of the eights
        yield Case(np.eye(24)[at] * 9, temp=0)
        yield Case(np.eye(24)[at] * 9, top_k=1)
        for mode in (1, 2):
            may = np.arange(24) != at
            yield Case(np.eye(24)[at] * 9 + np.eye(24)[(at + 7) % 24] * 3, temp=0, mode=mode, may=may, first=np.where(may, 65, 66), some=b"A", spec=20)


def cases(count, r):
    yield from by_hand()
    for i in range(count):
        n = int(r.choice((r.integers(2, 40), r.integers(40, 700), r.integers(250, 262), 2000 + r.integers(0, 9)), p=(.35, .35, .1, .2)))
        l = r.normal(0, r.choice((0.3, 1.5, 4, 12)), n)
        if r.random() < .3:
            l = np.round(l)                                              # many equal ones
        if r.random() < .15:
            l = np.sort(l)[::int(r.choice((-1, 1)))]
        if r.random() < .1:
            l[r.random(n) < .5] = -np.inf
            l[r.integers(n)] = 1
        mode = int(r.choice((0, 0, 1, 2)))
        more = {}
        if mode:
            may = r.random(n) < r.choice((.02, .3, .9))
            more["may"] = may
            if mode == 2:
                some = bytes(r.choice(256, int(r.integers(1, 200)), replace=False).astype(np.uint8))
                more["first"] = r.integers(0, 256, n) if r.random() < .5 else r.choice((some[0], r.integers(0, 256)), n)
                more["some"], more["spec"] = some, int(r.integers(0, n + 1))
                may &= np.isin(more["first"], list(some)) | (np.arange(n) >= more["spec"])
            free = np.nonzero(np.isfinite(l) & may)[0]
            if not len(free):                                            # one may always come
                at = int(np.nonzero(np.isfinite(l))[0][0])
                may[at] = True
                if mode == 2:
                    more["first"][at] = more["some"][0]
        ban = int(r.integers(n)) if r.random() < .2 else -1
        if ban >= 0 and np.isfinite(np.delete(l, ban)[np.delete(more.get("may", np.ones(n, bool)), ban)]).sum() == 0:
            ban = -1
        c = dict(temp=r.choice((0, .2, .7, 1, 1.3, 4)), top_p=r.choice((1, .95, .5, .1, r.random())), min_p=r.choice((0, 0, .05, .3)),
                 top_k=int(r.choice((0, 1, 20, 40, 256, r.integers(1, 300)))), ban=ban, mode=mode, draws=12, seed=int(r.integers(1, 1 << 63)), **more)
        yield Case(l, **c)
        if r.random() < .5:
            yield Case(l, plain=1, **c)


def main():
    count = int(sys.argv[2]) if sys.argv[2:] else 3000
    r = np.random.default_rng(int(sys.argv[3]) if sys.argv[3:] else 1)
    l = r.normal(0, 3, 248320)                                           # the size of a real vocabulary
    big = [Case(l, temp=0), Case(l, temp=0, plain=1), Case(l, temp=.8, top_k=20, top_p=.95), Case(l, temp=.8, top_k=20, top_p=.95, plain=1)]
    todo = [*cases(count, r), *big]
    with tempfile.TemporaryDirectory() as tmp:
        program = driver(Path(sys.argv[1]), Path(tmp))
        p = subprocess.run([program], input=b"".join(c.written() for c in todo) + bytes(4), capture_output=True, timeout=120)
    if p.returncode:
        sys.exit(f"T-SAMPLE: the driver ended with status {p.returncode}: a register, or the token that the reader got")
    at = draws = two = failed = 0
    for c in todo:
        got = struct.unpack_from(f"<{2 * c.draws}I", p.stdout, at)
        state, = struct.unpack_from("<Q", p.stdout, at + 8 * c.draws)
        at += 8 * c.draws + 8
        right, asks, end = c.expected()
        bad = [(i, got[2 * i], sorted(right[i])[:5]) for i in range(c.draws) if got[2 * i] not in right[i]]
        if bad:
            failed += 1
            print(f"FAIL {c}: draw, token, right ones: {bad[:4]}")
        if asks is not None and any(a != asks for a in got[1::2]):
            failed += 1
            print(f"FAIL {c}: {sorted(set(got[1::2]))} questions to the grammar, not {asks}")
        if state != end:
            failed += 1
            print(f"FAIL {c}: the random state")
        draws += c.draws
        two += sum(len(x) > 1 for x in right)
    if at != len(p.stdout):
        sys.exit("T-SAMPLE: more came than was asked for")
    if two > draws // 50:
        failed += 1
        print(f"FAIL {two} of {draws} draws are too close to a border to be told: the cases say too little")
    if failed:
        sys.exit(f"T-SAMPLE: {failed} faults")
    print(f"T-SAMPLE: {draws} draws in {len(todo)} cases as the definition gives them, {two} of them so close to a border that two tokens were taken")


if __name__ == "__main__":
    main()
