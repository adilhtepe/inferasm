#!/usr/bin/env python3
"""T-WHOLE: the kept short answers (src/zzwhole.s) against the rules written again here.

    whole_check.py <directory of the objects>

The check links build/zzwhole.o with tests/whole_driver.s into a program of its own (no
model), gives it scripts of the three calls gen.s makes (am_begin, am_add, am_look) and
compares what am_look hands to gen_next, call by call, with a model of the rules in Python:

- which answers are kept (2 to 16 tokens, whole), counted, halved every 32 answers, and
  which place a new one takes when all 32 are used;
- which kept answer is offered at the start of a round: one that begins with the answer so
  far and the round's token and goes on; of several the one that followed the two answers
  before most often, then the one that followed the answer before most often, then the
  one given most often, then the last; but where some of them were given behind a prompt
  that begins with the same 64 tokens, only of those;
- which prompts are known: the last 16 beginnings behind which an answer was kept, and what
  was given behind each, less what lost its place since;
- that nothing is offered when the caller expects tokens of its own, when the answer has
  15 tokens or more, or when no kept answer fits, and that ext_ids is then untouched;
- the four fibers apart, answers of one token (passed over) and of more than 16, more than 32 different
  answers, counts that reach 255;
- the answer before kept early, when the prompt of the next one is read (am_early, for
  src/zzwith.s): the am_begin that follows then changes nothing;
- what was written of an answer whose client left (am_drop): nothing of it is kept, and the answer
  before it stays the one before the next.

The driver checks the registers each call has to keep and that am_add passes its arguments
on to corp_add (its exit status names the first call that did not).

The model follows the rules as the comments of src/zzwhole.s state them (the head of the
file, and those above its routines and tables), not its code.  That the check tells a
wrong rule from the right one, it shows itself: the same scripts go through twenty models
with one rule changed each (FAULTS), and every one of them must differ from the program.
"""
import random
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

import objtools

N, TOK = 32, 16
HEAD, HEADS = 64, 16                       # tokens of a prompt's beginning, and how many are known
FAULTS = {
    "length": "an answer of 16 tokens is not kept",
    "halve": "the counts are never halved",
    "victim": "a new answer takes the place of the answer given most often",
    "second": "what followed the two answers before is not counted",
    "prefix": "the answer so far is not compared, only the round's token",
    "order": "the count of an answer goes before what followed the answer before",
    "fibers": "the fibers write one answer together",
    "caller": "a kept answer goes before the tokens the caller expects",
    "forget": "a new answer in a used place leaves what followed what as it was",
    "unkept": "an answer that is too long to be kept leaves the answer before as it was",
    "one": "behind an answer of one token nothing is known of the answer before",
    "wrap": "a count of what followed goes from 255 to 0 and is not halved",
    "blind": "what a prompt begins with is not looked at",
    "last": "the last of the 64 tokens is not looked at",
    "brief": "a prompt of fewer than 64 tokens has a beginning too",
    "stays": "an answer that takes the place of another has the beginnings of that one",
    "old": "the beginning that was new last gives way, not the one used longest ago",
    "late": "an answer is noted behind the beginning of the prompt after it",
    "stale": "am_begin leaves the beginning am_early noted, also when that request never began an answer",
    "left": "what a client that left got is an answer like any other",
}
FILL = [0xAAAA0000 + i for i in range(64)]


class Rules:
    """The kept answers as the head of src/zzwhole.s states them.  fault: one rule changed."""

    def __init__(self, fault=None):
        self.fault = fault
        self.place = [None] * N                 # [ids, count, stamp]
        self.clock = 0
        self.prev = self.prev2 = None           # places of the two answers kept last
        self.after = [[0] * N for _ in range(N)]
        self.after2 = [[[0] * N for _ in range(N)] for _ in range(N)]
        self.cur = {f: [] for f in range(4)}    # the answer each fiber is writing
        self.seen = set()                       # (for the fault "stale": fibers with am_early behind them)
        self.head = dict.fromkeys(range(4))     # how the prompt of that answer begins
        self.heads = [None] * HEADS             # [beginning, places of the answers behind it, stamp]

    def prompt(self, fiber, prompt):
        least = 1 if self.fault == "brief" else HEAD
        self.head[fiber] = None if len(prompt) < least or self.fault == "blind" else \
            tuple(prompt[:HEAD - (self.fault == "last")])

    def early(self, fiber, prompt):
        self.seen.add(fiber)
        if self.fault == "late":
            self.prompt(fiber, prompt)
        self.last(fiber)
        self.prompt(fiber, prompt)

    def begin(self, fiber, prompt):
        if self.fault == "late":
            self.prompt(fiber, prompt)
        self.last(fiber)
        if self.fault != "stale" or fiber not in self.seen:
            self.prompt(fiber, prompt)
        self.seen.discard(fiber)

    def behind(self, head):
        """-> the places of the answers given behind that beginning"""
        return next((h[1] for h in self.heads if h and h[0] == head), set()) if head else set()

    def note(self, head, place):
        if head is None:
            return
        for h in self.heads:
            if h and h[0] == head:
                break
        else:
            ages = [h[2] if h else 0 for h in self.heads]
            at = ages.index(max(ages) if self.fault == "old" and min(ages) else min(ages))
            h = self.heads[at] = [head, set(), 0]
        h[1].add(place)
        h[2] = self.clock

    def last(self, fiber):
        fiber = 0 if self.fault == "fibers" else fiber
        answer, self.cur[fiber] = self.cur[fiber], []
        most = TOK - 1 if self.fault == "length" else TOK
        if 2 <= len(answer) <= most:
            self.keep(tuple(answer), self.head[fiber])
        elif len(answer) > 1 and self.fault != "unkept" or self.fault == "one":
            self.prev = self.prev2 = None

    def add(self, fiber, tokens):
        self.cur[0 if self.fault == "fibers" else fiber] += tokens

    def drop(self, fiber):
        if self.fault != "left":
            self.cur[0 if self.fault == "fibers" else fiber] = []

    def count(self, row, place):
        row[place] += 1
        if self.fault == "wrap":
            row[place] %= 256
        elif row[place] == 255:
            row[:] = [c >> 1 for c in row]

    def keep(self, answer, head):
        self.clock += 1
        if self.clock % 32 == 0 and self.fault != "halve":
            for p in self.place:
                if p:
                    p[1] >>= 1
        for j, p in enumerate(self.place):
            if p and p[0] == answer:
                p[1] += 1
                p[2] = self.clock
                break
        else:
            order = [(p[1], p[2]) if p else (0, 0) for p in self.place]
            j = order.index(max(order) if self.fault == "victim" else min(order))
            if self.place[j] and self.fault != "forget":    # it held another answer
                self.after = [[0] * N for _ in range(N)]
                self.after2 = [[[0] * N for _ in range(N)] for _ in range(N)]
                self.prev = self.prev2 = None
            if self.fault != "stays":
                for h in self.heads:
                    if h:
                        h[1].discard(j)
            self.place[j] = [answer, 1, self.clock]
        self.note(head, j)
        a, b = self.prev, self.prev2
        self.prev2, self.prev = a, j
        if a is not None:
            self.count(self.after[a], j)
            if b is not None and self.fault != "second":
                self.count(self.after2[b][a], j)

    def look(self, fiber, token, expected):
        """-> (ext_n, ext_ids) as gen_next finds them."""
        ext = list(expected) + FILL[len(expected):]
        so_far = self.cur[0 if self.fault == "fibers" else fiber]
        if (len(expected) >= 2 and self.fault != "caller") or len(so_far) >= TOK - 1:
            return len(expected), ext
        best, known = None, self.behind(self.head[fiber])
        for j, p in enumerate(self.place):
            if not p or len(p[0]) <= len(so_far) + 1:
                continue
            if p[0][len(so_far)] != token:
                continue
            if self.fault != "prefix" and list(p[0][:len(so_far)]) != so_far:
                continue
            order = [0, 0, p[1], p[2], j in known]
            if self.prev is not None:
                order[1] = self.after[self.prev][j]
                if self.prev2 is not None:
                    order[0] = self.after2[self.prev2][self.prev][j]
            if self.fault == "order":
                order[1], order[2] = order[2], order[1]
            order.insert(0, order.pop())
            if best is None or order >= best[0]:
                best = (order, p[0])
        if best is None:
            return len(expected), ext
        rest = list(best[1][len(so_far):])
        return len(rest), rest + FILL[len(rest):]


def scripts(seed):
    """-> a list of calls: ("early", fiber, prompt), ("begin", fiber, prompt), ("add", fiber, tokens), ("look", fiber, token, expected), ("drop", fiber)."""
    rnd = random.Random(seed)
    calls = []

    def answer_of(n):
        # answers that share beginnings: a frame, a value, an end
        frame = [1000 + rnd.randrange(3) for _ in range(min(n - 1, rnd.randrange(1, 6)))]
        return frame + [2000 + rnd.randrange(40) for _ in range(n - len(frame))]

    def pool(size, longest=TOK):
        out = set()
        while len(out) < size:
            out.add(tuple(answer_of(rnd.randrange(2, longest + 1))))
        return sorted(out)

    # what prompts begin with: 36, of which 28 can be told apart; some are alike but for the 64th token,
    # some differ behind it, some are shorter
    frame = [7000 + k for k in range(HEAD - 1)]
    starts = [frame + [8000 + k] for k in range(8)] + [frame + [8000, 8100 + k] for k in range(4)] + \
        [[7100 + k] + frame for k in range(20)] + [frame[:rnd.randrange(1, HEAD)] for _ in range(3)] + [frame]

    def generate(fiber, answer, expected_by_caller=False, start=None):
        if start is None:
            start = starts[min(int(rnd.expovariate(0.12)), len(starts) - 1)]
        tail = [9000 + rnd.randrange(500) for _ in range(rnd.randrange(0, 80))] if len(start) >= HEAD else []
        prompt = start + tail
        if rnd.random() < 0.3:
            calls.append(("early", fiber, prompt))
            if rnd.random() < 0.2:              # the client left, or the request gave way: no answer
                return
        calls.append(("begin", fiber, prompt))
        i = 0
        while i < len(answer):
            expected = []
            if expected_by_caller and rnd.random() < 0.3:
                expected = [answer[i]] + [rnd.randrange(3000, 3010) for _ in range(rnd.randrange(0, 20))]
            calls.append(("look", fiber, answer[i], expected))
            step = rnd.randrange(1, 17)
            calls.append(("add", fiber, list(answer[i:i + step])))
            i += step
            if i < len(answer) and rnd.random() < 0.05:
                calls.append(("drop", fiber))   # its client left
                return

    # one answer again and again, two that alternate, each twice, at random
    for answers, order in ((pool(1), lambda k: 0), (pool(2), lambda k: k % 2), (pool(3), lambda k: (k // 2) % 3),
                           (pool(5), lambda k: rnd.randrange(5)), (pool(12), lambda k: min(rnd.randrange(30), 11))):
        for k in range(300):
            generate(0, answers[order(k) % len(answers)])
    # more answers than places, with long ones and answers of one token between them
    many = pool(45)
    for k in range(1500):
        r = rnd.random()
        if r < 0.05:
            generate(0, [5000 + rnd.randrange(9)])
        elif r < 0.12:
            generate(0, [1000] + [6000 + rnd.randrange(50) for _ in range(rnd.randrange(TOK, 60))])
        else:
            generate(0, many[min(int(rnd.expovariate(0.12)), len(many) - 1)], expected_by_caller=True)
    # each beginning has answers of its own, one of them far more requests than the others
    kinds = pool(24)
    for k in range(900):
        f = min(int(rnd.expovariate(0.5)), len(starts) - 1)
        generate(0, kinds[(f + (rnd.random() < 0.2) * rnd.randrange(3)) % 24], start=starts[f])
        if rnd.random() < 0.3:
            generate(0, [1000] + [6000 + rnd.randrange(50) for _ in range(20)])
    # counts that reach 255: one answer 700 times, another that begins like it after every tenth
    first = tuple(answer_of(rnd.randrange(3, TOK + 1)))
    two = [first, first[:1] + (2100,) + first[2:rnd.randrange(2, len(first) + 1)]]
    for k in range(700):
        generate(0, two[k % 10 == 9])
    # the four fibers in turn, each call of one between the calls of the others
    few = pool(6)
    lanes = {fiber: [] for fiber in range(4)}
    for k in range(400):
        for fiber in lanes:
            keep, calls[:] = calls[:], []
            generate(fiber, few[rnd.randrange(6)])
            lanes[fiber] += calls
            calls[:] = keep
    while any(lanes.values()):
        fiber = rnd.choice([f for f in lanes if lanes[f]])
        calls.append(lanes[fiber].pop(0))
    return calls


def encode(calls):
    words = []
    for c in calls:
        if c[0] == "begin":
            words += [1, c[1], len(c[2])] + c[2]
        elif c[0] == "early":
            words += [4, c[1], len(c[2])] + c[2]
        elif c[0] == "add":
            words += [2, c[1], len(c[2])] + c[2]
        elif c[0] == "drop":
            words += [5, c[1]]
        else:
            words += [3, c[1], c[2], len(c[3])] + c[3]
    return struct.pack("<%dI" % (len(words) + 1), *words, 0)


def model(calls, fault=None):
    rules, out = Rules(fault), []
    for c in calls:
        if c[0] == "begin":
            rules.begin(c[1], c[2])
        elif c[0] == "early":
            rules.early(c[1], c[2])
        elif c[0] == "add":
            rules.add(c[1], c[2])
        elif c[0] == "drop":
            rules.drop(c[1])
        else:
            out.append(rules.look(c[1], c[2], c[3]))
    return out


def program(binary, calls):
    run = subprocess.run([str(binary)], input=encode(calls), capture_output=True)
    if run.returncode:
        return "the program ended with status %d (tests/whole_driver.s says which contract)" % run.returncode
    looks = sum(1 for c in calls if c[0] == "look")
    if len(run.stdout) != looks * 65 * 4:
        return "the program wrote %d bytes for %d calls of am_look" % (len(run.stdout), looks)
    words = struct.unpack("<%dI" % (looks * 65), run.stdout)
    return [(words[i * 65], list(words[i * 65 + 1:i * 65 + 65])) for i in range(looks)]


def main():
    objects = Path(sys.argv[1])
    failed = 0
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        sh = objtools.tools(objects)
        sh("as", "--64", "-o", tmp / "driver.o", "tests/whole_driver.s")
        sh("ld", "-static", "-e", "_start", "-o", tmp / "whole", tmp / "driver.o", objects / "zzwhole.o")
        offered = whole = 0
        for seed in range(4):
            calls = scripts(seed)
            got = program(tmp / "whole", calls)
            if isinstance(got, str):
                print("FAIL seed %d: %s" % (seed, got))
                failed += 1
                continue
            for fault in (None, *FAULTS):
                want = model(calls, fault)
                first = next((i for i, (g, w) in enumerate(zip(got, want)) if g != w), None)
                if fault is None:
                    ok = first is None
                    offered += sum(1 for g in got if g[0] >= 2)
                    whole += len(got)
                    print(("PASS " if ok else "FAIL ") + "seed %d: %d calls, %d of am_look%s" % (
                        seed, len(calls), len(got), "" if ok else "; call %d: the program gives %r, the rules %r" % (
                            first, (got[first][0], got[first][1][:18]), (want[first][0], want[first][1][:18]))))
                else:
                    ok = first is not None
                    print(("PASS " if ok else "FAIL ") + "seed %d, a model in which %s: %s" % (
                        seed, FAULTS[fault], "differs from the program at call %d" % first if ok else "NOT told apart"))
                failed += not ok
        if not failed and not 0.2 < offered / whole < 0.95:
            print("FAIL an answer was offered in %d of %d rounds: the scripts do not try both" % (offered, whole))
            failed += 1
    print("T-WHOLE: %d failed" % failed)
    sys.exit(1 if failed else 0)


main()
